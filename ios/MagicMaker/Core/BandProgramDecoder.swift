import Foundation

// Explains an E9 effect body byte by byte: the header fields and every instruction in the program
// (body[2...]). The "data" bytes a packet ends with are not opaque — they are real engine
// instructions (set a colour, rotate, set a parameter, buzz …). This walks them exactly the way the
// band does (opcode → size), so each byte gets a plain-language label.
//
// Behaviour and opcode sizes follow docs/BAND_ENGINE.md (the engine spec) and are the same the
// shipped BandEngine renders. Pure Foundation; shared by the Lab and the firmware panel.

/// One explained slice of the body.
struct ProgramStep: Equatable {
    /// Byte offset within the body (body[0] is the start byte).
    var start: Int
    var length: Int
    /// The bytes, as hex.
    var hex: String
    /// Short label, e.g. "Solid colour" or "Rotate".
    var title: String
    /// One line of plain English.
    var detail: String
    /// The parts of this step a person can change, each one byte (or part of a byte) of the step.
    var fields: [StepField] = []
}

/// One editable part of a step: which byte (offset inside the step) and what kind of value it is.
struct StepField: Equatable {
    enum Kind: String {
        case startDelay   // header byte 0, low 6 bits: x 20 ms
        case hold         // header byte 0, top 2 bits: 0 / 0.5 / 1 / 2 s
        case speed        // header byte 1, top 2 bits: 50 / 100 / 250 / 500 ms per frame
        case fade         // header byte 1, bits 4-5: 0 / 0.5 / 1 / 2 s
        case repeats      // header byte 1, low 4 bits: 1...15
        case palette      // low 5 bits = palette colour, the top 3 bits stay
        case leds         // top 3 bits of a solid colour byte: which LEDs
        case buzz         // low 4 bits of a Bx byte: 0 = none, 1...15 = pattern
        case arrange      // the whole byte: 30 rotate / 31 shuffle
        case subEffect    // the whole byte: built-in effect id 80...B9
        case value        // the whole byte, any value
    }
    var offset: Int
    var kind: Kind
    var label: String
    /// For a plain value that is written to an engine parameter: which one (so the right choices
    /// can be offered and the value read in words).
    var param: Int? = nil
}

enum BandProgramDecoder {
    /// The header + program of an E9 body, as labelled steps. `body` is the E9 record's value bytes.
    static func explain(body: [UInt8]) -> [ProgramStep] {
        guard body.count >= 2 else {
            return body.isEmpty ? [] : [ProgramStep(start: 0, length: body.count,
                                                    hex: hex(body), title: "Too short",
                                                    detail: "An effect body needs at least the two header bytes.")]
        }
        var out: [ProgramStep] = []
        // Header byte 0: start & hold.
        let b0 = Int(body[0])
        let pre = (b0 & 0x3F) * 20
        let head = [0, 500, 1000, 2000][b0 >> 6]
        out.append(ProgramStep(start: 0, length: 1, hex: byte(body[0]), title: "Start / hold",
                               detail: "\(pre == 0 ? "No delay" : "Wait \(pre) ms") before starting"
                                     + (head == 0 ? "" : "; hold the last image \(ms(head)) into the fade"),
                               fields: [StepField(offset: 0, kind: .startDelay, label: "Start delay"),
                                        StepField(offset: 0, kind: .hold, label: "Hold at the end")]))
        // Header byte 1: timing.
        let b1 = Int(body[1])
        let stepMs = b1 == 0 ? 100 : [50, 100, 250, 500][b1 >> 6]
        let fade = b1 == 0 ? 0 : [0, 500, 1000, 2000][(b1 >> 4) & 3]
        let reps = b1 == 0 ? 1 : max(1, b1 & 0x0F)
        out.append(ProgramStep(start: 1, length: 1, hex: byte(body[1]), title: "Timing",
                               detail: "\(stepMs) ms per frame · plays \(reps)×"
                                     + (fade == 0 ? " · no fade" : " · \(ms(fade)) fade"),
                               fields: [StepField(offset: 0, kind: .speed, label: "Speed"),
                                        StepField(offset: 0, kind: .repeats, label: "Plays"),
                                        StepField(offset: 0, kind: .fade, label: "Fade out")]))
        // Program: body[2...].
        let prog = Array(body.dropFirst(2))
        if prog.isEmpty {
            out.append(ProgramStep(start: 2, length: 0, hex: "", title: "No program",
                                   detail: "Nothing after the header — the band ignores this packet."))
            return out
        }
        var i = 0
        var guardCount = 0
        while i < prog.count && guardCount < 64 {
            guardCount += 1
            let s = step(prog, i)
            let len = max(1, min(s.length, prog.count - i))
            out.append(ProgramStep(start: 2 + i, length: len, hex: hex(Array(prog[i..<i + len])),
                                   title: s.title, detail: s.detail,
                                   fields: fields(prog, i, len)))
            i += len
        }
        return out
    }

