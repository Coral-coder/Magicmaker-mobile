import Foundation

// The band engine's parameter file, named. Every effect — the built-in ones included — works by
// writing these 103 bytes: which source each LED reads, how bright, three oscillators, two
// gradients, four sequences, the blend / chase / twinkle settings. This file says what every
// parameter is, how to read a value written to it, and which values make sense, so the Lab can show
// a motion as "Brightness follows oscillator 1 · Oscillator 1: sine, 2 s" instead of hex, and let
// any parameter be set directly.
//
// Behaviour: docs/BAND_ENGINE.md §5–6 (checked against the band firmware through BandEngine).
// docs/BAND_PARAMETERS.md is generated from this list. Foundation only.

struct BandParam: Equatable, Identifiable {
    enum Group: String, CaseIterable {
        case brightness = "Brightness"
        case sources = "What each LED shows"
        case osc1 = "Oscillator 1"
        case osc2 = "Oscillator 2"
        case osc3 = "Oscillator 3"
        case gradients = "Gradients"
        case blend = "Blend, chase, twinkle"
        case sequences = "Sequences (patterns)"
        case clock = "Clock & arrangement"
        case maths = "Distance & maths"
        case slots = "Colour slots (RGB)"
        case internalState = "Engine state"

        var blurb: String {
            switch self {
            case .brightness: return "Overall brightness and the two colour scalers. Each can be a fixed level or follow an oscillator, a pattern or random."
            case .sources: return "Each LED reads one source: its colour slot, a blend, a gradient, the chase, twinkle or shimmer."
            case .osc1, .osc2, .osc3: return "A repeating wave (0–255) other parameters can follow: its shape, speed, range and phase."
            case .gradients: return "Two colour ramps the gradient sources read: which colours, where it starts, how far each LED is along it."
            case .blend: return "Settings of the blend, chase, twinkle and shimmer sources."
            case .sequences: return "Four step patterns other parameters can follow: two on/off bit patterns and two value lists."
            case .clock: return "The motion clock and how rotate / shuffle advance."
            case .maths: return "A distance falloff and a small calculator, for parameters that depend on others."
            case .slots: return "The five colours as raw RGB (written by the colour steps; each channel is stored halved)."
            case .internalState: return "Counters and scratch values the engine keeps; rarely written directly."
            }
        }
    }

    /// How a byte written to the parameter is read.
    enum Kind: String {
        case level        // operand: 00–7F = fixed (x2), 80–FF = follows another parameter
        case source       // an LED source id
        case oscMode      // oscillator shape + flags
        case selector     // gradient selector
        case seqControl   // sequence length + one-shot flag
        case pointer      // the number of another parameter
        case plain        // just a number
    }

    var id: Int
    var name: String
    var group: Group
    var kind: Kind
    var doc: String

    var code: String { String(format: "%02X", id) }
}

enum BandParams {
    static let count: Int = 0x67

