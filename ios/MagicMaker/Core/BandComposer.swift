import Foundation

// The Lab's model of a band packet, read the way the band firmware reads it: a chain of records,
// one of which (E9) is the light effect — two timing bytes followed by a program of steps.
// Everything here is a pure function from one packet hex to another, so every screen (standard and
// VFD) edits packets the same way and can never produce a record with a wrong length byte.
//
//  - BandComposer   locate the effect, edit a step / a field, add and remove steps, and the simple
//                   "colours + motion + buzz + timing + range" view of a packet.
//  - BandCheck      what the band will do with a packet (BandEngine: the firmware's own frames).
//
// Behaviour is documented in docs/PACKET_REFERENCE.md and docs/BAND_ENGINE.md. Foundation only.

enum BandComposer {
    // MARK: - Locating the effect

    /// Where the E9 effect record sits in a packet.
    struct Located: Equatable {
        var bytes: [UInt8]      // the whole packet
        var lengthIndex: Int    // index of the E9 record's length byte
        var bodyStart: Int      // index of body[0]
        var bodyLength: Int     // bytes of body actually present
        var body: [UInt8] { Array(bytes[bodyStart..<(bodyStart + bodyLength)]) }
    }

    /// One record of the chain: type byte, length byte, value.
    struct RawRecord: Equatable {
        var type: UInt8
        var lengthByte: UInt8
        var value: [UInt8]
        var bytes: [UInt8] { [type, lengthByte] + value }
    }

    /// The records after the 83 01 company id, or nil when this is not a band packet. A record cut
    /// short by the end of the packet keeps what is there.
    static func records(_ hex: String) -> [RawRecord]? {
        let b: [UInt8] = HexUtils.hexToBytes(HexUtils.canonicalHex(hex))
        guard b.count >= 2, b[0] == 0x83, b[1] == 0x01 else { return nil }
        var out: [RawRecord] = []
        var i: Int = 2
        while i < b.count {
            if i + 1 >= b.count {
                out.append(RawRecord(type: b[i], lengthByte: 0, value: []))
                break
            }
            let n: Int = Int(b[i + 1] & 0x1F)
            let end: Int = min(b.count, i + 2 + n)
            out.append(RawRecord(type: b[i], lengthByte: b[i + 1], value: Array(b[(i + 2)..<end])))
            i = end
        }
        return out
    }

    private static func join(_ records: [RawRecord]) -> String {
        var b: [UInt8] = [0x83, 0x01]
        for r in records { b.append(contentsOf: r.bytes) }
        return HexUtils.bytesToHex(b).uppercased()
    }

    static func locate(_ hex: String) -> Located? {
        let b: [UInt8] = HexUtils.hexToBytes(HexUtils.canonicalHex(hex))
        guard b.count >= 4, b[0] == 0x83, b[1] == 0x01 else { return nil }
        var i: Int = 2
        while i + 1 < b.count {
            let n: Int = Int(b[i + 1] & 0x1F)
            if b[i] == 0xE9 {
                let start: Int = i + 2
                return Located(bytes: b, lengthIndex: i + 1, bodyStart: start, bodyLength: max(0, min(n, b.count - start)))
            }
            i += 2 + n
        }
        return nil
    }

    /// The effect's header and program as explained steps ([] when the packet has no effect).
    static func steps(_ hex: String) -> [ProgramStep] {
        guard let loc = locate(hex) else { return [] }
        return BandProgramDecoder.explain(body: loc.body)
    }

    // MARK: - Byte-level edits (always keep the record length right)

    /// The longest effect body one record can carry (5-bit length).
    static let maxBody: Int = 31

    /// The packet with body bytes `range` replaced by `new`; nil when the body would not fit.
    static func replacingBody(_ hex: String, _ range: Range<Int>, with new: [UInt8]) -> String? {
        guard let loc = locate(hex) else { return nil }
        guard range.lowerBound >= 0, range.upperBound <= loc.bodyLength, range.lowerBound <= range.upperBound else { return nil }
        var body: [UInt8] = loc.body
        body.replaceSubrange(range, with: new)
        if body.count > maxBody { return nil }
        var out: [UInt8] = Array(loc.bytes[0..<loc.bodyStart])
        out[loc.lengthIndex] = (loc.bytes[loc.lengthIndex] & 0xE0) | UInt8(body.count)
        out.append(contentsOf: body)
        out.append(contentsOf: loc.bytes[(loc.bodyStart + loc.bodyLength)...])
        return HexUtils.bytesToHex(out).uppercased()
    }

    static func replacingStep(_ hex: String, _ step: ProgramStep, with new: [UInt8]) -> String? {
        return replacingBody(hex, step.start..<(step.start + step.length), with: new)
    }

    /// Remove one program step (the two timing bytes cannot be removed).
    static func removingStep(_ hex: String, _ step: ProgramStep) -> String? {
        if step.start < 2 || step.length == 0 { return nil }
        return replacingBody(hex, step.start..<(step.start + step.length), with: [])
    }

    /// Insert `bytes` as a new step in front of body offset `at` (2 = first program step).
    static func insertingStep(_ hex: String, _ bytes: [UInt8], at: Int) -> String? {
        if at < 2 { return nil }
        return replacingBody(hex, at..<at, with: bytes)
    }

    /// Insert a step where it belongs when the person just says "add this": before the trailing
    /// vibration byte when there is one, else at the end.
    static func appendingStep(_ hex: String, _ bytes: [UInt8]) -> String? {
        let all: [ProgramStep] = steps(hex)
        guard let loc = locate(hex), loc.bodyLength >= 2 else { return nil }
        if let last = all.last, last.start >= 2, isBuzz(last) {
            return insertingStep(hex, bytes, at: last.start)
        }
        return insertingStep(hex, bytes, at: loc.bodyLength)
    }

    // MARK: - Field values

    /// The current value of one field of a step (as the field's own number: palette index, buzz
    /// pattern, a 0...3 table index, …).
    static func value(_ hex: String, _ step: ProgramStep, _ field: StepField) -> Int? {
        guard let loc = locate(hex) else { return nil }
        let at: Int = step.start + field.offset
        guard at >= 0, at < loc.bodyLength else { return nil }
        let v: Int = Int(loc.bytes[loc.bodyStart + at])
        switch field.kind {
        case .startDelay: return v & 0x3F
        case .hold: return v >> 6
        case .speed: return v >> 6
        case .fade: return (v >> 4) & 0x03
        case .repeats: return v & 0x0F
        case .palette: return v & 0x1F
        case .leds: return v >> 5
        case .buzz: return v & 0x0F
        case .arrange, .subEffect, .value: return v
        }
    }

    /// The packet with one field of a step set to `value` (same meaning as `value(_:_:_:)`).
    static func setting(_ hex: String, _ step: ProgramStep, _ field: StepField, to value: Int) -> String? {
        guard let loc = locate(hex) else { return nil }
        let at: Int = step.start + field.offset
        guard at >= 0, at < loc.bodyLength else { return nil }
        let old: Int = Int(loc.bytes[loc.bodyStart + at])
        var new: Int
        switch field.kind {
        case .startDelay: new = (old & 0xC0) | (value & 0x3F)
        case .hold: new = (old & 0x3F) | ((value & 0x03) << 6)
        case .speed: new = (old & 0x3F) | ((value & 0x03) << 6)
        case .fade: new = (old & 0xCF) | ((value & 0x03) << 4)
        case .repeats: new = (old & 0xF0) | (value & 0x0F)
        case .palette: new = (old & 0xE0) | (value & 0x1F)
        case .leds: new = (old & 0x1F) | ((value & 0x07) << 5)
        case .buzz: new = 0xB0 | (value & 0x0F)
        case .arrange, .subEffect, .value: new = value & 0xFF
        }
        // A timing byte of exactly 00 means "defaults" to the band; keep an explicit choice explicit.
        if step.start == 1 && new == 0 && (field.kind == .speed || field.kind == .fade || field.kind == .repeats) { new = 0x01 }
        return replacingBody(hex, at..<(at + 1), with: [UInt8(new & 0xFF)])
    }

