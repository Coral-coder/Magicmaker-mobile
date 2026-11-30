import MapKit
import SwiftUI

// The capture map: where packets were heard (every logged packet carries the phone's position) and
// where their transmitters probably are, from RSSI-weighted observations. Port of Android
// `MapTab.kt`, with MapKit in place of osmdroid; the bucketing and estimates live in
// `Core/MapMath.swift`, the heatmap's weights and colours in `Core/MapHeat.swift`.
//
// The map has no tab of its own: `MapPanel` is a section of the DIAG tab (style .section), the
// street map inside the VFD theme's DIAG screen (style .bare, laid over the grid as an embed) and,
// with its title header, a whole screen (`MapScreen`, style .screen: the VFD plot's OPEN STREET
// MAP sheet). The mode and the heatmap choices are UserDefaults (`MapPrefs`), so every place the
// map shows, in either theme, follows the same ones.

private enum MapScreenMode: Int, CaseIterable, Identifiable {
    case captures = 0
    case transmitters = 1
    case both = 2

    var id: String { label }

    var label: String {
        switch self {
        case .captures: return "CAPTURES"
        case .transmitters: return "TRANSMITTERS"
        case .both: return "BOTH"
        }
    }
}

/// Android `Color.CYAN`.
private let mapCaptureColor: Color = Color(red: 0, green: 1, blue: 1)
/// Android `Color.rgb(255, 140, 0)`.
private let mapTxColor: Color = Color(red: 1, green: 140.0 / 255.0, blue: 0)
/// About what osmdroid's zoom 16 shows across a phone screen.
private let mapInitialSpanMeters: Double = 1000
private let mapCaptureTagPrefix: String = "c|"
private let mapTxTagPrefix: String = "t|"
private let mapEmptyText: String = "NO GPS-TAGGED CAPTURES YET — RECORD A SESSION WITH LOCATION ON"

/// One load: the map points and the heat cells made from the same logged rows.
private struct MapScreenLoad {
    let data: CaptureMapData
    let heat: [MapHeatCell]
}

/// Streams every logged position off the main thread and turns them into map points and heat
/// cells. The store's own `forEachLoggedLocation` is tied to the main actor, so this uses the file
/// helper behind it, after the rows still queued for the session file have been written.
private func mapScreenLoadData() -> MapScreenLoad {
    SessionLogFiles.flushPendingRows()
    var builder = MapMath.Builder()
    var heat = MapHeat.Builder()
    SessionLogFiles.forEachLoggedLocation { lat, lng, rssi, address, label, category in
        builder.add(lat: lat, lng: lng, rssi: rssi, address: address, label: label, category: category)
        heat.add(lat: lat, lng: lng, rssi: rssi)
    }
    return MapScreenLoad(data: builder.build(), heat: heat.build())
}

/// At most this many heat circles are drawn on the street map (the heaviest cells).
private let mapHeatCircleLimit: Int = 400

/// One heat circle of the street map.
private struct MapHeatSpot {
    let key: String
    let lat: Double
    let lng: Double
    let weight: Double
}

/// The heat colour of a weight, see-through so the street map stays readable under it (a heavier
/// cell is more solid).
private func mapHeatColor(_ weight: Double) -> Color {
    let c = MapHeat.color(weight)
    let color: Color = Color(red: Double(c.r) / 255.0, green: Double(c.g) / 255.0, blue: Double(c.b) / 255.0)
    return color.opacity(0.22 + 0.28 * min(1.0, max(0.0, weight)))
}

private func mapCoordinate(_ lat: Double, _ lng: Double) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: lat, longitude: lng)
}

// What Android's marker info window shows.

private func mapCaptureTitle(_ point: CapturePoint) -> String {
    if point.count > 1 { return "\(point.label) ×\(point.count)" }
    return point.label
}

private func mapTxTitle(_ estimate: TxEstimate) -> String {
    shortAddress(estimate.address) + " · est. TX"
}

private func mapTxDetail(_ estimate: TxEstimate) -> String {
    // The label falls back to the source id when the strongest row had none.
    let label: String = estimate.label == estimate.address ? shortAddress(estimate.address) : estimate.label
    let radius: Int = MapMath.roundToInt(estimate.radiusM)
    return "\(estimate.count) obs · best \(estimate.bestRssi) dBm · ±\(radius)m · \(label)"
}

private struct MapScreenInfo {
    let title: String
    let detail: String
}

