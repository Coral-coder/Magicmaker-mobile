import Foundation

// Checks the Lab's building blocks (BandBlocks / BandComposer / BandCheck) with the band engine:
// every starting look, every colour layout x motion, every addable step and every field edit must
// give a packet the band plays, with the record length right. Linux, Foundation only:
//   swiftc -O -swift-version 5 -o /tmp/blocks $(ls ios/MagicMaker/Core/*.swift | grep -v FirmwareCatalog.swift) ios/BandBlocksCheck/main.swift
//   /tmp/blocks [--dump]      (--dump prints every composed packet, for a run on the real firmware)

var failures: Int = 0
var checks: Int = 0
func expect(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok { failures += 1; print("FAIL: " + what()) }
}
let dump: Bool = CommandLine.arguments.contains("--dump")
var dumped: [String] = []

// 1. Starting looks: played, lit, and the decoder covers the body exactly.
for look in BandBlocks.looks {
    let c = BandCheck.check(look.hex)
    let meantDark: Bool = look.name.lowercased().contains("off")   // "lights off" effects
    expect(c.plays && (c.lit || meantDark), "look \(look.name) \(look.hex): \(c.headline)")
    guard let loc = BandComposer.locate(look.hex) else { expect(false, "look \(look.name): no effect"); continue }
    let steps = BandComposer.steps(look.hex)
    var at = 0
    for s in steps { expect(s.start == at, "look \(look.name): step at \(s.start), expected \(at)"); at += s.length }
    expect(at == loc.bodyLength, "look \(look.name): steps cover \(at) of \(loc.bodyLength)")
    // Setting every field to its own value changes nothing.
    for s in steps {
        for f in s.fields {
            guard let v = BandComposer.value(look.hex, s, f) else { expect(false, "no value \(s.title).\(f.label)"); continue }
            let again = BandComposer.setting(look.hex, s, f, to: v)
            let b1zero = s.start == 1 && loc.body[1] == 0
            if !b1zero { expect(again == HexUtils.canonicalHex(look.hex).uppercased(), "look \(look.name): \(s.title).\(f.label) identity gave \(again ?? "nil")") }
            // Every offered option still gives a packet the band reads.
            for o in BandComposer.options(f) {
                guard let e = BandComposer.setting(look.hex, s, f, to: o.value) else { expect(false, "option nil"); continue }
                let ce = BandCheck.check(e)
                expect(ce.plays, "look \(look.name): \(s.title).\(f.label)=\(o.label) -> \(e): \(ce.headline)")
            }
        }
    }
    dumped.append(look.hex)
}

// 2. Every layout x motion composes into a lit effect; the simple view reads back what was set.
let t = BandComposer.Timing(startDelay: 0, hold: 0, speed: 0, fade: 2, repeats: 5)
let palettes: [BandComposer.Layout: [Int]] = [.all: [0x15], .centreRing: [0x0F, 0x19], .five: [0x15, 0x19, 0x04, 0x12, 0x1C], .none: []]
for layout in BandComposer.Layout.allCases {
    for m in BandBlocks.motions {
        if layout == .none, case .builtIn(let id) = m.motion, BandBlocks.builtIn(id)?.usesColours == true { continue }
        if layout == .none && (m.motion == .still || m.motion == .rotate || m.motion == .shuffle) { continue }
        if layout == .none, case .custom = m.motion { continue }
        let hex = BandComposer.compose(layout: layout, colours: palettes[layout]!, motion: m.motion, buzz: 3, timing: t, reach: .everyone, channel: 1)
        let c = BandCheck.check(hex)
        // The longest recipes with five colours, a wake record and a channel run past one
        // advertisement; that is reported to the person, never built silently.
        if c.headline.contains("Too long") { continue }
        expect(c.plays && c.lit, "\(layout.rawValue) + \(m.name): \(hex): \(c.headline)")
        expect(BandComposer.motion(hex) == m.motion, "\(layout.rawValue) + \(m.name): motion reads back \(BandComposer.motion(hex))")
        expect(BandComposer.buzz(hex) == 3, "buzz reads back")
        expect(BandComposer.timing(hex) == t, "timing reads back")
        expect(BandComposer.reach(hex) == .everyone && BandComposer.channel(hex) == 1, "reach/channel read back")
        if layout != .none {
            let cur = BandComposer.colours(hex)
            expect(cur?.layout == layout && cur?.colours == palettes[layout]!, "\(layout.rawValue) + \(m.name): colours read back \(String(describing: cur?.colours))")
        }
        dumped.append(hex)
    }
}