    // MARK: - One instruction

    /// An operand as the engine reads it: 80+ is "the value of" a parameter or driver, below that a
    /// fixed number (the byte doubled).
    private static func operandText(_ v: Int) -> String {
        if v & 0x80 != 0 { return BandParams.driverName(v & 0x7F) }
        return "\(v * 2)"
    }

    private static let primaries: [String] = ["off", "blue", "green", "cyan", "red", "magenta", "yellow", "white"]

    /// The instructions whose behaviour is spelled out exactly from the engine's interpreter.
    private static func exact(_ p: [UInt8], _ i: Int) -> (length: Int, title: String, detail: String)? {
        let op: Int = Int(p[i])
        func b(_ k: Int) -> Int { i + k < p.count ? Int(p[i + k]) : 0 }
        let rest: Int = p.count - i
        switch op {
        case 0x03, 0x04, 0x05, 0x07, 0x08, 0x15...0x1F, 0x35...0x43, 0x49, 0x4B, 0x4D, 0x4F, 0x90...0x9F, 0xE0...0xEF:
            return (rest, "Stop", "\(hexb(op)) is not an instruction: the band stops reading the program here" + (rest > 1 ? " and ignores the \(rest - 1) byte(s) after it." : "."))
        case 0x80...0x8F:
            let kind: Int = op & 7
            let x: String = operandText(b(1)), y: String = operandText(b(2))
            var test: String
            switch kind {
            case 0: test = "\(x) equals \(y)"
            case 1: test = "\(x) is less than \(y)"
            case 2: test = "\(x) and \(y) share a set bit"
            case 3: test = "\(x) or \(y) is not zero"
            case 4: test = "\(y) is between \(x) and \(operandText(b(3)))"
            default: test = ""
            }
            let size: Int = kind == 4 ? 4 : 3
            if test.isEmpty {
                return (size, "Condition", op & 8 != 0 ? "Never true: the program stops here." : "Always passes: carries on.")
            }
            return (size, "Condition", (op & 8 != 0 ? "Carry on only if " : "Stop here if ") + test + ".")
        case 0x44:
            return (2, "Wait", "Hold for \(operandText(b(1))) ticks of 0.1 s, then carry on with the rest (which must sit in the first 19 program bytes).")
        case 0x45:
            return (2, "Wait and loop", "Hold for \(operandText(b(1))) ticks of 0.1 s, then run the program again from its start.")
        case 0x46, 0x47:
            return (1, "Wait until", "Hold here; carry on when the condition right after this is met.")
        case 0xF0:
            return (rest, "Hold forever", "The program rests here for good: what is showing stays" + (rest > 1 ? " and the \(rest - 1) byte(s) after it never run." : "."))
        case 0xF1...0xFF:
            return (1, "Wait", "Hold for \(op & 0x0F) tick(s) of 0.1 s, then carry on with the rest (which must sit in the first 19 program bytes).")
        case 0x4C, 0x4E:
            return (op == 0x4E ? 3 : 2, "Call effect", "Run built-in effect \(hexb(b(1)))" + (BandBlocks.builtIn(b(1)).map { ": " + $0.name } ?? "") + ".")
        case 0x14:
            return (rest, "Store effect", "Keep the bytes after the first three on the band as stored effect \(hexb(b(2) & 0x7F)) (key \(hexb(b(1) & 0x3F))); a later packet can run it with 48 \(hexb(b(2) & 0x7F)). This packet itself plays nothing.")
        case 0x01:
            let x: Int = b(1)
            let how: String = x == 0 ? "freshly at random" : (x == 0xFF ? "from this band's own ID (each band differs, the same every time)" : "to \(operandText(x)) (every band then makes the same \"random\" choices)")
            return (2, "Seed random", "Set the random generator " + how + ".")
        case 0x02:
            return (3, "Copy parameter", "\(BandParams.name(b(1))) = the value of \(BandParams.driverName(b(2) & 0x7F)) right now.")
        case 0x06:
            return (3, "Halve toward", "\(BandParams.name(b(1))) moves halfway toward \(b(2)).")
        case 0x0A:
            let ctl: Int = b(2), n: Int = min(ctl & 0x0F, 8)
            let vals: String = (0..<n).map { hexb(b(3 + $0)) }.joined(separator: " ")
            let how: String = ctl & 0x80 != 0 ? "by the seeded random byte (the same choice until reseeded)" : (ctl & 0x40 != 0 ? "by the distance position" : "at random each time")
            return (n + 3, "Pick from list", "\(BandParams.name(b(1))) = one of \(vals), chosen \(how).")
        case 0x0B:
            return (2, "Set clock", "Jump the motion clock to step \(b(1)).")
        case 0x0C:
            return (2, "Reset clock", "Engine tick back to 100 ms and the motion clock to step \(b(1)).")
        case 0xA0...0xAF:
            return (1, "Reset clock", "Engine tick back to 100 ms and the motion clock to step \(op & 0x0F).")
        case 0x0D:
            return (1, "Random clock", "Start the motion clock at a random step and a random moment, so bands drift apart.")
        case 0x7C:
            return (1, "Reset + random clock", "Reset the engine, then start the motion clock at a random step and moment.")
        case 0x10:
            return (6, "LED order", "The order Rotate and Shuffle use: positions " + (1...5).map { "\(b($0) % 5 + 1)" }.joined(separator: " ") + ".")
        case 0x13:
            let cols: String = (0..<5).map { (k: Int) -> String in
                let x: Int = b(1 + k)
                return "#" + hexb(((x >> 4) & 3) * 85) + hexb(((x >> 2) & 3) * 85) + hexb((x & 3) * 85)
            }.joined(separator: " ")
            return (6, "Packed RGB", "Centre, then the corners clockwise: \(cols) (2 bits per channel).")
        case 0x12:
            let n: Int = b(1) & 0x0F
            return (n + 2, "Gradient colours", (1...3).contains(n) ? "Gradient C = \(n) palette colour(s): " + (0..<n).map { colourName(b(2 + $0) & 0x1F) }.joined(separator: ", ") + "." : "Needs 1–3 colours; with \(n) the band changes nothing.")
        case 0x28:
            let n: Int = b(1) & 0x0F
            return (n + 2, "Gradient RGB", (3...9).contains(n) ? "Gradient C = \(n / 3) RGB colour(s), three bytes each." : "Needs 3–9 bytes; with \(n) the band changes nothing.")
        case 0x29:
            let n: Int = b(1) & 0x0F
            let which: String = b(1) & 0x10 != 0 ? "B" : "A"
            return (n + 2, "Gradient palette", (1...5).contains(n) ? "Your gradient \(which) = \(n) palette colour(s): " + (0..<n).map { colourName(b(2 + $0) & 0x1F) }.joined(separator: ", ") + "." : "Needs 1–5 colours; with \(n) the band changes nothing.")
        case 0x24:
            return (1, "Reset engine", "Everything back to idle; all LEDs on colour slot 1, which is black.")
        case 0x25:
            return (1, "Freeze frame", "Reset the engine but keep what the LEDs show right now as the five slot colours.")
        case 0x26:
            return (1, "Load defaults", "Parameters back to their idle values; all LEDs on colour slot 1, which is black.")
        case 0x27:
            return (1, "Engine init", "Does nothing unless followed by 06 04 86 (full engine re-initialise).")
        case 0x2C:
            return (1, "Save frame", "Copy what the LEDs show right now into parameters 23–31 (gradient B and pattern data).")
        case 0x2D:
            return (1, "Restore frame", "Put the frame saved by 2C back as the five slot colours.")
        case 0x2A, 0x2B:
            return (2, "Tap tempo", "Count a tap; on tap \(b(1)) the time since the last one becomes the engine tick" + (op == 0x2A ? " and the clock restarts." : "."))
        case 0x2E, 0x2F:
            let d: Int = Int(Int8(bitPattern: UInt8(b(2))))
            return (3, "Add to parameter", "\(BandParams.name(b(1))) \(d < 0 ? "−" : "+") \(abs(d))" + (op == 0x2F ? ", stopping at 0 and 255." : ", wrapping round."))
        case 0x36, 0x37:
            return (rest, "Stop", "\(hexb(op)) is not an instruction: the band stops reading the program here" + (rest > 1 ? " and ignores the \(rest - 1) byte(s) after it." : "."))
        case 0x60...0x67:
            return (1, "Quick colour", "Reset the colours, then all five LEDs \(primaries[op & 7]).")
        case 0x68...0x6F:
            return (1, "Quick colour", "Reset the colours, then the top-right LED \(primaries[op & 7]); the others go dark.")
        case 0x71, 0x73, 0x75:
            let id: Int = 0x37 + (op - 0x71) / 2
            return (1, "Level full", "\(BandParams.name(id)) = full.")
        case 0x72, 0x74, 0x76:
            let id: Int = 0x37 + (op - 0x72) / 2
            return (1, "Level zero", "\(BandParams.name(id)) = 0.")
        case 0x77:
            return (1, "LED layout", "Each LED shows its own colour slot (centre 1, corners 2–5); centre and corner levels full.")
        case 0x78:
            return (1, "LED layout", "Centre shows colour slot 1, all four corners slot 2; centre and corner levels full.")
        case 0x79:
            return (1, "LED layout", "Centre off; top corners show colour slot 2, bottom corners slot 1; levels full.")
        case 0x7B:
            return (2, "Set hold", "\(BandParams.name(0x36)) = \(BandParams.valueText(0x36, b(1))).")
        case 0xC0...0xCF:
            let n: Int = op & 0x0F
            let names: String = (0...n).map { BandParams.name(b(1) + $0) }.joined(separator: ", ")
            return (n + 3, "Set by pointer", "Write \(n + 1) value(s) to the parameters that \(names) point at.")
        default:
            return nil
        }
    }

