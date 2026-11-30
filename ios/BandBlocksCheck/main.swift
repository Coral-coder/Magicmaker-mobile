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
        let hex = BandComposer.compose(layout: layout, colours: palettes[layout]!, motion: m.motion, buzz: 3, timing: t, reach: .everyone, channel: 1)
        let c = BandCheck.check(hex)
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

if CommandLine.arguments.contains("--controls-doc") {
    controlsDoc()
    exit(0)
}
controlCheck()
if dump { for h in dumped { print(h) } }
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

