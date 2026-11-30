import Foundation

/// How the band preview is drawn: the five LEDs as plain dots, or spread through the puck the way
/// its diffuser does. The style, its amounts and the silhouette on the face are the user's choice
/// (SETTINGS → BAND PREVIEW) and are kept across launches.
struct BandFaceStyle: Equatable {
    enum Kind: Int, CaseIterable {
        case dots = 0, glow, ring, frosted
        var label: String {
            switch self {
            case .dots: return "Five dots"
            case .glow: return "Soft glow"
            case .ring: return "Edge ring"
            case .frosted: return "Frosted face"
            }
        }
    }
    enum Silhouette: Int, CaseIterable {
        case none = 0, classic, custom
        var label: String {
            switch self {
            case .none: return "None"
            case .classic: return "Three circles"
            case .custom: return "My image"
            }
        }
    }

    var kind: Kind = .dots
    /// How far each LED's light spreads, 0...1.
    var spread: Double = 0.5
    /// How wide the edge ring is, 0...1 (edge ring style).
    var ring: Double = 0.5
    /// Overall brightness of the glow, 0...1.
    var gain: Double = 0.5
    var silhouette: Silhouette = .classic
    /// 0 = the silhouette cannot be seen, 1 = solid.
    var silhouetteOpacity: Double = 0.6
    /// Size of the silhouette on the face, 0...1.
    var silhouetteSize: Double = 0.5
    /// The user's own silhouette: size x size coverage values (0 = clear, 255 = shape), or empty.
    var customMask: [UInt8] = []
    /// false: the shape is a lit emblem on the face. true: a STENCIL, like a carved pumpkin - light
    /// only comes through where the stencil is cut.
    var stencil: Bool = false
    /// Swap what is shape and what is not (which part is cut out / lit).
    var invert: Bool = false
    /// Turns a soft picture into a hard-edged stencil: where the cut falls, 0...1 (0.5 = middle).
    var cut: Double = 0.5
    /// 0 = the picture as it is (soft edges), 1 = a hard two-tone stencil.
    var hardness: Double = 0.0

    private static let key: String = "band.face.style.v1"

    static func load() -> BandFaceStyle {
        var s = BandFaceStyle()
        guard let d = UserDefaults.standard.dictionary(forKey: key) else { return s }
        if let v = d["kind"] as? Int, let k = Kind(rawValue: v) { s.kind = k }
        if let v = d["spread"] as? Double { s.spread = v }
        if let v = d["ring"] as? Double { s.ring = v }
        if let v = d["gain"] as? Double { s.gain = v }
        if let v = d["sil"] as? Int, let k = Silhouette(rawValue: v) { s.silhouette = k }
        if let v = d["silOpacity"] as? Double { s.silhouetteOpacity = v }
        if let v = d["silSize"] as? Double { s.silhouetteSize = v }
        if let v = d["stencil"] as? Bool { s.stencil = v }
        if let v = d["invert"] as? Bool { s.invert = v }
        if let v = d["cut"] as? Double { s.cut = v }
        if let v = d["hardness"] as? Double { s.hardness = v }
        if let v = d["mask"] as? Data, v.count == BandFaceRender.size * BandFaceRender.size { s.customMask = [UInt8](v) }
        return s
    }

    func save() {
        var d: [String: Any] = ["kind": kind.rawValue, "spread": spread, "ring": ring, "gain": gain,
                                "sil": silhouette.rawValue, "silOpacity": silhouetteOpacity, "silSize": silhouetteSize,
                                "stencil": stencil, "invert": invert, "cut": cut, "hardness": hardness]
        if customMask.count == BandFaceRender.size * BandFaceRender.size { d["mask"] = Data(customMask) }
        UserDefaults.standard.set(d, forKey: BandFaceStyle.key)
    }
}

/// Draws the band's face as a grid of colours for a style. Pure maths: the weights of the five
/// LEDs on every cell are worked out once per style and reused for every frame.
enum BandFaceRender {
    /// The full face is size x size cells (the VFD preview's own size); a silhouette picture is
    /// kept at this size. Smaller faces (tiles, list rows) are rendered at their own size.
    static let size: Int = 55

    private struct Plan {
        var n: Int
        var style: BandFaceStyle
        /// size*size*5 weights: how much of LED k reaches each cell.
        var weights: [Float]
        /// size*size silhouette coverage 0...1 (already scaled and placed).
        var mask: [Float]
        /// size*size faint body tone (the unlit puck).
        var body: [Float]
    }

    private static let lock: NSLock = NSLock()
    private static var plans: [Int: Plan] = [:]

