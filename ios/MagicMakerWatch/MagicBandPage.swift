import SwiftUI

// MAGICBAND+ (docs/WATCH_APP.md 5): a full-screen view of a MagicBand+ face that plays EXACTLY what
// the iPhone last sent to the band. The iPhone reports the canonical hex of its last transmitted
// packet (TxEngine.lastTransmitHex) in the watch status; this page decodes it on the watch with the
// very same BandEffectModel + BandLedAnimation the iPhone's BandPreviewView uses, so the five LEDs
// (four corners + the centre core) animate identically to the band. No stored slots, nothing random:
// when nothing has been sent this run, the face is dark.

struct MagicBandPage: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var reduced: Bool

    /// The canonical hex of the last packet the iPhone transmitted, or nil when none yet.
    private var sentHex: String? {
        guard let hex = model.status?.phone.lastSentHex, !hex.isEmpty else { return nil }
        return hex
    }

    private var sentLabel: String {
        model.status?.phone.lastSentLabel ?? ""
    }

    /// The iPhone is actively transmitting right now (so this packet is on air, not just the last one).
    private var onAir: Bool {
        model.status?.phone.transmitting ?? false
    }

    var body: some View {
        let ink = WatchInk(model.theme, reduced: reduced)
        GeometryReader { (geo: GeometryProxy) in
            ZStack {
                Color.black
                if let hex = sentHex {
                    liveFace(hex: hex, size: geo.size, ink: ink)
                } else {
                    idleFace(size: geo.size, ink: ink)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }

    // MARK: - Live face

    /// The whole screen as the band's face: a rounded body filling the watch, the five LEDs lit in
    /// the decoded packet's colours, animating on the shared 2.4 s loop (BandLedAnimation).
    private func liveFace(hex: String, size: CGSize, ink: WatchInk) -> some View {
        // Parsed once per hex change (not per frame).
        let m: BandEffectModel = BandEffectModel.from(hex)
        return TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { (context: TimelineViewDefaultContext) in
            let t: Double = BandLedAnimation.phase(context.date.timeIntervalSinceReferenceDate)
            ZStack {
                face(model: m, size: size, phase: t)
                    .opacity(reduced ? 0.55 : 1.0)   // dim in always-on, like the rest of the watch app
                caption(model: m, size: size, ink: ink)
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

            // The band body: a rounded rect filling the screen, matching the watch's own corners.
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

    /// A compact bottom caption: what was sent and whether it is on air. Kept small so the face fills
    /// the screen; a scrim keeps it readable over lit LEDs.
    private func caption(model m: BandEffectModel, size: CGSize, ink: WatchInk) -> some View {
        let name: String = sentLabel.isEmpty
            ? (m.kind == .none ? "NO EFFECT" : BandLedAnimation.kindName(m.kind))
            : sentLabel
        return VStack {
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                Text(name.uppercased())
                    .font(WatchFont.smallBold)
                    .watchTone(.highlight, ink)
                    .watchLine()
                Text(onAir ? "ON AIR · \(viaText)" : "LAST SENT · \(viaText)")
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

    private var viaText: String {
        let v: String = model.status?.selected ?? ""
        return v.isEmpty ? "IPHONE" : v
    }

    // MARK: - Idle face

    /// Nothing sent this run: a dark face with a prompt. Never a stored or random slot.
    private func idleFace(size: CGSize, ink: WatchInk) -> some View {
        let s: CGFloat = min(size.width, size.height)
        return ZStack {
            Canvas { ctx, canvas in
                let rect = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
                let body = Path(roundedRect: rect, cornerRadius: min(canvas.width, canvas.height) * 0.26)
                ctx.fill(body, with: .color(Color(red: 0.03, green: 0.05, blue: 0.09)))
                ctx.stroke(body, with: .color(Color(red: 0.10, green: 0.18, blue: 0.30)),
                           lineWidth: min(canvas.width, canvas.height) * 0.01)
                // The five unlit LED positions, so the band face still reads as a band.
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
                Text("NOTHING SENT YET")
                    .font(WatchFont.body)
                    .watchTone(.text, ink)
                    .watchLine()
                Text("SEND FROM IPHONE")
                    .font(WatchFont.small)
                    .watchTone(.dim, ink)
                    .watchLine()
            }
            .padding(.horizontal, 10)
        }
    }
}
