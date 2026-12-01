package com.magicmaker.android.ui

import android.os.Handler
import android.os.Looper
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.magicmaker.android.core.BandDisplay
import com.magicmaker.android.core.BandDisplayMode
import com.magicmaker.android.core.BandDotFace
import com.magicmaker.android.core.BandFaceRender
import com.magicmaker.android.core.BandFaceStyle
import com.magicmaker.android.core.BandLayout
import com.magicmaker.android.core.BandRGB
import com.magicmaker.android.core.BandTimeline
import com.magicmaker.android.core.BandTimelineCache
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.ui.vfd.VFDPalette
import com.magicmaker.android.ui.vfd.VFDSettings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap

// The band face as SETTINGS → BAND DISPLAY asks for it, for the Standard theme's screens: the
// Compose side of iOS DotBandFaceView.swift (DotBandFaceView, BandDisplayFace, BandFaceClock,
// BandLoopFace, PacketRowFace) and BandFaceView's `classic` puck.
//
//   BandFace(leds, modifier, cells = 19, outline = false, spill = false, mode = null, style = null)
//       One face showing five LED values (hardware order: centre, top-right, bottom-right,
//       bottom-left, top-left). DOT MATRIX draws the VFD theme's face cell for cell as dots on
//       black, in the BAND PREVIEW style (BandDotFace); SMOOTH draws the pale puck (drawBandFace).
//       `mode` / `style` null = the stored BAND DISPLAY / BAND PREVIEW style, followed live.
//   BandLoopFace(hex, modifier, cells = 19, spill = false, outline = false, gapMs = 600, mode, style,
//                fromStart = false)
//       A face playing packet `hex` on a loop. The timeline comes from BandTimelineCache (one
//       engine run per packet, off the main thread the first time) and the time from
//       BandFaceClock. It redraws only when its LEDs change. Square; give it a size.
//   PacketRowFace(hex, size = 26.dp, modifier)
//       The small face in front of a packet row. Show it only for packets BandTimelineCache.plays.
//   BandFaceClock
//       The one 20 Hz clock of every looping face: it ticks only while at least one playing face
//       is composed and the screen it is on is started.
//   BandDisplayUi.mode / BandDisplayUi.set(mode)
//       BAND DISPLAY as Compose state.

// MARK: - BAND DISPLAY as Compose state

/** SETTINGS → BAND DISPLAY for Compose: [BandDisplay.mode] is plain storage, this follows it. */
object BandDisplayUi {
    var mode: BandDisplayMode by mutableStateOf(runCatching { BandDisplay.mode }.getOrDefault(BandDisplayMode.smooth))
        private set

    /** Read the stored choice again (it may have been changed from the other theme). */
    fun refresh() {
        val now = runCatching { BandDisplay.mode }.getOrNull() ?: return
        if (now != mode) mode = now
    }

    /** Store the user's choice; every face on screen follows at once. */
    fun set(next: BandDisplayMode) {
        runCatching { BandDisplay.set(next) }
        mode = next
    }
}

// MARK: - Shared clock

/**
 * The one clock of every looping band face on screen: 20 ticks a second while at least one face
 * is showing, none otherwise. Faces join when they enter the composition and leave when they go,
 * so the rows of a lazy list that are off screen cost nothing. Main thread only.
 */
object BandFaceClock {
    const val hz: Int = 20
    private const val tickMs: Long = 1000L / hz

    /** Seconds on a steady clock at the last tick. Compose state: read it where it is drawn. */
    var time: Double by mutableDoubleStateOf(now())
        private set

    private var users: Int = 0
    private var running: Boolean = false
    private var ticks: Int = 0
    private val handler: Handler by lazy { Handler(Looper.getMainLooper()) }
    private val tick: Runnable = object : Runnable {
        override fun run() {
            if (users <= 0) { running = false; return }
            time = now()
            // Twice a second: a BAND DISPLAY choice made in the other theme reaches the faces.
            ticks += 1
            if (ticks % 10 == 0) BandDisplayUi.refresh()
            handler.postDelayed(this, tickMs)
        }
    }

