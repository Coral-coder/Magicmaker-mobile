import Foundation

// The capture map's heatmap: where packets were heard, weighted by how many (PACKETS) or by how
// strong (SIGNAL), as plain numbers both map renderings share — the MapKit street map draws one
// translucent circle per heat cell, the VFD dot-matrix plot shades its cells behind the pins.
// Foundation only; `MapHeat.selfCheck()` exercises the maths.

/// One heat cell: every logged position that falls in the same ~11 m square.
struct MapHeatCell: Equatable {
    /// "latCell,lngCell" at `MapHeat.cellScale`.
    let key: String
    /// Centre of the square.
    let lat: Double
    let lng: Double
    /// Packets heard in the square.
    let count: Int
    /// Strongest RSSI heard in the square, dBm.
    let bestRssi: Int
    /// Sum of every RSSI heard in the square (mean = sumRssi / count).
    let sumRssi: Int

    init(key: String, lat: Double, lng: Double, count: Int, bestRssi: Int, sumRssi: Int) {
        self.key = key
        self.lat = lat
        self.lng = lng
        self.count = count
        self.bestRssi = bestRssi
        self.sumRssi = sumRssi
    }

    var meanRssi: Double {
        return count > 0 ? Double(sumRssi) / Double(count) : -100.0
    }
}

/// What the heat stands for.
enum MapHeatMetric: String, CaseIterable {
    /// How many packets were heard in a cell.
    case packets
    /// How strong the strongest packet heard in a cell was.
    case signal

    var label: String {
        switch self {
        case .packets: return "PACKETS"
        case .signal: return "SIGNAL"
        }
    }
}

/// How far one heat cell spreads on the map.
enum MapHeatRadius: String, CaseIterable {
    case small
    case medium
    case large

    var label: String {
        switch self {
        case .small: return "SMALL"
        case .medium: return "MEDIUM"
        case .large: return "LARGE"
        }
    }

    /// Radius of a cell's circle on the ground, metres.
    var meters: Double {
        switch self {
        case .small: return 8.0
        case .medium: return 15.0
        case .large: return 30.0
        }
    }
}

/// The map's preferences, shared by both themes (UserDefaults keys and their defaults).
enum MapPrefs {
    /// 0 CAPTURES, 1 TRANSMITTERS, 2 BOTH.
    static let modeKey: String = "map_mode"
    static let heatOnKey: String = "map_heat_on"
    static let pinsOnKey: String = "map_pins_on"
    static let heatByKey: String = "map_heat_by"
    static let heatRadiusKey: String = "map_heat_radius"
    /// VFD theme: show the MapKit street map inside the DIAG map section instead of the dot plot.
    static let standardMapKey: String = "vfd_map_standard"
    /// The VFD theme's old switch for the smooth band face in the Lab. SETTINGS → BAND DISPLAY
    /// (BandDisplay) replaced it and reads this key only until the user picks a mode there.
    static let standardBandKey: String = "vfd_band_preview_standard"
    /// The DIAG tab's MAP section is folded.
    static let diagMapCollapsedKey: String = "diag_map_collapsed"

    static let heatOnDefault: Bool = true
    static let pinsOnDefault: Bool = true

    private static func bool(_ key: String, _ fallback: Bool) -> Bool {
        let value: Any? = UserDefaults.standard.object(forKey: key)
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        if let text = value as? String { return text.lowercased() == "true" }
        return fallback
    }

    static var mode: Int {
        let value: Any? = UserDefaults.standard.object(forKey: modeKey)
        var raw: Int = 0
        if let number = value as? NSNumber {
            raw = number.intValue
        } else if let whole = value as? Int {
            raw = whole
        }
        return (raw >= 0 && raw <= 2) ? raw : 0
    }

    static var heatOn: Bool { return bool(heatOnKey, heatOnDefault) }
    static var pinsOn: Bool { return bool(pinsOnKey, pinsOnDefault) }
    static var standardMap: Bool { return bool(standardMapKey, false) }
    static var standardBand: Bool { return bool(standardBandKey, false) }
    static var diagMapCollapsed: Bool { return bool(diagMapCollapsedKey, false) }

    static var heatBy: MapHeatMetric {
        let raw: String = UserDefaults.standard.string(forKey: heatByKey) ?? ""
        return MapHeatMetric(rawValue: raw) ?? MapHeatMetric.packets
    }

