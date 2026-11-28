import Foundation

/// What we expect a packet to do on a MagicBand+, derived from the bytes themselves via
/// `DisneyTlv` (see `BandEffectModel.from` in BandEffectModel+Parse.swift). Mirrors Android
/// `BandEffectModel.kt` and drives the Lab's pinned band preview.
///
/// The band has five LEDs — one at each corner of its square face and one in the centre. Zones
/// follow the numbering the public ESP32 listener uses (docs/PROTOCOL.md §6a):
/// Z1 bottom-left · Z2 top-left · Z3 centre · Z4 top-right · Z5 bottom-right.
///
/// `perLed` is the resting colour of each zone (index 0 = Z1 … 4 = Z5), nil = off. Colours are
/// exact; motion and some LED orders are reproduced from other people's decoders and marked
/// `approximate`. Anything with no basis is `.none` with a note — never an invented effect.
///
/// `Codable`: the pure value type is also sent to the Apple Watch (the iPhone decodes its
/// last-sent packet with `from` and ships the result; the watch animates it with the shared
/// `BandLedAnimation`), so this struct — and only this struct, not the parser — compiles into the
/// watch target.
struct BandEffectModel: Equatable, Codable {
    enum Kind: String, Codable {
        case none, single, dual, rainbow, crossfade, pulseBurst, circle, rotate, toggle, twinkle,
             alternate, repeatFade, lightning, strobe, stepper, complex, ping, wand, rgb,
             flicker, centrePulse, comet
    }

    let kind: Kind
    /// 5-bit palette indexes in packet slot order.
    let colors: [Int]
    /// Resting colour per zone Z1..Z5, nil = off.
    let perLed: [Int?]
    /// Tail-byte low nibble — the tail byte's meaning is disputed, see PROTOCOL.md.
    let buzz: Int
    /// Duration in ms from the timing byte, 0 = unknown; `alwaysOn` when bit 7 is set.
    let durationMs: Int
    let fadeMs: Int
    let alwaysOn: Bool
    let approximate: Bool
    let note: String
    /// E908 only: the 24-bit colour the packet asks for, scaled from 6-bit channels.
    var rgb: Int? = nil

    /// True when the packet is expected to light the band's LEDs. Wake pings, beacons, wand colours
    /// and show-control records with no known light are false — the Scan strip only follows these.
    var lightsBand: Bool { kind != Kind.none && kind != Kind.ping && kind != Kind.wand }

    static let off: [Int?] = [nil, nil, nil, nil, nil]
    static let empty = BandEffectModel(kind: .none, colors: [], perLed: off, buzz: 0, durationMs: 0, fadeMs: 0, alwaysOn: false, approximate: false, note: "No packet")

    static func all(_ c: Int?) -> [Int?] { [c, c, c, c, c] }
    /// Centre (Z3) one colour, the four corners another.
    static func centreCorners(_ centre: Int?, _ corners: Int?) -> [Int?] { [corners, corners, centre, corners, corners] }

    /// Body byte 1: bits 0-3 count, bit 6 ×3.1 s else ×1.5 s, bits 4-5 fade seconds, bit 7 always-on.
    static func timing(_ b: Int?) -> (durationMs: Int, fadeMs: Int, alwaysOn: Bool) {
        guard let b else { return (0, 0, false) }
        let count = b & 0x0F
        // Single-precision on purpose: Android does this in 32-bit floats and truncates, so
        // 3 × 3.1 s comes out as 9299 ms. Doubles would give 9300.
        let unit: Float = ((b >> 6) & 1) == 1 ? 3.1 : 1.5
        let secs: Float = Float(count) * unit
        let durationMs = Int(secs * 1000)
        let fadeMs = ((b >> 4) & 0x03) * 1000
        let alwaysOn = ((b >> 7) & 1) == 1
        return (durationMs, fadeMs, alwaysOn)
    }
}
