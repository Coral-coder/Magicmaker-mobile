import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Direct BLE GATT protocol, unlocked color palettes, and `animagictotl` sequence generator for
// retail MagicBand+ hardware over the Amazon AMA / Alexa Gadgets GATT service (0xFE03).
//
// Port of Android `core/MagicBandDirectProtocol.kt`. Foundation-only (compiles on Linux CI).

enum MagicBandDirectProtocol {
    // MARK: - BLE GATT UUIDs (AMA Service 0xFE03)

    static let amaServiceUUIDString: String = "0000FE03-0000-1000-8000-00805F9B34FB"
    static let amaServiceShortUUIDString: String = "FE03"
    /// Phone -> Band (Write with response, encrypted/bonded).
    static let amaRxCharUUIDString: String = "F04EB177-3005-43A7-AC61-A390DDF83076"
    /// Band -> Phone (Notify, encrypted/bonded).
    static let amaTxCharUUIDString: String = "2BEEA05B-1879-4BB4-8A2F-72641F82420B"

    // MARK: - Namespaces & Directives

    static let nsDiscovery: String = "Alexa.Discovery"
    static let nsInPark: String = "Custom.DisneyMagicBand.InPark"
    static let nsAsset: String = "Custom.DisneyMagicBand.Asset"
    static let nsAnimation: String = "Custom.DisneyMagicBand.Animation"

    static let dirDiscover: String = "Discover"
    static let evtDiscoverResponse: String = "Discover.Response"
    static let dirSetPersonalizedColor: String = "SetPersonalizedColor"
    static let dirGetPersonalizedColor: String = "GetPersonalizedColor"
    static let dirCustomizeAsset: String = "CustomizeAsset"
    static let dirPlayCustomAnimation: String = "PlayCustomAnimation"

    /// AMA BLE stream IDs verified against MagicBand+ 61.gbl firmware (`rx_decode` 0x36276 / `0x319bc`).
    static let amaStreamControl: UInt8 = 0
    static let amaStreamGadget: UInt8 = 6

    /// AMA Stream 0 ControlEnvelope command IDs (`0x3755c` & `0x35270` in 61.gbl).
    static let cmdGetDeviceInformation: Int = 20
    static let cmdGetDeviceConfiguration: Int = 21
    static let cmdGetDeviceFeatures: Int = 28
    static let cmdGetFirmwareInformation: Int = 90
    static let cmdGetCentralInformation: Int = 103

    /// AMA CentralInformation.Platform enum (`0x0adc7d` in 61.gbl).
    static let platformIOS: Int = 1
    static let platformAndroid: Int = 2

    /// Primary light-up theme swirl slots in MagicBand+ asset storage (slots 3, 4, 5).
    static let defaultThemeSlots: [Int] = [3, 4, 5]

    // MARK: - Slot targets

    enum AssetTarget: String, CaseIterable, Identifiable {
        case defaultTheme
        case slot3
        case slot4
        case slot5
        case slot0
        case slot2
        case slot6
        case slot7

        var id: String { rawValue }

        var label: String {
            switch self {
            case .defaultTheme: return "DEFAULT THEME (3-5)"
            case .slot3: return "SLOT 3"
            case .slot4: return "SLOT 4"
            case .slot5: return "SLOT 5"
            case .slot0: return "SLOT 0 (WAKE)"
            case .slot2: return "SLOT 2 (PAIRED)"
            case .slot6: return "SLOT 6 (SHOW A)"
            case .slot7: return "SLOT 7 (SHOW B)"
            }
        }

        var slotIds: [Int] {
            switch self {
            case .defaultTheme: return [3, 4, 5]
            case .slot3: return [3]
            case .slot4: return [4]
            case .slot5: return [5]
            case .slot0: return [0]
            case .slot2: return [2]
            case .slot6: return [6]
            case .slot7: return [7]
            }
        }

        var note: String {
            switch self {
            case .defaultTheme: return "Primary light-up theme swirl slots"
            case .slot3: return "Theme swirl slot 3"
            case .slot4: return "Theme swirl slot 4"
            case .slot5: return "Theme swirl slot 5"
            case .slot0: return "Power-on / wake spin slot"
            case .slot2: return "Connected / paired confirmation slot"
            case .slot6: return "Multi-LED theme slot 6"
            case .slot7: return "Multi-LED theme slot 7"
            }
        }
    }

    // MARK: - Unlocked Color Palettes

    struct ColorPalette: Identifiable, Equatable {
        let id: String
        let name: String
        let category: String
        let primary: RGB8
        let secondary: RGB8
        let accent: RGB8

        var colors: [RGB8] { [primary, secondary, accent] }

        var personalizedBytes: [UInt8] {
            [primary.r, primary.g, primary.b, secondary.r, secondary.g, secondary.b, accent.r, accent.g, accent.b]
        }
    }

