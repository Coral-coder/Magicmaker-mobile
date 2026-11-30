import Foundation

// The Lab's library of building blocks. Everything listed here was run on the MagicBand+ firmware
// (colour layout x motion, every built-in effect, every starting look): the labels say what the band
// was seen to do, and the list leaves out what stays dark. ios/BandBlocksCheck re-checks it in CI
// against the same engine the preview uses.

enum BandBlocks {
    // MARK: - Colours and buzz

    static func colourLabel(_ index: Int) -> String {
        let i: Int = index & 0x1F
        return "#" + String(format: "%02X", i) + " " + StarlightColors.nameFor(i)
    }

    /// The LEDs a solid colour step can light (top three bits of its colour byte).
    static let solidTargets: [(field: Int, label: String)] = [
        (7, "All five LEDs"),
        (1, "Top-right only"),
        (2, "Bottom-right only"),
        (3, "Bottom-left only"),
        (4, "Top-left only"),
    ]

    /// The band's vibration patterns, exactly as its firmware stores them (pulse lengths and
    /// strengths). There are eleven; B0 stops the motor and BC–BF do nothing.
    static let buzzPatterns: [(id: Int, name: String, detail: String)] = [
        (0, "No buzz", "B0 stops / no vibration."),
        (1, "Short tap", "One 85 ms tap."),
        (2, "Double tap", "Two 85 ms taps, 250 ms apart (0.4 s)."),
        (3, "Triple tap", "Three 85 ms taps, 250 ms apart (0.8 s)."),
        (4, "Rising three", "85 ms, 200 ms, 300 ms buzzes (0.8 s)."),
        (5, "Six-tap burst", "Six quick 85 ms taps (1 s)."),
        (6, "Short-long-short", "Three short, three long, three short (2 s)."),
        (7, "Long swell", "Strength ramps up and down twice (1.7 s)."),
        (8, "Pulsing swell", "Ten pulses that grow then fade (1.2 s)."),
        (9, "Short buzz", "One 150 ms buzz."),
        (10, "Medium buzz", "One 350 ms buzz."),
        (11, "Long buzz", "One 700 ms buzz."),
    ]

    /// A buzz pattern as the band's motor plays it: (milliseconds, strength 0...255) in order;
    /// strength 0 is a pause. Empty for "no buzz" and the ids the band ignores.
    static func buzzPulses(_ pattern: Int) -> [(ms: Int, strength: Int)] {
        func taps(_ on: [Int], gap: Int) -> [(ms: Int, strength: Int)] {
            var out: [(ms: Int, strength: Int)] = []
            for (n, d) in on.enumerated() {
                if n > 0 { out.append((gap, 0)) }
                out.append((d, 255))
            }
            return out
        }
        switch pattern & 0x0F {
        case 1: return taps([85], gap: 0)
        case 2: return taps([85, 85], gap: 250)
        case 3: return taps([85, 85, 85], gap: 250)
        case 4: return taps([85, 200, 300], gap: 100)
        case 5: return taps([85, 85, 85, 85, 85, 85], gap: 100)
        case 6:
            return taps([85, 85, 85], gap: 85) + [(85, 0)] + taps([170, 170, 170], gap: 170) + [(170, 0)] + taps([85, 85, 85], gap: 85)
        case 7:
            // Strength climbs, falls and climbs again in 20 ms steps.
            var ramp: [Int] = []
            for k in 0..<28 { ramp.append(min(246, 1 + k * 245 / 27)) }
            let all: [Int] = ramp + Array(ramp.reversed()) + ramp
            return all.map { (ms: 20, strength: $0) }
        case 8:
            var out: [(ms: Int, strength: Int)] = []
            for (n, v) in [10, 55, 110, 155, 210, 255, 210, 155, 110, 55].enumerated() {
                if n > 0 { out.append((35, 0)) }
                out.append((85, v))
            }
            return out
        case 9: return [(150, 255)]
        case 10: return [(350, 255)]
        case 11: return [(700, 255)]
        default: return []
        }
    }

