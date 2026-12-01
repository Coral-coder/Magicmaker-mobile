package com.magicmaker.android.core

import kotlin.math.floor
import kotlin.math.ln

// The capture map's heatmap: where packets were heard, weighted by how many (PACKETS) or by how
// strong (SIGNAL), as plain numbers both map renderings share — the street map draws one
// translucent circle per heat cell, the VFD dot-matrix plot shades its cells behind the pins.
// Mirror of iOS MapHeat.swift (its selfCheck is MapHeatTest on Android).

/** One heat cell: every logged position that falls in the same ~11 m square. */
data class MapHeatCell(
    /** "latCell,lngCell" at `MapHeat.cellScale`. */
    val key: String,
    /** Centre of the square. */
    val lat: Double,
    val lng: Double,
    /** Packets heard in the square. */
    val count: Int,
    /** Strongest RSSI heard in the square, dBm. */
    val bestRssi: Int,
    /** Sum of every RSSI heard in the square (mean = sumRssi / count). */
    val sumRssi: Int,
) {
    val meanRssi: Double get() = if (count > 0) sumRssi.toDouble() / count.toDouble() else -100.0
}

/** What the heat stands for. */
enum class MapHeatMetric(val rawValue: String) {
    /** How many packets were heard in a cell. */
    packets("packets"),
    /** How strong the strongest packet heard in a cell was. */
    signal("signal");

    val label: String
        get() = when (this) {
            packets -> "PACKETS"
            signal -> "SIGNAL"
        }

    companion object {
        fun from(raw: String?): MapHeatMetric? = values().firstOrNull { it.rawValue == raw }
    }
}

/** How far one heat cell spreads on the map. */
enum class MapHeatRadius(val rawValue: String) {
    small("small"),
    medium("medium"),
    large("large");

    val label: String
        get() = when (this) {
            small -> "SMALL"
            medium -> "MEDIUM"
            large -> "LARGE"
        }

    /** Radius of a cell's circle on the ground, metres. */
    val meters: Double
        get() = when (this) {
            small -> 8.0
            medium -> 15.0
            large -> 30.0
        }

    companion object {
        fun from(raw: String?): MapHeatRadius? = values().firstOrNull { it.rawValue == raw }
    }
}

/**
 * The map's preferences, shared by both themes ([CorePrefs.main] keys — the same names as the
 * iPhone app's UserDefaults keys — and their defaults). The setters are Android's (iOS writes
 * the keys with @AppStorage from its views).
 */
object MapPrefs {
    /** 0 CAPTURES, 1 TRANSMITTERS, 2 BOTH. */
    const val modeKey: String = "map_mode"
    const val heatOnKey: String = "map_heat_on"
    const val pinsOnKey: String = "map_pins_on"
    const val heatByKey: String = "map_heat_by"
    const val heatRadiusKey: String = "map_heat_radius"
    /** VFD theme: show the street map inside the DIAG map section instead of the dot plot. */
    const val standardMapKey: String = "vfd_map_standard"
    /**
     * The VFD theme's old switch for the smooth band face in the Lab. SETTINGS → BAND DISPLAY
     * (BandDisplay) replaced it and reads this key only until the user picks a mode there.
     */
    const val standardBandKey: String = "vfd_band_preview_standard"
    /** The DIAG tab's MAP section is folded. */
    const val diagMapCollapsedKey: String = "diag_map_collapsed"

    const val heatOnDefault: Boolean = true
    const val pinsOnDefault: Boolean = true

    private fun bool(key: String, fallback: Boolean): Boolean = CorePrefs.main.getBoolean(key) ?: fallback

    var mode: Int
        get() {
            val raw = CorePrefs.main.getInt(modeKey) ?: 0
            return if (raw in 0..2) raw else 0
        }
        set(value) = CorePrefs.main.putInt(modeKey, if (value in 0..2) value else 0)

    var heatOn: Boolean
        get() = bool(heatOnKey, heatOnDefault)
        set(value) = CorePrefs.main.putBoolean(heatOnKey, value)
    var pinsOn: Boolean
        get() = bool(pinsOnKey, pinsOnDefault)
        set(value) = CorePrefs.main.putBoolean(pinsOnKey, value)
    var standardMap: Boolean
        get() = bool(standardMapKey, false)
        set(value) = CorePrefs.main.putBoolean(standardMapKey, value)
    var standardBand: Boolean
        get() = bool(standardBandKey, false)
        set(value) = CorePrefs.main.putBoolean(standardBandKey, value)
    var diagMapCollapsed: Boolean
        get() = bool(diagMapCollapsedKey, false)
        set(value) = CorePrefs.main.putBoolean(diagMapCollapsedKey, value)

