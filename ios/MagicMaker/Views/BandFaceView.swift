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

    private static let shell = Color(red: 0.86, green: 0.84, blue: 0.82)       // unlit diffuser
    private static let faceTop = Color(red: 0.84, green: 0.82, blue: 0.80)
    private static let faceBottom = Color(red: 0.74, green: 0.72, blue: 0.70)
    private static let engrave = Color(red: 0.55, green: 0.53, blue: 0.52)

    /// The LED at a BandLayout grid spot, or off.
    private static func led(_ leds: [BandRGB], col: Int, row: Int) -> BandRGB {
        guard let i = BandLayout.spot.firstIndex(where: { $0.col == col && $0.row == row }), i < leds.count else { return .off }
        return leds[i]
    }

    /// A lit LED's colour on the diffuser (an unlit one shows the pale shell).
    private static func ringColor(_ c: BandRGB) -> Color {
        if c.isOff { return shell }
        let d = c.display
        let m: Double = max(d.r, max(d.g, d.b))
        // Dim LEDs let the shell show through, so mix toward it as the level drops.
        let k: Double = min(1, m * 1.15)
        return Color(red: d.r / max(m, 0.001) * k + 0.86 * (1 - k),
                     green: d.g / max(m, 0.001) * k + 0.84 * (1 - k),
                     blue: d.b / max(m, 0.001) * k + 0.82 * (1 - k))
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

        // Light spilling onto whatever the band rests on.
        if spill && anyLit {
            ctx.drawLayer { l in
                l.addFilter(.blur(radius: w * 0.07))
                l.opacity = 0.75
                l.fill(outerPath, with: conic)
            }
        }
        // The diffuser ring, brightest along its middle line.
        ctx.fill(outerPath, with: conic)
        ctx.drawLayer { l in
            l.addFilter(.blur(radius: ringW * 0.35))
            l.opacity = 0.55
            l.stroke(Path(roundedRect: outer.insetBy(dx: ringW * 0.5, dy: ringW * 0.5), cornerRadius: w * 0.25, style: .continuous),
                     with: .color(.white), lineWidth: ringW * 0.25)
        }

        // The raised face.
        ctx.fill(innerPath, with: .linearGradient(Gradient(colors: [faceTop, faceBottom]),
                                                 startPoint: CGPoint(x: inner.midX, y: inner.minY),
                                                 endPoint: CGPoint(x: inner.midX, y: inner.maxY)))
        ctx.stroke(innerPath, with: .color(Color.black.opacity(0.18)), lineWidth: max(1, w * 0.008))

        // Mickey-head silhouette: head and two ears, recessed into the face.
        let iw: CGFloat = inner.width
        let head = CGRect(x: inner.midX - iw * 0.22, y: inner.minY + iw * 0.36, width: iw * 0.44, height: iw * 0.44)
        let earR: CGFloat = iw * 0.13
        let earL = CGRect(x: inner.midX - iw * 0.30 - earR, y: inner.minY + iw * 0.24 - earR, width: earR * 2, height: earR * 2)
        let earRt = CGRect(x: inner.midX + iw * 0.30 - earR, y: inner.minY + iw * 0.24 - earR, width: earR * 2, height: earR * 2)
        let mickey: Path = Path(ellipseIn: head).union(Path(ellipseIn: earL)).union(Path(ellipseIn: earRt))

        // The core LED glowing up through the silhouette.
        let core: BandRGB = led(leds, col: 1, row: 1)
        if !core.isOff {
            let c = Color(bandRGB: core)
            ctx.drawLayer { l in
                l.clip(to: mickey)
                l.addFilter(.blur(radius: iw * 0.06))
                l.fill(Path(ellipseIn: head.insetBy(dx: -iw * 0.05, dy: -iw * 0.05)),
                       with: .radialGradient(Gradient(colors: [c, c.opacity(0.55), c.opacity(0)]),
                                             center: CGPoint(x: head.midX, y: head.midY - iw * 0.04),
                                             startRadius: 0, endRadius: iw * 0.30))
            }
        }
        // Engraved outline.
        ctx.stroke(mickey, with: .color(engrave.opacity(0.85)), lineWidth: max(1, iw * 0.022))
        ctx.stroke(mickey.offsetBy(dx: 0, dy: max(0.5, iw * 0.006)), with: .color(Color.white.opacity(0.35)), lineWidth: max(0.5, iw * 0.008))
    }
}
