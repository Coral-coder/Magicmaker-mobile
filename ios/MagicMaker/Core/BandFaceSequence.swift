import Foundation

/// Picks and steps the real `animagictotl` light sequence the band-face animator shows for a Lab
/// packet, and is the single brain both themes share (standard `BandFaceAnimatorView`, VFD
/// `VFDLabScreen.bandFace`) — like `BandEffectModel` and `DisneyTlv`, it is a pure Core type both
/// call rather than a per-theme reimplementation.
///
/// What the band actually displays for a received advert is produced by the SEPARATE ACE LedMgr /
/// animationApi (`animagictotl`) subsystem, driven by the InPark experience state machine — the
/// receive path (analysis/receive.md §7) selects experiences and timers, it does NOT contain a
/// byte-level E9→LED renderer, and the broadcast→stored-sequence mapping is not in the firmware we
/// read. So the animator plays a REAL MAP_ALICE sequence (RENDER_SPEC, verbatim, full brightness,
/// step playback) that is representative of the effect family the packet implies — it is honest
/// about not being the exact per-packet frames the band would synthesise.
enum BandFaceSequence {
    /// The chosen sequence for a Lab packet: its decoded frames, the slot it came from and that
    /// slot's name, and the effect family the packet implied (nil = no known band effect).
    struct Selection: Equatable {
        let slot: Int
        let name: String
        let frames: [AnimagictotlFrame]
        let kind: BandEffectModel.Kind
        /// Always true for now: the frames are a representative stored sequence, not the exact
        /// per-packet output (see the type note). Kept explicit so the UI never overstates it.
        let representative: Bool
        /// True when there is more than one frame, i.e. the face animates rather than holding.
        var animates: Bool { frames.count > 1 }
    }

    /// Representative MAP slot for an effect family. The band keeps its own stored sequence per
    /// experience; these are the closest-shaped real captures in `MagicBandSamples`.
    static func slot(for kind: BandEffectModel.Kind) -> Int {
        switch kind {
        case .single, .wand, .rgb, .centrePulse:
            return 1    // PERSONAL FADE — a solid colour fading up and down
        case .crossfade, .pulseBurst, .repeatFade:
            return 2    // BLUE BREATHE — a synchronous pulse
        case .dual, .alternate, .toggle:
            return 6    // two-tone sweep
        case .rainbow, .rotate, .stepper, .complex:
            return 8    // rotating hue
        case .comet, .circle:
            return 3    // WHITE COMET — a head sweeping the corners with a fading tail
        case .twinkle, .flicker:
            return 10   // per-zone twinkle
        case .strobe, .lightning:
            return 12   // hard flashes
        case .none, .ping:
            return 2    // a representative sequence when the packet implies no known light
        }
    }

    /// The selection for a Lab packet (its canonical hex). Falls back to the default representative
    /// sequence when nothing decodes.
    static func select(_ hexRaw: String) -> Selection {
        let model: BandEffectModel = BandEffectModel.from(hexRaw)
        let slot: Int = BandFaceSequence.slot(for: model.kind)
        let sample: MagicBandSample = MagicBandSamples.sample(slot: slot)
            ?? MagicBandSamples.slots.first
            ?? MagicBandSample(slot: 0, name: "OFF", base64: "")
        let frames: [AnimagictotlFrame] = (try? Animagictotl.decode(base64: sample.base64)) ?? []
        let safe: [AnimagictotlFrame] = frames.isEmpty ? [BandFaceSequence.darkFrame] : frames
        return Selection(slot: sample.slot, name: sample.name, frames: safe, kind: model.kind, representative: true)
    }

    /// 5 LEDs off — the fallback when a sequence is empty or fails to decode.
    static let darkFrame: AnimagictotlFrame = AnimagictotlFrame(
        durationMs: 100, leds: Array(repeating: RGB8(r: 0, g: 0, b: 0), count: 5))

    /// RENDER_SPEC §2 step playback: the index of the frame on the face at `seconds` since the
    /// reference date. Durations are summed in ms and the cursor loops to frame 0 (`loop_start`)
    /// at the end; there is no cross-fade. A single-frame sequence is always frame 0. Pure, so the
    /// standard theme (TimelineView) and the VFD theme (ctx.time) step identically.
    static func frameIndex(_ frames: [AnimagictotlFrame], atSeconds seconds: Double) -> Int {
        if frames.count <= 1 { return 0 }
        var total: Int = 0
        for f in frames { total += max(1, f.durationMs) }
        if total <= 0 || !seconds.isFinite { return 0 }
        let totalMs: Double = Double(total)
        var t: Double = (seconds * 1000.0).truncatingRemainder(dividingBy: totalMs)
        if t < 0 { t += totalMs }
        var acc: Double = 0
        for (i, f) in frames.enumerated() {
            acc += Double(max(1, f.durationMs))
            if t < acc { return i }
        }
        return frames.count - 1
    }

    /// The five LED colours on the face at `seconds`, at full brightness (RENDER_SPEC §3: the band's
    /// global brightness scalar emulated at 100, rendered verbatim — personalizedColorGroup is
    /// already baked into the stored bytes, §5). Always exactly five entries.
    static func leds(_ frames: [AnimagictotlFrame], atSeconds seconds: Double) -> [RGB8] {
        let i: Int = frameIndex(frames, atSeconds: seconds)
        guard frames.indices.contains(i) else { return darkFrame.leds }
        let leds: [RGB8] = frames[i].leds
        if leds.count == 5 { return leds }
        var out: [RGB8] = leds
        while out.count < 5 { out.append(RGB8(r: 0, g: 0, b: 0)) }
        return Array(out.prefix(5))
    }
}