    static let all: [BandParam] = {
        var out: [BandParam] = []
        func add(_ id: Int, _ name: String, _ g: BandParam.Group, _ k: BandParam.Kind, _ doc: String) {
            out.append(BandParam(id: id, name: name, group: g, kind: k, doc: doc))
        }
        // Brightness
        add(0x37, "Brightness", .brightness, .level, "How bright every LED is. Make it follow an oscillator for a pulse, a pattern for a flash sequence.")
        add(0x38, "Centre level", .brightness, .level, "Scales indirect source A (the centre in the centre + corners layout).")
        add(0x39, "Corner level", .brightness, .level, "Scales indirect sources B–E (the corners).")
        add(0x31, "LED mask", .brightness, .level, "Which LEDs are lit, one bit each (bit 1 = centre … bit 5 = top-left). FC lights all.")
        // Sources
        let ledNames = ["Centre LED", "Top-right LED", "Bottom-right LED", "Bottom-left LED", "Top-left LED"]
        for i in 0..<5 {
            add(0x10 + i, ledNames[i] + " shows", .sources, .source, "The source this LED reads.")
        }
        let indirect = ["A", "B", "C", "D", "E"]
        for i in 0..<5 {
            add(0x15 + i, "Indirect source " + indirect[i], .sources, .source, "What indirect source \(indirect[i]) really is. A is scaled by Centre level, B–E by Corner level.")
        }
        // Oscillators
        func osc(_ n: Int, _ base: Int, _ g: BandParam.Group, phase: Bool) {
            add(base, "Oscillator \(n) shape", g, .oscMode, "The wave: sine, triangle, saw, square, random pulse, noise, random walk — plus one-shot, inverted, duty and timing flags.")
            add(base + 1, "Oscillator \(n) period", g, .level, "How long one cycle takes, in motion steps (a step is 100 ms unless the step period is changed).")
            add(base + 2, "Oscillator \(n) low", g, .level, "The value at the bottom of the wave.")
            add(base + 3, "Oscillator \(n) high", g, .level, "The value at the top of the wave.")
            if phase { add(base + 4, "Oscillator \(n) phase", g, .plain, "Where in the cycle it starts (0–255 = 0–100 %).") }
        }
        osc(1, 0x3D, .osc1, phase: false)
        osc(2, 0x41, .osc2, phase: true)
        osc(3, 0x46, .osc3, phase: true)
        add(0x4B, "Oscillator duty", .osc1, .level, "For oscillators with the duty flag: how much of the cycle is the rising part.")
        // Gradients
        add(0x0E, "Gradient 1 colours", .gradients, .selector, "Which colour list gradient 1 uses: a built-in gradient, your own, or the whole palette.")
        add(0x4D, "Gradient 1 position", .gradients, .level, "Where along the gradient the first LED sits. Follow an oscillator to make the colours travel.")
        add(0x4E, "Gradient 1 spread", .gradients, .level, "How far along the gradient each next LED is. 0 = all LEDs the same colour.")
        add(0x0F, "Gradient 2 colours", .gradients, .selector, "Which colour list gradient 2 uses.")
        add(0x4F, "Gradient 2 position", .gradients, .level, "Where along gradient 2 the first LED sits.")
        add(0x50, "Gradient 2 spread", .gradients, .level, "How far along gradient 2 each next LED is.")
        for i in 0..<5 { add(0x1A + i, "Your gradient A colour \(i + 1)", .gradients, .plain, "A palette colour of your gradient A (selector FF).") }
        for i in 0..<5 { add(0x1F + i, "Your gradient B colour \(i + 1)", .gradients, .plain, "A palette colour of your gradient B (selector FE); the same bytes hold RGB gradient C.") }
        // Blend, chase, twinkle
        add(0x64, "Blend position", .blend, .level, "For the blend sources: how far from colour A to colour B. Follow an oscillator for a crossfade.")
        add(0x65, "Per-LED offset / chance", .blend, .level, "Blend: how much further along each next LED is. Chase: the gap between lit LEDs. Twinkle / shimmer: how often a spark starts.")
        add(0x66, "Chase groups / decay", .blend, .level, "Chase: how many positions the chase cycles through. Twinkle / shimmer: how slowly a spark fades.")
        // Sequences
        let seqNames = ["Bit pattern 1", "Bit pattern 2", "Value list 1", "Value list 2"]
        for k in 0..<4 {
            add(0x51 + k, seqNames[k] + " speed", .sequences, .level, "How long the whole pattern takes, in motion steps.")
            add(0x0A + k, seqNames[k] + " length", .sequences, .seqControl, "How many steps the pattern has (1–127); +80 makes it play once and hold.")
            add(0x06 + k, seqNames[k] + " data at", .sequences, .pointer, "The parameter number where the pattern's bytes start.")
        }
        for i in 0..<10 { add(0x24 + i, "Pattern data \(i + 1)", .sequences, .plain, "Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit).") }
        // Clock & arrangement
        add(0x01, "Step period (ms)", .clock, .plain, "How long one motion step lasts. 100 unless changed.")
        add(0x36, "Arrangement hold", .clock, .level, "How long the colours stay put before Rotate / Shuffle moves them.")
        add(0x2E, "Tap counter", .clock, .plain, "Used by tap tempo.")
        // Distance & maths
        add(0x32, "Distance: position", .maths, .level, "The point the distance falloff is measured from.")
        add(0x34, "Distance: target", .maths, .level, "The point it is measured to.")
        add(0x35, "Distance: width", .maths, .level, "How wide the falloff is.")
        add(0x3A, "Calculator: operation", .maths, .plain, "0 ×, 1 ÷, 2 +, 3 −, 4 remainder, 5 ×/256, 6 larger, 7 smaller.")
        add(0x3B, "Calculator: first value", .maths, .level, "First input.")
        add(0x3C, "Calculator: second value", .maths, .level, "Second input.")
        add(0x4C, "Inverter input", .maths, .level, "The value the inverse and is-zero drivers read.")
        // Slots
        let ch = ["red", "green", "blue"]
        for s in 0..<5 { for c in 0..<3 { add(0x55 + 3 * s + c, "Slot \(s + 1) " + ch[c], .slots, .level, "Half the colour channel (7F = full).") } }
        // Engine state
        add(0x00, "Step counter", .internalState, .plain, "Counts motion steps.")
        add(0x02, "Step counter ÷ 10", .internalState, .plain, "Counts every tenth step.")
        add(0x03, "Seed byte", .internalState, .plain, "A random byte fixed when the effect starts (or from the Party ID).")
        add(0x04, "Random byte", .internalState, .plain, "A new random byte every step.")
        for i in [0x05, 0x33] { add(i, "Unused \(String(format: "%02X", i))", .internalState, .plain, "Not read by the engine.") }
        for i in 0x2F...0x30 { add(i, "Saved state \(String(format: "%02X", i))", .internalState, .plain, "Used by save / restore colours.") }
        return out.sorted { $0.id < $1.id }
    }()

