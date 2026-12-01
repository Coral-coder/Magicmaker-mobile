package com.magicmaker.android.core

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.sqrt

// Mirror of iOS BandFaceRender.swift.

/**
 * How the band preview is drawn: the five LEDs as plain dots, or spread through the puck the way
 * its diffuser does. The style, its amounts and the silhouette on the face are the user's choice
 * (SETTINGS → BAND PREVIEW) and are kept across launches (MagicStore keeps the map form under
 * "band.face.style.v1").
 */
data class BandFaceStyle(
    val kind: Kind = Kind.dots,
    /** How far each LED's light spreads, 0...1. */
    val spread: Double = 0.5,
    /** How wide the edge ring is, 0...1 (edge ring style). */
    val ring: Double = 0.5,
    /** Overall brightness of the glow, 0...1. */
    val gain: Double = 0.5,
    val silhouette: Silhouette = Silhouette.classic,
    /** 0 = the silhouette cannot be seen, 1 = solid. */
    val silhouetteOpacity: Double = 0.6,
    /** Size of the silhouette on the face, 0...1. */
    val silhouetteSize: Double = 0.25,
    /** The user's own silhouette: size x size coverage values (0 = clear, 255 = shape), or empty. */
    val customMask: List<Int> = emptyList(),
    /**
     * false: the shape is a lit emblem on the face. true: a STENCIL, like a carved pumpkin - light
     * only comes through where the stencil is cut.
     */
    val stencil: Boolean = false,
    /** Swap what is shape and what is not (which part is cut out / lit). */
    val invert: Boolean = false,
    /** Turns a soft picture into a hard-edged stencil: where the cut falls, 0...1 (0.5 = middle). */
    val cut: Double = 0.5,
    /** 0 = the picture as it is (soft edges), 1 = a hard two-tone stencil. */
    val hardness: Double = 0.0,
    /**
     * The user's picture in colour: size x size x 3 values (0...255), or empty. Its colours tint
     * the light that comes through it (PUCK style).
     */
    val customRGB: List<Int> = emptyList(),
    /** How much the picture's own colours tint the light, 0 (white light) ... 1 (full colour). */
    val tint: Double = 0.6,
    /** How strongly the centre LED backlights the artwork compared with the corners, 0...1. */
    val backlight: Double = 0.6,
    /**
     * The faint tone of the unlit puck. Off for a face that must be black wherever no light falls
     * Saved with the style ("body"); a style saved without it shows the body.
     */
    val showBody: Boolean = true,
) {
    enum class Kind(val rawValue: Int, val label: String) {
        dots(0, "Five dots"), glow(1, "Soft glow"), ring(2, "Edge ring"), frosted(3, "Frosted face"),
        puck(4, "Puck (ring + artwork)");

        companion object {
            fun from(raw: Int): Kind? = values().firstOrNull { it.rawValue == raw }
        }
    }

    enum class Silhouette(val rawValue: Int, val label: String) {
        none(0, "None"), classic(1, "Three circles"), custom(2, "My image"), rings(3, "Three rings");

        companion object {
            fun from(raw: Int): Silhouette? = values().firstOrNull { it.rawValue == raw }
        }
    }

    /**
     * The style as plain values (iOS `dictionary()`: the same keys the iPhone app stores). The mask
     * and the picture's colours go in as upper-case hex text ("mask", "rgb") where iOS keeps Data.
     */
    fun toMap(): Map<String, Any> {
        val d = LinkedHashMap<String, Any>()
        d["kind"] = kind.rawValue; d["spread"] = spread; d["ring"] = ring; d["gain"] = gain
        d["sil"] = silhouette.rawValue; d["silOpacity"] = silhouetteOpacity; d["silSize"] = silhouetteSize
        d["stencil"] = stencil; d["invert"] = invert; d["cut"] = cut; d["hardness"] = hardness
        d["tint"] = tint; d["backlight"] = backlight; d["body"] = showBody; d["sizeV"] = 2
        val cells = BandFaceRender.size * BandFaceRender.size
        if (customMask.size == cells) d["mask"] = hexOf(customMask)
        if (customRGB.size == cells * 3) d["rgb"] = hexOf(customRGB)
        return d
    }

    /**
     * The style as one line of text (iOS `packed()`, which is a binary property list there; no
     * watch reads it on Android, so this is a plain "key=value;…" line) — and back with
     * [BandFaceStyle.fromPacked].
     */
    fun packed(): String = toMap().entries.joinToString(";") { (k, v) -> "$k=$v" }

    companion object {
        private fun hexOf(values: List<Int>): String {
            val sb = StringBuilder(values.size * 2)
            val digits = "0123456789ABCDEF"
            for (v in values) { sb.append(digits[(v shr 4) and 0xF]); sb.append(digits[v and 0xF]) }
            return sb.toString()
        }

        private fun bytesOf(text: String, count: Int): List<Int>? {
            if (text.length != count * 2) return null
            val out = ArrayList<Int>(count)
            for (i in 0 until count) {
                val hi = Character.digit(text[i * 2], 16)
                val lo = Character.digit(text[i * 2 + 1], 16)
                if (hi < 0 || lo < 0) return null
                out.add((hi shl 4) or lo)
            }
            return out
        }

        /** A style from its plain values; anything missing or of the wrong type keeps its default. */
        fun fromMap(d: Map<String, Any?>): BandFaceStyle {
            var s = BandFaceStyle()
            fun num(key: String): Double? = (d[key] as? Number)?.toDouble()
            (d["kind"] as? Number)?.let { v -> Kind.from(v.toInt())?.let { s = s.copy(kind = it) } }
            num("spread")?.let { s = s.copy(spread = it) }
            num("ring")?.let { s = s.copy(ring = it) }
            num("gain")?.let { s = s.copy(gain = it) }
            (d["sil"] as? Number)?.let { v -> Silhouette.from(v.toInt())?.let { s = s.copy(silhouette = it) } }
            num("silOpacity")?.let { s = s.copy(silhouetteOpacity = it) }
            num("silSize")?.let { v ->
                // The size slider's range grew: an older saved value keeps the size it had.
                val version = (d["sizeV"] as? Number)?.toInt() ?: 1
                s = s.copy(silhouetteSize = if (version >= 2) v else minOf(1.0, maxOf(0.0, (0.05 + 0.9 * v) / 2.4)))
            }
            (d["stencil"] as? Boolean)?.let { s = s.copy(stencil = it) }
            (d["invert"] as? Boolean)?.let { s = s.copy(invert = it) }
            num("cut")?.let { s = s.copy(cut = it) }
            num("hardness")?.let { s = s.copy(hardness = it) }
            num("tint")?.let { s = s.copy(tint = it) }
            num("backlight")?.let { s = s.copy(backlight = it) }
            (d["body"] as? Boolean)?.let { s = s.copy(showBody = it) }
            val cells = BandFaceRender.size * BandFaceRender.size
            (d["mask"] as? String)?.let { text -> bytesOf(text, cells)?.let { s = s.copy(customMask = it) } }
            (d["rgb"] as? String)?.let { text -> bytesOf(text, cells * 3)?.let { s = s.copy(customRGB = it) } }
            return s
        }

        /** A style from [packed] text; null when the text is not one. */
        fun fromPacked(text: String): BandFaceStyle? {
            if (!text.contains("kind=")) return null
            val d = HashMap<String, Any?>()
            for (pair in text.split(";")) {
                val eq = pair.indexOf('=')
                if (eq <= 0) continue
                val key = pair.substring(0, eq)
                val value = pair.substring(eq + 1)
                d[key] = when (key) {
                    "mask", "rgb" -> value
                    "stencil", "invert", "body" -> value == "true"
                    "kind", "sil", "sizeV" -> value.toIntOrNull()
                    else -> value.toDoubleOrNull()
                }
            }
            return fromMap(d)
        }

        // The style in use, read once and shared by every face on screen (any thread). The app
        // sets it at start and whenever SETTINGS changes it (MagicStore.saveBandFaceStyle).
        private val currentLock = Any()
        private var cached: BandFaceStyle? = null

        /** The style in use (iOS `BandFaceStyle.current`). The default until one was set. */
        val current: BandFaceStyle
            get() = synchronized(currentLock) { cached ?: BandFaceStyle() }

        /**
         * Make `style` the one in use. Saving it is MagicStore.saveBandFaceStyle's job (which also
         * calls this), since core has no store of its own.
         */
        fun setCurrent(style: BandFaceStyle) {
            synchronized(currentLock) { cached = style }
        }
    }
}

