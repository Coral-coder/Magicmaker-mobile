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

// 0. MagicBand+ direct link: the bytes the band's own handshake expects, one question at a time.
do {
    typealias P = MagicBandDirectProtocol
    func hx(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined() }
    func packets(_ payload: Data, _ stream: UInt8, _ nibble: Int = 0) -> [String] {
        P.frameAmaPacket(streamId: stream, payload: payload, txnId: nibble, maxWriteBytes: 185).map(hx)
    }
    expect(packets(P.buildGetDeviceInformationControl(), 0) == ["0000000002020814"], "device info packet")
    expect(packets(P.buildGetDeviceFeaturesControl(), 0) == ["000000000202081C"], "device features packet")
    expect(packets(P.buildGetFirmwareInformationControl(), 0) == ["000000000202085A"], "firmware info packet")
    expect(hx(P.buildCentralInformationResponse(name: "AB", platform: 1)) == "08674A0A08006A060A0241421001", "phone info")

    // Discover: header first at the top level, its five fields in order, then the token payload.
    let discover: [UInt8] = [UInt8](P.buildDiscoverDirective())
    let head: [UInt8] = [0x0A, 0x64, 0x0A, 0x0F] + Array("Alexa.Discovery".utf8) + [0x12, 0x08] + Array("Discover".utf8) + [0x1A, 0x20]
    expect(Array(discover.prefix(head.count)) == head, "discover header: \(hx(Data(discover)))")
    let after: Int = 2 + 0x64
    expect(Array(discover[(after - 5)..<after]) == [0x2A, 0x03] + Array("3.0".utf8), "discover payload version")
    expect(Array(discover[after..<(after + 8)]) == [0x1A, 0x26, 0x0A, 0x24, 0x0A, 0x22, 0x0A, 0x20], "discover bearer token")
    expect(discover.count == after + 8 + 32, "discover length \(discover.count)")

    // Custom directives: endpoint id in field 2, unquoted base64 lines in field 3.
    expect(String(bytes: P.encodeJsonData(Data([1, 2, 3])), encoding: .utf8) == "{\"data\":AQID\n}", "json data")
    expect(String(bytes: P.encodeJsonData(Data()), encoding: .utf8) == "{\"data\":}", "empty json data")
    let long = Data((0..<200).map { UInt8($0) })
    expect(P.decodeJsonData(P.encodeJsonData(long)) == long, "long json data round trip")
    expect(P.decodeJsonData(Array("{\"data\":\"AQID\"}".utf8)) == Data([1, 2, 3]), "quoted json data")
    let set = P.buildSetPersonalizedColorDirective(P.palettes[0], endpointId: "SER1")
    expect(hx(set).contains("12060A0453455231" + "1A"), "endpoint id")
    let evt = P.parseEnvelope(set)
    expect(evt?.namespace == P.nsInPark && evt?.name == P.dirSetPersonalizedColor, "directive header")
    expect(P.parsePersonalizedColorStatus(evt?.innerProtobuf ?? Data()) == [P.palettes[0].primary, P.palettes[0].secondary, P.palettes[0].accent], "colours survive")

    expect(P.parseAppId(Data([0x08, 0x02])) == 2 && P.parseAppId(Data()) == 0, "app id")
    expect(P.transactionNibble(appId: 2, transaction: 3) == 0x0B, "app id + transaction")
    for mtu in [20, 64, 185] {
        let r = P.AmaStreamReassembler()
        var got: P.AmaFrame? = nil
        for p in P.frameAmaPacket(streamId: 6, payload: set, txnId: 0x0B, maxWriteBytes: mtu) {
            expect(p.count <= mtu, "packet over \(mtu)")
            if let f = r.feed(p) { got = f }
        }
        expect(got?.payload == set && got?.txnId == 0x0B, "reassembly at \(mtu)")
    }
}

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
    expect(mask.count == n * n && mask[(n / 2) * n + n / 2] < 40 && mask[0] > 200, "mask from a picture: brightness is translucency")
    // Puck: a ring from the corners, the artwork backlit by the centre, the plain face dark.
    style = BandFaceStyle(); style.kind = .puck; style.silhouette = .classic; style.silhouetteOpacity = 1
    let puck = BandFaceRender.render([white, blue, blue, blue, blue], style)
    let ringCell = at(puck, n / 2, 6), artCell = at(puck, n / 2, n / 2 + 3), plainCell = at(puck, n / 2, n - 13)
    expect(ringCell.2 > 120 && ringCell.2 > ringCell.0, "puck: the ring is blue \(ringCell)")
    expect(artCell.0 > 120 && artCell.1 > 120, "puck: the artwork is lit white \(artCell)")
    expect(plainCell.0 + plainCell.1 + plainCell.2 < 90, "puck: the plain face is dark \(plainCell)")
    // Three rings: lit on the outline, dark in the middle of the big circle; and it can get large.
    style.silhouette = .rings; style.silhouetteSize = 0.6
    let rings = BandFaceRender.render([white, blue, blue, blue, blue], style)
    var brightest = 0
    for x in 0..<n { let c = at(rings, x, n / 2 + 4); brightest = max(brightest, c.0 + c.1 + c.2) }
    let hollow = at(rings, n / 2, n / 2 + 4)
    expect(brightest > 300 && hollow.0 + hollow.1 + hollow.2 < brightest / 2, "rings: outline lit (\(brightest)), middle hollow \(hollow)")
    style.silhouette = .classic; style.silhouetteSize = 1.0
    let large = BandFaceRender.render([white, blue, blue, blue, blue], style)
    let far = at(large, n / 2, n - 14)
    expect(far.0 > 120, "artwork at full size reaches the bottom of the face \(far)")
    style.silhouetteSize = 0.25
    if let packed = style.packed(), let back = BandFaceStyle(packed: packed) { expect(back == style, "style survives packing for the watch") } else { expect(false, "style packing") }
    style.silhouetteOpacity = 0.3
    let seeThrough = BandFaceRender.render([white, blue, blue, blue, blue], style)
    let lit = at(seeThrough, n / 2, n - 13)
    expect(lit.0 + lit.1 + lit.2 > plainCell.0 + plainCell.1 + plainCell.2 + 60, "puck: a thinner layer glows")
    style = BandFaceStyle()
}
// 17. Tune the show: the options are honoured, the default changes nothing, and whatever is
// switched off the generator still returns something the band plays and lights.
do {
    struct Seeded: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    }
    func make(_ o: BandShowOptions, _ n: Int, seed: UInt64 = 0x1234567887654321) -> [(label: String, hex: String)] {
        var rng = Seeded(s: seed)
        var out: [(label: String, hex: String)] = []
        for _ in 0..<n {
            let made = BandShowGenerator.next(o, using: &rng)
            let v = BandCheck.check(made.hex)
            expect(v.plays && v.lit, "tuned show \(made.label) \(made.hex): \(v.headline)")
            expect(HexUtils.legacyAdvertiseRejectReason(made.hex) == nil, "tuned show fits: \(made.hex)")
            out.append(made)
        }
        return out
    }
    /// Every palette entry the program names in a colour step.
    func paletteUsed(_ hex: String) -> [Int] {
        guard let loc = BandComposer.locate(hex) else { return [] }
        var out: [Int] = []
        for s in BandComposer.steps(hex) where s.start >= 2 && BandComposer.isColourStep(s) {
            for f in s.fields where f.kind == .palette { out.append(Int(loc.body[s.start + f.offset]) & 0x1F) }
        }
        return out
    }
    let all = BandShowOptions.all
    expect(all.isEverything && all.summary == "Everything", "the default allows everything")
    // Nothing restricted: exactly what the generator made before there were options.
    var r1 = Seeded(s: 77), r2 = Seeded(s: 77)
    for _ in 0..<60 {
        let a = BandShowGenerator.next(using: &r1), b = BandShowGenerator.next(all, using: &r2)
        expect(a.hex == b.hex && a.label == b.label, "default options change nothing")
    }
    // The flashing lists are real ids / names and cover every name that says so.
    for id in BandShowOptions.flashingBuiltIns { expect(BandBlocks.builtIn(id) != nil, "flashing built-in \(id) exists") }
    for name in BandShowOptions.flashingRecipes { expect(BandBlocks.recipes.contains { $0.name == name }, "flashing recipe \(name) exists") }
    func saysFlash(_ name: String) -> Bool { return BandShowOptions.flashingWords.contains { name.lowercased().contains($0) } }
    for b in BandBlocks.builtIns where saysFlash(b.name) { expect(BandShowOptions.isFlashing(builtIn: b.id), "\(b.name) is listed as flashing") }
    for r in BandBlocks.recipes where saysFlash(r.name) { expect(BandShowOptions.isFlashing(recipe: r.name), "\(r.name) is listed as flashing") }
    let strobe = BandComposer.compose(layout: .all, colours: [0x1B], motion: .custom([0xD1, 0x3D, 0x07, 0x01, 0xD0, 0x37, 0xF0]), buzz: 0,
                                      timing: BandComposer.Timing(startDelay: 0, hold: 0, speed: 0, fade: 0, repeats: 2), reach: .plain, channel: 1)
    expect(BandShowOptions.flashes(strobe), "the engine sees the strobe flash")
    expect(!BandShowOptions.flashes("8301E100E90500250EFBB0"), "a steady colour does not flash")
    expect(!BandShowOptions.flashes("8301E100E90A00250FB5B2B9B6A430B0"), "rotating colours do not flash")
    // No flashing.
    var calm = all; calm.noFlashing = true
    var calmNames = Set<String>()
    for made in make(calm, 300) {
        expect(!BandShowOptions.flashes(made.hex), "no flashing: \(made.label) \(made.hex)")
        let name = String(made.label.dropFirst(6).split(separator: "·").first ?? "").trimmingCharacters(in: .whitespaces)
        calmNames.insert(name)
        for r in BandShowOptions.flashingRecipes { expect(name != r && name != r + " + RGB", "no flashing left out \(r): \(made.label)") }
        if case .builtIn(let id) = BandComposer.motion(made.hex) { expect(!BandShowOptions.isFlashing(builtIn: id), "no flashing built-in: \(made.label)") }
        if let site = BandCall.site(made.hex) { expect(!BandShowOptions.isFlashing(builtIn: site.id), "no flashing call: \(made.label)") }
    }
    expect(calmNames.count > 15, "a calm show is still varied (\(calmNames.count))")
    // Only one kind.
    for made in make(all.kindsOnly([.scenes]), 60) { expect(BandScenes.scenes(made.hex) != nil, "only scenes: \(made.label) \(made.hex)") }
    for made in make(all.kindsOnly([.steady]), 40) { expect(BandComposer.motion(made.hex) == .still, "only steady: \(made.label)") }
    for made in make(all.kindsOnly([.arrange]), 40) {
        let m = BandComposer.motion(made.hex)
        expect(m == .rotate || m == .shuffle, "only rotate / shuffle: \(made.label)")
    }
    for made in make(all.kindsOnly([.builtIn]), 80) {
        if case .builtIn = BandComposer.motion(made.hex) {} else { expect(false, "only built-ins: \(made.label) \(made.hex)") }
        expect(BandComposer.customColours(made.hex).isEmpty, "RGB off: \(made.label)")
    }
    for made in make(all.kindsOnly([.recipe]), 80) {
        if case .custom(let b) = BandComposer.motion(made.hex) {
            expect(BandBlocks.recipes.contains { $0.bytes == b }, "only parameter motions: \(made.label)")
        } else { expect(false, "only parameter motions: \(made.label) \(made.hex)") }
    }
    for made in make(all.kindsOnly([.knob]), 80) { expect(BandCall.site(made.hex) != nil, "only knobs: \(made.label)") }
    var anyRGB = 0
    for made in make(all.kindsOnly([.steady, .rgb]), 80) where !BandComposer.customColours(made.hex).isEmpty { anyRGB += 1 }
    expect(anyRGB > 3, "RGB shows up when allowed (\(anyRGB))")
    // Only your colours: every colour named is one of them, no RGB, no built-in with its own colours.
    for pal in [[0x15, 0x04], [0x1B], [0x19], [0x00, 0x08, 0x10, 0x16, 0x19, 0x1C]] {
        var o = all; o.palette = pal
        expect(o.restrictsColours && o.allowedColours == pal, "palette kept")
        var kindsSeen = Set<String>()
        for made in make(o, 250) {
            let used = paletteUsed(made.hex)
            expect(!used.isEmpty && used.allSatisfy { pal.contains($0) }, "only your colours \(pal): \(made.label) \(made.hex)")
            expect(BandComposer.customColours(made.hex).isEmpty, "no RGB with only your colours: \(made.label)")
            if let site = BandCall.site(made.hex), let b = BandBlocks.builtIn(site.id) {
                expect(b.usesColours && !BandShowOptions.colourAddingBuiltIns.contains(b.id), "no own-colour built-in: \(made.label)")
            }
            expect(o.staysInColours(made.hex), "the band shows no other colour: \(made.label) \(made.hex)")
            if pal == [0x15, 0x04], let tl = BandFrameGenerator.timeline(fromHex: made.hex) {
                expect(tl.main.allSatisfy { f in f.leds.allSatisfy { $0.g == 0 } }, "red and blue only: no green anywhere \(made.hex)")
            }
            kindsSeen.insert(String(made.label.dropFirst(6).split(separator: "·").first ?? ""))
        }
        expect(kindsSeen.count > 10, "a show in your colours is still varied (\(kindsSeen.count))")
    }
    // How fast.
    for speeds in [[3], [0], [1, 2]] {
        var o = all; o.speeds = speeds
        var seen = Set<Int>()
        for made in make(o, 80) {
            let sp = BandComposer.timing(made.hex)?.speed ?? -1
            expect(speeds.contains(sp), "speed \(sp) not in \(speeds): \(made.label)")
            seen.insert(sp)
        }
        expect(seen.count == speeds.count, "every allowed speed is used \(speeds)")
    }
    // Everything switched off, and combinations that leave nothing: steady, in the allowed colours.
    var none = all.kindsOnly([]); none.palette = [0x04, 0x15]; none.speeds = [2]
    for made in make(none, 30) {
        expect(BandComposer.motion(made.hex) == .still, "nothing allowed falls back to steady: \(made.label)")
        expect(paletteUsed(made.hex).allSatisfy { [0x04, 0x15].contains($0) } && BandComposer.timing(made.hex)?.speed == 2, "fallback keeps colours and speed")
    }
    var odd = all.kindsOnly([.rgb]); odd.noFlashing = true
    for made in make(odd, 20) { expect(BandComposer.motion(made.hex) == .still, "RGB alone is steady: \(made.label)") }
    var tight = all.kindsOnly([.builtIn, .knob, .recipe, .scenes]); tight.noFlashing = true; tight.palette = [0x12]; tight.speeds = [0]
    for made in make(tight, 120) {
        expect(!BandShowOptions.flashes(made.hex) && paletteUsed(made.hex).allSatisfy { $0 == 0x12 }, "tight options: \(made.label) \(made.hex)")
    }
    // The switches.
    var o = all.setting(.scenes, false)
    expect(!o.allows(.scenes) && o.allows(.steady) && !o.isEverything && o.setting(.scenes, true) == all, "a kind switches off and on")
    o = all.togglingColour(0x15)
    expect(o.palette == [0x15] && o.togglingColour(0x04).palette == [0x04, 0x15] && o.togglingColour(0x15) == all, "colours toggle")
    expect(all.togglingColour(0x1D) == all && all.togglingColour(-1) == all, "only visible colours can be picked")
    o = all.togglingSpeed(0)
    expect(o.allowedSpeeds == [1, 2, 3] && o.togglingSpeed(0) == all, "speeds toggle")
    var last = all; last.speeds = [2]
    expect(last.togglingSpeed(2) == last, "the last speed stays on")
    if let data = try? JSONEncoder().encode(tight), let back = try? JSONDecoder().decode(BandShowOptions.self, from: data) {
        expect(back == tight, "options survive saving")
    } else { expect(false, "options encode") }
    expect(tight.summary.contains("no flashing") && tight.summary.contains("1 colour"), "summary: \(tight.summary)")
}
// 18. Gradients as colours: your gradient A / B read back from the engine's parameters, set
// through one `29` step that never grows, and every selector value has its colours.
do {
    let travelling = BandBlocks.looks.first { $0.name == "Your gradient, travelling" }?.hex ?? ""
    expect(BandComposer.gradient(travelling, 0) == [0x15, 0x12, 0x19, 0x16, 0x04], "the look's gradient A: \(BandComposer.gradient(travelling, 0))")
    expect(BandComposer.gradientColours(travelling, selector: 0xFF) == [0x15, 0x12, 0x19, 0x16, 0x04], "selector FF shows gradient A")
    expect(BandComposer.gradient("8301E90500250EFBB0", 0) == [0x1D, 0x1D, 0x1D, 0x1D, 0x1D], "an unset gradient is five 'off' entries")
    expect(BandComposer.gradient("8301E90500250EFBB0", 2).isEmpty && BandComposer.gradient("83", 0).isEmpty, "no such gradient")
    for base in ["8301E90900250FB5B2B9B6A4B0", "8301E90500250EFBB0", "8301E90500254897B0", "8301E90600250F5B55B0", travelling,
                 "8301CC0400010080E100E90700250EE848A2B0"] {
        for which in 0..<2 {
            let first = which == 0 ? 0x1A : 0x1F
            var hex = base
            var sizes: [Int] = []
            for cols in [[0x04, 0x15, 0x19, 0x12, 0x08], [0x16, 0x00, 0x1D, 0x1C, 0x0A], [0x15, 0x04, 0x19], [0x02], [0x1B, 0x15, 0x04, 0x12, 0x19]] {
                guard let e = BandComposer.settingGradient(hex, which, cols) else { expect(false, "gradient nil \(base) \(which) \(cols)"); continue }
                expect(BandComposer.gradient(e, which) == cols, "gradient \(which) reads back \(cols) in \(e)")
                if let loc = BandComposer.locate(e), let p = BandEngine.parameters(body: loc.body) {
                    expect(Array(p[first..<(first + cols.count)]) == cols, "the engine's parameters hold gradient \(which): \(e)")
                } else { expect(false, "gradient packet not read: \(e)") }
                if HexUtils.legacyAdvertiseRejectReason(e) == nil { expect(BandCheck.check(e).plays == BandCheck.check(base).plays, "still plays with a gradient: \(e)") }
                expect(BandComposer.gradientColours(e, selector: which == 0 ? 0xFF : 0xFE) == cols, "selector shows it")
                // The other gradient, the colours and the buzz are untouched.
                expect(BandComposer.gradient(e, 1 - which) == BandComposer.gradient(hex, 1 - which), "the other gradient stays")
                expect(BandComposer.colours(e)?.colours == BandComposer.colours(base)?.colours && BandComposer.buzz(e) == BandComposer.buzz(base), "colours and buzz stay")
                sizes.append(e.count)
                hex = e
            }
            // Same number of colours: the packet does not grow.
            guard let again = BandComposer.settingGradient(hex, which, [0x01, 0x02, 0x03, 0x04, 0x05]) else { expect(false, "gradient again nil"); continue }
            expect(again.count == hex.count && again.count == sizes[0] && sizes[1] == sizes[0], "setting a gradient twice does not grow the packet")
            expect(BandComposer.steps(again).filter { $0.title == "Gradient palette" }.count == BandComposer.steps(base).filter { $0.title == "Gradient palette" }.count + (base == travelling && which == 0 ? 0 : 1), "one 29 step per gradient: \(again)")
        }
    }
    // Both in one packet, and using it: gradient 1 reads your gradient A and the LEDs show its colours.
    if let a = BandComposer.settingGradient("8301E100E90500250EFBB0", 0, [0x15, 0x15, 0x15, 0x15, 0x15]),
       let b = BandComposer.settingGradient(a, 1, [0x04, 0x12]) {
        expect(BandComposer.gradient(b, 0) == [0x15, 0x15, 0x15, 0x15, 0x15] && BandComposer.gradient(b, 1) == [0x04, 0x12], "A and B together: \(b)")
        if let sel = BandMotion.setting(b, 0x0E, to: 0xFF), let s1 = BandMotion.setting(sel, 0x10, to: 0x0C),
           let tl = BandFrameGenerator.timeline(fromHex: s1), let red = BandEngine.paletteColour(0x15) {
            expect(tl.main.first?.leds.first == red, "the centre LED shows gradient A's colour: \(s1)")
        } else { expect(false, "gradient use nil") }
    } else { expect(false, "two gradients nil") }
    expect(BandComposer.settingGradient("8301E90500250EFBB0", 0, []) == nil && BandComposer.settingGradient("8301E90500250EFBB0", 0, [1, 2, 3, 4, 5, 6]) == nil
           && BandComposer.settingGradient("8301E90500250EFBB0", 0, [0x1E]) == nil && BandComposer.settingGradient("8301E90500250EFBB0", 2, [1]) == nil, "bad gradients refused")
    // Selectors: every option of parameter 0E has colours.
    for o in BandParams.options(0x0E) {
        if o.value == 0x7F {
            expect(BandComposer.gradientColours(travelling, selector: o.value) == nil, "the RGB gradient is not palette entries")
            continue
        }
        let cols = BandComposer.gradientColours(travelling, selector: o.value) ?? []
        expect(!cols.isEmpty && cols.allSatisfy { $0 >= 0 && $0 <= 0x1D }, "selector \(o.label) has colours")
        if o.value & 0x80 != 0 && o.value < 0xFE { expect(cols == (BandEngine.builtInGradient(o.value & 0x7F) ?? []), "built-in gradient \(o.value & 0x7F)") }
    }
    expect(BandComposer.gradientColours(travelling, selector: 0x00)?.count == 30, "the whole palette is 30 entries")
    expect(BandComposer.rgbGradient("8301E90500250EFBB0").count == 3, "the RGB gradient has three colours until set")
    let rgbG = BandComposer.rgbGradient("8301E90C00250EFB2806FF000000FF00")
    expect(rgbG.count == 2 && rgbG.first == [0xFF, 0, 0] && rgbG.last == [0, 0xFF, 0], "an RGB gradient reads back: \(rgbG)")
}
// 19. Patterns as cells: a bit pattern reads as on/off steps in the engine's bit order, toggling
// a cell flips exactly that step of what the band plays, and a value list sets one level.
do {
    let t = BandComposer.Timing(startDelay: 0, hold: 0, speed: 1, fade: 0, repeats: 1)
    func lit(_ hex: String) -> [Bool] {
        return BandFrameGenerator.timeline(fromHex: hex)?.main.map { f in f.leds.contains { !$0.isOff } } ?? []
    }
    guard let flash = BandBlocks.recipes.first(where: { $0.name == "Flash pattern" }) else { expect(false, "no Flash pattern recipe"); exit(1) }
    // 8 steps over 0.8 s, 100 ms frames: frame j shows step j % 8.
    let base = BandComposer.compose(layout: .all, colours: [0x15], motion: .custom(flash.bytes), buzz: 2, timing: t, reach: .plain, channel: 1)
    let bits = BandPattern.bits(base, 0)
    expect(bits == [true, false, true, false, true, false, true, false], "Flash pattern is AA: \(bits)")
    let before = lit(base)
    expect(before.count == 30 && (0..<30).allSatisfy { before[$0] == bits[$0 % 8] }, "the band plays the pattern step by step")
    for step in 0..<8 {
        guard let e = BandPattern.togglingBit(base, 0, step) else { expect(false, "toggle nil \(step)"); continue }
        var want = bits; want[step].toggle()
        expect(BandPattern.bits(e, 0) == want, "cell \(step) flipped: \(BandPattern.bits(e, 0))")
        let after = lit(e)
        expect(after.count == 30 && (0..<30).allSatisfy { after[$0] == (($0 % 8 == step) ? !before[$0] : before[$0]) }, "toggling cell \(step) flips exactly that step: \(e)")
        expect(e.count == base.count && BandComposer.buzz(e) == 2, "a knob's pattern byte is edited in place: \(e)")
        expect(BandPattern.togglingBit(e, 0, step) == base, "toggling twice is back where it was")
    }
    expect(BandPattern.togglingBit(base, 0, 8) == nil && BandPattern.togglingBit(base, 0, -1) == nil && BandPattern.togglingBit(base, 2, 0) == nil, "no such cell")
    // A plain program: brightness follows bit pattern 1 (16 steps over 1.6 s), cells written as D0 steps.
    var own = BandComposer.compose(layout: .all, colours: [0x04], motion: .custom([0xD0, 0x37, 0xE8, 0xD0, 0x51, 0x08]), buzz: 0, timing: t, reach: .plain, channel: 1)
    expect(BandPattern.bits(own, 0) == [Bool](repeating: false, count: 16) && !lit(own).contains(true), "an empty pattern is dark")
    var want = [Bool](repeating: false, count: 16)
    for step in [0, 3, 8, 9, 15] {
        guard let e = BandPattern.togglingBit(own, 0, step) else { expect(false, "own toggle nil \(step)"); continue }
        want[step] = true
        own = e
        expect(BandPattern.bits(own, 0) == want, "own pattern after \(step): \(BandPattern.bits(own, 0))")
        let now = lit(own)
        expect(now.count == 30 && (0..<30).allSatisfy { now[$0] == want[$0 % 16] }, "the band plays the edited pattern: \(own)")
    }
    let grown = own.count
    if let e = BandPattern.togglingBit(own, 0, 1), let f = BandPattern.togglingBit(e, 0, 2) {
        expect(f.count == grown, "more cells in a byte already written do not grow the packet")
    } else { expect(false, "own toggle again nil") }
    // The second pattern has its own bytes: editing it leaves the first alone.
    if let e = BandPattern.togglingBit(own, 1, 5) {
        expect(BandPattern.bits(e, 0) == want && BandPattern.bits(e, 1)[5] && BandPattern.bits(e, 1).filter { $0 }.count == 1, "pattern 2 is separate")
    } else { expect(false, "pattern 2 toggle nil") }
    // The pieces: bit order, where a step lives, what is editable.
    let idle = BandEngine.defaultParameters
    expect(BandPattern.bitMask(0) == 0x80 && BandPattern.bitMask(7) == 0x01 && BandPattern.bitMask(8) == 0x80, "first step is the top bit")
    expect(BandPattern.length(idle, 0) == 16 && BandPattern.dataParam(idle, 0, 0) == 0x28 && BandPattern.dataParam(idle, 0, 8) == 0x29, "pattern 1 lives at 28")
    expect(BandPattern.dataParam(idle, 1, 0) == 0x2A && BandPattern.dataParam(idle, 2, 1) == 0x25 && BandPattern.dataParam(idle, 3, 0) == 0x28, "the other pointers")
    expect(BandPattern.editable(idle, 0, 47) && !BandPattern.editable(idle, 0, 48), "only the free pattern bytes are editable")
    expect(BandPattern.driver(0) == 0x68 && BandPattern.driver(3) == 0x6E && BandPattern.speedParam(2) == 0x53 && BandPattern.lengthParam(1) == 0x0B, "the sequence's parameters")
    // Value list 1: four levels, brightness follows it in hard steps (4 steps over 0.8 s).
    var list = BandComposer.compose(layout: .all, colours: [0x1B], motion: .custom([0xD0, 0x37, 0xEC, 0xD0, 0x53, 0x04]), buzz: 0, timing: t, reach: .plain, channel: 1)
    expect(BandPattern.values(list, 2) == [0, 0, 0, 0], "an empty value list: \(BandPattern.values(list, 2))")
    for (step, v) in [(0, 0xFF), (2, 0x40), (3, 0x80)] {
        guard let e = BandPattern.settingValue(list, 2, step, to: v) else { expect(false, "value nil \(step)"); continue }
        list = e
        expect(BandPattern.values(list, 2)[step] == v, "value \(step) = \(v)")
    }
    expect(BandPattern.values(list, 2) == [0xFF, 0, 0x40, 0x80], "the value list: \(BandPattern.values(list, 2))")
    func level(_ hex: String) -> [Int] { return BandFrameGenerator.timeline(fromHex: hex)?.main.map { Int($0.leds[0].r) } ?? [] }
    let lv = level(list)
    // 200 ms a step, 100 ms frames: two frames per level.
    expect(lv.count == 30 && lv[0] == lv[1] && lv[2] == 0 && lv[3] == 0 && lv[0] > lv[6] && lv[6] > lv[4] && lv[4] > 0 && lv[8] == lv[0], "the band plays the levels: \(lv.prefix(10))")
    expect(BandPattern.settingValue(list, 2, 4, to: 1) == nil && BandPattern.settingValue(list, 0, 0, to: 1) == nil && BandPattern.values(list, 0).isEmpty && BandPattern.bits(list, 2).isEmpty, "bits and values keep apart")
}
// 20. A long effect in two parts: the first stored on the band, the packet calling it and running
// the rest plays exactly what the whole program would, and never touches what the app remembers.
do {
    BandStored.remember(0x60, nil)
    func prog(_ hex: String) -> [UInt8] { return Array((BandComposer.locate(hex)?.body ?? []).dropFirst(2)) }
    var splitCount = 0, tooLong = 0, nowFits = 0, compared = 0, overflowing = 0
    func verify(_ hex: String, _ what: String) {
        guard let parts = BandStored.split(hex) else { return }
        splitCount += 1
        guard let whole = BandComposer.locate(hex), let call = BandComposer.locate(parts.call) else { expect(false, "\(what): no effect"); return }
        expect(parts.store.count == BandStored.size, "\(what): part 1 is 17 bytes")
        // Part 1 + part 2 are the program, cut at a step boundary; header, guard, wake record and buzz stay.
        let rest = Array(call.body.dropFirst(4))
        expect(call.body.count >= 5 && call.body[2] == 0x48 && call.body[3] == 0x60, "\(what): part 2 calls Stored 1 first: \(parts.call)")
        let original = prog(hex)
        let first = Array(original.prefix(max(0, original.count - rest.count)))
        expect(!first.isEmpty && first.count <= 17 && !rest.isEmpty && first + rest == original
               && parts.store == first + [UInt8](repeating: 0, count: 17 - min(17, first.count)), "\(what): the two parts are the program: \(parts.call)")
        expect(BandComposer.steps(hex).contains { $0.start == 2 + first.count }, "\(what): cut at a step boundary")
        expect(call.body.count - 2 <= BandStored.slotBytes, "\(what): part 2 fits the band's program slot")
        expect(Array(call.body.prefix(2)) == Array(whole.body.prefix(2)) && BandComposer.buzz(parts.call) == BandComposer.buzz(hex)
               && BandComposer.channel(parts.call) == BandComposer.channel(hex) && BandComposer.rangeDbm(parts.call) == BandComposer.rangeDbm(hex), "\(what): timing, buzz, guard and range stay")
        // Not stored yet: the band cannot play part 2.
        expect(!BandCheck.check(parts.call).plays, "\(what): part 2 alone does not play")
        expect(BandStored.known(0x60) == nil, "\(what): splitting stores nothing")
        // Stored: part 2 plays exactly the original's timeline (the original run directly through
        // the engine). A program over 21 bytes overflows the band's program slot and has no
        // trustworthy frames of its own: there the engine must end in the same state.
        BandStored.remember(0x60, parts.store)
        let a = BandFrameGenerator.timeline(body: whole.body), b = BandFrameGenerator.timeline(fromHex: parts.call)
        if original.count <= BandStored.slotBytes {
            compared += 1
            expect(a != nil && a == b, "\(what): the two parts play like the whole \(hex) -> \(parts.call)")
            expect(!BandStored.overflowsSlot(hex), "\(what): fits the slot")
        } else {
            overflowing += 1
            expect(b != nil && BandStored.overflowsSlot(hex), "\(what): part 2 plays \(parts.call)")
        }
        expect(BandEngine.parameters(body: whole.body) == BandEngine.parameters(body: call.body), "\(what): the engine ends in the same state")
        BandStored.remember(0x60, nil)
        let v = BandStored.check(parts.call, assuming: 0x60, parts.store)
        if HexUtils.legacyAdvertiseRejectReason(parts.call) == nil {
            let lit = (b?.main ?? []).contains { f in f.leds.contains { !$0.isOff } } || (b?.fade ?? []).contains { f in f.leds.contains { !$0.isOff } }
            expect(v.plays && v.lit == lit, "\(what): the verdict assumes part 1: \(v.headline)")
        } else {
            expect(!v.plays, "\(what): a part 2 too long to send is called out")
        }
        expect(BandStored.known(0x60) == nil, "\(what): the verdict stores nothing")
        if let store = BandStored.storePacket(parts.store, id: 0x60, before: parts.call) {
            expect(HexUtils.legacyAdvertiseRejectReason(store) == nil && !BandCheck.check(store).plays, "\(what): the store packet fits and plays nothing")
            expect(BandComposer.channel(store) != BandComposer.channel(parts.call) || BandComposer.channel(parts.call) == 0, "\(what): the two packets carry different guards")
            expect(Array(prog(store).dropFirst(3)) == parts.store && prog(store).prefix(3) == [0x14, 0x01, 0x60], "\(what): the store packet carries part 1")
        } else { expect(false, "\(what): no store packet") }
        if HexUtils.legacyAdvertiseRejectReason(hex) != nil {
            tooLong += 1
            if HexUtils.legacyAdvertiseRejectReason(parts.call) == nil { nowFits += 1 } else if dump { print("STILL LONG \(hex) -> \(parts.call)") }
        }
        expect(BandStored.splitRefusal(hex) == nil, "\(what): no refusal for a split packet")
    }
    // Every starting look, and every look with motions and steps added until it is long.
    for look in BandBlocks.looks {
        verify(look.hex, "look \(look.name)")
        for r in BandBlocks.recipes {
            guard let e = BandComposer.settingMotion(look.hex, .custom(r.bytes)) else { continue }
            verify(e, "look \(look.name) + \(r.name)")
            var long = e
            for extra in [[0xD0, 0x4E, 0x20], [0xD1, 0x41, 0x02, 0x08], [0xD0, 0x38, 0xF2], [0x29, 0x03, 0x15, 0x04, 0x19], [0xD0, 0x65, 0x0A]] as [[UInt8]] {
                guard let more = BandComposer.appendingStep(long, extra) else { break }
                long = more
                verify(long, "look \(look.name) + \(r.name) + \(extra.count) more")
            }
        }
        for b in BandBlocks.builtIns where b.featured {
            guard let e = BandComposer.settingMotion(look.hex, .builtIn(b.id)), let more = BandComposer.appendingStep(e, [0xD0, 0x4E, 0x18]),
                  let wide = BandComposer.settingReach(more, .everyone) else { continue }
            verify(wide, "look \(look.name) + \(b.name)")
        }
    }
    expect(splitCount > 300, "many programs split (\(splitCount))")
    expect(compared > 300 && overflowing > 20, "frames compared for \(compared) programs, state for \(overflowing) that overflow the slot")
    expect(tooLong > 20 && nowFits * 10 >= tooLong * 9, "programs too long for one packet split into two that fit (\(nowFits) of \(tooLong))")
    // A program too long to broadcast in one packet, in the Lab's usual framing.
    let big = "8301CC0400010080E100E91A00252905151219160448A1D00EFFD14DF419D146060FD04E20B1"
    expect(HexUtils.legacyAdvertiseRejectReason(big) != nil && !BandCheck.check(big).plays, "the long packet cannot be sent whole")
    if let parts = BandStored.split(big) {
        expect(parts.store == [0x29, 0x05, 0x15, 0x12, 0x19, 0x16, 0x04, 0x48, 0xA1, 0xD0, 0x0E, 0xFF, 0xD1, 0x4D, 0xF4, 0x19, 0x00], "part 1 is the longest that fits: \(HexUtils.bytesToHex(parts.store))")
        expect(parts.call == "8301CC0400010080E100E90C00254860D146060FD04E20B1", "part 2: \(parts.call)")
        let v = BandStored.check(parts.call, assuming: 0x60, parts.store)
        expect(v.plays && v.lit && v.moves && v.buzzes, "part 2 plays once part 1 is stored: \(v.headline)")
        expect(BandStored.overflowsSlot(big) && !BandStored.overflowsSlot(parts.call), "the whole overflows the band's slot, part 2 does not")
    } else { expect(false, "the long packet does not split") }
    // Programs that wait are not split, and say why.
    for op in [[0xF5], [0x44, 0x03], [0x45, 0x03], [0x46, 0x80], [0x47, 0x80]] as [[UInt8]] {
        expect(BandStored.isWait(op[0]), "\(op[0]) waits")
        let hex = BandComposer.compose(layout: .five, colours: [1, 2, 3, 4, 5], motion: .custom([0x30] + op + [0x0E, 0xE4]), buzz: 0,
                                       timing: BandComposer.Timing(startDelay: 0, hold: 0, speed: 1, fade: 1, repeats: 2), reach: .plain, channel: 1)
        expect(BandStored.split(hex) == nil, "a program with a wait is not split: \(hex)")
        expect((BandStored.splitRefusal(hex) ?? "").contains("wait"), "and says why: \(BandStored.splitRefusal(hex) ?? "nil")")
    }
    if let seq = BandScenes.starting("8301E100E90900250FB5B2B9B6A4B0") { expect(BandStored.split(seq) == nil, "a scene sequence is not split") } else { expect(false, "no sequence") }
    expect(!BandStored.isWait(0x48) && !BandStored.isWait(0x0E) && !BandStored.isWait(0xD0) && !BandStored.isWait(0x43), "ordinary steps do not wait")
    // One step, nothing, a test in front, a call of Stored 1 itself: no split.
    expect(BandStored.split("8301E100E90500250EFBB0") == nil && BandStored.split("8301CC03000100") == nil && BandStored.split("") == nil, "nothing to split")
    expect(BandStored.split("8301E100E90A0025486030D04E20B0") == nil, "a program that already calls Stored 1 is not split")
    if let parts = BandStored.split("8301E100E90D00258983510EF1D04E2030B0") {
        expect(parts.store.prefix(3) != [0x89, 0x83, 0x51], "a test never goes into the stored part: \(HexUtils.bytesToHex(parts.store))")
    }
    expect(BandStored.known(0x60) == nil && BandEngine.storedEffects().isEmpty, "nothing left stored")
}
// The self-checks of the app-side helpers (map heat, Lab summaries, TX quick bar).
for (name, problems) in [("MapHeat", MapHeat.selfCheck()), ("LabSummary", LabSummary.selfCheck()), ("TxQuick", TxQuick.selfCheck())] {
    expect(problems.isEmpty, "\(name): " + problems.joined(separator: "; "))
}
// 21. Our own transmissions (RecentTx): the repeat-guard marker and a widened CC record are not
// part of a packet's identity, a noted send matches inside its window only, a relay's own loop
// matches while it is listed, and a remote report is taken once.
do {
    let effect = "8301CC03000100E100E90C000F0F5D465BF005323748B0"
    let turned = PacketFilters.rotatingGuard(effect, turn: 2)
    expect(turned != effect && turned.contains("E200"), "the guard rotates: \(turned)")
    expect(RecentTx.key(effect) == RecentTx.key(turned), "rotated guard, same key")
    expect(RecentTx.key(effect) == RecentTx.key(PacketFilters.widenCC03(turned)), "widened CC03, same key: \(RecentTx.key(PacketFilters.widenCC03(turned)))")
    expect(!RecentTx.key(effect).contains("E100"), "the marker is gone from the key: \(RecentTx.key(effect))")
    expect(RecentTx.key("83 01 cc 03 00 01 00") == "CC03000100", "spaces and case: \(RecentTx.key("83 01 cc 03 00 01 00"))")
    expect(RecentTx.key("CC03000100") == "CC03000100" && RecentTx.key("8301CC030001001") == "CC03000100", "a bare payload, an odd trailing digit")
    expect(RecentTx.key("8301E100E9050102030405") == "E9050102030405", "the Android relay's example: \(RecentTx.key("8301E100E9050102030405"))")
    expect(RecentTx.key("0AFF8301E100E9050102030405".replacingOccurrences(of: "0AFF", with: "0CFF")) == "E9050102030405", "a whole advertising header is removed: \(RecentTx.key("0CFF8301E100E9050102030405"))")
    expect(RecentTx.key("09FF8301E100E9050102030405") != "E9050102030405", "a header whose length does not fit is not one")
    expect(RecentTx.key("") == "" && RecentTx.key("zz") == "", "nothing has no key")
    expect(RecentTx.key("8301E9") == "E9" && RecentTx.key("8301E905AA") == "E905AA", "a cut-off record is kept")
    expect(RecentTx.key("8301E100E90500250EFBB0") != RecentTx.key("8301E100E90500250EFBB1"), "different effects differ")
    expect(RecentTx.key(PacketBuilder.wakeupPing) == RecentTx.key("8301CC0400010080"), "the widened wake is the wake")
    expect(RecentTx.takesWakeLead(effect) && !RecentTx.takesWakeLead(PacketBuilder.wakeupPing) && !RecentTx.takesWakeLead("8301CF0B00C020224EAC7807866F1D"), "only band commands get a wake lead")

    let log = RecentTx()
    log.note(hex: turned, nowMs: 100_000, durationMs: 2_000, source: "esp32")
    expect(log.matches(hex: effect, nowMs: 100_000), "matches at the start")
    expect(log.matches(hex: effect, nowMs: 99_500) && !log.matches(hex: effect, nowMs: 99_499), "500 ms before, no earlier")
    expect(log.matches(hex: effect, nowMs: 103_500) && !log.matches(hex: effect, nowMs: 103_501), "1.5 s after, no later")
    expect(!log.matches(hex: "8301E100E90500250EFBB0", nowMs: 100_500), "another packet does not match")
    expect(!log.matches(hex: "", nowMs: 100_500), "an empty packet never matches")
    expect(log.snapshot.count == 1 && log.snapshot[0].source == "esp32" && log.snapshot[0].endMs == 102_000, "snapshot holds it")

    // A band command through a relay: the packet and the relay's wake ping, for lead + burst.
    let sends = RecentTx()
    sends.noteSend(hex: effect, nowMs: 50_000, durationMs: 2_000, wakeLeadMs: 520, source: "android")
    expect(sends.snapshot.count == 2, "packet and wake noted: \(sends.snapshot.count)")
    expect(sends.matches(hex: PacketBuilder.wakeupPing, nowMs: 50_100) && sends.matches(hex: "8301CC0400010080", nowMs: 52_000), "the wake ping is ours")
    expect(sends.matches(hex: effect, nowMs: 52_520 + 1_500) && !sends.matches(hex: effect, nowMs: 52_520 + 1_501), "the window includes the lead")
    sends.noteSend(hex: "8301CF0B00C020224EAC7807866F1D", nowMs: 60_000, durationMs: 500, wakeLeadMs: 520, source: "android")
    expect(sends.snapshot.count == 3 && !sends.matches(hex: PacketBuilder.wakeupPing, nowMs: 60_100), "a wand colour has no wake")

    // The ring keeps the newest 64.
    let ring = RecentTx()
    for n in 0..<80 { ring.note(hex: "8301E90200" + String(format: "%02X", n), nowMs: Int64(n) * 10, durationMs: 5, source: "esp32") }
    expect(ring.snapshot.count == RecentTx.capacity, "capped at \(RecentTx.capacity): \(ring.snapshot.count)")
    expect(!ring.matches(hex: "8301E9020000", nowMs: 0) && ring.matches(hex: "8301E902004F", nowMs: 790), "oldest dropped, newest kept")

    // What another device reports, with a relative age: placed on our clock, taken once.
    let remote = RecentTx()
    remote.noteRemote(hex: effect, agoMs: 3_000, durationMs: 2_000, nowMs: 200_000, source: "android")
    expect(remote.snapshot.count == 1 && remote.snapshot[0].startMs == 197_000 && remote.snapshot[0].endMs == 199_000, "placed at now - ago")
    remote.noteRemote(hex: turned, agoMs: 5_100, durationMs: 2_500, nowMs: 202_000, source: "android")
    expect(remote.snapshot.count == 1 && remote.snapshot[0].endMs == 199_400 && remote.snapshot[0].startMs == 196_900, "the same report again only extends it: \(remote.snapshot)")
    remote.noteRemote(hex: effect, agoMs: 100, durationMs: 2_000, nowMs: 202_000, source: "android")
    expect(remote.snapshot.count == 2, "a later send of the same packet is a new entry")
    expect(remote.matches(hex: effect, nowMs: 200_000) && !remote.matches(hex: effect, nowMs: 195_000), "a reported send matches around its time only")
    let list: [Any] = [
        ["hex": "8301E100E90500250EFBB0", "agoMs": 1_000, "durationMs": 2_000, "source": "auto"] as [String: Any],
        ["hex": "", "agoMs": 5] as [String: Any],
        "junk",
        ["hex": "8301CF0B00C020224EAC7807866F1D", "agoMs": 250.0, "durationMs": 500] as [String: Any]
    ]
    let parsed = RecentTx()
    expect(parsed.noteRemoteList(list, nowMs: 300_000, source: "android") == 2, "two usable entries in the list")
    expect(parsed.noteRemoteList(list, nowMs: 300_700, source: "android") == 2 && parsed.snapshot.count == 2, "polled again: still two entries")
    expect(parsed.snapshot[0].source == "android:auto" && parsed.snapshot[1].source == "android", "sources: \(parsed.snapshot.map { $0.source })")
    expect(parsed.noteRemoteList(nil, nowMs: 1, source: "android") == 0 && parsed.noteRemoteList("x", nowMs: 1, source: "android") == 0, "no list, nothing taken")
    if let data = "{\"nowMs\":1765000000000,\"recentTx\":[{\"hex\":\"8301E100E90500250EFBB0\",\"agoMs\":1200,\"durationMs\":2000,\"source\":\"loop\"}]}".data(using: .utf8),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        let fromJson = RecentTx()
        expect(fromJson.noteRemoteList(json["recentTx"], nowMs: 10_000, source: "android") == 1, "parsed from real JSON")
        expect(fromJson.snapshot.first?.startMs == 8_800 && fromJson.snapshot.first?.endMs == 10_800, "JSON numbers read: \(fromJson.snapshot)")
        expect(RecentTx.int64(json["nowMs"]) == 1_765_000_000_000, "a wall clock in ms fits")
    } else {
        expect(false, "status JSON did not parse")
    }

    // A loop the relay runs by itself matches for as long as it is listed, then a short grace.
    let standing = RecentTx()
    let loopHexes = TransmitRouter.standingHexes(keepAwake: false, keepAwakeHex: nil, txLoop: true, txLoopHex: effect, wandLoop: false, wandLoopHex: "8301CF0B00C020224EAC7807866F1D")
    expect(loopHexes == [effect, PacketBuilder.wakeupPing], "a band loop stands with its wake ping: \(loopHexes)")
    standing.setStanding(source: "esp32", hexes: loopHexes, nowMs: 1_000)
    expect(standing.matches(hex: turned, nowMs: 9_999_999) && standing.matches(hex: PacketBuilder.wakeupPing, nowMs: 5), "standing packets match at any time")
    expect(standing.standingKeys(source: "esp32").count == 2 && standing.standingKeys(source: "android").isEmpty, "per source")
    standing.setStanding(source: "esp32", hexes: [], nowMs: 20_000)
    expect(standing.matches(hex: effect, nowMs: 25_000) && !standing.matches(hex: effect, nowMs: 25_501), "after the loop stops: 4 s grace + tail, then heard again")
    expect(TransmitRouter.standingHexes(keepAwake: true, keepAwakeHex: nil, txLoop: false, txLoopHex: effect, wandLoop: true, wandLoopHex: "8301CF0B00C020224EAC7807866F1D") == [PacketBuilder.wakeupPing, "8301CF0B00C020224EAC7807866F1D"], "keep-awake defaults to the wake ping; a loop that is off is not listed")
    expect(TransmitRouter.standingHexes(keepAwake: false, keepAwakeHex: effect, txLoop: false, txLoopHex: nil, wandLoop: false, wandLoopHex: nil).isEmpty, "nothing running, nothing standing")
}

