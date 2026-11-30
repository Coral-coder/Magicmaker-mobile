import Foundation

/// "More like this": relatives of one effect. Each variation keeps most of the original and
/// changes one thing — the colours (same motion), the timing or a knob of its built-in (same
/// colours), the colour layout, or the motion under the same colours. Every result is checked
/// with the band engine: it is only returned when the band plays it and lights, and when it
/// differs from the original and from the other results.
enum BandVariations {
    /// Palette entries that are visible colours (00...1C).
    private static let colourCount: Int = 0x1D

    private static func pick<G: RandomNumberGenerator>(_ n: Int, using rng: inout G) -> Int {
        return n <= 1 ? 0 : Int.random(in: 0..<n, using: &rng)
    }

    private static func code(_ colours: [Int]) -> String {
        return colours.map { String(format: "%02X", $0 & 0x1F) }.joined(separator: " ")
    }

    /// `n` palette colours, different from each other while luck holds.
    private static func freshColours<G: RandomNumberGenerator>(_ n: Int, using rng: inout G) -> [Int] {
        var out: [Int] = []
        var guardCount: Int = 0
        while out.count < n && guardCount < 60 {
            guardCount += 1
            let c: Int = pick(colourCount, using: &rng)
            if !out.contains(c) || guardCount > 40 { out.append(c) }
        }
        return out
    }

    // MARK: - The single changes

    /// Same motion, new colours (a scene sequence gets new colours scene by scene).
    private static func recoloured<G: RandomNumberGenerator>(_ hex: String, using rng: inout G) -> (label: String, hex: String)? {
        if let scenes = BandScenes.scenes(hex), scenes.count >= 2 {
            var changed: [BandScenes.Scene] = []
            for scene in scenes {
                var colour: [UInt8] = scene.colour
                if let first = colour.first, first == 0x0E, colour.count >= 2 {
                    colour[1] = (colour[1] & 0xE0) | UInt8(pick(colourCount, using: &rng))
                } else if let first = colour.first, first == 0x0F, colour.count >= 2 {
                    let n: Int = min(Int(colour[1] >> 5), colour.count - 1)
                    if n >= 1 {
                        for k in 1...n { colour[k] = (colour[k] & 0xE0) | UInt8(pick(colourCount, using: &rng)) }
                    }
                }
                changed.append(BandScenes.Scene(colour: colour, hold: scene.hold))
            }
            guard let made = BandScenes.setting(hex, changed) else { return nil }
            return (label: "New colours, same scenes", hex: made)
        }
        guard let cur = BandComposer.colours(hex), let layout = cur.layout, layout.colourCount > 0 else { return nil }
        let count: Int = layout.colourCount
        var cols: [Int] = []
        let way: Int = pick(3, using: &rng)
        if way == 0 && count > 1 {
            // The same colours, moved round the LEDs.
            let by: Int = 1 + pick(count - 1, using: &rng)
            for k in 0..<count { cols.append(cur.colours[(k + by) % cur.colours.count]) }
        } else if way == 1 && count > 1 {
            // One colour replaced.
            cols = Array(cur.colours.prefix(count))
            cols[pick(count, using: &rng)] = pick(colourCount, using: &rng)
        } else {
            cols = freshColours(count, using: &rng)
        }
        guard let made = BandComposer.settingColours(hex, layout, cols) else { return nil }
        return (label: "Colours " + code(Array(cols.prefix(count))), hex: made)
    }

    /// Same colours and motion, another pace, fade or length.
    private static func retimed<G: RandomNumberGenerator>(_ hex: String, using rng: inout G) -> (label: String, hex: String)? {
        guard var t = BandComposer.timing(hex) else { return nil }
        var name: String = ""
        let way: Int = pick(4, using: &rng)
        if way == 0 {
            let speed: Int = (t.speed + 1 + pick(3, using: &rng)) & 3
            name = speed < t.speed ? "Faster" : "Slower"
            t.speed = speed
        } else if way == 1 {
            t.fade = (t.fade + 1 + pick(3, using: &rng)) & 3
            name = t.fadeMs > 0 ? "Fade " + BandComposer.seconds(t.fadeMs) : "No fade"
        } else if way == 2 {
            var repeats: Int = 1 + pick(15, using: &rng)
            if repeats == t.repeats { repeats = repeats % 15 + 1 }
            name = repeats > t.repeats ? "Longer" : "Shorter"
            t.repeats = repeats
        } else {
            t.speed = (t.speed + 1 + pick(3, using: &rng)) & 3
            t.repeats = 2 + pick(8, using: &rng)
            name = "New pace"
        }
        guard let made = BandComposer.settingTiming(hex, t) else { return nil }
        return (label: name + " · " + BandComposer.seconds(t.totalMs), hex: made)
    }

