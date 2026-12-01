import SwiftUI

// Story skins for the standard (SwiftUI) screens: a colour palette, a corner style and a
// decorative header strip of plain shapes (arches, waves, domes, stars, a sun, ice, a ribbon,
// thorns). CLASSIC is the standard look unchanged. The VFD theme is separate and not affected.

/// The colours and shape style MMTheme hands to the standard screens.
struct MMPalette {
    let navy: Color
    let panel: Color
    let panelLine: Color
    let cyan: Color
    let cyanDim: Color
    let amber: Color
    let textPrimary: Color
    let textDim: Color
    let error: Color
    /// Corner radius of buttons and tab cells.
    let radius: CGFloat
    /// Serif titles.
    let serif: Bool
    /// A light background (dark text).
    let light: Bool
}

enum MMSkin: String, CaseIterable, Identifiable {
    case classic
    case rose
    case lagoon
    case palace
    case ball
    case savanna
    case ice
    case storybook
    case lair

    var id: String { rawValue }

    var label: String {
        switch self {
        case .classic: return "CLASSIC"
        case .rose: return "ENCHANTED ROSE"
        case .lagoon: return "LAGOON"
        case .palace: return "DESERT PALACE"
        case .ball: return "MIDNIGHT BALL"
        case .savanna: return "SAVANNA SUNRISE"
        case .ice: return "ICE PALACE"
        case .storybook: return "STORYBOOK"
        case .lair: return "VILLAIN'S LAIR"
        }
    }

    static let key: String = "MMSkin"

    /// The skin in use. Read on every colour lookup, so it is kept in memory.
    private(set) static var current: MMSkin = MMSkin(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .classic
    private(set) static var palette: MMPalette = MMSkin.current.makePalette()

    static func select(_ skin: MMSkin) {
        current = skin
        palette = skin.makePalette()
        UserDefaults.standard.set(skin.rawValue, forKey: key)
    }

    private static func rgb(_ hex: UInt32) -> Color {
        let r: Double = Double((hex >> 16) & 0xFF) / 255
        let g: Double = Double((hex >> 8) & 0xFF) / 255
        let b: Double = Double(hex & 0xFF) / 255
        return Color(red: r, green: g, blue: b)
    }

    static func color(_ hex: UInt32) -> Color {
        return rgb(hex)
    }

    private static func make(_ navy: UInt32, _ panel: UInt32, _ line: UInt32, _ accent: UInt32, _ accentDim: UInt32,
                             _ second: UInt32, _ text: UInt32, _ dim: UInt32, _ error: UInt32,
                             radius: CGFloat, serif: Bool, light: Bool = false) -> MMPalette {
        return MMPalette(navy: rgb(navy), panel: rgb(panel), panelLine: rgb(line), cyan: rgb(accent),
                         cyanDim: rgb(accentDim), amber: rgb(second), textPrimary: rgb(text), textDim: rgb(dim),
                         error: rgb(error), radius: radius, serif: serif, light: light)
    }

    func makePalette() -> MMPalette {
        switch self {
        case .classic:
            return MMSkin.make(0x060D18, 0x0C1E36, 0x1E3A5F, 0x5CE1E6, 0x2A8FA0, 0xFFB81C, 0xE8F4FF, 0x7FA3C4,
                               0xFF6B6B, radius: 4, serif: false)
        case .rose:
            return MMSkin.make(0x1C0810, 0x3A1220, 0x7A4A2A, 0xE9C46A, 0xB8892C, 0xFF5A78, 0xFFF3DF, 0xC9A58F,
                               0xFF7A6B, radius: 4, serif: true)
        case .lagoon:
            return MMSkin.make(0x04202B, 0x0B4756, 0x1F7F86, 0x39D0C8, 0x1F8F8C, 0xFF8F7A, 0xEAFFFB, 0x8FC9C9,
                               0xFF6B6B, radius: 16, serif: false)
        case .palace:
            return MMSkin.make(0x150F3A, 0x27195C, 0x5A3FA8, 0xFFD166, 0xC29A3A, 0x35D0C0, 0xFFF6E0, 0xB9A8E0,
                               0xFF7A8A, radius: 3, serif: true)
        case .ball:
            return MMSkin.make(0x0B1433, 0x16224D, 0x3A5296, 0xBCDCFF, 0x7FA8E8, 0xFFE9A8, 0xF2F8FF, 0x93A8D6,
                               0xFF8A9A, radius: 12, serif: true)
        case .savanna:
            return MMSkin.make(0x2A0F06, 0x47200D, 0x8A4A1E, 0xFFB347, 0xC97A2A, 0xFFE08A, 0xFFF0D6, 0xD9A57A,
                               0xFF6B5A, radius: 6, serif: false)
        case .ice:
            return MMSkin.make(0x0D2A47, 0x17456F, 0x5FA8D8, 0xE8F8FF, 0x8FD3FF, 0x6FD0FF, 0xFFFFFF, 0xA9CFE8,
                               0xFF8A9A, radius: 2, serif: false)
        case .storybook:
            return MMSkin.make(0xF4EAD2, 0xFBF4E2, 0xB8892C, 0xA32A2A, 0x7C1F1F, 0x8A5A00, 0x2B1D10, 0x7A654A,
                               0xB3261E, radius: 4, serif: true, light: true)
        case .lair:
            return MMSkin.make(0x0A0612, 0x1A0F2C, 0x4A2A80, 0x8DFF4A, 0x5FB52E, 0x8A4DFF, 0xF0E8FF, 0x9A86C0,
                               0xFF5A7A, radius: 0, serif: true)
        }
    }
}

/// The decorative strip under the telemetry bar: the skin's shapes with the tab's name on it.
/// Nothing is shown for CLASSIC.
struct MMSkinHeader: View {
    let skin: MMSkin
    let title: String

