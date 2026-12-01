package com.magicmaker.android.ui

import android.os.SystemClock
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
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
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.magicmaker.android.core.BandDisplay
import com.magicmaker.android.core.BandDisplayMode
import com.magicmaker.android.core.BandRGB
import com.magicmaker.android.core.BandTimeline
import com.magicmaker.android.core.BandTimelineCache
import com.magicmaker.android.core.HexUtils
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap

// The small live band face in front of a packet row (iOS PacketRowFace, SharedViews.swift): the
// packet's own effect playing on a loop on the band's five LEDs, where a colour chip would be.
// Self-contained on purpose: every face on screen is drawn from one shared ~20 Hz clock and the
// timelines of BandTimelineCache, so a long list costs one timer and no engine run per frame.

/** SETTINGS → BAND DISPLAY as Compose state (BandDisplay itself is plain preferences). */
object BandDisplayState {
    private var loaded: Boolean = false
    private var state: BandDisplayMode by mutableStateOf(BandDisplayMode.smooth)

    val mode: BandDisplayMode
        get() {
            if (!loaded) refresh()
            return state
        }

    /** Read the stored choice again (after a theme change or a library import). */
    fun refresh() {
        loaded = true
        state = runCatching { BandDisplay.mode }.getOrDefault(BandDisplayMode.smooth)
    }

    fun set(next: BandDisplayMode) {
        runCatching { BandDisplay.set(next) }
        loaded = true
        state = next
    }
}

/** One clock for every row face: uptime in ms, stepped every [STEP_MS] while a face is on screen. */
internal object RowFaceClock {
    const val STEP_MS: Long = 50L

    val timeMs = mutableLongStateOf(SystemClock.uptimeMillis())
    private var users: Int = 0
    private var job: Job? = null

    fun retain() {
        users += 1
        if (job != null) return
        job = CoroutineScope(Dispatchers.Main.immediate).launch {
            while (true) {
                timeMs.longValue = SystemClock.uptimeMillis()
                delay(STEP_MS)
            }
        }
    }

    fun release() {
        users -= 1
        if (users > 0) return
        users = 0
        job?.cancel()
        job = null
    }
}

/** What is known about a hex without running the engine: its timeline, or that it has none. */
internal object RowFaceTimelines {
    private val none = Any()
    private val known = ConcurrentHashMap<String, Any>()
    private const val MAX: Int = 400

    /** null = not looked at yet. */
    fun peek(hex: String): Result? {
        val hit: Any = known[hex] ?: return null
        return Result(hit as? BandTimeline)
    }

    /** Runs the band engine at most once per hex (BandTimelineCache); call off the main thread. */
    fun load(hex: String): BandTimeline? {
        val tl: BandTimeline? = runCatching { BandTimelineCache.timeline(hex) }.getOrNull()
        if (known.size >= MAX) known.clear()
        known[hex] = tl ?: none
        return tl
    }

    class Result(val timeline: BandTimeline?)
}

/**
 * The timeline of [hex] when the band can play it, else null. Looked up off the main thread the
 * first time a hex is seen, so scrolling a long list never waits for the effect engine.
 */
@Composable
fun rememberRowFaceTimeline(hex: String): BandTimeline? {
    val key: String = remember(hex) { runCatching { HexUtils.canonicalHex(hex) }.getOrDefault("") }
    val first: RowFaceTimelines.Result? = if (key.isEmpty()) RowFaceTimelines.Result(null) else RowFaceTimelines.peek(key)
    val loaded by produceState(initialValue = first?.timeline, key) {
        if (first == null) {
            value = withContext(Dispatchers.Default) { RowFaceTimelines.load(key) }
        } else {
            value = first.timeline
        }
    }
    return loaded
}

/** The five LED positions on a unit square, hardware order: centre, TR, BR, BL, TL (BandLayout). */
private val LED_SPOTS: List<Offset> = listOf(
    Offset(0.5f, 0.5f), Offset(0.78f, 0.22f), Offset(0.78f, 0.78f), Offset(0.22f, 0.78f), Offset(0.22f, 0.22f),
)

private val FACE_DARK = Color(0xFF07080B)
private val FACE_EDGE = Color(0xFF2A2F3A)
private val PUCK = Color(red = 0.80f, green = 0.78f, blue = 0.76f)

