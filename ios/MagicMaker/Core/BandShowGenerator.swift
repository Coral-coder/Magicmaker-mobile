import Foundation

/// Makes new effects for the random show out of everything the Lab can build: a colour layout,
/// palette or any-colour values, a motion (rotate, shuffle, a built-in, a built-in with a knob
/// turned, a parameter-built motion, or a scene sequence), timing and sometimes a buzz. Every
/// result is checked with the band engine: it is only returned when the band plays it and lights.
enum BandShowGenerator {
    private static func pick<G: RandomNumberGenerator>(_ n: Int, using rng: inout G) -> Int {
        return n <= 1 ? 0 : Int.random(in: 0..<n, using: &rng)
    }

    /// `n` colours out of `allowed`, different from one another while there are enough of them.
    private static func colours<G: RandomNumberGenerator>(_ n: Int, from allowed: [Int], using rng: inout G) -> [Int] {
        var out: [Int] = []
        var guardCount: Int = 0
        if allowed.isEmpty { return Array(repeating: 0x1B, count: n) }
        while out.count < n && guardCount < 60 {
            guardCount += 1
            let c: Int = allowed[pick(allowed.count, using: &rng)]
            if !out.contains(c) || guardCount > 40 || out.count >= allowed.count { out.append(c) }
        }
        while out.count < n { out.append(allowed[0]) }
        return out
    }

    /// The kind of effect to build: one of the allowed whole-effect kinds, by their usual weights
    /// (nil when none is allowed).
    private static func kind<G: RandomNumberGenerator>(_ options: BandShowOptions, using rng: inout G) -> BandShowOptions.Kind? {
        let allowed: [BandShowOptions.Kind] = options.allowedBases
        let total: Int = allowed.reduce(0) { $0 + $1.weight }
        if total <= 0 { return nil }
        var r: Int = pick(total, using: &rng)
        for k in allowed {
            if r < k.weight { return k }
            r -= k.weight
        }
        return allowed.last
    }

    /// May the show use this built-in under `options`?
    static func allows(_ b: BandBlocks.BuiltIn, _ options: BandShowOptions) -> Bool {
        if options.noFlashing && BandShowOptions.isFlashing(builtIn: b.id) { return false }
        if options.restrictsColours && (!b.usesColours || BandShowOptions.colourAddingBuiltIns.contains(b.id)) { return false }
        return true
    }

    /// May the show use this parameter-built motion under `options`?
    static func allows(_ r: BandBlocks.Recipe, _ options: BandShowOptions) -> Bool {
        return !(options.noFlashing && BandShowOptions.isFlashing(recipe: r.name))
    }

