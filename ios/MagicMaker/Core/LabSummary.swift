import Foundation

// One-line summaries of a Lab packet, section by section, for the Lab's folded section rows
// ("3 MOTION · BREATHE · 2 KNOBS TURNED"), the list of the Lab's last packets, and the small
// helpers of its quick controls (stepping a short list of choices, an in-row level slider).
// Everything is read from the packet through BandComposer / BandBlocks / BandMotion.
// Foundation only; `LabSummary.selfCheck()` exercises it.

enum LabSummary {
    /// The Lab's numbered sections, in the order they are drawn.
    enum Section: String, CaseIterable {
        case start
        case colours
        case motion
        case timing
        case buzz
        case reach
        case steps
        case params

        var number: Int {
            switch self {
            case .start: return 1
            case .colours: return 2
            case .motion: return 3
            case .timing: return 4
            case .buzz: return 5
            case .reach: return 6
            case .steps: return 7
            case .params: return 8
            }
        }

        var title: String {
            switch self {
            case .start: return "START FROM"
            case .colours: return "COLOURS"
            case .motion: return "MOTION"
            case .timing: return "TIMING"
            case .buzz: return "BUZZ"
            case .reach: return "WHO GETS IT"
            case .steps: return "EVERY STEP"
            case .params: return "EVERY PARAMETER"
            }
        }

        /// Open unless the user folded it: COLOURS and MOTION. Everything else starts folded.
        var openByDefault: Bool {
            return self == .colours || self == .motion
        }
    }

    // MARK: - Which sections are open (stored as two lists of section names)

    /// Whether `section` is open, given the names the user opened and the names the user folded.
    static func isOpen(_ section: Section, opened: [String], folded: [String]) -> Bool {
        if opened.contains(section.rawValue) { return true }
        if folded.contains(section.rawValue) { return false }
        return section.openByDefault
    }

    /// The two stored lists after `section` was tapped.
    static func toggled(_ section: Section, opened: [String], folded: [String]) -> (opened: [String], folded: [String]) {
        let wasOpen: Bool = isOpen(section, opened: opened, folded: folded)
        var nextOpened: [String] = opened.filter { (name: String) -> Bool in name != section.rawValue }
        var nextFolded: [String] = folded.filter { (name: String) -> Bool in name != section.rawValue }
        if wasOpen {
            nextFolded.append(section.rawValue)
        } else {
            nextOpened.append(section.rawValue)
        }
        return (opened: nextOpened, folded: nextFolded)
    }

    // MARK: - Summaries

    private static func canonical(_ hex: String) -> String {
        return HexUtils.canonicalHex(hex).uppercased()
    }

    /// The summary shown at the right of a folded section's row, uppercased.
    static func text(_ section: Section, _ hex: String) -> String {
        let h: String = canonical(hex)
        switch section {
        case .start: return start(h)
        case .colours: return colours(h)
        case .motion: return motion(h)
        case .timing: return timing(h)
        case .buzz: return buzz(h)
        case .reach: return reach(h)
        case .steps: return steps(h)
        case .params: return params(h)
        }
    }

    /// The whole row: "3 MOTION · BREATHE · 2 KNOBS TURNED".
    static func row(_ section: Section, _ hex: String) -> String {
        return "\(section.number) " + section.title + " · " + text(section, hex)
    }

    /// The starting look this packet still is, or YOUR OWN PACKET.
    static func start(_ hex: String) -> String {
        let h: String = canonical(hex)
        for look in BandBlocks.looks where canonical(look.hex) == h {
            return look.name.uppercased()
        }
        if h == canonical(PacketBuilder.wakeupPing) { return "WAKE PING ONLY" }
        for e in LabPacketBuilder.experiments where canonical(e.hex) == h {
            return ("Experiment: " + e.name).uppercased()
        }
        return "YOUR OWN PACKET"
    }