    fun now(): Double = System.nanoTime() / 1e9

    /** How many faces are on the clock now. */
    val userCount: Int get() = users

    fun join() {
        users += 1
        if (!running) {
            running = true
            time = now()
            handler.postDelayed(tick, tickMs)
        }
    }

    fun leave() {
        users = maxOf(0, users - 1)
        if (users == 0 && running) {
            running = false
            handler.removeCallbacks(tick)
        }
    }
}

/** Keeps [BandFaceClock] ticking while this is composed and its screen is started. */
@Composable
private fun BandFaceClockUser() {
    val owner = LocalLifecycleOwner.current
    DisposableEffect(owner) {
        var joined = false
        fun want(on: Boolean) {
            if (on == joined) return
            joined = on
            if (on) BandFaceClock.join() else BandFaceClock.leave()
        }
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> want(true)
                Lifecycle.Event.ON_STOP -> want(false)
                else -> {}
            }
        }
        owner.lifecycle.addObserver(observer)
        want(owner.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED))
        onDispose {
            owner.lifecycle.removeObserver(observer)
            want(false)
        }
    }
}

// MARK: - Drawing

/** The VFD base colour's dim ink: what an unlit LED ring and the Lab's outline are drawn in. */
@Composable
internal fun rememberBandDimInk(): BandDotFace.Dim {
    val context = LocalContext.current
    val settings = remember(context) { runCatching { VFDSettings.shared(context) }.getOrNull() }
    val base = settings?.base
    return remember(base) {
        val palette = base?.let { runCatching { VFDPalette.colors(it) }.getOrNull() }
        val ink = palette?.getOrNull(3)
        if (ink != null) BandDotFace.Dim(ink.r, ink.g, ink.b) else BandDotFace.Dim(0x66, 0x46, 0x08)
    }
}

/** Five LED values as display colours for BandFaceRender / BandDotFace (null = off). */
internal fun bandUnitLeds(leds: List<BandRGB>): List<BandFaceRender.Led?> = List(5) { k ->
    val led = leds.getOrNull(k)
    if (led == null || led.isOff) null else led.display().let { BandFaceRender.Led(it.first, it.second, it.third) }
}

/** An LED value as the colour the smooth puck shows (null = off). */
internal fun bandDisplayColor(led: BandRGB?): Color? {
    if (led == null || led.isOff) return null
    val d = led.display()
    return Color(d.first.toFloat().coerceIn(0f, 1f), d.second.toFloat().coerceIn(0f, 1f), d.third.toFloat().coerceIn(0f, 1f))
}

/**
 * The VFD theme's dot-matrix band face: [cells] x [cells] cells on black, the lit ones in the
 * same true colours the VFD grid uses. Square, centred in the draw area. (iOS DotBandFaceView.)
 */
fun DrawScope.drawDotBandFace(leds: List<BandRGB>, style: BandFaceStyle, cells: Int, outline: Boolean, dim: BandDotFace.Dim) {
    drawDotCells(BandDotFace.cells(bandUnitLeds(leds), style, cells, dim, outline), cells)
}

/** [bytes] ([cells] x [cells] x 3 values, 0 0 0 = unlit: BandDotFace.cells) as dots on a black square. */
fun DrawScope.drawDotCells(bytes: IntArray, cells: Int) {
    val side: Float = size.minDimension
    val n: Int = cells
    if (side <= 0f || n <= 0) return
    val ox: Float = (size.width - side) / 2f
    val oy: Float = (size.height - side) / 2f
    val pitch: Float = side / n
    val corner = minOf(3f * density, pitch)
    drawRoundRect(Color.Black, topLeft = Offset(ox, oy), size = Size(side, side), cornerRadius = CornerRadius(corner, corner))
    if (bytes.size != n * n * 3) return
    // A lit cell leaves a dark gap to the next one, as the display's cells do.
    val dot: Float = maxOf(0.6f, pitch * 0.8f)
    val inset: Float = (pitch - dot) / 2f
    val round: Boolean = pitch >= 2.5f
    val dotSize = Size(dot, dot)
    var i = 0
    for (row in 0 until n) {
        for (col in 0 until n) {
            val r = bytes[i]
            val g = bytes[i + 1]
            val b = bytes[i + 2]
            i += 3
            if (r == 0 && g == 0 && b == 0) continue
            val x = ox + col * pitch + inset
            val y = oy + row * pitch + inset
            val colour = Color(r, g, b)
            if (round) drawCircle(colour, radius = dot / 2f, center = Offset(x + dot / 2f, y + dot / 2f))
            else drawRect(colour, topLeft = Offset(x, y), size = dotSize)
        }
    }
}