    static func param(_ id: Int) -> BandParam? {
        for p in all where p.id == id { return p }
        return nil
    }

    static func name(_ id: Int) -> String {
        return param(id)?.name ?? ("Parameter " + String(format: "%02X", id & 0xFF))
    }

    static func inGroup(_ g: BandParam.Group) -> [BandParam] { all.filter { $0.group == g } }

    // MARK: - Drivers (what a "follows" value reads)

    /// The values a level can follow: computed drivers first, the most useful on top.
    static let drivers: [(id: Int, name: String)] = [
        (0x70, "Oscillator 1"), (0x72, "Oscillator 2"), (0x74, "Oscillator 3"),
        (0x71, "Oscillator 1 phase (ramp)"), (0x73, "Oscillator 2 phase (ramp)"), (0x75, "Oscillator 3 phase (ramp)"),
        (0x68, "Bit pattern 1 (hard steps)"), (0x69, "Bit pattern 1 (smooth)"),
        (0x6A, "Bit pattern 2 (hard steps)"), (0x6B, "Bit pattern 2 (smooth)"),
        (0x6C, "Value list 1 (hard steps)"), (0x6D, "Value list 1 (smooth)"),
        (0x6E, "Value list 2 (hard steps)"), (0x6F, "Value list 2 (smooth)"),
        (0x76, "Random, new every read"), (0x04, "Random, new every step"), (0x03, "Seed byte (fixed per play)"),
        (0x7A, "Inverse of the inverter input"), (0x79, "Full when the inverter input is zero"),
        (0x77, "Distance falloff (straight)"), (0x7D, "Distance falloff (rounded)"), (0x78, "Calculator result"),
        (0x00, "Step counter"), (0x7C, "Always full"), (0x7B, "Always 1"),
    ]

    static func driverName(_ id: Int) -> String {
        for d in drivers where d.id == id { return d.name }
        if id <= 0x66 { return name(id) }
        return "driver " + String(format: "%02X", id)
    }

    // MARK: - Reading a value

    static let sourceNames: [(id: Int, name: String)] = [
        (0x00, "Colour slot 1"), (0x01, "Colour slot 2"), (0x02, "Colour slot 3"), (0x03, "Colour slot 4"), (0x04, "Colour slot 5"),
        (0x05, "Indirect source A"), (0x06, "Indirect source B"), (0x07, "Indirect source C"), (0x08, "Indirect source D"), (0x09, "Indirect source E"),
        (0x0A, "Blend A → B"), (0x0B, "Blend B → A"),
        (0x0C, "Gradient 1, hard steps"), (0x0D, "Gradient 1, smooth"),
        (0x0E, "Gradient 2, hard steps"), (0x0F, "Gradient 2, smooth"),
        (0x10, "Chase"), (0x11, "Off (black)"), (0x12, "Twinkle"), (0x13, "Shimmer"),
    ]