    private static func step(_ p: [UInt8], _ i: Int) -> (length: Int, title: String, detail: String) {
        let op = p[i]
        func b(_ k: Int) -> Int { i + k < p.count ? Int(p[i + k]) : 0 }
        if let known = exact(p, i) { return known }

        switch op {
        case 0x0E:
            let o = b(1); let field = o >> 5; let c = o & 0x1F
            return (2, "Solid colour", "\(colourName(c)) on \(ledsForField(field))")
        case 0x0F:
            let f = b(1) >> 5
            let n = max(1, min(f, 7))
            let count = max(1, min(f, 5))
            let cols = (0..<count).map { "\(ledLabel($0, of: count)) \(colourName(b(1 + $0) & 0x1F))" }.joined(separator: ", ")
            return (n + 1, "Per-LED colours", cols + (count == 1 || count == 3 || count == 4 ? "; the other LEDs stay off" : ""))
        case 0x13:
            return (6, "Packed RGB", "Five LEDs, a coarse red/green/blue each.")
        case 0x30:
            return (1, "Rotate", "The colours rotate around the band over time.")
        case 0x31:
            return (1, "Shuffle", "The colours shuffle between LEDs over time.")
        case 0x09:
            return (1, "Restart clock", "Restart the motion clock from zero.")
        case 0x0B:
            return (2, "Set clock", "Set the motion clock to \(b(1)).")
        case 0x0C:
            return (2, "Reset clock", "Reset the motion clock (100 ms period).")
        case 0xA0...0xAF:
            return (1, "Reset clock", "Reset the motion clock to \(Int(op) & 0x0F).")
        case 0x0D, 0x7C:
            return (1, "Random speed", "Start the motion clock at a random point/speed.")
        case 0x01, 0x36, 0x37:
            return (2, "Reseed random", "Reseed the random generator (changes random colours).")
        case 0x02:
            return (3, "Set parameter", "\(BandParams.name(b(1))) = the value of \(BandParams.driverName(b(2))).")
        case 0x06:
            return (3, "Blend parameter", "Blend parameter \(hexb(b(1))) toward \(b(2)).")
        case 0x2E, 0x2F:
            return (3, "Adjust parameter", "\(op == 0x2F ? "Clamp" : "Wrap")-adjust parameter \(hexb(b(1))) by \(Int8(bitPattern: UInt8(b(2)))).")
        case 0x0A:
            let n = min(b(2) & 0x0F, 8)
            return (n + 3, "Pick from list", "Set parameter \(hexb(b(1))) to one of \(n) values (chosen by random/sequence).")
        case 0x22:
            return (4, "Random parameter", "\(BandParams.name(b(1))) = a random value from \(b(2)) to \(b(3)).")
        case 0x23:
            return (5, "Random parameter", "Set parameter \(hexb(b(1))) to a random, quantised value.")
        case 0x10:
            return (6, "LED order", "Set which colour each LED takes (arrangement table).")
        case 0x11:
            let level: Int = (b(1) & 0x0F) <= 3 ? b(1) & 0x0F : 1
            return (2, "Temporary brightness", "LED brightness level \(level) for \(((b(1) >> 4) + 1) * 15) s (not shown in the preview).")
        case 0xB0:
            return (1, "No buzz", "Tail / no vibration.")
        case 0xB1...0xBF:
            let n: Int = Int(op) & 0x0F
            if n > 11 { return (1, "No-op", "B\(String(format: "%X", n)) is not a vibration pattern; the band ignores it.") }
            return (1, "Vibration", BandBlocks.buzzPatterns[n].name + ": " + BandBlocks.buzzPatterns[n].detail)
        case 0x12:
            let n = b(1) & 0x0F
            return (n + 2, "Gradient colours", "Define a \(n)-colour gradient to sweep across the LEDs.")
        case 0x28:
            let n = b(1)
            return (max(2, n + 2), "Gradient data", "Define a gradient (\(n) bytes) to sweep across the LEDs.")
        case 0x29:
            let n = b(1) & 0x0F
            return (n + 2, "Gradient palette", "Define a \(n)-colour palette gradient.")
        case 0x20:
            return (1, "Resume now", "Resume a paused program immediately.")
        case 0x21:
            return (1, "Cancel wait", "Cancel a pending wait.")
        case 0x24, 0x25, 0x26:
            return (1, "Reset colours", "Reset the colour state.")
        case 0x27:
            return (1, "Engine init", "Re-initialise the engine.")
        case 0x2A, 0x2B:
            return (2, "Tap tempo", "Set the speed from a tap interval.")
        case 0x2C:
            return (1, "Save colours", "Remember the current colours.")
        case 0x2D:
            return (1, "Restore colours", "Restore the remembered colours.")
        case 0x32:
            return (5, "Band match", "Only continue on a specific band (ignored by generic bands).")
        case 0x33:
            return (3, "Band match", "Only continue on a specific band (ignored by generic bands).")
        case 0x44, 0x45:
            return (2, "Wait", "Pause for \(b(1)) motion steps, then carry on.")
        case 0x46, 0x47:
            return (1, "Wait until", "Pause until a condition holds, then carry on.")
        case 0x48:
            if BandStored.ids.contains(b(1)) {
                let have: Bool = BandStored.known(b(1)) != nil
                return (2, "Call effect", "Run \(BandStored.name(b(1))), the effect stored on the band as \(hexb(b(1)))." + (have ? "" : " The app has not stored one there: the band ignores the packet unless it has."))
            }
            let knobs: [BandCallArg] = BandCall.arguments(b(1))
            let takes: String = knobs.isEmpty ? "" : " Knobs: " + knobs.map { $0.name }.joined(separator: ", ") + "."
            return (2, "Call effect", "Run built-in effect \(hexb(b(1)))" + (BandBlocks.builtIn(b(1)).map { ": " + $0.name } ?? "") + "." + takes)
        case 0x4A:
            return (3, "Call effect", "Run built-in effect \(hexb(b(1)))" + (BandBlocks.builtIn(b(1)).map { ": " + $0.name } ?? "") + ", with one argument.")
        case 0x50...0x5F:
            let n = Int(op) & 0x07
            if Int(op) & 0x08 != 0 {
                let vals = (0...n).map { hexb(b(1 + $0)) }.joined(separator: " ")
                // Followed directly by a call: say what each value becomes inside that built-in.
                let after: Int = i + n + 2
                if after + 1 < p.count, p[after] == 0x48 {
                    let id: Int = Int(p[after + 1])
                    let knobs: [BandCallArg] = BandCall.arguments(id)
                    var parts: [String] = []
                    for k in 0...n {
                        let v: Int = b(1 + k)
                        if let knob = knobs.first(where: { $0.index == k }), let first = knob.params.first {
                            parts.append(knob.name + " = " + BandParams.valueText(first, v))
                        } else {
                            parts.append("slot \(k + 1) = " + hexb(v) + " (not used)")
                        }
                    }
                    let who: String = BandBlocks.builtIn(id)?.name ?? ("built-in " + hexb(id))
                    return (n + 2, "Arguments", "For \(who): " + parts.joined(separator: "; ") + ".")
                }
                return (n + 2, "Arguments", "Hand \(n + 1) value(s) to the built-in effect called next: \(vals).")
            }
            let names = (0...n).map { BandParams.name(b(1 + $0)) }.joined(separator: ", ")
            return (n + 2, "Take arguments", "Put the handed-over value(s) into: \(names).")
        case 0x60...0x6F:
            return (1, "Quick colour", "Light one zone from the opcode's bits.")
        case 0x70, 0x00, 0x34, 0x7D, 0x7E, 0x7F:
            return (1, "No-op", "Does nothing.")
        case 0x71...0x79:
            return (1, "Preset", "Set a brightness / colour-source preset.")
        case 0x7A:
            return (2, "Set mask", "LED mask = \(BandParams.valueText(0x31, b(1))).")
        case 0x7B:
            return (2, "Set hold", "Set the arrangement hold time.")
        case 0x80...0x87:
            let four = op == 0x84
            return (four ? 4 : 3, "Condition", "Continue only if a parameter test passes.")
        case 0xC0...0xCF:
            let n = Int(op) & 0x0F
            return (n + 3, "Set parameters", "Write \(n + 1) parameter(s) indirectly.")
        case 0xD0...0xDF:
            let n = Int(op) & 0x0F
            var parts: [String] = []
            // Whole RGB triples written into the colour slots: any colour, outside the palette.
            if b(1) >= 0x55, b(1) + n + 1 <= 0x64, (b(1) - 0x55) % 3 == 0, (n + 1) % 3 == 0, i + 2 + n < p.count {
                for t in 0..<((n + 1) / 3) {
                    let slot: Int = (b(1) - 0x55) / 3 + t
                    let c = BandComposer.SlotRGB(r: b(2 + 3 * t), g: b(3 + 3 * t), b: b(4 + 3 * t))
                    parts.append("slot \(slot + 1) = #" + BandComposer.displayHex(c))
                }
                return (n + 3, "Any colour", "RGB straight into the colour slots: " + parts.joined(separator: "; ") + ".")
            }
            for k in 0...n where i + 2 + k < p.count {
                let id: Int = b(1) + k
                parts.append(BandParams.name(id) + " = " + BandParams.valueText(id, b(2 + k)))
            }
            return (n + 3, "Set parameters", parts.isEmpty ? "Write \(n + 1) engine parameter(s)." : parts.joined(separator: "; "))
        case 0xF0...0xFF:
            return (1, "Wait", "Pause for a number of motion steps.")
        default:
            return (1, "Data", "Engine operand / rarely-used instruction (0x\(hexb(Int(op)))).")
        }
    }