/// How much of the map's own chrome a `MapPanel` shows.
enum MapPanelStyle {
    /// A whole screen: the CAPTURE MAP title header, the mode bar, the heatmap bar, the map.
    case screen
    /// A section of another screen: the counts and REFRESH, the mode bar, the heatmap bar, the map.
    case section
    /// Only the map (the VFD theme draws the controls on its grid).
    case bare
}

/// REFRESH from outside a `MapPanel` (the VFD DIAG map section's button): every panel on screen
/// loads again.
@MainActor
final class MapReloadSignal: ObservableObject {
    static let shared: MapReloadSignal = MapReloadSignal()

    @Published private(set) var tick: Int = 0

    init() {}

    func bump() {
        tick += 1
    }
}

/// The capture map as a whole screen (the VFD plot's OPEN STREET MAP sheet).
struct MapScreen: View {
    init() {}

    var body: some View {
        MapPanel(style: .screen)
    }
}

struct MapPanel: View {
    @EnvironmentObject var vm: AppViewModel

    let style: MapPanelStyle

    @ObservedObject private var reload: MapReloadSignal = MapReloadSignal.shared
    @AppStorage(MapPrefs.modeKey) private var modeRaw: Int = 0
    @AppStorage(MapPrefs.heatOnKey) private var heatOn: Bool = MapPrefs.heatOnDefault
    @AppStorage(MapPrefs.pinsOnKey) private var pinsOn: Bool = MapPrefs.pinsOnDefault
    @AppStorage(MapPrefs.heatByKey) private var heatByRaw: String = MapHeatMetric.packets.rawValue
    @AppStorage(MapPrefs.heatRadiusKey) private var heatRadiusRaw: String = MapHeatRadius.medium.rawValue

    @State private var data: CaptureMapData? = nil
    @State private var heat: [MapHeatCell] = []
    @State private var camera: MapCameraPosition = .automatic
    /// Tag of the tapped marker ("c|<cell>" or "t|<source>").
    @State private var selection: String? = nil
    @State private var loadTick: Int = 0
    /// Bumped on every load, so the map redraws with the new points and camera.
    @State private var loadVersion: Int = 0
    /// Nothing to plot, so the map was centred on the phone instead.
    @State private var centeredOnPhone: Bool = false

    init(style: MapPanelStyle) {
        self.style = style
    }

    private var mode: MapScreenMode {
        return MapScreenMode(rawValue: modeRaw) ?? MapScreenMode.captures
    }

    private var heatMetric: MapHeatMetric {
        return MapHeatMetric(rawValue: heatByRaw) ?? MapHeatMetric.packets
    }

    private var heatRadius: MapHeatRadius {
        return MapHeatRadius(rawValue: heatRadiusRaw) ?? MapHeatRadius.medium
    }