    static let oscShapes: [(id: Int, name: String)] = [
        (2, "Sine"), (9, "Triangle"), (6, "Saw (ramp up)"), (7, "Square (on / off)"), (4, "Half sine (bumps)"),
        (5, "Cosine"), (8, "Random pulses"), (10, "Smooth noise"), (11, "Random walk"), (0, "Flat (off)"),
    ]

    static func oscModeText(_ v: Int) -> String {
        var s: String = "shape \(v & 15)"
        for o in oscShapes where o.id == (v & 15) { s = o.name }
        if v & 0x80 != 0 { s += ", plays once" }
        if v & 0x40 != 0 { s += ", inverted" }
        if v & 0x10 != 0 { s += ", duty" }
        if v & 0x20 != 0 { s += ", period in ms" }
        return s
    }

    static func selectorText(_ v: Int) -> String {
        switch v {
        case 0xFF: return "Your gradient A"
        case 0xFE: return "Your gradient B"
        case 0x7F: return "Your RGB gradient"
        default:
            if v & 0x80 != 0 { return "Built-in gradient \((v & 0x7F) + 1)" }
            return "The whole palette"
        }
    }

    static func levelText(_ v: Int) -> String {
        if v & 0x80 != 0 { return "follows " + driverName(v & 0x7F) }
        if v == 0x7F { return "full (7F)" }
        return "\(v * 100 / 0x7F) % (" + String(format: "%02X", v) + ")"
    }

    /// A value written to parameter `id`, in words.
    static func valueText(_ id: Int, _ v: Int) -> String {
        guard let p = param(id) else { return String(format: "%02X", v) }
        switch p.kind {
        case .level:
            if id == 0x3E || id == 0x42 || id == 0x47 || (id >= 0x51 && id <= 0x54) {
                if v & 0x80 != 0 { return "follows " + driverName(v & 0x7F) }
                return "\(v * 2) steps (" + String(format: "%02X", v) + ")"
            }
            return levelText(v)
        case .source:
            for s in sourceNames where s.id == v { return s.name }
            return "source " + String(format: "%02X", v)
        case .oscMode: return oscModeText(v)
        case .selector: return selectorText(v)
        case .seqControl: return "\(v & 0x7F) steps" + (v & 0x80 != 0 ? ", plays once" : ", repeats")
        case .pointer: return "parameter " + String(format: "%02X", v) + " (" + name(v) + ")"
        case .plain: return "\(v) (" + String(format: "%02X", v) + ")"
        }
    }

    // MARK: - Choices for a picker

    /// Sensible values for parameter `id`, as (byte, label). Any byte can still be typed.
    static func options(_ id: Int) -> [(value: Int, label: String)] {
        guard let p = param(id) else { return [] }
        switch p.kind {
        case .source:
            return sourceNames.map { (value: $0.id, label: $0.name) }
        case .oscMode:
            var out: [(value: Int, label: String)] = []
            for s in oscShapes { out.append((s.id, s.name)) }
            for s in oscShapes where s.id != 0 { out.append((s.id | 0x80, s.name + ", plays once")) }
            for s in oscShapes where s.id != 0 { out.append((s.id | 0x40, s.name + ", inverted")) }
            for s in oscShapes where s.id != 0 { out.append((s.id | 0xC0, s.name + ", once, inverted")) }
            return out
        case .selector:
            var out: [(value: Int, label: String)] = []
            for k in 0..<BandEngine.builtInGradientCount { out.append((0x80 | k, "Built-in gradient \(k + 1)")) }
            out.append((0x00, "The whole palette"))
            out.append((0xFF, "Your gradient A"))
            out.append((0xFE, "Your gradient B"))
            out.append((0x7F, "Your RGB gradient"))
            return out
        case .seqControl:
            var out: [(value: Int, label: String)] = []
            for n in [2, 4, 8, 16, 24, 32] { out.append((n, "\(n) steps, repeats")) }
            for n in [2, 4, 8, 16, 24, 32] { out.append((n | 0x80, "\(n) steps, plays once")) }
            return out
        case .level:
            var out: [(value: Int, label: String)] = []
            let period: Bool = id == 0x3E || id == 0x42 || id == 0x47 || (id >= 0x51 && id <= 0x54)
            if period {
                for v in [1, 2, 3, 5, 8, 10, 15, 20, 30, 40, 60, 90, 0x7F] { out.append((v, "\(v * 2) steps · " + BandComposer.seconds(v * 200))) }
            } else {
                for v in [0x00, 0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x7F] { out.append((v, levelText(v))) }
            }
            for d in drivers { out.append((0x80 | d.id, "Follows " + d.name)) }
            return out
        case .pointer:
            return (0x24...0x2D).map { (value: $0, label: "parameter " + String(format: "%02X", $0)) }
        case .plain:
            return []
        }
    }
}