    /// LED centres in cells: centre, top-right, bottom-right, bottom-left, top-left.
    private static func ledCentres(_ size: Int) -> [(x: Double, y: Double)] {
        let c: Double = Double(size - 1) / 2.0
        let off: Double = Double(size) * 0.264
        return [(c, c), (c + off, c - off), (c + off, c + off), (c - off, c + off), (c - off, c - off)]
    }

    /// Signed distance to the puck's rounded square (negative inside), in cells.
    private static func puckDistance(_ size: Int, _ x: Double, _ y: Double, half: Double, radius: Double) -> Double {
        let c: Double = Double(size - 1) / 2.0
        let dx: Double = max(abs(x - c) - (half - radius), 0)
        let dy: Double = max(abs(y - c) - (half - radius), 0)
        return (dx * dx + dy * dy).squareRoot() - radius
    }

    /// The three-circle silhouette: coverage 0...1 at a cell, for a scale (1 = default size).
    private static func classic(_ size: Int, _ x: Double, _ y: Double, _ scale: Double) -> Double {
        let c: Double = Double(size - 1) / 2.0
        let u: Double = Double(size) / 360.0 * scale
        func disc(_ px: Double, _ py: Double, _ r: Double) -> Double {
            let d: Double = ((x - px) * (x - px) + (y - py) * (y - py)).squareRoot()
            return min(1, max(0, r - d + 0.5))
        }
        return max(disc(c, c + 10 * u, 34 * u), max(disc(c - 32 * u, c - 28 * u, 21 * u), disc(c + 32 * u, c - 28 * u, 21 * u)))
    }

    /// The user's mask (kept at the full size) sampled at a cell of an n-cell face, for a scale
    /// about the centre.
    private static func custom(_ n: Int, _ mask: [UInt8], _ x: Double, _ y: Double, _ scale: Double) -> Double {
        if mask.count != size * size { return 0 }
        let c: Double = Double(n - 1) / 2.0, full: Double = Double(size - 1) / 2.0
        let k: Double = Double(size) / Double(n)
        let sx: Int = Int(((x - c) / scale * k + full).rounded()), sy: Int = Int(((y - c) / scale * k + full).rounded())
        if sx < 0 || sy < 0 || sx >= size || sy >= size { return 0 }
        return Double(mask[sy * size + sx]) / 255.0
    }

    private static func build(_ style: BandFaceStyle, _ n: Int) -> Plan {
        let size: Int = n
        var weights = [Float](repeating: 0, count: n * n * 5)
        var mask = [Float](repeating: 0, count: n * n)
        var body = [Float](repeating: 0, count: n * n)
        let centres = ledCentres(n)
        let half: Double = Double(n) * 0.417, radius: Double = Double(n) * 0.16
        let unit: Double = Double(n) / 360.0
        let spread: Double = 0.45 + 1.1 * min(1, max(0, style.spread))
        let silScale: Double = 0.55 + 0.9 * min(1, max(0, style.silhouetteSize))
        let ringWidth: Double = (10.0 + 40.0 * min(1, max(0, style.ring))) * unit
        func gauss(_ x: Double, _ y: Double, _ p: (x: Double, y: Double), _ sigma: Double) -> Double {
            let d2: Double = (x - p.x) * (x - p.x) + (y - p.y) * (y - p.y)
            return exp(-d2 / (2 * sigma * sigma))
        }
        for yy in 0..<n {
            for xx in 0..<n {
                let x: Double = Double(xx), y: Double = Double(yy)
                let cell: Int = yy * n + xx
                let d: Double = puckDistance(n, x, y, half: half, radius: radius)
                let inside: Double = min(1, max(0, 0.5 - d))
                var m: Double = 0
                switch style.silhouette {
                case .none: m = 0
                case .classic: m = classic(n, x, y, silScale)
                case .custom: m = custom(n, style.customMask, x, y, silScale * 0.9)
                }
                if style.silhouette != .none {
                    // Stencil cut: push the coverage towards two tones around the cut level.
                    let h: Double = min(1, max(0, style.hardness))
                    if h > 0 {
                        let steep: Double = 1 + 40 * h * h
                        m = min(1, max(0, (m - min(0.98, max(0.02, 1 - style.cut))) * steep + 0.5))
                    }
                    if style.invert { m = 1 - m }
                }
                mask[cell] = Float(m * inside)
                body[cell] = Float(inside * 0.035)
                for k in 0..<5 {
                    var w: Double = 0
                    switch style.kind {
                    case .dots:
                        w = 0
                    case .glow:
                        w = (gauss(x, y, centres[k], 46 * unit * spread) + 0.9 * gauss(x, y, centres[k], 14 * unit)) * inside
                    case .ring:
                        if k == 0 {
                            // The centre LED lights the middle of the face (and the silhouette on it).
                            w = 0.55 * gauss(x, y, centres[0], 40 * unit * spread) * inside
                        } else {
                            // The corners feed a band of light just inside the edge.
                            let band: Double = min(1, max(0, (d + ringWidth) / 2.0)) * min(1, max(0, 0.5 - d))
                            w = 1.7 * band * gauss(x, y, centres[k], 95 * unit * spread)
                        }
                    case .frosted:
                        w = (k == 0 ? 0.75 * gauss(x, y, centres[k], 60 * unit * spread)
                                    : 0.95 * gauss(x, y, centres[k], 80 * unit * spread)) * inside
                    }
                    weights[cell * 5 + k] = Float(w)
                }
            }
        }
        _ = size
        return Plan(n: n, style: style, weights: weights, mask: mask, body: body)
    }

