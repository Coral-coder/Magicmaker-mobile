package com.magicmaker.android.ui

import com.magicmaker.android.core.MapHeat
import com.magicmaker.android.core.MapHeatCell
import com.magicmaker.android.core.MapHeatMetric
import com.magicmaker.android.core.MapHeatRadius
import kotlin.math.roundToInt

// The street map's heatmap, the part without any Android class (unit-tested): which cells become
// circles, in which order, in which colour. iOS: MapScreen.swift (heatSpots, mapHeatColor).

/** One heat circle of the street map. */
internal data class MapHeatSpot(val lat: Double, val lng: Double, val weight: Double)

/** At most this many heat circles are drawn on the street map (the heaviest cells). */
internal const val MAP_HEAT_CIRCLE_LIMIT: Int = 400

/**
 * The heat cells with any weight, the heaviest [limit], lightest first so the strongest circles
 * are drawn last (on top). iOS MapScreenCanvas.heatSpots.
 */
internal fun mapHeatSpots(cells: List<MapHeatCell>, by: MapHeatMetric, limit: Int = MAP_HEAT_CIRCLE_LIMIT): List<MapHeatSpot> {
    val weights: List<Double> = MapHeat.weights(cells, by)
    val out = ArrayList<MapHeatSpot>()
    cells.forEachIndexed { i, cell ->
        val w: Double = weights.getOrElse(i) { 0.0 }
        if (w > 0.02) out.add(MapHeatSpot(cell.lat, cell.lng, w))
    }
    return out.sortedByDescending { it.weight }.take(maxOf(0, limit)).reversed()
}

/** The heat colour of a weight as ARGB, see-through so the street map stays readable under it. */
internal fun mapHeatArgb(weight: Double): Int {
    val c: MapHeat.RGB = MapHeat.color(weight)
    val alpha: Int = ((0.22 + 0.28 * weight.coerceIn(0.0, 1.0)) * 255).roundToInt().coerceIn(0, 255)
    return (alpha shl 24) or (c.r.coerceIn(0, 255) shl 16) or (c.g.coerceIn(0, 255) shl 8) or c.b.coerceIn(0, 255)
}

internal fun nextHeatRadius(radius: MapHeatRadius): MapHeatRadius = when (radius) {
    MapHeatRadius.small -> MapHeatRadius.medium
    MapHeatRadius.medium -> MapHeatRadius.large
    MapHeatRadius.large -> MapHeatRadius.small
}