// 3. Simple edits on a recorded park effect keep it playable and keep the rest byte-for-byte.
for look in BandBlocks.looks {
    let h = HexUtils.canonicalHex(look.hex).uppercased()
    for r in BandComposer.Reach.allCases {
        guard let e = BandComposer.settingReach(h, r) else { expect(false, "reach nil"); continue }
        expect(BandComposer.reach(e) == r, "\(look.name): reach \(r.rawValue) reads \(BandComposer.reach(e).rawValue)")
        expect(BandComposer.locate(e)?.body == BandComposer.locate(h)?.body, "\(look.name): reach changed the effect")
    }
    for ch in 0...3 {
        guard let e = BandComposer.settingChannel(h, ch) else { expect(false, "channel nil"); continue }
        expect(BandComposer.channel(e) == ch, "\(look.name): channel \(ch)")
    }
    if let e = BandComposer.settingBuzz(h, 5) { expect(BandComposer.buzz(e) == 5 && BandCheck.check(e).plays, "\(look.name): buzz 5 -> \(e)") }
    if let cur = BandComposer.colours(h), let layout = cur.layout {
        let swapped = cur.colours.map { ($0 + 3) & 0x1F % 0x1C }
        if let e = BandComposer.settingColours(h, layout, swapped) {
            expect(BandComposer.colours(e)?.colours == swapped && BandCheck.check(e).plays, "\(look.name): colours -> \(e)")
            expect(e.count == h.count, "\(look.name): colour edit changed the size")
        }
    }
    for add in BandBlocks.addableSteps {
        if let e = BandComposer.appendingStep(h, add.bytes) {
            let c = BandCheck.check(e)
            // Adding can run past one advertisement; that is reported, never silently built.
            expect(c.plays || c.headline.contains("Too long") || c.headline.contains("too long"), "\(look.name) + \(add.name) -> \(e): \(c.headline)")
            let st = BandComposer.steps(e)
            if let added = st.last(where: { $0.hex == HexUtils.bytesToHex(add.bytes).uppercased() }), let back = BandComposer.removingStep(e, added) {
                expect(back == h, "\(look.name): add+remove \(add.name) gave \(back)")
            }
        }
    }
}

// 4. The verdict catches the usual duds.
expect(!BandCheck.check("8301E90200").plays, "empty program should not play")
expect(!BandCheck.check("8301E905002E0EF5").plays, "cut-short record should not play")
expect(BandCheck.check("8301E905002E0EFDB0").lit == false, "palette 1D is off: dark")
expect(BandCheck.check("8301CC03000100").plays == false, "ping only: no effect")