    /// The face as size*size*3 bytes (red, green, blue per cell, row by row) for five LED colours
    /// (display colours 0...1, nil = off). Empty for the dots style, which is drawn as discs.
    static func render(_ leds: [(r: Double, g: Double, b: Double)?], _ style: BandFaceStyle, size n: Int = BandFaceRender.size) -> [UInt8] {
        if style.kind == .dots || leds.count < 5 || n < 8 || n > 160 { return [] }
        lock.lock()
        if plans[n] == nil || plans[n]!.style != style {
            if plans.count > 8 { plans.removeAll() }
            plans[n] = build(style, n)
        }
        let p: Plan = plans[n]!
        lock.unlock()
        var out = [UInt8](repeating: 0, count: n * n * 3)
        var lr = [Float](repeating: 0, count: 5), lg = [Float](repeating: 0, count: 5), lb = [Float](repeating: 0, count: 5)
        for k in 0..<5 {
            if let c = leds[k] { lr[k] = Float(c.r); lg[k] = Float(c.g); lb[k] = Float(c.b) }
        }
        let gain: Float = Float(0.7 + 1.8 * min(1, max(0, style.gain)))
        let t: Float = Float(min(1, max(0, style.silhouetteOpacity)))
        for cell in 0..<(n * n) {
            var r: Float = p.body[cell], g: Float = p.body[cell], b: Float = p.body[cell]
            let base: Int = cell * 5
            for k in 0..<5 {
                let w: Float = p.weights[base + k]
                if w == 0 { continue }
                r += w * lr[k]; g += w * lg[k]; b += w * lb[k]
            }
            if style.silhouette != .none {
                if style.stencil {
                    // A carving: the uncut part holds the light back, the cut lets it through.
                    let pass: Float = 1 - t * (1 - p.mask[cell])
                    r *= pass; g *= pass; b *= pass
                } else {
                    // An emblem on the face, lit by the centre LED.
                    let m: Float = p.mask[cell] * t
                    if m > 0 {
                        r = r * (1 - m) + m * lr[0] * 1.1
                        g = g * (1 - m) + m * lg[0] * 1.1
                        b = b * (1 - m) + m * lb[0] * 1.1
                    }
                }
            }
            func tone(_ v: Float) -> UInt8 {
                let x: Float = 1 - Float(exp(Double(-v * gain)))
                return UInt8(max(0, min(255, Int((x * 255).rounded()))))
            }
            out[cell * 3] = tone(r); out[cell * 3 + 1] = tone(g); out[cell * 3 + 2] = tone(b)
        }
        return out
    }

    /// A size x size coverage mask from a greyscale picture (`pixels`: w*h bytes, 0 = black) and
    /// its alpha (`alpha`, same size, or empty when the picture has none): the shape is whatever is
    /// opaque, or - for a picture with no transparency - whatever is darker than the background.
    static func mask(gray pixels: [UInt8], alpha: [UInt8], width w: Int, height h: Int) -> [UInt8] {
        let n: Int = size
        guard w > 0, h > 0, pixels.count >= w * h else { return [] }
        var useAlpha: Bool = false
        if alpha.count >= w * h {
            var lo: UInt8 = 255
            for a in alpha.prefix(w * h) where a < lo { lo = a }
            useAlpha = lo < 250
        }
        // Without transparency: the corners say what the background is.
        let corners: [Int] = [0, w - 1, (h - 1) * w, h * w - 1]
        let background: Int = corners.map { Int(pixels[$0]) }.reduce(0, +) / 4
        var out = [UInt8](repeating: 0, count: n * n)
        let side: Int = max(w, h)
        for yy in 0..<n {
            for xx in 0..<n {
                let sx: Int = xx * side / n - (side - w) / 2, sy: Int = yy * side / n - (side - h) / 2
                if sx < 0 || sy < 0 || sx >= w || sy >= h { continue }
                let i: Int = sy * w + sx
                if useAlpha {
                    out[yy * n + xx] = alpha[i]
                } else {
                    let diff: Int = abs(Int(pixels[i]) - background)
                    out[yy * n + xx] = UInt8(min(255, diff * 3))
                }
            }
        }
        return out
    }
}