/** The smooth puck for five LED values in hardware order (BandLayout.spot). (iOS BandFaceView classic.) */
fun DrawScope.drawSmoothBandFace(leds: List<BandRGB>, spill: Boolean) {
    fun at(col: Int, row: Int): Color? {
        val i = BandLayout.spot.indexOfFirst { it.col == col && it.row == row }
        return if (i >= 0) bandDisplayColor(leds.getOrNull(i)) else null
    }
    drawBandFace(tr = at(2, 0), br = at(2, 2), bl = at(0, 2), tl = at(0, 0), core = at(1, 1), spill = spill)
}

/** One face in [mode]: the dot-matrix face or the smooth puck. */
fun DrawScope.drawBandDisplayFace(
    leds: List<BandRGB>, mode: BandDisplayMode, style: BandFaceStyle, cells: Int, outline: Boolean, spill: Boolean,
    dim: BandDotFace.Dim,
) {
    if (mode == BandDisplayMode.smooth) drawSmoothBandFace(leds, spill)
    else drawDotBandFace(leds, style, cells, outline, dim)
}

// MARK: - Composables

private val darkLeds: List<BandRGB> = List(5) { BandRGB.off }

/**
 * One band face showing [leds] as SETTINGS → BAND DISPLAY says: the dot-matrix face ([cells]
 * cells a side, with the Lab's outline when asked, in the BAND PREVIEW style) or the smooth puck.
 * [mode] / [style] override the stored choices (the settings page previews a style with them).
 */
@Composable
fun BandFace(
    leds: List<BandRGB>,
    modifier: Modifier = Modifier,
    cells: Int = 19,
    outline: Boolean = false,
    spill: Boolean = false,
    mode: BandDisplayMode? = null,
    style: BandFaceStyle? = null,
) {
    LaunchedEffect(Unit) { BandDisplayUi.refresh() }
    val useMode = mode ?: BandDisplayUi.mode
    val useStyle = style ?: rememberBandFaceStyle()
    val dim = rememberBandDimInk()
    Canvas(modifier.aspectRatio(1f).clearAndSetSemantics { }) {
        drawBandDisplayFace(leds, useMode, useStyle, cells, outline, spill, dim)
    }
}

/** Timelines the UI has already asked for, so a row scrolling back in shows its face at once. */
private object LoopFaceTimelines {
    private val none = Any()
    private val seen = ConcurrentHashMap<String, Any>()

    fun key(hex: String): String = runCatching { HexUtils.canonicalHex(hex).uppercase() }.getOrDefault("")

    /** (known, timeline): known is false until the packet's timeline has been looked up once. */
    fun peek(key: String): Pair<Boolean, BandTimeline?> {
        if (key.isEmpty()) return true to null
        val have = seen[key] ?: return false to null
        return true to (have as? BandTimeline)
    }

    fun load(key: String): BandTimeline? {
        if (key.isEmpty()) return null
        val built = runCatching { BandTimelineCache.timeline(key) }.getOrNull()
        if (seen.size >= 600) seen.clear()
        seen[key] = built ?: none
        return built
    }
}

/**
 * A band face playing packet [hex] on a loop (its frames, repeats and fade, then [gapMs] dark),
 * in the chosen band display. A packet without a playable effect is a still, dark face and uses
 * no clock. Square; give it a size.
 */
