import SwiftUI

// MAGICBAND+ (docs/WATCH_APP.md 5): the watch acting as a MagicBand+. Its own Bluetooth radio scans
// for Disney's 0x0183 effect broadcasts on the air (WatchBandScanner), decodes each on-device with
// the same HexUtils + DisneyTlv + BandEffectModel the iPhone uses, and this page plays the result
// full-screen on the five LEDs (four corners + the centre core), animated by the shared
// BandLedAnimation — exactly as the band would light. watchOS only scans in the foreground, so it
// listens while this page is open and goes dark when nothing is being broadcast nearby.

struct MagicBandPage: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var reduced: Bool
    @StateObject private var scanner = WatchBandScanner()

    var body: some View {
        let ink = WatchInk(model.theme, reduced: reduced)
        GeometryReader { (geo: GeometryProxy) in
            ZStack {
                Color.black
                if let m = scanner.received {
                    liveFace(model: m, size: geo.size, ink: ink)
                } else {
                    idleFace(size: geo.size, ink: ink)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
    }

    // MARK: - Live face

    /// The whole screen as the band's face: a rounded body filling the watch, the five LEDs lit in
    /// the received packet's colours, animating on the shared 2.4 s loop (BandLedAnimation).
    private func liveFace(model m: BandEffectModel, size: CGSize, ink: WatchInk) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { (context: TimelineViewDefaultContext) in
            let t: Double = BandLedAnimation.phase(context.date.timeIntervalSinceReferenceDate)
            ZStack {
                face(model: m, size: size, phase: t)
                    .opacity(reduced ? 0.55 : 1.0)   // dim in always-on, like the rest of the watch app
                caption(model: m, ink: ink)
            }
        }
    }

    /// The rounded band body filling the screen and its five LEDs (RENDER order Z1..Z5 = bottom-left,
    /// top-left, centre core, top-right, bottom-right — the same zones BandPreviewView draws).
    private func face(model m: BandEffectModel, size: CGSize, phase t: Double) -> some View {
        Canvas { ctx, canvas in
            let w: CGFloat = canvas.width
            let h: CGFloat = canvas.height
            let s: CGFloat = min(w, h)
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            let dim = Color(red: 0.08, green: 0.14, blue: 0.23)
            let ledR: CGFloat = s * 0.15
            let inset: CGFloat = s * 0.19

            let body = Path(roundedRect: rect, cornerRadius: s * 0.26)
            ctx.fill(body, with: .color(Color(red: 0.03, green: 0.05, blue: 0.09)))
            ctx.stroke(body, with: .color(Color(red: 0.12, green: 0.22, blue: 0.37)), lineWidth: s * 0.01)

            let points: [CGPoint] = [
                CGPoint(x: inset, y: h - inset),          // Z1 bottom-left
                CGPoint(x: inset, y: inset),              // Z2 top-left
                CGPoint(x: w / 2, y: h / 2),              // Z3 centre (the core)
                CGPoint(x: w - inset, y: inset),          // Z4 top-right
                CGPoint(x: w - inset, y: h - inset),      // Z5 bottom-right
            ]
            for (z, p) in points.enumerated() {
                let lit: Color? = BandLedAnimation.color(m, zone: z, phase: t)?.color
                let c: Color = lit ?? dim
                if lit != nil {
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR * 2.2, y: p.y - ledR * 2.2,
                                                    width: ledR * 4.4, height: ledR * 4.4)),
                             with: .color(c.opacity(0.30)))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR, y: p.y - ledR,
                                                width: ledR * 2, height: ledR * 2)), with: .color(c))
            }
        }
    }

    /// A compact bottom caption: the received effect, live off the air. A scrim keeps it readable.
    private func caption(model m: BandEffectModel, ink: WatchInk) -> some View {
        VStack {
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                Text(BandLedAnimation.kindName(m.kind))
                    .font(WatchFont.smallBold)
                    .watchTone(.highlight, ink)
                    .watchLine()
                Text("RECEIVED · ON AIR")
                    .font(WatchFont.small)
                    .watchTone(.dim, ink)
                    .watchLine()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.65)],
                               startPoint: .top, endPoint: .bottom)
            )
        }
    }

    // MARK: - Idle face

    /// Nothing being broadcast nearby (or Bluetooth is off/denied): a dark band face and the radio
    /// status. Never a stored or random slot.
    private func idleFace(size: CGSize, ink: WatchInk) -> some View {
        let s: CGFloat = min(size.width, size.height)
        return ZStack {
            Canvas { ctx, canvas in
                let rect = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
                let body = Path(roundedRect: rect, cornerRadius: min(canvas.width, canvas.height) * 0.26)
                ctx.fill(body, with: .color(Color(red: 0.03, green: 0.05, blue: 0.09)))
                ctx.stroke(body, with: .color(Color(red: 0.10, green: 0.18, blue: 0.30)),
                           lineWidth: min(canvas.width, canvas.height) * 0.01)
                let dim = Color(red: 0.08, green: 0.14, blue: 0.23)
                let ledR: CGFloat = s * 0.15
                let inset: CGFloat = s * 0.19
                let w = canvas.width, h = canvas.height
                let points: [CGPoint] = [
                    CGPoint(x: inset, y: h - inset), CGPoint(x: inset, y: inset),
                    CGPoint(x: w / 2, y: h / 2),
                    CGPoint(x: w - inset, y: inset), CGPoint(x: w - inset, y: h - inset),
                ]
                for p in points {
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR, y: p.y - ledR, width: ledR * 2, height: ledR * 2)),
                             with: .color(dim))
                }
            }
            VStack(spacing: 2) {
                Text("MAGICBAND+")
                    .font(WatchFont.smallBold)
                    .watchTone(.dim, ink)
                Text(scanner.stateText)
                    .font(WatchFont.body)
                    .watchTone(.text, ink)
                    .watchLine()
                Text(scanner.scanning ? "LISTENING FOR A BAND BROADCAST" : "")
                    .font(WatchFont.small)
                    .watchTone(.dim, ink)
                    .watchLine()
            }
            .padding(.horizontal, 10)
        }
    }
}
