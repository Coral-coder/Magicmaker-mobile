package com.magicmaker.android.ui

import android.content.Context
import android.graphics.Color
import android.graphics.PorterDuff
import android.graphics.PorterDuffColorFilter
import android.graphics.drawable.Drawable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.core.MapHeat
import com.magicmaker.android.core.MapHeatCell
import com.magicmaker.android.core.MapHeatMetric
import com.magicmaker.android.core.MapHeatRadius
import com.magicmaker.android.core.MapPrefs
import com.magicmaker.android.data.MagicStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.osmdroid.config.Configuration
import org.osmdroid.tileprovider.tilesource.TileSourceFactory
import org.osmdroid.util.GeoPoint
import org.osmdroid.views.MapView
import org.osmdroid.views.overlay.Marker
import org.osmdroid.views.overlay.Polygon
import java.io.File
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** A clustered capture (receiver) location — where we were standing when we heard packets. */
internal data class CapturePoint(
    val lat: Double,
    val lng: Double,
    val count: Int,
    val label: String,
    val category: String,
)

/** An estimated transmitter position derived from RSSI-weighted observations of one MAC. */
internal data class TxEstimate(
    val address: String,
    val lat: Double,
    val lng: Double,
    val count: Int,
    val bestRssi: Int,
    val radiusM: Double,
    val label: String,
)

internal data class MapData(
    val captures: List<CapturePoint>,
    val transmitters: List<TxEstimate>,
    /** The heatmap's cells, made from the same logged rows (MapHeat). */
    val heat: List<MapHeatCell> = emptyList(),
)

private enum class MapMode(val label: String) {
    CAPTURES("CAPTURES"), TRANSMITTERS("TRANSMITTERS"), BOTH("BOTH");

    companion object {
        /** MapPrefs.mode: 0 CAPTURES / 1 TRANSMITTERS / 2 BOTH. */
        fun from(raw: Int): MapMode = entries.getOrElse(raw) { CAPTURES }
    }
}

/** How much of the map's own chrome a [MapPanel] shows (iOS MapPanelStyle). */
enum class MapPanelStyle {
    /** A whole screen: the CAPTURE MAP title, the mode bar, the heatmap bar, the map. */
    screen,
    /** A section of another screen (DIAG): the counts and REFRESH, the mode bar, the heatmap bar, the map. */
    section,
}

/**
 * The map's choices are plain preferences ([MapPrefs]), shared by both themes and by SETTINGS →
 * MAP. Whoever writes one calls [changed], and every map and settings row on screen reads again.
 */
object MapPrefsState {
    var revision: Int by mutableIntStateOf(0)
        private set

    fun changed() {
        revision += 1
    }
}

private const val MAX_MARKERS = 1000

// A transmitter estimate is only meaningful with several observations from different spots.
private const val MIN_TX_OBSERVATIONS = 3
private const val CAPTURE_COLOR = Color.CYAN
private val TX_COLOR = Color.rgb(255, 140, 0)

/**
 * The capture map as a whole screen (the VFD theme's OPEN STREET MAP page). In the Standard theme
 * the map is a section of DIAG ([MapPanel] with [MapPanelStyle.section]).
 */
@Composable
fun MapTab(app: MagicMakerApp, storeRev: Int) {
    MapPanel(app, storeRev, MapPanelStyle.screen, Modifier.fillMaxSize())
}

@Composable
private fun MapBarButton(text: String, on: Boolean, onClick: () -> Unit) {
    Text(
        text,
        style = techLabel(),
        color = if (on) AppColors.Cyan else AppColors.TextDim,
        maxLines = 1,
        modifier = Modifier.clickable(onClick = onClick).padding(vertical = 4.dp),
    )
}

/**
 * Plots capture locations (where we heard packets), estimated transmitter positions triangulated
 * from RSSI, and the heatmap (HEAT on / off, PINS on / off, what the heat stands for and how far
 * a cell spreads). OpenStreetMap tiles via osmdroid — no API key. The mode and the heatmap
 * choices are [MapPrefs], so every place the map shows, in either theme, follows the same ones.
 */