    /// "5 LEDS · 15 12 19 16 04": the layout and the palette codes of its colours.
    static func colours(_ hex: String) -> String {
        guard let now = BandComposer.colours(canonical(hex)) else { return "EFFECT'S OWN COLOURS" }
        let codes: String = now.colours.map { (c: Int) -> String in String(format: "%02X", c & 0x1F) }.joined(separator: " ")
        var head: String = "CUSTOM · \(now.colours.count) COLOUR" + (now.colours.count == 1 ? "" : "S")
        if let layout = now.layout {
            switch layout {
            case .all: head = "ONE COLOUR"
            case .centreRing: head = "CENTRE + CORNERS"
            case .five: head = "5 LEDS"
            case .none: head = "EFFECT'S OWN COLOURS"
            }
        }
        return codes.isEmpty ? head : head + " · " + codes
    }

    /// "BREATHE · 2 KNOBS TURNED": the motion's name and how many knobs of the built-in effect it
    /// calls are handed a value of their own.
    static func motion(_ hex: String) -> String {
        let h: String = canonical(hex)
        if BandComposer.locate(h) == nil { return "NO EFFECT" }
        var out: String = BandBlocks.motionName(BandComposer.motion(h)).uppercased()
        var knobs: Int = 0
        for fact in BandMotion.facts(h) {
            guard let slot = fact.arg, let given = BandCall.value(h, slot) else { continue }
            if given != BandCall.idleArgument { knobs += 1 }
        }
        if knobs > 0 {
            out += " · \(knobs) KNOB" + (knobs == 1 ? "" : "S") + " TURNED"
        }
        return out
    }

    private static let speedWords: [String] = ["FAST", "MEDIUM", "SLOW", "VERY SLOW"]

    /// "FAST · 5 PLAYS · 1 S FADE" (+ a hold and a late start when the packet has them).
    static func timing(_ hex: String) -> String {
        guard let t = BandComposer.timing(canonical(hex)) else { return "NO EFFECT" }
        var parts: [String] = [speedWords[t.speed & 3]]
        let plays: Int = max(1, t.repeats)
        parts.append(plays == 1 ? "PLAYS ONCE" : "\(plays) PLAYS")
        parts.append(t.fadeMs > 0 ? BandComposer.seconds(t.fadeMs).uppercased() + " FADE" : "NO FADE")
        if t.hold > 0 {
            parts.append("HOLD " + BandComposer.seconds(BandComposer.Timing.holdMs[t.hold & 3]).uppercased())
        }
        if t.startDelay > 0 {
            parts.append("AFTER " + BandComposer.seconds(t.startDelay * 20).uppercased())
        }
        return parts.joined(separator: " · ")
    }

    /// "NONE", or the pattern's name.
    static func buzz(_ hex: String) -> String {
        let h: String = canonical(hex)
        if BandComposer.locate(h) == nil { return "NO EFFECT" }
        let pattern: Int = BandComposer.buzz(h)
        if pattern == 0 { return "NONE" }
        return BandBlocks.buzzLabel(pattern).uppercased()
    }

    /// "EVERY BAND · GUARD ON": the range (the weakest signal a band still reacts to; NO WAKE when
    /// the packet has no wake record) and whether the packet carries a repeat-guard marker.
    static func reach(_ hex: String) -> String {
        let h: String = canonical(hex)
        var range: String = "NO WAKE"
        if let dbm = BandComposer.rangeDbm(h) {
            range = dbm <= -90 ? "EVERY BAND" : "\(dbm) DBM"
        }
        let guardOn: Bool = BandComposer.channel(h) != 0
        return range + " · " + (guardOn ? "GUARD ON" : "GUARD OFF")
    }

    /// "6 STEPS · 14/31 BYTES": the program's rows and how much of the body is used.
    static func steps(_ hex: String) -> String {
        let h: String = canonical(hex)
        guard let loc = BandComposer.locate(h) else { return "NO EFFECT" }
        let count: Int = BandComposer.steps(h).count
        return "\(count) STEP" + (count == 1 ? "" : "S") + " · \(loc.bodyLength)/\(BandComposer.maxBody) BYTES"
    }

    /// How many engine parameters (the engine's own state left out) the program leaves off idle.
    static func paramsSet(_ hex: String) -> Int {
        guard let loc = BandComposer.locate(canonical(hex)), let now = BandEngine.parameters(body: loc.body) else { return 0 }
        let idle: [Int] = BandEngine.defaultParameters
        var changed: Int = 0
        for group in BandParam.Group.allCases where group != BandParam.Group.internalState {
            for p in BandParams.inGroup(group) where p.id < now.count && p.id < idle.count && now[p.id] != idle[p.id] {
                changed += 1
            }
        }
        return changed
    }

