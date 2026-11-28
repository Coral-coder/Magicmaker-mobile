import SwiftUI

// The accurate MagicBand+ face animator pinned at the top of the Lab, and the "HOW THE BAND READS
// THIS" receive-pipeline section under the builder. The face renders a REAL `animagictotl` MAP
// sequence (docs/RENDER_SPEC) on the five LEDs — four corners + centre, true geometry — at full
// brightness, stepping frame to frame on each frame's own millisecond duration with no cross-fade.
// What sequence it plays follows the effect the Lab packet implies (BandFaceSequence), falling back
// to a representative sequence; the band synthesises its own per-packet frames, so the caption is
// explicit that this is representative, not the exact bytes the band would show.

/// The top-of-Lab band animator: the square face on the left, a text column on the right.
struct BandFaceAnimatorView: View {
    let hex: String
    /// Scan-strip style: two tight rows of text, as the old preview's `compact` did.
    var compact: Bool = false

    /// RENDER_SPEC §3: the band's global brightness scalar is emulated at full (100%).
    private static let brightnessPct: Int = 100

    /// LED index → position on the square face as a fraction (RENDER_SPEC §4 working layout, matching
    /// the broadcast-side zones Z1..Z5): 0 bottom-left, 1 top-left, 2 centre, 3 top-right, 4 bottom-right.
    private static let ledFrac: [CGPoint] = [
        CGPoint(x: 0.20, y: 0.80), CGPoint(x: 0.20, y: 0.20), CGPoint(x: 0.50, y: 0.50),
        CGPoint(x: 0.80, y: 0.20), CGPoint(x: 0.80, y: 0.80),
    ]

    var body: some View {
        let model: BandEffectModel = BandEffectModel.from(hex)
        let selection: BandFaceSequence.Selection = BandFaceSequence.select(hex)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !selection.animates)) { context in
            let seconds: Double = context.date.timeIntervalSinceReferenceDate
            let leds: [RGB8] = BandFaceSequence.leds(selection.frames, atSeconds: seconds)
            HStack(spacing: 12) {
                face(leds)
                    .aspectRatio(1, contentMode: .fit)
                textColumn(model, selection, seconds: seconds)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, compact ? 2 : 6)
        }
        .background(MMTheme.navy)
    }

    // MARK: - Face

    private func face(_ leds: [RGB8]) -> some View {
        Canvas { ctx, size in
            let w: CGFloat = min(size.width, size.height)
            let face: CGRect = CGRect(x: w * 0.08, y: w * 0.08, width: w * 0.84, height: w * 0.84)
            let ledR: CGFloat = w * 0.085
            let facePath: Path = Path(roundedRect: face, cornerRadius: w * 0.07)
            ctx.fill(facePath, with: .color(Color(red: 0.043, green: 0.078, blue: 0.14)))
            ctx.stroke(facePath, with: .color(MMTheme.panelLine), lineWidth: w * 0.012)
            let dim: Color = Color(red: 0.08, green: 0.14, blue: 0.23)
            for i: Int in 0..<5 {
                let p: CGPoint = CGPoint(x: face.minX + BandFaceAnimatorView.ledFrac[i].x * face.width,
                                         y: face.minY + BandFaceAnimatorView.ledFrac[i].y * face.height)
                let raw: RGB8 = leds.indices.contains(i) ? leds[i] : RGB8(r: 0, g: 0, b: 0)
                let c: RGB8 = raw.scaled(brightnessPct: BandFaceAnimatorView.brightnessPct)
                let lit: Bool = c.r != 0 || c.g != 0 || c.b != 0
                let color: Color = lit ? Color(bandRGB8: c) : dim
                if lit {
                    // A soft halo under the lit core.
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR * 2.2, y: p.y - ledR * 2.2,
                                                    width: ledR * 4.4, height: ledR * 4.4)),
                             with: .color(color.opacity(0.30)))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - ledR, y: p.y - ledR, width: ledR * 2, height: ledR * 2)),
                         with: .color(color))
            }
        }
    }

    // MARK: - Text

    @ViewBuilder
    private func textColumn(_ model: BandEffectModel, _ selection: BandFaceSequence.Selection, seconds: Double) -> some View {
        if compact {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text("BAND").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                    Text((MagicClassifier.classify(hex)?.label ?? model.note).uppercased())
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(model.kind == .none ? MMTheme.textDim : MMTheme.cyan)
                        .lineLimit(1)
                }
                Text("SLOT \(selection.slot) · \(selection.name)")
                    .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyanDim).lineLimit(1)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text("BAND FACE (REPRESENTATIVE)").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                Text(model.kind == .none ? "NO EFFECT" : BandLedAnimation.kindName(model.kind))
                    .font(MMTheme.techHeader())
                    .foregroundStyle(model.kind == .none ? MMTheme.textDim : MMTheme.cyan)
                Text("PLAYS MAP SLOT \(selection.slot) · \(selection.name.uppercased())")
                    .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyanDim).lineLimit(1)
                Text("REAL BAND SEQUENCE · THE BAND PICKS ITS OWN FOR A BROADCAST")
                    .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.amber)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if model.buzz > 0 {
                    let name: String = LabPacketBuilder.vibrationPatterns.first { $0.id == model.buzz }?.label ?? "#\(model.buzz)"
                    let on: Bool = BandLedAnimation.buzzOn(phase: BandLedAnimation.phase(seconds))
                    Text("BUZZ · \(name.uppercased())")
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(on ? MMTheme.cyan : MMTheme.cyanDim)
                }
            }
        }
    }
}

