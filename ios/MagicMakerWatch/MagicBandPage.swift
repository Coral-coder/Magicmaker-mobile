import SwiftUI

// MAGICBAND+ (docs/RENDER_SPEC): a self-contained, offline emulator of a MagicBand+ face. It plays
// the band's real `animagictotl` MAP light sequences on the five RGB LEDs (four corners + centre)
// at full brightness, stepping frame to frame on each frame's own duration. The Digital Crown or a
// tap switches between the band's slots. No iPhone and no network are needed: the sequences are
// bundled (MagicBandSamples) and decoded on the watch (Animagictotl).

/// Plays a decoded sequence on a wall-clock schedule (RENDER_SPEC §2): step to each frame, hold it
/// for its own `durationMs`, then advance; wrap to frame 0 at the end (loop). No cross-fade between
/// frames — any gradient is already explicit frames. A single-frame sequence is held static.
@MainActor
final class MagicBandPlayer: ObservableObject {
    /// The frame currently on the face, or a dark fallback before anything is loaded.
    @Published private(set) var frame: AnimagictotlFrame = MagicBandPlayer.darkFrame
    @Published private(set) var frameIndex: Int = 0

    private(set) var frames: [AnimagictotlFrame] = []
    private var loop: Task<Void, Never>?

    /// 5 LEDs off — shown when a sequence fails to decode or is empty.
    static let darkFrame: AnimagictotlFrame = AnimagictotlFrame(
        durationMs: 100, leds: Array(repeating: RGB8(r: 0, g: 0, b: 0), count: 5))

    var frameCount: Int { frames.count }

