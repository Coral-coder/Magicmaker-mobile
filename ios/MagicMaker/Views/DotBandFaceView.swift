import Combine
import SwiftUI

// The band face as SETTINGS → BAND DISPLAY asks for it, for the Standard theme's screens (and the
// VFD theme's sheets): DOT MATRIX draws the face the VFD theme lights on its grid, cell for cell,
// as dots on black (DotBandFaceView); SMOOTH draws the Standard theme's puck (BandFaceView).
// BandLoopFace plays a packet on a loop from one shared clock, so a long list of rows animates
// from a single timer and only while its rows are on screen.

// MARK: - Dot-matrix face

/// The VFD theme's dot-matrix band face in a SwiftUI view: `cells` x `cells` cells on black, the
/// lit ones in the same true colours the VFD grid uses (BandDotFace: the BAND PREVIEW style, or
/// five round LEDs for the dots style). Square, centred in its frame.
struct DotBandFaceView: View {
    let leds: [BandRGB]
    let cells: Int
    let outline: Bool

    init(leds: [BandRGB], cells: Int = 19, outline: Bool = false) {
        self.leds = leds
        self.cells = cells
        self.outline = outline
    }

    var body: some View {
        let n: Int = cells
        let bytes: [UInt8] = DotBandFaceView.cellBytes(leds: leds, cells: n, outline: outline)
        return Canvas { ctx, size in
            DotBandFaceView.draw(ctx, size: size, bytes: bytes, cells: n)
        }
    }

    /// The face's cells (BandDotFace.cells) in the style in use and the VFD base colour's dim ink.
    static func cellBytes(leds: [BandRGB], cells: Int, outline: Bool) -> [UInt8] {
        var unit: [(r: Double, g: Double, b: Double)?] = []
        for led in leds.prefix(5) {
            if led.isOff {
                unit.append(nil)
            } else {
                let d = led.display
                unit.append((r: d.r, g: d.g, b: d.b))
            }
        }
        while unit.count < 5 { unit.append(nil) }
        let palette: [VFDRGB] = VFDPalette.colors(for: VFDSettings.shared.base)
        let dimInk: VFDRGB = palette.count > 3 ? palette[3] : VFDRGB(r: 0x66, g: 0x46, b: 0x08)
        return BandDotFace.cells(unit, BandFaceStyle.current, size: cells,
                                 dim: (r: dimInk.r, g: dimInk.g, b: dimInk.b), outline: outline)
    }

    /// The cells as dots on a black square. Cells of one colour are filled together.
    static func draw(_ ctx: GraphicsContext, size: CGSize, bytes: [UInt8], cells n: Int) {
        let side: CGFloat = min(size.width, size.height)
        if side <= 0 || n <= 0 { return }
        let ox: CGFloat = (size.width - side) / 2
        let oy: CGFloat = (size.height - side) / 2
        let pitch: CGFloat = side / CGFloat(n)
        let square: CGRect = CGRect(x: ox, y: oy, width: side, height: side)
        ctx.fill(Path(roundedRect: square, cornerRadius: min(3, pitch)), with: .color(Color.black))
        if bytes.count != n * n * 3 { return }
        // A lit cell leaves a dark gap to the next one, as the display's cells do.
        let dot: CGFloat = max(0.6, pitch * 0.8)
        let inset: CGFloat = (pitch - dot) / 2
        let round: Bool = pitch >= 2.5
        var paths: [UInt32: Path] = [:]
        var order: [UInt32] = []
        var i: Int = 0
        for row in 0..<n {
            for col in 0..<n {
                let r: UInt8 = bytes[i]
                let g: UInt8 = bytes[i + 1]
                let b: UInt8 = bytes[i + 2]
                i += 3
                if r == 0 && g == 0 && b == 0 { continue }
                let key: UInt32 = (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
                let rect: CGRect = CGRect(x: ox + CGFloat(col) * pitch + inset, y: oy + CGFloat(row) * pitch + inset,
                                          width: dot, height: dot)
                var path: Path
                if let have = paths[key] {
                    path = have
                } else {
                    path = Path()
                    order.append(key)
                }
                if round {
                    path.addEllipse(in: rect)
                } else {
                    path.addRect(rect)
                }
                paths[key] = path
            }
        }
        for key in order {
            guard let path = paths[key] else { continue }
            let colour: Color = Color(.sRGB, red: Double((key >> 16) & 0xFF) / 255.0,
                                      green: Double((key >> 8) & 0xFF) / 255.0,
                                      blue: Double(key & 0xFF) / 255.0, opacity: 1.0)
            ctx.fill(path, with: .color(colour))
        }
    }
}

// MARK: - The face in the chosen band display

/// One band face showing `leds` as SETTINGS → BAND DISPLAY says: the dot-matrix face (`cells`
/// cells a side, with the Lab's outline when asked) or the smooth puck. Equatable, so a list of
/// faces on one clock redraws only the faces whose LEDs changed (`.equatable()`).
struct BandDisplayFace: View, Equatable {
    let leds: [BandRGB]
    let spill: Bool
    let cells: Int
    let outline: Bool
    let mode: BandDisplayMode
    /// The BAND PREVIEW style kind when the face was made: a new style redraws the face.
    let styleKind: Int