    /// "9 SET", or "NONE SET".
    static func params(_ hex: String) -> String {
        let h: String = canonical(hex)
        if BandComposer.locate(h) == nil { return "NO EFFECT" }
        let n: Int = paramsSet(h)
        return n == 0 ? "NONE SET" : "\(n) SET"
    }

    /// One line for the pinned bar: the colours' layout, the motion and the length.
    static func oneLine(_ hex: String) -> String {
        let h: String = canonical(hex)
        guard BandComposer.locate(h) != nil else {
            return h.isEmpty ? "NO PACKET" : "\(h.count / 2) BYTES · NO EFFECT"
        }
        var parts: [String] = []
        if let now = BandComposer.colours(h) {
            parts.append((now.layout?.label ?? "Custom colours").uppercased())
        } else {
            parts.append("OWN COLOURS")
        }
        parts.append(BandBlocks.motionName(BandComposer.motion(h)).uppercased())
        let pattern: Int = BandComposer.buzz(h)
        if pattern > 0 { parts.append("BUZZ") }
        parts.append("\(h.count / 2) B")
        return parts.joined(separator: " · ")
    }

    // MARK: - The last packets the Lab held

    static let historyLimit: Int = 6

    /// `list` (oldest first, newest last) after the Lab took `hex`: distinct packets, the newest
    /// at the end, at most `limit` of them. A packet already in the list moves to the end.
    static func pushHistory(_ list: [String], _ hex: String, limit: Int = LabSummary.historyLimit) -> [String] {
        let h: String = canonical(hex)
        if h.isEmpty { return list }
        var out: [String] = []
        for item in list {
            let c: String = canonical(item)
            if c.isEmpty || c == h || out.contains(c) { continue }
            out.append(c)
        }
        out.append(h)
        let cap: Int = max(1, limit)
        if out.count > cap {
            out.removeFirst(out.count - cap)
        }
        return out
    }

    // MARK: - Quick controls

    /// The choice `delta` places from `current` in an ordered list of values, or nil at either
    /// end. A current value that is not in the list steps to the nearest listed value in that
    /// direction (by size).
    static func neighbour(_ values: [Int], _ current: Int, _ delta: Int) -> Int? {
        if values.isEmpty || delta == 0 { return nil }
        if let at = values.firstIndex(of: current) {
            let next: Int = at + delta
            if next < 0 || next >= values.count { return nil }
            return values[next]
        }
        if delta > 0 {
            var best: Int? = nil
            for v in values where v > current {
                if let b = best { if v < b { best = v } } else { best = v }
            }
            return best
        }
        var best: Int? = nil
        for v in values where v < current {
            if let b = best { if v > b { best = v } } else { best = v }
        }
        return best
    }

    /// A parameter whose value is a time (one cycle in steps of 0.2 s) rather than a percent.
    static func isPeriod(_ id: Int) -> Bool {
        return id == 0x3E || id == 0x42 || id == 0x47 || (id >= 0x51 && id <= 0x54)
    }

    /// Whether parameter `id`, now `value`, gets a bar in its row: a level (percent or time) that
    /// is a fixed number now (a value that FOLLOWS something has no place on a bar).
    static func hasSlider(_ id: Int, _ value: Int) -> Bool {
        guard let p = BandParams.param(id) else { return false }
        if p.kind != BandParam.Kind.level { return false }
        return value >= 0 && value < 0x80
    }

    /// The byte for a finger at `fraction` (0...1) of the bar: 00...7F, a time never 0.
    static func sliderValue(_ id: Int, _ fraction: Double) -> Int {
        let f: Double = fraction.isFinite ? min(max(fraction, 0.0), 1.0) : 0.0
        let v: Int = Int((f * 127.0).rounded())
        let low: Int = isPeriod(id) ? 1 : 0
        return max(low, min(0x7F, v))
    }

    /// Where `value` sits on the bar, 0...1.
    static func sliderFraction(_ value: Int) -> Double {
        return Double(max(0, min(0x7F, value))) / 127.0
    }

    // MARK: - Self check

