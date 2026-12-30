import SwiftUI

// The MagicBand+ face as it looks lit: a pale rounded-square puck whose outer ring is a diffuser —
// the four corner LEDs glow through it and blend into one another around the ring (with a soft
// spill of light outside) — and a recessed Mickey-head silhouette in the middle that the centre
// core LED glows through. Positions come from BandLayout (LED0 core, LED1…4 corners clockwise from
// top-right). Shared by the Lab preview, the firmware panel and the watch's MAGICBAND+ page.
struct BandFaceView: View {
    let leds: [BandRGB]
    /// Draw the soft light spill outside the puck (off for tiny faces).
    var spill: Bool = true
    /// Stretch the face over the whole view instead of keeping it square (the watch's full screen).
    var fill: Bool = false
    /// Only the lights: the four corners and the core at full brightness on black, with no
    /// artwork or face layer (the watch with the wrist down).
    var lightsOnly: Bool = false
    /// Always the smooth puck drawn below (diffuser ring, raised face, silhouette), whatever
    /// style SETTINGS → BAND PREVIEW holds: the iPhone's SMOOTH band display. That style belongs
    /// to the dot-matrix band (and to the watch, which leaves this off).
    var classic: Bool = false

    var body: some View {
        Canvas { ctx, size in
            BandFaceView.draw(ctx, size: size, leds: leds, spill: spill, fill: fill, lightsOnly: lightsOnly,
                              classic: classic)
        }
    }

    private static let shellR: Double = 0.08
    private static let shellG: Double = 0.09
    private static let shellB: Double = 0.11
    private static let shell = Color(red: shellR, green: shellG, blue: shellB) // dark unlit diffuser
    private static let faceTop = Color(red: 0.10, green: 0.11, blue: 0.14)
    private static let faceBottom = Color(red: 0.05, green: 0.06, blue: 0.08)
    private static let stencilFill = Color(red: 0.03, green: 0.035, blue: 0.045)
    private static let engrave = Color(red: 0.01, green: 0.01, blue: 0.02)

    /// The LED at a BandLayout grid spot, or off.
    private static func led(_ leds: [BandRGB], col: Int, row: Int) -> BandRGB {
        guard let i = BandLayout.spot.firstIndex(where: { $0.col == col && $0.row == row }), i < leds.count else { return .off }
        return leds[i]
    }

    /// A lit LED's colour on the diffuser (an unlit one stays dark charcoal).
    private static func ringColor(_ c: BandRGB) -> Color {
        if c.isOff { return shell }
        let d = c.display
        let m: Double = max(d.r, max(d.g, d.b))
        // Dim LEDs fade cleanly into the dark smoked shell instead of white.
        let k: Double = min(1, m * 1.15)
        return Color(red: d.r / max(m, 0.001) * k + shellR * (1 - k),
                     green: d.g / max(m, 0.001) * k + shellG * (1 - k),
                     blue: d.b / max(m, 0.001) * k + shellB * (1 - k))
    }

    /// Bright diffuser-core highlight for a lit corner LED; completely transparent when off.
    private static func ringHotColor(_ c: BandRGB) -> Color {
        if c.isOff { return Color.clear }
        let d = c.display
        let m: Double = max(d.r, max(d.g, d.b))
        return Color(red: min(1, d.r / max(m, 0.001) * 0.65 + 0.35),
                     green: min(1, d.g / max(m, 0.001) * 0.65 + 0.35),
                     blue: min(1, d.b / max(m, 0.001) * 0.65 + 0.35))
            .opacity(min(0.65, m * 0.75))
    }