    private static func one<G: RandomNumberGenerator>(_ options: BandShowOptions, using rng: inout G) -> (label: String, hex: String)? {
        let layouts: [BandComposer.Layout] = [.all, .centreRing, .centreRing, .five, .five, .five]
        let layout: BandComposer.Layout = layouts[pick(layouts.count, using: &rng)]
        let palette: [Int] = options.allowedColours
        let speeds: [Int] = options.allowedSpeeds
        let cols: [Int] = colours(max(1, layout.colourCount), from: palette, using: &rng)
        let timing = BandComposer.Timing(startDelay: 0, hold: pick(3, using: &rng), speed: speeds[pick(speeds.count, using: &rng)],
                                         fade: pick(4, using: &rng), repeats: 2 + pick(6, using: &rng))
        let buzz: Int = pick(5, using: &rng) == 0 ? 1 + pick(11, using: &rng) : 0
        var hex: String = BandComposer.compose(layout: layout, colours: cols, motion: .still, buzz: buzz, timing: timing,
                                               reach: .everyone, channel: 1)
        var name: String = "Steady"
        guard let kind = kind(options, using: &rng) else { return nil }
        switch kind {
        case .steady, .rgb:
            name = "Steady"
        case .arrange:
            let m: BandComposer.Motion = pick(2, using: &rng) == 0 ? .rotate : .shuffle
            guard let e = BandComposer.settingMotion(hex, m) else { return nil }
            hex = e; name = BandBlocks.motionName(m)
        case .builtIn:
            // A built-in, mostly the ones that animate your colours.
            let pool: [BandBlocks.BuiltIn] = BandBlocks.builtIns.filter { $0.featured && ($0.usesColours || pick(3, using: &rng) == 0) }
                .filter { allows($0, options) }
            guard !pool.isEmpty else { return nil }
            let b: BandBlocks.BuiltIn = pool[pick(pool.count, using: &rng)]
            guard let e = BandComposer.settingMotion(hex, .builtIn(b.id)) else { return nil }
            hex = e; name = b.name
        case .knob:
            // A built-in with one of its knobs turned.
            let pool: [BandBlocks.BuiltIn] = BandBlocks.builtIns.filter { !BandCall.arguments($0.id).isEmpty && allows($0, options) }
            guard !pool.isEmpty else { return nil }
            let b: BandBlocks.BuiltIn = pool[pick(pool.count, using: &rng)]
            guard var e = BandComposer.settingMotion(hex, .builtIn(b.id)) else { return nil }
            var knobs: [BandCallArg] = BandCall.arguments(b.id)
            if options.restrictsColours {
                // A knob that picks a gradient or what an LED shows would bring other colours in.
                knobs = knobs.filter { (k: BandCallArg) -> Bool in
                    !k.params.contains { (q: Int) -> Bool in
                        let g: BandParam.Group? = BandParams.param(q)?.group
                        return g == .gradients || g == .sources || g == .slots
                    }
                }
            }
            guard !knobs.isEmpty else { return nil }
            let knob: BandCallArg = knobs[pick(knobs.count, using: &rng)]
            if let first = knob.params.first {
                let choices = BandParams.options(first)
                if !choices.isEmpty, let turned = BandCall.setting(e, knob.index, to: choices[pick(choices.count, using: &rng)].value) { e = turned }
            }
            hex = e; name = b.name + ", " + knob.name.lowercased() + " turned"
        case .recipe:
            let pool: [BandBlocks.Recipe] = BandBlocks.recipes.filter { allows($0, options) }
            guard !pool.isEmpty else { return nil }
            let r: BandBlocks.Recipe = pool[pick(pool.count, using: &rng)]
            guard let e = BandComposer.settingMotion(hex, .custom(r.bytes)) else { return nil }
            hex = e; name = r.name
        case .scenes:
            // A scene sequence: two to four looks in turn.
            let count: Int = 2 + pick(3, using: &rng)
            var scenes: [BandScenes.Scene] = []
            // With "no flashing" a look stays for at least half a second.
            let holds: [Int] = options.noFlashing ? [5, 6, 8, 10] : [2, 3, 4, 5, 6, 8, 10]
            for _ in 0..<count {
                let two: Bool = count <= 3 && pick(2, using: &rng) == 0
                let c: [Int] = colours(2, from: palette, using: &rng)
                let step: [UInt8] = two ? BandComposer.colourStep(.centreRing, c) : BandComposer.colourStep(.all, c)
                scenes.append(BandScenes.Scene(colour: step, hold: holds[pick(holds.count, using: &rng)]))
            }
            guard let e = BandScenes.setting(hex, scenes) else { return nil }
            hex = e; name = "\(count) scenes"
        }
        // Sometimes one LED's colour is an RGB from outside the palette (never when the show is
        // kept to chosen colours).
        if kind != .scenes, options.allows(.rgb), !options.restrictsColours, pick(5, using: &rng) == 0, BandComposer.colours(hex) != nil {
            let rgb = BandComposer.SlotRGB(r: pick(128, using: &rng), g: pick(128, using: &rng), b: pick(128, using: &rng))
            if let e = BandComposer.settingCustomColour(hex, 0, rgb), BandCheck.check(e).plays { hex = e; name += " + RGB" }
        }
        let verdict: BandCheck = BandCheck.check(hex)
        if !verdict.plays || !verdict.lit || verdict.level == .bad { return nil }
        if options.noFlashing && BandShowOptions.flashes(hex) { return nil }
        if !options.staysInColours(hex) { return nil }
        let code: String = cols.prefix(layout.colourCount).map { String(format: "%02X", $0) }.joined(separator: " ")
        return (label: "Show: " + name + " · " + code, hex: hex)
    }