// MARK: - Receive pipeline section

/// "HOW THE BAND READS THIS": the real BLE receive path (ReceivePipeline / analysis/receive.md)
/// shown stage by stage, each lit when the current packet triggers it, each tagged by how sure we
/// are (Proven = from the firmware; Inferred = broadcast-side payload reading).
struct LabReceivePipelineView: View {
    let hex: String
    @State private var expanded: Bool = true

    var body: some View {
        let stages: [ReceivePipeline.Stage] = ReceivePipeline.stages(hex)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(MMTheme.cyan)
                    Text("HOW THE BAND READS THIS").font(MMTheme.techHeader()).foregroundStyle(MMTheme.cyan)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                Text("The real firmware receive path (analysis/receive.md), stage by stage. A lit stage is one this packet reaches.")
                    .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(Array(stages.enumerated()), id: \.offset) { item in
                    LabPipelineStageRow(stage: item.element)
                }
            }
        }
    }
}

private struct LabPipelineStageRow: View {
    let stage: ReceivePipeline.Stage

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // A lit dot when this packet triggers the stage, a hollow one when it does not.
            Circle()
                .fill(stage.active ? MMTheme.cyan : Color.clear)
                .overlay(Circle().stroke(stage.active ? MMTheme.cyan : MMTheme.panelLine, lineWidth: 1))
                .frame(width: 8, height: 8)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(stage.title.uppercased())
                        .font(MMTheme.techLabel())
                        .foregroundStyle(stage.active ? MMTheme.textPrimary : MMTheme.textDim)
                        .lineLimit(2)
                    Text(stage.confidence.rawValue.uppercased())
                        .font(MMTheme.techLabel(8))
                        .foregroundStyle(confidenceColor(stage.confidence))
                }
                Text(stage.detail)
                    .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if !stage.source.isEmpty {
                    Text(stage.source)
                        .font(MMTheme.techLabel(8)).foregroundStyle(MMTheme.cyanDim)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func confidenceColor(_ c: ReceivePipeline.Confidence) -> Color {
        switch c {
        case .proven: return MMTheme.cyan
        case .inferred: return MMTheme.amber
        case .disputed: return MMTheme.amber
        case .unknown: return MMTheme.textDim
        }
    }
}

extension Color {
    /// A linear 8-bit band LED colour drawn as plain sRGB (RENDER_SPEC §3: no gamma, no LUT).
    init(bandRGB8 c: RGB8) {
        self.init(.sRGB, red: Double(c.r) / 255.0, green: Double(c.g) / 255.0, blue: Double(c.b) / 255.0, opacity: 1.0)
    }
}
