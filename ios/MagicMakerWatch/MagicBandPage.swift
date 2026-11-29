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
    @State private var awake = WatchAwakeSession()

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
        .onAppear { scanner.start(); awake.start() }
        .onDisappear { scanner.stop(); awake.stop() }
    }

    /// Milliseconds into the current pass of the effect. It loops (the whole effect, then a short
    /// dark gap, like the iPhone Lab preview) until a different effect is received.
    private func playing(_ play: WatchBandPlay, at date: Date) -> Int? {
        let ms: Int = Int(max(0, date.timeIntervalSince(play.start)) * 1000)
        return ms % max(1, play.timeline.totalMs + WatchBandPlay.loopGapMs)
    }

    /// The whole screen as the band's face, drawn as the real band looks (BandFaceView: the diffuser
    /// ring blending the four corner LEDs, the core glowing through the Mickey silhouette).
    private func face(leds: [BandRGB]) -> some View {
        BandFaceView(leds: leds)
            .padding(2)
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