    /// Same colours, one knob of the effect's built-in turned.
    private static func knobTurned<G: RandomNumberGenerator>(_ hex: String, using rng: inout G) -> (label: String, hex: String)? {
        guard let site = BandCall.site(hex) else { return nil }
        let knobs: [BandCallArg] = BandCall.arguments(site.id)
        if knobs.isEmpty { return nil }
        let knob: BandCallArg = knobs[pick(knobs.count, using: &rng)]
        guard let first = knob.params.first else { return nil }
        let options: [(value: Int, label: String)] = BandParams.options(first)
        if options.isEmpty { return nil }
        let option: (value: Int, label: String) = options[pick(options.count, using: &rng)]
        if BandCall.value(hex, knob.index) == option.value { return nil }
        guard let made = BandCall.setting(hex, knob.index, to: option.value) else { return nil }
        return (label: knob.name + ": " + option.label, hex: made)
    }

    /// The same colours on another layout (colours the new layout needs more of repeat).
    private static func relaidOut<G: RandomNumberGenerator>(_ hex: String, using rng: inout G) -> (label: String, hex: String)? {
        guard let cur = BandComposer.colours(hex), !cur.colours.isEmpty else { return nil }
        var others: [BandComposer.Layout] = []
        for layout in [BandComposer.Layout.all, BandComposer.Layout.centreRing, BandComposer.Layout.five] where layout != cur.layout {
            others.append(layout)
        }
        let layout: BandComposer.Layout = others[pick(others.count, using: &rng)]
        var cols: [Int] = []
        let offset: Int = pick(cur.colours.count, using: &rng)
        for k in 0..<layout.colourCount { cols.append(cur.colours[(k + offset) % cur.colours.count]) }
        // A wider layout with one colour would look the same: give it a second colour.
        if layout.colourCount > 1 && Set(cols).count == 1 {
            cols[layout.colourCount - 1] = (cols[0] + 5 + pick(12, using: &rng)) % colourCount
            if layout == .five { cols[2] = cols[4] }
        }
        guard let made = BandComposer.settingColours(hex, layout, cols) else { return nil }
        return (label: layout.label + " · " + code(cols), hex: made)
    }

    /// The same colours under another motion.
    private static func remotioned<G: RandomNumberGenerator>(_ hex: String, using rng: inout G) -> (label: String, hex: String)? {
        // Only where the colours are the effect's own colour step, so they stay what is seen.
        guard BandComposer.colours(hex) != nil, BandScenes.scenes(hex) == nil else { return nil }
        let now: BandComposer.Motion = BandComposer.motion(hex)
        var pool: [BandBlocks.MotionChoice] = []
        for choice in BandBlocks.motions where choice.motion != now {
            if case .builtIn(let id) = choice.motion, let known = BandBlocks.builtIn(id), !known.usesColours { continue }
            pool.append(choice)
        }
        if pool.isEmpty { return nil }
        let choice: BandBlocks.MotionChoice = pool[pick(pool.count, using: &rng)]
        guard let made = BandComposer.settingMotion(hex, choice.motion) else { return nil }
        return (label: "Same colours · " + choice.name, hex: made)
    }

    // MARK: - The set

    /// Up to `count` variations of `hex`, each with a short label of what changed. Fewer (or none)
    /// when the packet carries no light effect or leaves little to change.
    static func of<G: RandomNumberGenerator>(_ hex: String, count: Int, using rng: inout G) -> [(label: String, hex: String)] {
        let original: String = HexUtils.canonicalHex(hex).uppercased()
        if count <= 0 || BandComposer.locate(original) == nil { return [] }
        var out: [(label: String, hex: String)] = []
        var seen: Set<String> = [original]
        // Colours and timing most often; a turn of every kind before any kind repeats much.
        let kinds: [Int] = [0, 1, 2, 3, 0, 4, 1, 0, 3, 2, 4, 0]
        var attempt: Int = 0
        let limit: Int = count * 12 + 24
        while out.count < count && attempt < limit {
            let kind: Int = attempt < kinds.count * 2 ? kinds[attempt % kinds.count] : pick(5, using: &rng)
            attempt += 1
            var made: (label: String, hex: String)? = nil
            switch kind {
            case 0: made = recoloured(original, using: &rng)
            case 1: made = retimed(original, using: &rng)
            case 2: made = knobTurned(original, using: &rng)
            case 3: made = relaidOut(original, using: &rng)
            default: made = remotioned(original, using: &rng)
            }
            guard let candidate = made else { continue }
            let canonical: String = HexUtils.canonicalHex(candidate.hex).uppercased()
            if seen.contains(canonical) { continue }
            let verdict: BandCheck = BandCheck.check(canonical)
            if !verdict.plays || !verdict.lit || verdict.level == .bad { continue }
            seen.insert(canonical)
            out.append((label: candidate.label, hex: canonical))
        }
        return out
    }

    static func of(_ hex: String, count: Int) -> [(label: String, hex: String)] {
        var rng = SystemRandomNumberGenerator()
        return of(hex, count: count, using: &rng)
    }
}
