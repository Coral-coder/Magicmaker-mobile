package com.magicmaker.android.ui.vfd

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandFaceRender
import com.magicmaker.android.core.BandFaceStyle
import com.magicmaker.android.core.BandLayout
import com.magicmaker.android.core.BandRGB
import com.magicmaker.android.core.BandTimeline
import com.magicmaker.android.core.BandTimelineCache

/**
 * The Lab's band faces on the cell grid (the Lab's own copy of iOS VFDBandFace + the face helpers
 * of ios/MagicMaker/VFD/VFDLabScreen.swift): the five LEDs of a packet at a time from the shared
 * timeline cache, the diffused face of the chosen BandFaceStyle (SETTINGS → BAND PREVIEW) at any
 * size, and five LED discs for the dots style. In the VFD theme the band is always drawn as
 * dot-matrix cells (the iPhone's smooth SwiftUI embed has no counterpart here).
 */
internal object VFDLabFaces {
    /** The style every face is drawn in (the store keeps BandFaceStyle.current in step). */
    val style: BandFaceStyle get() = BandFaceStyle.current

    private val dark: List<VFDRGB?> = listOf(null, null, null, null, null)

    /** LED0..LED4 as (column, row) in the face's 3 x 3 spots (BandLayout: centre core, then the
     *  corners clockwise from top-right). */
    val zoneSpot: List<BandLayout.Spot> get() = BandLayout.spot

    /** Engine LED values as screen colours; null = off. */
    fun colours(leds: List<BandRGB>): List<VFDRGB?> {
        val out: ArrayList<VFDRGB?> = ArrayList(5)
        for (led in leds) {
            if (led.isOff) {
                out.add(null)
            } else {
                // As the LED looks on the band (perceived brightness, rich hue).
                val d: Triple<Double, Double, Double> = led.display()
                out.add(VFDRGB(unitRed = d.first, green = d.second, blue = d.third))
            }
        }
        while (out.size < 5) out.add(null)
        return out
    }

    /** The five LEDs of [hex] at [time], looping with a short dark gap; null = off. The timeline is
     *  built once per packet (BandTimelineCache); a packet the band does not play stays dark. */
    fun leds(hex: String, time: Double, gapMs: Int = 600): List<VFDRGB?> {
        if (hex.isEmpty()) return dark
        val tl: BandTimeline = BandTimelineCache.timeline(hex) ?: return dark
        return colours(BandTimelineCache.leds(tl, time, gapMs))
    }

    /** The five LEDs of timeline [tl] at [time] (null timeline: dark). */
    fun leds(tl: BandTimeline?, time: Double, gapMs: Int = 600): List<VFDRGB?> {
        if (tl == null) return dark
        return colours(BandTimelineCache.leds(tl, time, gapMs))
    }

    /** True when the band plays [hex] (so its face keeps moving). */
    fun plays(hex: String): Boolean = hex.isNotEmpty() && BandTimelineCache.plays(hex)

    /** Six levels a channel: the frame has a limited table of true colours. */
    internal fun quantize(v: Int): Int = (v * 5 + 127) / 255 * 51

    /** Draw the diffused face ([size] cells square) at (x, y) for five LED colours. Returns false
     *  for the dots style, which the caller draws as discs. */
    fun draw(fb: VFDFrameBuffer, x: Int, y: Int, leds: List<VFDRGB?>, style: BandFaceStyle,
             size: Int = BandFaceRender.size): Boolean {
        if (style.kind == BandFaceStyle.Kind.dots) return false
        val unit: ArrayList<BandFaceRender.Led?> = ArrayList(5)
        for (led in leds.take(5)) {
            unit.add(if (led == null) null else BandFaceRender.Led(led.r / 255.0, led.g / 255.0, led.b / 255.0))
        }
        while (unit.size < 5) unit.add(null)
        val n: Int = size
        val img: IntArray = BandFaceRender.render(unit, style, n)
        if (img.size != n * n * 3) return false
        var i = 0
        for (row in 0 until n) {
            for (col in 0 until n) {
                val r: Int = quantize(img[i])
                val g: Int = quantize(img[i + 1])
                val b: Int = quantize(img[i + 2])
                i += 3
                if (r == 0 && g == 0 && b == 0) continue
                fb.set(x + col, y + row, fb.rgb(VFDRGB(r, g, b)))
            }
        }
        return true
    }