    var body: some View {
        VStack(spacing: 0) {
            if style != .bare {
                header
                modeBar
                heatBar
                hairline
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(style == .bare ? Color.black : MMTheme.navy)
        .task(id: loadTick + reload.tick) {
            await load()
        }
        .onChange(of: modeRaw) { _, _ in
            selection = nil
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if style == .screen {
                MMSectionTitle("CAPTURE MAP")
            }
            Spacer(minLength: 8)
            Text(countsText)
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
                .lineLimit(1)
            Button {
                loadTick += 1
            } label: {
                Text("REFRESH")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(data == nil ? MMTheme.textDim : MMTheme.cyan)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderless)
            .disabled(data == nil)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    private var countsText: String {
        guard let current = data else { return "LOADING…" }
        return "\(current.captures.count) PTS · \(current.transmitters.count) TX"
    }

    private var modeBar: some View {
        HStack(spacing: 12) {
            ForEach(MapScreenMode.allCases) { option in
                Button {
                    modeRaw = option.rawValue
                } label: {
                    Text(option.label)
                        .font(MMTheme.techLabel())
                        .foregroundStyle(option == mode ? MMTheme.cyan : MMTheme.textDim)
                        .padding(.vertical, 2)
                }
                // Borderless: inside a List row (DIAG) each button keeps its own tap.
                .buttonStyle(.borderless)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }

    /// HEAT and PINS on / off, what the heat stands for and how far a cell spreads (a tap on
    /// either of the last two steps to the next choice).
    private var heatBar: some View {
        HStack(spacing: 12) {
            heatBarButton(heatOn ? "HEAT: ON" : "HEAT: OFF", on: heatOn) {
                heatOn.toggle()
            }
            heatBarButton(pinsOn ? "PINS: ON" : "PINS: OFF", on: pinsOn) {
                pinsOn.toggle()
            }
            heatBarButton("BY " + heatMetric.label, on: heatOn) {
                heatByRaw = (heatMetric == .packets ? MapHeatMetric.signal : MapHeatMetric.packets).rawValue
            }
            heatBarButton(heatRadius.label, on: heatOn) {
                heatRadiusRaw = nextRadius(after: heatRadius).rawValue
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }

    private func heatBarButton(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(MMTheme.techLabel())
                .foregroundStyle(on ? MMTheme.cyan : MMTheme.textDim)
                .lineLimit(1)
                .padding(.vertical, 2)
        }
        .buttonStyle(.borderless)
    }

    private func nextRadius(after radius: MapHeatRadius) -> MapHeatRadius {
        switch radius {
        case .small: return MapHeatRadius.medium
        case .medium: return MapHeatRadius.large
        case .large: return MapHeatRadius.small
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(MMTheme.panelLine)
            .frame(height: 0.5)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let current = data {
            if !current.captures.isEmpty || centeredOnPhone {
                MapScreenCanvas(
                    data: current,
                    heat: heat,
                    mode: mode,
                    showHeat: heatOn,
                    showPins: pinsOn,
                    heatMetric: heatMetric,
                    heatRadius: heatRadius,
                    selectedTag: selection,
                    version: loadVersion,
                    camera: $camera,
                    selection: $selection
                )
                .equatable()
            } else {
                Text(mapEmptyText)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
                    .multilineTextAlignment(.center)
                    .padding(16)
            }
        } else {
            ProgressView()
                .tint(MMTheme.cyan)
        }
    }

    // MARK: Loading

    @MainActor
    private func load() async {
        data = nil
        selection = nil
        let result: MapScreenLoad = await Task.detached(priority: .userInitiated) { () -> MapScreenLoad in
            mapScreenLoadData()
        }.value
        if Task.isCancelled { return }
        recenter(on: result.data)
        heat = result.heat
        data = result.data
        loadVersion += 1
    }

    /// Centres once per load on the mean of everything plotted; with nothing to plot, on the
    /// phone's last fix when there is one.
    private func recenter(on result: CaptureMapData) {
        if let center = MapMath.center(of: result) {
            camera = mapRegion(lat: center.lat, lng: center.lng)
            centeredOnPhone = false
            return
        }
        if let here = vm.location.latest {
            camera = mapRegion(lat: here.lat, lng: here.lng)
            centeredOnPhone = true
            return
        }
        centeredOnPhone = false
    }

    private func mapRegion(lat: Double, lng: Double) -> MapCameraPosition {
        let region = MKCoordinateRegion(
            center: mapCoordinate(lat, lng),
            latitudinalMeters: mapInitialSpanMeters,
            longitudinalMeters: mapInitialSpanMeters
        )
        return MapCameraPosition.region(region)
    }
}

/// The map itself, with the tapped marker's details and the empty-state note. It redraws only
/// when the points, the mode, the heatmap choices, the selection or the load change, not on every
/// update of the screen around it.
private struct MapScreenCanvas: View, Equatable {
    let data: CaptureMapData
    let heat: [MapHeatCell]
    let mode: MapScreenMode
    let showHeat: Bool
    let showPins: Bool
    let heatMetric: MapHeatMetric
    let heatRadius: MapHeatRadius
    let selectedTag: String?
    let version: Int
    let camera: Binding<MapCameraPosition>
    let selection: Binding<String?>

    nonisolated static func == (lhs: MapScreenCanvas, rhs: MapScreenCanvas) -> Bool {
        lhs.version == rhs.version && lhs.mode == rhs.mode && lhs.selectedTag == rhs.selectedTag
            && lhs.showHeat == rhs.showHeat && lhs.showPins == rhs.showPins
            && lhs.heatMetric == rhs.heatMetric && lhs.heatRadius == rhs.heatRadius
    }

    var body: some View {
        mapView
            .overlay(alignment: .top) {
                emptyBanner
            }
            .overlay(alignment: .bottom) {
                selectionPanel
            }
    }

    private var mapView: some View {
        let showCaptures: Bool = showPins && mode != .transmitters
        let showTransmitters: Bool = showPins && mode != .captures
        let spots: [MapHeatSpot] = showHeat ? heatSpots : []
        return Map(position: camera, selection: selection) {
            // The heat is made of overlays, so it always draws under the pins.
            ForEach(spots, id: \.key) { spot in
                heatCircle(spot)
            }
            if showCaptures {
                ForEach(data.captures, id: \.key) { point in
                    captureMarker(point)
                }
                .annotationTitles(.hidden)
            }
            if showTransmitters {
                ForEach(data.transmitters, id: \.address) { estimate in
                    // The uncertainty halo is an overlay, so it always draws under the pin.
                    transmitterHalo(estimate)
                    transmitterMarker(estimate)
                }
                .annotationTitles(.hidden)
            }
        }
    }

    /// The heat cells with any weight, the heaviest `mapHeatCircleLimit`, lightest first so the
    /// strongest circles are drawn last (on top).
    private var heatSpots: [MapHeatSpot] {
        let weights: [Double] = MapHeat.weights(heat, by: heatMetric)
        var out: [MapHeatSpot] = []
        var i: Int = 0
        for cell in heat {
            let w: Double = i < weights.count ? weights[i] : 0
            if w > 0.02 {
                out.append(MapHeatSpot(key: cell.key, lat: cell.lat, lng: cell.lng, weight: w))
            }
            i += 1
        }
        out.sort { (a: MapHeatSpot, b: MapHeatSpot) -> Bool in a.weight > b.weight }
        let kept: [MapHeatSpot] = Array(out.prefix(mapHeatCircleLimit))
        return Array(kept.reversed())
    }

    private func heatCircle(_ spot: MapHeatSpot) -> some MapContent {
        MapCircle(center: mapCoordinate(spot.lat, spot.lng), radius: heatRadius.meters)
            .foregroundStyle(mapHeatColor(spot.weight))
    }

    private func captureMarker(_ point: CapturePoint) -> some MapContent {
        Marker(mapCaptureTitle(point), coordinate: mapCoordinate(point.lat, point.lng))
            .tint(mapCaptureColor)
            .tag(mapCaptureTagPrefix + point.key)
    }

    private func transmitterHalo(_ estimate: TxEstimate) -> some MapContent {
        MapCircle(center: mapCoordinate(estimate.lat, estimate.lng), radius: estimate.radiusM)
            .foregroundStyle(mapTxColor.opacity(0.2))
            .stroke(mapTxColor, lineWidth: 2)
    }

    private func transmitterMarker(_ estimate: TxEstimate) -> some MapContent {
        Marker(mapTxTitle(estimate), coordinate: mapCoordinate(estimate.lat, estimate.lng))
            .tint(mapTxColor)
            .tag(mapTxTagPrefix + estimate.address)
    }

    @ViewBuilder
    private var emptyBanner: some View {
        if data.captures.isEmpty {
            Text(mapEmptyText)
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(10)
                .background(MMTheme.panel.opacity(0.92))
                .overlay(Rectangle().stroke(MMTheme.panelLine, lineWidth: 0.5))
                .padding(10)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var selectionPanel: some View {
        if let info = selectedInfo {
            MapScreenInfoPanel(title: info.title, detail: info.detail) {
                selection.wrappedValue = nil
            }
            .padding(10)
        }
    }

    /// What Android's info window shows for the tapped marker.
    private var selectedInfo: MapScreenInfo? {
        guard let tag = selectedTag else { return nil }
        if tag.hasPrefix(mapCaptureTagPrefix) {
            let key = String(tag.dropFirst(mapCaptureTagPrefix.count))
            guard let point = data.captures.first(where: { $0.key == key }) else { return nil }
            return MapScreenInfo(title: mapCaptureTitle(point), detail: point.category)
        }
        if tag.hasPrefix(mapTxTagPrefix) {
            let address = String(tag.dropFirst(mapTxTagPrefix.count))
            guard let estimate = data.transmitters.first(where: { $0.address == address }) else { return nil }
            return MapScreenInfo(title: mapTxTitle(estimate), detail: mapTxDetail(estimate))
        }
        return nil
    }
}

/// The tapped marker's title and description over the bottom of the map (osmdroid's info window).
private struct MapScreenInfoPanel: View {
    let title: String
    let detail: String
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(MMTheme.techHeader())
                    .foregroundStyle(MMTheme.cyan)
                    .lineLimit(2)
                if !detail.isEmpty {
                    Text(detail)
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.textDim)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MMTheme.textDim)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(10)
        .background(MMTheme.panel.opacity(0.95))
        .overlay(Rectangle().stroke(MMTheme.panelLine, lineWidth: 0.5))
    }
}
