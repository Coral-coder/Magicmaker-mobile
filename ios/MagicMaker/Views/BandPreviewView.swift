import SwiftUI

/// What the band shows for the packet: the square face with its five LEDs (four corners and the
/// centre) playing the EXACT frames a MagicBand+ generates for this effect (BandFrameGenerator —
/// reverse-engineered from the band firmware and checked against it frame-for-frame): its 30-frame
/// main loop step by step with no interpolation, repeated as many times as the packet says, then its
/// fade to black. The preview starts over whenever the packet changes, and loops after a short dark
/// gap. Pinned above the Lab so it always follows the packet being built. APPROX only when the
/// packet carries motion opcodes the generator cannot reproduce exactly.
struct BandPreviewView: View {
    let hex: String
    var compact: Bool = false
    var title: String = "BAND PREVIEW"

    @State private var start: Date = Date()

    /// Dark pause between loops of the preview (the band itself plays once and goes dark).
    private static let gapMs: Int = 800

    var body: some View {
        let model = BandEffectModel.from(hex)
        let timeline: BandTimeline? = BandFrameGenerator.timeline(fromHex: hex)
        let loopMs: Int = max(1, (timeline?.totalMs ?? 0) + BandPreviewView.gapMs)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let elapsed: Double = max(0, context.date.timeIntervalSince(start))
            let ms: Int = Int(elapsed * 1000) % loopMs
            let leds: [BandRGB] = timeline?.leds(atMs: ms) ?? Array(repeating: BandRGB.off, count: 5)
            let t = BandLedAnimation.phase(context.date.timeIntervalSinceReferenceDate)
            HStack(spacing: 12) {
                Canvas { ctx, size in
                    let w = min(size.width, size.height)
                    let face = CGRect(x: w * 0.08, y: w * 0.08, width: w * 0.84, height: w * 0.84)
                    let dim = Color(red: 0.08, green: 0.14, blue: 0.23)
                    let ledR = w * 0.085

                    let facePath = Path(roundedRect: face, cornerRadius: w * 0.07)
                    ctx.fill(facePath, with: .color(Color(red: 0.043, green: 0.078, blue: 0.14)))
                    ctx.stroke(facePath, with: .color(MMTheme.panelLine), lineWidth: w * 0.012)

                    // LED0..LED4 = bottom-left, top-left, centre, top-right, bottom-right.
                    let inset = w * 0.20
                    let points = [
                        CGPoint(x: face.minX + inset, y: face.maxY - inset),
                        CGPoint(x: face.minX + inset, y: face.minY + inset),
                        CGPoint(x: face.midX, y: face.midY),
                        CGPoint(x: face.maxX - inset, y: face.minY + inset),
                        CGPoint(x: face.maxX - inset, y: face.maxY - inset),
                    ]
                    for (z, p) in points.enumerated() {
                        let led: BandRGB = z < leds.count ? leds[z] : BandRGB.off
                        let c: Color = led.isOff ? dim : Color(bandRGB: led)
                        if !led.isOff {
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR * 2.2, y: p.y - ledR * 2.2, width: ledR * 4.4, height: ledR * 4.4)), with: .color(c.opacity(0.30)))
                        }
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR, y: p.y - ledR, width: ledR * 2, height: ledR * 2)), with: .color(c))
                    }
                }
                .aspectRatio(1, contentMode: .fit)

                VStack(alignment: .leading, spacing: 1) {
                    if compact {
                        // Scan-page strip: exactly two text rows. Title and classification share the first.
                        HStack(spacing: 8) {
                            Text(title).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                            Text((MagicClassifier.classify(hex)?.label ?? model.note).uppercased())
                                .font(MMTheme.techLabel(9))
                                .foregroundStyle(model.kind == .none ? MMTheme.textDim : MMTheme.cyan)
                                .lineLimit(1)
                        }
                        Text(HexUtils.canonicalHex(hex))
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(MMTheme.cyanDim)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                    Text(title).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                    Text(model.kind == .none ? "NO EFFECT" : BandLedAnimation.kindName(model.kind))
                        .font(MMTheme.techHeader())
                        .foregroundStyle(model.kind == .none ? MMTheme.textDim : MMTheme.cyan)
                    let approx: Bool = !(timeline?.exact ?? true)
                    Text(model.note.uppercased() + (approx ? " · APPROX." : ""))
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(approx ? MMTheme.amber : MMTheme.textDim)
                        .lineLimit(2)
                    if let tl = timeline {
                        Text(BandPreviewView.timingText(tl))
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(MMTheme.textDim)
                            .lineLimit(1)
                    }
                    if model.buzz > 0 {
                        let name = LabPacketBuilder.vibrationPatterns.first { $0.id == model.buzz }?.label ?? "#\(model.buzz)"
                        let on = BandLedAnimation.buzzOn(phase: t)
                        Text("BUZZ · \(name.uppercased())")
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(on ? MMTheme.cyan : MMTheme.cyanDim)
                    }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, compact ? 2 : 6)
        }
        .background(MMTheme.navy)
        .task(id: hex) { start = Date() }
    }

    /// "21.0S · STEP 50MS ×14 · FADE 1.0S" — the band's real timing for this packet.
    static func timingText(_ tl: BandTimeline) -> String {
        func s(_ ms: Int) -> String { String(format: "%.1fS", Double(ms) / 1000) }
        let step: Int = tl.main.first?.durationMs ?? 0
        var out: String = s(tl.mainMs * tl.repeats) + " · STEP \(step)MS ×\(tl.repeats)"
        if tl.fadeMs > 220 { out += " · FADE " + s(tl.fadeMs) }
        if tl.preDelayMs > 0 { out += " · +\(tl.preDelayMs)MS DELAY" }
        return out
    }
}

// `BandLedColor` and `BandLedAnimation` (kind names, the BUZZ blink) live in BandLedAnimation.swift.