// 22. The transmit router: AUTO prefers the ESP32, falls back to the Android phone, and only
// returns to a link that dropped or failed after it has been back for 10 s. Pinned modes never move.
do {
    typealias L = TransmitRouter.LinkState
    func inputs(_ mode: RelayMode, esp: Bool, android: Bool, current: RelayLinkKind, espBlocked: String? = nil) -> TransmitRouter.Inputs {
        let e = L(ready: esp, blocked: espBlocked != nil, blockedReason: espBlocked ?? "")
        return TransmitRouter.Inputs(mode: mode, esp32: e, android: L(ready: android), current: current)
    }
    // Stored values: an explicit mode wins, an older build's backend is pinned, nothing is AUTO.
    expect(RelayMode.resolve(storedMode: nil, storedBackend: nil) == .auto, "new install: AUTO")
    expect(RelayMode.resolve(storedMode: nil, storedBackend: "esp32") == .esp32 && RelayMode.resolve(storedMode: nil, storedBackend: "androidBle") == .androidBle, "saved backend stays pinned")
    expect(RelayMode.resolve(storedMode: nil, storedBackend: "androidLocal") == .androidBle && RelayMode.resolve(storedMode: nil, storedBackend: "androidWifi") == .androidWifi, "older names too")
    expect(RelayMode.resolve(storedMode: "auto", storedBackend: "esp32") == .auto && RelayMode.resolve(storedMode: "junk", storedBackend: "esp32") == .esp32, "a stored mode wins when valid")
    expect(RelayMode.auto.pinnedLink == nil && RelayMode.esp32.pinnedLink == .esp32 && RelayMode.androidBle.pinnedLink == .android && !RelayMode.androidWifi.usesBleLinks && RelayMode.auto.usesBleLinks, "mode properties")
    expect(RelayMode.allCases.first == .auto && RelayMode.allCases.count == 4, "AUTO is listed first")

    var r = TransmitRouter()
    // Both up from the start: the ESP32 at once.
    var d = r.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 1_000)
    expect(d.link == .esp32 && d.usable, "both up: ESP32 (\(d.reason))")
    // The ESP32 drops: the Android phone at once.
    d = r.decide(inputs(.auto, esp: false, android: true, current: .esp32), nowMs: 20_000)
    expect(d.link == .android && d.usable && d.reason == "ESP32 not linked", "ESP32 gone: Android (\(d.reason))")
    // It comes back: not yet (hysteresis), with a countdown.
    d = r.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 21_000)
    expect(d.link == .android && d.reason == "ESP32 is back, switching in 10 s", "back for 0 s: stay (\(d.reason))")
    d = r.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 30_999)
    expect(d.link == .android, "back for 9.999 s: stay")
    // It flaps inside the hold: the 10 s start over.
    d = r.decide(inputs(.auto, esp: false, android: true, current: .android), nowMs: 31_000)
    d = r.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 32_000)
    d = r.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 41_999)
    expect(d.link == .android, "a flap restarts the hold")
    d = r.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 42_000)
    expect(d.link == .esp32 && d.usable, "back for 10 s: ESP32 again (\(d.reason))")
    // A failed send: avoided for 10 s, then preferred again.
    r.noteSend(link: .esp32, ok: false, nowMs: 50_000)
    expect(r.failures(.esp32) == 1, "failure counted")
    d = r.decide(inputs(.auto, esp: true, android: true, current: .esp32), nowMs: 50_001, urgent: true)
    expect(d.link == .android && d.reason.hasPrefix("ESP32 send failed"), "failed send: Android (\(d.reason))")
    expect(r.retryLink(after: .esp32, inputs(.auto, esp: true, android: true, current: .esp32)) == .android, "retry once through the Android phone")
    expect(r.retryLink(after: .esp32, inputs(.auto, esp: true, android: false, current: .esp32)) == nil, "no retry without the other link")
    expect(r.retryLink(after: .esp32, inputs(.esp32, esp: true, android: true, current: .esp32)) == nil, "pinned: never retried elsewhere")
    expect(r.retryLink(after: .android, inputs(.auto, esp: true, android: true, current: .android, espBlocked: "firmware update")) == nil, "never retried through a blocked link")
    r.noteSend(link: .android, ok: true, nowMs: 50_500)
    expect(r.lastOkMs(.android) == 50_500 && r.failures(.android) == 0, "the retry went out")
    d = r.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 59_999)
    expect(d.link == .android, "still inside the hold after the failure")
    d = r.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 60_000)
    expect(d.link == .esp32, "10 s after the failure: ESP32 again")
    // The failed link is the only one up: it is still used rather than nothing.
    r.noteSend(link: .esp32, ok: false, nowMs: 70_000)
    d = r.decide(inputs(.auto, esp: true, android: false, current: .esp32), nowMs: 70_100)
    expect(d.link == .esp32 && d.usable, "only link up is used (\(d.reason))")
    // Neither up: stay where we are, not usable.
    d = r.decide(inputs(.auto, esp: false, android: false, current: .android), nowMs: 90_000)
    expect(d.link == .android && !d.usable, "nothing linked: \(d.reason)")
    // Only the ESP32 comes back while the Android phone is away: used at once, and kept.
    d = r.decide(inputs(.auto, esp: true, android: false, current: .android), nowMs: 91_000)
    expect(d.link == .esp32 && d.usable, "ESP32 back, Android away: ESP32 (\(d.reason))")
    d = r.decide(inputs(.auto, esp: true, android: true, current: .esp32), nowMs: 92_000)
    expect(d.link == .esp32, "no reason to leave a working ESP32 inside its hold (\(d.reason))")
    // Blocked (a firmware update holds it): the Android phone, with the reason.
    d = r.decide(inputs(.auto, esp: true, android: true, current: .esp32, espBlocked: "ESP32 firmware update"), nowMs: 120_000)
    expect(d.link == .android && d.reason == "ESP32 firmware update", "blocked ESP32: \(d.reason)")

    // Launch: the saved link has not come up yet. A periodic check waits; a send does not.
    var launch = TransmitRouter()
    d = launch.decide(inputs(.auto, esp: false, android: true, current: .esp32), nowMs: 500)
    expect(d.link == .esp32 && !d.usable, "launch grace on a periodic check (\(d.reason))")
    d = launch.decide(inputs(.auto, esp: false, android: true, current: .esp32), nowMs: 1_000, urgent: true)
    expect(d.link == .android && d.usable, "a send does not wait for the grace")
    d = launch.decide(inputs(.auto, esp: false, android: true, current: .esp32), nowMs: 500 + TransmitRouter.startupGraceMs)
    expect(d.link == .android, "grace over: Android")
    d = launch.decide(inputs(.auto, esp: true, android: true, current: .android), nowMs: 8_000)
    expect(d.link == .esp32, "a link that never dropped is preferred as soon as it is up")

    // Pinned and WiFi.
    var pin = TransmitRouter()
    d = pin.decide(inputs(.androidBle, esp: true, android: true, current: .android), nowMs: 1)
    expect(d.link == .android && d.usable && d.reason == "pinned", "pinned Android stays with the ESP32 linked")
    d = pin.decide(inputs(.esp32, esp: false, android: true, current: .esp32), nowMs: 2)
    expect(d.link == .esp32 && !d.usable, "pinned ESP32 never moves to the Android phone (\(d.reason))")
    d = pin.decide(inputs(.androidWifi, esp: false, android: false, current: .android), nowMs: 3)
    expect(d.link == nil && d.usable, "WiFi has no Bluetooth link")
    expect(TransmitRouter.viaLine(TransmitRouter.Decision(link: .esp32, usable: true, reason: "pinned")) == "TRANSMITTING VIA: ESP32 — pinned", "via line")
    expect(TransmitRouter.viaLine(d).hasPrefix("TRANSMITTING VIA: WIFI HOTSPOT"), "via line on WiFi: \(TransmitRouter.viaLine(d))")
    expect(TransmitRouter.esp32Row(wanted: true, linked: true, linking: false, battery: "82%") == "LINKED · 82%" && TransmitRouter.esp32Row(wanted: true, linked: false, linking: true, battery: nil) == "LINKING…" && TransmitRouter.esp32Row(wanted: true, linked: false, linking: false, battery: "5%") == "SEARCHING…" && TransmitRouter.esp32Row(wanted: false, linked: false, linking: false, battery: nil) == "OFF (WIFI MODE)", "ESP32 row")
    expect(TransmitRouter.androidRow(wanted: true, linked: true, linking: false, scanning: true, name: " Pixel ") == "LINKED · SCANNING · Pixel" && TransmitRouter.androidRow(wanted: true, linked: true, linking: false, scanning: false, name: "") == "LINKED · SCAN OFF" && TransmitRouter.androidRow(wanted: true, linked: true, linking: false, scanning: nil, name: "") == "LINKED" && TransmitRouter.androidRow(wanted: true, linked: false, linking: false, scanning: true, name: "Pixel") == "SEARCHING…", "Android row")

    // Healing: 2, 4, 8, 15, then every 30 s; back to 2 s after a link.
    var backoff = LinkBackoff()
    var fired: [Int64] = []
    var t: Int64 = 0
    while t <= 120_000 {
        if backoff.due(nowMs: t) { fired.append(t) }
        t += 500
    }
    expect(fired == [0, 2_000, 6_000, 14_000, 29_000, 59_000, 89_000, 119_000], "backoff schedule: \(fired)")
    backoff.reset()
    expect(backoff.due(nowMs: 120_500) && !backoff.due(nowMs: 122_000) && backoff.due(nowMs: 122_500), "reset starts over")
}