// MARK: - A motion in words, and setting any parameter

/// One thing a program set up: a parameter that differs from an idle engine.
struct BandMotionFact: Equatable {
    var param: Int
    var name: String
    var value: Int
    var text: String
    var group: BandParam.Group
    /// Set when this is a KNOB of the built-in effect the program calls: its argument slot.
    var arg: Int? = nil
}

enum BandMotion {
    /// Parameters that only say "this LED shows its own colour" in the plain layouts, and the RGB
    /// slots themselves: they are the COLOURS, not the motion.
    private static func isColourPlumbing(_ id: Int, _ value: Int) -> Bool {
        if id >= 0x55 && id <= 0x63 { return true }
        if id >= 0x10 && id <= 0x14 && value >= 0x05 && value <= 0x09 { return true }
        return false
    }

    /// Everything the effect's program set up, in words: each parameter it leaves different from
    /// an idle engine (colour plumbing left out unless `includeColours`).
    static func facts(_ hex: String, includeColours: Bool = false) -> [BandMotionFact] {
        guard let loc = BandComposer.locate(hex), let now = BandEngine.parameters(body: loc.body) else { return [] }
        let idle: [Int] = BandEngine.defaultParameters
        var out: [BandMotionFact] = []
        var knobbed: Set<Int> = []
        if let site = BandCall.site(hex) {
            for k in BandCall.arguments(site.id) {
                guard let first = k.params.first, first < now.count else { continue }
                for q in k.params { knobbed.insert(q) }
                out.append(BandMotionFact(param: first, name: k.name, value: now[first],
                                          text: BandParams.valueText(first, now[first]),
                                          group: BandParams.param(first)?.group ?? .internalState, arg: k.index))
            }
        }
        for g in BandParam.Group.allCases where g != .internalState {
            for p in BandParams.inGroup(g) {
                if p.id >= now.count || now[p.id] == idle[p.id] || knobbed.contains(p.id) { continue }
                if !includeColours && isColourPlumbing(p.id, now[p.id]) { continue }
                out.append(BandMotionFact(param: p.id, name: p.name, value: now[p.id],
                                          text: BandParams.valueText(p.id, now[p.id]), group: g))
            }
        }
        return out
    }

    /// The current value of parameter `id` once the program has run (nil when the band ignores it).
    static func value(_ hex: String, _ id: Int) -> Int? {
        guard let loc = BandComposer.locate(hex), let now = BandEngine.parameters(body: loc.body), id >= 0, id < now.count else { return nil }
        return now[id]
    }

    /// The packet with parameter `id` set to `value`: an existing direct write of it is changed in
    /// place, otherwise a `D0 id value` step is added at the end of the program (before the buzz).
    /// nil when it does not fit, or when the program overrides it again afterwards.
    static func setting(_ hex: String, _ id: Int, to value: Int) -> String? {
        guard let loc = BandComposer.locate(hex) else { return nil }
        let body: [UInt8] = loc.body
        var edited: String? = nil
        // The last top-level Dx step that writes this parameter.
        for s in BandComposer.steps(hex).reversed() where s.start >= 2 && s.length >= 3 {
            let op: Int = Int(body[s.start])
            if op & 0xF0 != 0xD0 { continue }
            let first: Int = Int(body[s.start + 1])
            let n: Int = min((op & 0x0F) + 1, s.length - 2)
            if id >= first && id < first + n {
                let at: Int = s.start + 2 + (id - first)
                edited = BandComposer.replacingBody(hex, at..<(at + 1), with: [UInt8(value & 0xFF)])
                break
            }
        }
        if edited == nil, let site = BandCall.site(hex),
           let knob = BandCall.arguments(site.id).first(where: { $0.params == [id] }),
           let viaArg = BandCall.setting(hex, knob.index, to: value), BandMotion.value(viaArg, id) == (value & 0xFF) {
            // A knob of the built-in the program calls: hand it over as an argument (one byte less).
            return viaArg
        }
        if edited == nil {
            edited = BandComposer.appendingStep(hex, [0xD0, UInt8(id & 0xFF), UInt8(value & 0xFF)])
        }
        guard let out = edited, BandMotion.value(out, id) == (value & 0xFF) else {
            // An in-place edit can be overridden later in the program: fall back to a write at the end.
            if let appended = BandComposer.appendingStep(hex, [0xD0, UInt8(id & 0xFF), UInt8(value & 0xFF)]),
               BandMotion.value(appended, id) == (value & 0xFF) {
                return appended
            }
            return nil
        }
        return out
    }

