import Foundation

/// How the band preview is drawn: the five LEDs as plain dots, or spread through the puck the way
/// its diffuser does. The style, its amounts and the silhouette on the face are the user's choice
/// (SETTINGS → BAND PREVIEW) and are kept across launches.
struct BandFaceStyle: Equatable {
    enum Kind: Int, CaseIterable {
        case dots = 0, glow, ring, frosted, puck
        var label: String {
            switch self {
            case .puck: return "Puck (ring + artwork)"
            case .dots: return "Five dots"
            case .glow: return "Soft glow"
            case .ring: return "Edge ring"
            case .frosted: return "Frosted face"
            }
        }
    }
    enum Silhouette: Int, CaseIterable {
        case none = 0, classic, custom, rings
        var label: String {
            switch self {
            case .rings: return "Three rings"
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
    var silhouetteSize: Double = 0.25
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
    /// The user's picture in colour: size x size x 3 bytes, or empty. Its colours tint the light
    /// that comes through it (PUCK style).
    var customRGB: [UInt8] = []
    /// How much the picture's own colours tint the light, 0 (white light) ... 1 (full colour).
    var tint: Double = 0.6
    /// How strongly the centre LED backlights the artwork compared with the corners, 0...1.
    var backlight: Double = 0.6
    /// The faint tone of the unlit puck. Off for a face that must be black wherever no light falls
    /// (not saved: a drawing choice, not a setting).
    var showBody: Bool = true

    private static let key: String = "band.face.style.v1"

    /// The style as a property list (what is saved, and what the iPhone sends the watch).
    func dictionary() -> [String: Any] {
        var d: [String: Any] = ["kind": kind.rawValue, "spread": spread, "ring": ring, "gain": gain,
                                "sil": silhouette.rawValue, "silOpacity": silhouetteOpacity, "silSize": silhouetteSize,
                                "stencil": stencil, "invert": invert, "cut": cut, "hardness": hardness,
                                "tint": tint, "backlight": backlight, "sizeV": 2]
        let cells: Int = BandFaceRender.size * BandFaceRender.size
        if customMask.count == cells { d["mask"] = Data(customMask) }
        if customRGB.count == cells * 3 { d["rgb"] = Data(customRGB) }
        return d
    }

    init() {}

    init(dictionary d: [String: Any]) {
        if let v = d["kind"] as? Int, let k = Kind(rawValue: v) { kind = k }
        if let v = d["spread"] as? Double { spread = v }
        if let v = d["ring"] as? Double { ring = v }
        if let v = d["gain"] as? Double { gain = v }
        if let v = d["sil"] as? Int, let k = Silhouette(rawValue: v) { silhouette = k }
        if let v = d["silOpacity"] as? Double { silhouetteOpacity = v }
        if let v = d["silSize"] as? Double {
            // The size slider's range grew: an older saved value keeps the size it had.
            silhouetteSize = (d["sizeV"] as? Int ?? 1) >= 2 ? v : min(1, max(0, (0.05 + 0.9 * v) / 2.4))
        }
        if let v = d["stencil"] as? Bool { stencil = v }
        if let v = d["invert"] as? Bool { invert = v }
        if let v = d["cut"] as? Double { cut = v }
        if let v = d["hardness"] as? Double { hardness = v }
        if let v = d["tint"] as? Double { tint = v }
        if let v = d["backlight"] as? Double { backlight = v }
        let cells: Int = BandFaceRender.size * BandFaceRender.size
        if let v = d["mask"] as? Data, v.count == cells { customMask = [UInt8](v) }
        if let v = d["rgb"] as? Data, v.count == cells * 3 { customRGB = [UInt8](v) }
    }

    /// The style as bytes (for the watch), and back.
    func packed() -> Data? {
        return try? PropertyListSerialization.data(fromPropertyList: dictionary(), format: .binary, options: 0)
    }

    init?(packed data: Data) {
        guard let any = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let d = any as? [String: Any] else { return nil }
        self.init(dictionary: d)
    }

    static func load() -> BandFaceStyle {
        guard let d = UserDefaults.standard.dictionary(forKey: key) else { return BandFaceStyle() }
        return BandFaceStyle(dictionary: d)
    }

    func save() {
        UserDefaults.standard.set(dictionary(), forKey: BandFaceStyle.key)
    }

    // The style in use, read once and shared by every face on screen (any thread).
    private static let currentLock: NSLock = NSLock()
    private static var cached: BandFaceStyle? = nil

    static var current: BandFaceStyle {
        currentLock.lock(); defer { currentLock.unlock() }
        if let c = cached { return c }
        let s: BandFaceStyle = load()
        cached = s
        return s
    }

    /// Make `style` the one in use and save it.
    static func setCurrent(_ style: BandFaceStyle) {
        currentLock.lock(); cached = style; currentLock.unlock()
        style.save()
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
        /// size*size*5 weights of the LEDs seen DIRECTLY (no diffusing layer in the way): what
        /// shows through a stencil's cut.
        var direct: [Float]
        /// size*size silhouette coverage 0...1 (already scaled and placed).
        var mask: [Float]
        /// size*size faint body tone (the unlit puck).
        var body: [Float]
        /// PUCK style: size*size*5 weights of the backlight behind the face, how much of the face
        /// (inside the ring) each cell is, and the artwork's tint per cell (red, green, blue).
        var back: [Float]
        var inner: [Float]
        var tint: [Float]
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
    private static func classic(_ size: Int, _ x: Double, _ y: Double, _ scale: Double, shrink: Double = 0) -> Double {
        let c: Double = Double(size - 1) / 2.0
        let u: Double = Double(size) / 360.0 * scale
        func disc(_ px: Double, _ py: Double, _ r: Double) -> Double {
            let d: Double = ((x - px) * (x - px) + (y - py) * (y - py)).squareRoot()
            return min(1, max(0, r - d + 0.5))
        }
        return max(disc(c, c + 10 * u, 34 * u - shrink), max(disc(c - 32 * u, c - 28 * u, 21 * u - shrink), disc(c + 32 * u, c - 28 * u, 21 * u - shrink)))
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
        var direct = [Float](repeating: 0, count: n * n * 5)
        var back = [Float](repeating: 0, count: n * n * 5)
        var inner = [Float](repeating: 0, count: n * n)
        var tint = [Float](repeating: 1, count: n * n * 3)
        let hasColour: Bool = style.silhouette == .custom && style.customRGB.count == BandFaceRender.size * BandFaceRender.size * 3
        let tintAmount: Double = min(1, max(0, style.tint))
        let centreShare: Double = min(1, max(0, style.backlight))
        var mask = [Float](repeating: 0, count: n * n)
        var body = [Float](repeating: 0, count: n * n)
        let centres = ledCentres(n)
        let half: Double = Double(n) * 0.417, radius: Double = Double(n) * 0.16
        let unit: Double = Double(n) / 360.0
        let spread: Double = 0.45 + 1.1 * min(1, max(0, style.spread))
        let silScale: Double = 0.5 + 2.4 * min(1, max(0, style.silhouetteSize))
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
                case .rings:
                    // The outline of the three circles: the shape less a slightly smaller one.
                    m = max(0, classic(n, x, y, silScale) - classic(n, x, y, silScale, shrink: max(1.6, Double(n) * 0.035)))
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
                if style.kind == .puck {
                    // The face is what lies inside the ring.
                    inner[cell] = Float(min(1, max(0, (-d - ringWidth) / 1.6)))
                    if hasColour {
                        let silK: Double = silScale * 0.9
                        let full: Double = Double(BandFaceRender.size - 1) / 2.0, c0: Double = Double(n - 1) / 2.0
                        let kk: Double = Double(BandFaceRender.size) / Double(n)
                        let sx: Int = Int(((x - c0) / silK * kk + full).rounded()), sy: Int = Int(((y - c0) / silK * kk + full).rounded())
                        if sx >= 0 && sy >= 0 && sx < BandFaceRender.size && sy < BandFaceRender.size {
                            let i: Int = (sy * BandFaceRender.size + sx) * 3
                            let cr: Double = Double(style.customRGB[i]), cg: Double = Double(style.customRGB[i + 1]), cb: Double = Double(style.customRGB[i + 2])
                            let top: Double = max(1, max(cr, max(cg, cb)))
                            // The colour as a filter: its brightest channel passes everything.
                            tint[cell * 3] = Float(1 - tintAmount * (1 - cr / top))
                            tint[cell * 3 + 1] = Float(1 - tintAmount * (1 - cg / top))
                            tint[cell * 3 + 2] = Float(1 - tintAmount * (1 - cb / top))
                        }
                    }
                }
                mask[cell] = Float(m * inside)
                body[cell] = style.showBody ? Float(inside * 0.035) : 0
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
                    case .puck:
                        // The corners feed a wide band of light round the edge; the colours run
                        // into each other along it.
                        if k > 0 {
                            let band: Double = min(1, max(0, (d + ringWidth) / 1.6)) * min(1, max(0, 0.5 - d))
                            w = 1.9 * band * gauss(x, y, centres[k], 105 * unit * spread)
                        }
                    case .frosted:
                        w = (k == 0 ? 0.75 * gauss(x, y, centres[k], 60 * unit * spread)
                                    : 0.95 * gauss(x, y, centres[k], 80 * unit * spread)) * inside
                    }
                    weights[cell * 5 + k] = Float(w)
                    if style.kind == .puck {
                        // Behind the face: mostly the centre LED, with the corners spilling in.
                        back[cell * 5 + k] = Float(k == 0 ? (0.35 + 1.25 * centreShare) * gauss(x, y, centres[0], 78 * unit * spread)
                                                          : (0.75 - 0.5 * centreShare) * gauss(x, y, centres[k], 70 * unit * spread))
                    }
                    // Seen through a cut: the LED itself, tight and bright, with a little bloom.
                    direct[cell * 5 + k] = Float((1.5 * gauss(x, y, centres[k], 17 * unit) + 0.35 * gauss(x, y, centres[k], 46 * unit)) * inside)
                }
            }
        }
        _ = size
        return Plan(n: n, style: style, weights: weights, direct: direct, mask: mask, body: body, back: back, inner: inner, tint: tint)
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
            if style.kind == .puck {
                // The face: opaque except where the artwork lets the backlight through. The layer's
                // opacity says how much still glows through the plain face.
                var br: Float = 0, bg: Float = 0, bb: Float = 0
                for k in 0..<5 {
                    let w: Float = p.back[base + k]
                    if w == 0 { continue }
                    br += w * lr[k]; bg += w * lg[k]; bb += w * lb[k]
                }
                let art: Float = style.silhouette == .none ? 0 : p.mask[cell]
                let pass: Float = (art + (1 - art) * (1 - t)) * p.inner[cell]
                r += br * pass * p.tint[cell * 3]
                g += bg * pass * p.tint[cell * 3 + 1]
                b += bb * pass * p.tint[cell * 3 + 2]
            } else if style.silhouette != .none {
                if style.stencil {
                    // The face is a LAYER over the LEDs with the shape CUT into it. Through the
                    // layer the light arrives spread out and held back by the layer's opacity;
                    // through the cut the LEDs are seen directly.
                    var dr: Float = 0, dg: Float = 0, db: Float = 0
                    for k in 0..<5 {
                        let w: Float = p.direct[base + k]
                        if w == 0 { continue }
                        dr += w * lr[k]; dg += w * lg[k]; db += w * lb[k]
                    }
                    let cut: Float = p.mask[cell]
                    let through: Float = (1 - t) * (1 - cut)
                    r = r * through + cut * (dr + 0.35 * r)
                    g = g * through + cut * (dg + 0.35 * g)
                    b = b * through + cut * (db + 0.35 * b)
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
    /// opaque, or - for a picture with no transparency - its brightness (bright = lets light through).
    static func mask(gray pixels: [UInt8], alpha: [UInt8], width w: Int, height h: Int) -> [UInt8] {
        let n: Int = size
        guard w > 0, h > 0, pixels.count >= w * h else { return [] }
        var useAlpha: Bool = false
        if alpha.count >= w * h {
            var lo: UInt8 = 255
            for a in alpha.prefix(w * h) where a < lo { lo = a }
            useAlpha = lo < 250
        }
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
                    // Any picture: its bright parts let light through (INVERT swaps that).
                    out[yy * n + xx] = pixels[i]
                }
            }
        }
        return out
    }
}

extension BandFaceRender {
    /// A picture's colours at the face's own size: size x size x 3 bytes from `rgb` (w*h*3).
    static func colours(rgb: [UInt8], width w: Int, height h: Int) -> [UInt8] {
        let n: Int = size
        guard w > 0, h > 0, rgb.count >= w * h * 3 else { return [] }
        var out = [UInt8](repeating: 0, count: n * n * 3)
        let side: Int = max(w, h)
        for yy in 0..<n {
            for xx in 0..<n {
                let sx: Int = xx * side / n - (side - w) / 2, sy: Int = yy * side / n - (side - h) / 2
                if sx < 0 || sy < 0 || sx >= w || sy >= h { continue }
                let i: Int = (sy * w + sx) * 3, o: Int = (yy * n + xx) * 3
                out[o] = rgb[i]; out[o + 1] = rgb[i + 1]; out[o + 2] = rgb[i + 2]
            }
        }
        return out
    }
}