    static var heatRadius: MapHeatRadius {
        let raw: String = UserDefaults.standard.string(forKey: heatRadiusKey) ?? ""
        return MapHeatRadius(rawValue: raw) ?? MapHeatRadius.medium
    }
}

enum MapHeat {
    /// Heat cells are 1e-4 degree squares (about 11 m north-south).
    static let cellScale: Double = 1e4
    /// At most this many cells are kept (the heaviest by packet count).
    static let maxCells: Int = 800
    /// Colour steps of the VFD plot's shading (a frame has a limited table of true colours).
    static let levels: Int = 8

    // MARK: - Builder

    /// Collects logged positions one at a time, like `MapMath.Builder`; feed it the same rows.
    struct Builder {
        private var slots: [String: Int] = [:]
        private var latCells: [Int] = []
        private var lngCells: [Int] = []
        private var counts: [Int] = []
        private var bests: [Int] = []
        private var sums: [Int] = []

        init() {}

        mutating func add(lat: Double, lng: Double, rssi: Int) {
            if !MapMath.isPlottable(lat: lat, lng: lng) { return }
            let latCell: Int = MapMath.roundToInt(lat * MapHeat.cellScale)
            let lngCell: Int = MapMath.roundToInt(lng * MapHeat.cellScale)
            let key: String = "\(latCell),\(lngCell)"
            // An RSSI that is not a plausible dBm reading counts as the weakest one.
            let signal: Int = (rssi < 0 && rssi >= -127) ? rssi : -127
            if let slot = slots[key] {
                counts[slot] += 1
                sums[slot] += signal
                if signal > bests[slot] { bests[slot] = signal }
            } else {
                slots[key] = counts.count
                latCells.append(latCell)
                lngCells.append(lngCell)
                counts.append(1)
                bests.append(signal)
                sums.append(signal)
            }
        }

        /// The cells by packet count, most first (equal counts in the order first heard), capped
        /// at `MapHeat.maxCells`.
        func build() -> [MapHeatCell] {
            let all: [Int] = counts
            let order: [Int] = Array(all.indices).sorted { (a: Int, b: Int) -> Bool in
                if all[a] != all[b] { return all[a] > all[b] }
                return a < b
            }
            var out: [MapHeatCell] = []
            out.reserveCapacity(min(order.count, MapHeat.maxCells))
            for slot in order.prefix(MapHeat.maxCells) {
                out.append(MapHeatCell(
                    key: "\(latCells[slot]),\(lngCells[slot])",
                    lat: Double(latCells[slot]) / MapHeat.cellScale,
                    lng: Double(lngCells[slot]) / MapHeat.cellScale,
                    count: counts[slot],
                    bestRssi: bests[slot],
                    sumRssi: sums[slot]
                ))
            }
            return out
        }
    }

    // MARK: - Weights

    /// A cell's raw strength before normalising. PACKETS: log(1 + count), so one very busy spot
    /// does not flatten every other. SIGNAL: (best RSSI + 100), at least 1 (as MapMath weighs
    /// observations): -100 dBm and weaker is 1, -40 dBm is 60.
    static func strength(_ cell: MapHeatCell, by metric: MapHeatMetric) -> Double {
        switch metric {
        case .packets:
            return log(1.0 + Double(max(0, cell.count)))
        case .signal:
            return Double(max(1, cell.bestRssi + 100))
        }
    }

    /// One weight per cell, 0...1, normalised to the strongest cell (which gets 1). Empty in,
    /// empty out; when nothing has any strength every weight is 0.
    static func weights(_ cells: [MapHeatCell], by metric: MapHeatMetric) -> [Double] {
        var raw: [Double] = []
        raw.reserveCapacity(cells.count)
        var top: Double = 0
        for cell in cells {
            let s: Double = strength(cell, by: metric)
            let v: Double = (s.isFinite && s > 0) ? s : 0
            raw.append(v)
            if v > top { top = v }
        }
        if !(top > 0) { return [Double](repeating: 0, count: cells.count) }
        var out: [Double] = []
        out.reserveCapacity(raw.count)
        for v in raw {
            out.append(min(1.0, max(0.0, v / top)))
        }
        return out
    }

    // MARK: - Colour

