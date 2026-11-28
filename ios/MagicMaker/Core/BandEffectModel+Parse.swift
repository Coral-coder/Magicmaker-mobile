import Foundation

// Decodes a packet's bytes into a `BandEffectModel` via `DisneyTlv`. This is the iPhone/Android
// (Core) side only — it depends on HexUtils and DisneyTlv (and their Starlight deps), so it is kept
// OUT of the Apple Watch target: the iPhone decodes its last-sent packet and ships the resulting
// `BandEffectModel` to the watch, which animates it without any decoder. Split from
// BandEffectModel.swift so the pure value type can compile into the watch on its own.

extension BandEffectModel {
    static func from(_ hexRaw: String) -> BandEffectModel {
        let hex = HexUtils.canonicalHex(hexRaw)
        if hex.count < 8 { return .empty }
        guard let parsed = DisneyTlv.parse(hex) else { return .empty }
        guard let first = parsed.records.first else { return .empty }

        guard let e = parsed.effect else {
            if first.type == DisneyTlv.typeWand {
                guard let last = first.byte(first.length - 1) else { return .empty }
                let c = last & 0x1F
                return BandEffectModel(kind: .wand, colors: [c], perLed: all(c), buzz: 0, durationMs: 0, fadeMs: 0, alwaysOn: false, approximate: false, note: "Wand colour")
            }
            if first.type == DisneyTlv.typePing {
                return BandEffectModel(kind: .ping, colors: [], perLed: off, buzz: 0, durationMs: 0, fadeMs: 0, alwaysOn: false, approximate: false, note: "Wake ping — no light")
            }
            return BandEffectModel(kind: .none, colors: [], perLed: off, buzz: 0, durationMs: 0, fadeMs: 0, alwaysOn: false, approximate: false, note: "No band effect known for this packet")
        }

        let tail = Int(e.value.last ?? 0)
        let buzz = (tail & 0xF0) == 0xB0 ? tail & 0x0F : 0
        let t = timing(e.byte(1))
        func pal(_ i: Int) -> Int? {
            guard let b = e.byte(i) else { return nil }
            return b & 0x1F
        }
        // The first `n` colour slots (body[3...]) that are actually present.
        func palette(_ n: Int) -> [Int] {
            var out: [Int] = []
            for i in 0..<n {
                if let c = pal(3 + i) { out.append(c) }
            }
            return out
        }
        func present(_ values: Int?...) -> [Int] { values.compactMap { $0 } }
        let body = e.valueHex()
        func model(_ kind: Kind, _ colors: [Int], _ perLed: [Int?], _ approx: Bool, _ note: String) -> BandEffectModel {
            BandEffectModel(kind: kind, colors: colors, perLed: perLed, buzz: buzz, durationMs: t.durationMs, fadeMs: t.fadeMs, alwaysOn: t.alwaysOn, approximate: approx, note: note)
        }

        switch e.declaredLength {
        case 0x05:
            let c = pal(3)
            // High 3 bits of the colour byte are a zone mask. Both public decoders agree on
            // 0 = all, 3 = bottom-left, 4 = top-left; they disagree on 1 and 2.
            let mask = (e.byte(3) ?? 0xE0) >> 5
            let leds: [Int?]
            switch mask {
            case 0, 5, 7: leds = all(c)
            case 3: leds = [c, nil, nil, nil, nil]
            case 4: leds = [nil, c, nil, nil, nil]
            case 1, 6: leds = [nil, nil, c, nil, nil]
            case 2: leds = [nil, nil, nil, c, nil]
            default: leds = all(c)
            }
            let allZones = mask == 0 || mask == 7
            let note: String = allZones ? "Solid colour, all LEDs" : "Solid colour, zone mask \(mask) (mapping disputed)"
            return model(.single, present(c), leds, !allZones, note)
        case 0x06:
            return model(.dual, palette(2), centreCorners(pal(3), pal(4)), false, "Centre / corners")
        case 0x08:
            func ch(_ i: Int) -> Int { (((e.byte(i) ?? 0) >> 1) & 0x3F) * 255 / 63 }
            let rgb = (ch(4) << 16) | (ch(5) << 8) | ch(6)
            return BandEffectModel(kind: .rgb, colors: [], perLed: off, buzz: buzz, durationMs: t.durationMs, fadeMs: t.fadeMs,
                                   alwaysOn: t.alwaysOn, approximate: true, note: "Custom RGB — untested on a band", rgb: rgb)
        case 0x09:
            let zones: [Int?] = (0..<5).map { pal(3 + $0) }
            return model(.rainbow, palette(5), zones, true, "Five zone colours — slot→LED order disputed")
        case 0x0B:
            return model(.circle, palette(7), all(0x19), true, "Chase round the corners (\"green double comet\"); no public decoder reads colours from this body")
        case 0x0C:
            if body.contains("5D465B") && tail == 0x95 { return model(.lightning, [0x1B], all(0x1B), true, "White flash / fade") }
            if body.contains("5D465B") { return model(.rainbow, [0x15, 0x0F, 0x19, 0x02, 0x01], [0x15, 0x0F, 0x19, 0x02, 0x01], true, "Rainbow hue cycle") }
            if body.contains("4F4F5B") { return model(.strobe, [0x11, 0x13], all(0x11), true, "Yellow/orange strobe") }
            if body.contains("B1B9B5") { return model(.stepper, [0x15, 0x19, 0x11, 0x02], all(0x15), true, "Random palette stepper") }
            // Unnamed E90C: body[3], body[4] are still colour bytes; the motion is not decoded.
            if ((e.byte(3) ?? 0) >> 5) == 2 {
                let a = pal(3)
                let b = pal(4)
                return model(.complex, present(a, b), centreCorners(a, b), true, "Two-colour animation — motion not decoded")
            }
            return model(.complex, [], off, true, "Complex animation — bytes undecoded")
        case 0x0E:
            let zones: [Int?] = (0..<5).map { pal(3 + $0) }
            return model(.twinkle, palette(5), zones, true, "Per-zone twinkle / flash")
        case 0x0F:
            let centre = pal(3)
            let corners = pal(4)
            let cols = present(centre, corners)
            let mode: Int = e.byte(11) ?? -1
            if mode == 0x2A { return model(.flicker, cols, centreCorners(centre, corners), true, "Candle flicker: centre / corners") }
            if mode == 0x02 { return model(.centrePulse, cols, centreCorners(centre, corners), true, "Centre pulses, corners steady") }
            return model(.complex, cols, centreCorners(centre, corners), true, "E90F variant — mode not decoded")
        case 0x10:
            let c = pal(6)
            return model(.comet, present(c), all(c), true, "Comet chase round the corners")
        case 0x11:
            if body.contains("F44882") { return model(.crossfade, palette(2), centreCorners(pal(4), pal(3)), true, "Two-colour fade, centre out of phase") }
            return model(.pulseBurst, palette(2), centreCorners(pal(3), pal(4)), true, "Pulse burst: centre / corners")
        case 0x12:
            // Colour bytes are in zone order Z2, Z3, Z4, Z5, Z1.
            let leds: [Int?] = [pal(7), pal(3), pal(4), pal(5), pal(6)]
            let rotate = e.byte(2) == 0x0F
            let kind: Kind = rotate ? .rotate : .toggle
            let note: String = rotate ? "Colours rotate around the band" : "Two-colour toggle"
            return model(kind, palette(5), leds, true, note)
        case 0x13:
            let leds: [Int?] = [pal(5), pal(4), pal(3), pal(5), pal(4)]
            return model(.alternate, palette(3), leds, true, "Corner pairs alternate, centre steady")
        case 0x14:
            let c = pal(8)
            return model(.repeatFade, present(c), all(c), true, "Repeating fade, all LEDs")
        default:
            return model(.none, [], off, false, "Show control — no band effect known")
        }
    }
}
