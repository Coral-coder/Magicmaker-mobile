package com.magicmaker.android.core

import kotlin.math.floor

// How every band face in the app is drawn, chosen once for both themes (SETTINGS → BAND DISPLAY):
// the VFD theme's dot-matrix face, or the Standard theme's smooth face. Also the shared cache of
// band timelines for lists of packets, and the cells a dot-matrix face lights.
// Mirror of iOS BandDisplay.swift.

/** SETTINGS → BAND DISPLAY. */
enum class BandDisplayMode(val rawValue: String) {
    /** The VFD dot-matrix band: lit cells in true colour, in the BAND PREVIEW style. */
    dotMatrix("dots"),
    /** The Standard theme's smooth band face (the pale puck with its diffuser ring). */
    smooth("smooth");

    val id: String get() = rawValue

    val label: String
        get() = when (this) {
            dotMatrix -> "DOT MATRIX"
            smooth -> "SMOOTH"
        }

    companion object {
        fun from(raw: String?): BandDisplayMode? = values().firstOrNull { it.rawValue == raw }
    }
}

/**
 * The stored BAND DISPLAY choice ([CorePrefs.main] `band_display_mode` = "dots" / "smooth").
 *
 * Until the user picks one, the mode is what each theme showed before this setting existed: the
 * VFD theme draws the dot-matrix band unless its old switch BAND PREVIEW: STANDARD
 * (`vfd_band_preview_standard`) was on, and the Standard theme draws the smooth band. The first
 * explicit choice is stored and then holds in both themes.
 */
object BandDisplay {
    const val key: String = "band_display_mode"
    /** The switch this setting replaces (VFD theme: smooth band face at the top of the Lab). */
    const val legacyStandardBandKey: String = "vfd_band_preview_standard"
    /**
     * VFDSettings.themeKey and the VFD theme's raw value (kept as text: core does not see ui/).
     * On Android the theme is in [CorePrefs.ui] ("magicmaker_ui") under "ui_theme"; iOS: MMUITheme.
     */
    const val themeKey: String = "ui_theme"
    private const val vfdThemeRaw: String = "vfd"

    /** The mode in use. */
    val mode: BandDisplayMode
        get() = BandDisplayMode.from(CorePrefs.main.getString(key)) ?: inherited

    /** True once the user has picked a mode in SETTINGS. */
    val isChosen: Boolean
        get() = BandDisplayMode.from(CorePrefs.main.getString(key)) != null

    /** The mode while nothing is stored: what the theme on screen showed before the setting. */
    val inherited: BandDisplayMode
        get() {
            val theme = (CorePrefs.ui.getString(themeKey) ?: "").lowercase()
            if (theme == vfdThemeRaw) {
                return if (legacyStandardBand) BandDisplayMode.smooth else BandDisplayMode.dotMatrix
            }
            return BandDisplayMode.smooth
        }

    /** Store the user's choice (both themes follow it from now on). */
    fun set(mode: BandDisplayMode) {
        CorePrefs.main.putString(key, mode.rawValue)
    }

    val isSmooth: Boolean get() = mode == BandDisplayMode.smooth

    private val legacyStandardBand: Boolean
        get() = CorePrefs.main.getBoolean(legacyStandardBandKey) ?: false
}

/**
 * Band timelines by packet hex, kept between frames: lists of packets ask for the same ones over
 * and over, and building one runs the band's effect engine. Bounded; safe from any thread.
 */
object BandTimelineCache {
    private val lock = Any()
    private val made = HashMap<String, BandTimeline>()
    private val none = HashSet<String>()
    private const val maxMade: Int = 300
    private const val maxNone: Int = 3000

    /**
     * The timeline of `hex` (BandFrameGenerator.timeline(fromHex)), null when the packet has no
     * playable effect. Built once per hex.
     */
    fun timeline(hex: String): BandTimeline? {
        if (hex.isEmpty()) return null
        synchronized(lock) {
            made[hex]?.let { return it }
            if (none.contains(hex)) return null
        }
        val built = BandFrameGenerator.timeline(hex)
        synchronized(lock) {
            if (built != null) {
                if (made.size >= maxMade) made.clear()
                made[hex] = built
            } else {
                if (none.size >= maxNone) none.clear()
                none.add(hex)
            }
        }
        return built
    }

    /** Whether `hex` has an effect the band face can play. */
    fun plays(hex: String): Boolean = timeline(hex) != null

    /**
     * The five LEDs of `hex` at `time` (seconds), looping with `gapMs` of dark between plays; all
     * off without a playable effect.
     */
    fun leds(hex: String, time: Double, gapMs: Int = 600): List<BandRGB> {
        val tl = timeline(hex) ?: return List(5) { BandRGB.off }
        return leds(tl, time, gapMs)
    }

