import Combine
import Foundation
import UIKit

// Replay step bounds: each packet is broadcast for the recorded gap to the next one, clamped
// so that advertising it is practical.
private let replayMinStepMs: Int64 = 60
private let replayMaxStepMs: Int64 = 10_000
private let replayTailMs: Int64 = 800

private struct ReplayStep: Sendable {
    let hex: String
    let durationMs: Int
}

private enum ReplayPlan: Sendable {
    case noMatchingPackets
    case nothingToSend
    case steps([ReplayStep])
}

/// Filters a log and turns it into replay steps, oldest first. Not tied to the main actor, so
/// a large log is prepared on a background task.
private func makeReplayPlan(
    packets: [LoggedPacket],
    categories: Set<String>,
    address: String,
    bandOnly: Bool
) -> ReplayPlan {
    let wantedAddress = address.lowercased()
    var filtered: [LoggedPacket] = []
    for packet in packets {
        if !categories.isEmpty && !categories.contains(packet.category) { continue }
        if !address.isEmpty && packet.sourceAddress.lowercased() != wantedAddress { continue }
        if bandOnly && !packet.isBand { continue }
        filtered.append(packet)
    }
    if filtered.isEmpty { return .noMatchingPackets }

    // Oldest first; packets logged in the same millisecond keep their order in the file.
    let order: [Int] = Array(filtered.indices).sorted { (a: Int, b: Int) -> Bool in
        let ta: Int64 = filtered[a].timestampMs
        let tb: Int64 = filtered[b].timestampMs
        if ta != tb { return ta < tb }
        return a < b
    }

    var steps: [ReplayStep] = []
    steps.reserveCapacity(order.count)
    for position in 0..<order.count {
        let current = filtered[order[position]]
        let hex = HexUtils.canonicalHex(current.hex)
        if hex.isEmpty { continue }
        var gap: Int64 = replayTailMs
        if position < order.count - 1 {
            let next = filtered[order[position + 1]]
            let difference = next.timestampMs.subtractingReportingOverflow(current.timestampMs)
            gap = difference.overflow ? replayMaxStepMs : difference.partialValue
        }
        let clamped: Int64 = min(max(gap, replayMinStepMs), replayMaxStepMs)
        steps.append(ReplayStep(hex: hex, durationMs: Int(clamped)))
    }
    if steps.isEmpty { return .nothingToSend }
    return .steps(steps)
}

/// Everything that sends: single packets, response stacks, the TX and wand loops, the random
/// light show and log replay. An iPhone cannot broadcast these packets itself, so every send is
/// handed to the linked relay through `radioSend`, one at a time.
/// Port of `queueSend`, the radio queue, the loops and replay in Android's
/// `MagicMakerForegroundService.kt`, with the burst lengths of `MagicTransmitter.kt`.
@MainActor
final class TxEngine: ObservableObject {
    /// Status shown when a send was asked for with no relay linked.
    static let notLinkedStatus = "No relay linked — nothing sent"
    /// Status shown when the relay did not take a packet.
    static let sendFailedStatus = "Transmit failed — check relay"
    /// Given to a manual send's completion when a newer manual send or stopAll took it out of
    /// the queue before it ran (the Apple Watch reports it).
    static let droppedStatus = "Not sent — replaced by a newer send or STOP"

    private static let minIntervalMs = 500
    private static let maxIntervalMs = 60_000
    /// A send the relay never answers is given up on this long after its burst should have ended.
    private static let sendWatchdogMs = 15_000

    /// True when a relay is linked and can take a packet.
    var radioReady: () -> Bool = { false }
    /// True while the relay streams the keep-awake ping; a single send then ends on that status.
    var keepAwakeOn: () -> Bool = { false }
    /// Send one packet for durationMs through the linked relay; completion(false) when it could not be sent.
    var radioSend: (_ hex: String, _ durationMs: Int, _ completion: @escaping (Bool) -> Void) -> Void = { _, _, done in done(false) }
    /// A replay step: the packet alone for exactly durationMs, with no wake preamble. Nil when the
    /// relay cannot do that; steps then go through `radioSend`.
    var radioBurst: ((_ hex: String, _ durationMs: Int, _ completion: @escaping (Bool) -> Void) -> Void)? = nil
    /// The palette index of a wand colour that is being sent.
    var onWandColor: ((Int) -> Void)?
    /// Whether the user has scanning switched on: "Scanning" or "Idle" once a replay ends, and
    /// the screen is kept awake while it is on.
    var scanWanted: () -> Bool = { true }
    /// Something else needs the screen kept on (a firmware update); see `refreshIdleTimer`.
    var screenHoldWanted: () -> Bool = { false }

    /// Which loop a relay runs for this engine.
    enum RelayLoop { case tx, wand }
    /// True when the selected relay runs the TX and wand loops itself (the ESP32): this engine then
    /// keeps their switches, packets and intervals for the UI and never times their bursts.
    var relayRunsLoops: () -> Bool = { false }
    /// True when the relay replaces whatever it has on air with a newer send (the ESP32: the
    /// newest wins). A manual send then ends the send in progress (an auto-response, a show burst,
    /// an earlier tap) at once instead of waiting out its time on air and the relay's lead.
    var relayTakesNewestSend: () -> Bool = { false }
    /// Hands a loop change to that relay; `hex` is nil when no packet is picked.
    var relayLoopChanged: ((_ loop: RelayLoop, _ enabled: Bool, _ hex: String?, _ label: String, _ intervalMs: Int) -> Void)?
    /// One step of a playlist handed to the relay: a packet, its label, and the time (ms) the relay
    /// holds it before the next, counted from the end of its burst.
    struct RelayPlaylistStep { let hex: String; let label: String; let stepMs: Int }
    /// Hands the whole playlist to the relay (the ESP32 cycles it itself, so it keeps going when the
    /// phone sleeps). `steps` is empty when disabling.
    var relayPlaylistChanged: ((_ enabled: Bool, _ loop: Bool, _ steps: [RelayPlaylistStep]) -> Void)?
    /// Label the relay reported for a loop packet this iPhone does not have.
    private var relayTxLabel: String? = nil
    private var relayWandLabel: String? = nil

    @Published private(set) var status: String = "Idle"
    @Published private(set) var lastTransmitHex: String = ""
    /// The label given with the last single packet handed to `transmit`.
    @Published private(set) var lastTransmitLabel: String = ""
    @Published private(set) var isTransmitting: Bool = false
    /// The last single packet handed to `transmit` (canonical hex), its label and when (seconds
    /// since the reference date; 0 = never). Plain values: `status` announces every send.
    private(set) var lastSentHex: String = ""
    private(set) var lastSentLabel: String = ""
    private(set) var lastSentAt: Double = 0
    @Published private(set) var txLoopEnabled: Bool = false
    @Published private(set) var txLoopPacketId: Int64 = -1
    @Published private(set) var txLoopIntervalMs: Int = 3000
    @Published private(set) var txLoopLabel: String = "none"
    @Published private(set) var starlightLoopEnabled: Bool = false
    @Published private(set) var starlightLoopPacketId: Int64 = -1
    @Published private(set) var starlightIntervalMs: Int = 3000
    @Published private(set) var starlightLoopLabel: String = "none"
    @Published private(set) var randomShowEnabled: Bool = false
    @Published private(set) var randomShowIntervalMs: Int = 3000
    @Published private(set) var randomShowLabel: String = ""
    /// The packet of the show effect made last (the one `randomShowLabel` names): what IMAGINE's
    /// NOW PLAYING card plays. Empty until the show, or SKIP, has made one.
    @Published private(set) var randomShowHex: String = ""
    /// Every effect the show has made, newest first (kept across launches).
    @Published private(set) var showHistory: [ShowHistoryEntry] = ShowHistoryLog.load()