/**
 * Draws the band's face as a grid of colours for a style. Pure maths: the weights of the five
 * LEDs on every cell are worked out once per style and reused for every frame.
 */
object BandFaceRender {
    /**
     * The full face is size x size cells (the VFD preview's own size); a silhouette picture is
     * kept at this size. Smaller faces (tiles, list rows) are rendered at their own size.
     */
    const val size: Int = 55

    /** One LED's display colour, each channel 0...1. */
    data class Led(val r: Double, val g: Double, val b: Double)

    private class Plan(
        val n: Int,
        val style: BandFaceStyle,
        /** n*n*5 weights: how much of LED k reaches each cell. */
        val weights: FloatArray,
        /**
         * n*n*5 weights of the LEDs seen DIRECTLY (no diffusing layer in the way): what shows
         * through a stencil's cut.
         */
        val direct: FloatArray,
        /** n*n silhouette coverage 0...1 (already scaled and placed). */
        val mask: FloatArray,
        /** n*n faint body tone (the unlit puck). */
        val body: FloatArray,
        /**
         * PUCK style: n*n*5 weights of the backlight behind the face, how much of the face
         * (inside the ring) each cell is, and the artwork's tint per cell (red, green, blue).
         */
        val back: FloatArray,
        val inner: FloatArray,
        val tint: FloatArray,
    )

