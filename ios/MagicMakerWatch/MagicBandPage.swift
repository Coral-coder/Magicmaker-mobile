import SwiftUI

// MAGICBAND+ (docs/WATCH_APP.md 5): the watch acting as a MagicBand+. Its own Bluetooth radio scans
// for Disney's 0x0183 effect broadcasts (WatchBandScanner), and this page plays, full-screen on the
// five LEDs (four corners + the centre core), the EXACT frames a band generates for the received
// effect (BandFrameGenerator — reverse-engineered from the band firmware and checked against it
// frame-for-frame): its main loop step by step, repeated as the packet says, its fade, a short dark
// gap, then again from the start, looping until a different effect is received. watchOS only scans in the foreground, so it listens while this page is open.

struct MagicBandPage: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var reduced: Bool
    @StateObject private var scanner = WatchBandScanner()

    var body: some View {
        let ink = WatchInk(model.theme, reduced: reduced)
        GeometryReader { (geo: GeometryProxy) in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { (context: TimelineViewDefaultContext) in
                ZStack {
                    Color.black
                    if let play = scanner.play, let ms = playing(play, at: context.date) {
                        face(leds: play.timeline.leds(atMs: ms))
                            .opacity(reduced ? 0.55 : 1.0)   // dim in always-on, like the rest of the watch app
                        caption(play, ink: ink)
                    } else {
                        face(leds: Array(repeating: BandRGB.off, count: 5))
                        idleText(ink)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .ignoresSafeArea()
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
    }

    /// Milliseconds into the current pass of the effect. It loops (the whole effect, then a short
    /// dark gap, like the iPhone Lab preview) until a different effect is received.
    private func playing(_ play: WatchBandPlay, at date: Date) -> Int? {
        let ms: Int = Int(max(0, date.timeIntervalSince(play.start)) * 1000)
        return ms % max(1, play.timeline.totalMs + WatchBandPlay.loopGapMs)
    }

    /// The whole screen as the band's face: a rounded body filling the watch and LED0..LED4 =
    /// bottom-left, top-left, centre core, top-right, bottom-right (the zones BandPreviewView draws).
    private func face(leds: [BandRGB]) -> some View {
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
                CGPoint(x: inset, y: h - inset),          // LED0 bottom-left
                CGPoint(x: inset, y: inset),              // LED1 top-left
                CGPoint(x: w / 2, y: h / 2),              // LED2 centre (the core)
                CGPoint(x: w - inset, y: inset),          // LED3 top-right
                CGPoint(x: w - inset, y: h - inset),      // LED4 bottom-right
            ]
            for (z, p) in points.enumerated() {
                let led: BandRGB = z < leds.count ? leds[z] : BandRGB.off
                let c: Color = led.isOff ? dim : Color(bandRGB: led)
                if !led.isOff {
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR * 2.2, y: p.y - ledR * 2.2,
                                                    width: ledR * 4.4, height: ledR * 4.4)),
                             with: .color(c.opacity(0.30)))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR, y: p.y - ledR,
                                                width: ledR * 2, height: ledR * 2)), with: .color(c))
            }
        }
    }

    /// A compact bottom caption: the received effect. A scrim keeps it readable over lit LEDs.
    private func caption(_ play: WatchBandPlay, ink: WatchInk) -> some View {
        let m: BandEffectModel = play.model
        return VStack {
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                Text(m.kind == .none ? "EFFECT" : BandLedAnimation.kindName(m.kind))
                    .font(WatchFont.smallBold)
                    .watchTone(.highlight, ink)
                    .watchLine()
                Text(play.timeline.exact ? "RECEIVED" : "RECEIVED · APPROX")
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

    /// Nothing playing (or Bluetooth is off/denied): the radio status over the dark face.
    private func idleText(_ ink: WatchInk) -> some View {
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