    /// One line for a motion nobody named: its facts joined, or "" when it sets nothing up.
    /// Set a motion fact: a knob goes in as the built-in's argument, anything else as a parameter.
    static func setting(_ hex: String, _ id: Int, arg: Int?, to value: Int) -> String? {
        if let slot = arg, let out = BandCall.setting(hex, slot, to: value) { return out }
        return setting(hex, id, to: value)
    }

    /// Put a parameter (or a knob) back to what it is when nothing sets it: a step that only wrote
    /// this parameter is removed, a knob goes back to the idle argument, anything else is written
    /// back to its idle value. nil when nothing can be changed.
    static func resetting(_ hex: String, _ id: Int, arg: Int?) -> String? {
        if let slot = arg { return BandCall.setting(hex, slot, to: BandCall.idleArgument) }
        guard let loc = BandComposer.locate(hex) else { return nil }
        let body: [UInt8] = loc.body
        for s in BandComposer.steps(hex).reversed() where s.start >= 2 && s.length == 3 {
            if Int(body[s.start]) == 0xD0 && Int(body[s.start + 1]) == id {
                if let out = BandComposer.removingStep(hex, s) { return out }
            }
        }
        let idle: [Int] = BandEngine.defaultParameters
        guard id >= 0, id < idle.count else { return nil }
        return setting(hex, id, to: idle[id])
    }

    static func summary(_ hex: String) -> String {
        let f: [BandMotionFact] = facts(hex)
        if f.isEmpty { return "" }
        return f.prefix(4).map { $0.name + " " + $0.text }.joined(separator: " · ") + (f.count > 4 ? " · +\(f.count - 4) more" : "")
    }
}

// MARK: - The four sequences as pictures: two on/off bit patterns, two value lists

/// The engine's sequences read their steps from the parameter file itself: a "data at" pointer
/// (06…09) says where, a length (0A…0D) how many steps. A bit pattern reads one BIT per step, the
/// first step being the top bit of the first byte; a value list reads one BYTE per step. This
/// turns them into rows of cells and back (the same reading as the engine's sequence drivers
/// 68…6F).
enum BandPattern {
    /// Sequence numbers: 0 and 1 are bit patterns 1 and 2, 2 and 3 are value lists 1 and 2.
    static let names: [String] = ["Bit pattern 1", "Bit pattern 2", "Value list 1", "Value list 2"]
    /// The free bytes patterns are meant to live in.
    static let dataRange: ClosedRange<Int> = 0x24...0x2D

    static func isBits(_ which: Int) -> Bool { return which == 0 || which == 1 }
    static func pointerParam(_ which: Int) -> Int { return 0x06 + which }
    static func lengthParam(_ which: Int) -> Int { return 0x0A + which }
    static func speedParam(_ which: Int) -> Int { return 0x51 + which }
    /// The driver a level follows to read this sequence in hard steps (68, 6A, 6C, 6E).
    static func driver(_ which: Int) -> Int { return 0x68 + 2 * which }

    /// How many steps the sequence has (0...127) in parameter file `p`.
    static func length(_ p: [Int], _ which: Int) -> Int {
        guard which >= 0, which < 4, p.count > lengthParam(which) else { return 0 }
        return p[lengthParam(which)] & 0x7F
    }

