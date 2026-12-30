import Foundation

// How every band face in the app is drawn, chosen once for both themes (SETTINGS → BAND DISPLAY):
// the VFD theme's dot-matrix face, or the Standard theme's smooth face. Also the shared cache of
// band timelines for lists of packets, and the cells a dot-matrix face lights.

/// SETTINGS → BAND DISPLAY.
enum BandDisplayMode: String, CaseIterable, Identifiable {
    /// The VFD dot-matrix band: lit cells in true colour, in the BAND PREVIEW style.
    case dotMatrix = "dots"
    /// The Standard theme's smooth band face (the pale puck with its diffuser ring).
    case smooth = "smooth"

    var id: String { return rawValue }

    var label: String {
        switch self {
        case .dotMatrix: return "DOT MATRIX"
        case .smooth: return "SMOOTH"
        }
    }
}

/// The stored BAND DISPLAY choice (UserDefaults `band_display_mode` = "dots" / "smooth").
///
/// Until the user picks one, the mode is what each theme showed before this setting existed: the
/// VFD theme draws the dot-matrix band unless its old switch BAND PREVIEW: STANDARD
/// (`vfd_band_preview_standard`) was on, and the Standard theme draws the smooth band. The first
/// explicit choice is stored and then holds in both themes.
enum BandDisplay {
    static let key: String = "band_display_mode"
    /// The switch this setting replaces (VFD theme: smooth band face at the top of the Lab).
    static let legacyStandardBandKey: String = "vfd_band_preview_standard"
    /// VFDSettings.themeKey and the VFD theme's raw value (kept as text: Core does not see VFD/).
    private static let themeKey: String = "MMUITheme"
    private static let vfdThemeRaw: String = "vfd"

    /// The mode in use.
    static var mode: BandDisplayMode {
        if let raw = UserDefaults.standard.string(forKey: key), let chosen = BandDisplayMode(rawValue: raw) {
            return chosen
        }
        return inherited
    }

    /// True once the user has picked a mode in SETTINGS.
    static var isChosen: Bool {
        guard let raw = UserDefaults.standard.string(forKey: key) else { return false }
        return BandDisplayMode(rawValue: raw) != nil
    }

    /// The mode while nothing is stored: what the theme on screen showed before the setting.
    static var inherited: BandDisplayMode {
        let theme: String = (UserDefaults.standard.string(forKey: themeKey) ?? "").lowercased()
        if theme == vfdThemeRaw {
            return legacyStandardBand ? BandDisplayMode.smooth : BandDisplayMode.dotMatrix
        }
        return BandDisplayMode.smooth
    }

    /// Store the user's choice (both themes follow it from now on).
    static func set(_ mode: BandDisplayMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: key)
    }

    static var isSmooth: Bool { return mode == BandDisplayMode.smooth }

    private static var legacyStandardBand: Bool {
        let value: Any? = UserDefaults.standard.object(forKey: legacyStandardBandKey)
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        if let text = value as? String { return text.lowercased() == "true" }
        return false
    }
}

/// Band timelines by packet hex, kept between frames: lists of packets ask for the same ones over
/// and over, and building one runs the band's effect engine. Bounded; safe from any thread.
enum BandTimelineCache {
    private static let lock: NSLock = NSLock()
    private static var made: [String: BandTimeline] = [:]
    private static var none: Set<String> = []
    private static let maxMade: Int = 300
    private static let maxNone: Int = 3000
    /// plays(_:) answers by hex, kept apart from the timelines themselves.
    private static var playable: [String: Bool] = [:]
    private static let maxPlayable: Int = 20000

    /// The timeline of `hex` (BandFrameGenerator.timeline(fromHex:)), nil when the packet has no
    /// playable effect. Built once per hex.
    static func timeline(_ hex: String) -> BandTimeline? {
        if hex.isEmpty { return nil }
        lock.lock()
        if let hit = made[hex] {
            lock.unlock()
            return hit
        }
        if none.contains(hex) {
            lock.unlock()
            return nil
        }
        lock.unlock()
        let built: BandTimeline? = BandFrameGenerator.timeline(fromHex: hex)
        lock.lock()
        if let tl = built {
            if made.count >= maxMade { made.removeAll() }
            made[hex] = tl
        } else {
            if none.count >= maxNone { none.removeAll() }
            none.insert(hex)
        }
        lock.unlock()
        return built
    }

    /// Whether `hex` has an effect the band face can play. Remembered for many more packets than
    /// `made` keeps timelines, so the TX grid can sort a library of thousands every time it is
    /// read without running the effect engine again for each one.
    static func plays(_ hex: String) -> Bool {
        if hex.isEmpty { return false }
        lock.lock()
        if made[hex] != nil {
            lock.unlock()
            return true
        }
        if none.contains(hex) {
            lock.unlock()
            return false
        }
        if let known = playable[hex] {
            lock.unlock()
            return known
        }
        lock.unlock()
        let result: Bool = timeline(hex) != nil
        lock.lock()
        if playable.count >= maxPlayable { playable.removeAll() }
        playable[hex] = result
        lock.unlock()
        return result
    }