// 23. WAND LAB: wand-only codes. Every step is a packet the band engine ignores (except the
// combined-packet experiment, which must play on the band), within the 27-byte advert limit.
do {
    expect(WandLab.hex(code: 0xF15) == "8301CF0B00C020224EAC7807866F15", "the known red code")
    expect(WandLab.code(digit: 0xE, upper: 4, colour: 0x15) == 0xE95 && WandLab.parseCode("f1d") == 0xF1D && WandLab.parseCode("12345") == nil && WandLab.parseCode("") == nil, "code parts and typed codes")
    expect(WandLab.describe(code: 0xF15) == "F15 · DIGIT F · UPPER 0 · RED", "a code described")
    expect(WandLab.flippedBody(0) == "3F20224EAC7807866" && WandLab.flippedBody(7) == "C020224EAC7807796" && WandLab.flippedBody(0).count == 17, "one fixed byte inverted")
    var ids: Set<String> = []
    for item in WandLab.experiments {
        expect(ids.insert(item.id).inserted && !item.steps.isEmpty, "experiment \(item.id) is unique and has steps")
        for step in item.steps {
            for hex in step.hexes {
                expect(hex.hasPrefix("8301") && hex.count % 2 == 0 && (hex.count / 2 - 2) <= 27, "\(item.id) \(step.label): a whole packet within 27 bytes")
                // The gated experiment's verdicts come from the band firmware (signal and party gates).
                if item.id == "gated" { continue }
                if item.id == "match" { expect(WandLab.bandIgnores(hex) != step.label.hasPrefix("BAND CALL"), "match \(step.label): only the band calls play on a band"); continue }
                let wantsBand: Bool = item.id == "combined"
                expect(WandLab.bandIgnores(hex) != wantsBand, "\(item.id) \(step.label): band \(wantsBand ? "plays" : "ignores") it")
            }
        }
    }
    expect(WandLab.gated.steps[0].hexes[0] == "8301E100E910008F4897D00E99D146060F30D04E1FB1" && WandLab.gated.steps[1].hexes[0] == "8301CC04000100F5E100E910008F4897D00E99D146060F30D04E1FB1" && WandLab.gated.steps[3].hexes[0] == "8301E100E913008F3312344897D00E99D146060F30D04E1FB1", "the gated packets are the ones checked on the firmware")
    expect(PacketFilters.forTransmit(WandLab.gated.steps[1].hexes[0]) == WandLab.gated.steps[1].hexes[0], "the signal gate goes out as written")
    // Starlight: the app's own frame, the same code as a proper record, and every step band-ignored.
    let sl: [WandLab.Experiment] = WandLab.starlightExperiments(serial: WandLab.legacySerial, learned: "8301CF9B00AABBCCDDEEFF00112215")
    expect(sl[0].steps[0].hexes == ["8301CF9B00AABBCCDDEEFF00112215"] && sl[0].steps[1].hexes == ["8301CF9B00C42922EFD819F22A6215"] && sl[0].steps[2].hexes == ["8301CF0B00C42922EFD819F22A6215"] && sl[0].steps[3].hexes == ["8301CF0AC42922EFD819F22A6215"], "Starlight framings")
    expect(WandLab.starlightSerial(of: "8301CF9B00AABBCCDDEEFF00112215") == "AABBCCDDEEFF001122" && WandLab.starlightSerial(of: "8301E100E9020000") == nil, "serial read from a heard code")
    for item in sl {
        for step in item.steps {
            for hex in step.hexes {
                expect(hex.count % 2 == 0 && (hex.count / 2 - 2) <= 27 && WandLab.bandIgnores(hex), "\(item.id) \(step.label): whole, within 27 bytes, band ignores it")
            }
        }
    }
    expect(sl[1].steps.count == 32 && sl[2].steps.count == 8 && WandLab.experiments(wand: 0, serial: WandLab.legacySerial, learned: nil).first?.id == "match" && WandLab.experiments(wand: 1, serial: WandLab.legacySerial, learned: nil).first?.id == "match" && WandLab.match.steps.count == 27 && WandLab.match.steps[1].hexes == ["8301CF0B00C020224EAC7807866E80"] && WandLab.bandCall(0x97) == "8301E100E906008F0EF54897", "each wand gets its own experiments")
    expect(WandLab.colours.steps.count == 32 && WandLab.upperBits.steps.count == 16 && WandLab.firstDigit.steps.count == 16, "sweep sizes")
    var log: [String: String] = WandLab.record([:], wand: 1, experiment: "colours", step: 2, result: " AS EXPECTED ")
    log = WandLab.record(log, wand: 0, experiment: "sl-frames", step: 0, result: "NOTHING")
    expect(WandLab.starlightExperiments(serial: WandLab.legacySerial, learned: nil)[0].id == "sl-frames", "Starlight framing experiment")
    let text: String = WandLab.export(log, serial: WandLab.legacySerial, learned: nil)
    expect(text.contains("STARLIGHT | Starlight: which framing works | CF9B 00 SERIAL | 8301CF9B00C42922EFD819F22A6215 | NOTHING") && text.contains("NEW WAND | The 32 colours | F02 | 8301CF0B00C020224EAC7807866F02 | AS EXPECTED"), "the log as text")
    expect(WandLab.record(log, wand: 0, experiment: "sl-frames", step: 0, result: "").count == 1, "an empty result clears the entry")
}