    /// The parameter that holds step `step` of the sequence (for a bit pattern: the byte the
    /// step's bit is in), or nil when it lies outside the parameter file.
    static func dataParam(_ p: [Int], _ which: Int, _ step: Int) -> Int? {
        guard which >= 0, which < 4, step >= 0, p.count > pointerParam(which) else { return nil }
        let id: Int = p[pointerParam(which)] + (isBits(which) ? step >> 3 : step)
        return id < BandParams.count && id < p.count ? id : nil
    }

    /// True when that step's byte is one of the free pattern bytes (24…2D), so changing it changes
    /// nothing else.
    static func editable(_ p: [Int], _ which: Int, _ step: Int) -> Bool {
        guard let id = dataParam(p, which, step) else { return false }
        return dataRange.contains(id)
    }

    /// The mask of step `step`'s bit inside its byte: the first step is the top bit.
    static func bitMask(_ step: Int) -> Int { return 0x80 >> (step & 7) }

    /// Bit pattern `which` (0 or 1) in parameter file `p`: one on/off per step.
    static func bits(_ p: [Int], _ which: Int) -> [Bool] {
        guard isBits(which) else { return [] }
        return (0..<length(p, which)).map { (step: Int) -> Bool in
            guard let id = dataParam(p, which, step) else { return false }
            return p[id] & bitMask(step) != 0
        }
    }

    /// Value list `which` (2 or 3) in parameter file `p`: one byte 0...255 per step.
    static func values(_ p: [Int], _ which: Int) -> [Int] {
        guard which == 2 || which == 3 else { return [] }
        return (0..<length(p, which)).map { (step: Int) -> Int in
            guard let id = dataParam(p, which, step) else { return 0 }
            return p[id] & 0xFF
        }
    }

    private static func file(_ hex: String) -> [Int]? {
        guard let loc = BandComposer.locate(hex) else { return nil }
        return BandEngine.parameters(body: loc.body)
    }

    /// Bit pattern `which` of the packet's program ([] when the band ignores the packet).
    static func bits(_ hex: String, _ which: Int) -> [Bool] {
        guard let p = file(hex) else { return [] }
        return bits(p, which)
    }

    /// Value list `which` of the packet's program.
    static func values(_ hex: String, _ which: Int) -> [Int] {
        guard let p = file(hex) else { return [] }
        return values(p, which)
    }

    /// The packet with step `step` of bit pattern `which` flipped: the byte that holds the bit is
    /// rewritten through `BandMotion.setting`. nil when the step does not exist, its byte is not a
    /// free pattern byte, or the packet has no room.
    static func togglingBit(_ hex: String, _ which: Int, _ step: Int) -> String? {
        guard isBits(which), let p = file(hex), step >= 0, step < length(p, which),
              let id = dataParam(p, which, step), dataRange.contains(id) else { return nil }
        return BandMotion.setting(hex, id, to: p[id] ^ bitMask(step))
    }

    /// The packet with step `step` of value list `which` set to `value` (0...255).
    static func settingValue(_ hex: String, _ which: Int, _ step: Int, to value: Int) -> String? {
        guard which == 2 || which == 3, let p = file(hex), step >= 0, step < length(p, which),
              let id = dataParam(p, which, step), dataRange.contains(id) else { return nil }
        return BandMotion.setting(hex, id, to: value & 0xFF)
    }
}

// MARK: - The knobs of a built-in effect

/// One argument of a built-in effect: the engine parameter(s) it ends up in.
struct BandCallArg: Equatable {
    /// Argument slot, 0...7 (the position after a 58–5F "hand over" step).
    var index: Int
    var params: [Int]
    var name: String
}

/// Built-in effects are small programs that TAKE ARGUMENTS: a `58–5F` step in front of the call
/// hands over up to eight values and the built-in copies them into engine parameters. This works
/// out, by running the engine, which parameter each argument of each built-in lands in — so every
/// built-in's knobs can be named and set.
enum BandCall {
    /// The value an argument has when the program never hands one over.
    static let idleArgument: Int = 0x0C

    private static let lock: NSLock = NSLock()
    private static var cache: [Int: [BandCallArg]] = [:]

    private static func file(_ id: Int, _ args: [UInt8]) -> [Int]? {
        return BandEngine.parameters(body: [0x00, 0x00, 0x5F] + args + [0x48, UInt8(id & 0xFF)])
    }