    var heatBy: MapHeatMetric
        get() = MapHeatMetric.from(CorePrefs.main.getString(heatByKey)) ?: MapHeatMetric.packets
        set(value) = CorePrefs.main.putString(heatByKey, value.rawValue)

    var heatRadius: MapHeatRadius
        get() = MapHeatRadius.from(CorePrefs.main.getString(heatRadiusKey)) ?: MapHeatRadius.medium
        set(value) = CorePrefs.main.putString(heatRadiusKey, value.rawValue)
}

object MapHeat {
    /** Heat cells are 1e-4 degree squares (about 11 m north-south). */
    const val cellScale: Double = 1e4
    /** At most this many cells are kept (the heaviest by packet count). */
    const val maxCells: Int = 800
    /** Colour steps of the VFD plot's shading (a frame has a limited table of true colours). */
    const val levels: Int = 8

    /** A colour, each channel 0...255. */
    data class RGB(val r: Int, val g: Int, val b: Int)

    /** A heat spot of the VFD plot: its plot cell (column, row) and weight 0...1. */
    data class Spot(val c: Int, val r: Int, val weight: Double)

    /** iOS MapMath.isPlottable: false for NaN, the (0, 0) no-fix placeholder and anything off the globe. */
    fun isPlottable(lat: Double, lng: Double): Boolean {
        if (lat.isNaN() || lng.isNaN()) return false
        if (lat == 0.0 && lng == 0.0) return false
        if (lat < -90.0 || lat > 90.0) return false
        if (lng < -180.0 || lng > 180.0) return false
        return true
    }

    /** iOS MapMath.roundToInt (Kotlin `Double.roundToInt()`, with NaN giving 0). */
    fun roundToInt(value: Double): Int {
        if (value.isNaN()) return 0
        if (value >= 2_147_483_647.0) return Int.MAX_VALUE
        if (value <= -2_147_483_648.0) return Int.MIN_VALUE
        val fl = floor(value)
        return (if (value - fl >= 0.5) fl + 1 else fl).toInt()
    }

    /** Swift `rounded()`: nearest, halves away from zero. */
    private fun rounded(v: Double): Double = if (v < 0) -floor(-v + 0.5) else floor(v + 0.5)

    // MARK: - Builder

    /** Collects logged positions one at a time; feed it the rows of the capture logs. */
    class Builder {
        private val slots = HashMap<String, Int>()
        private val latCells = ArrayList<Int>()
        private val lngCells = ArrayList<Int>()
        private val counts = ArrayList<Int>()
        private val bests = ArrayList<Int>()
        private val sums = ArrayList<Int>()

        fun add(lat: Double, lng: Double, rssi: Int) {
            if (!isPlottable(lat, lng)) return
            val latCell = roundToInt(lat * cellScale)
            val lngCell = roundToInt(lng * cellScale)
            val key = "$latCell,$lngCell"
            // An RSSI that is not a plausible dBm reading counts as the weakest one.
            val signal = if (rssi < 0 && rssi >= -127) rssi else -127
            val slot = slots[key]
            if (slot != null) {
                counts[slot] = counts[slot] + 1
                sums[slot] = sums[slot] + signal
                if (signal > bests[slot]) bests[slot] = signal
            } else {
                slots[key] = counts.size
                latCells.add(latCell)
                lngCells.add(lngCell)
                counts.add(1)
                bests.add(signal)
                sums.add(signal)
            }
        }

        /**
         * The cells by packet count, most first (equal counts in the order first heard), capped
         * at `MapHeat.maxCells`.
         */
        fun build(): List<MapHeatCell> {
            val order = counts.indices.sortedWith { a, b ->
                if (counts[a] != counts[b]) counts[b].compareTo(counts[a]) else a.compareTo(b)
            }
            return order.take(maxCells).map { slot ->
                MapHeatCell(
                    key = "${latCells[slot]},${lngCells[slot]}",
                    lat = latCells[slot].toDouble() / cellScale,
                    lng = lngCells[slot].toDouble() / cellScale,
                    count = counts[slot],
                    bestRssi = bests[slot],
                    sumRssi = sums[slot],
                )
            }
        }
    }

    // MARK: - Weights

    /**
     * A cell's raw strength before normalising. PACKETS: log(1 + count), so one very busy spot
     * does not flatten every other. SIGNAL: (best RSSI + 100), at least 1: -100 dBm and weaker
     * is 1, -40 dBm is 60.
     */
    fun strength(cell: MapHeatCell, by: MapHeatMetric): Double = when (by) {
        MapHeatMetric.packets -> ln(1.0 + maxOf(0, cell.count).toDouble())
        MapHeatMetric.signal -> maxOf(1, cell.bestRssi + 100).toDouble()
    }