internal fun rowFaceColor(c: BandRGB?): Color? {
    if (c == null || c.isOff) return null
    val d = c.display()
    return Color(d.first.toFloat().coerceIn(0f, 1f), d.second.toFloat().coerceIn(0f, 1f), d.third.toFloat().coerceIn(0f, 1f))
}

/** DOT MATRIX: a dark square of round cells, each LED a small block of lit cells. */
private fun DrawScope.drawDotFace(leds: List<Color?>) {
    val s: Float = size.minDimension
    val ox: Float = (size.width - s) / 2f
    val oy: Float = (size.height - s) / 2f
    drawRoundRect(FACE_DARK, topLeft = Offset(ox, oy), size = Size(s, s), cornerRadius = CornerRadius(s * 0.14f))
    val n = 9
    val cell: Float = s / n
    val r: Float = cell * 0.36f
    // Cell centres of the five LEDs on the 9 x 9 grid.
    val at: List<Pair<Int, Int>> = listOf(4 to 4, 6 to 2, 6 to 6, 2 to 6, 2 to 2)
    for (k in 0 until 5) {
        val (cx, cy) = at[k]
        val color: Color? = leds.getOrNull(k)
        for (dy in -1..1) {
            for (dx in -1..1) {
                val centre = Offset(ox + (cx + dx + 0.5f) * cell, oy + (cy + dy + 0.5f) * cell)
                if (color == null) {
                    // An unlit LED: only its middle cell, barely there.
                    if (dx == 0 && dy == 0) drawCircle(FACE_EDGE, radius = r, center = centre)
                } else {
                    val corner: Boolean = dx != 0 && dy != 0
                    drawCircle(if (corner) color.copy(alpha = 0.45f) else color, radius = r, center = centre)
                }
            }
        }
    }
}

/** SMOOTH: a pale puck, each LED a soft disc of light. */
private fun DrawScope.drawSmoothFace(leds: List<Color?>) {
    val s: Float = size.minDimension
    val ox: Float = (size.width - s) / 2f
    val oy: Float = (size.height - s) / 2f
    drawRoundRect(PUCK, topLeft = Offset(ox, oy), size = Size(s, s), cornerRadius = CornerRadius(s * 0.24f))
    drawRoundRect(
        FACE_EDGE.copy(alpha = 0.5f), topLeft = Offset(ox, oy), size = Size(s, s),
        cornerRadius = CornerRadius(s * 0.24f), style = Stroke(width = (s * 0.03f).coerceAtLeast(1f)),
    )
    for (k in 0 until 5) {
        val color: Color = leds.getOrNull(k) ?: continue
        val centre = Offset(ox + LED_SPOTS[k].x * s, oy + LED_SPOTS[k].y * s)
        val radius: Float = if (k == 0) s * 0.20f else s * 0.17f
        drawCircle(color.copy(alpha = 0.35f), radius = radius * 1.45f, center = centre)
        drawCircle(color, radius = radius, center = centre)
    }
}

/**
 * The live face of a packet row: [timeline] playing on a loop (600 ms dark between plays), in the
 * SETTINGS → BAND DISPLAY look. Only redraws; the row around it is not recomposed by the clock.
 */
@Composable
fun PacketRowFace(timeline: BandTimeline, modifier: Modifier = Modifier, side: Dp = 28.dp) {
    DisposableEffect(Unit) {
        RowFaceClock.retain()
        onDispose { RowFaceClock.release() }
    }
    val mode: BandDisplayMode = BandDisplayState.mode
    Canvas(modifier.size(side)) {
        val seconds: Double = RowFaceClock.timeMs.longValue / 1000.0
        val raw: List<BandRGB> = BandTimelineCache.leds(timeline, seconds)
        val leds: List<Color?> = List(5) { rowFaceColor(raw.getOrNull(it)) }
        if (mode == BandDisplayMode.dotMatrix) drawDotFace(leds) else drawSmoothFace(leds)
    }
}

/** A row face for [hex] when the band can play it; nothing (no space taken) when it cannot. */
@Composable
fun PacketRowFaceOrNothing(hex: String, modifier: Modifier = Modifier, side: Dp = 28.dp) {
    val timeline: BandTimeline = rememberRowFaceTimeline(hex) ?: return
    PacketRowFace(timeline, modifier, side)
}