@Composable
fun MapPanel(app: MagicMakerApp, storeRev: Int, style: MapPanelStyle, modifier: Modifier = Modifier) {
    var data by remember { mutableStateOf<MapData?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var loadTick by remember { mutableIntStateOf(0) }
    val prefsRev: Int = MapPrefsState.revision
    val mode: MapMode = remember(prefsRev) { MapMode.from(MapPrefs.mode) }
    val heatOn: Boolean = remember(prefsRev) { MapPrefs.heatOn }
    val pinsOn: Boolean = remember(prefsRev) { MapPrefs.pinsOn }
    val heatBy: MapHeatMetric = remember(prefsRev) { MapPrefs.heatBy }
    val heatRadius: MapHeatRadius = remember(prefsRev) { MapPrefs.heatRadius }

    LaunchedEffect(storeRev, loadTick) {
        data = null
        error = null
        // runCatching guarantees we always resolve out of the LOADING state, even on error.
        val result = withContext(Dispatchers.IO) { runCatching { loadMapData(app.store) } }
        result.onSuccess { data = it }
        result.onFailure { error = it.message ?: it.javaClass.simpleName }
    }

    Column(modifier) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = AppDimens.pad, vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (style == MapPanelStyle.screen) Text("CAPTURE MAP", style = techHeader())
            Spacer(Modifier.weight(1f))
            Text(
                when {
                    error != null -> "ERROR"
                    data == null -> "LOADING…"
                    else -> "${data!!.captures.size} PTS · ${data!!.transmitters.size} TX"
                },
                style = techLabel(),
                color = AppColors.TextDim,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            MapBarButton("REFRESH", on = data != null || error != null) {
                if (data != null || error != null) loadTick += 1
            }
        }
        Row(
            Modifier.fillMaxWidth().padding(horizontal = AppDimens.pad),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            MapMode.entries.forEach { m ->
                MapBarButton(m.label, on = m == mode) {
                    MapPrefs.mode = m.ordinal
                    MapPrefsState.changed()
                }
            }
        }
        // HEAT and PINS on / off, what the heat stands for and how far a cell spreads (a tap on
        // either of the last two steps to the next choice).
        Row(
            Modifier.fillMaxWidth().padding(horizontal = AppDimens.pad),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            MapBarButton(if (heatOn) "HEAT: ON" else "HEAT: OFF", on = heatOn) {
                MapPrefs.heatOn = !heatOn
                MapPrefsState.changed()
            }
            MapBarButton(if (pinsOn) "PINS: ON" else "PINS: OFF", on = pinsOn) {
                MapPrefs.pinsOn = !pinsOn
                MapPrefsState.changed()
            }
            MapBarButton("BY " + heatBy.label, on = heatOn) {
                MapPrefs.heatBy = if (heatBy == MapHeatMetric.packets) MapHeatMetric.signal else MapHeatMetric.packets
                MapPrefsState.changed()
            }
            MapBarButton(heatRadius.label, on = heatOn) {
                MapPrefs.heatRadius = nextHeatRadius(heatRadius)
                MapPrefsState.changed()
            }
        }
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)

        val current = data
        when {
            error != null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    "MAP LOAD FAILED: $error",
                    style = techLabel(),
                    color = AppColors.Amber,
                    modifier = Modifier.padding(AppDimens.pad),
                )
            }
            current == null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = AppColors.Cyan)
            }
            current.captures.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    "NO GPS-TAGGED CAPTURES YET — RECORD A SESSION WITH LOCATION ON",
                    style = techLabel(),
                    color = AppColors.TextDim,
                    modifier = Modifier.padding(AppDimens.pad),
                )
            }
            else -> {
                val spots: List<MapHeatSpot> = remember(current, heatOn, heatBy) {
                    if (heatOn) mapHeatSpots(current.heat, heatBy) else emptyList()
                }
                OsmMap(current, mode, pinsOn, spots, heatRadius.meters, Modifier.fillMaxSize())
            }
        }
    }
}

@Composable
private fun OsmMap(
    data: MapData,
    mode: MapMode,
    showPins: Boolean,
    heat: List<MapHeatSpot>,
    heatMeters: Double,
    modifier: Modifier = Modifier,
) {
    var centered by remember(data) { mutableStateOf(false) }

    AndroidView(
        modifier = modifier,
        factory = { context ->
            Configuration.getInstance().apply {
                userAgentValue = context.packageName
                osmdroidBasePath = context.cacheDir
                osmdroidTileCache = File(context.cacheDir, "osmdroid-tiles")
            }
            MapView(context).apply {
                setTileSource(TileSourceFactory.MAPNIK)
                setMultiTouchControls(true)
                controller.setZoom(16.0)
            }
        },
        update = { map ->
            val ctx = map.context
            map.overlays.clear()

            // The heat first, so it always draws under the pins.
            heat.forEach { spot ->
                map.overlays.add(
                    Polygon().apply {
                        points = Polygon.pointsAsCircle(GeoPoint(spot.lat, spot.lng), heatMeters)
                        fillPaint.color = mapHeatArgb(spot.weight)
                        outlinePaint.color = Color.TRANSPARENT
                        outlinePaint.strokeWidth = 0f
                    },
                )
            }

            if (showPins && mode != MapMode.TRANSMITTERS) {
                val icon = tintedPin(ctx, CAPTURE_COLOR)
                data.captures.forEach { p ->
                    map.overlays.add(
                        Marker(map).apply {
                            position = GeoPoint(p.lat, p.lng)
                            setAnchor(Marker.ANCHOR_CENTER, Marker.ANCHOR_BOTTOM)
                            title = if (p.count > 1) "${p.label} ×${p.count}" else p.label
                            subDescription = p.category
                            icon?.let { setIcon(it) }
                        },
                    )
                }
            }

            if (showPins && mode != MapMode.CAPTURES) {
                val icon = tintedPin(ctx, TX_COLOR)
                data.transmitters.forEach { t ->
                    // Uncertainty halo first, so the pin draws on top.
                    map.overlays.add(
                        Polygon().apply {
                            points = Polygon.pointsAsCircle(GeoPoint(t.lat, t.lng), t.radiusM)
                            fillPaint.color = (0x33 shl 24) or (TX_COLOR and 0xFFFFFF)
                            outlinePaint.color = TX_COLOR
                            outlinePaint.strokeWidth = 2f
                        },
                    )
                    map.overlays.add(
                        Marker(map).apply {
                            position = GeoPoint(t.lat, t.lng)
                            setAnchor(Marker.ANCHOR_CENTER, Marker.ANCHOR_BOTTOM)
                            title = "${t.address} · est. TX"
                            subDescription = "${t.count} obs · best ${t.bestRssi} dBm · ±${t.radiusM.roundToInt()}m · ${t.label}"
                            icon?.let { setIcon(it) }
                        },
                    )
                }
            }

            if (!centered) {
                val all = data.captures.map { it.lat to it.lng } + data.transmitters.map { it.lat to it.lng }
                if (all.isNotEmpty()) {
                    map.controller.setCenter(GeoPoint(all.sumOf { it.first } / all.size, all.sumOf { it.second } / all.size))
                    centered = true
                }
            }
            map.invalidate()
        },
        onRelease = { it.onDetach() },
    )
}

