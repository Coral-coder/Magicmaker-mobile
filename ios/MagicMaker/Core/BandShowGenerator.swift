import Foundation

/// Makes new effects for the random show out of everything the Lab can build: a colour layout,
/// palette or any-colour values, a motion (rotate, shuffle, a built-in, a built-in with a knob
/// turned, a parameter-built motion, or a scene sequence), timing and sometimes a buzz. Every
/// result is checked with the band engine: it is only returned when the band plays it and lights.
enum BandShowGenerator {
    /// Palette entries that are visible colours (00...1C).
    private static let colourCount: Int = 0x1D

    private static func pick<G: RandomNumberGenerator>(_ n: Int, using rng: inout G) -> Int {
        return n <= 1 ? 0 : Int.random(in: 0..<n, using: &rng)
    }

    private static func colours<G: RandomNumberGenerator>(_ n: Int, using rng: inout G) -> [Int] {
        var out: [Int] = []
        var guardCount: Int = 0
        while out.count < n && guardCount < 60 {
            guardCount += 1
            let c: Int = pick(colourCount, using: &rng)
            if !out.contains(c) || guardCount > 40 { out.append(c) }
        }
        return out
    }

    private static func one<G: RandomNumberGenerator>(using rng: inout G) -> (label: String, hex: String)? {
        let layouts: [BandComposer.Layout] = [.all, .centreRing, .centreRing, .five, .five, .five]
        let layout: BandComposer.Layout = layouts[pick(layouts.count, using: &rng)]
        let cols: [Int] = colours(max(1, layout.colourCount), using: &rng)
        let timing = BandComposer.Timing(startDelay: 0, hold: pick(3, using: &rng), speed: pick(4, using: &rng),
                                         fade: pick(4, using: &rng), repeats: 2 + pick(6, using: &rng))
        let buzz: Int = pick(5, using: &rng) == 0 ? 1 + pick(11, using: &rng) : 0
        var hex: String = BandComposer.compose(layout: layout, colours: cols, motion: .still, buzz: buzz, timing: timing,
                                               reach: .everyone, channel: 1)
        var name: String = "Steady"
        let kind: Int = pick(20, using: &rng)
        if kind < 2 {
            name = "Steady"
        } else if kind < 5 {
            let m: BandComposer.Motion = pick(2, using: &rng) == 0 ? .rotate : .shuffle
            guard let e = BandComposer.settingMotion(hex, m) else { return nil }
            hex = e; name = BandBlocks.motionName(m)
        } else if kind < 10 {
            // A built-in, mostly the ones that animate your colours.
            let pool: [BandBlocks.BuiltIn] = BandBlocks.builtIns.filter { $0.featured && ($0.usesColours || pick(3, using: &rng) == 0) }
            guard !pool.isEmpty else { return nil }
            let b: BandBlocks.BuiltIn = pool[pick(pool.count, using: &rng)]
            guard let e = BandComposer.settingMotion(hex, .builtIn(b.id)) else { return nil }
            hex = e; name = b.name
        } else if kind < 13 {
            // A built-in with one of its knobs turned.
            let pool: [BandBlocks.BuiltIn] = BandBlocks.builtIns.filter { !BandCall.arguments($0.id).isEmpty }
            guard !pool.isEmpty else { return nil }
            let b: BandBlocks.BuiltIn = pool[pick(pool.count, using: &rng)]
            guard var e = BandComposer.settingMotion(hex, .builtIn(b.id)) else { return nil }
            let knobs: [BandCallArg] = BandCall.arguments(b.id)
            let knob: BandCallArg = knobs[pick(knobs.count, using: &rng)]
            if let first = knob.params.first {
                let options = BandParams.options(first)
                if !options.isEmpty, let turned = BandCall.setting(e, knob.index, to: options[pick(options.count, using: &rng)].value) { e = turned }
            }
            hex = e; name = b.name + ", " + knob.name.lowercased() + " turned"
        } else if kind < 17 {
            let r: BandBlocks.Recipe = BandBlocks.recipes[pick(BandBlocks.recipes.count, using: &rng)]
            guard let e = BandComposer.settingMotion(hex, .custom(r.bytes)) else { return nil }
            hex = e; name = r.name
        } else {
            // A scene sequence: two to four looks in turn.
            let count: Int = 2 + pick(3, using: &rng)
            var scenes: [BandScenes.Scene] = []
            let holds: [Int] = [2, 3, 4, 5, 6, 8, 10]
            for _ in 0..<count {
                let two: Bool = count <= 3 && pick(2, using: &rng) == 0
                let c: [Int] = colours(2, using: &rng)
                let step: [UInt8] = two ? BandComposer.colourStep(.centreRing, c) : BandComposer.colourStep(.all, c)
                scenes.append(BandScenes.Scene(colour: step, hold: holds[pick(holds.count, using: &rng)]))
            }
            guard let e = BandScenes.setting(hex, scenes) else { return nil }
            hex = e; name = "\(count) scenes"
        }
        // Sometimes one LED's colour is an RGB from outside the palette.
        if kind < 17, pick(5, using: &rng) == 0, BandComposer.colours(hex) != nil {
            let rgb = BandComposer.SlotRGB(r: pick(128, using: &rng), g: pick(128, using: &rng), b: pick(128, using: &rng))
            if let e = BandComposer.settingCustomColour(hex, 0, rgb), BandCheck.check(e).plays { hex = e; name += " + RGB" }
        }
        let verdict: BandCheck = BandCheck.check(hex)
        if !verdict.plays || !verdict.lit || verdict.level == .bad { return nil }
        let code: String = cols.prefix(layout.colourCount).map { String(format: "%02X", $0) }.joined(separator: " ")
        return (label: "Show: " + name + " · " + code, hex: hex)
    }

    /// A new effect the band plays and lights. Falls back to a starting look if luck runs out.
    static func next<G: RandomNumberGenerator>(using rng: inout G) -> (label: String, hex: String) {
        for _ in 0..<24 {
            if let made = one(using: &rng) { return made }
        }
        let looks = BandBlocks.looks
        let l = looks[pick(looks.count, using: &rng)]
        return (label: "Show: " + l.name, hex: l.hex)
    }

    static func next() -> (label: String, hex: String) {
        var rng = SystemRandomNumberGenerator()
        return next(using: &rng)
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