    /// The arguments built-in `id` reads, in slot order. Empty when it takes none.
    static func arguments(_ id: Int) -> [BandCallArg] {
        lock.lock()
        if let hit = cache[id] { lock.unlock(); return hit }
        lock.unlock()
        var out: [BandCallArg] = []
        if BandEngine.builtInProgram(id) != nil {
            let probes: [UInt8] = [0x04, 0x22, 0x55]
            for k in 0..<8 {
                var files: [[Int]] = []
                for v in probes {
                    var args: [UInt8] = [UInt8](repeating: 0x10, count: 8)
                    args[k] = v
                    if let f = file(id, args) { files.append(f) }
                }
                if files.count != probes.count { continue }
                var fed: [Int] = []
                for i in 0..<files[0].count {
                    // The parameter carries the argument itself, whatever it is.
                    if (0..<probes.count).allSatisfy({ files[$0][i] == Int(probes[$0]) }) { fed.append(i) }
                }
                if fed.isEmpty { continue }
                out.append(BandCallArg(index: k, params: fed, name: knobName(fed)))
            }
        }
        lock.lock(); cache[id] = out; lock.unlock()
        return out
    }

    private static func knobName(_ params: [Int]) -> String {
        if params == [0x10, 0x11, 0x12, 0x13, 0x14] { return "Every LED shows" }
        if params == [0x3D, 0x41, 0x46] { return "All three oscillators: shape" }
        if params == [0x3E, 0x42, 0x47] { return "All three oscillators: period" }
        if params.count == 1 { return BandParams.name(params[0]) }
        return BandParams.name(params[0]) + " (+\(params.count - 1) more)"
    }

    /// Where a program calls a built-in: the call step, the built-in, and the hand-over step
    /// directly in front of it (if any).
    struct Site: Equatable {
        var call: ProgramStep
        var id: Int
        var handOver: ProgramStep?
        /// The values handed over, slot 0 first.
        var given: [Int]
    }

    /// The first built-in call of the packet's program.
    static func site(_ hex: String) -> Site? {
        guard let loc = BandComposer.locate(hex) else { return nil }
        let body: [UInt8] = loc.body
        let all: [ProgramStep] = BandComposer.steps(hex)
        for (n, s) in all.enumerated() where s.start >= 2 && s.length >= 2 {
            let op: Int = Int(body[s.start])
            if op != 0x48 && op != 0x4A { continue }
            let id: Int = Int(body[s.start + 1])
            if op == 0x4A {
                return Site(call: s, id: id, handOver: nil, given: s.length >= 3 ? [Int(body[s.start + 2])] : [])
            }
            if n > 0 {
                let prev: ProgramStep = all[n - 1]
                if prev.start >= 2, Int(body[prev.start]) & 0xF8 == 0x58, prev.length >= 2 {
                    let vals: [Int] = (1..<prev.length).map { Int(body[prev.start + $0]) }
                    return Site(call: s, id: id, handOver: prev, given: vals)
                }
            }
            return Site(call: s, id: id, handOver: nil, given: [])
        }
        return nil
    }

    /// Argument `index` of the program's built-in call as it stands (the idle value when not given).
    static func value(_ hex: String, _ index: Int) -> Int? {
        guard let s = site(hex) else { return nil }
        return index < s.given.count ? s.given[index] : idleArgument
    }

    /// The packet with argument `index` of its built-in call set to `value`: the hand-over step is
    /// changed, widened or added. nil when there is no call or it does not fit.
    static func setting(_ hex: String, _ index: Int, to value: Int) -> String? {
        guard index >= 0, index < 8, let s = site(hex), let loc = BandComposer.locate(hex) else { return nil }
        let v: UInt8 = UInt8(value & 0xFF)
        if Int(loc.body[s.call.start]) == 0x4A {
            if index != 0 || s.call.length < 3 { return nil }
            return BandComposer.replacingBody(hex, (s.call.start + 2)..<(s.call.start + 3), with: [v])
        }
        var given: [UInt8] = s.given.map { UInt8($0 & 0xFF) }
        while given.count <= index { given.append(UInt8(idleArgument)) }
        given[index] = v
        let step: [UInt8] = [UInt8(0x58 + given.count - 1)] + given
        if let old = s.handOver {
            return BandComposer.replacingStep(hex, old, with: step)
        }
        return BandComposer.insertingStep(hex, step, at: s.call.start)
    }
}