    /// (value, label) for a buzz picker.
    static let buzzOptions: [(value: Int, label: String)] = buzzPatterns.map { (value: $0.id, label: $0.id == 0 ? $0.name : $0.name + " · " + $0.detail) }

    static func buzzLabel(_ pattern: Int) -> String {
        let p: Int = pattern & 0x0F
        for b in buzzPatterns where b.id == p { return b.name }
        return "Nothing (B" + String(format: "%X", p) + " is ignored)"
    }

    // MARK: - Built-in effects (program step 48 xx)

    struct BuiltIn: Equatable {
        var id: Int
        var name: String
        /// True when it animates the colours of the colour step in front of it; false when it
        /// brings its own colours (the colour step then makes no difference).
        var usesColours: Bool
        /// Worth showing first: it visibly moves on its own.
        var featured: Bool
        var label: String {
            return name + " · " + String(format: "%02X", id) + (usesColours ? "" : " (own colours)")
        }
    }

    /// Every built-in the band lights up with when called on its own after a colour step. Five ids
    /// (86, 87, 8B, 8E, 99) stay dark alone — they are parts used by other built-ins — and are left out.
    static let builtIns: [BuiltIn] = [
        BuiltIn(id: 0xA2, name: "Breathe", usesColours: true, featured: true),
        BuiltIn(id: 0x81, name: "Fade in, again and again", usesColours: true, featured: true),
        BuiltIn(id: 0x8C, name: "Blink", usesColours: true, featured: true),
        BuiltIn(id: 0x93, name: "Slow flash", usesColours: true, featured: true),
        BuiltIn(id: 0x8F, name: "Centre and corners take turns", usesColours: true, featured: true),
        BuiltIn(id: 0x9F, name: "Centre / corners flip", usesColours: true, featured: true),
        BuiltIn(id: 0xAE, name: "Sparkle", usesColours: true, featured: true),
        BuiltIn(id: 0xA5, name: "Red sparks over your colours", usesColours: true, featured: true),
        BuiltIn(id: 0xA8, name: "Twinkle sparks", usesColours: true, featured: true),
        BuiltIn(id: 0xA9, name: "Twinkle sparks (variant)", usesColours: true, featured: false),
        BuiltIn(id: 0xAF, name: "Slow build-up", usesColours: true, featured: true),
        BuiltIn(id: 0x97, name: "Rainbow, smooth", usesColours: false, featured: true),
        BuiltIn(id: 0x85, name: "Rainbow steps", usesColours: false, featured: true),
        BuiltIn(id: 0x84, name: "Rainbow, slow", usesColours: false, featured: false),
        BuiltIn(id: 0x9B, name: "Rainbow wave", usesColours: false, featured: true),
        BuiltIn(id: 0xA6, name: "Rainbow chase", usesColours: false, featured: true),
        BuiltIn(id: 0xB0, name: "Rainbow wheel", usesColours: false, featured: true),
        BuiltIn(id: 0x90, name: "Yellow chase", usesColours: false, featured: true),
        BuiltIn(id: 0x91, name: "Yellow / red flash", usesColours: false, featured: true),
        BuiltIn(id: 0xAA, name: "Blue-purple-red drift", usesColours: false, featured: false),
        BuiltIn(id: 0x80, name: "Blue blip, one corner", usesColours: false, featured: false),
        BuiltIn(id: 0x88, name: "Rainbow steps, then fade", usesColours: false, featured: false),
        BuiltIn(id: 0x89, name: "Rainbow, slow (variant)", usesColours: false, featured: false),
        BuiltIn(id: 0x96, name: "Green-to-red steps", usesColours: false, featured: false),
        BuiltIn(id: 0x9C, name: "Red to green, slowly", usesColours: false, featured: false),
        BuiltIn(id: 0xA0, name: "Rainbow steps (variant)", usesColours: false, featured: false),
        BuiltIn(id: 0xA1, name: "Rainbow, slow (variant 2)", usesColours: false, featured: false),
        BuiltIn(id: 0xA7, name: "Rainbow chase (variant)", usesColours: false, featured: false),
        BuiltIn(id: 0xAD, name: "Rainbow steps (variant 2)", usesColours: false, featured: false),
        BuiltIn(id: 0x8D, name: "Centre and corners, then centre", usesColours: true, featured: false),
        BuiltIn(id: 0x9E, name: "Centre and corners, then corners", usesColours: true, featured: false),
        BuiltIn(id: 0x92, name: "Flash with a white centre", usesColours: true, featured: false),
        BuiltIn(id: 0x98, name: "Quick flashes", usesColours: true, featured: false),
        BuiltIn(id: 0x9D, name: "Quick flashes (variant)", usesColours: true, featured: false),
        BuiltIn(id: 0x82, name: "Steady, corners dimmed", usesColours: true, featured: false),
        BuiltIn(id: 0x83, name: "Steady, centre dimmed", usesColours: true, featured: false),
        BuiltIn(id: 0x8A, name: "Steady (needs parameters to move)", usesColours: true, featured: false),
        BuiltIn(id: 0x94, name: "Steady (94, needs parameters)", usesColours: true, featured: false),
        BuiltIn(id: 0x95, name: "Steady (95, needs parameters)", usesColours: true, featured: false),
        BuiltIn(id: 0x9A, name: "Steady (9A, needs parameters)", usesColours: true, featured: false),
        BuiltIn(id: 0xA3, name: "Steady (A3, needs parameters)", usesColours: true, featured: false),
        BuiltIn(id: 0xA4, name: "Steady (A4, needs parameters)", usesColours: true, featured: false),
        BuiltIn(id: 0xAB, name: "Steady (AB, needs parameters)", usesColours: true, featured: false),
        BuiltIn(id: 0xAC, name: "Green-aqua-blue, steady", usesColours: false, featured: false),
        BuiltIn(id: 0xB1, name: "Centre + bottom-right turn red", usesColours: true, featured: false),
        BuiltIn(id: 0xB2, name: "Centre + bottom-right turn green", usesColours: true, featured: false),
        BuiltIn(id: 0xB3, name: "Centre + bottom-right turn blue", usesColours: true, featured: false),
        BuiltIn(id: 0xB4, name: "Centre + bottom-right turn cyan", usesColours: true, featured: false),
        BuiltIn(id: 0xB5, name: "Centre + bottom-right turn magenta", usesColours: true, featured: false),
        BuiltIn(id: 0xB6, name: "Centre + bottom-right turn yellow", usesColours: true, featured: false),
        BuiltIn(id: 0xB7, name: "Centre + bottom-right turn pink", usesColours: true, featured: false),
        BuiltIn(id: 0xB8, name: "Centre + bottom-right turn red (B8)", usesColours: true, featured: false),
        BuiltIn(id: 0xB9, name: "Centre + bottom-right turn white", usesColours: true, featured: false),
    ]

