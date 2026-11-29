import Foundation

// What a MagicBand+ actually shows for a received `8301 … E9 <len> <body>` effect, frame by frame.
//
// Reverse-engineered from the band's application firmware and checked byte-for-byte against the
// firmware itself running under emulation (ios/BandFrameCheck replays that golden output in CI).
// The band does NOT animate a broadcast effect with continuous curves: it GENERATES an
// `animagictotl` blob in RAM from the packet and plays it with its LED engine, step/hold, no
// interpolation:
//
//   MAIN  30 frames, each held `stepMs` = {50,100,250,500}[body[1] >> 6] ms (100 if body[1]==0),
//         played `repeats` = max(1, body[1] & 0x0F) times;
//   FADE  9-10 frames ramping the last MAIN image to black over {0,500,1000,2000}[(body[1]>>4)&3] ms,
//         the first held for {0,500,1000,2000}[body[0] >> 6] ms when that is set, the last for 200 ms;
//   start deferred by (body[0] & 0x3F) * 20 ms.
//
// Colours are 5-bit indices into the band's palette, through its colour correction (the table
// below is the firmware's OUTPUT per index, not the raw palette bytes). Opcode body[2]:
//   0x0E solid   operand o: colour o&0x1F on all LEDs (o>>5 in {0,5,7}), or only LED (o>>5) for 1...4,
//                LED1 for 6;
//   0x0F per-LED operand o, then colours: o>>5 = 0 all off, 1 LED0, 2 LED0 + LED1..4 one colour,
//                3/4 the first 3/4 LEDs, 5...7 all five (colour i = program[1+i] & 0x1F).
// Programs that carry further motion opcodes (rotate, comet, twinkle, cross-fade …) are taken from
// the firmware's own emulated output for that exact packet (BandGoldenFrames: the firmware booted —
// .data copied and its LED engine initialised — then fed the packet, so motion runs exactly as on a
// band; for those the fade keeps the motion running while it ramps down); a packet neither
// rule covers falls back to its colour list held still and reports `exact == false`.
// Pure Foundation: compiled into the iPhone app, the Apple Watch app and the Linux parity check.

/// One LED colour exactly as the band's frames store it (linear 8-bit, full brightness).
struct BandRGB: Equatable {
    var r: UInt8
    var g: UInt8
    var b: UInt8

    static let off = BandRGB(r: 0, g: 0, b: 0)

    init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// From six hex digits "rrggbb"; off for anything else.
    init(hex6 s: Substring) {
        let v: UInt32 = UInt32(s, radix: 16) ?? 0
        self.init(r: UInt8((v >> 16) & 0xFF), g: UInt8((v >> 8) & 0xFF), b: UInt8(v & 0xFF))
    }

    var isOff: Bool { r == 0 && g == 0 && b == 0 }

    var hex6: String { String(format: "%02x%02x%02x", r, g, b) }
}

/// One frame: the five LEDs (LED0 … LED4) held for `durationMs`.
struct BandFrame: Equatable {
    var durationMs: Int
    var leds: [BandRGB]
}

/// Everything the band plays for one received effect, in order.
struct BandTimeline: Equatable {
    /// Dark wait before the effect starts (body[0] & 0x3F, ×20 ms).
    var preDelayMs: Int
    /// The 30-frame main loop.
    var main: [BandFrame]
    /// How many times the main loop plays.
    var repeats: Int
    /// The ramp to black after the last repeat.
    var fade: [BandFrame]
    /// True when every frame is the band's own output (a firmware-proven rule, or the firmware's
    /// emulated frames for this exact packet); false = colour list held still, motion not modelled.
    var exact: Bool

    var mainMs: Int { main.reduce(0) { $0 + max(0, $1.durationMs) } }
    var fadeMs: Int { fade.reduce(0) { $0 + max(0, $1.durationMs) } }
    var totalMs: Int { preDelayMs + mainMs * repeats + fadeMs }

    /// True when some main frame differs from the first (the face moves, not just holds).
    var animates: Bool { main.contains { $0.leds != main.first?.leds } }

    /// The five LEDs `ms` after the band received the packet: all off during the pre-delay and
    /// once the fade has ended (the band goes dark).
    func leds(atMs ms: Int) -> [BandRGB] {
        let dark: [BandRGB] = Array(repeating: BandRGB.off, count: 5)
        if ms < preDelayMs { return dark }
        var t: Int = ms - preDelayMs
        let loop: Int = mainMs
        if loop > 0 && t < loop * repeats {
            var r: Int = t % loop
            for f in main where f.durationMs > 0 {
                if r < f.durationMs { return f.leds }
                r -= f.durationMs
            }
            return main.last?.leds ?? dark
        }
        t -= loop * repeats
        for f in fade where f.durationMs > 0 {
            if t < f.durationMs { return f.leds }
            t -= f.durationMs
        }
        return dark
    }
}

enum BandFrameGenerator {
    static let frameCount: Int = 30
    static let stepTableMs: [Int] = [50, 100, 250, 500]
    static let fadeTableMs: [Int] = [0, 500, 1000, 2000]

    /// What the band renders for each 5-bit colour index (its palette at 0xbe827 after the
    /// firmware's colour correction), read out of the emulated firmware's frames. 0x1D is off,
    /// 0x1E the band's own "unique" colour (not knowable here; the emulated firmware gives black),
    /// 0x1F random (palette index 0 ..< 0x1C, chosen when the effect starts).
    static let palette: [BandRGB] = [
        "6286ff", "4237ff", "0e10f8", "2600ff", "0000ff", "b210ff", "d247ff", "5e00de",
        "aa00ff", "ee18ee", "be07be", "bc01bc", "ff00e4", "ff00c4", "ff0008", "ff3002",
        "ff501e", "ff3f02", "ffff00", "ff1d00", "ff0700", "ff0000", "00ffff", "30ffc4",
        "008676", "00ff00", "6cff00", "e2bdff", "ffffff", "000000", "000000", "000000",
    ].map { BandRGB(hex6: Substring($0)) }