    /// The choices a field offers, as (value, label). Empty for `.value` (any byte 00...FF).
    static func options(_ field: StepField) -> [(value: Int, label: String)] {
        switch field.kind {
        case .startDelay:
            return [0, 5, 10, 25, 50, 63].map { ($0, $0 == 0 ? "Starts at once" : "After \(BandComposer.seconds($0 * 20))") }
        case .hold:
            return [(0, "No hold"), (1, "Hold 0.5 s"), (2, "Hold 1 s"), (3, "Hold 2 s")]
        case .speed:
            return [(0, "Fast · 50 ms a frame (1.5 s a pass)"), (1, "Medium · 100 ms (3 s a pass)"),
                    (2, "Slow · 250 ms (7.5 s a pass)"), (3, "Very slow · 500 ms (15 s a pass)")]
        case .fade:
            return [(0, "No fade"), (1, "0.5 s fade"), (2, "1 s fade"), (3, "2 s fade")]
        case .repeats:
            return (1...15).map { ($0, $0 == 1 ? "Plays once" : "Plays \($0) times") }
        case .palette:
            return (0...0x1F).map { ($0, BandBlocks.colourLabel($0)) }
        case .leds:
            return BandBlocks.solidTargets.map { ($0.field, $0.label) }
        case .buzz:
            return BandBlocks.buzzOptions
        case .arrange:
            return [(0x30, "Rotate · colours circle the band"), (0x31, "Shuffle · colours swap places")]
        case .subEffect:
            return BandBlocks.builtIns.map { (value: $0.id, label: $0.label) }
        case .value:
            if let id = field.param { return BandParams.options(id) }
            return []
        }
    }

    static func seconds(_ ms: Int) -> String {
        if ms % 1000 == 0 { return "\(ms / 1000) s" }
        return String(format: "%.1f s", Double(ms) / 1000.0)
    }

    // MARK: - The simple view: colours + motion + buzz

    enum Layout: String, CaseIterable {
        case all          // one colour on every LED            0E E0|c
        case centreRing   // centre + the four corners          0F 4c 4c
        case five         // five separate LEDs                 0F Ac Ac Ac Ac Ac
        case none         // the effect brings its own colours (no colour step)

        var label: String {
            switch self {
            case .all: return "One colour"
            case .centreRing: return "Centre + corners"
            case .five: return "Five LEDs"
            case .none: return "Effect's own colours"
            }
        }
        var colourCount: Int {
            switch self {
            case .all: return 1
            case .centreRing: return 2
            case .five: return 5
            case .none: return 0
            }
        }
        /// What each colour of this layout lights.
        func slotLabel(_ k: Int) -> String {
            switch self {
            case .all: return "All LEDs"
            case .centreRing, .five: return BandProgramDecoder.ledLabel(k, of: colourCount)
            case .none: return ""
            }
        }
    }

    static func isColourStep(_ s: ProgramStep) -> Bool { return s.title == "Solid colour" || s.title == "Per-LED colours" }
    static func isBuzz(_ s: ProgramStep) -> Bool { return s.title == "Vibration" || s.title == "No buzz" }

    /// The bytes of a colour step for a layout. Missing colours repeat the last one given.
    static func colourStep(_ layout: Layout, _ colours: [Int]) -> [UInt8] {
        func c(_ k: Int) -> Int { return (k < colours.count ? colours[k] : (colours.last ?? 0x1B)) & 0x1F }
        switch layout {
        case .all: return [0x0E, UInt8(0xE0 | c(0))]
        case .centreRing: return [0x0F, UInt8(0x40 | c(0)), UInt8(0x40 | c(1))]
        case .five: return [0x0F] + (0..<5).map { UInt8(0xA0 | c($0)) }
        case .none: return []
        }
    }

    /// The leading colour step of the program, if it starts with one: its layout (nil when it is a
    /// colour step of another shape, e.g. three colours or one single LED) and palette colours.
    static func colours(_ hex: String) -> (step: ProgramStep, layout: Layout?, colours: [Int])? {
        guard let loc = locate(hex) else { return nil }
        let all: [ProgramStep] = steps(hex)
        guard all.count > 2, isColourStep(all[2]) else { return nil }
        let s: ProgramStep = all[2]
        let body: [UInt8] = loc.body
        var list: [Int] = []
        for f in s.fields where f.kind == .palette {
            let i: Int = s.start + f.offset
            if i < body.count { list.append(Int(body[i]) & 0x1F) }
        }
        var layout: Layout? = nil
        if s.title == "Solid colour" {
            if s.start + 1 < body.count {
                let field: Int = Int(body[s.start + 1]) >> 5
                if field == 0 || field == 5 || field == 7 { layout = .all }
            }
        } else if list.count == 2 {
            layout = .centreRing
        } else if list.count == 5 {
            layout = .five
        }
        return (s, layout, list)
    }

    /// Give the effect this colour layout: replaces the leading colour step, or adds one in front.
    /// `.none` removes it.
    static func settingColours(_ hex: String, _ layout: Layout, _ colours: [Int]) -> String? {
        let new: [UInt8] = colourStep(layout, colours)
        if let cur = BandComposer.colours(hex) {
            // Any-colour overrides of LEDs the new layout no longer has go with them.
            var base: String = hex
            for slot in customColours(hex).keys where slot >= max(1, layout.colourCount) || layout == .none {
                base = settingCustomColour(base, slot, nil) ?? base
            }
            guard let again = BandComposer.colours(base) else { return nil }
            _ = cur
            return replacingStep(base, again.step, with: new)
        }
        if new.isEmpty { return HexUtils.canonicalHex(hex) }
        return insertingStep(hex, new, at: 2)
    }

    // MARK: - Any colour (RGB written straight into a colour slot)

    /// A colour slot's value as the engine stores it: red, green, blue, each 0...127.
    struct SlotRGB: Equatable {
        var r: Int
        var g: Int
        var b: Int
        var bytes: [UInt8] { return [UInt8(max(0, min(127, r))), UInt8(max(0, min(127, g))), UInt8(max(0, min(127, b)))] }
    }

    /// The slot value that looks like display colour `rrggbb` on the band (the inverse of
    /// `BandRGB.display`), or nil when the text is not six hex digits.
    static func slotRGB(displayHex text: String) -> SlotRGB? {
        let digits: String = text.uppercased().filter { "0123456789ABCDEF".contains($0) }
        guard digits.count == 6, let v = Int(digits, radix: 16) else { return nil }
        let r: Double = Double((v >> 16) & 0xFF) / 255.0, g: Double = Double((v >> 8) & 0xFF) / 255.0, b: Double = Double(v & 0xFF) / 255.0
        let level: Double = max(r, max(g, b))
        if level <= 0 { return SlotRGB(r: 0, g: 0, b: 0) }
        let m: Double = 255.0 * pow(level, 2.2)
        func ch(_ c: Double) -> Int { return max(0, min(127, Int((m * pow(c / level, 1.0 / 1.15) / 2.0).rounded()))) }
        var out: SlotRGB = SlotRGB(r: ch(r), g: ch(g), b: ch(b))
        // Never round a visible colour down to dark.
        if out.r == 0 && out.g == 0 && out.b == 0 {
            if r >= g && r >= b { out.r = 1 } else if g >= b { out.g = 1 } else { out.b = 1 }
        }
        return out
    }