    static func builtIn(_ id: Int) -> BuiltIn? {
        for b in builtIns where b.id == id { return b }
        return nil
    }

    // MARK: - Motion choices

    struct MotionChoice: Equatable {
        var motion: BandComposer.Motion
        var name: String
        var note: String
    }

    /// The motions the simple builder offers, most useful first.
    static let motions: [MotionChoice] = {
        var out: [MotionChoice] = [
            MotionChoice(motion: .still, name: "Steady", note: "The colours just glow, then fade."),
            MotionChoice(motion: .rotate, name: "Rotate", note: "Your colours circle the band."),
            MotionChoice(motion: .shuffle, name: "Shuffle", note: "Your colours swap places."),
        ]
        for r in BandBlocks.recipes {
            out.append(MotionChoice(motion: .custom(r.bytes), name: r.name, note: r.note))
        }
        for b in BandBlocks.builtIns where b.featured {
            out.append(MotionChoice(motion: .builtIn(b.id), name: b.name,
                                    note: b.usesColours ? "Moves your colours." : "Brings its own colours."))
        }
        for b in BandBlocks.builtIns where !b.featured {
            out.append(MotionChoice(motion: .builtIn(b.id), name: b.name,
                                    note: b.usesColours ? "Uses your colours." : "Brings its own colours."))
        }
        return out
    }()