    fun leds(tl: BandTimeline, time: Double, gapMs: Int = 600): List<BandRGB> {
        val loop = maxOf(1, tl.totalMs + maxOf(0, gapMs)).toDouble()
        val ms = if (time.isNaN() || time.isInfinite()) 0 else Math.abs((time * 1000).rem(loop)).toInt()
        return tl.leds(ms)
    }
}

/**
 * The cells a dot-matrix band face lights: what the VFD theme draws for a face (VFDBandFace and
 * the LED discs of the dots style), as plain colours, so the Standard theme can draw the same
 * face out of round dots.
 */
object BandDotFace {
    /** A colour of the frame, each channel 0...255. */
    data class Dim(val r: Int, val g: Int, val b: Int)

    /**
     * The face as n * n * 3 values 0...255 (red, green, blue per cell, row by row; 0 0 0 = unlit)
     * for five LED colours (display colours 0...1, null = off) in `style`. A diffused style is
     * BandFaceRender's picture in the frame's six levels a channel; the dots style is five round
     * LEDs (an off one a dotted ring in `dim`). `outline` adds the Lab's rounded square in `dim`
     * round the face.
     */
    fun cells(leds: List<BandFaceRender.Led?>, style: BandFaceStyle, size: Int, dim: Dim, outline: Boolean): IntArray {
        val n = size
        if (n < 5 || n > 160) return IntArray(0)
        val out = IntArray(n * n * 3)
        fun put(x: Int, y: Int, r: Int, g: Int, b: Int) {
            if (x < 0 || y < 0 || x >= n || y >= n) return
            val i = (y * n + x) * 3
            out[i] = r
            out[i + 1] = g
            out[i + 2] = b
        }
        if (outline && n >= 16) {
            // VFDLabScreen.bandFace: the four sides less the corners, then the corner cells.
            val e = n - 1
            var k = 4
            while (k < n - 4) {
                put(k, 0, dim.r, dim.g, dim.b)
                put(k, e, dim.r, dim.g, dim.b)
                put(0, k, dim.r, dim.g, dim.b)
                put(e, k, dim.r, dim.g, dim.b)
                k += 1
            }
            val corners = listOf(2 to 1, 3 to 1, 1 to 2, 1 to 3)
            for ((dx, dy) in corners) {
                put(dx, dy, dim.r, dim.g, dim.b)
                put(e - dx, dy, dim.r, dim.g, dim.b)
                put(dx, e - dy, dim.r, dim.g, dim.b)
                put(e - dx, e - dy, dim.r, dim.g, dim.b)
            }
        }
        val five = ArrayList<BandFaceRender.Led?>(leds.take(5))
        while (five.size < 5) five.add(null)
        if (style.kind != BandFaceStyle.Kind.dots && n >= 8) {
            val img = BandFaceRender.render(five, style, n)
            if (img.size == n * n * 3) {
                // Six levels a channel, as VFDBandFace.draw lights the cells.
                fun q(v: Int): Int = (v * 5 + 127) / 255 * 51
                var i = 0
                while (i < img.size) {
                    val r = q(img[i])
                    val g = q(img[i + 1])
                    val b = q(img[i + 2])
                    if (r != 0 || g != 0 || b != 0) {
                        out[i] = r
                        out[i + 1] = g
                        out[i + 2] = b
                    }
                    i += 3
                }
                return out
            }
        }
        // Five round LEDs on the face's 3 x 3 spots (55 cells: 11-cell LEDs at 8, 22, 36).
        val led = if (n >= 50) 11 else if (n >= 25) 7 else if (n >= 17) 5 else 3
        val margin = n * 8 / 55
        val pitch = maxOf(led + 1, (n - led - 2 * margin) / 2)
        val m = (led - 1) / 2.0
        val rad = led / 2.0
        val limit = rad * rad - 0.5
        fun inDisc(i: Int, j: Int): Boolean {
            if (i < 0 || j < 0 || i >= led || j >= led) return false
            val di = i - m
            val dj = j - m
            return di * di + dj * dj <= limit
        }
        for ((z, spot) in BandLayout.spot.withIndex()) {
            val x0 = margin + spot.col * pitch
            val y0 = margin + spot.row * pitch
            val colour = five[z]
            for (j in 0 until led) {
                for (i in 0 until led) {
                    if (!inDisc(i, j)) continue
                    if (colour != null) {
                        put(x0 + i, y0 + j, unit(colour.r), unit(colour.g), unit(colour.b))
                    } else {
                        val edge = !inDisc(i + 1, j) || !inDisc(i - 1, j) || !inDisc(i, j + 1) || !inDisc(i, j - 1)
                        if (edge && (i + j) % 2 == 0) put(x0 + i, y0 + j, dim.r, dim.g, dim.b)
                    }
                }
            }
        }
        return out
    }

    private fun unit(v: Double): Int {
        if (v.isNaN() || v.isInfinite()) return 0
        val x = v * 255
        val r = if (x < 0) -floor(-x + 0.5) else floor(x + 0.5)
        return maxOf(0, minOf(255, r.toInt()))
    }
}