    /// What the band's LED shows for a slot value (the engine's own output for it).
    static func led(_ c: SlotRGB) -> BandRGB {
        let key: Int = (c.r & 0x7F) << 14 | (c.g & 0x7F) << 7 | (c.b & 0x7F)
        ledLock.lock()
        if let hit = ledCache[key] { ledLock.unlock(); return hit }
        ledLock.unlock()
        let body: [UInt8] = [0x00, 0x25, 0xD2, 0x55] + c.bytes
        var out: BandRGB = BandRGB.off
        if let f = BandEngine.render(body: body)?.main.first, let first = f.leds.first { out = first }
        ledLock.lock()
        if ledCache.count > 4096 { ledCache.removeAll() }
        ledCache[key] = out
        ledLock.unlock()
        return out
    }
    private static let ledLock: NSLock = NSLock()
    private static var ledCache: [Int: BandRGB] = [:]

    /// The display colour of a slot value as "RRGGBB".
    static func displayHex(_ c: SlotRGB) -> String {
        let d = led(c).display
        func h(_ v: Double) -> String { return String(format: "%02X", max(0, min(255, Int((v * 255.0).rounded())))) }
        return h(d.r) + h(d.g) + h(d.b)
    }

    /// The colour slot that colour `k` of the leading colour step fills.
    static func slotOfColour(_ hex: String, _ k: Int) -> Int? {
        guard let cur = colours(hex), let loc = locate(hex), k >= 0, k < cur.colours.count else { return nil }
        if cur.step.title == "Solid colour" {
            let f: Int = Int(loc.body[cur.step.start + 1]) >> 5
            return f == 7 ? 0 : f % 5
        }
        return k
    }

    /// The any-colour block: the direct slot writes that sit right after the colour step.
    private static func customBlock(_ hex: String) -> (range: Range<Int>, values: [Int: SlotRGB])? {
        guard let loc = locate(hex) else { return nil }
        let all: [ProgramStep] = steps(hex)
        guard all.count > 2, isColourStep(all[2]) else { return nil }
        let body: [UInt8] = loc.body
        let from: Int = all[2].start + all[2].length
        var to: Int = from
        var values: [Int: SlotRGB] = [:]
        for s in all.dropFirst(3) {
            if s.start != to || s.length < 5 { break }
            let op: Int = Int(body[s.start]), first: Int = Int(body[s.start + 1])
            let n: Int = s.length - 2
            if op & 0xF0 != 0xD0 || (op & 0x0F) + 1 != n || n % 3 != 0 { break }
            if first < 0x55 || first + n > 0x64 || (first - 0x55) % 3 != 0 { break }
            for t in 0..<(n / 3) {
                let at: Int = s.start + 2 + 3 * t
                values[(first - 0x55) / 3 + t] = SlotRGB(r: Int(body[at]), g: Int(body[at + 1]), b: Int(body[at + 2]))
            }
            to = s.start + s.length
        }
        return (from..<to, values)
    }

    /// Slots given any-colour values: slot (0...4) to its RGB.
    static func customColours(_ hex: String) -> [Int: SlotRGB] {
        return customBlock(hex)?.values ?? [:]
    }

    /// The packet with colour slot `slot` set to any RGB (nil: back to its palette colour). The
    /// program must start with a colour step; the RGB is written right after it. nil when it does
    /// not fit.
    static func settingCustomColour(_ hex: String, _ slot: Int, _ colour: SlotRGB?) -> String? {
        guard slot >= 0, slot < 5, let block = customBlock(hex) else { return nil }
        var values: [Int: SlotRGB] = block.values
        values[slot] = colour
        var bytes: [UInt8] = []
        var k: Int = 0
        while k < 5 {
            if values[k] == nil { k += 1; continue }
            var run: [UInt8] = []
            let first: Int = k
            while k < 5, let v = values[k] { run += v.bytes; k += 1 }
            bytes += [UInt8(0xD0 | (run.count - 1)), UInt8(0x55 + 3 * first)] + run
        }
        return replacingBody(hex, block.range, with: bytes)
    }

    /// The five colour slots as the program leaves them (each one colour: red, green, blue).
    static func slots(_ hex: String) -> [SlotRGB] {
        guard let loc = locate(hex), let p = BandEngine.parameters(body: loc.body), p.count > 0x63 else { return [] }
        return (0..<5).map { SlotRGB(r: p[0x55 + 3 * $0] & 0x7F, g: p[0x56 + 3 * $0] & 0x7F, b: p[0x57 + 3 * $0] & 0x7F) }
    }

    /// The slot value palette colour `index` stands for.
    static func paletteSlot(_ index: Int) -> SlotRGB? {
        guard let p = BandEngine.parameters(body: [0x00, 0x25, 0x0E, UInt8(0xE0 | (index & 0x1F))]), p.count > 0x57 else { return nil }
        return SlotRGB(r: p[0x55] & 0x7F, g: p[0x56] & 0x7F, b: p[0x57] & 0x7F)
    }

    /// Give colour slot `slot` this colour, whatever the program looks like: as an any-colour value
    /// behind a leading colour step that fills the slot, otherwise as one write at the end of the
    /// program (an earlier such write of the same slot is replaced). nil when it does not fit.
    static func settingSlot(_ hex: String, _ slot: Int, _ colour: SlotRGB) -> String? {
        guard slot >= 0, slot < 5 else { return nil }
        if let cur = colours(hex) {
            for k in 0..<cur.colours.count where slotOfColour(hex, k) == slot {
                if let out = settingCustomColour(hex, slot, colour), slots(out).count == 5, slots(out)[slot] == colour { return out }
            }
        }
        let step: [UInt8] = [0xD2, UInt8(0x55 + 3 * slot)] + colour.bytes
        if let loc = locate(hex) {
            for s in steps(hex).reversed() where s.start >= 2 && s.length == 5 {
                if loc.body[s.start] == 0xD2 && loc.body[s.start + 1] == step[1] {
                    if let out = replacingStep(hex, s, with: step), slots(out).count == 5, slots(out)[slot] == colour { return out }
                }
            }
        }
        return appendingStep(hex, step)
    }

    /// What moves the colours: the steps between the colour step and the trailing buzz.
    enum Motion: Equatable {
        case still
        case rotate
        case shuffle
        case builtIn(Int)
        case custom([UInt8])

        var bytes: [UInt8] {
            switch self {
            case .still: return []
            case .rotate: return [0x30]
            case .shuffle: return [0x31]
            case .builtIn(let id): return [0x48, UInt8(id & 0xFF)]
            case .custom(let b): return b
            }
        }
    }

    private static func motionRange(_ hex: String) -> Range<Int>? {
        guard let loc = locate(hex), loc.bodyLength >= 2 else { return nil }
        let all: [ProgramStep] = steps(hex)
        var from: Int = 2
        if all.count > 2, isColourStep(all[2]) { from = customBlock(hex)?.range.upperBound ?? (all[2].start + all[2].length) }
        var to: Int = loc.bodyLength
        if let last = all.last, last.start >= from, isBuzz(last) { to = last.start }
        return from..<max(from, to)
    }

    static func motion(_ hex: String) -> Motion {
        guard let loc = locate(hex), let r = motionRange(hex) else { return .still }
        let b: [UInt8] = Array(loc.body[r])
        if b.isEmpty { return .still }
        if b == [0x30] { return .rotate }
        if b == [0x31] { return .shuffle }
        if b.count == 2 && b[0] == 0x48 { return .builtIn(Int(b[1])) }
        return .custom(b)
    }

