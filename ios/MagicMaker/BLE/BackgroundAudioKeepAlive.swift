import AVFoundation
import Foundation

/// Keeps the app process running while it is in the background so the Disney scan, which uses no
/// service filter, keeps delivering adverts. iOS suspends a backgrounded app within seconds, and a
/// suspended app hears nothing; a scan started fresh while backgrounded falls under the background
/// rules, where `scanForPeripherals(withServices: nil)` returns nothing and manufacturer-data
/// adverts (every wand and band packet) can never be matched by a service filter. The only way to
/// keep hearing them is to keep the app out of the suspended state, so the scan that was started in
/// the foreground keeps running under foreground rules.
///
/// The trick: hold an active audio session and play silence on a loop, under the `audio` background
/// mode. An app that is producing audio is never suspended, so the running scan survives. The buffer
/// is zeroed (true silence) and the session mixes with others, so nothing the person is listening to
/// is touched. This is a private-use hack and would not pass App Store review; this app never ships
/// there. Mirrors the keep-alive Hushkeys uses.
///
/// Not thread-safe; drive it from the main actor, as `AppViewModel` does.
final class BackgroundAudioKeepAlive {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private(set) var running = false

    /// Starts (or keeps) the silent loop and an active audio session. Idempotent.
    func start() {
        guard !running else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            return
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(44_100)) else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        buffer.frameLength = buffer.frameCapacity // zeroed samples == silence

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            engine.detach(player)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
        player.play()
        running = true
    }

    /// Stops the loop and releases the audio session. Idempotent.
    func stop() {
        guard running else { return }
        player.stop()
        engine.stop()
        engine.detach(player)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        running = false
    }
}
