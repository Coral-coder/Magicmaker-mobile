package com.magicmaker.android.core

import kotlin.math.pow

// What a MagicBand+ actually shows for a received `8301 … E9 <len> <body>` effect, frame by frame.
// Pure Kotlin/JVM port of ios/MagicMaker/Core/BandFrameGenerator.swift — the band's LED player on
// top of BandEngine. Checked frame-for-frame against the same firmware vectors as the Swift source
// (see BandEngineVectorsTest). No Android imports; safe on any JVM.

/** One LED colour exactly as the band's frames store it (linear 8-bit, full brightness). */
data class BandRGB(val r: Int, val g: Int, val b: Int) {

    val isOff: Boolean get() = r == 0 && g == 0 && b == 0

    val hex6: String get() = "%02x%02x%02x".format(r, g, b)

    /** The green the effect MEANT, 0..255, from the corrected value the LED is driven with. */
    private val intendedGreen: Double
        get() {
            if (g == 0) return 0.0
            val rb = maxOf(r, b).toDouble()
            val scale = if (rb >= g.toDouble()) 255.0 / rb else 1.0
            val v = minOf(255.0, g.toDouble() * scale)
            val c = GREEN_CURVE
            var i = 0
            while (i < 31 && c[i + 1] <= v) i += 1
            val span = c[i + 1] - c[i]
            val frac = if (span > 0) minOf(1.0, (v - c[i]) / span) else 0.0
            return minOf(255.0, (i.toDouble() + frac) * 8.0) / scale
        }

    /** How this LED value looks on the band, as display RGB 0..1 (green correction undone, eye-linear
     *  brightness, hue slightly deepened). Mirrors Swift `BandRGB.display`. */
    fun display(): Triple<Double, Double, Double> {
        val rr = r.toDouble()
        val gg = intendedGreen
        val bb = b.toDouble()
        val m = maxOf(rr, maxOf(gg, bb))
        if (m == 0.0) return Triple(0.0, 0.0, 0.0)
        val level = minOf(1.0, m / 255.0).pow(1.0 / 2.2)
        fun ch(v: Double): Double = (v / m).pow(1.15) * level
        return Triple(ch(rr), ch(gg), ch(bb))
    }

    companion object {
        val off = BandRGB(0, 0, 0)

        /** From six hex digits "rrggbb"; off for anything else. */
        fun fromHex6(s: CharSequence): BandRGB {
            val v: Long = (s.toString().toLongOrNull(16) ?: 0L) and 0xFFFFFFFFL
            return BandRGB(((v shr 16) and 0xFF).toInt(), ((v shr 8) and 0xFF).toInt(), (v and 0xFF).toInt())
        }

        // The band's green-channel correction (indexed by intended green >> 3).
        private val GREEN_CURVE = doubleArrayOf(
            0.0, 1.0, 1.0, 2.0, 3.0, 5.0, 7.0, 9.0, 12.0, 16.0, 20.0, 24.0, 29.0, 35.0, 41.0, 48.0,
            55.0, 63.0, 71.0, 80.0, 90.0, 100.0, 111.0, 122.0, 134.0, 147.0, 160.0, 174.0, 189.0, 204.0,
            220.0, 237.0, 255.0,
        )
    }
}

/** One frame: the five LEDs (LED0 … LED4) held for [durationMs]. */
data class BandFrame(val durationMs: Int, val leds: List<BandRGB>)

/** Everything the band plays for one received effect, in order. */
data class BandTimeline(
    /** Dark wait before the effect starts (body[0] & 0x3F, ×20 ms). */
    val preDelayMs: Int,
    /** The 30-frame main loop. */
    val main: List<BandFrame>,
    /** How many times the main loop plays. */
    val repeats: Int,
    /** The ramp to black after the last repeat. */
    val fade: List<BandFrame>,
    /** True when every frame is the band's own output (always, now that BandEngine models the whole
     *  light engine; kept so views can still flag an approximation should one ever be introduced). */
    val exact: Boolean,
) {
    val mainMs: Int get() = main.sumOf { maxOf(0, it.durationMs) }
    val fadeMs: Int get() = fade.sumOf { maxOf(0, it.durationMs) }
    val totalMs: Int get() = preDelayMs + mainMs * repeats + fadeMs

    /** True when some main frame differs from the first (the face moves, not just holds). */
    val animates: Boolean get() = main.any { it.leds != main.firstOrNull()?.leds }

    /** The five LEDs [ms] after the band received the packet: all off during the pre-delay and once
     *  the fade has ended (the band goes dark). */
    fun leds(atMs: Int): List<BandRGB> {
        val dark = List(5) { BandRGB.off }
        if (atMs < preDelayMs) return dark
        var t = atMs - preDelayMs
        val loop = mainMs
        if (loop > 0 && t < loop * repeats) {
            var r = t % loop
            for (f in main) {
                if (f.durationMs > 0) {
                    if (r < f.durationMs) return f.leds
                    r -= f.durationMs
                }
            }
            return main.lastOrNull()?.leds ?: dark
        }
        t -= loop * repeats
        for (f in fade) {
            if (f.durationMs > 0) {
                if (t < f.durationMs) return f.leds
                t -= f.durationMs
            }
        }
        return dark
    }
}

object BandFrameGenerator {
    /** The timeline for a whole packet (hex, any separators), or nil when it carries no E9 effect or
     *  the band ignores it. */
    fun timeline(fromHex: String): BandTimeline? {
        val effect = DisneyTlv.parse(HexUtils.canonicalHex(fromHex))?.effect ?: return null
        if (effect.truncated) return null   // a cut-short E9 is dropped by the band (band_receive: a record past the packet end is ignored)
        return timeline(effect.value)
    }

    /** The timeline for an E9 record's value bytes, or nil when the band ignores them. */
    fun timeline(body: ByteArray): BandTimeline? {
        val frames = BandEngine.render(body) ?: return null
        val b0 = body[0].toInt() and 0xFF
        val b1 = body[1].toInt() and 0xFF
        val repeats = if (b1 == 0) 1 else maxOf(1, b1 and 0x0F)
        return BandTimeline(
            preDelayMs = (b0 and 0x3F) * 20,
            main = frames.main,
            repeats = repeats,
            fade = frames.fade,
            exact = true,
        )
    }
}