    init(leds: [BandRGB], spill: Bool = false, cells: Int = 19, outline: Bool = false, mode: BandDisplayMode) {
        self.leds = leds
        self.spill = spill
        self.cells = cells
        self.outline = outline
        self.mode = mode
        self.styleKind = BandFaceStyle.current.kind.rawValue
    }

    nonisolated static func == (a: BandDisplayFace, b: BandDisplayFace) -> Bool {
        return a.leds == b.leds && a.spill == b.spill && a.cells == b.cells && a.outline == b.outline
            && a.mode == b.mode && a.styleKind == b.styleKind
    }

    var body: some View {
        if mode == BandDisplayMode.smooth {
            BandFaceView(leds: leds, spill: spill, classic: true)
        } else {
            DotBandFaceView(leds: leds, cells: cells, outline: outline)
        }
    }
}

// MARK: - Shared clock

/// The one clock of every looping band face on screen: 20 ticks a second while at least one face
/// is showing, none otherwise. Faces join in onAppear and leave in onDisappear, so the rows of a
/// lazy list that are off screen cost nothing.
final class BandFaceClock: ObservableObject {
    static let shared: BandFaceClock = BandFaceClock()

    /// Seconds since the reference date at the last tick (the VFD theme's loops use the same clock).
    @Published private(set) var time: Double = Date().timeIntervalSinceReferenceDate

    private var users: Int = 0
    private var timer: Timer? = nil

    init() {}

    func join() {
        users += 1
        if timer == nil {
            start()
        }
    }

    func leave() {
        users = max(0, users - 1)
        if users == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    private func start() {
        time = Date().timeIntervalSinceReferenceDate
        let made: Timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] (_: Timer) -> Void in
            self?.tick()
        }
        made.tolerance = 0.01
        // Common modes: the faces keep playing while a list scrolls.
        RunLoop.main.add(made, forMode: RunLoop.Mode.common)
        timer = made
    }

    private func tick() {
        if users <= 0 { return }
        time = Date().timeIntervalSinceReferenceDate
    }
}

// MARK: - A packet playing on a loop

/// A band face playing packet `hex` on a loop (its frames, repeats and fade, then `gapMs` dark), in
/// the chosen band display. The timeline comes from BandTimelineCache (built once per packet) and
/// the time from BandFaceClock (one timer for every face). A packet without a playable effect is
/// a still, dark face and uses no clock. Square; give it a frame.
struct BandLoopFace: View {
    let hex: String
    let cells: Int
    let spill: Bool
    let outline: Bool
    let gapMs: Int
    /// Read so the face follows a new BAND DISPLAY choice at once.
    @AppStorage(BandDisplay.key) private var storedMode: String = ""

    init(hex: String, cells: Int = 19, spill: Bool = false, outline: Bool = false, gapMs: Int = 600) {
        self.hex = hex
        self.cells = cells
        self.spill = spill
        self.outline = outline
        self.gapMs = gapMs
    }

    var body: some View {
        let mode: BandDisplayMode = BandDisplayMode(rawValue: storedMode) ?? BandDisplay.inherited
        if let timeline = BandTimelineCache.timeline(hex) {
            BandLoopFacePlaying(timeline: timeline, cells: cells, spill: spill, outline: outline, gapMs: gapMs,
                                mode: mode)
        } else {
            BandDisplayFace(leds: Array(repeating: BandRGB.off, count: 5), spill: spill, cells: cells,
                            outline: outline, mode: mode)
        }
    }
}

/// The playing half of BandLoopFace: follows the shared clock while it is on screen.
private struct BandLoopFacePlaying: View {
    let timeline: BandTimeline
    let cells: Int
    let spill: Bool
    let outline: Bool
    let gapMs: Int
    let mode: BandDisplayMode
    @ObservedObject private var clock: BandFaceClock = BandFaceClock.shared

    init(timeline: BandTimeline, cells: Int, spill: Bool, outline: Bool, gapMs: Int, mode: BandDisplayMode) {
        self.timeline = timeline
        self.cells = cells
        self.spill = spill
        self.outline = outline
        self.gapMs = gapMs
        self.mode = mode
    }

    var body: some View {
        let leds: [BandRGB] = BandTimelineCache.leds(timeline, time: clock.time, gapMs: gapMs)
        return BandDisplayFace(leds: leds, spill: spill, cells: cells, outline: outline, mode: mode)
            .equatable()
            .onAppear {
                clock.join()
            }
            .onDisappear {
                clock.leave()
            }
    }
}

/// The small face in front of a packet row (26 pt): BandLoopFace at the VFD rows' 19 cells.
/// Show it only for packets BandTimelineCache.plays.
struct PacketRowFace: View {
    static let side: CGFloat = 26

    let hex: String

    init(hex: String) {
        self.hex = hex
    }

    var body: some View {
        BandLoopFace(hex: hex, cells: 19)
            .frame(width: PacketRowFace.side, height: PacketRowFace.side)
            .accessibilityHidden(true)
    }
}
