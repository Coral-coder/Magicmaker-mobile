import Foundation

/// What the random light show is allowed to make: which kinds of effect, whether anything may
/// flash, which palette colours, and how fast. Kept across launches; the default allows everything.
/// `BandShowGenerator.next` honours it. Foundation only.
struct BandShowOptions: Equatable, Codable {
    /// The kinds of effect the generator builds.
    enum Kind: String, CaseIterable, Codable {
        case steady      // the colours just glow
        case arrange     // rotate / shuffle
        case builtIn     // a built-in effect
        case knob        // a built-in with one of its knobs turned
        case recipe      // a motion built from engine parameters
        case scenes      // a sequence of looks
        case rgb         // one LED's colour replaced by an RGB from outside the palette (an extra)

        var label: String {
            switch self {
            case .steady: return "Steady colours"
            case .arrange: return "Rotate / shuffle"
            case .builtIn: return "Built-in effects"
            case .knob: return "Built-ins, a knob turned"
            case .recipe: return "Parameter motions"
            case .scenes: return "Scene sequences"
            case .rgb: return "Any-colour RGB"
            }
        }

        /// How often the generator picks this kind when everything is allowed (out of 20).
        var weight: Int {
            switch self {
            case .steady: return 2
            case .arrange: return 3
            case .builtIn: return 5
            case .knob: return 3
            case .recipe: return 4
            case .scenes: return 3
            case .rgb: return 0
            }
        }

        /// The kinds that are a whole effect, in the order the generator draws them.
        static let bases: [Kind] = [.steady, .arrange, .builtIn, .knob, .recipe, .scenes]
    }

    /// The kinds allowed (raw values, sorted). Everything by default.
    var kinds: [String] = Kind.allCases.map { $0.rawValue }.sorted()
    /// Leave out everything that strobes, blinks, flashes or flickers.
    var noFlashing: Bool = false
    /// "Only these colours": palette indices 00...1C, sorted. Empty = every colour.
    var palette: [Int] = []
    /// The speed steps allowed (0 fast ... 3 very slow), sorted. Empty = all four.
    var speeds: [Int] = []

    static let all: BandShowOptions = BandShowOptions()

    /// Palette entries that are visible colours.
    static let colourCount: Int = 0x1D
    static let speedLabels: [String] = ["Fast · 50 ms", "Medium · 100 ms", "Slow · 250 ms", "Very slow · 500 ms"]

    // MARK: Reading

    func allows(_ kind: Kind) -> Bool { return kinds.contains(kind.rawValue) }

    /// The whole-effect kinds allowed, in drawing order.
    var allowedBases: [Kind] { return Kind.bases.filter { allows($0) } }

    /// The colours the show may use (every visible colour when nothing is picked).
    var allowedColours: [Int] {
        let picked: [Int] = palette.filter { $0 >= 0 && $0 < BandShowOptions.colourCount }
        return picked.isEmpty ? Array(0..<BandShowOptions.colourCount) : picked
    }

    var restrictsColours: Bool { return allowedColours.count < BandShowOptions.colourCount }

    /// The speed steps the show may use (all four when nothing is picked).
    var allowedSpeeds: [Int] {
        let picked: [Int] = speeds.filter { $0 >= 0 && $0 <= 3 }
        return picked.isEmpty ? [0, 1, 2, 3] : picked
    }

    func allowsSpeed(_ speed: Int) -> Bool { return allowedSpeeds.contains(speed) }
    func allowsColour(_ index: Int) -> Bool { return allowedColours.contains(index) }

    /// True when nothing is restricted.
    var isEverything: Bool {
        return Kind.allCases.allSatisfy { allows($0) } && !noFlashing && !restrictsColours && allowedSpeeds.count == 4
    }

    /// One line for a row: "EVERYTHING" or what is restricted.
    var summary: String {
        if isEverything { return "Everything" }
        var parts: [String] = []
        let bases: [Kind] = allowedBases
        if bases.count < Kind.bases.count {
            parts.append(bases.isEmpty ? "steady only" : "\(bases.count) of \(Kind.bases.count) kinds")
        }
        if noFlashing { parts.append("no flashing") }
        if restrictsColours { parts.append("\(allowedColours.count) colour" + (allowedColours.count == 1 ? "" : "s")) }
        if allowedSpeeds.count < 4 { parts.append("\(allowedSpeeds.count) speed" + (allowedSpeeds.count == 1 ? "" : "s")) }
        if !allows(.rgb) && !restrictsColours { parts.append("no RGB") }
        return parts.isEmpty ? "Everything" : parts.joined(separator: " · ")
    }

    // MARK: Changing (each returns the new options)

    func setting(_ kind: Kind, _ on: Bool) -> BandShowOptions {
        var out: BandShowOptions = self
        var set: Set<String> = Set(kinds)
        if on { set.insert(kind.rawValue) } else { set.remove(kind.rawValue) }
        out.kinds = set.sorted()
        return out
    }

    /// These options with exactly `allowed` kinds switched on.
    func kindsOnly(_ allowed: [Kind]) -> BandShowOptions {
        var out: BandShowOptions = self
        out.kinds = Set(allowed.map { $0.rawValue }).sorted()
        return out
    }