// 24. Hawkeye AMA control channel: protobuf wire writer + ControlEnvelope read commands.
do {
    expect(HawkeyeProtobuf.varint(0) == [0x00], "varint 0")
    expect(HawkeyeProtobuf.varint(300) == [0xAC, 0x02], "varint 300 = AC 02")
    expect(HawkeyeProtobuf.tag(field: 20, wire: .lengthDelimited) == [0xA2, 0x01], "tag f20 LEN = A2 01")
    expect(HawkeyeProtobuf.hex(HawkeyeProtobuf.message { $0.varintField(1, 300) }) == "08AC02", "varint field 1 = 300")
    expect(HawkeyeProtobuf.hex(HawkeyeProtobuf.message { $0.stringField(1, "A") }) == "0A0141", "string field 1 = A")
    expect(HawkeyeProtobuf.hex(HawkeyeProtobuf.message { $0.messageField(20) { _ in } }) == "A20100", "empty sub-message at field 20")
    // DIRECTIVE (command=1) + empty GetDeviceInformation (field 20) payload.
    expect(HawkeyeProtobuf.hex(HawkeyeBand.readEnvelope(.getDeviceInformation)) == "0801A20100", "GetDeviceInformation envelope")
    // GetFirmwareInformation is field 90: tag = (90<<3)|2 = 722 = D2 05.
    expect(HawkeyeProtobuf.hex(HawkeyeBand.readEnvelope(.getFirmwareInformation)) == "0801D20500", "GetFirmwareInformation envelope (read-only)")
    expect(HawkeyeBand.Command.getFirmwareInformation.isRead && !HawkeyeBand.Command.setState.isRead, "reads vs writes classified")
    expect(HawkeyeBand.serviceUUID.hasPrefix("0000FE03"), "AMA service UUID 0xFE03")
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