    private val plans = HashMap<Int, Plan>()

    private fun clamp01(v: Double): Double = minOf(1.0, maxOf(0.0, v))

    /** Swift `rounded()`: to the nearest whole number, halves away from zero. */
    private fun rounded(v: Double): Int = if (v < 0) -floor(-v + 0.5).toInt() else floor(v + 0.5).toInt()

    /** LED centres in cells: centre, top-right, bottom-right, bottom-left, top-left. */
    private fun ledCentres(size: Int): List<Pair<Double, Double>> {
        val c = (size - 1) / 2.0
        val off = size * 0.264
        return listOf(c to c, (c + off) to (c - off), (c + off) to (c + off), (c - off) to (c + off), (c - off) to (c - off))
    }

    /** Signed distance to the puck's rounded square (negative inside), in cells. */
    private fun puckDistance(size: Int, x: Double, y: Double, half: Double, radius: Double): Double {
        val c = (size - 1) / 2.0
        val dx = maxOf(abs(x - c) - (half - radius), 0.0)
        val dy = maxOf(abs(y - c) - (half - radius), 0.0)
        return sqrt(dx * dx + dy * dy) - radius
    }

    /** The three-circle silhouette: coverage 0...1 at a cell, for a scale (1 = default size). */
    private fun classic(size: Int, x: Double, y: Double, scale: Double, shrink: Double = 0.0): Double {
        val c = (size - 1) / 2.0
        val u = size / 360.0 * scale
        fun disc(px: Double, py: Double, r: Double): Double {
            val d = sqrt((x - px) * (x - px) + (y - py) * (y - py))
            return clamp01(r - d + 0.5)
        }
        return maxOf(
            disc(c, c + 10 * u, 34 * u - shrink),
            maxOf(disc(c - 32 * u, c - 28 * u, 21 * u - shrink), disc(c + 32 * u, c - 28 * u, 21 * u - shrink)),
        )
    }

    /**
     * The user's mask (kept at the full size) sampled at a cell of an n-cell face, for a scale
     * about the centre.
     */
    private fun custom(n: Int, mask: List<Int>, x: Double, y: Double, scale: Double): Double {
        if (mask.size != size * size) return 0.0
        val c = (n - 1) / 2.0
        val full = (size - 1) / 2.0
        val k = size.toDouble() / n
        val sx = rounded((x - c) / scale * k + full)
        val sy = rounded((y - c) / scale * k + full)
        if (sx < 0 || sy < 0 || sx >= size || sy >= size) return 0.0
        return (mask[sy * size + sx] and 0xFF) / 255.0
    }