    static let randomIndex: Int = 0x1F

    /// The timeline for a whole packet (hex, any separators), or nil when it carries no E9 effect.
    static func timeline(fromHex hex: String) -> BandTimeline? {
        guard let parsed = DisneyTlv.parse(HexUtils.canonicalHex(hex)), let e = parsed.effect else { return nil }
        return timeline(body: e.value)
    }

    /// The timeline for an E9 record's value bytes. `random` picks palette index 0 ..< 0x1C for
    /// colour 0x1F (injectable so checks stay deterministic).
    static func timeline(body: [UInt8], random: @escaping () -> Int = { Int.random(in: 0..<0x1C) }) -> BandTimeline {
        let b0: Int = body.count > 0 ? Int(body[0]) : 0
        let b1: Int = body.count > 1 ? Int(body[1]) : 0
        let step: Int = min(max(b1 == 0 ? 100 : stepTableMs[b1 >> 6], 20), 1000)
        let repeats: Int = b1 == 0 ? 1 : max(1, b1 & 0x0F)
        let fadeMs: Int = b1 == 0 ? 0 : fadeTableMs[(b1 >> 4) & 3]
        let headMs: Int = fadeTableMs[b0 >> 6]
        let preDelay: Int = (b0 & 0x3F) * 20

        if let golden = BandGoldenFrames.frames(forBodyHex: hexString(body)) {
            return BandTimeline(preDelayMs: preDelay, main: golden.main, repeats: repeats,
                                fade: golden.fade, exact: true)
        }

        let program: [UInt8] = body.count > 2 ? Array(body[2...]) : []
        let decoded = staticImage(program, random: random)
        let main: [BandFrame] = Array(repeating: BandFrame(durationMs: step, leds: decoded.leds), count: frameCount)
        let fade: [BandFrame] = fadeFrames(from: decoded.leds, fadeMs: fadeMs, headMs: headMs)
        return BandTimeline(preDelayMs: preDelay, main: main, repeats: repeats, fade: fade, exact: decoded.exact)
    }

    // MARK: - Rules proven against the firmware

    /// The still image a colour opcode programs, and whether the program is only that (so the
    /// still image IS the band's output). Program bytes past the end read as 0, as on the band.
    static func staticImage(_ program: [UInt8], random: @escaping () -> Int) -> (leds: [BandRGB], exact: Bool) {
        func p(_ i: Int) -> Int { i < program.count ? Int(program[i]) : 0 }
        func colour(_ byte: Int) -> BandRGB {
            let i: Int = byte & 0x1F
            return i == randomIndex ? palette[max(0, min(0x1B, random()))] : palette[i]
        }
        let off: BandRGB = BandRGB.off
        guard let op = program.first else { return (Array(repeating: off, count: 5), true) }
        let operand: Int = p(1)
        let field: Int = operand >> 5
        var leds: [BandRGB] = Array(repeating: off, count: 5)
        let consumed: Int
        switch op {
        case 0x0E:
            let c: BandRGB = colour(operand)
            let single: [Int: Int] = [1: 1, 2: 2, 3: 3, 4: 4, 6: 1]
            if let only = single[field] {
                leds[only] = c
            } else {
                leds = Array(repeating: c, count: 5)
            }
            consumed = 1
        case 0x0F:
            let list: [BandRGB] = (0..<5).map { colour(p(1 + $0)) }
            switch field {
            case 0:
                // Layout 0 hands control back to the program interpreter (not modelled).
                return (leds, false)
            case 2:
                leds = [list[0], list[1], list[1], list[1], list[1]]
                consumed = 2
            default:
                let n: Int = min(field, 5)
                for i in 0..<n { leds[i] = list[i] }
                consumed = n
            }
        default:
            return (leds, false)
        }
        // Only a terminator (0xB0) may follow the colour bytes for the still image to be exact.
        let rest: ArraySlice<UInt8> = program.count > 1 + consumed ? program[(1 + consumed)...] : []
        return (leds, rest.allSatisfy { $0 == 0xB0 })
    }

    /// The firmware's fade blob: 10 frames (9 when a head time is set), the image ramped linearly
    /// to black (each channel × (n-1-k)/(n-1), truncated), the last frame black for 200 ms. With no
    /// fade time the first frame holds the image (black when no head time either) and the rest are
    /// zero-length.
    static func fadeFrames(from image: [BandRGB], fadeMs: Int, headMs headIn: Int) -> [BandFrame] {
        var head: Int = headIn
        let forced: Bool = fadeMs == 0 && head == 0
        if forced { head = 20 }
        let n: Int = head != 0 ? 9 : 10
        let step: Int = fadeMs / n
        let dark: [BandRGB] = Array(repeating: BandRGB.off, count: 5)
        var out: [BandFrame] = []
        for k in 0..<n {
            let dur: Int
            if k == 0 {
                dur = (head >= 1 && head <= 4999) ? head : step
            } else if k == n - 1 {
                dur = 200
            } else {
                dur = step
            }
            let leds: [BandRGB]
            if forced || k == n - 1 || (fadeMs == 0 && k > 0) {
                leds = dark
            } else {
                let num: Int = n - 1 - k
                let den: Int = n - 1
                leds = image.map {
                    BandRGB(r: UInt8(Int($0.r) * num / den), g: UInt8(Int($0.g) * num / den), b: UInt8(Int($0.b) * num / den))
                }
            }
            out.append(BandFrame(durationMs: dur, leds: leds))
        }
        return out
    }

    static func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }
}