    /// The heat colour of weight t (0...1): blue, green, yellow, red, in straight lines between
    /// them. Channels 0...255.
    static func color(_ t: Double) -> (r: Int, g: Int, b: Int) {
        let x: Double = t.isFinite ? min(1.0, max(0.0, t)) : 0.0
        var r: Double = 0
        var g: Double = 0
        var b: Double = 0
        if x < 1.0 / 3.0 {
            let k: Double = x * 3.0
            r = 0
            g = k
            b = 1.0 - k
        } else if x < 2.0 / 3.0 {
            let k: Double = (x - 1.0 / 3.0) * 3.0
            r = k
            g = 1.0
            b = 0
        } else {
            let k: Double = (x - 2.0 / 3.0) * 3.0
            r = 1.0
            g = 1.0 - k
            b = 0
        }
        return (r: channel(r), g: channel(g), b: channel(b))
    }

    private static func channel(_ v: Double) -> Int {
        let scaled: Double = (min(1.0, max(0.0, v)) * 255.0).rounded()
        return Int(scaled)
    }

    /// The colour step of weight w: 0 = no heat (nothing is drawn), else 1...levels.
    static func level(_ w: Double, levels: Int = MapHeat.levels) -> Int {
        if !w.isFinite || w <= 0.02 || levels <= 0 { return 0 }
        let x: Double = min(1.0, w)
        let step: Int = 1 + Int((x * Double(levels - 1)).rounded())
        return min(max(step, 1), levels)
    }

    /// The colour of step `level` (1...levels) as the VFD plot shades it: the heat colour of that
    /// step's weight, dimmed so the pins drawn over it stay readable (low steps dimmer).
    static func levelColor(_ level: Int, levels: Int = MapHeat.levels) -> (r: Int, g: Int, b: Int) {
        let top: Int = max(1, levels)
        let step: Int = min(max(level, 1), top)
        let t: Double = top > 1 ? Double(step - 1) / Double(top - 1) : 1.0
        let c = color(t)
        let gain: Double = 0.40 + 0.35 * t
        return (r: Int((Double(c.r) * gain).rounded()), g: Int((Double(c.g) * gain).rounded()),
                b: Int((Double(c.b) * gain).rounded()))
    }

    // MARK: - Raster (the VFD plot)

    /// The heat of a width x height plot as colour steps, row by row (0 = none): each spot (plot
    /// cell column / row and weight) spreads over `radius` cells, fading to nothing at the rim
    /// (1 - (d / radius)^2); where spots overlap the stronger one wins.
    static func raster(width: Int, height: Int, spots: [(c: Int, r: Int, weight: Double)], radius: Int,
                       levels: Int = MapHeat.levels) -> [UInt8] {
        let w: Int = max(0, width)
        let h: Int = max(0, height)
        if w == 0 || h == 0 { return [] }
        var heat: [Double] = [Double](repeating: 0, count: w * h)
        let rad: Int = min(max(radius, 1), 64)
        let reach: Double = Double(rad) + 0.5
        let reach2: Double = reach * reach
        for spot in spots {
            let weight: Double = spot.weight
            if !weight.isFinite || weight <= 0 { continue }
            if spot.c < -rad || spot.c >= w + rad || spot.r < -rad || spot.r >= h + rad { continue }
            var dy: Int = -rad
            while dy <= rad {
                let y: Int = spot.r + dy
                if y >= 0 && y < h {
                    var dx: Int = -rad
                    while dx <= rad {
                        let x: Int = spot.c + dx
                        if x >= 0 && x < w {
                            let d2: Double = Double(dx * dx + dy * dy)
                            if d2 < reach2 {
                                let v: Double = weight * (1.0 - d2 / reach2)
                                let i: Int = y * w + x
                                if v > heat[i] { heat[i] = v }
                            }
                        }
                        dx += 1
                    }
                }
                dy += 1
            }
        }
        var out: [UInt8] = [UInt8](repeating: 0, count: w * h)
        var i: Int = 0
        while i < heat.count {
            out[i] = UInt8(clamping: level(heat[i], levels: levels))
            i += 1
        }
        return out
    }

    // MARK: - Self check