    private fun build(style: BandFaceStyle, n: Int): Plan {
        val weights = FloatArray(n * n * 5)
        val direct = FloatArray(n * n * 5)
        val back = FloatArray(n * n * 5)
        val inner = FloatArray(n * n)
        val tint = FloatArray(n * n * 3) { 1f }
        val hasColour = style.silhouette == BandFaceStyle.Silhouette.custom &&
            style.customRGB.size == size * size * 3
        val tintAmount = clamp01(style.tint)
        val centreShare = clamp01(style.backlight)
        val mask = FloatArray(n * n)
        val body = FloatArray(n * n)
        val centres = ledCentres(n)
        val half = n * 0.417
        val radius = n * 0.16
        val unit = n / 360.0
        val spread = 0.45 + 1.1 * clamp01(style.spread)
        val silScale = 0.5 + 2.4 * clamp01(style.silhouetteSize)
        val ringWidth = (10.0 + 40.0 * clamp01(style.ring)) * unit
        fun gauss(x: Double, y: Double, p: Pair<Double, Double>, sigma: Double): Double {
            val d2 = (x - p.first) * (x - p.first) + (y - p.second) * (y - p.second)
            return exp(-d2 / (2 * sigma * sigma))
        }
        for (yy in 0 until n) {
            for (xx in 0 until n) {
                val x = xx.toDouble()
                val y = yy.toDouble()
                val cell = yy * n + xx
                val d = puckDistance(n, x, y, half, radius)
                val inside = clamp01(0.5 - d)
                var m = when (style.silhouette) {
                    BandFaceStyle.Silhouette.none -> 0.0
                    BandFaceStyle.Silhouette.classic -> classic(n, x, y, silScale)
                    // The outline of the three circles: the shape less a slightly smaller one.
                    BandFaceStyle.Silhouette.rings ->
                        maxOf(0.0, classic(n, x, y, silScale) - classic(n, x, y, silScale, maxOf(1.6, n * 0.035)))
                    BandFaceStyle.Silhouette.custom -> custom(n, style.customMask, x, y, silScale * 0.9)
                }
                if (style.silhouette != BandFaceStyle.Silhouette.none) {
                    // Stencil cut: push the coverage towards two tones around the cut level.
                    val h = clamp01(style.hardness)
                    if (h > 0) {
                        val steep = 1 + 40 * h * h
                        m = clamp01((m - minOf(0.98, maxOf(0.02, 1 - style.cut))) * steep + 0.5)
                    }
                    if (style.invert) m = 1 - m
                }
                if (style.kind == BandFaceStyle.Kind.puck) {
                    // The face is what lies inside the ring.
                    inner[cell] = clamp01((-d - ringWidth) / 1.6).toFloat()
                    if (hasColour) {
                        val silK = silScale * 0.9
                        val full = (size - 1) / 2.0
                        val c0 = (n - 1) / 2.0
                        val kk = size.toDouble() / n
                        val sx = rounded((x - c0) / silK * kk + full)
                        val sy = rounded((y - c0) / silK * kk + full)
                        if (sx >= 0 && sy >= 0 && sx < size && sy < size) {
                            val i = (sy * size + sx) * 3
                            val cr = (style.customRGB[i] and 0xFF).toDouble()
                            val cg = (style.customRGB[i + 1] and 0xFF).toDouble()
                            val cb = (style.customRGB[i + 2] and 0xFF).toDouble()
                            val top = maxOf(1.0, maxOf(cr, maxOf(cg, cb)))
                            // The colour as a filter: its brightest channel passes everything.
                            tint[cell * 3] = (1 - tintAmount * (1 - cr / top)).toFloat()
                            tint[cell * 3 + 1] = (1 - tintAmount * (1 - cg / top)).toFloat()
                            tint[cell * 3 + 2] = (1 - tintAmount * (1 - cb / top)).toFloat()
                        }
                    }
                }
                mask[cell] = (m * inside).toFloat()
                body[cell] = if (style.showBody) (inside * 0.035).toFloat() else 0f
                for (k in 0 until 5) {
                    val w: Double = when (style.kind) {
                        BandFaceStyle.Kind.dots -> 0.0
                        BandFaceStyle.Kind.glow ->
                            (gauss(x, y, centres[k], 46 * unit * spread) + 0.9 * gauss(x, y, centres[k], 14 * unit)) * inside
                        BandFaceStyle.Kind.ring ->
                            if (k == 0) {
                                // The centre LED lights the middle of the face (and the silhouette on it).
                                0.55 * gauss(x, y, centres[0], 40 * unit * spread) * inside
                            } else {
                                // The corners feed a band of light just inside the edge.
                                val band = clamp01((d + ringWidth) / 2.0) * clamp01(0.5 - d)
                                1.7 * band * gauss(x, y, centres[k], 95 * unit * spread)
                            }
                        BandFaceStyle.Kind.puck ->
                            // The corners feed a wide band of light round the edge; the colours run
                            // into each other along it.
                            if (k > 0) {
                                val band = clamp01((d + ringWidth) / 1.6) * clamp01(0.5 - d)
                                1.9 * band * gauss(x, y, centres[k], 105 * unit * spread)
                            } else 0.0
                        BandFaceStyle.Kind.frosted ->
                            (if (k == 0) 0.75 * gauss(x, y, centres[k], 60 * unit * spread)
                            else 0.95 * gauss(x, y, centres[k], 80 * unit * spread)) * inside
                    }
                    weights[cell * 5 + k] = w.toFloat()
                    if (style.kind == BandFaceStyle.Kind.puck) {
                        // Behind the face: mostly the centre LED, with the corners spilling in.
                        back[cell * 5 + k] = (
                            if (k == 0) (0.35 + 1.25 * centreShare) * gauss(x, y, centres[0], 78 * unit * spread)
                            else (0.75 - 0.5 * centreShare) * gauss(x, y, centres[k], 70 * unit * spread)
                            ).toFloat()
                    }
                    // Seen through a cut: the LED itself, tight and bright, with a little bloom.
                    direct[cell * 5 + k] =
                        ((1.5 * gauss(x, y, centres[k], 17 * unit) + 0.35 * gauss(x, y, centres[k], 46 * unit)) * inside).toFloat()
                }
            }
        }
        return Plan(n, style, weights, direct, mask, body, back, inner, tint)
    }