@Composable
fun BandLoopFace(
    hex: String,
    modifier: Modifier = Modifier,
    cells: Int = 19,
    spill: Boolean = false,
    outline: Boolean = false,
    gapMs: Int = 600,
    mode: BandDisplayMode? = null,
    style: BandFaceStyle? = null,
    /** Start the loop at its first frame whenever the packet changes (the Lab's big preview). */
    fromStart: Boolean = false,
) {
    val key = remember(hex) { LoopFaceTimelines.key(hex) }
    val first = remember(key) { LoopFaceTimelines.peek(key) }
    // A packet seen before shows at once; a new one is built off the main thread (until then the
    // face keeps what it showed, so an edit in the Lab does not blink).
    val timeline: BandTimeline? by produceState(initialValue = first.second, key) {
        value = if (first.first) first.second else withContext(Dispatchers.Default) { LoopFaceTimelines.load(key) }
    }
    BandTimelineFace(timeline, modifier, cells, spill, outline, gapMs, mode, style, fromStart)
}

/**
 * A band face playing [timeline] on a loop from the shared clock (null: a still, dark face).
 * For a timeline that is not simply a packet's (a call with its stored part assumed, say);
 * packets use [BandLoopFace].
 */
@Composable
fun BandTimelineFace(
    timeline: BandTimeline?,
    modifier: Modifier = Modifier,
    cells: Int = 19,
    spill: Boolean = false,
    outline: Boolean = false,
    gapMs: Int = 600,
    mode: BandDisplayMode? = null,
    style: BandFaceStyle? = null,
    fromStart: Boolean = false,
) {
    LaunchedEffect(Unit) { BandDisplayUi.refresh() }
    val useMode = mode ?: BandDisplayUi.mode
    val useStyle = style ?: rememberBandFaceStyle()
    val dim = rememberBandDimInk()
    val tl = timeline
    if (tl != null) {
        BandFaceClockUser()
        // Derived: the face is drawn again only when its LEDs change, not at every tick.
        val t0 = remember(tl, fromStart) { if (fromStart) BandFaceClock.now() else 0.0 }
        val leds by remember(tl, gapMs, t0) {
            derivedStateOf { BandTimelineCache.leds(tl, maxOf(0.0, BandFaceClock.time - t0), gapMs) }
        }
        Canvas(modifier.aspectRatio(1f).clearAndSetSemantics { }) {
            drawBandDisplayFace(leds, useMode, useStyle, cells, outline, spill, dim)
        }
    } else {
        Canvas(modifier.aspectRatio(1f).clearAndSetSemantics { }) {
            drawBandDisplayFace(darkLeds, useMode, useStyle, cells, outline, spill, dim)
        }
    }
}

/**
 * Whether the band can play packet [hex] (`BandTimelineCache.plays`), for deciding whether a row
 * gets a [PacketRowFace]. False until known: the first look at a packet runs the effect engine
 * off the main thread, so a long list never waits for it.
 */
@Composable
fun rememberPacketPlays(hex: String): Boolean {
    val key = remember(hex) { LoopFaceTimelines.key(hex) }
    val first = remember(key) { LoopFaceTimelines.peek(key) }
    val plays: Boolean by produceState(initialValue = first.second != null, key) {
        value = if (first.first) first.second != null else withContext(Dispatchers.Default) { LoopFaceTimelines.load(key) } != null
    }
    return plays
}

/** The side of [PacketRowFace] by default (iOS PacketRowFace.side). */
val PacketRowFaceSide: Dp = 26.dp

/**
 * The small face in front of a packet row: [BandLoopFace] at the VFD rows' 19 cells. Show it
 * only for packets `BandTimelineCache.plays`.
 */
@Composable
fun PacketRowFace(hex: String, size: Dp = PacketRowFaceSide, modifier: Modifier = Modifier) {
    BandLoopFace(hex, modifier.size(size), cells = 19)
}