    static let palettes: [ColorPalette] = [
        ColorPalette(id: "classic_cyan", name: "Classic Cyan", category: "CLASSIC",
                     primary: RGB8(r: 0, g: 210, b: 255), secondary: RGB8(r: 0, g: 80, b: 255), accent: RGB8(r: 180, g: 245, b: 255)),
        ColorPalette(id: "sorcerer", name: "Sorcerer Mickey", category: "CLASSIC",
                     primary: RGB8(r: 20, g: 60, b: 255), secondary: RGB8(r: 255, g: 200, b: 0), accent: RGB8(r: 220, g: 20, b: 40)),
        ColorPalette(id: "enchanted_rainbow", name: "Enchanted Rainbow", category: "CLASSIC",
                     primary: RGB8(r: 255, g: 30, b: 60), secondary: RGB8(r: 30, g: 220, b: 90), accent: RGB8(r: 40, g: 120, b: 255)),
        ColorPalette(id: "figment", name: "Figment Spark", category: "PARK",
                     primary: RGB8(r: 160, g: 40, b: 255), secondary: RGB8(r: 255, g: 130, b: 0), accent: RGB8(r: 255, g: 220, b: 40)),
        ColorPalette(id: "haunted", name: "Haunted Mansion", category: "PARK",
                     primary: RGB8(r: 40, g: 255, b: 110), secondary: RGB8(r: 130, g: 20, b: 220), accent: RGB8(r: 0, g: 190, b: 160)),
        ColorPalette(id: "epcot_prism", name: "EPCOT Prism", category: "PARK",
                     primary: RGB8(r: 0, g: 230, b: 255), secondary: RGB8(r: 255, g: 40, b: 200), accent: RGB8(r: 255, g: 210, b: 40)),
        ColorPalette(id: "tiki_tropical", name: "Tiki Tropical", category: "PARK",
                     primary: RGB8(r: 0, g: 220, b: 170), secondary: RGB8(r: 255, g: 110, b: 20), accent: RGB8(r: 255, g: 215, b: 0)),
        ColorPalette(id: "main_street", name: "Main Street Gold", category: "PARK",
                     primary: RGB8(r: 255, g: 190, b: 50), secondary: RGB8(r: 255, g: 240, b: 190), accent: RGB8(r: 255, g: 110, b: 30)),
        ColorPalette(id: "jedi_saber", name: "Jedi Saber", category: "GALAXY",
                     primary: RGB8(r: 0, g: 140, b: 255), secondary: RGB8(r: 40, g: 255, b: 90), accent: RGB8(r: 190, g: 240, b: 255)),
        ColorPalette(id: "sith_crimson", name: "Sith Crimson", category: "GALAXY",
                     primary: RGB8(r: 255, g: 10, b: 15), secondary: RGB8(r: 180, g: 0, b: 40), accent: RGB8(r: 255, g: 90, b: 30)),
        ColorPalette(id: "ahsoka_nebula", name: "Galaxy Nebula", category: "GALAXY",
                     primary: RGB8(r: 140, g: 60, b: 255), secondary: RGB8(r: 0, g: 200, b: 255), accent: RGB8(r: 255, g: 80, b: 190)),
        ColorPalette(id: "frozen_ice", name: "Frozen Ice", category: "CHARACTER",
                     primary: RGB8(r: 100, g: 220, b: 255), secondary: RGB8(r: 210, g: 245, b: 255), accent: RGB8(r: 60, g: 110, b: 255)),
        ColorPalette(id: "enchanted_rose", name: "Enchanted Rose", category: "CHARACTER",
                     primary: RGB8(r: 255, g: 30, b: 110), secondary: RGB8(r: 255, g: 160, b: 200), accent: RGB8(r: 255, g: 200, b: 40)),
        ColorPalette(id: "princess_aurora", name: "Royal Aurora", category: "CHARACTER",
                     primary: RGB8(r: 255, g: 70, b: 170), secondary: RGB8(r: 80, g: 170, b: 255), accent: RGB8(r: 255, g: 225, b: 140)),
        ColorPalette(id: "villains_toxic", name: "Villains Toxic", category: "CHARACTER",
                     primary: RGB8(r: 140, g: 255, b: 0), secondary: RGB8(r: 150, g: 0, b: 230), accent: RGB8(r: 255, g: 0, b: 90)),
        ColorPalette(id: "pixar_ball", name: "Pixar Luxo", category: "CHARACTER",
                     primary: RGB8(r: 255, g: 210, b: 0), secondary: RGB8(r: 0, g: 130, b: 255), accent: RGB8(r: 255, g: 35, b: 35)),
        ColorPalette(id: "holiday_festive", name: "Holiday Festive", category: "SEASONAL",
                     primary: RGB8(r: 255, g: 20, b: 25), secondary: RGB8(r: 20, g: 230, b: 50), accent: RGB8(r: 255, g: 210, b: 80)),
        ColorPalette(id: "pride_spectrum", name: "Pride Spectrum", category: "SEASONAL",
                     primary: RGB8(r: 255, g: 45, b: 85), secondary: RGB8(r: 255, g: 205, b: 0), accent: RGB8(r: 90, g: 140, b: 255)),
    ]

    // MARK: - Sequence Styles & Generator

    enum SequenceStyle: String, CaseIterable, Identifiable {
        case swirl
        case breathe
        case comet
        case pulse
        case sparkle
        case dualSpin
        case rainbowWheel
        case solidGlow
        case fromLab

        var id: String { rawValue }

        var label: String {
            switch self {
            case .swirl: return "SWIRL"
            case .breathe: return "BREATHE"
            case .comet: return "COMET"
            case .pulse: return "PULSE"
            case .sparkle: return "SPARKLE"
            case .dualSpin: return "DUAL SPIN"
            case .rainbowWheel: return "SPECTRUM"
            case .solidGlow: return "SOLID"
            case .fromLab: return "FROM LAB"
            }
        }

        var note: String {
            switch self {
            case .swirl: return "Smooth 12-frame ring rotation matching the band's default theme"
            case .breathe: return "Soft breathing fade across primary, secondary, and accent"
            case .comet: return "Bright comet chasing around the 4 corners with a glowing centre"
            case .pulse: return "Rhythmic dual-zone centre/corners pulse"
            case .sparkle: return "Twinkling starlight bursts across all 5 LEDs"
            case .dualSpin: return "Two opposing colours spinning around the ring"
            case .rainbowWheel: return "Full-hue rotating wheel tinted by your palette"
            case .solidGlow: return "Clean ramp-in steady glow in your palette"
            case .fromLab: return "Converts your current Lab effect directly into a band sequence"
            }
        }
    }

    static func generateSequence(
        palette: ColorPalette,
        style: SequenceStyle,
        speedMs: Int = 130,
        labHex: String = ""
    ) -> [AnimagictotlFrame] {
        let step: Int = max(50, min(600, speedMs))
        let c0: RGB8 = palette.primary
        let c1: RGB8 = palette.secondary
        let c2: RGB8 = palette.accent

        if style == .fromLab && !labHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let fromLab = framesFromLabHex(labHex), !fromLab.isEmpty {
                return fromLab
            }
        }

