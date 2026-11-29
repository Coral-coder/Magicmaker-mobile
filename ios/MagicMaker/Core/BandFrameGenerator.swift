import Foundation

// What a MagicBand+ actually shows for a received `8301 … E9 <len> <body>` effect, frame by frame.
//
// The frames come from BandEngine: a behavioural model of the band's own light engine (its effect
// program interpreter, motion engine and frame builders), checked frame-for-frame in CI against the
// band firmware run under emulation on 8,241 effects (every one the app ships plus random and
// structured fuzz). The band does not animate with continuous curves: it GENERATES an
// `animagictotl` blob from the packet and its LED player holds each frame for its duration:
//
//   MAIN  30 frames, each held `stepMs` = {50,100,250,500}[body[1] >> 6] ms (100 if body[1]==0),
//         played `repeats` = max(1, body[1] & 0x0F) times;
//   FADE  9-10 frames ramping to black over {0,500,1000,2000}[(body[1]>>4)&3] ms (motion keeps
//         running while it ramps), the first held {0,500,1000,2000}[body[0] >> 6] ms when set,
//         the last (black) for 200 ms; the fade starts the moment the last repeat ends;
//   start deferred by (body[0] & 0x3F) * 20 ms.
//
// The whole timeline (pre-delay, repeats, fade start) was also checked against the band's LED
// player itself running under emulation. A body the band ignores yields no timeline.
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

    /// How this LED value looks on the band, as display RGB 0...1. The band drives its LEDs with
    /// linear PWM and the eye sees brightness roughly as a 1/2.2 power, so a dim LED value still
    /// glows (level = (max/255)^(1/2.2)); the hue keeps the LED's channel ratios, deepened a little
    /// (ratio^1.35) the way the saturated diffuser reads in person instead of a pale screen colour.
    var display: (r: Double, g: Double, b: Double) {
        let m: Double = Double(max(r, max(g, b)))
        if m == 0 { return (0, 0, 0) }
        let level: Double = pow(m / 255.0, 1.0 / 2.2)
        func ch(_ v: UInt8) -> Double { pow(Double(v) / m, 1.35) * level }
        return (ch(r), ch(g), ch(b))
    }
}

/// Where each of the band's five LEDs sits on its face, as (column, row) in a 3 x 3 grid
/// (0 = left/top, 2 = right/bottom). LED0 is the centre core: the firmware's own layouts address it
/// alone ("LED0 only", "LED0 + LED1…4 in one colour"). LED1…4 are the corners in ring order,
/// clockwise from top-right. Confirmed on a real band with one single-LED packet per LED
/// (8301E905000F0F35B0 lights LED0, 8301E905000F0E35B0/55/75/95 light LED1…4).
enum BandLayout {
    static let spot: [(col: Int, row: Int)] = [
        (col: 1, row: 1),   // LED0 centre core
        (col: 2, row: 0),   // LED1 top-right
        (col: 2, row: 2),   // LED2 bottom-right
        (col: 0, row: 2),   // LED3 bottom-left
        (col: 0, row: 0),   // LED4 top-left
    ]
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
    /// True when every frame is the band's own output (always, now that BandEngine models the whole
    /// light engine; kept so views can still flag an approximation should one ever be introduced).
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
    /// The timeline for a whole packet (hex, any separators), or nil when it carries no E9 effect
    /// or the band ignores it.
    static func timeline(fromHex hex: String) -> BandTimeline? {
        guard let parsed = DisneyTlv.parse(HexUtils.canonicalHex(hex)), let e = parsed.effect else { return nil }
        return timeline(body: e.value)
    }

    /// The timeline for an E9 record's value bytes, or nil when the band ignores them.
    static func timeline(body: [UInt8]) -> BandTimeline? {
        guard let frames = BandEngine.render(body: body) else { return nil }
        let b0: Int = Int(body[0])
        let b1: Int = Int(body[1])
        let repeats: Int = b1 == 0 ? 1 : max(1, b1 & 0x0F)
        return BandTimeline(preDelayMs: (b0 & 0x3F) * 20, main: frames.main, repeats: repeats,
                            fade: frames.fade, exact: true)
    }
}