    /// One line per failure; empty = pass.
    static func selfCheck() -> [String] {
        var fails: [String] = []
        func expect(_ ok: Bool, _ what: String) {
            if !ok { fails.append(what) }
        }
        func look(_ name: String) -> String {
            for l in BandBlocks.looks where l.name == name { return HexUtils.canonicalHex(l.hex).uppercased() }
            fails.append("no look named " + name)
            return ""
        }

        // Sections: the numbers run 1...8 in order, two are open by default.
        var n: Int = 1
        for s in Section.allCases {
            expect(s.number == n, "section number \(s.rawValue)")
            n += 1
        }
        expect(Section.allCases.filter { (s: Section) -> Bool in s.openByDefault }.count == 2, "two open by default")
        expect(isOpen(.colours, opened: [], folded: []) && isOpen(.motion, opened: [], folded: []), "colours and motion open")
        expect(!isOpen(.timing, opened: [], folded: []) && !isOpen(.start, opened: [], folded: []), "the rest folded")
        var lists: (opened: [String], folded: [String]) = toggled(.timing, opened: [], folded: [])
        expect(isOpen(.timing, opened: lists.opened, folded: lists.folded), "timing opens")
        lists = toggled(.timing, opened: lists.opened, folded: lists.folded)
        expect(!isOpen(.timing, opened: lists.opened, folded: lists.folded), "timing folds again")
        lists = toggled(.colours, opened: lists.opened, folded: lists.folded)
        expect(!isOpen(.colours, opened: lists.opened, folded: lists.folded), "colours folds")
        expect(lists.opened.isEmpty && lists.folded == ["timing", "colours"], "stored lists hold each name once")
        lists = toggled(.colours, opened: lists.opened, folded: lists.folded)
        expect(isOpen(.colours, opened: lists.opened, folded: lists.folded), "colours opens again")

        // Five colours, steady.
        let five: String = look("Five colours")
        expect(start(five) == "FIVE COLOURS", "start: " + start(five))
        expect(colours(five) == "5 LEDS · 15 12 19 16 04", "colours: " + colours(five))
        expect(motion(five) == "STEADY", "motion: " + motion(five))
        expect(timing(five) == "FAST · 5 PLAYS · 1 S FADE", "timing: " + timing(five))
        expect(buzz(five) == "NONE", "buzz: " + buzz(five))
        expect(reach(five) == "NO WAKE · GUARD ON", "reach: " + reach(five))
        expect(steps(five).hasSuffix("/31 BYTES") && steps(five).contains(" STEPS · "), "steps: " + steps(five))
        expect(params(five) == "NONE SET" || params(five).hasSuffix(" SET"), "params: " + params(five))
        expect(row(.timing, five) == "4 TIMING · FAST · 5 PLAYS · 1 S FADE", "row: " + row(.timing, five))
        expect(row(.start, five) == "1 START FROM · FIVE COLOURS", "row: " + row(.start, five))
        expect(oneLine(five).hasPrefix("FIVE LEDS · STEADY · "), "one line: " + oneLine(five))

        // One colour; a built-in motion; the rainbow brings its own colours.
        let one: String = look("One colour")
        expect(colours(one) == "ONE COLOUR · 16", "one colour: " + colours(one))
        let breathe: String = look("Breathe")
        expect(motion(breathe).hasPrefix("BREATHE"), "breathe: " + motion(breathe))
        expect(paramsSet(breathe) > 0, "breathe sets parameters")
        expect(params(breathe) == "\(paramsSet(breathe)) SET", "params of breathe: " + params(breathe))
        let rainbow: String = look("Rainbow")
        expect(colours(rainbow) == "EFFECT'S OWN COLOURS", "rainbow colours: " + colours(rainbow))
        expect(oneLine(rainbow).hasPrefix("OWN COLOURS · "), "rainbow one line: " + oneLine(rainbow))

        // Edits show up: buzz, timing, range, guard.
        if let buzzed = BandComposer.settingBuzz(five, 2) {
            expect(buzz(buzzed) == "DOUBLE TAP", "buzz set: " + buzz(buzzed))
            expect(start(buzzed) == "YOUR OWN PACKET", "edited packet is your own")
            expect(oneLine(buzzed).contains(" · BUZZ · "), "one line names the buzz: " + oneLine(buzzed))
        } else {
            fails.append("settingBuzz refused")
        }
        if var t = BandComposer.timing(five) {
            t.speed = 2
            t.repeats = 1
            t.fade = 0
            t.hold = 1
            t.startDelay = 50
            if let slow = BandComposer.settingTiming(five, t) {
                expect(timing(slow) == "SLOW · PLAYS ONCE · NO FADE · HOLD 0.5 S · AFTER 1 S", "timing set: " + timing(slow))
            } else {
                fails.append("settingTiming refused")
            }
        } else {
            fails.append("no timing in Five colours")
        }
        if let wide = BandComposer.settingRange(five, -90) {
            expect(reach(wide) == "EVERY BAND · GUARD ON", "range set: " + reach(wide))
            if let near = BandComposer.settingRange(wide, -60) {
                expect(reach(near) == "-60 DBM · GUARD ON", "near: " + reach(near))
            }
            if let open = BandComposer.settingChannel(wide, 0) {
                expect(reach(open) == "EVERY BAND · GUARD OFF", "guard off: " + reach(open))
            }
        } else {
            fails.append("settingRange refused")
        }

        // Not an effect.
        let ping: String = HexUtils.canonicalHex(PacketBuilder.wakeupPing).uppercased()
        expect(start(ping) == "WAKE PING ONLY", "ping start: " + start(ping))
        expect(motion(ping) == "NO EFFECT" && timing(ping) == "NO EFFECT" && steps(ping) == "NO EFFECT", "ping has no effect")
        expect(oneLine(ping).hasSuffix("NO EFFECT"), "ping one line: " + oneLine(ping))
        expect(oneLine("") == "NO PACKET", "empty one line")

        // History: distinct, newest last, capped.
        var h: [String] = []
        h = pushHistory(h, five)
        h = pushHistory(h, one)
        h = pushHistory(h, five)
        expect(h == [one, five], "history moves a repeat to the end")
        h = pushHistory(h, "")
        expect(h.count == 2, "history ignores an empty packet")
        var many: [String] = []
        for l in BandBlocks.looks.prefix(9) { many = pushHistory(many, l.hex) }
        expect(many.count == historyLimit, "history keeps \(historyLimit)")
        if BandBlocks.looks.count >= 9 {
            expect(many.last == HexUtils.canonicalHex(BandBlocks.looks[8].hex).uppercased(), "history newest last")
        }

        // Stepping a short list.
        expect(neighbour([0, 1, 2, 3], 1, 1) == 2 && neighbour([0, 1, 2, 3], 1, -1) == 0, "neighbour steps")
        expect(neighbour([0, 1, 2, 3], 3, 1) == nil && neighbour([0, 1, 2, 3], 0, -1) == nil, "neighbour stops at the ends")
        expect(neighbour([0, 5, 10, 25], 7, 1) == 10 && neighbour([0, 5, 10, 25], 7, -1) == 5, "neighbour from an unlisted value")
        expect(neighbour([], 1, 1) == nil && neighbour([1, 2], 1, 0) == nil, "neighbour of nothing")

        // The in-row bar.
        expect(isPeriod(0x3E) && isPeriod(0x51) && !isPeriod(0x00), "periods")
        expect(sliderValue(0x00, 0.0) == 0 && sliderValue(0x00, 1.0) == 0x7F && sliderValue(0x00, 2.0) == 0x7F, "slider ends")
        expect(sliderValue(0x3E, 0.0) == 1, "a time is never 0")
        expect(sliderValue(0x00, Double.nan) == 0, "slider NaN")
        expect(abs(sliderFraction(sliderValue(0x00, 0.5)) - 0.5) < 0.01, "slider round trip")
        var level: Int? = nil
        for p in BandParams.all where p.kind == BandParam.Kind.level { level = p.id; break }
        if let id = level {
            expect(hasSlider(id, 0x40) && !hasSlider(id, 0xF0) && !hasSlider(id, -1), "slider only for a fixed level")
        } else {
            fails.append("no level parameter")
        }
        var other: Int? = nil
        for p in BandParams.all where p.kind != BandParam.Kind.level { other = p.id; break }
        if let id = other { expect(!hasSlider(id, 0x10), "no slider for other kinds") }
        return fails
    }
}