    /// Which LED the k-th colour of a per-LED colour step lights, when the step carries `count`
    /// colours (checked on the band firmware): the first is always the centre; with two colours the
    /// second fills all four corners; otherwise they go round the corners from top-right, clockwise.
    static func ledLabel(_ k: Int, of count: Int) -> String {
        if k == 0 { return "Centre" }
        if count == 2 { return "Corners" }
        switch k {
        case 1: return "Top-right"
        case 2: return "Bottom-right"
        case 3: return "Bottom-left"
        default: return "Top-left"
        }
    }

    /// The editable parts of the step at `i` of program `p`, `length` bytes long.
    private static func fields(_ p: [UInt8], _ i: Int, _ length: Int) -> [StepField] {
        let op: Int = Int(p[i])
        func b(_ k: Int) -> Int { i + k < p.count ? Int(p[i + k]) : 0 }
        switch op {
        case 0x0E:
            guard length >= 2 else { return [] }
            return [StepField(offset: 1, kind: .palette, label: "Colour"), StepField(offset: 1, kind: .leds, label: "Which LEDs")]
        case 0x0F:
            let count = min(length - 1, 5)
            if count <= 0 { return [] }
            return (0..<count).map { StepField(offset: 1 + $0, kind: .palette, label: ledLabel($0, of: count)) }
        case 0x12, 0x29:
            if length <= 2 { return [] }
            return (2..<length).map { StepField(offset: $0, kind: .palette, label: "Gradient colour \($0 - 1)") }
        case 0x30, 0x31:
            return [StepField(offset: 0, kind: .arrange, label: "Movement")]
        case 0xB0...0xBF:
            return [StepField(offset: 0, kind: .buzz, label: "Vibration")]
        case 0x48, 0x4A:
            var out: [StepField] = []
            if length >= 2 { out.append(StepField(offset: 1, kind: .subEffect, label: "Built-in effect")) }
            if length >= 3 { out.append(StepField(offset: 2, kind: .value, label: "Argument")) }
            return out
        case 0x58...0x5F:
            // Hand-over values: named after what the built-in called next does with each.
            var out: [StepField] = []
            let after: Int = i + length
            let knobs: [BandCallArg] = (after + 1 < p.count && p[after] == 0x48) ? BandCall.arguments(Int(p[after + 1])) : []
            if length >= 2 {
                for k in 1..<length {
                    if let knob = knobs.first(where: { $0.index == k - 1 }) {
                        out.append(StepField(offset: k, kind: .value, label: knob.name, param: knob.params.first))
                    } else {
                        out.append(StepField(offset: k, kind: .value, label: "Argument \(k)"))
                    }
                }
            }
            return out
        case 0xD0...0xDF:
            // Direct writes: value k goes to parameter (first + k).
            var out: [StepField] = []
            if length >= 3 {
                let first: Int = b(1)
                for k in 2..<length {
                    let id: Int = first + (k - 2)
                    out.append(StepField(offset: k, kind: .value, label: BandParams.name(id), param: id))
                }
            }
            return out
        case 0xC0...0xCF:
            var out: [StepField] = []
            if length >= 2 { out.append(StepField(offset: 1, kind: .value, label: "First pointer parameter")) }
            if length >= 3 { for k in 2..<length { out.append(StepField(offset: k, kind: .value, label: "Value \(k - 1)")) } }
            return out
        case 0x58...0x5F:
            if length <= 1 { return [] }
            return (1..<length).map { StepField(offset: $0, kind: .value, label: "Argument \($0)") }
        case 0x50...0x57:
            if length <= 1 { return [] }
            return (1..<length).map { StepField(offset: $0, kind: .value, label: "Argument \($0) goes to parameter") }
        case 0x02, 0x06, 0x2E, 0x2F, 0x22, 0x23, 0x0A:
            var out: [StepField] = [StepField(offset: 1, kind: .value, label: "Parameter number")]
            if length >= 3 { for k in 2..<length { out.append(StepField(offset: k, kind: .value, label: "Value \(k - 1)")) } }
            return out
        default:
            if length <= 1 { return [] }
            return (1..<length).map { StepField(offset: $0, kind: .value, label: length == 2 ? "Value" : "Value \($0)") }
        }
    }

    // MARK: - Helpers

    /// A palette index as a human name + its on-screen colour.
    private static func colourName(_ index: Int) -> String {
        switch index {
        case 0x1D: return "off"
        case 0x1E: return "the band's own colour"
        case 0x1F: return "a random colour"
        default:
            if let rgb = BandEngine.paletteIntended(index) { return "#\(rgb.hex6) (palette \(index))" }
            return "palette \(index)"
        }
    }

    private static func ledsForField(_ field: Int) -> String {
        switch field {
        case 1: return "LED 1 (top-right)"
        case 2: return "LED 2 (bottom-right)"
        case 3: return "LED 3 (bottom-left)"
        case 4: return "LED 4 (top-left)"
        case 6: return "LED 1"
        default: return "all five LEDs"
        }
    }

    private static func ms(_ v: Int) -> String {
        v % 1000 == 0 ? "\(v / 1000) s" : String(format: "%.1f s", Double(v) / 1000)
    }
    private static func byte(_ b: UInt8) -> String { String(format: "%02X", b) }
    private static func hexb(_ v: Int) -> String { String(format: "%02X", v & 0xFF) }
    private static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined() }
}