    static let height: CGFloat = 58

    var body: some View {
        if skin == .classic {
            EmptyView()
        } else {
            ZStack {
                Canvas { (ctx: inout GraphicsContext, size: CGSize) in
                    MMSkinArt.draw(&ctx, size: size, skin: skin)
                }
                Text(title.uppercased())
                    .font(.system(size: 20, weight: .bold, design: MMSkin.palette.serif ? .serif : .rounded))
                    .tracking(2)
                    .foregroundStyle(MMSkinArt.titleColor(skin))
                    .shadow(color: MMSkinArt.titleShadow(skin), radius: 3, x: 0, y: 1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: MMSkinHeader.height)
            .clipped()
        }
    }
}

/// The shapes of each skin, drawn in a strip of any width.
enum MMSkinArt {
    /// A small repeatable random sequence (the same strip every time it is drawn).
    private struct Dice {
        var state: UInt32
        mutating func next() -> Double {
            state = state &* 1664525 &+ 1013904223
            return Double((state >> 8) & 0xFFFF) / 65535.0
        }
    }

    static func titleColor(_ skin: MMSkin) -> Color {
        switch skin {
        case .savanna: return MMSkin.color(0x2A0D05)
        case .storybook: return MMSkin.color(0xFFF3DF)
        case .ice: return Color.white
        default: return MMSkin.palette.cyan
        }
    }

    static func titleShadow(_ skin: MMSkin) -> Color {
        switch skin {
        case .savanna: return MMSkin.color(0xFFE08A).opacity(0.7)
        default: return Color.black.opacity(0.6)
        }
    }

    private static func fill(_ ctx: inout GraphicsContext, _ path: Path, _ hex: UInt32, _ alpha: Double = 1) {
        ctx.fill(path, with: .color(MMSkin.color(hex).opacity(alpha)))
    }