private fun tintedPin(ctx: Context, color: Int): Drawable? {
    val d = ContextCompat.getDrawable(ctx, org.osmdroid.library.R.drawable.marker_default)?.mutate() ?: return null
    d.colorFilter = PorterDuffColorFilter(color, PorterDuff.Mode.SRC_IN)
    return d
}

/** Single-pass weighted accumulator for one transmitter — O(1) memory regardless of obs count. */
private class TxAccum {
    var n = 0
    var sumW = 0.0
    var sumWLat = 0.0
    var sumWLng = 0.0
    var sumWLat2 = 0.0
    var sumWLng2 = 0.0
    var bestRssi = -999
    var bestLabel = ""

    fun add(lat: Double, lng: Double, rssi: Int, label: String) {
        val w = (rssi + 100).coerceAtLeast(1).toDouble().let { it * it }
        n++
        sumW += w
        sumWLat += w * lat
        sumWLng += w * lng
        sumWLat2 += w * lat * lat
        sumWLng2 += w * lng * lng
        if (rssi > bestRssi) { bestRssi = rssi; bestLabel = label }
    }

    fun estimate(address: String): TxEstimate? {
        if (sumW <= 0.0) return null
        val lat = sumWLat / sumW
        val lng = sumWLng / sumW
        val mLat = 111_320.0
        val mLng = 111_320.0 * cos(Math.toRadians(lat))
        val varLat = (sumWLat2 / sumW - lat * lat).coerceAtLeast(0.0)
        val varLng = (sumWLng2 / sumW - lng * lng).coerceAtLeast(0.0)
        val radius = sqrt(varLat * mLat * mLat + varLng * mLng * mLng).coerceIn(5.0, 500.0)
        return TxEstimate(address, lat, lng, n, bestRssi, radius, bestLabel.ifBlank { address })
    }
}

/**
 * RSSI-weighted centroid localization: weight each receiver position by signal strength
 * (stronger ⇒ we were closer ⇒ counts more), report the weighted spread as the uncertainty
 * radius. Approximate — phone RSSI is noisy — but it points at the source. Streams the logs
 * in one pass with bounded memory so even a flood of pings can't stall or OOM the load.
 */
internal fun loadMapData(store: MagicStore): MapData {
    val captureAgg = HashMap<String, CapturePoint>()
    val byAddress = HashMap<String, TxAccum>()
    val heat = MapHeat.Builder()

    store.forEachLoggedLocation { lat, lng, rssi, address, label, category ->
        if (lat.isNaN() || lng.isNaN()) return@forEachLoggedLocation
        if (lat == 0.0 && lng == 0.0) return@forEachLoggedLocation
        if (lat !in -90.0..90.0 || lng !in -180.0..180.0) return@forEachLoggedLocation

        heat.add(lat, lng, rssi)
        val key = "${(lat * 1e5).roundToInt()},${(lng * 1e5).roundToInt()}"
        val existing = captureAgg[key]
        captureAgg[key] = existing?.copy(count = existing.count + 1)
            ?: CapturePoint(lat, lng, 1, label.ifBlank { "Capture" }, category)

        if (address.isNotBlank()) {
            byAddress.getOrPut(address) { TxAccum() }.add(lat, lng, rssi, label.ifBlank { category })
        }
    }

    val captures = captureAgg.values.sortedByDescending { it.count }.take(MAX_MARKERS)
    val transmitters = byAddress.entries
        .filter { it.value.n >= MIN_TX_OBSERVATIONS }
        .mapNotNull { (address, acc) -> acc.estimate(address) }
        .sortedByDescending { it.count }
        .take(MAX_MARKERS)

    return MapData(captures, transmitters, heat.build())
}