    /** A band face [size] cells square at (x, y) playing [leds]: the diffused face of the chosen
     *  style, or five LED discs for the dots style. */
    fun smallFace(fb: VFDFrameBuffer, x: Int, y: Int, leds: List<VFDRGB?>, size: Int) {
        if (draw(fb, x, y, leds, style, size)) return
        val disc: Int = if (size >= 27) 7 else 5
        val step: Int = maxOf(1, (size - disc - 4) / 2)
        for ((z, spot) in zoneSpot.withIndex()) {
            val lx: Int = x + 2 + spot.col * step
            val ly: Int = y + 2 + spot.row * step
            val rgb: VFDRGB? = leds.getOrNull(z)
            if (rgb != null) {
                VFDW.led(fb, lx, ly, 0, size = disc, fill = rgb)
            } else {
                VFDW.led(fb, lx, ly, null, size = disc)
            }
        }
    }
}

/**
 * Plays one of the band's vibration patterns on the phone, pulse for pulse (lengths and strengths
 * from BandBlocks.buzzPulses), so a buzz can be felt before it is sent. The counterpart of iOS
 * BandBuzzPlayer.
 */
internal object VFDLabBuzz {
    /** The pattern's pulses as a vibrator waveform: (timings ms, amplitudes 0…255), one entry per
     *  pulse; a pulse of no strength is a pause. Empty for "no buzz". Pure (unit-tested). */
    fun waveform(pattern: Int): Pair<LongArray, IntArray> {
        val pulses: List<BandBlocks.BuzzPulse> = BandBlocks.buzzPulses(pattern)
        val timings: ArrayList<Long> = ArrayList()
        val levels: ArrayList<Int> = ArrayList()
        for (p in pulses) {
            if (p.ms <= 0) continue
            timings.add(p.ms.toLong())
            levels.add(if (p.strength > 0) minOf(255, maxOf(13, p.strength)) else 0)
        }
        if (levels.none { it > 0 }) return Pair(LongArray(0), IntArray(0))
        return Pair(timings.toLongArray(), levels.toIntArray())
    }

    /** Feel pattern [pattern] (1…11) now. Does nothing for "no buzz" or on a phone without a
     *  vibrator. */
    fun play(context: Context, pattern: Int) {
        val wave: Pair<LongArray, IntArray> = waveform(pattern)
        if (wave.first.isEmpty()) return
        runCatching {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            if (vibrator == null || !vibrator.hasVibrator()) return
            vibrator.cancel()
            if (vibrator.hasAmplitudeControl()) {
                vibrator.vibrate(VibrationEffect.createWaveform(wave.first, wave.second, -1))
            } else {
                // No strength control: on for a pulse, off for a pause. The waveform's first entry
                // is a wait, so a leading pulse gets a zero wait in front of it.
                val timings: ArrayList<Long> = ArrayList()
                var expectOff = true
                for (i in wave.first.indices) {
                    val off: Boolean = wave.second[i] == 0
                    if (off == expectOff) {
                        timings.add(wave.first[i])
                        expectOff = !expectOff
                    } else if (timings.isEmpty()) {
                        timings.add(0L)
                        timings.add(wave.first[i])
                        expectOff = true
                    } else {
                        timings[timings.size - 1] = timings[timings.size - 1] + wave.first[i]
                    }
                }
                vibrator.vibrate(VibrationEffect.createWaveform(timings.toLongArray(), -1))
            }
        }
    }
}