    /// The five LEDs of `hex` at `time` (seconds since the reference date), looping with `gapMs`
    /// of dark between plays; all off without a playable effect.
    static func leds(_ hex: String, time: Double, gapMs: Int = 600) -> [BandRGB] {
        guard let tl = timeline(hex) else { return Array(repeating: BandRGB.off, count: 5) }
        return leds(tl, time: time, gapMs: gapMs)
    }

    static func leds(_ tl: BandTimeline, time: Double, gapMs: Int = 600) -> [BandRGB] {
        let loop: Double = Double(max(1, tl.totalMs + max(0, gapMs)))
        let ms: Int = time.isFinite ? Int((time * 1000).truncatingRemainder(dividingBy: loop).magnitude) : 0
        return tl.leds(atMs: ms)
    }
}

/// The cells a dot-matrix band face lights: what the VFD theme draws for a face (VFDBandFace and
/// the LED discs of the dots style), as plain colours, so the Standard theme can draw the same
/// face out of round dots.
enum BandDotFace {
    /// The face as n * n * 3 bytes (red, green, blue per cell, row by row; 0 0 0 = unlit) for five
    /// LED colours (display colours 0...1, nil = off) in `style`. A diffused style is
    /// BandFaceRender's picture in the frame's six levels a channel; the dots style is five round
    /// LEDs (an off one a dotted ring in `dim`). `outline` adds the Lab's rounded square in `dim`
    /// round the face.
    static func cells(_ leds: [(r: Double, g: Double, b: Double)?], _ style: BandFaceStyle, size n: Int,
                      dim: (r: UInt8, g: UInt8, b: UInt8), outline: Bool) -> [UInt8] {
        if n < 5 || n > 160 { return [] }
        var out: [UInt8] = [UInt8](repeating: 0, count: n * n * 3)
        func put(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
            if x < 0 || y < 0 || x >= n || y >= n { return }
            let i: Int = (y * n + x) * 3
            out[i] = r
            out[i + 1] = g
            out[i + 2] = b
        }
        if outline && n >= 16 {
            // VFDLabScreen.bandFace: the four sides less the corners, then the corner cells.
            let e: Int = n - 1
            var k: Int = 4
            while k < n - 4 {
                put(k, 0, dim.r, dim.g, dim.b)
                put(k, e, dim.r, dim.g, dim.b)
                put(0, k, dim.r, dim.g, dim.b)
                put(e, k, dim.r, dim.g, dim.b)
                k += 1
            }
            let corners: [(Int, Int)] = [(2, 1), (3, 1), (1, 2), (1, 3)]
            for corner in corners {
                let dx: Int = corner.0
                let dy: Int = corner.1
                put(dx, dy, dim.r, dim.g, dim.b)
                put(e - dx, dy, dim.r, dim.g, dim.b)
                put(dx, e - dy, dim.r, dim.g, dim.b)
                put(e - dx, e - dy, dim.r, dim.g, dim.b)
            }
        }
        var five: [(r: Double, g: Double, b: Double)?] = Array(leds.prefix(5))
        while five.count < 5 { five.append(nil) }
        if style.kind != BandFaceStyle.Kind.dots && n >= 8 {
            let img: [UInt8] = BandFaceRender.render(five, style, size: n)
            if img.count == n * n * 3 {
                // Six levels a channel, as VFDBandFace.draw lights the cells.
                func q(_ v: UInt8) -> UInt8 { return UInt8((Int(v) * 5 + 127) / 255 * 51) }
                var i: Int = 0
                while i < img.count {
                    let r: UInt8 = q(img[i])
                    let g: UInt8 = q(img[i + 1])
                    let b: UInt8 = q(img[i + 2])
                    if r != 0 || g != 0 || b != 0 {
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
        let led: Int = n >= 50 ? 11 : (n >= 25 ? 7 : (n >= 17 ? 5 : 3))
        let margin: Int = n * 8 / 55
        let pitch: Int = max(led + 1, (n - led - 2 * margin) / 2)
        let m: Double = Double(led - 1) / 2.0
        let rad: Double = Double(led) / 2.0
        let limit: Double = rad * rad - 0.5
        func inDisc(_ i: Int, _ j: Int) -> Bool {
            if i < 0 || j < 0 || i >= led || j >= led { return false }
            let di: Double = Double(i) - m
            let dj: Double = Double(j) - m
            return di * di + dj * dj <= limit
        }
        var z: Int = 0
        for spot in BandLayout.spot {
            let x0: Int = margin + spot.col * pitch
            let y0: Int = margin + spot.row * pitch
            let colour: (r: Double, g: Double, b: Double)? = five[z]
            for j in 0..<led {
                for i in 0..<led {
                    if !inDisc(i, j) { continue }
                    if let c = colour {
                        put(x0 + i, y0 + j, unit(c.r), unit(c.g), unit(c.b))
                    } else {
                        let edge: Bool = !inDisc(i + 1, j) || !inDisc(i - 1, j) || !inDisc(i, j + 1) || !inDisc(i, j - 1)
                        if edge && (i + j) % 2 == 0 {
                            put(x0 + i, y0 + j, dim.r, dim.g, dim.b)
                        }
                    }
                }
            }
            z += 1
        }
        return out
    }

    private static func unit(_ v: Double) -> UInt8 {
        if !v.isFinite { return 0 }
        return UInt8(max(0, min(255, Int((v * 255).rounded()))))
    }
}