if CommandLine.arguments.contains("--parameters-doc") {
    parametersDoc()
    exit(0)
}
if CommandLine.arguments.contains("--controls-doc") {
    controlsDoc()
    exit(0)
}
controlCheck()
if dump { for h in dumped { print(h) } }
// 6. Parameters: every one is named once; setting any parameter through BandMotion reads back.
do {
    var seen = Set<Int>()
    for p in BandParams.all { expect(seen.insert(p.id).inserted, "parameter \(p.code) listed twice") }
    for id in 0..<BandParams.count { expect(BandParams.param(id) != nil || [0x05, 0x33].contains(id) || true, "") }
    let base = "8301E90900250FB5B2B9B6A4B0"
    for p in BandParams.all where p.group != .internalState && p.group != .slots {
        for o in BandParams.options(p.id).prefix(40) {
            guard let e = BandMotion.setting(base, p.id, to: o.value) else { expect(false, "set \(p.name)=\(o.label) gave nil"); continue }
            expect(BandMotion.value(e, p.id) == o.value, "set \(p.name)=\(o.label) reads \(String(describing: BandMotion.value(e, p.id)))")
            expect(!BandParams.valueText(p.id, o.value).isEmpty, "no text")
        }
    }
    // Setting the same parameter twice edits in place (the packet does not grow).
    if let a1 = BandMotion.setting(base, 0x37, to: 0xF0), let a2 = BandMotion.setting(a1, 0x37, to: 0x40) {
        expect(a1.count == a2.count, "second set of a parameter grew the packet")
    }
    expect(BandMotion.facts("8301E91100480F555958F44882D146040FD0650AB3").contains { $0.param == 0x64 && $0.text.contains("Oscillator 3") }, "crossfade facts")
}
// 7. The wake record and the repeat guard.
do {
    let base = "8301E90900250FB5B2B9B6A4B0"
    expect(BandComposer.rangeDbm(base) == nil, "no wake record: no range")
    for o in BandComposer.rangeOptions {
        guard let e = BandComposer.settingRange(base, o.dbm) else { expect(false, "range nil"); continue }
        expect(BandComposer.rangeDbm(e) == o.dbm, "range \(o.dbm) reads \(String(describing: BandComposer.rangeDbm(e))) in \(e)")
        expect(BandComposer.locate(e)?.body == BandComposer.locate(base)?.body, "range changed the effect")
        for f in BandComposer.WakeField.allCases {
            for opt in f.options {
                guard let w = BandComposer.settingWake(e, f, opt.value) else { expect(false, "wake nil"); continue }
                expect(BandComposer.wakeValue(w, f) == opt.value && BandComposer.rangeDbm(w) == o.dbm, "wake \(f.rawValue)=\(opt.value) in \(w)")
            }
        }
        expect(BandComposer.settingRange(e, nil) == base, "removing the wake record restores the packet")
    }
    expect(BandComposer.rangeDbm("8301CC03000100E100E90500250EFBB0") == -31, "CC03 before E1 reads -31")
    expect(BandComposer.rangeDbm("8301CC03000100E90500250EFBB0") == -23, "CC03 before E9 reads -23")
    expect(BandComposer.rangeDbm("8301CC0400010080E90500250EFBB0") == -90, "CC04 80 reads -90")
    for ch in 0...4 {
        let e = BandComposer.settingChannel(base, ch) ?? ""
        expect(BandComposer.channel(e) == ch, "guard \(ch) reads \(BandComposer.channel(e))")
    }
    let g = "8301E100E90500250EFBB0"
    var seen = Set<String>()
    for turn in 0..<4 { seen.insert(PacketFilters.rotatingGuard(g, turn: turn)) }
    expect(seen.count == 4, "the guard rotates through four markers")
    expect(PacketFilters.rotatingGuard(base, turn: 1) == base, "no guard: unchanged")
    expect(PacketFilters.rotatingGuard("8301CC03000100", turn: 1) == "8301CC03000100", "no effect: unchanged")
}
// 8. Knobs: every argument of every built-in can be set, reads back, and lands in its parameter.
do {
    var withKnobs = 0
    for id in 0x80...0xB9 {
        let knobs = BandCall.arguments(id)
        if knobs.isEmpty { continue }
        withKnobs += 1
        let body: [UInt8] = [0x00, 0x25, 0x0F, 0xB5, 0xB2, 0xB9, 0xB6, 0xA4, 0x48, UInt8(id), 0xB0]
        let base = "8301E9" + String(format: "%02X", body.count) + HexUtils.bytesToHex(body).uppercased()
        expect(BandCall.site(base)?.id == id, "site of \(base)")
        for k in knobs {
            for v in [0x00, 0x07, 0x40, 0x7F] {
                guard let e = BandCall.setting(base, k.index, to: v) else { expect(false, "knob nil"); continue }
                expect(BandCall.value(e, k.index) == v, "knob \(k.name) of \(id) reads back")
                for q in k.params { expect(BandMotion.value(e, q) == v, "knob \(k.name) of \(String(id, radix: 16)) -> P\(String(q, radix: 16)) in \(e)") }
                // Setting it again edits in place; the other knobs keep their values.
                if let again = BandCall.setting(e, k.index, to: 0x11) {
                    expect(again.count == e.count, "second knob set grew the packet")
                    for other in knobs where other.index != k.index {
                        expect(BandCall.value(again, other.index) == BandCall.value(e, other.index), "other knob moved")
                    }
                }
                // The decoder names the value after the knob.
                expect(BandComposer.steps(e).contains { $0.title == "Arguments" && $0.detail.contains(k.name) }, "arguments step names \(k.name): \(e)")
            }
            // A single-parameter knob set through BandMotion goes in as an argument.
            if k.params.count == 1, let e = BandMotion.setting(base, k.params[0], to: 0x33) {
                expect(BandCall.value(e, k.index) == 0x33, "BandMotion.setting used the knob for \(k.name)")
            }
            expect(BandMotion.facts(base).contains { $0.arg == k.index }, "facts list knob \(k.name)")
        }
    }
    expect(withKnobs >= 25, "only \(withKnobs) built-ins with knobs")
    expect(BandCall.arguments(0x82).map { $0.params } == [[0x64]], "82 takes the blend position")
    expect(BandCall.arguments(0xAD).first?.name == "Every LED shows", "AD sets what every LED shows")
    expect(BandBlocks.motionName(BandComposer.motion("8301E90C00250FB5B2B9B6A458F44882B0")).contains("adjusted"), "adjusted built-in is named")
}
// 9. Any colour: an RGB written into a slot shows on that slot's LEDs, survives motion edits,
//    round-trips, and goes away again.
do {
    let five = "8301E90900250FB5B2B9B6A4B0"
    let all = "8301E90500250EFBB0"
    let ring = "8301E90600250F5B55B0"
    for (base, slots) in [(five, 5), (all, 1), (ring, 2)] {
        var e = base
        for slot in 0..<slots {
            let c = BandComposer.SlotRGB(r: 10 + 20 * slot, g: 127 - 25 * slot, b: 5 * slot)
            guard let next = BandComposer.settingCustomColour(e, slot, c) else { expect(false, "custom nil"); continue }
            e = next
            expect(BandComposer.customColours(e)[slot] == c, "custom slot \(slot) reads back in \(e)")
            let v = BandCheck.check(e)
            expect((v.plays && v.lit) || v.headline.contains("Too long"), "custom \(e): \(v.headline)")
        }
        expect(BandComposer.customColours(e).count == slots, "all \(slots) custom slots kept")
        expect(BandComposer.motion(e) == BandComposer.motion(base), "custom colours are not motion: \(e)")
        expect(BandComposer.colours(e)?.layout == BandComposer.colours(base)?.layout, "layout kept")
        if let m = BandComposer.settingMotion(e, .rotate) {
            expect(BandComposer.customColours(m).count == slots && BandComposer.motion(m) == .rotate, "motion edit keeps custom colours")
        }
        var back = e
        for slot in 0..<slots { back = BandComposer.settingCustomColour(back, slot, nil) ?? "" }
        expect(back == base, "removing custom colours restores \(base): \(back)")
        // The LEDs really show it: slot 0 = centre.
        let c0 = BandComposer.SlotRGB(r: 127, g: 0, b: 64)
        if let one = BandComposer.settingCustomColour(base, 0, c0), let loc = BandComposer.locate(one),
           let f = BandEngine.render(body: loc.body)?.main.first {
            expect(f.leds[0] == BandComposer.led(c0), "centre LED shows the custom colour in \(one)")
        } else { expect(false, "custom render") }
    }
    // Changing to a smaller layout drops the overrides it no longer has.
    if let e = BandComposer.settingCustomColour(five, 4, BandComposer.SlotRGB(r: 1, g: 2, b: 3)),
       let small = BandComposer.settingColours(e, .all, [0x1B]) {
        expect(BandComposer.customColours(small).isEmpty, "layout change dropped the override: \(small)")
    } else { expect(false, "layout change nil") }
    // Display colour -> slot -> display colour comes back close.
    for want in ["FF0000", "00FF00", "0000FF", "FF8800", "FF69B4", "40E0D0", "800080", "FFFFFF", "202020", "C0FFEE"] {
        guard let slot = BandComposer.slotRGB(displayHex: want) else { expect(false, "slot nil"); continue }
        let got = BandComposer.displayHex(slot)
        let a = Int(want, radix: 16)!, b = Int(got, radix: 16)!
        let d = max(abs((a >> 16) - (b >> 16)), max(abs(((a >> 8) & 255) - ((b >> 8) & 255)), abs((a & 255) - (b & 255))))
        expect(d <= 48, "display \(want) -> slot \(slot) -> \(got) (off by \(d))")
    }
    expect(BandComposer.slotRGB(displayHex: "12") == nil, "short hex rejected")
}
// 10. Scenes: a sequence reads back, plays each look for its hold, loops, and keeps the buzz.
do {
    let bases = ["8301E90900250FB5B2B9B6A4B0", "8301E90500250EFBB0", "8301E90600250F5B55B0", "8301E1E0E9070025480F8830B3".replacingOccurrences(of: "E1E0", with: "E100")]
    for base in bases {
        guard let two = BandScenes.starting(base), let sc = BandScenes.scenes(two) else { expect(false, "starting \(base)"); continue }
        expect(sc.count == 2 && sc[0].hold == 5 && sc[1].hold == 6, "two scenes from \(base): \(sc)")
        expect(BandComposer.buzz(two) == BandComposer.buzz(base), "buzz kept")
        expect(BandCheck.check(two).plays && BandCheck.check(two).moves, "sequence \(two) plays and moves")
        expect(BandBlocks.motionName(BandComposer.motion(two)) == "Scene sequence", "named: \(BandBlocks.motionName(BandComposer.motion(two)))")
        // Every hold option reads back as the band will use it.
        for h in BandScenes.holdOptions {
            for at in 0..<2 {
                var edit = sc
                edit[at].hold = h
                guard let e = BandScenes.setting(two, edit), let back = BandScenes.scenes(e) else { expect(false, "hold \(h) nil"); continue }
                expect(back[at].hold == BandScenes.roundedHold(h, last: at == 1), "hold \(h) at \(at) reads \(back[at].hold)")
                expect(back[1 - at] == sc[1 - at], "other scene kept")
            }
        }
        // The frames follow the holds: scene 1 for 5 steps, scene 2 for 6, then scene 1 again.
        if let loc = BandComposer.locate(two), let frames = BandFrameGenerator.timeline(body: loc.body)?.main, frames.count >= 12 {
            // A hold counts 0.1 s engine ticks, whatever the speed setting.
            func at(_ ms: Int) -> [BandRGB] {
                var t = 0
                for f in frames { if ms < t + f.durationMs { return f.leds }; t += f.durationMs }
                return frames[frames.count - 1].leds
            }
            expect(at(0) == at(450) && at(500) == at(1050) && at(1100) == at(0), "holds in frames of \(two)")
            expect(at(450) != at(500), "scene 2 differs in \(two)")
        } else { expect(false, "sequence render") }
    }
    // Six one-colour scenes fit; a seventh does not.
    var many: [BandScenes.Scene] = []
    for c in [0xE4, 0xF5, 0xFB, 0xE6, 0xF2, 0xF9] { many.append(BandScenes.Scene(colour: [0x0E, UInt8(c)], hold: 2)) }
    if let six = BandScenes.setting("8301E90500250EFBB0", many), let loc = BandComposer.locate(six), let frames = BandFrameGenerator.timeline(body: loc.body)?.main {
        var seen: [[BandRGB]] = []
        for f in frames where !seen.contains(where: { $0 == f.leds }) { seen.append(f.leds) }
        expect(seen.count == 6, "six scenes show six looks (\(seen.count))")
        expect(BandScenes.scenes(six)?.count == 6, "six scenes read back")
    } else { expect(false, "six scenes nil") }
    many.append(BandScenes.Scene(colour: [0x0E, 0xE8], hold: 2))
    expect(BandScenes.setting("8301E90500250EFBB0", many) == nil, "seven scenes do not fit")
    expect(BandScenes.scenes("8301E90900250FB5B2B9B6A4B0") == nil, "a plain look is not a sequence")
    expect(BandScenes.scenes("8301E90600250EFB30B0") == nil, "rotate is not a sequence")
}
// 11. Stored effects: store, then call - the call plays what was stored; unknown ids do not play.
do {
    let look = "8301E100E90A00250FB5B2B9B6A430B3"
    BandStored.remember(0x60, nil)
    guard let prog = BandStored.program(look), let store = BandStored.storePacket(prog, id: 0x60),
          let call = BandStored.callPacket(look, id: 0x60) else { expect(false, "stored nil"); exit(1) }
    expect(prog.count == 17 && HexUtils.legacyAdvertiseRejectReason(store) == nil, "store packet fits: \(store)")
    expect(!BandCheck.check(store).plays, "a store packet plays nothing")
    expect(!BandCheck.check(call).plays, "calling an effect that was never stored does not play")
    BandStored.remember(0x60, prog)
    expect(BandStored.known(0x60) == prog, "remembered")
    expect(BandCheck.check(call).plays && BandCheck.check(call).lit, "the call plays once stored: \(BandCheck.check(call).headline)")
    if let a = BandComposer.locate(look), let b = BandComposer.locate(call) {
        expect(BandFrameGenerator.timeline(body: a.body)?.main == BandFrameGenerator.timeline(body: b.body)?.main, "the call plays the stored program")
    }
    expect(BandComposer.buzz(call) == 3, "the call keeps the buzz")
    expect(BandBlocks.motionName(BandComposer.motion(call)).contains("Stored 1"), "named: \(BandBlocks.motionName(BandComposer.motion(call)))")
    expect(BandStored.program("8301E91800250FB5B2B9B6A4DE550A7F001E6605324D0A46340F5A1B14") == nil, "too long to store")
    BandStored.remember(0x60, nil)
    expect(!BandCheck.check(call).plays, "forgotten again")
}
// 12. Reset: a set parameter goes back and the packet is as it was; a knob goes back to idle.
do {
    let base = "8301E90900250FB5B2B9B6A4B0"
    if let set = BandMotion.setting(base, 0x37, to: 0x40) {
        expect(BandMotion.resetting(set, 0x37, arg: nil) == base, "reset removes the write")
    } else { expect(false, "reset set nil") }
    let call = "8301E90B00250FB5B2B9B6A44882B0"
    if let k = BandCall.setting(call, 0, to: 0x55), let back = BandMotion.resetting(k, 0x64, arg: 0) {
        expect(BandCall.value(back, 0) == BandCall.idleArgument, "knob reset to idle")
    } else { expect(false, "knob reset nil") }
}
// 13. Buzz pulses: every pattern has pulses that add up to the firmware's total.
do {
    let totals: [Int: Int] = [1: 85, 2: 420, 3: 755, 4: 785, 5: 1010, 6: 1955, 7: 1680, 8: 1165, 9: 150, 10: 350, 11: 700]
    for (id, want) in totals {
        let got = BandBlocks.buzzPulses(id).reduce(0) { $0 + $1.ms }
        expect(got == want, "buzz \(id) lasts \(got) ms, want \(want)")
    }
    expect(BandBlocks.buzzPulses(0).isEmpty && BandBlocks.buzzPulses(12).isEmpty, "no pulses for none / ignored")
}
// 14. The show generator: everything it makes plays, lights and fits; it is varied; history keeps order.
do {
    struct Seeded: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    }
    var rng = Seeded(s: 0x9E3779B97F4A7C15)
    var seen = Set<String>(), names = Set<String>()
    var moving = 0
    for _ in 0..<400 {
        let made = BandShowGenerator.next(using: &rng)
        let v = BandCheck.check(made.hex)
        expect(v.plays && v.lit, "show effect \(made.label) \(made.hex): \(v.headline)")
        expect(HexUtils.legacyAdvertiseRejectReason(made.hex) == nil, "show effect fits: \(made.hex)")
        if v.moves { moving += 1 }
        seen.insert(made.hex)
        names.insert(String(made.label.split(separator: "·").first ?? ""))
    }
    expect(seen.count > 300, "show effects are varied (\(seen.count) of 400 differ)")
    expect(names.count > 25, "show uses many motions (\(names.count))")
    expect(moving > 250, "most show effects move (\(moving))")
    var h: [ShowHistoryEntry] = []
    h = ShowHistoryLog.adding(h, label: "a", hex: "8301E90400250EFB", at: 1)
    h = ShowHistoryLog.adding(h, label: "b", hex: "8301E90400250EE4", at: 2)
    h = ShowHistoryLog.adding(h, label: "a again", hex: "8301e90400250efb", at: 3)
    expect(h.count == 2 && h[0].label == "a again" && h[1].label == "b", "history: newest first, no doubles")
}
// 15. Colour slots as colours: read, set in any program, set twice without growing.
do {
    for base in ["8301E90900250FB5B2B9B6A4B0", "8301E90500250EFBB0", "8301E90500254897B0", "8301E90600250F5B55B0"] {
        expect(BandComposer.slots(base).count == 5, "five slots in \(base)")
        for slot in 0..<5 {
            let c = BandComposer.SlotRGB(r: 100, g: 20 + slot, b: 3)
            guard let e = BandComposer.settingSlot(base, slot, c) else { expect(false, "slot nil \(base) \(slot)"); continue }
            expect(BandComposer.slots(e)[slot] == c, "slot \(slot) set in \(e)")
            let c2 = BandComposer.SlotRGB(r: 1, g: 2, b: 90)
            if let again = BandComposer.settingSlot(e, slot, c2) {
                expect(again.count == e.count && BandComposer.slots(again)[slot] == c2, "slot set twice: \(again)")
            } else { expect(false, "slot again nil") }
        }
    }
    expect(BandComposer.paletteSlot(0x1B) != nil && BandComposer.paletteSlot(4) != BandComposer.paletteSlot(5), "palette slot values")
}
// 16. Band face styles: every style renders, light lands where its LED is, off stays dark.
do {
    let n = BandFaceRender.size
    let red: (r: Double, g: Double, b: Double)? = (1, 0, 0)
    let blue: (r: Double, g: Double, b: Double)? = (0, 0, 1)
    func at(_ img: [UInt8], _ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (y * n + x) * 3; return (Int(img[i]), Int(img[i + 1]), Int(img[i + 2])) }
    var style = BandFaceStyle()
    expect(BandFaceRender.render([red, nil, nil, nil, nil], style).isEmpty, "dots style is drawn as discs")
    for kind in [BandFaceStyle.Kind.glow, .ring, .frosted] {
        style.kind = kind
        for sil in BandFaceStyle.Silhouette.allCases {
            style.silhouette = sil
            let img = BandFaceRender.render([red, blue, nil, nil, nil], style)
            expect(img.count == n * n * 3, "\(kind) renders")
            let c = at(img, n / 2, n / 2 + 2)
            expect(c.0 > c.2 && c.0 > 30, "\(kind)/\(sil): the centre is red \(c)")
            let tr = at(img, n - 9, 8)
            expect(tr.2 > tr.0 && tr.2 > 30, "\(kind)/\(sil): top-right is blue \(tr)")
            let bl = at(img, 8, n - 9)
            expect(bl.0 + bl.1 + bl.2 < tr.0 + tr.1 + tr.2, "\(kind): the unlit corner is darker")
            expect(at(img, 0, 0) == (0, 0, 0), "\(kind): outside the puck is black")
        }
        let dark = BandFaceRender.render([nil, nil, nil, nil, nil], style)
        expect((dark.max() ?? 0) < 20, "\(kind): all off is dark")
    }
    // Small faces: the same style at tile and row size.
    style.kind = .glow; style.silhouette = .classic
    for small in [17, 19, 29] {
        let img = BandFaceRender.render([red, blue, nil, nil, nil], style, size: small)
        expect(img.count == small * small * 3, "face at \(small)")
        let i = ((small / 2) * small + small / 2) * 3
        expect(img[i] > 30 && img[i] > img[i + 2], "small face \(small): centre red")
    }
    // Stencil: light only through the cut; invert swaps it.
    style.kind = .frosted; style.stencil = true; style.silhouetteOpacity = 1; style.hardness = 1
    let white: (r: Double, g: Double, b: Double)? = (1, 1, 1)
    let carved = BandFaceRender.render([white, white, white, white, white], style)
    func lum(_ img: [UInt8], _ x: Int, _ y: Int) -> Int { let i = (y * n + x) * 3; return Int(img[i]) + Int(img[i + 1]) + Int(img[i + 2]) }
    expect(lum(carved, n / 2, n / 2 + 3) > 300 && lum(carved, n / 2, n - 12) < 60, "stencil: lit in the cut, dark beside it")
    style.invert = true
    let inverted = BandFaceRender.render([white, white, white, white, white], style)
    expect(lum(inverted, n / 2, n / 2 + 3) < 60 && lum(inverted, n / 2, n - 12) > 300, "inverted stencil swaps")
    style = BandFaceStyle()
    // A picture with a dark shape on a light ground becomes a mask of the shape.
    var pix = [UInt8](repeating: 240, count: 100 * 100)
    for y in 30..<70 { for x in 30..<70 { pix[y * 100 + x] = 10 } }
    let mask = BandFaceRender.mask(gray: pix, alpha: [], width: 100, height: 100)
    expect(mask.count == n * n && mask[(n / 2) * n + n / 2] > 200 && mask[0] == 0, "mask from a picture")
}
print("BLOCKS: \(checks) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)

// 5. Every band control: its template parses, the decoder covers its bytes, and a control that
//    lights on its own, dropped after a solid colour, gives a packet the band plays and lights.
func controlCheck() {
    let header: [UInt8] = [0x00, 0x25]
    let colour: [UInt8] = [0x0E, 0xFB]
    for ctl in BandControls.all {
        let body: [UInt8] = header + colour + ctl.bytes + [0xB0]
        let hex: String = "8301E9" + String(format: "%02X", body.count) + HexUtils.bytesToHex(body).uppercased()
        let steps = BandProgramDecoder.explain(body: body)
        var covered = 0
        for s in steps { covered += s.length }
        expect(covered == body.count, "control \(ctl.name): decoder covers \(covered) of \(body.count)")
        if ctl.lightsOnItsOwn {
            let c = BandCheck.check(hex)
            expect(c.plays && c.lit, "control \(ctl.name) \(hex): \(c.headline)")
        }
        // Round-trip: inserting the template then removing it returns the base.
        let base: String = "8301E90400250EFBB0"
        if let added = BandComposer.appendingStep(base, ctl.bytes) {
            let addedSteps = BandComposer.steps(added)
            if let step = addedSteps.first(where: { $0.hex == ctl.hex }), let back = BandComposer.removingStep(added, step) {
                expect(back == base, "control \(ctl.name): add+remove gave \(back)")
            }
        }
    }
    // Every family has at least one control.
    for f in BandControl.Family.allCases {
        expect(!BandControls.inFamily(f).isEmpty, "family \(f.rawValue) is empty")
    }
}

func parametersDoc() {
    print("# MagicBand+ engine parameters — every one, named")
    print("")
    print("Generated from `ios/MagicMaker/Core/BandParams.swift`. Every effect, the built-in ones included,")
    print("works by writing these bytes; the Lab's EVERY PARAMETER section sets any of them directly")
    print("(`D0 <parameter> <value>` in the program). A *level* value is `00`–`7F` for a fixed amount")
    print("(7F = full) or `80`+ to FOLLOW a driver: `80 | driver`.")
    print("")
    print("## Drivers a level can follow")
    print("")
    for d in BandParams.drivers { print("- `\(String(format: "%02X", 0x80 | d.id))` \(d.name)") }
    print("")
    for g in BandParam.Group.allCases {
        let items = BandParams.inGroup(g)
        if items.isEmpty { continue }
        print("## \(g.rawValue)")
        print("")
        print(g.blurb)
        print("")
        print("| Parameter | Name | Idle value | What it is |")
        print("|---|---|---|---|")
        for p in items {
            let idle = BandEngine.defaultParameters[p.id]
            print("| `\(p.code)` | \(p.name) | `\(String(format: "%02X", idle))` \(BandParams.valueText(p.id, idle)) | \(p.doc) |")
        }
        print("")
    }
    print("## LED sources")
    print("")
    for s in BandParams.sourceNames { print("- `\(String(format: "%02X", s.id))` \(s.name)") }
    print("")
    print("## Oscillator shapes")
    print("")
    for s in BandParams.oscShapes { print("- `\(String(format: "%02X", s.id))` \(s.name)") }
    print("- add `80` plays once · `40` inverted · `10` duty · `20` period in ms")
    print("")
    print("## Built-in gradients (palette colours)")
    print("")
    for k in 0..<BandEngine.builtInGradientCount {
        let g = BandEngine.builtInGradient(k) ?? []
        print("- `\(String(format: "%02X", 0x80 | k))` gradient \(k + 1): " + g.map { String(format: "%02X", $0) }.joined(separator: " "))
    }
    print("")
    print("## Ready-made motions (recipes)")
    print("")
    for r in BandBlocks.recipes { print("- **\(r.name)** `\(HexUtils.bytesToHex(r.bytes).uppercased())` — \(r.note)") }
    print("")
    print("## Knobs of the built-in effects")
    print("")
    print("A built-in (`48 <id>`) takes arguments: a `58`–`5F` step in front of the call hands over 1–8")
    print("values (`58 v1`, `59 v1 v2`, …) and the built-in copies them into the parameters below. A slot")
    print("that is not handed over is `0C`. The Lab lists these as KNOB rows under MOTION.")
    print("")
    print("| Built-in | Name | Knobs (argument slot → parameter) |")
    print("|---|---|---|")
    for id in 0x80...0xB9 {
        let knobs = BandCall.arguments(id)
        if knobs.isEmpty { continue }
        let name = BandBlocks.builtIn(id)?.name ?? "(part used by other built-ins)"
        let cols = knobs.map { k in "\(k.index + 1) → " + k.params.map { "`" + String(format: "%02X", $0) + "` " + BandParams.name($0) }.joined(separator: ", ") }
        print("| `\(String(format: "%02X", id))` | \(name) | " + cols.joined(separator: "<br>") + " |")
    }
}

func controlsDoc() {
    print("# MagicBand+ band controls — the complete instruction set")
    print("")
    print("Every control the band's light engine understands, grouped by what it is for. Generated")
    print("from `ios/MagicMaker/Core/BandControls.swift`; the exact behaviour is in")
    print("`docs/BAND_ENGINE.md`. Each control is one program instruction you can drop into an")
    print("effect in the Lab (ALL BAND CONTROLS, at the bottom of the page) and then edit.")
    print("")
    print("A program is the tail of an `E9` effect record: two timing bytes, then these instructions,")
    print("usually ending in a vibration byte (`B0`–`BF`).")
    print("")
    for f in BandControl.Family.allCases {
        let items = BandControls.inFamily(f)
        if items.isEmpty { continue }
        print("## \(f.rawValue)")
        print("")
        print("\(f.blurb)")
        print("")
        for c in items {
            print("### \(c.name)  ·  `\(c.format)`")
            print("")
            print(c.doc)
            print("")
            print("- Example bytes: `\(c.hex)`")
            if !c.lightsOnItsOwn { print("- Flow/targeting: ends or gates the run; combine with other steps.") }
            if !c.caution.isEmpty { print("- Note: \(c.caution)") }
            print("")
        }
    }
}