    /**
     * The face as n*n*3 values 0...255 (red, green, blue per cell, row by row) for five LED colours
     * (display colours 0...1, null = off). Empty for the dots style, which is drawn as discs.
     * The plan of weights is cached per size (up to 8 sizes) and rebuilt when the style changes.
     */
    fun render(leds: List<Led?>, style: BandFaceStyle, size: Int = BandFaceRender.size): IntArray {
        val n = size
        if (style.kind == BandFaceStyle.Kind.dots || leds.size < 5 || n < 8 || n > 160) return IntArray(0)
        val p: Plan = synchronized(plans) {
            val have = plans[n]
            if (have != null && have.style == style) have
            else {
                if (plans.size > 8) plans.clear()
                build(style, n).also { plans[n] = it }
            }
        }
        val out = IntArray(n * n * 3)
        val lr = FloatArray(5)
        val lg = FloatArray(5)
        val lb = FloatArray(5)
        for (k in 0 until 5) {
            val c = leds[k] ?: continue
            lr[k] = c.r.toFloat(); lg[k] = c.g.toFloat(); lb[k] = c.b.toFloat()
        }
        val gain = (0.7 + 1.8 * clamp01(style.gain)).toFloat()
        val t = clamp01(style.silhouetteOpacity).toFloat()
        fun tone(v: Float): Int {
            val x = 1 - exp((-v * gain).toDouble()).toFloat()
            return maxOf(0, minOf(255, rounded((x * 255).toDouble())))
        }
        for (cell in 0 until n * n) {
            var r = p.body[cell]
            var g = p.body[cell]
            var b = p.body[cell]
            val base = cell * 5
            for (k in 0 until 5) {
                val w = p.weights[base + k]
                if (w == 0f) continue
                r += w * lr[k]; g += w * lg[k]; b += w * lb[k]
            }
            if (style.kind == BandFaceStyle.Kind.puck) {
                // The face: opaque except where the artwork lets the backlight through. The layer's
                // opacity says how much still glows through the plain face.
                var br = 0f
                var bg = 0f
                var bb = 0f
                for (k in 0 until 5) {
                    val w = p.back[base + k]
                    if (w == 0f) continue
                    br += w * lr[k]; bg += w * lg[k]; bb += w * lb[k]
                }
                val art = if (style.silhouette == BandFaceStyle.Silhouette.none) 0f else p.mask[cell]
                val pass = (art + (1 - art) * (1 - t)) * p.inner[cell]
                r += br * pass * p.tint[cell * 3]
                g += bg * pass * p.tint[cell * 3 + 1]
                b += bb * pass * p.tint[cell * 3 + 2]
            } else if (style.silhouette != BandFaceStyle.Silhouette.none) {
                if (style.stencil) {
                    // The face is a LAYER over the LEDs with the shape CUT into it. Through the
                    // layer the light arrives spread out and held back by the layer's opacity;
                    // through the cut the LEDs are seen directly.
                    var dr = 0f
                    var dg = 0f
                    var db = 0f
                    for (k in 0 until 5) {
                        val w = p.direct[base + k]
                        if (w == 0f) continue
                        dr += w * lr[k]; dg += w * lg[k]; db += w * lb[k]
                    }
                    val cut = p.mask[cell]
                    val through = (1 - t) * (1 - cut)
                    r = r * through + cut * (dr + 0.35f * r)
                    g = g * through + cut * (dg + 0.35f * g)
                    b = b * through + cut * (db + 0.35f * b)
                } else {
                    // An emblem on the face, lit by the centre LED.
                    val m = p.mask[cell] * t
                    if (m > 0) {
                        r = r * (1 - m) + m * lr[0] * 1.1f
                        g = g * (1 - m) + m * lg[0] * 1.1f
                        b = b * (1 - m) + m * lb[0] * 1.1f
                    }
                }
            }
            out[cell * 3] = tone(r); out[cell * 3 + 1] = tone(g); out[cell * 3 + 2] = tone(b)
        }
        return out
    }