    static func settingMotion(_ hex: String, _ motion: Motion) -> String? {
        guard let r = motionRange(hex) else { return nil }
        return replacingBody(hex, r, with: motion.bytes)
    }

    /// The trailing vibration pattern (0 = none, also when the program has no vibration byte).
    static func buzz(_ hex: String) -> Int {
        guard let loc = locate(hex), let last = steps(hex).last, last.start >= 2, isBuzz(last), last.length == 1 else { return 0 }
        return Int(loc.body[last.start]) & 0x0F
    }

    static func settingBuzz(_ hex: String, _ pattern: Int) -> String? {
        guard let loc = locate(hex), loc.bodyLength >= 2 else { return nil }
        let byte: UInt8 = UInt8(0xB0 | (pattern & 0x0F))
        if let last = steps(hex).last, last.start >= 2, isBuzz(last), last.length == 1 {
            return replacingStep(hex, last, with: [byte])
        }
        return insertingStep(hex, [byte], at: loc.bodyLength)
    }

    // MARK: - Your gradients (opcode 29) and what a gradient selector shows

    /// The last top-level `29` step that sets your gradient `which` (0 = A, 1 = B) with a usable
    /// count, and that count.
    private static func gradientStep(_ hex: String, _ which: Int) -> (step: ProgramStep, count: Int)? {
        guard let loc = locate(hex) else { return nil }
        let body: [UInt8] = loc.body
        for s in steps(hex).reversed() where s.start >= 2 && s.length >= 3 {
            if body[s.start] != 0x29 { continue }
            let ctl: Int = Int(body[s.start + 1])
            let n: Int = ctl & 0x0F
            if (ctl & 0x10 != 0) == (which == 1) && n >= 1 && n <= 5 && s.length == n + 2 { return (s, n) }
        }
        return nil
    }

    /// Your gradient `which` (0 = A, 1 = B) as the program leaves it: its palette entries, as many
    /// as it has colours (five when the program never sets it; an entry of 1D is "off"). [] when
    /// the band ignores the packet.
    static func gradient(_ hex: String, _ which: Int) -> [Int] {
        guard which == 0 || which == 1, let loc = locate(hex), let p = BandEngine.parameters(body: loc.body) else { return [] }
        let first: Int = which == 0 ? 0x1A : 0x1F
        guard p.count >= first + 5 else { return [] }
        let count: Int = gradientStep(hex, which)?.count ?? 5
        return (0..<count).map { p[first + $0] }
    }

    /// The packet with your gradient `which` set to these palette entries (one to five, each
    /// 00...1D): the `29` step that sets it is rewritten, or one is added after the colours. nil
    /// when it does not fit or the engine would not read it back.
    static func settingGradient(_ hex: String, _ which: Int, _ colours: [Int]) -> String? {
        guard which == 0 || which == 1, colours.count >= 1, colours.count <= 5,
              colours.allSatisfy({ $0 >= 0 && $0 <= 0x1D }) else { return nil }
        let step: [UInt8] = [0x29, UInt8((which << 4) | colours.count)] + colours.map { UInt8($0) }
        var candidates: [String?] = []
        if let old = gradientStep(hex, which) {
            candidates.append(replacingStep(hex, old.step, with: step))
        } else {
            if let r = motionRange(hex) { candidates.append(insertingStep(hex, step, at: r.lowerBound)) }
            candidates.append(appendingStep(hex, step))
        }
        for made in candidates {
            if let out = made, gradient(out, which) == colours { return out }
        }
        return nil
    }

    /// The RGB gradient (selector 7F) as the program leaves it: one to three colours, each
    /// [red, green, blue] 0...255. It shares its bytes with your gradient B.
    static func rgbGradient(_ hex: String) -> [[Int]] {
        guard let loc = locate(hex), let p = BandEngine.parameters(body: loc.body), p.count >= 0x1F + 9 else { return [] }
        let body: [UInt8] = loc.body
        var count: Int = 3
        for s in steps(hex).reversed() where s.start >= 2 && s.length >= 3 {
            let op: Int = Int(body[s.start]), n: Int = Int(body[s.start + 1]) & 0x0F
            if op == 0x28 && n >= 3 && n <= 9 { count = n / 3; break }
            if op == 0x12 && n >= 1 && n <= 3 { count = n; break }
        }
        var out: [[Int]] = []
        for k in 0..<count {
            let at: Int = 0x1F + 3 * k
            out.append([p[at], p[at + 1], p[at + 2]])
        }
        return out
    }

    /// The palette entries a gradient selector value stands for in this packet: a built-in
    /// gradient (80 | k), the whole palette (below 80), your gradient A (FF) or B (FE). nil for the
    /// RGB gradient (7F), which is not made of palette entries — see `rgbGradient`.
    static func gradientColours(_ hex: String, selector: Int) -> [Int]? {
        switch selector & 0xFF {
        case 0x7F: return nil
        case 0xFF: return gradient(hex, 0)
        case 0xFE: return gradient(hex, 1)
        default:
            if selector & 0x80 != 0 {
                let k: Int = selector & 0x7F
                return BandEngine.builtInGradient(k < BandEngine.builtInGradientCount ? k : 0) ?? []
            }
            return Array(0..<30)
        }
    }

    // MARK: - Timing

    struct Timing: Equatable {
        var startDelay: Int   // 0...63, x 20 ms
        var hold: Int         // 0...3
        var speed: Int        // 0...3
        var fade: Int         // 0...3
        var repeats: Int      // 1...15

        static let stepMs: [Int] = [50, 100, 250, 500]
        static let holdMs: [Int] = [0, 500, 1000, 2000]

        var frameMs: Int { return Timing.stepMs[speed & 3] }
        var passMs: Int { return frameMs * 30 }
        var fadeMs: Int { return Timing.holdMs[fade & 3] }
        var totalMs: Int { return startDelay * 20 + passMs * max(1, repeats) + fadeMs }

        var bytes: [UInt8] {
            let b0: Int = ((hold & 3) << 6) | (startDelay & 0x3F)
            var b1: Int = ((speed & 3) << 6) | ((fade & 3) << 4) | (max(1, min(15, repeats)))
            if b1 == 0 { b1 = 1 }
            return [UInt8(b0), UInt8(b1)]
        }

        /// "plays 21 s" in words.
        var summary: String {
            return "\(BandComposer.seconds(passMs * max(1, repeats))) of light"
                + (fadeMs > 0 ? " + \(BandComposer.seconds(fadeMs)) fade" : "")
                + (startDelay > 0 ? ", starting after \(BandComposer.seconds(startDelay * 20))" : "")
        }
    }

    static func timing(_ hex: String) -> Timing? {
        guard let loc = locate(hex), loc.bodyLength >= 2 else { return nil }
        let b0: Int = Int(loc.body[0])
        let b1: Int = Int(loc.body[1])
        if b1 == 0 {   // the band's defaults: 100 ms frames, once, no fade
            return Timing(startDelay: b0 & 0x3F, hold: b0 >> 6, speed: 1, fade: 0, repeats: 1)
        }
        return Timing(startDelay: b0 & 0x3F, hold: b0 >> 6, speed: b1 >> 6, fade: (b1 >> 4) & 3, repeats: max(1, b1 & 0x0F))
    }

    static func settingTiming(_ hex: String, _ t: Timing) -> String? {
        guard let loc = locate(hex), loc.bodyLength >= 2 else { return nil }
        return replacingBody(hex, 0..<2, with: t.bytes)
    }

    // MARK: - Range (the CC record) and channel