    private static func line(_ ctx: inout GraphicsContext, _ path: Path, _ hex: UInt32, _ width: CGFloat,
                             _ alpha: Double = 1) {
        ctx.stroke(path, with: .color(MMSkin.color(hex).opacity(alpha)), lineWidth: width)
    }

    private static func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
        return Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    }

    /// A star with `points` tips.
    private static func star(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, points: Int, inner: CGFloat) -> Path {
        var path: Path = Path()
        let count: Int = points * 2
        for i in 0..<count {
            let angle: CGFloat = CGFloat.pi * CGFloat(i) / CGFloat(points)
            let radius: CGFloat = i % 2 == 0 ? r : r * inner
            let point: CGPoint = CGPoint(x: cx + radius * sin(angle), y: cy - radius * cos(angle))
            if i == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }

    private static func polygon(_ points: [CGPoint]) -> Path {
        var path: Path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    static func draw(_ ctx: inout GraphicsContext, size: CGSize, skin: MMSkin) {
        let w: CGFloat = size.width
        let h: CGFloat = size.height
        let all: Path = Path(CGRect(x: 0, y: 0, width: w, height: h))
        switch skin {
        case .classic:
            break
        case .rose:
            rose(&ctx, w, h, all)
        case .lagoon:
            lagoon(&ctx, w, h, all)
        case .palace:
            palace(&ctx, w, h, all)
        case .ball:
            ball(&ctx, w, h, all)
        case .savanna:
            savanna(&ctx, w, h, all)
        case .ice:
            ice(&ctx, w, h, all)
        case .storybook:
            storybook(&ctx, w, h, all)
        case .lair:
            lair(&ctx, w, h, all)
        }
    }

    // Enchanted Rose: light through a tall window, a rose at each side, gold flourishes.
    private static func rose(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat, _ all: Path) {
        fill(&ctx, all, 0x2A0D18)
        let cx: CGFloat = w / 2
        for i in 0..<11 {
            let angle: CGFloat = CGFloat.pi * (CGFloat(i) + 0.5) / 11
            var ray: Path = Path()
            ray.move(to: CGPoint(x: cx, y: h))
            ray.addLine(to: CGPoint(x: cx - cos(angle) * w, y: h - sin(angle) * h * 2.2))
            line(&ctx, ray, 0xB8892C, 1, 0.45)
        }
        for side in [CGFloat(-1), CGFloat(1)] {
            let rx: CGFloat = cx + side * (w / 2 - 30)
            let ry: CGFloat = h / 2
            let petals: [(CGFloat, UInt32)] = [(13, 0xB3122F), (9, 0xD9264A), (5, 0xFF5A78)]
            for (radius, hex) in petals {
                for k in 0..<5 {
                    let angle: CGFloat = 2 * CGFloat.pi * CGFloat(k) / 5 + radius
                    fill(&ctx, circle(rx + cos(angle) * radius * 0.45, ry + sin(angle) * radius * 0.45, radius * 0.6), hex)
                }
            }
            var flourish: Path = Path()
            flourish.addArc(center: CGPoint(x: rx - side * 46, y: h + 8), radius: 34,
                            startAngle: Angle(degrees: 200), endAngle: Angle(degrees: 340), clockwise: false)
            line(&ctx, flourish, 0xE9C46A, 1)
        }
        var rule: Path = Path()
        rule.move(to: CGPoint(x: 0, y: h - 0.5))
        rule.addLine(to: CGPoint(x: w, y: h - 0.5))
        line(&ctx, rule, 0xE9C46A, 1)
    }

    // Lagoon: three layers of waves, bubbles and a shell.
    private static func lagoon(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat, _ all: Path) {
        fill(&ctx, all, 0x04202B)
        let layers: [(UInt32, CGFloat, CGFloat)] = [(0x0A5D78, 5, 30), (0x0D7F8F, 4, 22), (0x14A3A3, 3, 13)]
        var index: CGFloat = 0
        for (hex, amp, base) in layers {
            var wave: Path = Path()
            wave.move(to: CGPoint(x: 0, y: 0))
            var x: CGFloat = 0
            while x <= w + 4 {
                wave.addLine(to: CGPoint(x: x, y: base + sin(x / 26 + index * 1.7) * amp))
                x += 4
            }
            wave.addLine(to: CGPoint(x: w, y: 0))
            wave.closeSubpath()
            fill(&ctx, wave, hex, 0.75)
            index += 1
        }
        var dice: Dice = Dice(state: 3)
        for _ in 0..<14 {
            let bx: CGFloat = CGFloat(dice.next()) * w
            let by: CGFloat = h * 0.55 + CGFloat(dice.next()) * h * 0.4
            let br: CGFloat = 1.5 + CGFloat(dice.next()) * 3
            line(&ctx, circle(bx, by, br), 0xBFF6F0, 1, 0.7)
        }
        for side in [CGFloat(-1), CGFloat(1)] {
            let sx: CGFloat = w / 2 + side * (w / 2 - 28)
            for i in 0..<7 {
                var slice: Path = Path()
                slice.move(to: CGPoint(x: sx, y: h - 4))
                slice.addArc(center: CGPoint(x: sx, y: h - 4), radius: 18,
                             startAngle: Angle(degrees: 180 + Double(i) * 180 / 7),
                             endAngle: Angle(degrees: 180 + Double(i + 1) * 180 / 7), clockwise: false)
                slice.closeSubpath()
                fill(&ctx, slice, i % 2 == 0 ? 0xFFB39F : 0xFF8F7A)
            }
        }
    }

    // Desert Palace: a night sky, a crescent and domes.
    private static func palace(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat, _ all: Path) {
        fill(&ctx, all, 0x150F3A)
        var dice: Dice = Dice(state: 5)
        for _ in 0..<26 {
            let sx: CGFloat = CGFloat(dice.next()) * w
            let sy: CGFloat = CGFloat(dice.next()) * h
            let sr: CGFloat = 1.2 + CGFloat(dice.next()) * 2
            fill(&ctx, star(sx, sy, sr, points: 4, inner: 0.3), 0xFFE9A8, 0.5 + dice.next() * 0.5)
        }
        fill(&ctx, circle(26, 18, 10), 0xFFE9A8)
        fill(&ctx, circle(31, 15, 10), 0x150F3A)
        let domes: [(CGFloat, CGFloat)] = [(w - 34, 15), (w - 70, 10), (64, 10)]
        for (dx, radius) in domes {
            let base: CGFloat = h
            var dome: Path = Path(ellipseIn: CGRect(x: dx - radius, y: base - radius * 1.5, width: radius * 2,
                                                    height: radius * 2))
            dome.move(to: CGPoint(x: dx - radius * 0.3, y: base - radius * 1.4))
            dome.addLine(to: CGPoint(x: dx, y: base - radius * 2.3))
            dome.addLine(to: CGPoint(x: dx + radius * 0.3, y: base - radius * 1.4))
            dome.closeSubpath()
            fill(&ctx, dome, 0x2A1A5E)
            line(&ctx, dome, 0xFFD166, 1)
        }
    }

    // Midnight Ball: sweeping light, sparkles and a clock at twelve.
    private static func ball(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat, _ all: Path) {
        ctx.fill(all, with: .linearGradient(Gradient(colors: [MMSkin.color(0x0B1433), MMSkin.color(0x16275C)]),
                                            startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: h)))
        for k in 0..<3 {
            var sweep: Path = Path()
            sweep.move(to: CGPoint(x: -10, y: h * 0.85 + CGFloat(k) * 4))
            sweep.addQuadCurve(to: CGPoint(x: w + 10, y: h * 0.55 + CGFloat(k) * 4),
                               control: CGPoint(x: w / 2, y: -h * 0.5 + CGFloat(k) * 4))
            line(&ctx, sweep, 0xCFE6FF, CGFloat(3 - k), 0.8 - Double(k) * 0.25)
        }
        var dice: Dice = Dice(state: 8)
        for _ in 0..<22 {
            let sx: CGFloat = CGFloat(dice.next()) * w
            let sy: CGFloat = CGFloat(dice.next()) * h
            let sr: CGFloat = 1.5 + CGFloat(dice.next()) * 5
            fill(&ctx, star(sx, sy, sr, points: 4, inner: 0.18), 0xFFFFFF, 0.4 + dice.next() * 0.6)
        }
        let cx: CGFloat = w - 30
        let cy: CGFloat = h / 2
        let cr: CGFloat = 16
        fill(&ctx, circle(cx, cy, cr), 0x101C44)
        line(&ctx, circle(cx, cy, cr), 0xBCDCFF, 2)
        for i in 0..<12 {
            let angle: CGFloat = 2 * CGFloat.pi * CGFloat(i) / 12
            var tick: Path = Path()
            tick.move(to: CGPoint(x: cx + sin(angle) * cr * 0.78, y: cy - cos(angle) * cr * 0.78))
            tick.addLine(to: CGPoint(x: cx + sin(angle) * cr * 0.93, y: cy - cos(angle) * cr * 0.93))
            line(&ctx, tick, 0xBCDCFF, 1)
        }
        var hands: Path = Path()
        hands.move(to: CGPoint(x: cx, y: cy))
        hands.addLine(to: CGPoint(x: cx, y: cy - cr * 0.7))
        line(&ctx, hands, 0xFFFFFF, 2)
    }

    // Savanna Sunrise: a rising sun over a wide horizon.
    private static func savanna(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat, _ all: Path) {
        ctx.fill(all, with: .linearGradient(Gradient(colors: [MMSkin.color(0x7A2408), MMSkin.color(0xFFB347)]),
                                            startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: h)))
        fill(&ctx, circle(w / 2, h, h * 0.8), 0xFFE08A)
        fill(&ctx, Path(CGRect(x: 0, y: h - 3, width: w, height: 3)), 0x2A0D05)
        let trees: [CGFloat] = [34, w - 40]
        for tx in trees {
            var trunk: Path = Path()
            trunk.move(to: CGPoint(x: tx, y: h - 2))
            trunk.addLine(to: CGPoint(x: tx + 4, y: h - 26))
            line(&ctx, trunk, 0x2A0D05, 2.5)
            fill(&ctx, Path(ellipseIn: CGRect(x: tx - 18, y: h - 36, width: 44, height: 11)), 0x2A0D05)
        }
    }