    /**
     * A size x size coverage mask from a greyscale picture (`pixels`: w*h values, 0 = black) and
     * its alpha (`alpha`, same size, or empty when the picture has none): the shape is whatever is
     * opaque, or - for a picture with no transparency - its brightness (bright = lets light through).
     */
    fun mask(pixels: IntArray, alpha: IntArray, width: Int, height: Int): List<Int> {
        val n = size
        val w = width
        val h = height
        if (w <= 0 || h <= 0 || pixels.size < w * h) return emptyList()
        var useAlpha = false
        if (alpha.size >= w * h) {
            var lo = 255
            for (i in 0 until w * h) if (alpha[i] < lo) lo = alpha[i]
            useAlpha = lo < 250
        }
        val out = IntArray(n * n)
        val side = maxOf(w, h)
        for (yy in 0 until n) {
            for (xx in 0 until n) {
                val sx = xx * side / n - (side - w) / 2
                val sy = yy * side / n - (side - h) / 2
                if (sx < 0 || sy < 0 || sx >= w || sy >= h) continue
                val i = sy * w + sx
                // Any picture: its bright parts let light through (INVERT swaps that).
                out[yy * n + xx] = if (useAlpha) alpha[i] else pixels[i]
            }
        }
        return out.toList()
    }

    /** A picture's colours at the face's own size: size x size x 3 values from `rgb` (w*h*3). */
    fun colours(rgb: IntArray, width: Int, height: Int): List<Int> {
        val n = size
        val w = width
        val h = height
        if (w <= 0 || h <= 0 || rgb.size < w * h * 3) return emptyList()
        val out = IntArray(n * n * 3)
        val side = maxOf(w, h)
        for (yy in 0 until n) {
            for (xx in 0 until n) {
                val sx = xx * side / n - (side - w) / 2
                val sy = yy * side / n - (side - h) / 2
                if (sx < 0 || sy < 0 || sx >= w || sy >= h) continue
                val i = (sy * w + sx) * 3
                val o = (yy * n + xx) * 3
                out[o] = rgb[i]; out[o + 1] = rgb[i + 1]; out[o + 2] = rgb[i + 2]
            }
        }
        return out.toList()
    }
}