    enum Reach: String, CaseIterable {
        case everyone   // CC 04 00 01 00 80: every band in Bluetooth range
        case close      // CC 03 00 01 00: only a band held right at the transmitter
        case plain      // no CC record: the band's own default range

        var label: String {
            switch self {
            case .everyone: return "Every band in range"
            case .close: return "Only a band held close"
            case .plain: return "No wake record"
            }
        }
        var bytes: [UInt8] {
            switch self {
            case .everyone: return [0xCC, 0x04, 0x00, 0x01, 0x00, 0x80]
            case .close: return [0xCC, 0x03, 0x00, 0x01, 0x00]
            case .plain: return []
            }
        }
    }

    static func reach(_ hex: String) -> Reach {
        guard let recs = records(hex) else { return .plain }
        for r in recs {
            if r.type == 0xE9 { break }
            if r.type == 0xCC {
                return (rangeDbm(hex) ?? -90) <= -90 ? .everyone : .close
            }
        }
        return .plain
    }

    static func settingReach(_ hex: String, _ reach: Reach) -> String? {
        guard var recs = records(hex) else { return nil }
        let effectAt: Int = recs.firstIndex(where: { $0.type == 0xE9 }) ?? recs.count
        var kept: [RawRecord] = []
        for (i, r) in recs.enumerated() where !(r.type == 0xCC && i < effectAt) { kept.append(r) }
        recs = kept
        let b: [UInt8] = reach.bytes
        if !b.isEmpty { recs.insert(RawRecord(type: b[0], lengthByte: b[1], value: Array(b[2...])), at: 0) }
        return join(recs)
    }

    // MARK: - The wake record in full (checked on the band firmware)

    /// The fields of the CC wake record in front of the effect. The record lights nothing: it sets
    /// how strong the signal must be for the effects that follow, and how long the band stays
    /// engaged afterwards.
    enum WakeField: String, CaseIterable {
        case hold       // value 0 low 3 bits (bit 3 forces 30 min)
        case duration   // value 0 high nibble
        case repeatGap  // value 1 high nibble
        case wakeChannel // value 1 low nibble

        var label: String {
            switch self {
            case .hold: return "Stays engaged"
            case .duration: return "Wake length"
            case .repeatGap: return "Repeat gap"
            case .wakeChannel: return "Wake channel"
            }
        }

        var options: [(value: Int, label: String)] {
            switch self {
            case .hold:
                return [(1, "30 s"), (2, "1 min"), (3, "5 min"), (4, "10 min"), (5, "15 min"), (6, "20 min"), (0, "30 min")]
            case .duration:
                return [(1, "80 ms"), (2, "160 ms"), (5, "320 ms"), (6, "800 ms"), (0, "1.6 s"), (4, "8 s")]
            case .repeatGap:
                return [(0, "None"), (1, "5 min"), (2, "10 min"), (3, "15 min"), (4, "30 min")]
            case .wakeChannel:
                return [(0, "0"), (1, "1"), (2, "2")]
            }
        }
    }

    /// Signal strengths offered for RANGE, strongest requirement last. −90 accepts every band.
    static let rangeOptions: [(dbm: Int, label: String)] = [
        (-90, "Every band in range"), (-80, "Most of a room (−80 dBm)"), (-70, "A few metres (−70 dBm)"),
        (-60, "About a metre (−60 dBm)"), (-50, "Arm's length (−50 dBm)"), (-40, "A hand away (−40 dBm)"),
        (-30, "Almost touching (−30 dBm)"), (-20, "Touching (−20 dBm)"),
    ]

    private static func wakeIndex(_ recs: [RawRecord]) -> Int? {
        for (i, r) in recs.enumerated() {
            if r.type == 0xE9 { return nil }
            if r.type == 0xCC { return i }
        }
        return nil
    }

    /// The weakest signal (dBm) at which a band still plays the effect, or nil when the packet has
    /// no wake record (the band then uses its own setting, normally −90: every band). A 3-byte
    /// wake record has no strength byte, so the band reads the next record's type byte instead
    /// (E1 → −31, E9 → −23): that is why scanned park packets only work up close.
    static func rangeDbm(_ hex: String) -> Int? {
        guard let recs = records(hex), let i = wakeIndex(recs) else { return nil }
        let r: RawRecord = recs[i]
        var byte: Int = 0
        if r.value.count >= 4 {
            byte = Int(r.value[3])
        } else if i + 1 < recs.count {
            byte = Int(recs[i + 1].type)
        }
        let signed: Int = byte >= 0x80 ? byte - 256 : byte
        return (signed >= -89 && signed <= -11) ? signed : -90
    }

    /// Set the signal strength the effect needs (−90 … −11 dBm), adding a wake record when there
    /// is none; nil removes the wake record. The record's other fields are kept.
    static func settingRange(_ hex: String, _ dbm: Int?) -> String? {
        guard var recs = records(hex) else { return nil }
        guard let level = dbm else { return settingReach(hex, .plain) }
        let byte: UInt8 = (level <= -90 || level > -11) ? 0x80 : UInt8(truncatingIfNeeded: level)
        if let i = wakeIndex(recs) {
            var v: [UInt8] = Array(recs[i].value.prefix(3))
            while v.count < 3 { v.append(v.count == 1 ? 0x01 : 0x00) }
            v.append(byte)
            recs[i] = RawRecord(type: 0xCC, lengthByte: 0x04, value: v)
        } else {
            recs.insert(RawRecord(type: 0xCC, lengthByte: 0x04, value: [0x00, 0x01, 0x00, byte]), at: 0)
        }
        return join(recs)
    }

    static func wakeValue(_ hex: String, _ field: WakeField) -> Int? {
        guard let recs = records(hex), let i = wakeIndex(recs), recs[i].value.count >= 2 else { return nil }
        let v0: Int = Int(recs[i].value[0])
        let v1: Int = Int(recs[i].value[1])
        switch field {
        case .hold: return v0 & 0x08 != 0 ? 0 : v0 & 0x07
        case .duration: return v0 >> 4
        case .repeatGap: return v1 >> 4
        case .wakeChannel: return v1 & 0x0F
        }
    }

    static func settingWake(_ hex: String, _ field: WakeField, _ value: Int) -> String? {
        guard var recs = records(hex), let i = wakeIndex(recs), recs[i].value.count >= 2 else { return nil }
        var v: [UInt8] = recs[i].value
        switch field {
        case .hold: v[0] = (v[0] & 0xF0) | UInt8(value & 0x07)
        case .duration: v[0] = (v[0] & 0x0F) | UInt8((value & 0x0F) << 4)
        case .repeatGap: v[1] = (v[1] & 0x0F) | UInt8((value & 0x0F) << 4)
        case .wakeChannel: v[1] = (v[1] & 0xF0) | UInt8(value & 0x0F)
        }
        recs[i] = RawRecord(type: 0xCC, lengthByte: recs[i].lengthByte, value: v)
        return join(recs)
    }

    /// The repeat guard in front of the effect: 0 none, 1...3 = E1/E2/E3, 4 = E0. Bands that just
    /// took a packet with a marker ignore every packet with the SAME marker for 5 s; a different
    /// marker (or none) plays at once.
    /// (Older name: the channel marker.)
    static func channel(_ hex: String) -> Int {
        guard let recs = records(hex) else { return 0 }
        for r in recs {
            if r.type == 0xE9 { break }
            if r.type >= 0xE1 && r.type <= 0xE3 && r.value.isEmpty { return Int(r.type) - 0xE0 }
            if r.type == 0xE0 && r.value.isEmpty { return 4 }
        }
        return 0
    }

