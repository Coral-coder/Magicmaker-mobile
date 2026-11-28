import SwiftUI

/// What we expect the packet to look like on the band: the square face with its five LEDs
/// (four corners and the centre), animating the decoded `BandEffectModel` in a loop. Pinned above
/// the Lab so it is always visible and follows every change to the packet. Colours are exact;
/// where the motion or LED order is reproduced from other decoders the caption shows APPROX.
struct BandPreviewView: View {
    let hex: String
    var compact: Bool = false
    var title: String = "BAND PREVIEW"

    var body: some View {
        let model = BandEffectModel.from(hex)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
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

                    // Zones Z1..Z5 = bottom-left, top-left, centre, top-right, bottom-right.
                    let inset = w * 0.20
                    let points = [
                        CGPoint(x: face.minX + inset, y: face.maxY - inset),
                        CGPoint(x: face.minX + inset, y: face.minY + inset),
                        CGPoint(x: face.midX, y: face.midY),
                        CGPoint(x: face.maxX - inset, y: face.minY + inset),
                        CGPoint(x: face.maxX - inset, y: face.maxY - inset),
                    ]
                    for (z, p) in points.enumerated() {
                        let lit: Color? = BandLedAnimation.color(model, zone: z, phase: t)?.color
                        let c = lit ?? dim
                        if lit != nil {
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
                    Text(model.note.uppercased() + (model.approximate ? " · APPROX." : ""))
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(model.approximate ? MMTheme.amber : MMTheme.textDim)
                        .lineLimit(2)
                    if model.durationMs > 0 || model.alwaysOn {
                        let dur = model.alwaysOn ? "ALWAYS ON" : "~\(model.durationMs / 1000)S" + (model.fadeMs > 0 ? " · \(model.fadeMs / 1000)S FADE" : "")
                        Text(dur).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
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
    }
}

// `BandLedColor` and `BandLedAnimation` now live in BandLedAnimation.swift (shared with the
// Apple Watch's MAGICBAND+ page so both render a packet's light face identically).