    // Ice Palace: crystal shards and a snowflake.
    private static func ice(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat, _ all: Path) {
        fill(&ctx, all, 0x0D2A47)
        var dice: Dice = Dice(state: 2)
        let shades: [UInt32] = [0xBFE9FF, 0x8FD3FF, 0xE8F8FF, 0x6FB8EE]
        for _ in 0..<12 {
            let sx: CGFloat = CGFloat(dice.next()) * w
            let sw: CGFloat = 8 + CGFloat(dice.next()) * 12
            let sh: CGFloat = h * (0.35 + CGFloat(dice.next()) * 0.6)
            let shade: UInt32 = shades[Int(dice.next() * 3.99)]
            fill(&ctx, polygon([CGPoint(x: sx - sw, y: h), CGPoint(x: sx, y: h - sh), CGPoint(x: sx + sw, y: h)]),
                 shade, 0.35 + dice.next() * 0.35)
        }
        for fx in [CGFloat(24), w - 24] {
            let fy: CGFloat = 18
            for i in 0..<6 {
                let angle: CGFloat = CGFloat.pi * CGFloat(i) / 3
                var arm: Path = Path()
                arm.move(to: CGPoint(x: fx, y: fy))
                arm.addLine(to: CGPoint(x: fx + sin(angle) * 12, y: fy - cos(angle) * 12))
                for side in [CGFloat(-1), CGFloat(1)] {
                    let branch: CGFloat = angle + side * 0.6
                    arm.move(to: CGPoint(x: fx + sin(angle) * 7, y: fy - cos(angle) * 7))
                    arm.addLine(to: CGPoint(x: fx + sin(angle) * 7 + sin(branch) * 4,
                                            y: fy - cos(angle) * 7 - cos(branch) * 4))
                }
                line(&ctx, arm, 0xFFFFFF, 1.2)
            }
        }
    }