    static func settingChannel(_ hex: String, _ channel: Int) -> String? {
        guard var recs = records(hex) else { return nil }
        let effectAt: Int = recs.firstIndex(where: { $0.type == 0xE9 }) ?? recs.count
        var kept: [RawRecord] = []
        for (i, r) in recs.enumerated() where !(r.type >= 0xE0 && r.type <= 0xE3 && r.value.isEmpty && i < effectAt) { kept.append(r) }
        recs = kept
        if channel >= 1 && channel <= 4 {
            let at: Int = recs.firstIndex(where: { $0.type == 0xE9 }) ?? recs.count
            recs.insert(RawRecord(type: UInt8(0xE0 + (channel & 3)), lengthByte: 0, value: []), at: at)
        }
        return join(recs)
    }

    // MARK: - Building from nothing

    /// A complete packet from the simple choices. Always a packet the band plays (checked for every
    /// layout x motion on the band firmware; see BandBlocks).
    static func compose(layout: Layout, colours: [Int], motion: Motion, buzz: Int, timing: Timing,
                        reach: Reach, channel: Int) -> String {
        var body: [UInt8] = timing.bytes
        body.append(contentsOf: colourStep(layout, colours))
        body.append(contentsOf: motion.bytes)
        body.append(UInt8(0xB0 | (buzz & 0x0F)))
        var b: [UInt8] = [0x83, 0x01]
        b.append(contentsOf: reach.bytes)
        if channel >= 1 && channel <= 3 { b.append(contentsOf: [UInt8(0xE0 + channel), 0x00]) }
        b.append(contentsOf: [0xE9, UInt8(min(body.count, maxBody))])
        b.append(contentsOf: body.prefix(maxBody))
        return HexUtils.bytesToHex(b).uppercased()
    }
}

// MARK: - What the band will do

/// The verdict on a packet, from the same engine that draws the preview (the band firmware's own
/// frames): will the band play it, and what will be seen.
struct BandCheck: Equatable {
    enum Level: String { case ok, warn, bad }

    var level: Level
    /// One short line: "BAND PLAYS THIS · 21 s · MOVES" / "BAND IGNORES THIS: …".
    var headline: String
    /// Extra facts and cautions, each one line.
    var notes: [String]
    var plays: Bool
    var lit: Bool
    var moves: Bool
    var buzzes: Bool
    var durationMs: Int

    static func check(_ hexRaw: String, wakeAll: Bool = true) -> BandCheck {
        let hex: String = HexUtils.canonicalHex(hexRaw)
        func bad(_ line: String, _ notes: [String] = []) -> BandCheck {
            return BandCheck(level: .bad, headline: line, notes: notes, plays: false, lit: false, moves: false, buzzes: false, durationMs: 0)
        }
        if hex.isEmpty { return bad("Nothing to send yet") }
        guard let recs = BandComposer.records(hex) else {
            return bad("Not a band packet", ["A band only reads packets that start 83 01."])
        }
        var notes: [String] = []
        if let reject = HexUtils.legacyAdvertiseRejectReason(hex) {
            return bad("Too long to transmit", [reject, "Remove a step or the wake record."])
        }
        // A record whose length runs past the end of the packet.
        for r in recs where Int(r.lengthByte & 0x1F) != r.value.count {
            return bad("Band ignores this: a record is cut short",
                       ["Record \(String(format: "%02X", r.type)) says \(Int(r.lengthByte & 0x1F)) bytes but only \(r.value.count) follow."])
        }
        guard let loc = BandComposer.locate(hex) else {
            return BandCheck(level: .warn, headline: "No light effect in this packet",
                             notes: ["It carries no E9 record, so the LEDs do not change."],
                             plays: false, lit: false, moves: false, buzzes: false, durationMs: 0)
        }
        let body: [UInt8] = loc.body
        if body.count < 3 { return bad("Band ignores this: the effect has no program", ["Add a colour step."]) }
        if body.count - 2 > 28 { return bad("Band ignores this: the program is too long", ["\(body.count - 2) program bytes; the band takes 28 at most."]) }
        guard let tl = BandFrameGenerator.timeline(body: body) else {
            return bad("Band ignores this: it cannot read the program", ["A step is malformed — check the last step you changed."])
        }
        let lit: Bool = (tl.main + tl.fade).contains { f in f.leds.contains { !$0.isOff } }
        let steps: [ProgramStep] = BandProgramDecoder.explain(body: body)
        let buzzes: Bool = steps.contains { $0.title == "Vibration" }
        let reach: BandComposer.Reach = BandComposer.reach(hex)
        if reach == .close, let dbm = BandComposer.rangeDbm(hex) {
            let short: Bool = (BandComposer.records(hex) ?? []).contains { $0.type == 0xCC && $0.value.count < 4 }
            if short {
                notes.append(wakeAll ? "Close-range wake record (\(dbm) dBm): WAKE ALL BANDS (Settings) widens it when sending."
                                     : "Close-range wake record: only a band within \(dbm) dBm (a few cm) reacts.")
            } else {
                notes.append("Only bands that hear this at \(dbm) dBm or stronger react.")
            }
        }
        if BandComposer.channel(hex) == 0 {
            notes.append("No repeat guard: the effect may restart on every repeat of the broadcast. Add one in WHO GETS IT.")
        }
        if steps.contains(where: { $0.title == "Band match" }) {
            notes.append("Has a band-match step: only specific bands continue past it.")
        }
        let seconds: String = BandComposer.seconds(tl.totalMs)
        if !lit {
            if buzzes {
                return BandCheck(level: .warn, headline: "Band buzzes, LEDs stay dark", notes: notes,
                                 plays: true, lit: false, moves: false, buzzes: true, durationMs: tl.totalMs)
            }
            return BandCheck(level: .bad, headline: "Band plays it, but every LED stays dark",
                             notes: notes + ["Add a colour step, or pick a different built-in effect."],
                             plays: true, lit: false, moves: false, buzzes: false, durationMs: tl.totalMs)
        }
        var line: String = "Band plays this · " + seconds + (tl.animates ? " · moves" : " · steady")
        if buzzes { line += " · buzz" }
        return BandCheck(level: notes.isEmpty ? .ok : .warn, headline: line, notes: notes,
                         plays: true, lit: true, moves: tl.animates, buzzes: buzzes, durationMs: tl.totalMs)
    }
}

// MARK: - Scenes: a sequence of looks, each held for a while, looping

/// A program can WAIT and carry on, and wait-and-start-over. That makes a sequence: look 1 for a
/// few steps, look 2 for a few steps, … and round again. Confirmed on the band's firmware; the
/// looped part has to fit the band's 19-byte continuation, which `setting` enforces.
enum BandScenes {
    struct Scene: Equatable {
        /// The scene's colour step (0E… / 0F…) and any any-colour writes after it.
        var colour: [UInt8]
        /// How long it shows, in engine ticks of 0.1 s (the speed setting does not change this).
        var hold: Int
    }

    /// The most program bytes a sequence can have: the band resumes from a 19-byte copy.
    static let maxBytes: Int = 19

    static let holdOptions: [Int] = [1, 2, 3, 4, 5, 6, 8, 10, 12, 14, 16, 20, 30, 40, 60, 100]

    /// A hold in words: "0.5 s".
    static func holdText(_ hold: Int) -> String {
        return hold % 10 == 0 ? "\(hold / 10) s" : String(format: "%.1f s", Double(hold) / 10.0)
    }

    /// The hold the band will really use: the last scene (and any hold over 15) counts in twos.
    static func roundedHold(_ hold: Int, last: Bool) -> Int {
        let h: Int = max(1, min(254, hold))
        if last || h > 15 { return max(2, (h + 1) / 2 * 2) }
        return h
    }