    /// The face in the style chosen in SETTINGS → BAND PREVIEW (BandFaceRender), as an image; nil
    /// for the classic look drawn below.
    private static func styled(_ leds: [BandRGB], _ style: BandFaceStyle) -> CGImage? {
        if style.kind == .dots { return nil }
        var unit: [(r: Double, g: Double, b: Double)?] = []
        for led in leds.prefix(5) {
            if led.isOff { unit.append(nil) } else { let d = led.display; unit.append((d.r, d.g, d.b)) }
        }
        while unit.count < 5 { unit.append(nil) }
        let n: Int = 96
        let bytes: [UInt8] = BandFaceRender.render(unit, style, size: n)
        guard bytes.count == n * n * 3, let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: n * 3,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func draw(_ ctx: GraphicsContext, size: CGSize, leds: [BandRGB], spill: Bool, fill: Bool = false,
                     lightsOnly: Bool = false, classic: Bool = false) {
        // The watch always shows a diffused face: with FIVE DOTS chosen it uses the puck.
        var style: BandFaceStyle = BandFaceStyle.current
        if classic && !lightsOnly {
            // The smooth puck below, not a BAND PREVIEW style.
            style = BandFaceStyle()
            style.kind = .dots
        } else if fill && style.kind == .dots {
            style.kind = .puck
        }
        if lightsOnly {
            // Wrist down: everything black except the five lights themselves, as bright as they go.
            style = BandFaceStyle()
            style.kind = .glow
            style.spread = 0.12
            style.gain = 1.0
            style.silhouette = .none
            style.showBody = false
        }
        if let image = styled(leds, style) {
            let side: CGFloat = min(size.width, size.height)
            let rect = fill ? CGRect(origin: .zero, size: size)
                            : CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
            ctx.draw(Image(decorative: image, scale: 1).interpolation(.high), in: rect)
            return
        }
        let s: CGFloat = min(size.width, size.height)
        let ox: CGFloat = (size.width - s) / 2
        let oy: CGFloat = (size.height - s) / 2
        let pad: CGFloat = spill ? s * 0.07 : 0
        let outer = CGRect(x: ox + pad, y: oy + pad, width: s - 2 * pad, height: s - 2 * pad)
        let w: CGFloat = outer.width
        let ringW: CGFloat = w * 0.13
        let inner = outer.insetBy(dx: ringW, dy: ringW)
        let outerPath = Path(roundedRect: outer, cornerRadius: w * 0.30, style: .continuous)
        let innerPath = Path(roundedRect: inner, cornerRadius: w * 0.21, style: .continuous)
        let center = CGPoint(x: outer.midX, y: outer.midY)

        // Corner colours, clockwise from top-right, blended round the ring by a conic gradient.
        let tr = led(leds, col: 2, row: 0), br = led(leds, col: 2, row: 2)
        let bl = led(leds, col: 0, row: 2), tl = led(leds, col: 0, row: 0)
        let ring = Gradient(stops: [
            .init(color: ringColor(tr), location: 0.0),
            .init(color: ringColor(br), location: 0.25),
            .init(color: ringColor(bl), location: 0.5),
            .init(color: ringColor(tl), location: 0.75),
            .init(color: ringColor(tr), location: 1.0),
        ])
        let conic = GraphicsContext.Shading.conicGradient(ring, center: center, angle: .degrees(-45))
        let anyLit: Bool = !(tr.isOff && br.isOff && bl.isOff && tl.isOff)

        // Light spilling onto whatever the band rests on (only where LEDs are actually lit).
        if spill && anyLit {
            let spillGrad = Gradient(stops: [
                .init(color: tr.isOff ? .clear : Color(bandRGB: tr), location: 0.0),
                .init(color: br.isOff ? .clear : Color(bandRGB: br), location: 0.25),
                .init(color: bl.isOff ? .clear : Color(bandRGB: bl), location: 0.5),
                .init(color: tl.isOff ? .clear : Color(bandRGB: tl), location: 0.75),
                .init(color: tr.isOff ? .clear : Color(bandRGB: tr), location: 1.0),
            ])
            let spillShading = GraphicsContext.Shading.conicGradient(spillGrad, center: center, angle: .degrees(-45))
            ctx.drawLayer { l in
                l.addFilter(.blur(radius: w * 0.07))
                l.opacity = 0.75
                l.fill(outerPath, with: spillShading)
            }
        }
        // The smoked diffuser ring — dark until LEDs light up.
        ctx.fill(outerPath, with: conic)
        if anyLit {
            let hotGrad = Gradient(stops: [
                .init(color: ringHotColor(tr), location: 0.0),
                .init(color: ringHotColor(br), location: 0.25),
                .init(color: ringHotColor(bl), location: 0.5),
                .init(color: ringHotColor(tl), location: 0.75),
                .init(color: ringHotColor(tr), location: 1.0),
            ])
            let hotShading = GraphicsContext.Shading.conicGradient(hotGrad, center: center, angle: .degrees(-45))
            ctx.drawLayer { l in
                l.addFilter(.blur(radius: ringW * 0.35))
                l.stroke(Path(roundedRect: outer.insetBy(dx: ringW * 0.5, dy: ringW * 0.5), cornerRadius: w * 0.25, style: .continuous),
                         with: hotShading, lineWidth: ringW * 0.28)
            }
        }
        ctx.stroke(outerPath, with: .color(Color.white.opacity(0.08)), lineWidth: max(0.75, w * 0.006))

        // The dark raised centre face.
        ctx.fill(innerPath, with: .linearGradient(Gradient(colors: [faceTop, faceBottom]),
                                                 startPoint: CGPoint(x: inner.midX, y: inner.minY),
                                                 endPoint: CGPoint(x: inner.midX, y: inner.maxY)))
        ctx.stroke(innerPath, with: .color(Color.black.opacity(0.55)), lineWidth: max(1, w * 0.008))

        // Mickey-head silhouette: dark recessed stencil until the centre core LED illuminates it.
        let iw: CGFloat = inner.width
        let head = CGRect(x: inner.midX - iw * 0.22, y: inner.minY + iw * 0.36, width: iw * 0.44, height: iw * 0.44)
        let earR: CGFloat = iw * 0.13
        let earL = CGRect(x: inner.midX - iw * 0.30 - earR, y: inner.minY + iw * 0.24 - earR, width: earR * 2, height: earR * 2)
        let earRt = CGRect(x: inner.midX + iw * 0.30 - earR, y: inner.minY + iw * 0.24 - earR, width: earR * 2, height: earR * 2)
        let mickey: Path = Path(ellipseIn: head).union(Path(ellipseIn: earL)).union(Path(ellipseIn: earRt))
        ctx.fill(mickey, with: .color(stencilFill))

        // The core LED glowing up through the dark stencil.
        let core: BandRGB = led(leds, col: 1, row: 1)
        if !core.isOff {
            let c = Color(bandRGB: core)
            ctx.drawLayer { l in
                l.clip(to: mickey)
                l.addFilter(.blur(radius: iw * 0.04))
                l.fill(mickey,
                       with: .radialGradient(Gradient(colors: [c, c.opacity(0.75), c.opacity(0.28)]),
                                             center: CGPoint(x: head.midX, y: head.midY - iw * 0.05),
                                             startRadius: 0, endRadius: iw * 0.42))
            }
        }
        // Dark recessed stencil outline (stays dark when unlit).
        ctx.stroke(mickey, with: .color(engrave.opacity(0.95)), lineWidth: max(1, iw * 0.022))
    }
}