    /// Loop pacing: false = every `txLoopIntervalMs`; true = again as soon as the effect has played out.
    @Published private(set) var loopWhenEffectEnds: Bool = UserDefaults.standard.bool(forKey: "tx_loop_when_effect_ends")
    /// Show pacing: false = a new effect every `randomShowIntervalMs`; true = when the current one ends.
    @Published private(set) var showWhenEffectEnds: Bool = UserDefaults.standard.bool(forKey: "random_show_when_effect_ends")
    private var lastShowHex: String = ""

    func setLoopWhenEffectEnds(_ on: Bool) {
        loopWhenEffectEnds = on
        UserDefaults.standard.set(on, forKey: "tx_loop_when_effect_ends")
        // A running loop takes the new pace at once.
        if txLoopEnabled { setTxLoop(enabled: true, packetId: nil, intervalMs: nil) }
    }

    func setShowWhenEffectEnds(_ on: Bool) {
        showWhenEffectEnds = on
        UserDefaults.standard.set(on, forKey: "random_show_when_effect_ends")
    }

    /// How long the band plays `hex`, in ms (0 when it would not play it).
    private static func effectLengthMs(_ hex: String?) -> Int {
        guard let hex, !hex.isEmpty else { return 0 }
        let v = BandCheck.check(hex)
        return v.plays ? v.durationMs : 0
    }

    /// The gap between loop sends: the slider's interval, or the effect's own length.
    private func txLoopGapMs() -> Int {
        if loopWhenEffectEnds {
            let length: Int = TxEngine.effectLengthMs(txLoopHex())
            if length > 0 { return TxEngine.clampInterval(length + 150) }
        }
        return txLoopIntervalMs
    }

    /// The gap before the show's next effect.
    private func showGapMs() -> Int {
        if showWhenEffectEnds {
            let length: Int = TxEngine.effectLengthMs(lastShowHex)
            if length > 0 { return TxEngine.clampInterval(length + 150) }
        }
        return randomShowIntervalMs
    }

    /// Whether the show's effects may buzz. Off: every show step goes out with its buzz removed.
    @Published private(set) var showBuzzEnabled: Bool = UserDefaults.standard.object(forKey: "random_show_buzz") as? Bool ?? true

    func setShowBuzz(_ on: Bool) {
        showBuzzEnabled = on
        UserDefaults.standard.set(on, forKey: "random_show_buzz")
    }

    func clearShowHistory() {
        showHistory = []
        ShowHistoryLog.save(showHistory)
    }

    func removeShowHistory(_ id: Int) {
        showHistory.removeAll { $0.id == id }
        ShowHistoryLog.save(showHistory)
    }

    /// The show playlist is playing: the store's playlist entries in order, each for its own time.
    @Published private(set) var playlistEnabled: Bool = false
    /// The position of the entry sent last while the playlist plays, else -1.
    @Published private(set) var playlistIndex: Int = -1
    /// The label of the entry sent last.
    @Published private(set) var playlistLabel: String = ""
    /// After the last entry: start over (true) or stop.
    @Published private(set) var playlistLoop: Bool = UserDefaults.standard.object(forKey: "tx_playlist_loop") as? Bool ?? true

    func setPlaylistLoop(_ on: Bool) {
        playlistLoop = on
        UserDefaults.standard.set(on, forKey: "tx_playlist_loop")
        // A relay playlist already running takes the new loop setting at once.
        if playlistEnabled && relayRunsLoops() {
            relayPlaylistChanged?(true, playlistLoop, relayPlaylistSteps())
        }
    }

    /// An entry's time in ms, counted from the moment it is sent: its seconds, or the effect's
    /// own length when it has none (the entry's default time when the band would not play it).
    private func playlistGapMs(_ entry: PlaylistEntry) -> Int {
        if entry.seconds > 0 { return TxEngine.clampInterval(entry.seconds * 1000) }
        let length: Int = TxEngine.effectLengthMs(entry.hex)
        if length > 0 { return TxEngine.clampInterval(length + 150) }
        return TxEngine.clampInterval(EffectPlaylist.defaultSeconds * 1000)
    }

    /// The playlist as relay steps (for the ESP32 to cycle itself). Each step's time is the entry's
    /// own time; the chip holds it that long after its burst, so each step runs about one burst
    /// longer than on the phone, which does not stop the loop from keeping its pace while asleep.
    private func relayPlaylistSteps() -> [RelayPlaylistStep] {
        store.playlist().prefix(EffectPlaylist.limit).compactMap { (entry: PlaylistEntry) -> RelayPlaylistStep? in
            let hex: String = HexUtils.canonicalHex(entry.hex)
            if hex.isEmpty { return nil }
            return RelayPlaylistStep(hex: hex, label: entry.label, stepMs: playlistGapMs(entry))
        }
    }

    @Published private(set) var replayActive: Bool = false
    @Published private(set) var replayProgress: Int = 0
    @Published private(set) var replayTotal: Int = 0
    @Published private(set) var replayLabel: String = ""

    private let store: MagicStore

    /// What a queued job is for, so a loop's unsent burst can be taken back out of the queue.
    private enum JobTag {
        case manual
        case stack
        case vibrate
        case txLoop
        case wandLoop
        case randomShow
        case playlist
        case replay
    }

    private struct RadioJob {
        let tag: JobTag
        let run: () -> Void
        /// Called when a manual send clears the job out of the queue before it ran.
        let onDropped: (() -> Void)?
    }
    private var txQueue: [RadioJob] = []
    private var txRunning = false
    /// Set by a manual send: a response stack that is running stops after the packet on air.
    private var cancelRequested = false

    // The one send that is waiting for the relay's answer.
    private var sendSerial = 0
    private var openSendSerial = 0
    private var sendWatchdog: Task<Void, Never>?
    // The send on air until its `done` has been called: its serial, its `done`, and the wait
    // after the relay's answer (the relay's lead). `cutLiveSend` ends it early.
    private var liveSendSerial = 0
    private var liveSendDone: ((String?) -> Void)?
    private var liveSendHold: Task<Void, Never>?

    private enum BurstKind {
        case starlight
        case ping
        case band
    }

    /// One repeating sender. `generation` changes whenever it is started or stopped, so work
    /// left over from an earlier run cannot keep it going; `jobPending` is true while one of
    /// its bursts is queued or on air, so it never has two at once.
    private struct LoopClock {
        var timer: Task<Void, Never>?
        var generation = 0
        var jobPending = false
    }
    private var txClock = LoopClock()
    private var starlightClock = LoopClock()
    private var randomClock = LoopClock()
    private var pendingRandomLabel = ""
    private var playlistClock = LoopClock()
    /// The position the playlist sends at its next tick.
    private var playlistNextIndex: Int = 0
    /// The time of the entry on air, and when it went to the relay.
    private var playlistGapPendingMs: Int = 0
    private var playlistSentAt: Date = Date()

    private var replaying = false
    private var replayLoading = false
    private var replayAbortLoad = false
    private var replayCancel = false
    private var replaySteps: [ReplayStep] = []
    private var replayRun = 0

    private var started = false
    private var idleTimerHeld = false
    private var idleTimerWasDisabled = false

    init(store: MagicStore) {
        self.store = store
        loadPrefs()
    }

    // MARK: - Preferences

    private func loadPrefs() {
        starlightLoopPacketId = TxEngine.longPref("starlight_loop_packet_id", fallback: -1)
        starlightIntervalMs = TxEngine.intervalPref("starlight_interval_ms")
        txLoopPacketId = TxEngine.longPref("tx_loop_packet_id", fallback: -1)
        txLoopIntervalMs = TxEngine.intervalPref("tx_loop_interval_ms")
        randomShowIntervalMs = TxEngine.intervalPref("random_show_interval_ms")
        refreshLoopLabels()
    }

