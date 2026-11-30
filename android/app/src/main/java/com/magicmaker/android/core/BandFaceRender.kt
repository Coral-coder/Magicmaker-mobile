package com.magicmaker.android.core

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.roundToInt
import kotlin.math.sqrt

// Mirror of iOS BandFaceRender.swift.

/**
 * How the band preview is drawn: the five LEDs as plain dots, or spread through the puck the way
 * its diffuser does. The style, its amounts and the silhouette on the face are the user's choice
 * (SETTINGS → BAND PREVIEW) and are kept across launches (MagicStore keeps the map form).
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
    val silhouetteSize: Double = 0.5,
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
) {
    enum class Kind(val rawValue: Int, val label: String) {
        dots(0, "Five dots"), glow(1, "Soft glow"), ring(2, "Edge ring"), frosted(3, "Frosted face");

        companion object {
            fun from(raw: Int): Kind? = values().firstOrNull { it.rawValue == raw }
        }
    }

    enum class Silhouette(val rawValue: Int, val label: String) {
        none(0, "None"), classic(1, "Three circles"), custom(2, "My image");

        companion object {
            fun from(raw: Int): Silhouette? = values().firstOrNull { it.rawValue == raw }
        }
    }

    /** The style as plain values (the same keys the iPhone app stores). */
    fun toMap(): Map<String, Any> {
        val d = LinkedHashMap<String, Any>()
        d["kind"] = kind.rawValue; d["spread"] = spread; d["ring"] = ring; d["gain"] = gain
        d["sil"] = silhouette.rawValue; d["silOpacity"] = silhouetteOpacity; d["silSize"] = silhouetteSize
        d["stencil"] = stencil; d["invert"] = invert; d["cut"] = cut; d["hardness"] = hardness
        if (customMask.size == BandFaceRender.size * BandFaceRender.size) {
            d["mask"] = customMask.joinToString("") { "%02X".format(it and 0xFF) }
        }
        return d
    }

    companion object {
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
            num("silSize")?.let { s = s.copy(silhouetteSize = it) }
            (d["stencil"] as? Boolean)?.let { s = s.copy(stencil = it) }
            (d["invert"] as? Boolean)?.let { s = s.copy(invert = it) }
            num("cut")?.let { s = s.copy(cut = it) }
            num("hardness")?.let { s = s.copy(hardness = it) }
            (d["mask"] as? String)?.let { text ->
                val n = BandFaceRender.size * BandFaceRender.size
                if (text.length == n * 2) {
                    val mask = runCatching { List(n) { text.substring(it * 2, it * 2 + 2).toInt(16) } }.getOrNull()
                    if (mask != null) s = s.copy(customMask = mask)
                }
            }
            return s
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
        /** n*n silhouette coverage 0...1 (already scaled and placed). */
        val mask: FloatArray,
        /** n*n faint body tone (the unlit puck). */
        val body: FloatArray,
    )

    private val plans = HashMap<Int, Plan>()

    private fun clamp01(v: Double): Double = minOf(1.0, maxOf(0.0, v))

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
    private fun classic(size: Int, x: Double, y: Double, scale: Double): Double {
        val c = (size - 1) / 2.0
        val u = size / 360.0 * scale
        fun disc(px: Double, py: Double, r: Double): Double {
            val d = sqrt((x - px) * (x - px) + (y - py) * (y - py))
            return clamp01(r - d + 0.5)
        }
        return maxOf(disc(c, c + 10 * u, 34 * u), maxOf(disc(c - 32 * u, c - 28 * u, 21 * u), disc(c + 32 * u, c - 28 * u, 21 * u)))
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
        val sx = ((x - c) / scale * k + full).roundToInt()
        val sy = ((y - c) / scale * k + full).roundToInt()
        if (sx < 0 || sy < 0 || sx >= size || sy >= size) return 0.0
        return (mask[sy * size + sx] and 0xFF) / 255.0
    }

    private fun build(style: BandFaceStyle, n: Int): Plan {
        val weights = FloatArray(n * n * 5)
        val mask = FloatArray(n * n)
        val body = FloatArray(n * n)
        val centres = ledCentres(n)
        val half = n * 0.417
        val radius = n * 0.16
        val unit = n / 360.0
        val spread = 0.45 + 1.1 * clamp01(style.spread)
        val silScale = 0.55 + 0.9 * clamp01(style.silhouetteSize)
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
                mask[cell] = (m * inside).toFloat()
                body[cell] = (inside * 0.035).toFloat()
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
                        BandFaceStyle.Kind.frosted ->
                            (if (k == 0) 0.75 * gauss(x, y, centres[k], 60 * unit * spread)
                            else 0.95 * gauss(x, y, centres[k], 80 * unit * spread)) * inside
                    }
                    weights[cell * 5 + k] = w.toFloat()
                }
            }
        }
        return Plan(n, style, weights, mask, body)
    }

    /**
     * The face as n*n*3 values 0...255 (red, green, blue per cell, row by row) for five LED colours
     * (display colours 0...1, null = off). Empty for the dots style, which is drawn as discs.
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
            return maxOf(0, minOf(255, (x * 255).roundToInt()))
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
            if (style.silhouette != BandFaceStyle.Silhouette.none) {
                if (style.stencil) {
                    // A carving: the uncut part holds the light back, the cut lets it through.
                    val pass = 1 - t * (1 - p.mask[cell])
                    r *= pass; g *= pass; b *= pass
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
     * opaque, or - for a picture with no transparency - whatever is darker than the background.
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
        // Without transparency: the corners say what the background is.
        val corners = intArrayOf(0, w - 1, (h - 1) * w, h * w - 1)
        val background = corners.sumOf { pixels[it] } / 4
        val out = IntArray(n * n)
        val side = maxOf(w, h)
        for (yy in 0 until n) {
            for (xx in 0 until n) {
                val sx = xx * side / n - (side - w) / 2
                val sy = yy * side / n - (side - h) / 2
                if (sx < 0 || sy < 0 || sx >= w || sy >= h) continue
                val i = sy * w + sx
                out[yy * n + xx] = if (useAlpha) alpha[i] else minOf(255, abs(pixels[i] - background) * 3)
            }
        }
        return out.toList()
    }
}
