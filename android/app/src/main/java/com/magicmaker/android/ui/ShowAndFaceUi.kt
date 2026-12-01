package com.magicmaker.android.ui

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.platform.LocalContext
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandFaceRender
import com.magicmaker.android.core.BandFaceStyle
import com.magicmaker.android.data.MagicStore

// The buzz played on the phone (both themes) and the band preview styles: iOS BandBuzzPlayer and
// the drawing side of SETTINGS → BAND PREVIEW. (The show and its history are the IMAGINE tab.)

// MARK: - A buzz, felt on the phone

/**
 * Plays one of the band's buzz patterns on the phone's own motor (the pulses come from
 * `BandBlocks.buzzPulses`), so a buzz can be felt before it is sent.
 */
object BandBuzzPlayer {
    /** The pattern's pulses as a vibrator waveform: (timings ms, amplitudes 0…255), one entry per
     *  pulse; a pulse of no strength is a pause. Empty for "no buzz". Pure (unit-tested). */
    fun waveform(pattern: Int): Pair<LongArray, IntArray> {
        val timings = ArrayList<Long>()
        val levels = ArrayList<Int>()
        for (p in BandBlocks.buzzPulses(pattern)) {
            if (p.ms <= 0) continue
            timings.add(p.ms.toLong())
            levels.add(if (p.strength > 0) minOf(255, maxOf(13, p.strength)) else 0)
        }
        if (levels.none { it > 0 }) return Pair(LongArray(0), IntArray(0))
        return Pair(timings.toLongArray(), levels.toIntArray())
    }

    /** Feel [pattern] now. Does nothing for "no buzz" or on a phone without a vibrator. */
    fun play(context: Context, pattern: Int) {
        val wave = waveform(pattern)
        if (wave.first.isEmpty()) return
        runCatching {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                context.getSystemService(VibratorManager::class.java)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            if (vibrator == null || !vibrator.hasVibrator()) return
            // Strengths as they are when the motor can do them; otherwise every pulse at the
            // phone's own strength.
            val strengths = vibrator.hasAmplitudeControl()
            val amplitudes = IntArray(wave.second.size) {
                val s = wave.second[it]
                if (s == 0) 0 else if (strengths) s else VibrationEffect.DEFAULT_AMPLITUDE
            }
            vibrator.cancel()
            vibrator.vibrate(VibrationEffect.createWaveform(wave.first, amplitudes, -1))
        }
    }
}

// MARK: - The band preview's style

/** The band preview's style (SETTINGS → BAND PREVIEW), read once and kept in step with changes. */
object BandFaceUi {
    private var loaded: Boolean = false
    var style: BandFaceStyle by mutableStateOf(BandFaceStyle())
        private set

    private fun store(context: Context): MagicStore? =
        runCatching { (context.applicationContext as? MagicMakerApp)?.store }.getOrNull()

    fun ensureLoaded(context: Context) {
        if (loaded) return
        val s = store(context) ?: return
        loaded = true
        style = s.getBandFaceStyle()
    }

    fun set(context: Context, next: BandFaceStyle) {
        loaded = true
        style = next
        store(context)?.saveBandFaceStyle(next)
    }
}

/** The style every band face is drawn in; a face that reads it follows SETTINGS → BAND PREVIEW. */
@Composable
fun rememberBandFaceStyle(): BandFaceStyle {
    val context = LocalContext.current
    remember(context) { BandFaceUi.ensureLoaded(context); 0 }
    return BandFaceUi.style
}

/**
 * Draw the band's face in [style]. [leds] are the five LEDs in hardware order (centre, top-right,
 * bottom-right, bottom-left, top-left), each a display colour or null when off. The dots style is
 * the plain face ([drawBandFace]); the others paint `BandFaceRender`'s grid, one rect a cell.
 */
fun DrawScope.drawStyledBandFace(leds: List<Color?>, style: BandFaceStyle, spill: Boolean = true) {
    fun led(k: Int): Color? = leds.getOrNull(k)
    val s: Float = size.minDimension
    // Cells of about three pixels, never more than the full face.
    val n: Int = (s / 3f).toInt().coerceIn(17, BandFaceRender.size)
    val img: IntArray = if (style.kind == BandFaceStyle.Kind.dots) IntArray(0) else BandFaceRender.render(
        List(5) { k -> led(k)?.let { BandFaceRender.Led(it.red.toDouble(), it.green.toDouble(), it.blue.toDouble()) } },
        style, n,
    )
    if (img.size != n * n * 3) {
        drawBandFace(tr = led(1), br = led(2), bl = led(3), tl = led(4), core = led(0), spill = spill)
        return
    }
    val ox: Float = (size.width - s) / 2f
    val oy: Float = (size.height - s) / 2f
    val cell: Float = s / n
    val cellSize = Size(cell + 0.6f, cell + 0.6f)   // a hair over, so no seams show between cells
    for (y in 0 until n) {
        for (x in 0 until n) {
            val i = (y * n + x) * 3
            val r = img[i]
            val g = img[i + 1]
            val b = img[i + 2]
            if (r == 0 && g == 0 && b == 0) continue
            drawRect(Color(r, g, b), topLeft = Offset(ox + x * cell, oy + y * cell), size = cellSize)
        }
    }
}

// SETTINGS → BAND DISPLAY / BAND PREVIEW lives in BandFacePreviewSettings.kt.