    /// Exercises the builder, the weights, the colour ramp and the raster. Returns one line per
    /// failure; empty = pass.
    static func selfCheck() -> [String] {
        var fails: [String] = []
        func expect(_ ok: Bool, _ what: String) {
            if !ok { fails.append(what) }
        }

        // Builder: three packets in one cell, one in another, junk rows dropped.
        var builder = Builder()
        builder.add(lat: 28.41850, lng: -81.58120, rssi: -70)
        builder.add(lat: 28.41851, lng: -81.58121, rssi: -50)
        builder.add(lat: 28.41849, lng: -81.58119, rssi: -90)
        builder.add(lat: 28.42000, lng: -81.58000, rssi: -60)
        builder.add(lat: 0, lng: 0, rssi: -40)
        builder.add(lat: Double.nan, lng: 1, rssi: -40)
        builder.add(lat: 91, lng: 1, rssi: -40)
        let cells: [MapHeatCell] = builder.build()
        expect(cells.count == 2, "builder: expected 2 cells, got \(cells.count)")
        if cells.count == 2 {
            expect(cells[0].count == 3 && cells[1].count == 1, "builder: counts \(cells[0].count), \(cells[1].count)")
            expect(cells[0].bestRssi == -50, "builder: best RSSI \(cells[0].bestRssi)")
            expect(cells[0].sumRssi == -210, "builder: RSSI sum \(cells[0].sumRssi)")
            expect(abs(cells[0].meanRssi + 70.0) < 1e-9, "builder: mean RSSI \(cells[0].meanRssi)")
            expect(abs(cells[0].lat - 28.4185) < 1e-9 && abs(cells[0].lng + 81.5812) < 1e-9,
                   "builder: cell centre \(cells[0].lat), \(cells[0].lng)")
            expect(cells[0].key == "284185,-815812", "builder: key \(cells[0].key)")
        }
        // A positive or absurd RSSI counts as the weakest reading.
        var odd = Builder()
        odd.add(lat: 10, lng: 10, rssi: 20)
        odd.add(lat: 10, lng: 10, rssi: -4000)
        let oddCells: [MapHeatCell] = odd.build()
        expect(oddCells.count == 1 && oddCells[0].bestRssi == -127 && oddCells[0].sumRssi == -254,
               "builder: implausible RSSI not clamped")
        // The cap keeps the heaviest cells.
        var many = Builder()
        for i in 0..<(maxCells + 50) {
            many.add(lat: 10.0 + Double(i) * 0.001, lng: 20.0, rssi: -80)
        }
        many.add(lat: 10.0 + Double(maxCells + 10) * 0.001, lng: 20.0, rssi: -80)
        let capped: [MapHeatCell] = many.build()
        expect(capped.count == maxCells, "builder: cap gave \(capped.count)")
        expect(capped.first?.count == 2, "builder: heaviest cell is not first")

        // Weights.
        expect(weights([], by: .packets).isEmpty, "weights: empty in, empty out")
        let wp: [Double] = weights(cells, by: .packets)
        if wp.count == 2 {
            expect(abs(wp[0] - 1.0) < 1e-12, "weights: packets max is \(wp[0])")
            expect(abs(wp[1] - log(2.0) / log(4.0)) < 1e-12, "weights: packets second is \(wp[1])")
        } else {
            expect(false, "weights: packets count \(wp.count)")
        }
        let ws: [Double] = weights(cells, by: .signal)
        if ws.count == 2 {
            // Strengths 50 (-50 dBm) and 40 (-60 dBm).
            expect(abs(ws[0] - 1.0) < 1e-12 && abs(ws[1] - 0.8) < 1e-12, "weights: signal \(ws)")
        } else {
            expect(false, "weights: signal count \(ws.count)")
        }
        let weak = MapHeatCell(key: "k", lat: 1, lng: 1, count: 0, bestRssi: -127, sumRssi: 0)
        expect(weights([weak], by: .packets) == [0.0], "weights: no strength gives 0")
        expect(weights([weak], by: .signal) == [1.0], "weights: lone weak signal is the maximum")
        for w in wp + ws {
            expect(w >= 0 && w <= 1, "weights: \(w) outside 0...1")
        }

        // Colour ramp: the four anchors, clamping, and no channel out of range on the way.
        let blue = color(0)
        let green = color(1.0 / 3.0)
        let yellow = color(2.0 / 3.0)
        let red = color(1)
        expect(blue.r == 0 && blue.g == 0 && blue.b == 255, "color(0) is \(blue)")
        expect(green.r == 0 && green.g == 255 && green.b == 0, "color(1/3) is \(green)")
        expect(yellow.r == 255 && yellow.g == 255 && yellow.b == 0, "color(2/3) is \(yellow)")
        expect(red.r == 255 && red.g == 0 && red.b == 0, "color(1) is \(red)")
        let under = color(-3)
        let over = color(7)
        let nan = color(Double.nan)
        expect(under.b == 255 && over.r == 255 && over.g == 0 && nan.b == 255, "color: not clamped")
        var lastRed: Int = -1
        var lastBlue: Int = 256
        for i in 0...300 {
            let c = color(Double(i) / 300.0)
            expect(c.r >= 0 && c.r <= 255 && c.g >= 0 && c.g <= 255 && c.b >= 0 && c.b <= 255,
                   "color(\(i)/300) out of range: \(c)")
            expect(c.r >= lastRed, "color: red falls at \(i)/300")
            expect(c.b <= lastBlue, "color: blue rises at \(i)/300")
            lastRed = c.r
            lastBlue = c.b
        }

        // Levels.
        expect(level(0) == 0 && level(-1) == 0 && level(Double.nan) == 0 && level(0.01) == 0, "level: no heat is 0")
        expect(level(1) == levels && level(5) == levels, "level(1) is \(level(1))")
        expect(level(0.03) == 1, "level(0.03) is \(level(0.03))")
        var lastLevel: Int = 0
        for i in 0...100 {
            let l: Int = level(Double(i) / 100.0)
            expect(l >= lastLevel && l <= levels, "level: not rising at \(i)/100")
            lastLevel = l
        }
        let dimLow = levelColor(1)
        let dimHigh = levelColor(levels)
        expect(dimLow.b > 0 && dimLow.b < 255 && dimLow.r == 0, "levelColor(1) is \(dimLow)")
        expect(dimHigh.r > dimLow.b && dimHigh.g == 0 && dimHigh.b == 0, "levelColor(max) is \(dimHigh)")

        // Raster.
        expect(raster(width: 0, height: 5, spots: [], radius: 3).isEmpty, "raster: empty plot")
        let none: [UInt8] = raster(width: 4, height: 3, spots: [], radius: 3)
        expect(none.count == 12 && !none.contains(where: { (v: UInt8) -> Bool in v != 0 }), "raster: no spots, no heat")
        let one: [UInt8] = raster(width: 21, height: 21, spots: [(c: 10, r: 10, weight: 1.0)], radius: 5)
        expect(one.count == 441, "raster: size \(one.count)")
        if one.count == 441 {
            expect(Int(one[10 * 21 + 10]) == levels, "raster: centre is \(one[10 * 21 + 10])")
            expect(one[10 * 21 + 13] < one[10 * 21 + 10] && one[10 * 21 + 13] > 0, "raster: no falloff")
            expect(one[10 * 21 + 13] == one[13 * 21 + 10] && one[10 * 21 + 7] == one[10 * 21 + 13],
                   "raster: not symmetric")
            expect(one[10 * 21 + 16] == 0 && one[0] == 0, "raster: heat past the radius")
        }
        // The stronger of two overlapping spots wins; a spot off the plot still reaches in.
        let two: [UInt8] = raster(width: 12, height: 5, spots: [(c: 3, r: 2, weight: 0.3), (c: 4, r: 2, weight: 1.0)],
                                  radius: 4)
        if two.count == 60 {
            expect(Int(two[2 * 12 + 4]) == levels, "raster: overlap centre is \(two[2 * 12 + 4])")
            expect(two[2 * 12 + 3] > UInt8(level(0.3)), "raster: the weaker spot won the overlap")
        } else {
            expect(false, "raster: overlap size \(two.count)")
        }
        let edge: [UInt8] = raster(width: 6, height: 6, spots: [(c: -2, r: 3, weight: 1.0)], radius: 4)
        expect(edge.count == 36 && edge[3 * 6] > 0 && edge[3 * 6 + 5] == 0, "raster: off-plot spot")
        let far: [UInt8] = raster(width: 6, height: 6, spots: [(c: 500, r: 3, weight: 1.0)], radius: 4)
        expect(!far.contains(where: { (v: UInt8) -> Bool in v != 0 }), "raster: far spot leaked in")

        // Labels and radii.
        expect(MapHeatRadius.small.meters < MapHeatRadius.medium.meters
               && MapHeatRadius.medium.meters < MapHeatRadius.large.meters, "radius: not rising")
        expect(MapHeatMetric(rawValue: "signal") == .signal && MapHeatMetric(rawValue: "x") == nil, "metric raw values")
        return fails
    }
}