    // Storybook: parchment with a ribbon banner.
    private static func storybook(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat, _ all: Path) {
        fill(&ctx, all, 0xEFE2C4)
        let y0: CGFloat = 10
        let y1: CGFloat = h - 12
        let mid: CGFloat = (y0 + y1) / 2 + 5
        fill(&ctx, polygon([CGPoint(x: 14, y: y0 + 5), CGPoint(x: 46, y: y0 + 5), CGPoint(x: 46, y: y1 + 5),
                            CGPoint(x: 14, y: y1 + 5), CGPoint(x: 26, y: mid)]), 0x7C1F1F)
        fill(&ctx, polygon([CGPoint(x: w - 14, y: y0 + 5), CGPoint(x: w - 46, y: y0 + 5), CGPoint(x: w - 46, y: y1 + 5),
                            CGPoint(x: w - 14, y: y1 + 5), CGPoint(x: w - 26, y: mid)]), 0x7C1F1F)
        let banner: Path = Path(CGRect(x: 34, y: y0, width: w - 68, height: y1 - y0))
        fill(&ctx, banner, 0xA32A2A)
        line(&ctx, banner, 0xD9B45A, 2)
        var rule: Path = Path()
        rule.move(to: CGPoint(x: 10, y: h - 3))
        rule.addLine(to: CGPoint(x: w - 10, y: h - 3))
        line(&ctx, rule, 0xB8892C, 1)
    }