    /**
     * One weight per cell, 0...1, normalised to the strongest cell (which gets 1). Empty in,
     * empty out; when nothing has any strength every weight is 0.
     */
    fun weights(cells: List<MapHeatCell>, by: MapHeatMetric): List<Double> {
        val raw = ArrayList<Double>(cells.size)
        var top = 0.0
        for (cell in cells) {
            val s = strength(cell, by)
            val v = if (!s.isNaN() && !s.isInfinite() && s > 0) s else 0.0
            raw.add(v)
            if (v > top) top = v
        }
        if (!(top > 0)) return List(cells.size) { 0.0 }
        return raw.map { minOf(1.0, maxOf(0.0, it / top)) }
    }

    // MARK: - Colour

    private fun finite(v: Double): Boolean = !v.isNaN() && !v.isInfinite()

    /**
     * The heat colour of weight t (0...1): blue, green, yellow, red, in straight lines between
     * them. Channels 0...255.
     */
    fun color(t: Double): RGB {
        val x = if (finite(t)) minOf(1.0, maxOf(0.0, t)) else 0.0
        val r: Double
        val g: Double
        val b: Double
        if (x < 1.0 / 3.0) {
            val k = x * 3.0
            r = 0.0; g = k; b = 1.0 - k
        } else if (x < 2.0 / 3.0) {
            val k = (x - 1.0 / 3.0) * 3.0
            r = k; g = 1.0; b = 0.0
        } else {
            val k = (x - 2.0 / 3.0) * 3.0
            r = 1.0; g = 1.0 - k; b = 0.0
        }
        return RGB(channel(r), channel(g), channel(b))
    }

    private fun channel(v: Double): Int = rounded(minOf(1.0, maxOf(0.0, v)) * 255.0).toInt()

    /** The colour step of weight w: 0 = no heat (nothing is drawn), else 1...levels. */
    fun level(w: Double, levels: Int = MapHeat.levels): Int {
        if (!finite(w) || w <= 0.02 || levels <= 0) return 0
        val x = minOf(1.0, w)
        val step = 1 + rounded(x * (levels - 1).toDouble()).toInt()
        return minOf(maxOf(step, 1), levels)
    }

    /**
     * The colour of step `level` (1...levels) as the VFD plot shades it: the heat colour of that
     * step's weight, dimmed so the pins drawn over it stay readable (low steps dimmer).
     */
    fun levelColor(level: Int, levels: Int = MapHeat.levels): RGB {
        val top = maxOf(1, levels)
        val step = minOf(maxOf(level, 1), top)
        val t = if (top > 1) (step - 1).toDouble() / (top - 1).toDouble() else 1.0
        val c = color(t)
        val gain = 0.40 + 0.35 * t
        return RGB(rounded(c.r * gain).toInt(), rounded(c.g * gain).toInt(), rounded(c.b * gain).toInt())
    }

    // MARK: - Raster (the VFD plot)

    /**
     * The heat of a width x height plot as colour steps, row by row (0 = none): each spot (plot
     * cell column / row and weight) spreads over `radius` cells, fading to nothing at the rim
     * (1 - (d / radius)^2); where spots overlap the stronger one wins.
     */
    fun raster(width: Int, height: Int, spots: List<Spot>, radius: Int, levels: Int = MapHeat.levels): IntArray {
        val w = maxOf(0, width)
        val h = maxOf(0, height)
        if (w == 0 || h == 0) return IntArray(0)
        val heat = DoubleArray(w * h)
        val rad = minOf(maxOf(radius, 1), 64)
        val reach = rad.toDouble() + 0.5
        val reach2 = reach * reach
        for (spot in spots) {
            val weight = spot.weight
            if (!finite(weight) || weight <= 0) continue
            if (spot.c < -rad || spot.c >= w + rad || spot.r < -rad || spot.r >= h + rad) continue
            for (dy in -rad..rad) {
                val y = spot.r + dy
                if (y < 0 || y >= h) continue
                for (dx in -rad..rad) {
                    val x = spot.c + dx
                    if (x < 0 || x >= w) continue
                    val d2 = (dx * dx + dy * dy).toDouble()
                    if (d2 < reach2) {
                        val v = weight * (1.0 - d2 / reach2)
                        val i = y * w + x
                        if (v > heat[i]) heat[i] = v
                    }
                }
            }
        }
        return IntArray(w * h) { minOf(255, maxOf(0, level(heat[it], levels))) }
    }
}
