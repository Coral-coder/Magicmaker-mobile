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
        // A packet with a light effect is described by the band's own verdict and what it is made
        // of, not by a guess from its shape.
        let canonical: String = HexUtils.canonicalHex(hex).uppercased()
        let hasEffect: Bool = !compact && BandComposer.locate(canonical) != nil
        let verdict: BandCheck? = hasEffect ? BandCheck.check(canonical, wakeAll: PacketFilters.wakeAllEnabled) : nil
        let madeOf: String = hasEffect ? BandPreviewView.madeOf(canonical) : ""
        let loopMs: Int = max(1, (timeline?.totalMs ?? 0) + BandPreviewView.gapMs)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let elapsed: Double = max(0, context.date.timeIntervalSince(start))
            let ms: Int = Int(elapsed * 1000) % loopMs
            let leds: [BandRGB] = timeline?.leds(atMs: ms) ?? Array(repeating: BandRGB.off, count: 5)
            let t = BandLedAnimation.phase(context.date.timeIntervalSinceReferenceDate)
            HStack(spacing: 12) {
                // SETTINGS → BAND DISPLAY: the VFD dot-matrix face (the Lab's 55 cells with its
                // outline; a list row's 19 cells on the compact strip) or the smooth puck.
                BandDisplayFace(leds: leds, spill: !compact, cells: compact ? 19 : 55, outline: !compact,
                                mode: BandDisplay.mode)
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
                    if let v = verdict {
                        Text(v.headline.uppercased())
                            .font(MMTheme.techHeader())
                            .foregroundStyle(v.level == .bad ? MMTheme.error : MMTheme.cyan)
                            .lineLimit(2)
                        Text(madeOf.uppercased())
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(MMTheme.textDim)
                            .lineLimit(2)
                    } else {
                        Text(model.kind == .none ? "NO EFFECT" : BandLedAnimation.kindName(model.kind))
                            .font(MMTheme.techHeader())
                            .foregroundStyle(model.kind == .none ? MMTheme.textDim : MMTheme.cyan)
                        let approx: Bool = !(timeline?.exact ?? true)
                        Text(model.note.uppercased() + (approx ? " · APPROX." : ""))
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(approx ? MMTheme.amber : MMTheme.textDim)
                            .lineLimit(2)
                    }
                    if let tl = timeline {
                        Text(BandPreviewView.timingText(tl))
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(MMTheme.textDim)
                            .lineLimit(1)
                    }
                    if model.buzz > 0 {
                        let name = BandBlocks.buzzLabel(model.buzz)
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

    /// "Five LEDs · Rotate": the colour layout and the motion of an effect packet.
    static func madeOf(_ canonical: String) -> String {
        let cur = BandComposer.colours(canonical)
        let layout: String = cur?.layout?.label ?? (cur == nil ? "Own colours" : "Custom colours")
        return layout + " · " + BandBlocks.motionName(BandComposer.motion(canonical))
    }
}

// `BandLedColor` and `BandLedAnimation` (kind names, the BUZZ blink) live in BandLedAnimation.swift.