    /// The holds on offer for a scene, as the band will use them (no doubles).
    static func holdChoices(last: Bool) -> [Int] {
        var out: [Int] = []
        for h in holdOptions {
            let real: Int = roundedHold(h, last: last)
            if !out.contains(real) { out.append(real) }
        }
        return out
    }

    private static func waitBytes(_ hold: Int, last: Bool) -> [UInt8] {
        let h: Int = roundedHold(hold, last: last)
        if last { return [0x45, UInt8(h / 2)] }
        if h <= 15 { return [UInt8(0xF0 | h)] }
        return [0x44, UInt8(h / 2)]
    }

    static func bytes(_ scenes: [Scene]) -> [UInt8] {
        var out: [UInt8] = []
        for (n, s) in scenes.enumerated() { out += s.colour + waitBytes(s.hold, last: n == scenes.count - 1) }
        return out
    }

    /// Where the sequence sits in the body: after the header, before a trailing buzz.
    private static func range(_ hex: String) -> Range<Int>? {
        guard let loc = BandComposer.locate(hex), loc.bodyLength >= 2 else { return nil }
        var to: Int = loc.bodyLength
        if let last = BandComposer.steps(hex).last, last.start >= 2, BandComposer.isBuzz(last) { to = last.start }
        return 2..<max(2, to)
    }

    /// The scenes of the packet, or nil when its program is not a plain looping sequence.
    static func scenes(_ hex: String) -> [Scene]? {
        guard let loc = BandComposer.locate(hex), let r = range(hex) else { return nil }
        let body: [UInt8] = loc.body
        var out: [Scene] = []
        var colourFrom: Int? = nil
        var done: Bool = false
        for s in BandComposer.steps(hex) where s.start >= r.lowerBound && s.start < r.upperBound {
            if done { return nil }
            let op: Int = Int(body[s.start])
            if BandComposer.isColourStep(s) {
                if colourFrom != nil { return nil }
                colourFrom = s.start
            } else if s.title == "Any colour" {
                if colourFrom == nil { return nil }
            } else if op & 0xF0 == 0xF0 || op == 0x44 || op == 0x45 {
                guard let from = colourFrom else { return nil }
                var hold: Int = op & 0x0F
                if op == 0x44 || op == 0x45 {
                    if s.length < 2 || s.start + 1 >= body.count { return nil }
                    let n: Int = Int(body[s.start + 1])
                    if n & 0x80 != 0 { return nil }
                    hold = n * 2
                }
                if hold < 1 { return nil }
                out.append(Scene(colour: Array(body[from..<s.start]), hold: hold))
                colourFrom = nil
                if op == 0x45 { done = true }
            } else {
                return nil
            }
        }
        return done && !out.isEmpty ? out : nil
    }

    /// The packet with its program replaced by this sequence (a trailing buzz stays). nil when
    /// there are no scenes or they do not fit.
    static func setting(_ hex: String, _ scenes: [Scene]) -> String? {
        guard !scenes.isEmpty, let r = range(hex) else { return nil }
        let b: [UInt8] = bytes(scenes)
        if b.count > maxBytes { return nil }
        return BandComposer.replacingBody(hex, r, with: b)
    }

    /// A second look to start from: the same layout with its colours moved on.
    static func variation(of colour: [UInt8]) -> [UInt8] {
        var out: [UInt8] = colour
        guard out.count >= 2 else { return [0x0E, 0xE4] }
        if out[0] == 0x0E {
            out[1] = (out[1] & 0xE0) | UInt8((Int(out[1] & 0x1F) + 9) % 0x1C)
            return Array(out.prefix(2))
        }
        if out[0] == 0x0F {
            let n: Int = min(Int(out[1] >> 5), out.count - 1)
            if n >= 2 {
                // Turn the colours one place round the LEDs.
                let cols: [UInt8] = (1...n).map { out[$0] & 0x1F }
                for k in 0..<n { out[1 + k] = (out[1 + k] & 0xE0) | cols[(k + n - 1) % n] }
            } else if n == 1 {
                out[1] = (out[1] & 0xE0) | UInt8((Int(out[1] & 0x1F) + 9) % 0x1C)
            }
            return Array(out.prefix(1 + max(1, n)))
        }
        return [0x0E, 0xE4]
    }

    /// Turn the packet into a two-scene sequence built from its colours (its motion is replaced).
    static func starting(_ hex: String) -> String? {
        guard let loc = BandComposer.locate(hex) else { return nil }
        var first: [UInt8] = [0x0E, 0xFB]
        if let cur = BandComposer.colours(hex) {
            first = Array(loc.body[cur.step.start..<(cur.step.start + cur.step.length)])
        }
        return setting(hex, [Scene(colour: first, hold: 5), Scene(colour: variation(of: first), hold: 6)])
    }

    /// The step of scene `index`'s colour (for editing its colours through the step's fields).
    static func colourStep(_ hex: String, _ index: Int) -> ProgramStep? {
        var n: Int = 0
        for s in BandComposer.steps(hex) where s.start >= 2 && BandComposer.isColourStep(s) {
            if n == index { return s }
            n += 1
        }
        return nil
    }
}

// MARK: - Stored effects: a program kept on the band for later packets to call

/// Opcode 14 stores 17 program bytes on the band under an id; any later packet runs them with
/// `48 <id>` like a built-in. So an effect can be longer than one packet: store the first part,
/// then send a packet that calls it and adds more. Confirmed on the band's firmware.
enum BandStored {
    /// All of the app's stored effects share one key (a different key wipes the band's others).
    static let key: Int = 0x01
    /// The ids on offer: STORED 1…4.
    static let ids: [Int] = [0x60, 0x61, 0x62, 0x63]
    static let size: Int = 17
    private static let defaultsKey: String = "lab.storedEffects.v1"

    static func name(_ id: Int) -> String {
        if let n = ids.firstIndex(of: id) { return "Stored \(n + 1)" }
        return "Stored " + String(format: "%02X", id)
    }

    /// The packet's program (without a trailing buzz) as the 17 bytes to store, padded with
    /// no-ops; nil when it is empty or longer than 17 bytes.
    static func program(_ hex: String) -> [UInt8]? {
        guard let loc = BandComposer.locate(hex), loc.bodyLength > 2 else { return nil }
        var to: Int = loc.bodyLength
        if let last = BandComposer.steps(hex).last, last.start >= 2, BandComposer.isBuzz(last) { to = last.start }
        var b: [UInt8] = Array(loc.body[2..<to])
        if b.isEmpty || b.count > size { return nil }
        while b.count < size { b.append(0x00) }
        return b
    }

    /// The packet that stores `program` (17 bytes) on the band as `id`. It plays nothing.
    static func storePacket(_ program: [UInt8], id: Int) -> String? {
        guard program.count == size else { return nil }
        let body: [UInt8] = [0x00, 0x25, 0x14, UInt8(key), UInt8(id & 0x7F)] + program
        return "8301E100E9" + String(format: "%02X", body.count) + HexUtils.bytesToHex(body).uppercased()
    }

    /// `hex` with its program replaced by a call of stored effect `id` (header, buzz, wake record
    /// and guard stay).
    static func callPacket(_ hex: String, id: Int) -> String? {
        guard let loc = BandComposer.locate(hex), loc.bodyLength >= 2 else { return nil }
        var to: Int = loc.bodyLength
        if let last = BandComposer.steps(hex).last, last.start >= 2, BandComposer.isBuzz(last) { to = last.start }
        return BandComposer.replacingBody(hex, 2..<max(2, to), with: [0x48, UInt8(id & 0x7F)])
    }