    private func savePrefs() {
        let defaults = UserDefaults.standard
        defaults.set(starlightLoopEnabled, forKey: "starlight_loop_enabled")
        defaults.set(NSNumber(value: starlightLoopPacketId), forKey: "starlight_loop_packet_id")
        defaults.set(starlightIntervalMs, forKey: "starlight_interval_ms")
        defaults.set(txLoopEnabled, forKey: "tx_loop_enabled")
        defaults.set(NSNumber(value: txLoopPacketId), forKey: "tx_loop_packet_id")
        defaults.set(txLoopIntervalMs, forKey: "tx_loop_interval_ms")
        defaults.set(randomShowEnabled, forKey: "random_show_enabled")
        defaults.set(randomShowIntervalMs, forKey: "random_show_interval_ms")
    }

    private static func boolPref(_ key: String, fallback: Bool) -> Bool {
        let value: Any? = UserDefaults.standard.object(forKey: key)
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String { return text.lowercased() == "true" }
        return fallback
    }

    private static func longPref(_ key: String, fallback: Int64) -> Int64 {
        let value: Any? = UserDefaults.standard.object(forKey: key)
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String, let parsed = Int64(text) { return parsed }
        return fallback
    }

    private static func intervalPref(_ key: String) -> Int {
        let stored: Int64 = longPref(key, fallback: 3000)
        return clampInterval(Int(clamping: stored))
    }

    private static func clampInterval(_ ms: Int) -> Int {
        min(max(ms, minIntervalMs), maxIntervalMs)
    }

    // MARK: - Start