    /// The effect to fall back on when the options leave nothing else: the allowed colours, steady.
    private static func steady<G: RandomNumberGenerator>(_ options: BandShowOptions, using rng: inout G) -> (label: String, hex: String) {
        let palette: [Int] = options.allowedColours
        let speeds: [Int] = options.allowedSpeeds
        let layouts: [BandComposer.Layout] = [.all, .centreRing, .five]
        var last: (label: String, hex: String) = (label: "Show: Steady", hex: "8301CC0400010080E100E90500250EFBB0")
        for _ in 0..<12 {
            let layout: BandComposer.Layout = layouts[pick(layouts.count, using: &rng)]
            let cols: [Int] = colours(layout.colourCount, from: palette, using: &rng)
            let timing = BandComposer.Timing(startDelay: 0, hold: 0, speed: speeds[pick(speeds.count, using: &rng)],
                                             fade: 1 + pick(3, using: &rng), repeats: 2 + pick(4, using: &rng))
            let hex: String = BandComposer.compose(layout: layout, colours: cols, motion: .still, buzz: 0, timing: timing,
                                                   reach: .everyone, channel: 1)
            let code: String = cols.map { String(format: "%02X", $0) }.joined(separator: " ")
            last = (label: "Show: Steady · " + code, hex: hex)
            let verdict: BandCheck = BandCheck.check(hex)
            if verdict.plays && verdict.lit { return last }
        }
        return last
    }

    /// A new effect the band plays and lights, within `options`. When luck runs out it falls back
    /// to a starting look (nothing restricted) or to the allowed colours, steady.
    static func next<G: RandomNumberGenerator>(_ options: BandShowOptions, using rng: inout G) -> (label: String, hex: String) {
        if !options.allowedBases.isEmpty {
            for _ in 0..<24 {
                if let made = one(options, using: &rng) { return made }
            }
        }
        if options.isEverything {
            let looks = BandBlocks.looks
            let l = looks[pick(looks.count, using: &rng)]
            return (label: "Show: " + l.name, hex: l.hex)
        }
        return steady(options, using: &rng)
    }

    /// A new effect with nothing restricted.
    static func next<G: RandomNumberGenerator>(using rng: inout G) -> (label: String, hex: String) {
        return next(BandShowOptions.all, using: &rng)
    }

    /// A new effect within the saved options (TUNE THE SHOW).
    static func next() -> (label: String, hex: String) {
        var rng = SystemRandomNumberGenerator()
        return next(BandShowOptions.load(), using: &rng)
    }
}

/// What the show has made, newest first, kept across launches so a good one can be found again,
/// sent again and saved to the Transmit library.
struct ShowHistoryEntry: Equatable, Codable, Identifiable {
    var id: Int
    var label: String
    var hex: String
    var at: Double
}

enum ShowHistoryLog {
    static let limit: Int = 200
    private static let key: String = "show.history.v1"

    static func load() -> [ShowHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([ShowHistoryEntry].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [ShowHistoryEntry]) {
        if let data = try? JSONEncoder().encode(Array(list.prefix(limit))) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// `list` with a new entry in front (an identical packet already there moves to the front).
    static func adding(_ list: [ShowHistoryEntry], label: String, hex: String, at: Double) -> [ShowHistoryEntry] {
        let canonical: String = HexUtils.canonicalHex(hex).uppercased()
        var out: [ShowHistoryEntry] = list.filter { $0.hex != canonical }
        let nextId: Int = (list.map { $0.id }.max() ?? 0) + 1
        out.insert(ShowHistoryEntry(id: nextId, label: label, hex: canonical, at: at), at: 0)
        return Array(out.prefix(limit))
    }
}