    // MARK: A long effect: the first part stored, the rest in the packet that calls it

    /// True for a program byte that opens a step which waits (44–47, Fx): a stored part does not
    /// carry on after a wait the way a packet does, so such programs are not split.
    static func isWait(_ op: UInt8) -> Bool {
        return op & 0xF0 == 0xF0 || (op >= 0x44 && op <= 0x47)
    }

    /// True for a step that can end the program early (a test, a band match, a refused call, a
    /// store): in a stored part it would only end that part.
    private static func canStop(_ op: UInt8) -> Bool {
        return op & 0xF0 == 0x80 || op == 0x32 || op == 0x33 || op == 0x14 || op == 0x49 || op == 0x4B
    }

    /// Run `work` as if `program` (17 bytes) were stored on the band as `id`; what the app really
    /// believes is stored is put back afterwards and nothing is saved.
    static func assuming<T>(_ id: Int, _ program: [UInt8], _ work: () -> T) -> T {
        loadIfNeeded()
        let before = BandEngine.storedEffects()
        var list = before.filter { $0.id != id }
        if program.count == size { list.append((key, id, program)) }
        BandEngine.setStoredEffects(list)
        defer { BandEngine.setStoredEffects(before) }
        return work()
    }

    /// The verdict on `call` once `program` is stored on the band as `id`.
    static func check(_ call: String, assuming id: Int, _ program: [UInt8], wakeAll: Bool = true) -> BandCheck {
        return assuming(id, program) { BandCheck.check(call, wakeAll: wakeAll) }
    }

    /// The band keeps a received program in a 21-byte slot. It accepts up to 28 bytes, but bytes
    /// past the 21st spill into the engine's clock, so such a program does not play as written.
    /// (Split in two, each part fits its slot and it does.)
    static let slotBytes: Int = 21

    /// True when the packet's program is longer than the band's program slot.
    static func overflowsSlot(_ hex: String) -> Bool {
        guard let loc = BandComposer.locate(hex) else { return false }
        return loc.bodyLength - 2 > slotBytes
    }

    /// Why `split` will not split this packet's program, or nil when it can.
    static func splitRefusal(_ hex: String, id: Int = 0x60) -> String? {
        guard let loc = BandComposer.locate(hex), loc.bodyLength > 2 else { return "There is no program to split." }
        let body: [UInt8] = loc.body
        let all: [ProgramStep] = BandComposer.steps(hex).filter { $0.start >= 2 }
        if all.contains(where: { isWait(body[$0.start]) }) {
            return "This program waits (a scene sequence or a wait step). A stored part does not carry on after a wait, so it cannot be split."
        }
        if body.count - 2 > 28 { return "The program is over 28 bytes: the band cannot run it even in two parts. Remove a step." }
        if BandEngine.parameters(body: body) == nil { return "The band does not read this program, so there is nothing to compare the two parts with." }
        if split(hex, id: id) == nil { return "No step boundary gives two parts that play the same as the whole." }
        return nil
    }

    /// Split the packet's program in two at a step boundary: `store` is the first part (at most 17
    /// bytes, padded) to keep on the band as `id`, `call` is the packet that runs it (`48 id`) and
    /// then the remaining steps (header, wake record, guard and buzz stay). The boundary is the
    /// latest one for which the band engine plays the two parts exactly as it plays the whole
    /// program — the same parameter file afterwards and the same frames — preferring one whose
    /// call packet fits a broadcast. A program over 21 bytes overflows the band's program slot and
    /// has no trustworthy frames of its own: for those the parameter file must match and the call
    /// packet must play. nil when the program waits (44–47, Fx), is not read by the band, or no
    /// boundary works.
    static func split(_ hex: String, id: Int = 0x60) -> (store: [UInt8], call: String)? {
        guard let loc = BandComposer.locate(hex), loc.bodyLength > 2 else { return nil }
        let body: [UInt8] = loc.body
        var all: [ProgramStep] = BandComposer.steps(hex).filter { $0.start >= 2 }
        var to: Int = body.count
        if let last = all.last, BandComposer.isBuzz(last) { to = last.start; all.removeLast() }
        if all.count < 2 { return nil }
        for s in all {
            let op: UInt8 = body[s.start]
            if isWait(op) { return nil }
            // A call of the id about to be overwritten would run the new part instead.
            if (op == 0x48 || op == 0x4A) && s.length >= 2 && Int(body[s.start + 1]) == (id & 0x7F) { return nil }
        }
        guard let wholeFile = BandEngine.parameters(body: body) else { return nil }
        let overflows: Bool = body.count - 2 > slotBytes
        let whole: BandTimeline? = overflows ? nil : BandFrameGenerator.timeline(body: body)
        if !overflows && whole == nil { return nil }
        var fallback: (store: [UInt8], call: String)? = nil
        for n in stride(from: all.count - 1, through: 1, by: -1) {
            let cut: Int = all[n].start
            if cut - 2 > size { continue }
            if all[0..<n].contains(where: { canStop(body[$0.start]) }) { continue }
            var store: [UInt8] = Array(body[2..<cut])
            while store.count < size { store.append(0x00) }
            let rest: [UInt8] = Array(body[cut..<to])
            guard let call = BandComposer.replacingBody(hex, 2..<to, with: [0x48, UInt8(id & 0x7F)] + rest),
                  let callLoc = BandComposer.locate(call) else { continue }
            if callLoc.bodyLength - 2 > slotBytes { continue }
            let same: Bool = assuming(id, store) {
                guard let played = BandFrameGenerator.timeline(body: callLoc.body) else { return false }
                if let reference = whole, played != reference { return false }
                return BandEngine.parameters(body: callLoc.body) == wholeFile
            }
            if !same { continue }
            if HexUtils.legacyAdvertiseRejectReason(call) == nil { return (store, call) }
            if fallback == nil { fallback = (store, call) }
        }
        return fallback
    }

    /// The packet that stores a long effect's first part: as `storePacket`, with a repeat guard
    /// different from the call packet's so a band that just took the one does not ignore the other.
    static func storePacket(_ program: [UInt8], id: Int, before call: String) -> String? {
        guard let plain = storePacket(program, id: id) else { return nil }
        if BandComposer.channel(call) != 1 { return plain }
        return BandComposer.settingChannel(plain, 2)
    }

    // What the app believes the band holds (what it has sent), kept across launches.

    private static var loaded: Bool = false
    private static let lock: NSLock = NSLock()

    private static func loadIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        if loaded { return }
        loaded = true
        guard let saved = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] else { return }
        var list: [(key: Int, id: Int, bytes: [UInt8])] = []
        for id in ids {
            if let text = saved[String(id)] {
                let b: [UInt8] = HexUtils.hexToBytes(text)
                if b.count == size { list.append((key, id, b)) }
            }
        }
        BandEngine.setStoredEffects(list)
    }

    /// The bytes the app stored under `id`, or nil.
    static func known(_ id: Int) -> [UInt8]? {
        loadIfNeeded()
        return BandEngine.storedEffects().first(where: { $0.id == id })?.bytes
    }

    /// Record that `program` was sent to the band as `id` (nil forgets it).
    static func remember(_ id: Int, _ program: [UInt8]?) {
        loadIfNeeded()
        var list = BandEngine.storedEffects().filter { $0.id != id }
        if let p = program, p.count == size { list.append((key, id, p)) }
        list.sort { $0.id < $1.id }
        BandEngine.setStoredEffects(list)
        var saved: [String: String] = [:]
        for e in list { saved[String(e.id)] = HexUtils.bytesToHex(e.bytes).uppercased() }
        UserDefaults.standard.set(saved, forKey: defaultsKey)
    }
}