    /// Motions built straight from engine parameters (each checked on the band engine and
    /// firmware). They are ordinary steps: every value in them can be changed afterwards.
    struct Recipe: Equatable {
        var name: String
        var note: String
        var bytes: [UInt8]
    }

    static let recipes: [Recipe] = [
        Recipe(name: "Pulse", note: "Brightness follows a 2 s sine.", bytes: [0xD1, 0x3D, 0x02, 0x0A, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Pulse, fast", note: "Brightness follows a 0.6 s sine.", bytes: [0xD1, 0x3D, 0x02, 0x03, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Heartbeat", note: "Brightness follows half-sine bumps.", bytes: [0xD1, 0x3D, 0x04, 0x06, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Strobe", note: "On / off every 0.2 s.", bytes: [0xD1, 0x3D, 0x07, 0x01, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Slow blink", note: "On / off every 2 s.", bytes: [0xD1, 0x3D, 0x07, 0x0A, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Fade in, once", note: "Brightness ramps up over 4 s and stays.", bytes: [0xD1, 0x3D, 0x86, 0x14, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Fade out, once", note: "Brightness ramps down over 4 s.", bytes: [0xD1, 0x3D, 0xC6, 0x14, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Flicker", note: "Brightness follows smooth noise.", bytes: [0xD1, 0x3D, 0x0A, 0x02, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Random flashes", note: "Brightness follows random pulses.", bytes: [0xD1, 0x3D, 0x08, 0x03, 0xD0, 0x37, 0xF0]),
        Recipe(name: "Random brightness", note: "A new brightness every step.", bytes: [0xD0, 0x37, 0x84]),
        Recipe(name: "Crossfade", note: "Centre and corners swap colours smoothly.", bytes: [0x58, 0xF4, 0x48, 0x82, 0xD1, 0x46, 0x02, 0x0F]),
        Recipe(name: "Crossfade wave", note: "The swap ripples from LED to LED.", bytes: [0x58, 0xF4, 0x48, 0x82, 0xD1, 0x46, 0x02, 0x0F, 0xD0, 0x65, 0x0A]),
        Recipe(name: "LEDs take turns", note: "The LED mask follows a ramp.", bytes: [0xD0, 0x31, 0xF0]),
        Recipe(name: "Twinkle", note: "Sparks start at random and fade.", bytes: [0x59, 0x20, 0x60, 0x48, 0xAE]),
        Recipe(name: "Twinkle, busy", note: "More sparks, quicker fade.", bytes: [0x59, 0x70, 0x40, 0x48, 0xAE]),
        Recipe(name: "Flash pattern", note: "Brightness follows an on/off bit pattern.", bytes: [0x5B, 0x04, 0x08, 0xAA, 0x00, 0x48, 0x9D]),
    ]

    static func motionName(_ m: BandComposer.Motion) -> String {
        switch m {
        case .still: return "Steady"
        case .rotate: return "Rotate"
        case .shuffle: return "Shuffle"
        case .builtIn(let id):
            if BandStored.ids.contains(id) { return BandStored.name(id) + " (on the band)" }
            return builtIn(id)?.name ?? ("Built-in " + String(format: "%02X", id))
        case .custom(let b):
            for r in recipes where r.bytes == b { return r.name }
            // A built-in with its knobs turned: name the built-in.
            var at: Int = 0
            if let first = b.first, first & 0xF8 == 0x58 { at = Int(first & 0x07) + 2 }
            if at + 1 < b.count, b[at] == 0x48, let known = builtIn(Int(b[at + 1])) { return known.name + ", adjusted" }
            // A wait first and a wait-and-loop last: a sequence of scenes.
            if let first = b.first, first & 0xF0 == 0xF0 || first == 0x44, b.count >= 4, b[b.count - 2] == 0x45 { return "Scene sequence" }
            return "Custom"
        }
    }

    // MARK: - Steps a person can add

    struct StepChoice: Equatable {
        var name: String
        var note: String
        var bytes: [UInt8]
    }

    /// Ready-made steps for "ADD A STEP". Each is complete (its length is right) and editable
    /// afterwards like any other step.
    static let addableSteps: [StepChoice] = [
        StepChoice(name: "One colour, all LEDs", note: "0E — a solid colour.", bytes: [0x0E, 0xFB]),
        StepChoice(name: "Centre + corners", note: "0F — two colours.", bytes: [0x0F, 0x5B, 0x55]),
        StepChoice(name: "Five LED colours", note: "0F — one colour per LED.", bytes: [0x0F, 0xB5, 0xB2, 0xB9, 0xB6, 0xA4]),
        StepChoice(name: "Rotate", note: "30 — the colours circle the band.", bytes: [0x30]),
        StepChoice(name: "Shuffle", note: "31 — the colours swap places.", bytes: [0x31]),
        StepChoice(name: "Built-in effect", note: "48 xx — pick which one afterwards.", bytes: [0x48, 0xA2]),
        StepChoice(name: "Set a parameter", note: "D0 — one engine parameter (number, value).", bytes: [0xD0, 0x37, 0xF4]),
        StepChoice(name: "Vibration", note: "Bx — a buzz pattern.", bytes: [0xB1]),
    ]

    // MARK: - Starting looks

    struct Look: Equatable {
        var name: String
        var hex: String
    }

    /// Whole effects to start from: the simple shapes first, then the recorded park effects. Every
    /// one is accepted and lights up on the band firmware.
    static let looks: [Look] = {
        let t = BandComposer.Timing(startDelay: 0, hold: 0, speed: 0, fade: 2, repeats: 5)
        func make(_ name: String, _ layout: BandComposer.Layout, _ colours: [Int], _ motion: BandComposer.Motion) -> Look {
            return Look(name: name, hex: BandComposer.compose(layout: layout, colours: colours, motion: motion, buzz: 0,
                                                              timing: t, reach: .plain, channel: 1))
        }
        var out: [Look] = [
            make("One colour", .all, [0x16], .still),
            make("Centre + corners", .centreRing, [0x1B, 0x15], .still),
            make("Five colours", .five, [0x15, 0x12, 0x19, 0x16, 0x04], .still),
            make("Rotating colours", .five, [0x15, 0x12, 0x19, 0x16, 0x04], .rotate),
            make("Shuffling colours", .five, [0x08, 0x16, 0x08, 0x16, 0x1B], .shuffle),
            make("Breathe", .all, [0x08], .builtIn(0xA2)),
            make("Sparkle", .five, [0x1B, 0x16, 0x1B, 0x16, 0x1B], .builtIn(0xAE)),
            make("Twinkle sparks", .all, [0x19], .builtIn(0xA8)),
            make("Your gradient, travelling", .none, [],
                 .custom([0x29, 0x05, 0x15, 0x12, 0x19, 0x16, 0x04, 0x48, 0xA1, 0xD0, 0x0E, 0xFF, 0xD1, 0x4D, 0xF4, 0x19, 0xD1, 0x46, 0x06, 0x0F])),
            make("Rainbow", .none, [], .builtIn(0x97)),
            make("Rainbow chase", .none, [], .builtIn(0xA6)),
            make("Rainbow wheel", .none, [], .builtIn(0xB0)),
        ]
        for show in LabPacketBuilder.showEffects {
            out.append(Look(name: show.0, hex: HexUtils.canonicalHex(show.1)))
        }
        return out
    }()
}