    /// Flip one palette colour in or out of "only these colours". Starting from "every colour",
    /// the first tap leaves just that colour picked.
    func togglingColour(_ index: Int) -> BandShowOptions {
        guard index >= 0 && index < BandShowOptions.colourCount else { return self }
        var out: BandShowOptions = self
        var set: Set<Int> = Set(palette.filter { $0 >= 0 && $0 < BandShowOptions.colourCount })
        if set.contains(index) { set.remove(index) } else { set.insert(index) }
        out.palette = set.sorted()
        return out
    }

    /// Flip one speed step. The last allowed step cannot be switched off.
    func togglingSpeed(_ speed: Int) -> BandShowOptions {
        guard speed >= 0 && speed <= 3 else { return self }
        var out: BandShowOptions = self
        var set: Set<Int> = Set(allowedSpeeds)
        if set.contains(speed) {
            if set.count == 1 { return self }
            set.remove(speed)
        } else {
            set.insert(speed)
        }
        out.speeds = set.count == 4 ? [] : set.sorted()
        return out
    }

    // MARK: What counts as flashing

    /// Built-in effects left out by "no flashing": the ones BandBlocks names as a blink, a flash
    /// or a blip.
    static let flashingBuiltIns: [Int] = [
        0x8C,   // Blink
        0x93,   // Slow flash
        0x91,   // Yellow / red flash
        0x92,   // Flash with a white centre
        0x98,   // Quick flashes
        0x9D,   // Quick flashes (variant)
        0x80,   // Blue blip, one corner
    ]

    /// Parameter-built motions (BandBlocks.recipes, by name) left out by "no flashing".
    static let flashingRecipes: [String] = [
        "Strobe", "Slow blink", "Flicker", "Random flashes", "Random brightness", "Flash pattern",
    ]

    /// The words that make a name a flashing one (the two lists above cover every such name).
    static let flashingWords: [String] = ["strobe", "blink", "flash", "flicker", "blip"]

    static func isFlashing(builtIn id: Int) -> Bool { return flashingBuiltIns.contains(id) }
    static func isFlashing(recipe name: String) -> Bool { return flashingRecipes.contains(name) }

    /// Built-ins that add a colour of their own on top of yours (left out when the show is kept to
    /// "only these colours", like the built-ins that bring all their own colours).
    static let colourAddingBuiltIns: [Int] = [
        0xA5,               // Red sparks over your colours
        0xA8, 0xA9,         // Twinkle sparks: the sparks take their colours from a gradient
        0x92,               // Flash with a white centre
        0xB1, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9,   // Centre + bottom-right turn …
    ]

    /// The engine's own check of "only these colours": no LED ever lights a channel (red, green,
    /// blue) that none of the allowed colours has. It catches what no list can — a knob turned so
    /// far that the band shows its red error frame, for one.
    func staysInColours(_ hex: String) -> Bool {
        if !restrictsColours { return true }
        guard let tl = BandFrameGenerator.timeline(fromHex: hex) else { return false }
        var red: Bool = false, green: Bool = false, blue: Bool = false
        for c in allowedColours {
            guard let rgb = BandEngine.paletteColour(c) else { continue }
            if rgb.r > 0 { red = true }
            if rgb.g > 0 { green = true }
            if rgb.b > 0 { blue = true }
        }
        for f in tl.main + tl.fade {
            for led in f.leds {
                if (!red && led.r > 0) || (!green && led.g > 0) || (!blue && led.b > 0) { return false }
            }
        }
        return true
    }

    /// The engine's own reading of "it strobes", for effects no list names (a knob turned, a fast
    /// speed): the band's light makes four or more big jumps inside one second — two on/off
    /// cycles. A big jump is a frame-to-frame change of more than half the peak, both in the
    /// brightest LED and in all five LEDs together (so colours taking turns, a fade or a slow
    /// blink do not count).
    static func flashes(_ hex: String) -> Bool {
        guard let tl = BandFrameGenerator.timeline(fromHex: hex), tl.main.count > 2 else { return false }
        var sums: [Int] = []
        var tops: [Int] = []
        for f in tl.main {
            var sum: Int = 0
            var top: Int = 0
            for led in f.leds {
                let v: Int = Int(max(led.r, max(led.g, led.b)))
                sum += v
                top = max(top, v)
            }
            sums.append(sum)
            tops.append(top)
        }
        let peakSum: Int = sums.max() ?? 0
        let peakTop: Int = tops.max() ?? 0
        if peakSum <= 0 || peakTop <= 0 { return false }
        var jumps: [Int] = []
        var at: Int = 0
        for i in 1..<sums.count {
            at += max(0, tl.main[i - 1].durationMs)
            if abs(sums[i] - sums[i - 1]) * 2 > peakSum && abs(tops[i] - tops[i - 1]) * 2 > peakTop { jumps.append(at) }
        }
        if jumps.count < 4 { return false }
        for i in 0..<(jumps.count - 3) where jumps[i + 3] - jumps[i] <= 1000 { return true }
        return false
    }

    // MARK: Kept across launches

    private static let key: String = "show.options.v1"
    private static let lock: NSLock = NSLock()
    private static var cached: BandShowOptions? = nil

    /// The saved options (everything allowed when none were saved).
    static func load() -> BandShowOptions {
        lock.lock(); defer { lock.unlock() }
        if let hit = cached { return hit }
        var out: BandShowOptions = BandShowOptions.all
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(BandShowOptions.self, from: data) {
            out = saved
        }
        cached = out
        return out
    }

    static func save(_ options: BandShowOptions) {
        lock.lock(); defer { lock.unlock() }
        cached = options
        if let data = try? JSONEncoder().encode(options) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
