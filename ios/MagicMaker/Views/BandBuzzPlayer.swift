import CoreHaptics
import UIKit

/// Plays one of the band's vibration patterns on the phone, pulse for pulse (lengths and strengths
/// from `BandBlocks.buzzPulses`), so a buzz can be felt before it is sent.
@MainActor
enum BandBuzzPlayer {
    private static var engine: CHHapticEngine? = nil

    /// Feel pattern `pattern` (1...11) now. Does nothing for "no buzz"; falls back to plain taps on
    /// a device without a haptic engine.
    static func play(_ pattern: Int) {
        let pulses = BandBlocks.buzzPulses(pattern)
        if pulses.isEmpty { return }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            return
        }
        do {
            if engine == nil {
                let made = try CHHapticEngine()
                made.isAutoShutdownEnabled = true
                made.resetHandler = { Task { @MainActor in BandBuzzPlayer.engine = nil } }
                made.stoppedHandler = { _ in Task { @MainActor in BandBuzzPlayer.engine = nil } }
                engine = made
            }
            guard let live = engine else { return }
            try live.start()
            var events: [CHHapticEvent] = []
            var at: Double = 0
            for p in pulses {
                let seconds: Double = Double(p.ms) / 1000.0
                if p.strength > 0 {
                    let level: Float = max(0.05, Float(p.strength) / 255.0)
                    events.append(CHHapticEvent(eventType: .hapticContinuous, parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: level),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.35),
                    ], relativeTime: at, duration: seconds))
                }
                at += seconds
            }
            let player = try live.makePlayer(with: try CHHapticPattern(events: events, parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            engine = nil
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        }
    }
}
