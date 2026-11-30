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
        // Nothing but the band: the face fills the whole screen, with no text over it, and is never
        // dimmed by the app.
        GeometryReader { (geo: GeometryProxy) in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { (context: TimelineViewDefaultContext) in
                ZStack {
                    Color.black
                    if let play = scanner.play, let ms = playing(play, at: context.date) {
                        face(leds: play.timeline.leds(atMs: ms))
                    } else {
                        face(leds: Array(repeating: BandRGB.off, count: 5))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .ignoresSafeArea()
        .toolbar(.hidden, for: .navigationBar)
        .persistentSystemOverlays(.hidden)
        .onAppear { scanner.start(); awake.start() }
        .onDisappear { scanner.stop(); awake.stop() }
    }

    /// Milliseconds into the current pass of the effect. It loops (the whole effect, then a short
    /// dark gap, like the iPhone Lab preview) until a different effect is received.
    private func playing(_ play: WatchBandPlay, at date: Date) -> Int? {
        let ms: Int = Int(max(0, date.timeIntervalSince(play.start)) * 1000)
        return ms % max(1, play.timeline.totalMs + WatchBandPlay.loopGapMs)
    }

    /// The whole screen as the band's face, edge to edge.
    private func face(leds: [BandRGB]) -> some View {
        BandFaceView(leds: leds, spill: false, fill: true, lightsOnly: reduced)
    }
}