    /// Load and start playing a new sequence from the front.
    func play(_ newFrames: [AnimagictotlFrame]) {
        stop()
        let safe: [AnimagictotlFrame] = newFrames.isEmpty ? [MagicBandPlayer.darkFrame] : newFrames
        frames = safe
        frameIndex = 0
        frame = safe[0]
        // A static frame needs no timer; only animate when there is more than one frame.
        guard safe.count > 1 else { return }
        loop = Task { @MainActor [weak self] in
            var cursor: Int = 0
            while !Task.isCancelled {
                guard let self, self.frames.indices.contains(cursor) else { return }
                self.frameIndex = cursor
                self.frame = self.frames[cursor]
                let ms: Int = max(1, self.frames[cursor].durationMs)
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                if Task.isCancelled { return }
                cursor += 1
                if cursor >= self.frames.count { cursor = 0 }   // loop_start = 0 (RENDER_SPEC §2)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    deinit {
        loop?.cancel()
    }
}

/// The MAGICBAND+ emulator page.
struct MagicBandPage: View {
    @EnvironmentObject private var model: WatchModel
    @Environment(\.isLuminanceReduced) private var reduced: Bool
    @StateObject private var player: MagicBandPlayer = MagicBandPlayer()
    @State private var slotIndex: Int = MagicBandPage.defaultSlotIndex
    @State private var crown: Double = Double(MagicBandPage.defaultSlotIndex)

    /// RENDER_SPEC §3: the band emulates its global brightness scalar at full (100%).
    private static let brightnessPct: Int = 100

    private static let samples: [MagicBandSample] = MagicBandSamples.slots

    /// Default to the band's first *animated* slot (slot 0 is a static all-off frame).
    private static var defaultSlotIndex: Int {
        samples.firstIndex { (try? Animagictotl.decode(base64: $0.base64).count) ?? 0 > 1 } ?? 0
    }

    /// LED index → position on the face as a fraction of the square (RENDER_SPEC §4, the
    /// broadcast-side convention: 0 bottom-left, 1 top-left, 2 centre, 3 top-right, 4 bottom-right).
    /// UNCONFIRMED corner assignment — kept here as the one tunable so a real band photo can correct it.
    static let ledPositions: [CGPoint] = [
        CGPoint(x: 0.19, y: 0.81),   // 0 bottom-left
        CGPoint(x: 0.19, y: 0.19),   // 1 top-left
        CGPoint(x: 0.50, y: 0.50),   // 2 centre
        CGPoint(x: 0.81, y: 0.19),   // 3 top-right
        CGPoint(x: 0.81, y: 0.81),   // 4 bottom-right
    ]

    var body: some View {
        let ink: WatchInk = WatchInk(model.theme, reduced: reduced)
        VStack(spacing: 3) {
            Text("MAGICBAND+")
                .font(WatchFont.smallBold)
                .watchTone(.highlight, ink)
                .watchLine()
            face(ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(reduced ? 0.55 : 1.0)   // dim in always-on, like the rest of the watch app
            controls(ink)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .focusable()
        .digitalCrownRotation($crown,
                              from: 0,
                              through: Double(max(0, MagicBandPage.samples.count - 1)),
                              by: 1,
                              sensitivity: .low,
                              isContinuous: false,
                              isHapticFeedbackEnabled: true)
        .onChange(of: crown) { _, value in
            let idx: Int = min(max(0, Int(value.rounded())), MagicBandPage.samples.count - 1)
            if idx != slotIndex { slotIndex = idx }
        }
        .onChange(of: slotIndex) { _, _ in
            loadCurrent()
        }
        .onTapGesture {
            advance()
        }
        .onAppear {
            crown = Double(slotIndex)
            loadCurrent()
        }
        .onDisappear {
            player.stop()
        }
    }

    // MARK: - Face

    /// The square band face: a faint body outline plus the five lit LEDs in their geometry.
    private func face(_ ink: WatchInk) -> some View {
        GeometryReader { (geo: GeometryProxy) in
            let side: CGFloat = min(geo.size.width, geo.size.height)
            let originX: CGFloat = (geo.size.width - side) / 2
            let originY: CGFloat = (geo.size.height - side) / 2
            let leds: [RGB8] = player.frame.leds
            ZStack {
                RoundedRectangle(cornerRadius: side * 0.24)
                    .stroke(ink.dim.opacity(0.35), lineWidth: 1.5)
                    .frame(width: side * 0.94, height: side * 0.94)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                ForEach(0..<5, id: \.self) { (i: Int) in
                    let color: RGB8 = (leds.count == 5 ? leds[i] : RGB8(r: 0, g: 0, b: 0))
                        .scaled(brightnessPct: MagicBandPage.brightnessPct)
                    ledView(color, side: side)
                        .position(x: originX + MagicBandPage.ledPositions[i].x * side,
                                  y: originY + MagicBandPage.ledPositions[i].y * side)
                }
            }
        }
    }

    /// One LED: a dim base body always, and a glowing core + hot centre when lit.
    private func ledView(_ c: RGB8, side: CGFloat) -> some View {
        let lit: Bool = c.r != 0 || c.g != 0 || c.b != 0
        let color: Color = Color(rgb8: c)
        let core: CGFloat = side * 0.13
        return ZStack {
            Circle()
                .fill(Color.white.opacity(0.06))
                .frame(width: core, height: core)
            if lit {
                Circle()
                    .fill(color)
                    .frame(width: core * 2.1, height: core * 2.1)
                    .blur(radius: core * 0.7)                 // soft glow halo
                    .opacity(0.9)
                Circle()
                    .fill(color)
                    .frame(width: core, height: core)         // solid core
                Circle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: core * 0.34, height: core * 0.34)   // hot centre
                    .blur(radius: core * 0.08)
            }
        }
        // Hard set per frame; no implicit animation — gradients are already explicit frames
        // (RENDER_SPEC §2: step only, never interpolated).
        .animation(nil, value: player.frameIndex)
    }

    // MARK: - Controls

    private func controls(_ ink: WatchInk) -> some View {
        let sample: MagicBandSample = MagicBandPage.samples[safe: slotIndex] ?? MagicBandSample(slot: 0, name: "—", base64: "")
        return VStack(spacing: 1) {
            Text(sample.name)
                .font(WatchFont.body)
                .watchTone(.text, ink)
                .watchLine()
            Text("SLOT \(sample.slot) · \(slotIndex + 1)/\(MagicBandPage.samples.count) · CROWN / TAP")
                .font(WatchFont.small)
                .watchTone(.dim, ink)
                .watchLine()
        }
    }

    // MARK: - Actions

    private func loadCurrent() {
        guard let sample: MagicBandSample = MagicBandPage.samples[safe: slotIndex] else {
            player.play([MagicBandPlayer.darkFrame])
            return
        }
        let frames: [AnimagictotlFrame] = (try? Animagictotl.decode(base64: sample.base64)) ?? [MagicBandPlayer.darkFrame]
        player.play(frames)
    }

    /// A tap advances to the next slot (wrapping) and keeps the crown in step.
    private func advance() {
        guard MagicBandPage.samples.count > 1 else { return }
        let next: Int = (slotIndex + 1) % MagicBandPage.samples.count
        slotIndex = next
        crown = Double(next)
    }
}

extension Color {
    /// A linear 8-bit RGB LED colour drawn as plain sRGB (RENDER_SPEC §3: no gamma, no LUT).
    init(rgb8 c: RGB8) {
        self.init(.sRGB,
                  red: Double(c.r) / 255.0,
                  green: Double(c.g) / 255.0,
                  blue: Double(c.b) / 255.0,
                  opacity: 1.0)
    }
}

private extension Array {
    /// Bounds-checked subscript so an out-of-range slot never traps.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