        let frames: [AnimagictotlFrame]
        switch style {
        case .swirl, .fromLab: frames = buildSwirl(c0, c1, c2, step)
        case .breathe: frames = buildBreathe(c0, c1, c2, step)
        case .comet: frames = buildComet(c0, c1, c2, step)
        case .pulse: frames = buildPulse(c0, c1, c2, step)
        case .sparkle: frames = buildSparkle(c0, c1, c2, step)
        case .dualSpin: frames = buildDualSpin(c0, c1, c2, step)
        case .rainbowWheel: frames = buildSpectrum(c0, c1, c2, step)
        case .solidGlow: frames = buildSolidGlow(c0, c1, c2, step)
        }
        return clampFrames(frames)
    }

    static func framesFromLabHex(_ hex: String) -> [AnimagictotlFrame]? {
        guard let tl: BandTimeline = BandFrameGenerator.timeline(fromHex: hex) else { return nil }
        var raw: [AnimagictotlFrame] = []
        raw.reserveCapacity(tl.main.count)
        for f in tl.main {
            var leds: [RGB8] = []
            leds.reserveCapacity(5)
            for idx: Int in 0..<5 {
                let rgb: BandRGB = idx < f.leds.count ? f.leds[idx] : BandRGB.off
                leds.append(RGB8(r: rgb.r, g: rgb.g, b: rgb.b))
            }
            raw.append(AnimagictotlFrame(durationMs: max(30, f.durationMs), leds: leds))
        }
        if raw.isEmpty { return nil }
        var coalesced: [AnimagictotlFrame] = []
        for f in raw {
            if let last = coalesced.last, last.leds == f.leds {
                let nextDur: Int = min(10_000, last.durationMs + f.durationMs)
                coalesced[coalesced.count - 1] = AnimagictotlFrame(durationMs: nextDur, leds: last.leds)
            } else {
                coalesced.append(f)
            }
        }
        return clampFrames(coalesced)
    }

    private static func clampFrames(_ frames: [AnimagictotlFrame]) -> [AnimagictotlFrame] {
        let limit: Int = Animagictotl.maxCustomAssetFrames
        if frames.count <= limit { return frames }
        var out: [AnimagictotlFrame] = []
        out.reserveCapacity(limit)
        let strideVal: Double = Double(frames.count) / Double(limit)
        for i: Int in 0..<limit {
            let idx: Int = min(frames.count - 1, Int(Double(i) * strideVal))
            out.append(frames[idx])
        }
        return out
    }

    private static func buildSwirl(_ c0: RGB8, _ c1: RGB8, _ c2: RGB8, _ step: Int) -> [AnimagictotlFrame] {
        let count: Int = 12
        var out: [AnimagictotlFrame] = []
        for k: Int in 0..<count {
            let phase: Double = Double(k) / Double(count)
            let centre: RGB8 = lerp(c0, c2, 0.5 - 0.5 * cos(phase * 2.0 * Double.pi))
            var leds: [RGB8] = [centre]
            for pos: Int in 0..<4 {
                let p: Double = (phase * 4.0 + Double(pos)).truncatingRemainder(dividingBy: 4.0)
                let col: RGB8
                if p < 1.33 {
                    col = lerp(c0, c1, p / 1.33)
                } else if p < 2.66 {
                    col = lerp(c1, c2, (p - 1.33) / 1.33)
                } else {
                    col = lerp(c2, c0, (p - 2.66) / 1.34)
                }
                leds.append(col)
            }
            out.append(AnimagictotlFrame(durationMs: step, leds: leds))
        }
        return out
    }

    private static func buildBreathe(_ c0: RGB8, _ c1: RGB8, _ c2: RGB8, _ step: Int) -> [AnimagictotlFrame] {
        let count: Int = 16
        var out: [AnimagictotlFrame] = []
        for k: Int in 0..<count {
            let t: Double = Double(k) / Double(count)
            let level: Double = 0.15 + 0.85 * (0.5 - 0.5 * cos(t * 2.0 * Double.pi))
            let blended: RGB8 = t < 0.5 ? lerp(c0, c1, t * 2.0) : lerp(c1, c0, (t - 0.5) * 2.0)
            let body: RGB8 = scale(blended, level)
            let centre: RGB8 = scale(lerp(c2, c0, 0.5 + 0.5 * sin(t * 2.0 * Double.pi)), level)
            out.append(AnimagictotlFrame(durationMs: step, leds: [centre, body, body, body, body]))
        }
        return out
    }

    private static func buildComet(_ c0: RGB8, _ c1: RGB8, _ c2: RGB8, _ step: Int) -> [AnimagictotlFrame] {
        let count: Int = 12
        var out: [AnimagictotlFrame] = []
        for k: Int in 0..<count {
            let head: Int = k % 4
            let centre: RGB8 = scale(c2, 0.45 + 0.55 * (0.5 - 0.5 * cos(Double(k) * 2.0 * Double.pi / Double(count))))
            var leds: [RGB8] = [centre]
            for pos: Int in 0..<4 {
                let dist: Int = (head - pos + 4) % 4
                let col: RGB8
                if dist == 0 {
                    col = c0
                } else if dist == 1 {
                    col = scale(lerp(c0, c1, 0.5), 0.72)
                } else if dist == 2 {
                    col = scale(c1, 0.35)
                } else {
                    col = scale(c1, 0.10)
                }
                leds.append(col)
            }
            out.append(AnimagictotlFrame(durationMs: step, leds: leds))
        }
        return out
    }

    private static func buildPulse(_ c0: RGB8, _ c1: RGB8, _ c2: RGB8, _ step: Int) -> [AnimagictotlFrame] {
        let count: Int = 12
        var out: [AnimagictotlFrame] = []
        for k: Int in 0..<count {
            let a: Double = 0.5 - 0.5 * cos(Double(k) * 2.0 * Double.pi / Double(count))
            let b: Double = 1.0 - a
            let centre: RGB8 = lerp(scale(c2, 0.25), c0, a)
            let corner: RGB8 = lerp(scale(c0, 0.20), c1, b)
            out.append(AnimagictotlFrame(durationMs: step, leds: [centre, corner, corner, corner, corner]))
        }
        return out
    }

    private static func buildSparkle(_ c0: RGB8, _ c1: RGB8, _ c2: RGB8, _ step: Int) -> [AnimagictotlFrame] {
        let pattern: [Int] = [0, 2, 4, 1, 3, 2, 0, 3, 1, 4, 0, 2, 3, 1]
        var out: [AnimagictotlFrame] = []
        for k: Int in 0..<pattern.count {
            let litA: Int = pattern[k]
            let litB: Int = pattern[(k + 5) % pattern.count]
            var leds: [RGB8] = []
            for idx: Int in 0..<5 {
                if idx == litA {
                    leds.append(c2)
                } else if idx == litB {
                    leds.append(c0)
                } else {
                    leds.append(scale(c1, 0.22))
                }
            }
            out.append(AnimagictotlFrame(durationMs: max(70, step), leds: leds))
        }
        return out
    }

    private static func buildDualSpin(_ c0: RGB8, _ c1: RGB8, _ c2: RGB8, _ step: Int) -> [AnimagictotlFrame] {
        let count: Int = 8
        var out: [AnimagictotlFrame] = []
        for k: Int in 0..<count {
            let rot: Int = k % 4
            let centre: RGB8 = (k & 1) == 0 ? c2 : lerp(c0, c1, 0.5)
            var leds: [RGB8] = [centre]
            for pos: Int in 0..<4 {
                leds.append(((pos + rot) & 1) == 0 ? c0 : c1)
            }
            out.append(AnimagictotlFrame(durationMs: step, leds: leds))
        }
        return out
    }

    private static func buildSpectrum(_ c0: RGB8, _ c1: RGB8, _ c2: RGB8, _ step: Int) -> [AnimagictotlFrame] {
        let stops: [RGB8] = [
            c0,
            RGB8(r: 255, g: 60, b: 60),
            RGB8(r: 255, g: 200, b: 0),
            c1,
            RGB8(r: 0, g: 220, b: 140),
            RGB8(r: 0, g: 150, b: 255),
            c2,
            RGB8(r: 180, g: 50, b: 255),
        ]
        let count: Int = 16
        var out: [AnimagictotlFrame] = []
        for k: Int in 0..<count {
            var leds: [RGB8] = []
            for idx: Int in 0..<5 {
                let rawPos: Double = (Double(k) / Double(count)) * Double(stops.count) + Double(idx) * 1.1
                let pos: Double = rawPos.truncatingRemainder(dividingBy: Double(stops.count))
                let i0: Int = Int(pos) % stops.count
                let i1: Int = (i0 + 1) % stops.count
                leds.append(lerp(stops[i0], stops[i1], pos - Double(Int(pos))))
            }
            out.append(AnimagictotlFrame(durationMs: step, leds: leds))
        }
        return out
    }

    private static func buildSolidGlow(_ c0: RGB8, _ c1: RGB8, _ c2: RGB8, _ step: Int) -> [AnimagictotlFrame] {
        let ramp: [Double] = [0.25, 0.60, 0.90, 1.0, 1.0, 0.80, 0.45, 0.15]
        var out: [AnimagictotlFrame] = []
        for idx: Int in 0..<ramp.count {
            let lvl: Double = ramp[idx]
            let dur: Int = (idx == 3 || idx == 4) ? max(400, step * 4) : step
            out.append(AnimagictotlFrame(durationMs: dur, leds: [
                scale(c2, lvl), scale(c0, lvl), scale(c1, lvl), scale(c0, lvl), scale(c1, lvl)
            ]))
        }
        return out
    }

    private static func clampByte(_ v: Double) -> UInt8 {
        let n: Int = Int(v.rounded())
        if n <= 0 { return 0 }
        if n >= 255 { return 255 }
        return UInt8(n)
    }

    private static func lerp(_ a: RGB8, _ b: RGB8, _ t: Double) -> RGB8 {
        let f: Double = max(0.0, min(1.0, t))
        return RGB8(
            r: clampByte(Double(a.r) + (Double(b.r) - Double(a.r)) * f),
            g: clampByte(Double(a.g) + (Double(b.g) - Double(a.g)) * f),
            b: clampByte(Double(a.b) + (Double(b.b) - Double(a.b)) * f)
        )
    }

    private static func scale(_ c: RGB8, _ factor: Double) -> RGB8 {
        let f: Double = max(0.0, min(1.0, factor))
        return RGB8(
            r: clampByte(Double(c.r) * f),
            g: clampByte(Double(c.g) * f),
            b: clampByte(Double(c.b) * f)
        )
    }

    // MARK: - Directive & Nanopb Builders

    static func encodeSetPersonalizedColorPayload(_ c1: RGB8, _ c2: RGB8, _ c3: RGB8) -> Data {
        var pb = ProtoWriter()
        pb.writeVarintField(1, UInt32(c1.r))
        pb.writeVarintField(2, UInt32(c1.g))
        pb.writeVarintField(3, UInt32(c1.b))
        pb.writeVarintField(4, UInt32(c2.r))
        pb.writeVarintField(5, UInt32(c2.g))
        pb.writeVarintField(6, UInt32(c2.b))
        pb.writeVarintField(7, UInt32(c3.r))
        pb.writeVarintField(8, UInt32(c3.g))
        pb.writeVarintField(9, UInt32(c3.b))
        return Data(pb.bytes)
    }

    static func encodeCustomizeAssetPayload(assetId: Int, animBytes: Data) -> Data? {
        guard assetId >= 0, assetId <= 127, animBytes.count <= Animagictotl.maxCustomAssetBytes else {
            return nil
        }
        var pb = ProtoWriter()
        pb.writeVarintField(1, 0) // asset_type = LED
        pb.writeVarintField(2, UInt32(assetId))
        pb.writeBytesField(3, [UInt8](animBytes))
        return Data(pb.bytes)
    }

    static func encodePlayCustomAnimationPayload(
        animBytes: Data,
        delayMs: Int = 0,
        priority: Int = 0,
        loopCount: Int = 2
    ) -> Data {
        var pb = ProtoWriter()
        pb.writeVarintField(1, 0) // asset_type = LED
        pb.writeVarintField(2, UInt32(max(0, delayMs)))
        pb.writeVarintField(3, UInt32(max(0, priority)))
        pb.writeVarintField(4, UInt32(max(1, loopCount)))
        pb.writeBytesField(5, [UInt8](animBytes))
        return Data(pb.bytes)
    }

    /// Header ids the band sees for this app run (32 hex digits, as a UUID without dashes).
    private static let sessionMessageId: String = hexId()
    private static let sessionCorrelationToken: String = hexId()
    private static let sessionBearerToken: String = hexId()
    private static let payloadVersion: String = "3.0"

    private static func hexId() -> String {
        return UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    /// Envelope { header(1) = Header { namespace(1), name(2), messageId(3), correlationToken(4),
    /// payloadVersion(5) }, endpoint(2) = Endpoint { id(1) }, payload(3) }. There is no outer
    /// wrapper message: a header one level deeper is unreadable to the band.
    private static func buildEnvelope(namespace: String, name: String, endpointId: String, payload: [UInt8]) -> Data {
        var header = ProtoWriter()
        header.writeStringField(1, namespace)
        header.writeStringField(2, name)
        header.writeStringField(3, sessionMessageId)
        header.writeStringField(4, sessionCorrelationToken)
        header.writeStringField(5, payloadVersion)

        var envelope = ProtoWriter()
        envelope.writeBytesField(1, header.bytes)
        if !endpointId.isEmpty {
            var endpoint = ProtoWriter()
            endpoint.writeStringField(1, endpointId)
            envelope.writeBytesField(2, endpoint.bytes)
        }
        envelope.writeBytesField(3, payload)
        return Data(envelope.bytes)
    }

    /// A Custom.DisneyMagicBand.* directive. `endpointId` is the band's serial number (from
    /// GET_DEVICE_INFORMATION); the protobuf travels base64 encoded inside a small JSON object.
    static func buildDirectiveEnvelope(
        namespace: String,
        name: String,
        innerProtobuf: Data,
        endpointId: String = ""
    ) -> Data {
        return buildEnvelope(namespace: namespace, name: name, endpointId: endpointId,
                             payload: encodeJsonData(innerProtobuf))
    }

    /// `{"data":<base64>}`. The value is NOT quoted and each base64 line (76 characters) ends in a
    /// line feed: the band is known to accept exactly this form, so keep it byte for byte.
    static func encodeJsonData(_ inner: Data) -> [UInt8] {
        let b64: [UInt8] = Array(inner.base64EncodedString().utf8)
        var out: [UInt8] = Array("{\"data\":".utf8)
        var i: Int = 0
        while i < b64.count {
            let end: Int = min(i + 76, b64.count)
            out.append(contentsOf: b64[i..<end])
            out.append(0x0A)
            i = end
        }
        out.append(0x7D)
        return out
    }

    /// The protobuf inside a `{"data": ...}` payload, quoted or not. Empty when there is none.
    static func decodeJsonData(_ payload: [UInt8]) -> Data {
        guard let text = String(bytes: payload, encoding: .utf8),
              let key = text.range(of: "\"data\""),
              let colon = text[key.upperBound...].firstIndex(of: ":") else { return Data() }
        var b64: String = ""
        for ch in text[text.index(after: colon)...] {
            if ch == "}" || ch == "," { break }
            if ch == "\"" {
                if b64.isEmpty { continue }
                break
            }
            if ch == "\\" || ch.isWhitespace { continue }
            b64.append(ch)
        }
        return Data(base64Encoded: b64) ?? Data()
    }

    static func buildSetPersonalizedColorDirective(_ palette: ColorPalette, endpointId: String = "") -> Data {
        let inner: Data = encodeSetPersonalizedColorPayload(palette.primary, palette.secondary, palette.accent)
        return buildDirectiveEnvelope(namespace: nsInPark, name: dirSetPersonalizedColor, innerProtobuf: inner, endpointId: endpointId)
    }

    static func buildGetPersonalizedColorDirective(endpointId: String = "") -> Data {
        return buildDirectiveEnvelope(namespace: nsInPark, name: dirGetPersonalizedColor, innerProtobuf: Data(), endpointId: endpointId)
    }

    static func buildCustomizeAssetDirective(assetId: Int, frames: [AnimagictotlFrame], endpointId: String = "") -> Data? {
        let anim: Data = Animagictotl.encode(clampFrames(frames))
        guard let inner = encodeCustomizeAssetPayload(assetId: assetId, animBytes: anim) else { return nil }
        return buildDirectiveEnvelope(namespace: nsAsset, name: dirCustomizeAsset, innerProtobuf: inner, endpointId: endpointId)
    }

    static func buildPlayCustomAnimationDirective(
        frames: [AnimagictotlFrame],
        loopCount: Int = 2,
        endpointId: String = ""
    ) -> Data {
        let anim: Data = Animagictotl.encode(clampFrames(frames))
        let inner: Data = encodePlayCustomAnimationPayload(animBytes: anim, loopCount: loopCount)
        return buildDirectiveEnvelope(namespace: nsAnimation, name: dirPlayCustomAnimation, innerProtobuf: inner, endpointId: endpointId)
    }

    /// Alexa.Discovery / Discover, whose payload is Discover { scope(1) = Scope { bearerToken(1) = { token(1) } } }.
    static func buildDiscoverDirective() -> Data {
        var bearer = ProtoWriter()
        bearer.writeStringField(1, sessionBearerToken)
        var scope = ProtoWriter()
        scope.writeBytesField(1, bearer.bytes)
        var discover = ProtoWriter()
        discover.writeBytesField(1, scope.bytes)
        return buildEnvelope(namespace: nsDiscovery, name: dirDiscover, endpointId: "", payload: discover.bytes)
    }

    // MARK: - AMA Version Exchange & Stream 0 ControlEnvelope (verified against 61.gbl)

    struct AmaVersionInfo: Equatable {
        let major: Int
        let minor: Int
        let packetSize: Int
        let maxTransactionSize: Int
    }

    /// Parses the 20-byte AMA transport version packet (`FE 03 03 00 <pktSize:u16be> <maxTx:u16be> ...`).
    static func parseAmaVersionPacket(_ packet: Data) -> AmaVersionInfo? {
        let b: [UInt8] = [UInt8](packet)
        guard b.count >= 8, b[0] == 0xFE, b[1] == 0x03 else { return nil }
        let major: Int = Int(b[2])
        let minor: Int = Int(b[3])
        let pktSize: Int = (Int(b[4]) << 8) | Int(b[5])
        let maxTx: Int = (Int(b[6]) << 8) | Int(b[7])
        return AmaVersionInfo(major: major, minor: minor, packetSize: pktSize, maxTransactionSize: maxTx)
    }

    /// A Stream 0 ControlEnvelope request: the command number (field 1) and nothing else.
    static func buildControlCommand(_ command: Int) -> Data {
        var pb = ProtoWriter()
        pb.writeVarintField(1, UInt32(command))
        return Data(pb.bytes)
    }

    static func buildGetDeviceInformationControl() -> Data {
        return buildControlCommand(cmdGetDeviceInformation)
    }

    static func buildGetDeviceFeaturesControl() -> Data {
        return buildControlCommand(cmdGetDeviceFeatures)
    }

    static func buildGetFirmwareInformationControl() -> Data {
        return buildControlCommand(cmdGetFirmwareInformation)
    }

    /// Low nibble of a packet's first byte: the app id the band assigned (0...3) and a
    /// transaction number (0...3). The handshake always uses 0 / 0.
    static func transactionNibble(appId: Int, transaction: Int) -> Int {
        return ((appId & 0x03) << 2) | (transaction & 0x03)
    }

    /// The app id in a Custom.DisneyMagicBand.System / AppId event: AppIDEventPayload { app_id(1) }.
    static func parseAppId(_ innerProtobuf: Data) -> Int {
        var r = ProtoReader([UInt8](innerProtobuf))
        while r.hasMore {
            guard let tag = r.readTag() else { break }
            if tag == 0x08 { return Int((r.readVarint() ?? 0) & 0x03) }
            if !r.skip(Int(tag & 7)) { break }
        }
        return 0
    }

    /// Builds the Stream 0 `ControlEnvelope` response to `GET_CENTRAL_INFORMATION` (103),
    /// matching `0x34fc8` (`ama_gateway_platform_handler`) and nanopb `0x0adc7d`.
    static func buildCentralInformationResponse(name: String = "MagicMaker", platform: Int = platformIOS) -> Data {
        let safeName: String = String(name.prefix(31))
        var central = ProtoWriter()
        central.writeStringField(1, safeName)
        central.writeVarintField(2, UInt32(platform))

        var resp = ProtoWriter()
        resp.writeVarintField(1, 0) // ErrorCode.SUCCESS
        resp.writeBytesField(13, central.bytes)

        var env = ProtoWriter()
        env.writeVarintField(1, UInt32(cmdGetCentralInformation))
        env.writeBytesField(9, resp.bytes)
        return Data(env.bytes)
    }

    struct ControlMessage: Equatable {
        let command: Int
        let isResponse: Bool
        let errorCode: Int
        let deviceSerial: String
        let deviceName: String
    }

    /// Parses an incoming Stream 0 `ControlEnvelope` (either a command from the band or a response).
    static func parseControlEnvelope(_ data: Data) -> ControlMessage? {
        var command: Int = -1
        var responseBytes: [UInt8]? = nil
        var r = ProtoReader([UInt8](data))
        while r.hasMore {
            guard let tag = r.readTag() else { break }
            let field: Int = Int(tag >> 3)
            let wire: Int = Int(tag & 7)
            if field == 1 && wire == 0 {
                guard let v = r.readVarint() else { break }
                command = Int(v)
            } else if field == 9 && wire == 2 {
                guard let b = r.readBytes() else { break }
                responseBytes = b
            } else {
                if !r.skip(wire) { break }
            }
        }
        guard command >= 0 else { return nil }
        guard let rb = responseBytes else {
            return ControlMessage(command: command, isResponse: false, errorCode: 0, deviceSerial: "", deviceName: "")
        }
        var errorCode: Int = 0
        var devInfoBytes: [UInt8]? = nil
        var rr = ProtoReader(rb)
        while rr.hasMore {
            guard let tag = rr.readTag() else { break }
            let field: Int = Int(tag >> 3)
            let wire: Int = Int(tag & 7)
            if field == 1 && wire == 0 {
                guard let v = rr.readVarint() else { break }
                errorCode = Int(v)
            } else if field == 3 && wire == 2 {
                guard let b = rr.readBytes() else { break }
                devInfoBytes = b
            } else {
                if !rr.skip(wire) { break }
            }
        }
        var serial: String = ""
        var name: String = ""
        if let db = devInfoBytes {
            var dr = ProtoReader(db)
            while dr.hasMore {
                guard let tag = dr.readTag() else { break }
                let field: Int = Int(tag >> 3)
                let wire: Int = Int(tag & 7)
                if wire == 2 {
                    guard let b = dr.readBytes() else { break }
                    let s: String = String(bytes: b, encoding: .utf8) ?? ""
                    if field == 1 { serial = s }
                    else if field == 2 { name = s }
                } else {
                    if !dr.skip(wire) { break }
                }
            }
        }
        return ControlMessage(command: command, isResponse: true, errorCode: errorCode, deviceSerial: serial, deviceName: name)
    }

    /// 6-byte AMA transport ACK/NACK packet matching `0x367a0` in 61.gbl.
    static func buildAmaAck(streamId: UInt8, txnId: Int, success: Bool = true) -> Data {
        let bytes: [UInt8] = [
            ((streamId & 0x0F) << 4) | UInt8(txnId & 0x0F),
            success ? 0x0E : 0x0C,
            0x00,
            0x02,
            0x01,
            success ? 0x00 : 0x01,
        ]
        return Data(bytes)
    }

    // MARK: - AMA BLE Transport Framing (verified against 61.gbl rx_decode & ama_serializer_process)

    static func frameAmaPacket(
        streamId: UInt8,
        payload: Data,
        txnId: Int,
        maxWriteBytes: Int = 20,
        requestAck: Bool = false
    ) -> [Data] {
        let raw: [UInt8] = [UInt8](payload)
        let mtu: Int = max(20, maxWriteBytes)
        let tid: UInt8 = UInt8(txnId & 0x0F)
        let totalLen: Int = raw.count
        let ackFlag: UInt8 = requestAck ? 0x02 : 0x00
        var out: [Data] = []
        var offset: Int = 0
        var seq: UInt8 = 0

        while offset < totalLen || out.isEmpty {
            let isFirst: Bool = (offset == 0)
            let baseHeaderSize: Int = isFirst ? 5 : 2
            let remaining: Int = totalLen - offset
            let maxSingleByteChunk: Int = min(255, mtu - baseHeaderSize - 1)
            let useExt: Bool = remaining > 255 && (mtu - baseHeaderSize - 2) > 255
            let maxChunk: Int = useExt ? (mtu - baseHeaderSize - 2) : max(1, maxSingleByteChunk)
            let chunkLen: Int = min(remaining, maxChunk)
            let isLast: Bool = (offset + chunkLen >= totalLen)
            let txnType: UInt8
            if isFirst {
                txnType = 0x00
            } else if isLast {
                txnType = 0x08
            } else {
                txnType = 0x04
            }
            let extFlag: UInt8 = useExt ? 0x01 : 0x00
            var pkt: [UInt8] = []
            pkt.reserveCapacity(baseHeaderSize + (useExt ? 2 : 1) + chunkLen)
            pkt.append(((streamId & 0x0F) << 4) | (tid & 0x0F))
            pkt.append(((seq & 0x0F) << 4) | txnType | ackFlag | extFlag)
            if isFirst {
                pkt.append(0x00)
                pkt.append(UInt8((totalLen >> 8) & 0xFF))
                pkt.append(UInt8(totalLen & 0xFF))
            }
            if useExt {
                pkt.append(UInt8((chunkLen >> 8) & 0xFF))
                pkt.append(UInt8(chunkLen & 0xFF))
            } else {
                pkt.append(UInt8(chunkLen & 0xFF))
            }
            if chunkLen > 0 {
                pkt.append(contentsOf: raw[offset..<(offset + chunkLen)])
            }
            out.append(Data(pkt))
            offset += chunkLen
            seq = (seq + 1) & 0x0F
            if totalLen == 0 { break }
        }
        return out
    }

    static func frameAmaGadget(
        payload: Data,
        txnId: Int,
        maxWriteBytes: Int = 20,
        requestAck: Bool = false
    ) -> [Data] {
        return frameAmaPacket(streamId: amaStreamGadget, payload: payload, txnId: txnId, maxWriteBytes: maxWriteBytes, requestAck: requestAck)
    }

    static func frameAmaControl(
        payload: Data,
        txnId: Int,
        maxWriteBytes: Int = 20,
        requestAck: Bool = false
    ) -> [Data] {
        return frameAmaPacket(streamId: amaStreamControl, payload: payload, txnId: txnId, maxWriteBytes: maxWriteBytes, requestAck: requestAck)
    }

    // MARK: - Incoming Multi-Stream AMA Reassembler & Response Decoder

    struct AmaFrame: Equatable {
        let streamId: UInt8
        let txnId: Int
        let ackRequested: Bool
        let payload: Data
    }

    struct IncomingEvent: Equatable {
        let namespace: String
        let name: String
        let innerProtobuf: Data
    }

    final class AmaStreamReassembler {
        private final class StreamBuf {
            var activeTxn: Int = -1
            var expectedTotal: Int = 0
            var ackRequested: Bool = false
            var buf: [UInt8] = []

            func reset() {
                activeTxn = -1
                expectedTotal = 0
                ackRequested = false
                buf = []
            }
        }

        private var streams: [UInt8: StreamBuf] = [:]

        func reset() {
            streams.removeAll()
        }

        func feed(_ packet: Data) -> AmaFrame? {
            let bytes: [UInt8] = [UInt8](packet)
            guard bytes.count >= 3 else { return nil }
            let b0: UInt8 = bytes[0]
            let b1: UInt8 = bytes[1]
            if b0 == 0xFE && b1 == 0x03 { return nil }
            let streamId: UInt8 = (b0 >> 4) & 0x0F
            guard streamId == MagicBandDirectProtocol.amaStreamControl
                || streamId == MagicBandDirectProtocol.amaStreamGadget
                || streamId == 7 else { return nil }
            let txnId: Int = Int(b0 & 0x0F)
            let txnType: UInt8 = b1 & 0x0C
            let ackReq: Bool = (b1 & 0x02) != 0
            let extLen: Bool = (b1 & 0x01) != 0
            if txnType == 0x0C { return nil }

            let st: StreamBuf
            if let existing = streams[streamId] {
                st = existing
            } else {
                let created = StreamBuf()
                streams[streamId] = created
                st = created
            }

            var pos: Int = 2
            if txnType == 0x00 {
                guard bytes.count >= 5 else { return nil }
                let total: Int = (Int(bytes[3]) << 8) | Int(bytes[4])
                guard total > 0, total <= 8192 else { st.reset(); return nil }
                st.activeTxn = txnId
                st.expectedTotal = total
                st.ackRequested = ackReq
                st.buf = []
                st.buf.reserveCapacity(total)
                pos = 5
            } else if txnId != st.activeTxn || st.expectedTotal <= 0 {
                return nil
            } else if ackReq {
                st.ackRequested = true
            }

            let chunkLen: Int
            if extLen {
                guard pos + 2 <= bytes.count else { return nil }
                chunkLen = (Int(bytes[pos]) << 8) | Int(bytes[pos + 1])
                pos += 2
            } else {
                guard pos + 1 <= bytes.count else { return nil }
                chunkLen = Int(bytes[pos])
                pos += 1
            }

            let avail: Int = min(chunkLen, min(bytes.count - pos, st.expectedTotal - st.buf.count))
            if avail > 0 {
                st.buf.append(contentsOf: bytes[pos..<(pos + avail)])
            }
            if st.buf.count >= st.expectedTotal {
                let complete = AmaFrame(
                    streamId: streamId,
                    txnId: st.activeTxn,
                    ackRequested: st.ackRequested,
                    payload: Data(st.buf)
                )
                st.reset()
                return complete
            }
            return nil
        }
    }

    static func parseEnvelope(_ data: Data) -> IncomingEvent? {
        // Envelope { header(1), endpoint(2), payload(3) }, as buildEnvelope.
        var headerBytes: [UInt8]? = nil
        var payloadBytes: [UInt8]? = nil
        var r = ProtoReader([UInt8](data))
        while r.hasMore {
            guard let tag = r.readTag() else { break }
            let field: Int = Int(tag >> 3)
            let wire: Int = Int(tag & 7)
            if wire == 2 {
                guard let b = r.readBytes() else { break }
                if field == 1 { headerBytes = b }
                else if field == 3 { payloadBytes = b }
            } else {
                if !r.skip(wire) { break }
            }
        }
        guard let hb = headerBytes else { return nil }

        var ns: String = ""
        var name: String = ""
        var hr = ProtoReader(hb)
        while hr.hasMore {
            guard let tag = hr.readTag() else { break }
            let field: Int = Int(tag >> 3)
            let wire: Int = Int(tag & 7)
            if wire == 2 {
                guard let b = hr.readBytes() else { break }
                let s: String = String(bytes: b, encoding: .utf8) ?? ""
                if field == 1 { ns = s }
                else if field == 2 { name = s }
            } else {
                if !hr.skip(wire) { break }
            }
        }
        if ns.isEmpty && name.isEmpty { return nil }
        let inner: Data = payloadBytes.map { decodeJsonData($0) } ?? Data()
        return IncomingEvent(namespace: ns, name: name, innerProtobuf: inner)
    }

    static func parsePersonalizedColorStatus(_ innerProtobuf: Data) -> [RGB8]? {
        var vals: [UInt8] = Array(repeating: 0, count: 9)
        var found: Int = 0
        var r = ProtoReader([UInt8](innerProtobuf))
        while r.hasMore {
            guard let tag = r.readTag() else { break }
            let field: Int = Int(tag >> 3)
            let wire: Int = Int(tag & 7)
            if wire == 0 && field >= 1 && field <= 9 {
                guard let v = r.readVarint() else { break }
                vals[field - 1] = UInt8(v & 0xFF)
                found += 1
            } else {
                if !r.skip(wire) { break }
            }
        }
        if found == 0 { return nil }
        return [
            RGB8(r: vals[0], g: vals[1], b: vals[2]),
            RGB8(r: vals[3], g: vals[4], b: vals[5]),
            RGB8(r: vals[6], g: vals[7], b: vals[8]),
        ]
    }

    // MARK: - Minimal Protobuf Wire Writer / Reader

    private struct ProtoWriter {
        var bytes: [UInt8] = []

        mutating func writeVarint(_ value: UInt64) {
            var x: UInt64 = value
            while true {
                if (x & ~0x7F) == 0 {
                    bytes.append(UInt8(x & 0x7F))
                    return
                }
                bytes.append(UInt8((x & 0x7F) | 0x80))
                x >>= 7
            }
        }

        mutating func writeVarintField(_ field: Int, _ value: UInt32) {
            writeVarint(UInt64((field << 3) | 0))
            writeVarint(UInt64(value))
        }

        mutating func writeBytesField(_ field: Int, _ data: [UInt8]) {
            writeVarint(UInt64((field << 3) | 2))
            writeVarint(UInt64(data.count))
            bytes.append(contentsOf: data)
        }

        mutating func writeStringField(_ field: Int, _ text: String) {
            writeBytesField(field, Array(text.utf8))
        }
    }

    private struct ProtoReader {
        let data: [UInt8]
        var pos: Int = 0

        init(_ data: [UInt8]) {
            self.data = data
        }

        var hasMore: Bool { pos < data.count }

        mutating func readVarint() -> UInt64? {
            var shift: UInt64 = 0
            var res: UInt64 = 0
            while pos < data.count && shift < 64 {
                let b: UInt8 = data[pos]
                pos += 1
                res |= UInt64(b & 0x7F) << shift
                if (b & 0x80) == 0 { return res }
                shift += 7
            }
            return nil
        }

        mutating func readTag() -> UInt64? { readVarint() }

        mutating func readBytes() -> [UInt8]? {
            guard let n64 = readVarint(), n64 <= UInt64(data.count - pos) else { return nil }
            let n: Int = Int(n64)
            let out: [UInt8] = Array(data[pos..<(pos + n)])
            pos += n
            return out
        }

        mutating func skip(_ wire: Int) -> Bool {
            switch wire {
            case 0: return readVarint() != nil
            case 1:
                if pos + 8 <= data.count { pos += 8; return true }
                return false
            case 2: return readBytes() != nil
            case 5:
                if pos + 4 <= data.count { pos += 4; return true }
                return false
            default: return false
            }
        }
    }
}