    // Villain's Lair: hanging spikes, a green glow and a thorn vine.
    private static func lair(_ ctx: inout GraphicsContext, _ w: CGFloat, _ h: CGFloat, _ all: Path) {
        fill(&ctx, all, 0x0A0612)
        ctx.fill(all, with: .radialGradient(Gradient(colors: [MMSkin.color(0x7DFF3A).opacity(0.35), Color.clear]),
                                            center: CGPoint(x: w / 2, y: h), startRadius: 0, endRadius: w * 0.45))
        var dice: Dice = Dice(state: 11)
        var x: CGFloat = 0
        while x < w {
            let sw: CGFloat = 8 + CGFloat(dice.next()) * 14
            let sh: CGFloat = h * (0.2 + CGFloat(dice.next()) * 0.5)
            let spike: Path = polygon([CGPoint(x: x, y: 0), CGPoint(x: x + sw / 2, y: sh), CGPoint(x: x + sw, y: 0)])
            fill(&ctx, spike, 0x120A1C)
            line(&ctx, spike, 0x3D1F66, 1)
            x += sw
        }
        var vine: Path = Path()
        var vx: CGFloat = 0
        var count: Int = 0
        vine.move(to: CGPoint(x: 0, y: h - 8))
        while vx <= w {
            let vy: CGFloat = h - 8 + sin(vx / 22) * 4
            vine.addLine(to: CGPoint(x: vx, y: vy))
            if count % 5 == 0 {
                let up: CGFloat = (count / 5) % 2 == 0 ? -1 : 1
                fill(&ctx, polygon([CGPoint(x: vx - 3, y: vy), CGPoint(x: vx + 3, y: vy),
                                    CGPoint(x: vx + 1.5, y: vy + up * 9)]), 0x5B2A99)
            }
            vx += 5
            count += 1
        }
        line(&ctx, vine, 0x5B2A99, 2.5)
    }
}