    /// Picks up the loop that was running when the app was last open, as Android does when its
    /// service starts.
    func start() {
        if started { return }
        started = true
        // The status line reads "Scanning" from launch while the scan is on, as on Android.
        if status == "Idle" && scanWanted() {
            status = "Scanning"
        }
        refreshIdleTimer()
        // A relay that runs the loops itself reports them with its status; they are not started here.
        let relayLoops: Bool = relayRunsLoops()
        let wandLoop = !relayLoops && TxEngine.boolPref("starlight_loop_enabled", fallback: false)
        let txLoop = !relayLoops && TxEngine.boolPref("tx_loop_enabled", fallback: false)
        let randomShow = TxEngine.boolPref("random_show_enabled", fallback: false)
        if !wandLoop && !txLoop && !randomShow { return }
        // Only one of them runs at a time.
        if wandLoop {
            startStarlightLoop()
        } else if txLoop {
            startTxLoop()
        } else {
            startRandomShow()
        }
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    // MARK: - Single sends

    /// One packet, ahead of anything queued. Its time on air follows the kind of packet and the
    /// timing settings. With a relay that takes the newest send (the ESP32) it does not wait for
    /// the send on air either (see `enqueueRadioWork`). `completion` (the Apple Watch) gets nil
    /// once the packet went out and its burst ended, otherwise why it did not, also when a newer
    /// manual send or stopAll drops it from the queue; called once, on the main actor.
    func transmit(hex: String, label: String, completion: ((String?) -> Void)? = nil) {
        let txHex = HexUtils.canonicalHex(hex)
        let starlight = HexUtils.isStarlightPacket(txHex)
        if starlight {
            let learned: Int? = MagicClassifier.starlightLearnColorIndex(txHex)
            let index: Int = learned ?? MagicClassifier.starlightColorIndex(txHex)
            onWandColor?(index)
        }
        if lastTransmitLabel != label { lastTransmitLabel = label }
        if !txHex.isEmpty {
            lastSentHex = txHex
            lastSentLabel = label
            lastSentAt = Date().timeIntervalSinceReferenceDate
        }

        let doneStatus: String
        if txLoopEnabled {
            doneStatus = "TX loop"
        } else if randomShowEnabled {
            doneStatus = "Random show"
        } else if playlistEnabled {
            doneStatus = "Playlist"
        } else if starlight && starlightLoopEnabled {
            doneStatus = "Wand loop"
        } else {
            doneStatus = "Scanning"
        }
        runRadioJob(
            .manual,
            status: starlight ? "Wand TX…" : "TX…",
            onCompleteStatus: keepAwakeOn() ? "Keeping band awake" : doneStatus,
            // A tap supersedes whatever is queued, so it goes out as soon as the air is free
            // (at once when the relay takes the newest send).
            preempt: true,
            // No-op without a completion, so the send behaves exactly as before.
            onDropped: {
                completion?(TxEngine.droppedStatus)
            },
            send: { [weak self] done in
                guard let self else { return }
                self.sendPacket(txHex, durationMs: nil) { (failure: String?) -> Void in
                    done(failure)
                    completion?(failure)
                }
            },
            afterComplete: { [weak self] in
                guard let self else { return }
                // The show goes back on the clock, so a manual send never silently ends it.
                if self.randomShowEnabled {
                    self.scheduleRandomShowBurst(immediate: false)
                }
                // The playlist too: its next entry follows one entry time after this send.
                if self.playlistEnabled && !self.playlistClock.jobPending {
                    self.schedulePlaylistBurst(delayMs: self.playlistGapPendingMs)
                }
            }
        )
    }

    /// Sends the last single packet again (the ON AIR bar's AGAIN). False when there is none yet.
    @discardableResult
    func resendLast() -> Bool {
        let hex: String = lastSentHex
        if hex.isEmpty { return false }
        transmit(hex: hex, label: lastSentLabel)
        return true
    }

    /// What is on air now, for the ON AIR bar (`TxQuick.onAirText`). `playlistCount` is the
    /// playlist's length (the store's).
    func onAirState(now: Double, playlistCount: Int) -> TxQuick.OnAirState {
        var s: TxQuick.OnAirState = TxQuick.OnAirState()
        // Only a single send asked for through `transmit` counts here: auto-responses, VIBRATE
        // and the loops' own bursts do not bring the bar up as a send.
        s.transmitting = isTransmitting && !lastSentHex.isEmpty && lastTransmitHex == lastSentHex
        s.sendFailed = status == TxEngine.notLinkedStatus || status == TxEngine.sendFailedStatus
        s.loopOn = txLoopEnabled
        s.loopLabel = txLoopLabel
        s.loopIntervalMs = txLoopIntervalMs
        s.loopWhenEffectEnds = loopWhenEffectEnds
        s.wandLoopOn = starlightLoopEnabled
        s.wandLoopLabel = starlightLoopLabel
        s.wandLoopIntervalMs = starlightIntervalMs
        s.showOn = randomShowEnabled
        s.showLabel = randomShowLabel
        s.playlistOn = playlistEnabled
        s.playlistIndex = playlistIndex
        s.playlistCount = playlistCount
        s.playlistLabel = playlistLabel
        s.replayOn = replayActive
        s.replayProgress = replayProgress
        s.replayTotal = replayTotal
        s.lastLabel = lastSentLabel
        s.lastAge = lastSentAt > 0 ? now - lastSentAt : -1
        return s
    }

    /// Several packets in order, as one job behind whatever is already queued. `label` is the
    /// status shown while they go out (an auto-response passes "Auto→<trigger>").
    func transmitSequence(_ hexes: [String], label: String) {
        var list: [String] = []
        for hex in hexes {
            let canonical = HexUtils.canonicalHex(hex)
            if !canonical.isEmpty { list.append(canonical) }
        }
        if list.isEmpty { return }
        // One stack waiting behind the send on air is enough. A trigger that keeps being heard
        // would otherwise queue responses faster than they can go out.
        if txQueue.contains(where: { $0.tag == .stack }) { return }
        let packets: [String] = list
        status = "\(label) (\(hexes.count))"
        runRadioJob(
            .stack,
            status: label,
            onCompleteStatus: "Scanning",
            send: { [weak self] done in
                guard let self else { return }
                self.sendSequence(packets, at: 0, firstFailure: nil, done)
            }
        )
    }

    func vibrate() {
        let hex = PacketBuilder.vibrateBand()
        runRadioJob(
            .vibrate,
            status: "Vibrate…",
            onCompleteStatus: "Scanning",
            send: { [weak self] done in
                guard let self else { return }
                self.sendPacket(hex, durationMs: nil, done)
            }
        )
    }

    private func sendSequence(
        _ list: [String],
        at index: Int,
        firstFailure: String?,
        _ done: @escaping (String?) -> Void
    ) {
        if cancelRequested || index >= list.count {
            done(firstFailure)
            return
        }
        sendPacket(list[index]) { [weak self] failure in
            guard let self else { return }
            self.sendSequence(list, at: index + 1, firstFailure: firstFailure ?? failure, done)
        }
    }

    // MARK: - TX loop

    func setTxLoop(enabled: Bool, packetId: Int64?, intervalMs: Int?) {
        if let packetId, txLoopPacketId != packetId {
            txLoopPacketId = packetId
            relayTxLabel = nil
        }
        if let intervalMs {
            let clamped = TxEngine.clampInterval(intervalMs)
            if txLoopIntervalMs != clamped { txLoopIntervalMs = clamped }
        }
        if relayRunsLoops() {
            // The relay times the bursts: hand it the packet and interval, start no timer here.
            if enabled {
                guard let hex = txLoopHex() else {
                    status = "TX loop: pick a library row"
                    savePrefs()
                    refreshLoopLabels()
                    return
                }
                stopStarlightLoop()
                stopRandomShow()
                stopPlaylist()
                if !txLoopEnabled { txLoopEnabled = true }
                relayLoopChanged?(.tx, true, hex, currentTxLoopLabel(), txLoopGapMs())
            } else {
                stopTxLoop()
            }
        } else if enabled {
            stopStarlightLoop()
            stopRandomShow()
            stopPlaylist()
            startTxLoop()
        } else {
            stopTxLoop()
        }
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    private func txLoopHex() -> String? {
        if txLoopPacketId < 0 { return nil }
        guard let packet = store.findTransmitPacket(id: txLoopPacketId) else { return nil }
        return HexUtils.canonicalHex(packet.hex)
    }

    private func currentTxLoopLabel() -> String {
        if txLoopPacketId < 0 { return relayTxLabel ?? "none" }
        return store.findTransmitPacket(id: txLoopPacketId)?.label ?? relayTxLabel ?? "unknown"
    }

    private func startTxLoop() {
        stopTxLoopSchedule()
        if !txLoopEnabled { txLoopEnabled = true }
        txClock.generation += 1
        txClock.jobPending = false
        purgeQueued(.txLoop)
        scheduleTxBurst(immediate: true)
    }

    private func stopTxLoop() {
        let wasOn: Bool = txLoopEnabled
        if txLoopEnabled { txLoopEnabled = false }
        txClock.generation += 1
        txClock.jobPending = false
        purgeQueued(.txLoop)
        stopTxLoopSchedule()
        // The show, stop-all and the other loop end the relay's loop too.
        if wasOn && relayRunsLoops() {
            relayLoopChanged?(.tx, false, nil, "", txLoopIntervalMs)
        }
    }

    private func stopTxLoopSchedule() {
        txClock.timer?.cancel()
        txClock.timer = nil
    }

    private func scheduleTxBurst(immediate: Bool) {
        stopTxLoopSchedule()
        let generation = txClock.generation
        let delayMs: Int = immediate ? 0 : txLoopGapMs()
        txClock.timer = makeTimer(delayMs: delayMs) { [weak self] in
            self?.txLoopTick(generation)
        }
    }

    private func txLoopTick(_ generation: Int) {
        if !txLoopEnabled || generation != txClock.generation { return }
        // The burst already queued or on air re-arms the loop when it ends.
        if txClock.jobPending { return }
        guard let hex = txLoopHex() else {
            status = "TX loop: pick a library row"
            stopTxLoop()
            refreshLoopLabels()
            refreshIdleTimer()
            return
        }
        txClock.jobPending = true
        runRadioJob(
            .txLoop,
            status: "TX loop…",
            onCompleteStatus: "TX loop",
            onDropped: { [weak self] in
                self?.txLoopJobEnded(generation)
            },
            send: { [weak self] done in
                guard let self else { return }
                self.sendPacket(hex, durationMs: nil, done)
            },
            afterComplete: { [weak self] in
                self?.txLoopJobEnded(generation)
            }
        )
    }

    /// A loop burst finished, or a manual send cleared it out of the queue: the next one goes
    /// out one interval from now.
    private func txLoopJobEnded(_ generation: Int) {
        if generation != txClock.generation { return }
        txClock.jobPending = false
        refreshLoopLabels()
        if txLoopEnabled {
            scheduleTxBurst(immediate: false)
        }
    }

    // MARK: - Wand loop

    func setStarlightLoop(enabled: Bool, packetId: Int64?, intervalMs: Int?) {
        // The colour the running loop sends now, before this call changes it.
        let loopHexBefore: String? = starlightLoopEnabled ? starlightLoopHex() : nil
        if let packetId, starlightLoopPacketId != packetId {
            starlightLoopPacketId = packetId
            relayWandLabel = nil
        }
        if let intervalMs {
            let clamped = TxEngine.clampInterval(intervalMs)
            if starlightIntervalMs != clamped { starlightIntervalMs = clamped }
        }
        if relayRunsLoops() {
            // The relay times the bursts: hand it the colour and interval, start no timer here.
            if enabled {
                guard let hex = starlightLoopHex() else {
                    status = "Wand: pick a learned color"
                    savePrefs()
                    refreshLoopLabels()
                    return
                }
                // A new colour for a loop that runs: the relay lets a loop burst already on air
                // finish in the old colour, but puts a send on air at once (the newest wins), so
                // the colour is also sent now, as a tap on the TX tab does while its loop runs.
                let sendNow: Bool = starlightLoopEnabled && hex != loopHexBefore && radioReady()
                stopTxLoop()
                stopRandomShow()
                stopPlaylist()
                if !starlightLoopEnabled { starlightLoopEnabled = true }
                let label: String = currentStarlightLoopLabel()
                if sendNow {
                    transmit(hex: hex, label: label)
                }
                relayLoopChanged?(.wand, true, hex, label, starlightIntervalMs)
            } else {
                stopStarlightLoop()
            }
        } else if enabled {
            stopTxLoop()
            stopRandomShow()
            stopPlaylist()
            startStarlightLoop()
        } else {
            stopStarlightLoop()
        }
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    private func starlightLoopHex() -> String? {
        if starlightLoopPacketId < 0 { return nil }
        guard let packet = store.findLearnedStarlight(id: starlightLoopPacketId) else { return nil }
        return HexUtils.canonicalHex(packet.hex)
    }

    private func currentStarlightLoopLabel() -> String {
        if starlightLoopPacketId < 0 { return relayWandLabel ?? "none" }
        return store.findLearnedStarlight(id: starlightLoopPacketId)?.label ?? relayWandLabel ?? "unknown"
    }

    private func startStarlightLoop() {
        stopStarlightLoopSchedule()
        if !starlightLoopEnabled { starlightLoopEnabled = true }
        starlightClock.generation += 1
        starlightClock.jobPending = false
        purgeQueued(.wandLoop)
        scheduleStarlightBurst(immediate: true)
    }

    private func stopStarlightLoop() {
        let wasOn: Bool = starlightLoopEnabled
        if starlightLoopEnabled { starlightLoopEnabled = false }
        starlightClock.generation += 1
        starlightClock.jobPending = false
        purgeQueued(.wandLoop)
        stopStarlightLoopSchedule()
        if wasOn && relayRunsLoops() {
            relayLoopChanged?(.wand, false, nil, "", starlightIntervalMs)
        }
    }

    private func stopStarlightLoopSchedule() {
        starlightClock.timer?.cancel()
        starlightClock.timer = nil
    }

    private func scheduleStarlightBurst(immediate: Bool) {
        stopStarlightLoopSchedule()
        let generation = starlightClock.generation
        let delayMs: Int = immediate ? 0 : starlightIntervalMs
        starlightClock.timer = makeTimer(delayMs: delayMs) { [weak self] in
            self?.starlightLoopTick(generation)
        }
    }

    private func starlightLoopTick(_ generation: Int) {
        if !starlightLoopEnabled || generation != starlightClock.generation { return }
        if starlightClock.jobPending { return }
        guard let hex = starlightLoopHex() else {
            status = "Wand: pick a learned color"
            stopStarlightLoop()
            refreshLoopLabels()
            refreshIdleTimer()
            return
        }
        starlightClock.jobPending = true
        runRadioJob(
            .wandLoop,
            status: "Wand loop…",
            onCompleteStatus: "Wand loop",
            onDropped: { [weak self] in
                self?.starlightLoopJobEnded(generation)
            },
            send: { [weak self] done in
                guard let self else { return }
                self.sendPacket(hex, durationMs: nil, done)
            },
            afterComplete: { [weak self] in
                self?.starlightLoopJobEnded(generation)
            }
        )
    }

    private func starlightLoopJobEnded(_ generation: Int) {
        if generation != starlightClock.generation { return }
        starlightClock.jobPending = false
        refreshLoopLabels()
        if starlightLoopEnabled {
            scheduleStarlightBurst(immediate: false)
        }
    }

    private func refreshLoopLabels() {
        let txLabel = currentTxLoopLabel()
        if txLoopLabel != txLabel { txLoopLabel = txLabel }
        let wandLabel = currentStarlightLoopLabel()
        if starlightLoopLabel != wandLabel { starlightLoopLabel = wandLabel }
    }

    // MARK: - Loops run by the relay

    /// The relay's own report of its loops (ESP32 status): the switches, packets and intervals
    /// follow it, so they are right after a relaunch or a change made from another phone. Sends
    /// nothing.
    func adoptRelayLoops(
        txOn: Bool, txHex: String?, txLabel: String, txIntervalMs: Int,
        wandOn: Bool, wandHex: String?, wandLabel: String, wandIntervalMs: Int
    ) {
        guard relayRunsLoops() else { return }
        let before: String = relayLoopStateKey()
        if txOn {
            let clamped: Int = TxEngine.clampInterval(txIntervalMs)
            if txLoopIntervalMs != clamped { txLoopIntervalMs = clamped }
            if let txHex, !txHex.isEmpty {
                adoptRelayTxPacket(HexUtils.canonicalHex(txHex), label: txLabel)
            }
        }
        if txLoopEnabled != txOn { txLoopEnabled = txOn }
        if wandOn {
            let clamped: Int = TxEngine.clampInterval(wandIntervalMs)
            if starlightIntervalMs != clamped { starlightIntervalMs = clamped }
            if let wandHex, !wandHex.isEmpty {
                adoptRelayWandPacket(HexUtils.canonicalHex(wandHex), label: wandLabel)
            }
        }
        if starlightLoopEnabled != wandOn { starlightLoopEnabled = wandOn }
        // Every status poll reports the same state; only a change is saved.
        if relayLoopStateKey() == before { return }
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    /// Everything adoptRelayLoops can change, to tell whether it changed anything.
    private func relayLoopStateKey() -> String {
        let tx: String = "\(txLoopEnabled)|\(txLoopPacketId)|\(txLoopIntervalMs)|\(relayTxLabel ?? "")"
        let wand: String = "\(starlightLoopEnabled)|\(starlightLoopPacketId)|\(starlightIntervalMs)|\(relayWandLabel ?? "")"
        return tx + "#" + wand
    }

    /// The library row with the relay's loop packet, or none (id -1) with the relay's label.
    private func adoptRelayTxPacket(_ canonical: String, label: String) {
        if txLoopHex() == canonical {
            relayTxLabel = nil
            return
        }
        let match: MagicPacket? = store.allTransmitPackets().first(where: { (packet: MagicPacket) -> Bool in
            HexUtils.canonicalHex(packet.hex) == canonical
        })
        if let match {
            if txLoopPacketId != match.id { txLoopPacketId = match.id }
            relayTxLabel = nil
        } else {
            if txLoopPacketId != -1 { txLoopPacketId = -1 }
            relayTxLabel = label.isEmpty ? "ESP32 loop" : label
        }
    }

    /// The learned (or New Wand) colour with the relay's loop packet, or none with its label.
    private func adoptRelayWandPacket(_ canonical: String, label: String) {
        if starlightLoopHex() == canonical {
            relayWandLabel = nil
            return
        }
        let colours: [MagicPacket] = store.learnedStarlightPackets() + store.newWandPackets()
        let match: MagicPacket? = colours.first(where: { (packet: MagicPacket) -> Bool in
            HexUtils.canonicalHex(packet.hex) == canonical
        })
        if let match {
            if starlightLoopPacketId != match.id { starlightLoopPacketId = match.id }
            relayWandLabel = nil
        } else {
            if starlightLoopPacketId != -1 { starlightLoopPacketId = -1 }
            relayWandLabel = label.isEmpty ? "ESP32 loop" : label
        }
    }

    /// The relay's own report of its playlist (ESP32 status): reflects the switch, the step playing
    /// and the loop flag so the UI is right after a relaunch or a change from another phone. The
    /// chip holds the authoritative step list (this iPhone pushed it), so none is rebuilt here.
    func adoptRelayPlaylist(on: Bool, index: Int, label: String, loop: Bool) {
        guard relayRunsLoops() else { return }
        var changed: Bool = false
        if playlistEnabled != on { playlistEnabled = on; changed = true }
        if on {
            if index >= 0 && playlistIndex != index { playlistIndex = index; changed = true }
            if !label.isEmpty && playlistLabel != label { playlistLabel = label; changed = true }
            if playlistLoop != loop {
                playlistLoop = loop
                UserDefaults.standard.set(loop, forKey: "tx_playlist_loop")
                changed = true
            }
        } else if playlistIndex != -1 {
            playlistIndex = -1
            changed = true
        }
        if !changed { return }
        refreshLoopLabels()
        refreshIdleTimer()
    }

    /// The selected relay now runs the loops (switched to the ESP32): a loop running on this
    /// iPhone stops its own timer and is handed over, or switches off when it has no packet.
    func handOverLoopsToRelay() {
        if txLoopEnabled {
            txClock.generation += 1
            txClock.jobPending = false
            purgeQueued(.txLoop)
            stopTxLoopSchedule()
            if let hex = txLoopHex() {
                relayLoopChanged?(.tx, true, hex, currentTxLoopLabel(), txLoopGapMs())
            } else {
                txLoopEnabled = false
            }
        }
        if starlightLoopEnabled {
            starlightClock.generation += 1
            starlightClock.jobPending = false
            purgeQueued(.wandLoop)
            stopStarlightLoopSchedule()
            if let hex = starlightLoopHex() {
                relayLoopChanged?(.wand, true, hex, currentStarlightLoopLabel(), starlightIntervalMs)
            } else {
                starlightLoopEnabled = false
            }
        }
        if playlistEnabled {
            stopPlaylistSchedule()
            playlistClock.generation += 1
            playlistClock.jobPending = false
            purgeQueued(.playlist)
            let steps: [RelayPlaylistStep] = relayPlaylistSteps()
            if steps.isEmpty {
                playlistEnabled = false
            } else {
                if playlistIndex != 0 { playlistIndex = 0 }
                if playlistLabel != steps[0].label { playlistLabel = steps[0].label }
                relayPlaylistChanged?(true, playlistLoop, steps)
            }
        }
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    /// The selected relay no longer runs the loops (switched away from the ESP32): the switches
    /// go off here. Sends nothing; the ESP32 keeps whatever it runs until it is told or powered off.
    func clearRelayLoops() {
        if txLoopEnabled { txLoopEnabled = false }
        if starlightLoopEnabled { starlightLoopEnabled = false }
        if playlistEnabled { playlistEnabled = false }
        if playlistIndex != -1 { playlistIndex = -1 }
        relayTxLabel = nil
        relayWandLabel = nil
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    /// The relay that transmits now no longer runs the loops (the router moved from the ESP32 to
    /// another relay): a loop that is on keeps running, timed by this iPhone from here on. Call
    /// it once `relayRunsLoops` is false. Only one loop runs at a time (the wand loop wins); a
    /// loop whose packet this iPhone does not have stops on its first burst, with a status.
    func takeLoopsFromRelay() {
        if starlightLoopEnabled {
            if txLoopEnabled { txLoopEnabled = false }
            startStarlightLoop()
        } else if txLoopEnabled {
            startTxLoop()
        } else if playlistEnabled {
            // The playlist was cycling on the relay: this iPhone times it from here on.
            startPlaylist(at: max(0, playlistIndex))
        }
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    // MARK: - Random light show

    func setRandomShow(enabled: Bool, intervalMs: Int?) {
        if let intervalMs {
            let clamped = TxEngine.clampInterval(intervalMs)
            if randomShowIntervalMs != clamped { randomShowIntervalMs = clamped }
        }
        if enabled {
            stopStarlightLoop()
            stopTxLoop()
            stopPlaylist()
            startRandomShow()
        } else {
            stopRandomShow()
        }
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    private func startRandomShow() {
        stopRandomShowSchedule()
        if !randomShowEnabled { randomShowEnabled = true }
        randomClock.generation += 1
        randomClock.jobPending = false
        purgeQueued(.randomShow)
        scheduleRandomShowBurst(immediate: true)
    }

    private func stopRandomShow() {
        if randomShowEnabled { randomShowEnabled = false }
        randomClock.generation += 1
        randomClock.jobPending = false
        purgeQueued(.randomShow)
        stopRandomShowSchedule()
    }

    private func stopRandomShowSchedule() {
        randomClock.timer?.cancel()
        randomClock.timer = nil
    }

    /// A fresh surprise packet every burst, until stopped.
    private func scheduleRandomShowBurst(immediate: Bool) {
        stopRandomShowSchedule()
        let generation = randomClock.generation
        let delayMs: Int = immediate ? 0 : showGapMs()
        randomClock.timer = makeTimer(delayMs: delayMs) { [weak self] in
            self?.randomShowTick(generation)
        }
    }

    /// SKIP: a newly generated effect goes out now. While the show runs, its clock starts again
    /// from this effect (the one queued or waiting is dropped); while it is stopped, one effect
    /// is made, kept in the history and sent once, and the show stays stopped.
    func skipShow() {
        if randomShowEnabled {
            startRandomShow()
            refreshIdleTimer()
            return
        }
        let made: (label: String, hex: String) = nextShowStep()
        transmit(hex: made.hex, label: made.label)
    }

    /// Makes the show's next effect, keeps it in the history and publishes it as the current one.
    private func nextShowStep() -> (label: String, hex: String) {
        // Mostly newly generated effects (BandShowGenerator); now and then one of the classic steps.
        // The classic steps know nothing of TUNE THE SHOW: they only join in when nothing is ruled out.
        let step: (label: String, hex: String) = (Int.random(in: 0..<5) == 0 && BandShowOptions.load().isEverything)
            ? LabPacketBuilder.buildRandomShowStep() : BandShowGenerator.next()
        let label: String = step.label
        var hex: String = step.hex
        if !showBuzzEnabled, BandComposer.buzz(hex) != 0, let quiet = BandComposer.settingBuzz(hex, 0) { hex = quiet }
        lastShowHex = hex
        showHistory = ShowHistoryLog.adding(showHistory, label: label, hex: hex, at: Date().timeIntervalSince1970)
        ShowHistoryLog.save(showHistory)
        if randomShowLabel != label { randomShowLabel = label }
        if randomShowHex != hex { randomShowHex = hex }
        return (label: label, hex: hex)
    }

    private func randomShowTick(_ generation: Int) {
        if !randomShowEnabled || generation != randomClock.generation { return }
        if randomClock.jobPending { return }
        let made: (label: String, hex: String) = nextShowStep()
        let label: String = made.label
        let hex: String = made.hex
        pendingRandomLabel = label
        randomClock.jobPending = true
        runRadioJob(
            .randomShow,
            status: "\(label)…",
            onCompleteStatus: "Random show",
            onDropped: { [weak self] in
                self?.randomShowJobEnded(generation)
            },
            send: { [weak self] done in
                guard let self else { return }
                self.sendPacket(hex, durationMs: nil, done)
            },
            afterComplete: { [weak self] in
                self?.randomShowJobEnded(generation)
            }
        )
    }

    private func randomShowJobEnded(_ generation: Int) {
        if generation != randomClock.generation { return }
        randomClock.jobPending = false
        if randomShowLabel != pendingRandomLabel { randomShowLabel = pendingRandomLabel }
        if randomShowEnabled {
            scheduleRandomShowBurst(immediate: false)
        }
    }

    // MARK: - Show playlist

    /// Starts the playlist (from `startAt`, else from its first entry) or stops it. Like the
    /// random show it is timed on this iPhone whatever the relay, and only one of the TX loop,
    /// the wand loop, the random show and the playlist runs at a time.
    func setPlaylist(enabled: Bool, startAt: Int? = nil) {
        if enabled {
            if store.playlist().isEmpty {
                status = "Playlist is empty"
                stopPlaylist()
            } else if relayRunsLoops() {
                // The relay cycles the playlist itself; start no timer here. The chip always begins
                // at the first step, so startAt is not honoured on the relay.
                stopStarlightLoop()
                stopTxLoop()
                stopRandomShow()
                startRelayPlaylist()
            } else {
                stopStarlightLoop()
                stopTxLoop()
                stopRandomShow()
                startPlaylist(at: startAt ?? 0)
            }
        } else {
            stopPlaylist()
        }
        savePrefs()
        refreshLoopLabels()
        refreshIdleTimer()
    }

    /// Hands the whole playlist to the relay and shows the first step; the ESP32 does the timing.
    private func startRelayPlaylist() {
        stopPlaylistSchedule()  // no phone timer runs the relay playlist
        let steps: [RelayPlaylistStep] = relayPlaylistSteps()
        if steps.isEmpty {
            status = "Playlist is empty"
            stopPlaylist()
            return
        }
        if !playlistEnabled { playlistEnabled = true }
        if playlistIndex != 0 { playlistIndex = 0 }
        if playlistLabel != steps[0].label { playlistLabel = steps[0].label }
        playlistClock.generation += 1
        playlistClock.jobPending = false
        purgeQueued(.playlist)
        relayPlaylistChanged?(true, playlistLoop, steps)
    }

    private func startPlaylist(at index: Int) {
        stopPlaylistSchedule()
        if !playlistEnabled { playlistEnabled = true }
        playlistNextIndex = max(0, index)
        playlistGapPendingMs = 0
        playlistClock.generation += 1
        playlistClock.jobPending = false
        purgeQueued(.playlist)
        schedulePlaylistBurst(delayMs: 0)
    }

    private func stopPlaylist() {
        let wasOn: Bool = playlistEnabled
        if playlistEnabled { playlistEnabled = false }
        if playlistIndex != -1 { playlistIndex = -1 }
        playlistClock.generation += 1
        playlistClock.jobPending = false
        purgeQueued(.playlist)
        stopPlaylistSchedule()
        // The show, stop-all and the loops end the relay's playlist too.
        if wasOn && relayRunsLoops() {
            relayPlaylistChanged?(false, playlistLoop, [])
        }
    }

    private func stopPlaylistSchedule() {
        playlistClock.timer?.cancel()
        playlistClock.timer = nil
    }

    private func schedulePlaylistBurst(delayMs: Int) {
        stopPlaylistSchedule()
        let generation = playlistClock.generation
        playlistClock.timer = makeTimer(delayMs: delayMs) { [weak self] in
            self?.playlistTick(generation)
        }
    }

    private func playlistTick(_ generation: Int) {
        if !playlistEnabled || generation != playlistClock.generation { return }
        if playlistClock.jobPending { return }
        // Read again every time, so entries added, moved or removed while it plays count.
        let list: [PlaylistEntry] = store.playlist()
        var index: Int = playlistNextIndex
        if index >= list.count {
            // Past the last entry: round again, or done.
            if list.isEmpty || !playlistLoop {
                status = list.isEmpty ? "Playlist is empty" : "Playlist finished"
                stopPlaylist()
                refreshIdleTimer()
                return
            }
            index = 0
        }
        let entry: PlaylistEntry = list[index]
        let hex: String = entry.hex
        let label: String = entry.label
        playlistNextIndex = index + 1
        if playlistIndex != index { playlistIndex = index }
        if playlistLabel != label { playlistLabel = label }
        playlistGapPendingMs = playlistGapMs(entry)
        playlistSentAt = Date()
        playlistClock.jobPending = true
        runRadioJob(
            .playlist,
            status: "Playlist \(index + 1)/\(list.count): \(label)…",
            onCompleteStatus: "Playlist",
            onDropped: { [weak self] in
                // Never sent (a manual send cleared the queue): it is this entry's turn again.
                guard let self, generation == self.playlistClock.generation else { return }
                self.playlistNextIndex = index
                self.playlistJobEnded(generation)
            },
            send: { [weak self] done in
                guard let self else { return }
                // The entry's time counts from here, when it goes to the relay.
                self.playlistSentAt = Date()
                self.sendPacket(hex, durationMs: nil, done)
            },
            afterComplete: { [weak self] in
                self?.playlistJobEnded(generation)
            }
        )
    }

    /// An entry's burst finished, or a manual send cleared it out of the queue: the next entry
    /// goes out when this one's time, counted from its send, is up.
    private func playlistJobEnded(_ generation: Int) {
        if generation != playlistClock.generation { return }
        playlistClock.jobPending = false
        if playlistEnabled {
            let elapsed: Double = Date().timeIntervalSince(playlistSentAt) * 1000.0
            let elapsedMs: Int = elapsed.isFinite && elapsed > 0 ? Int(min(elapsed, 3_600_000.0)) : 0
            schedulePlaylistBurst(delayMs: max(0, playlistGapPendingMs - elapsedMs))
        }
    }

    // MARK: - Replay

    /// Sends a capture log again: each packet stays on air for the recorded gap to the next
    /// one. Only rows that pass the filters are sent (an empty filter passes everything).
    func startReplay(path: String, categories: Set<String>, address: String, bandOnly: Bool) {
        if replaying || replayLoading { return }
        replayLoading = true
        replayAbortLoad = false
        Task { @MainActor [weak self] in
            let plan: ReplayPlan = await Task.detached(priority: .userInitiated) { () -> ReplayPlan in
                SessionLogFiles.flushPendingRows()
                let packets: [LoggedPacket] = SessionLogFiles.readLog(path: path)
                return makeReplayPlan(
                    packets: packets,
                    categories: categories,
                    address: address,
                    bandOnly: bandOnly
                )
            }.value
            guard let self else { return }
            self.replayLoading = false
            self.beginReplay(plan, path: path)
        }
    }

    /// The replay ends once the packet on air has finished.
    func stopReplay() {
        if replayLoading { replayAbortLoad = true }
        if replaying { replayCancel = true }
    }

    private func beginReplay(_ plan: ReplayPlan, path: String) {
        if replayAbortLoad {
            replayAbortLoad = false
            return
        }
        switch plan {
        case .noMatchingPackets:
            status = "Replay: no matching packets"
        case .nothingToSend:
            status = "Replay: nothing to send"
        case .steps(let steps):
            var name = path
            if let slash = path.lastIndex(of: "/") {
                name = String(path[path.index(after: slash)...])
            }
            replaying = true
            replayCancel = false
            replaySteps = steps
            replayRun += 1
            replayActive = true
            replayTotal = steps.count
            replayProgress = 0
            replayLabel = name
            status = "Replaying"
            refreshIdleTimer()
            runReplayStep(0)
        }
    }

    private func runReplayStep(_ startIndex: Int) {
        // A packet too long to advertise is passed over, as the advertiser does.
        var cursor = startIndex
        while cursor < replaySteps.count,
              HexUtils.legacyAdvertiseRejectReason(replaySteps[cursor].hex) != nil {
            cursor += 1
        }
        let index = cursor
        if replayCancel || index >= replaySteps.count {
            finishReplay(failure: nil)
            return
        }
        if replayProgress != index + 1 { replayProgress = index + 1 }
        let step = replaySteps[index]
        let run = replayRun
        enqueueRadioWork(
            .replay,
            preempt: false,
            onDropped: { [weak self] in
                // A manual send cleared the queue: this step goes back in behind it.
                guard let self, self.replaying, self.replayRun == run else { return }
                self.runReplayStep(index)
            },
            { [weak self] in
                guard let self else { return }
                if !self.replaying || self.replayRun != run {
                    self.finishRadioWork()
                    return
                }
                if self.replayCancel {
                    self.finishReplay(failure: nil)
                    self.finishRadioWork()
                    return
                }
                if self.status != "Replaying" { self.status = "Replaying" }
                self.sendPacket(step.hex, durationMs: step.durationMs, raw: true) { [weak self] failure in
                    guard let self else { return }
                    if self.replaying && self.replayRun == run {
                        if let failure, failure == TxEngine.notLinkedStatus {
                            // No relay linked: the rest would fail the same way.
                            self.finishReplay(failure: failure)
                        } else {
                            // A failed burst is passed over, as the advertiser does.
                            self.runReplayStep(index + 1)
                        }
                    }
                    self.finishRadioWork()
                }
            }
        )
    }

    private func finishReplay(failure: String?) {
        if !replaying { return }
        replaying = false
        replayCancel = false
        replaySteps = []
        replayActive = false
        if let failure {
            status = failure
        } else {
            status = scanWanted() ? "Scanning" : "Idle"
        }
        refreshIdleTimer()
    }

    // MARK: - Stop

    /// Stops the loops, the show and the replay and empties the queue. A packet already handed
    /// to the relay still finishes its burst.
    func stopAll() {
        stopTxLoop()
        stopStarlightLoop()
        stopRandomShow()
        stopPlaylist()
        savePrefs()
        if replayLoading { replayAbortLoad = true }
        if replaying { replayCancel = true }
        cancelRequested = true
        let dropped = txQueue
        txQueue.removeAll()
        for job in dropped {
            job.onDropped?()
        }
        refreshIdleTimer()
        if !txRunning {
            status = scanWanted() ? "Scanning" : "Idle"
        }
    }

    // MARK: - Radio queue

    /// Sends are serialised: the one in progress finishes before the next starts. A manual
    /// send (`preempt`) drops the queued backlog and goes next. With a relay that takes the
    /// newest send (the ESP32 replaces what it has on air at once), it does not wait for the
    /// job in progress either: that job's packet on air is ended now, so the job finishes (a
    /// stack stops after it) and the manual send is handed to the relay on this same turn.
    private func enqueueRadioWork(
        _ tag: JobTag,
        preempt: Bool,
        onDropped: (() -> Void)?,
        _ work: @escaping () -> Void
    ) {
        var dropped: [RadioJob] = []
        if preempt {
            dropped = txQueue
            txQueue.removeAll()
            cancelRequested = true
        }
        txQueue.append(RadioJob(tag: tag, run: work, onDropped: onDropped))
        // Told only now, so anything a dropped job puts back lands behind the new work.
        for job in dropped {
            job.onDropped?()
        }
        // After the new work is queued, so whatever the cut job puts back lands behind it too.
        if preempt && txRunning && relayTakesNewestSend() {
            cutLiveSend()
        }
        drainRadioQueue()
    }

    private func drainRadioQueue() {
        if txRunning || txQueue.isEmpty { return }
        txRunning = true
        cancelRequested = false
        if !isTransmitting { isTransmitting = true }
        let job = txQueue.removeFirst()
        job.run()
    }

    private func finishRadioWork() {
        txRunning = false
        drainRadioQueue()
        if !txRunning && isTransmitting { isTransmitting = false }
    }

    /// Takes a loop's unsent burst back out of the queue when the loop is stopped or restarted.
    private func purgeQueued(_ tag: JobTag) {
        txQueue.removeAll { $0.tag == tag }
    }

    /// Queues one radio job: `send` puts it on air and reports nil when it went out, or why it
    /// did not.
    private func runRadioJob(
        _ tag: JobTag,
        status startStatus: String,
        onCompleteStatus: String,
        preempt: Bool = false,
        onDropped: (() -> Void)? = nil,
        send: @escaping (_ onDone: @escaping (String?) -> Void) -> Void,
        afterComplete: (() -> Void)? = nil
    ) {
        enqueueRadioWork(tag, preempt: preempt, onDropped: onDropped) { [weak self] in
            guard let self else { return }
            self.status = startStatus
            send { [weak self] failure in
                guard let self else { return }
                self.status = failure ?? onCompleteStatus
                afterComplete?()
                self.finishRadioWork()
            }
        }
    }

    // MARK: - One packet

    private func burstKind(_ canonical: String) -> BurstKind {
        if HexUtils.isStarlightPacket(canonical) { return .starlight }
        if canonical == PacketBuilder.wakeupPing { return .ping }
        if let classified = MagicClassifier.classify(canonical), classified.typeInfo == "ping" {
            return .ping
        }
        return .band
    }

    /// Time on air: a wand colour gets the Starlight burst, a ping sent alone its fixed burst,
    /// every band command the command burst.
    private func burstMs(_ kind: BurstKind) -> Int {
        switch kind {
        case .starlight:
            return store.getStarlightBurstMs()
        case .ping:
            return TransmitTiming.pingBurstMs
        case .band:
            return store.getCommandBurstMs()
        }
    }

    /// How long the relay is still busy with a packet after the burst time it was given: the
    /// short settle it takes before every burst and, ahead of a band command, its own wake ping.
    private func relayLeadMs(_ kind: BurstKind) -> Int {
        let settleMs = Int(TransmitTiming.radioSettleMs)
        switch kind {
        case .band:
            return store.getWakeupPreambleMs() + settleMs
        case .starlight, .ping:
            return settleMs
        }
    }

    /// Hands one packet to the relay and waits for its burst to end. `done` arrives on a later
    /// turn of the main actor: nil when the packet went out, otherwise why it did not. The one
    /// exception is a manual send to a relay that takes the newest send (`cutLiveSend`), which
    /// calls it with nil at once. `fixedMs` puts the packet on air for exactly that long (replay);
    /// without it the time follows the kind of packet.
    private func sendPacket(_ hex: String, durationMs fixedMs: Int? = nil, raw: Bool = false, _ done: @escaping (String?) -> Void) {
        let canonical = HexUtils.canonicalHex(hex)
        // Settings → WAKE ALL BANDS / STRIP CC03 (PacketFilters): what actually goes on air. The
        // original `canonical` is kept for classification and dedup so a widened wake still reads
        // as a ping.
        // A replayed log step (`raw`) goes out as recorded: no repeat-guard rotation.
        let txHex = raw ? PacketFilters.forTransmit(canonical) : PacketFilters.forSending(canonical)
        if let reason = HexUtils.legacyAdvertiseRejectReason(txHex) {
            finishSend(done, failure: reason, afterMs: 0)
            return
        }
        if !radioReady() {
            finishSend(done, failure: TxEngine.notLinkedStatus, afterMs: 0)
            return
        }
        let kind = burstKind(canonical)
        let durationMs: Int = fixedMs ?? burstMs(kind)
        let holdMs: Int = fixedMs == nil ? relayLeadMs(kind) : 0
        if lastTransmitHex != canonical { lastTransmitHex = canonical }

        sendSerial += 1
        let serial = sendSerial
        openSendSerial = serial
        liveSendHold?.cancel()
        liveSendHold = nil
        liveSendSerial = serial
        liveSendDone = done
        sendWatchdog?.cancel()
        let watchdogNs = UInt64(max(durationMs, 0) + TxEngine.sendWatchdogMs) * 1_000_000
        sendWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: watchdogNs)
            if Task.isCancelled { return }
            guard let self, self.openSendSerial == serial else { return }
            self.openSendSerial = 0
            self.endLiveSend(serial, failure: TxEngine.sendFailedStatus)
        }
        let sender: (String, Int, @escaping (Bool) -> Void) -> Void
        if raw, let burst = radioBurst {
            sender = burst
        } else {
            sender = radioSend
        }
        sender(txHex, durationMs) { [weak self] sent in
            guard let self, self.openSendSerial == serial else { return }
            self.openSendSerial = 0
            self.sendWatchdog?.cancel()
            self.sendWatchdog = nil
            if sent {
                self.holdLiveSend(serial, failure: nil, afterMs: holdMs)
            } else {
                self.holdLiveSend(serial, failure: TxEngine.sendFailedStatus, afterMs: 0)
            }
        }
    }

    /// The relay answered the live send: its `done` follows after `afterMs` (the relay's lead),
    /// on a later turn of the main actor.
    private func holdLiveSend(_ serial: Int, failure: String?, afterMs: Int) {
        guard liveSendSerial == serial else { return }
        let waitNs = UInt64(max(afterMs, 0)) * 1_000_000
        liveSendHold?.cancel()
        liveSendHold = Task { @MainActor [weak self] in
            if waitNs > 0 {
                try? await Task.sleep(nanoseconds: waitNs)
            }
            if Task.isCancelled { return }
            self?.endLiveSend(serial, failure: failure)
        }
    }

    /// Calls the live send's `done`, once.
    private func endLiveSend(_ serial: Int, failure: String?) {
        guard liveSendSerial == serial, let done = liveSendDone else { return }
        liveSendSerial = 0
        liveSendDone = nil
        liveSendHold = nil
        done(failure)
    }

    /// Ends the live send now, as if its burst were over: the relay is about to replace it with
    /// a newer send. Its late answer, watchdog and hold are dropped. Nothing when no send is live.
    private func cutLiveSend() {
        let serial: Int = liveSendSerial
        if serial == 0 { return }
        openSendSerial = 0
        sendWatchdog?.cancel()
        sendWatchdog = nil
        liveSendHold?.cancel()
        endLiveSend(serial, failure: nil)
    }

    private func finishSend(_ done: @escaping (String?) -> Void, failure: String?, afterMs: Int) {
        let waitNs = UInt64(max(afterMs, 0)) * 1_000_000
        Task { @MainActor in
            if waitNs > 0 {
                try? await Task.sleep(nanoseconds: waitNs)
            }
            done(failure)
        }
    }

    // MARK: - Timers and screen lock

    private func makeTimer(delayMs: Int, _ fire: @escaping () -> Void) -> Task<Void, Never> {
        let waitNs = UInt64(max(delayMs, 0)) * 1_000_000
        return Task { @MainActor in
            if waitNs > 0 {
                try? await Task.sleep(nanoseconds: waitNs)
            }
            if Task.isCancelled { return }
            fire()
        }
    }

    /// The loops, the show and a replay are timers in this app, and the scan only hears adverts
    /// in the foreground, so the screen is kept from locking while scanning or while one of them
    /// runs, and the earlier setting is put back afterwards. Loops the relay runs itself need no
    /// screen. Call again when the scan switch changes.
    func refreshIdleTimer() {
        let phoneLoops: Bool = !relayRunsLoops() && (txLoopEnabled || starlightLoopEnabled)
        let wanted = phoneLoops || randomShowEnabled || playlistEnabled || replayActive || scanWanted() || screenHoldWanted()
        if wanted == idleTimerHeld { return }
        idleTimerHeld = wanted
        if wanted {
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        } else {
            UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        }
    }
}
