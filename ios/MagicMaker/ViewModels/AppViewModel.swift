import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppViewModel: ObservableObject {
    @Published var statusMessage = "Ready"
    @Published var relayStatus = "Not connected"
    @Published var relayBackend = RelayBackend.load()
    /// The Android phone the iPhone may link to, by Bluetooth name ("" = any phone).
    @Published var myAndroidPhone: String = MyAndroidPhone.name
    @Published var androidRelayIP = RelaySettings.androidRelayIP
    @Published private(set) var isCatalogSyncInFlight = false
    @Published private(set) var catalogSyncDiagnostic = ""
    @Published var androidRemote: AndroidRemoteStatus?
    @Published private(set) var wandDisplayColorIndex = 0x1B
    @Published var androidLivePackets: [AndroidRemotePacket] = []
    @Published var androidCatalog: AndroidRemoteCatalog?
    @Published var androidLabHex = ""
    /// Goes up when a packet is sent to the Lab from another screen, so the Lab reloads it.
    @Published var labLoadTick = 0
    /// A tab another screen asked the root view to show (`labTabId`); the root view clears it.
    @Published var requestedTab: String?
    static let labTabId = "lab"
    private var lastCatalogRevision = -1

    /// The iPhone's own library, preferences and capture logs.
    let store: MagicStore
    let location: LocationTracker
    /// The scan pipeline: live feed, learning, logging and auto-responses.
    let scan: ScanEngine
    /// Everything that sends, through the linked relay.
    let tx: TxEngine
    /// Firmware updates for the linked ESP32 over Bluetooth (SETTINGS → BOARD FIRMWARE).
    let firmware: FirmwareUpdater
    /// Every firmware-update change is announced as this model's, so both themes' SETTINGS follow.
    private var firmwareChanges: AnyCancellable?

    private lazy var ble: BleCoordinator = {
        let coordinator = BleCoordinator()
        coordinator.store = store
        coordinator.onPacket = { [weak self] hex, rssi, address in
            Task { @MainActor in self?.handlePacket(hex: hex, rssi: rssi, address: address) }
        }
        coordinator.onBluetoothState = { [weak self] state in
            Task { @MainActor in self?.scan.noteBluetoothStatus(state) }
        }
        coordinator.onStatus = { [weak self] msg in
            Task { @MainActor in
                self?.statusMessage = msg
                self?.refreshRelayStatus()
            }
        }
        coordinator.onAutoResponse = { [weak self] label, _ in
            Task { @MainActor in self?.statusMessage = "Auto-response → \(label)" }
        }
        coordinator.onRelayLinkReady = { [weak self] kind in
            Task { @MainActor in self?.relayLinkReady(kind) }
        }
        coordinator.onRelayLinkDown = { [weak self] kind in
            Task { @MainActor in self?.relayLinkDown(kind) }
        }
        coordinator.onCatalogReceived = { [weak self] json in
            Task { @MainActor in
                self?.applyAndroidCatalog(json)
            }
        }
        return coordinator
    }()
    private let remote = AndroidRemoteClient.shared
    private var catalogFetchInFlight = false
    private var catalogFetchTimeout: DispatchWorkItem?
    private var catalogSyncCooldownUntil = Date.distantPast
    /// When the last catalog sync finished; revision-driven re-syncs wait a minute after it.
    private var lastCatalogSyncAt = Date.distantPast
    /// Tags each catalog sync, so a late result of one that timed out changes nothing.
    private var catalogSyncToken = 0
    /// The iPhone's TX settings were given to the Android relay on this link.
    private var relaySettingsPushed = false
    /// The relay refused raw_burst on this link (an older build), so replay steps use plain sends.
    private var relayLacksRawBurst = false
    private var keepAwakeChangedAt = Date.distantPast
    /// The ping the relay streams while keep-awake is on.
    private var keepAwakeHex: String = PacketBuilder.wakeupPing
    private var lastRelayWandColorIndex: Int?
    /// The linked ESP32's STATUS is a bare {"ok":true}: firmware before 1.2, no chip-side loops.
    @Published private(set) var esp32FirmwareOutdated = false
    private var esp32StatusMisses = 0
    private var esp32SettingsPushed = false
    /// Keep-awake and loop changes made while the ESP32 was not linked; sent in order when it links.
    private var pendingEsp32Commands: [(action: String, params: [String: Any])] = []
    /// A playlist change made while the ESP32 was not linked; the newest wins and is pushed on link
    /// (it is one begin plus a step per entry, so it is held whole rather than in pendingEsp32Commands).
    private var pendingEsp32Playlist: (enabled: Bool, loop: Bool, steps: [TxEngine.RelayPlaylistStep])? = nil
    /// The ESP32 took POWER OFF from this iPhone (SETTINGS → BOARD POWER); cleared on the next link.
    @Published private(set) var esp32PoweredOff = false
    /// RADIO SLEEP as this link last reported it (noteEsp32RadioSleep): 1 = on, 0 = turned off from
    /// an app, 2 = turned off by the board; nil until a STATUS has said. Kept through a STATUS that
    /// left its diagnostics out; cleared on the next link, like esp32PoweredOff.
    @Published private(set) var esp32RadioSleep: Int?
    /// Modem sleep runs on the board now (`btSleep`, as last seen with the setting). It changes
    /// only when the board boots, so it says whether a RADIO SLEEP change restarts the board.
    private var esp32RadioSleepActive = false
    /// The board answered set_radio_sleep with "unsupported" on this link: RADIO SLEEP stays hidden.
    private var esp32RadioSleepUnsupported = false
    /// The board took a RADIO SLEEP change and restarts to apply it. Until it links again (or 15 s
    /// pass) the link loss is not read as the board being off or its battery low.
    @Published private(set) var esp32RadioSleepRestarting = false
    /// The board's last status before that restart: the polls in the restart window clear
    /// androidRemote, and a board that does not link again may have turned off at a low battery.
    private var esp32RadioSleepRestartLast: AndroidRemoteStatus?
    private var esp32RadioSleepRestartTimeout: DispatchWorkItem?
    /// HUB SCANNER as this link last reported it (`hubScan`, firmware 2.1 images with the scanner);
    /// nil until a STATUS has said, and on images without it (the row stays hidden then).
    @Published private(set) var esp32HubScan: Bool?
    /// `hubLearned`: new patterns the board's scanner added to the hub since it booted.
    @Published private(set) var esp32HubLearned: Int?
    /// The board answered set_hub_scan with "unsupported" on this link: HUB SCANNER stays hidden.
    private var esp32HubScanUnsupported = false

    /// Opt-in "Keep running in background" (SETTINGS). Device-only: capitalised key, kept out of library exports.
    private static let keepRunningInBackgroundKey = "MMKeepRunningInBackground"
    @Published private(set) var keepRunningInBackground: Bool = UserDefaults.standard.bool(forKey: "MMKeepRunningInBackground")
    @Published private(set) var backgroundKeepAlive: BackgroundKeepAlive = .off
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// Silent-audio keep-alive that holds the app out of the suspended state so the Disney scan
    /// keeps delivering adverts with the screen off. Active only while backgrounded, the setting is
    /// on, and the scan is running.
    private let audioKeepAlive = BackgroundAudioKeepAlive()
    private var appInBackground = false

    /// What "Keep running in background" is doing right now (SETTINGS → BACKGROUND).
    enum BackgroundKeepAlive: Equatable {
        case off, needsLocation, idle, running

        var text: String {
            switch self {
            case .off: return "OFF — iOS suspends MagicMaker soon after you leave it."
            case .needsLocation: return "NEEDS LOCATION — allow Location “While Using” for MagicMaker in iOS Settings."
            case .idle: return "ON — no loop, show or replay is running on this iPhone, so iOS may suspend the app."
            case .running: return "ON — MagicMaker keeps running in the background (blue location indicator)."
            }
        }
    }

    static let backgroundKeepAliveNote: String = "Uses background location to keep MagicMaker running while you use other apps or lock the phone — only while this iPhone is sending something itself: a TX or wand loop it times for an Android relay, the random show, a replay or a send in progress. Scanning and logging don't count: iPhone limit — iOS does not pass band or wand packets to apps in the background, so this iPhone hears and records nothing new, and auto-responses don't fire, until you come back to MagicMaker. Keep-awake and the ESP32's loops run on the relay by themselves, and an Android relay keeps scanning on its own. Uses extra battery."

    init() {
        let store = MagicStore()
        store.prepareIfNeeded()
        let location = LocationTracker()
        self.store = store
        self.location = location
        self.scan = ScanEngine(store: store, location: location)
        self.tx = TxEngine(store: store)
        self.firmware = FirmwareUpdater()
        wireEngines()
        firmwareChanges = firmware.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// Connects the engines to each other and to the relay link. The engines never talk to
    /// CoreBluetooth themselves.
    private func wireEngines() {
        tx.radioReady = { [weak self] in
            // A linked LED strip with SEND MY PATTERNS HERE on takes sends with no transmitter.
            (self?.remoteLinkReady ?? false) || StripSettingsClient.shared.directReady
        }
        tx.keepAwakeOn = { [weak self] in
            self?.keepAwakeActive ?? false
        }
        tx.radioSend = { [weak self] hex, durationMs, completion in
            guard let self else {
                completion(false)
                return
            }
            // Through the link the transmit router picks, retried once through the other one.
            self.routedSend(hex: hex, durationMs: durationMs, completion: completion)
        }
        tx.radioBurst = { [weak self] hex, durationMs, completion in
            guard let self else {
                completion(false)
                return
            }
            self.sendRawBurst(hex: hex, durationMs: durationMs, completion: completion)
        }
        tx.onWandColor = { [weak self] index in
            self?.noteWandColor(index)
        }
        tx.scanWanted = { [weak self] in
            self?.scan.scanActive ?? false
        }
        tx.relayRunsLoops = { [weak self] in
            self?.relayBackend == .esp32
        }
        // A TX write to the ESP32 takes the air at once whatever it is sending (newest wins).
        tx.relayTakesNewestSend = { [weak self] in
            self?.relayBackend == .esp32
        }
        tx.relayLoopChanged = { [weak self] loop, enabled, hex, label, intervalMs in
            self?.relayLoopChanged(loop, enabled: enabled, hex: hex, label: label, intervalMs: intervalMs)
        }
        tx.relayPlaylistChanged = { [weak self] enabled, loop, steps in
            self?.relayPlaylistChanged(enabled, loop: loop, steps: steps)
        }
        scan.onAutoResponses = { [weak self] hexes, label in
            self?.tx.transmitSequence(hexes, label: label)
        }
        scan.onScanWanted = { [weak self] wanted in
            self?.scanWantedChanged(wanted)
        }
        scan.onWandColorHeard = { [weak self] index in
            self?.noteWandColor(index)
        }
        // A firmware transfer has the radio to itself (the local scan pauses) and keeps the
        // screen on through the TX engine's idle-timer hold.
        firmware.onBusyChanged = { [weak self] _ in
            self?.syncBleListenModes()
        }
        tx.screenHoldWanted = { [weak self] in
            self?.firmware.holdsScreen ?? false
        }
        firmware.onScreenHoldChanged = { [weak self] in
            self?.tx.refreshIdleTimer()
        }
    }

    /// A replay step through the relay: the packet alone for exactly durationMs, no wake. An older
    /// Android relay refuses raw_burst, and ESP32 firmware before 1.2 acknowledges it without
    /// sending; both get the step as an ordinary send instead.
    private func sendRawBurst(hex: String, durationMs: Int, completion: @escaping (Bool) -> Void) {
        if !remoteLinkReady || relayLacksRawBurst || (relayBackend == .esp32 && esp32FirmwareOutdated) {
            tx.radioSend(hex, durationMs, completion)
            return
        }
        let ms: Int = min(max(durationMs, 60), 10_000)
        let params: [String: Any] = ["hex": hex, "durationMs": ms]
        // Our own packet from now on (no wake ping: a raw burst is the packet alone).
        BleTransmitter.noteOnAir(hex: hex, durationMs: ms, link: relayBackend.link, central: ble.bleCentral, wake: false)
        remote.sendCommand("raw_burst", params: params, central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                guard let self else {
                    completion(false)
                    return
                }
                if ok {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) {
                        completion(true)
                    }
                } else {
                    // Only an older Android relay lacks raw_burst. The ESP32 (1.2+) always takes it,
                    // so a refusal there (a full command queue, a bad packet) costs this step alone
                    // instead of sending the rest of the replay with a wake preamble.
                    if self.relayBackend != .esp32 { self.relayLacksRawBurst = true }
                    self.tx.radioSend(hex, durationMs, completion)
                }
            }
        }
    }

    /// The scan engine's switch changed: the radio starts or stops listening. The engine has
    /// already stored the new value, which `wantsLocalScan` reads.
    private func scanWantedChanged(_ wanted: Bool) {
        syncBleListenModes()
        tx.refreshIdleTimer()
        updateBackgroundKeepAlive()
    }

    /// The wand view follows the last colour heard or sent.
    private func noteWandColor(_ index: Int) {
        if wandDisplayColorIndex != (index & 0x1F) {
            applyWandDisplayColorIndex(index)
        }
    }

    /// The relay reports the last wand colour it heard or sent with every status read. It is
    /// taken over only when it changes, so a colour the iPhone itself just heard or sent is
    /// not replaced by the relay's older one a moment later.
    private func adoptRelayWandColor(_ index: Int) {
        if lastRelayWandColorIndex == index { return }
        lastRelayWandColorIndex = index
        if wandDisplayColorIndex != index {
            wandDisplayColorIndex = index
        }
    }

    /// Deferred from init so CoreBluetooth, file I/O, and remote refresh run after UIKit finishes launching.
    // MARK: - New Wand custom names
    // The generated New Wand codes are near-identical color variations, so let the user name
    // them. Names are keyed by the (uppercased) hex. Stored as Android stores them (one JSON
    // object in "newwand_names"), so they travel in the library file both ways.
    @Published private(set) var newWandNames: [String: String] = [:]
    private let newWandNamesKey = "newwand_names"
    /// Where earlier iOS builds kept the names, as a dictionary the library file cannot carry.
    private let legacyNewWandNamesKey = "newwand_names_v1"
    /// The stored text the current names were read from.
    private var newWandNamesText: String? = nil

    func newWandDisplayName(for preset: AndroidRemotePreset) -> String {
        if let n = newWandNames[preset.hex.uppercased()], !n.isEmpty { return n }
        return preset.label
    }

    func setNewWandName(hex: String, name: String) {
        // A library import may have replaced the stored names; edit those, not older ones.
        reloadNewWandNamesIfChanged()
        // The store writes `newwand_names` and records the name for hub sync (blank = deleted).
        store.syncNewWandName(hex.uppercased(), name: name)
        reloadNewWandNamesIfChanged()
    }

    private func saveNewWandNames() {
        var text = "{}"
        if let data = try? JSONSerialization.data(withJSONObject: newWandNames, options: [.sortedKeys]),
           let encoded = String(data: data, encoding: .utf8) {
            text = encoded
        }
        newWandNamesText = text
        UserDefaults.standard.set(text, forKey: newWandNamesKey)
    }

    private func loadNewWandNames() {
        let defaults = UserDefaults.standard
        if let text = defaults.string(forKey: newWandNamesKey) {
            newWandNamesText = text
            newWandNames = Self.parseNewWandNames(text)
            return
        }
        newWandNamesText = nil
        let legacy: [String: String] = (defaults.dictionary(forKey: legacyNewWandNamesKey) as? [String: String]) ?? [:]
        newWandNames = legacy
        if !legacy.isEmpty {
            saveNewWandNames()
            defaults.removeObject(forKey: legacyNewWandNamesKey)
        }
    }

    /// Importing a library file can replace the stored names; re-read them when the text changed.
    func reloadNewWandNamesIfChanged() {
        let text: String? = UserDefaults.standard.string(forKey: newWandNamesKey)
        if text == newWandNamesText { return }
        loadNewWandNames()
    }

    private static func parseNewWandNames(_ text: String) -> [String: String] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (key, value) in object {
            if let name = value as? String {
                out[key.uppercased()] = name
            }
        }
        return out
    }

    // MARK: - Wand quick button (defaults to the New Wand "Off" code 6F1D; reprogrammable)
    static let defaultWandQuickHex = "8301CF0B00C020224EAC7807866F1D"
    @Published private(set) var wandQuickLabel = UserDefaults.standard.string(forKey: "wand_quick_label") ?? "OFF"
    @Published private(set) var wandQuickHex = UserDefaults.standard.string(forKey: "wand_quick_hex") ?? AppViewModel.defaultWandQuickHex

    func setWandQuick(label: String, hex: String) {
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        wandQuickLabel = l.isEmpty ? "OFF" : l
        wandQuickHex = HexUtils.canonicalHex(hex)
        UserDefaults.standard.set(wandQuickLabel, forKey: "wand_quick_label")
        UserDefaults.standard.set(wandQuickHex, forKey: "wand_quick_hex")
    }

    /// Importing a library file can replace the stored quick button; re-read it.
    func reloadWandQuickIfChanged() {
        let defaults = UserDefaults.standard
        let label: String = defaults.string(forKey: "wand_quick_label") ?? "OFF"
        let hex: String = defaults.string(forKey: "wand_quick_hex") ?? AppViewModel.defaultWandQuickHex
        if wandQuickLabel != label { wandQuickLabel = label }
        if wandQuickHex != hex { wandQuickHex = hex }
    }

    func transmitWandQuick() {
        transmitAndroidHex(wandQuickHex)
    }

    func bootstrapAfterLaunch() {
        _ = ble
        // Before Bluetooth starts, so the first link's OTA characteristic is seen.
        // Always the ESP32 link, whichever link transmits: only the board takes firmware.
        firmware.attach(to: ble.bleCentral.espGatt)
        firmware.catalog.loadIfNeeded()
        loadNewWandNames()
        startHubSync()
        loadCachedCatalog()          // reuse the saved library so we don't re-pull it every launch
        ble.activateBluetooth()
        startRouterTimer()
        refreshRelayStatus()
        refreshAndroidRemote()
        location.start()             // each captured packet is tagged with where it was heard
        scan.noteBluetoothStatus(ble.bluetoothState)
        syncShowControlFilter()
        scan.start()                 // scanning and logging resume as the user left them (on by default)
        tx.start()
        if scan.scanActive {
            reconnectRelay()
        }
        observeAppLifecycle()
        updateBackgroundKeepAlive()
    }

    // MARK: - Hub sync

    /// Learned patterns and New Wand names sync with a linked board's hub and with the Android app
    /// over their SYNC characteristic, whenever a link exposes it (no setting, as on Android).
    @Published private(set) var hubSync: HubSyncStatus = HubSyncStatus()
    private var syncEngine: SyncEngine?

    private func startHubSync() {
        store.syncState.onNewWandNames = { [weak self] in
            self?.reloadNewWandNamesIfChanged()
        }
        guard syncEngine == nil,
              let engine = SyncEngine(store: store, board: ble.bleCentral.espGatt, android: ble.bleCentral.androidGatt) else {
            return
        }
        engine.onStatus = { [weak self] status in
            self?.hubSync = status
        }
        hubSync = engine.status
        syncEngine = engine
    }

    // MARK: - Keep running in background

    func setKeepRunningInBackground(_ on: Bool) {
        if keepRunningInBackground != on { keepRunningInBackground = on }
        UserDefaults.standard.set(on, forKey: Self.keepRunningInBackgroundKey)
        // Asks for the permission when it was never asked; a refusal shows NEEDS LOCATION.
        if on && !location.isAuthorized { location.start() }
        updateBackgroundKeepAlive()
    }

    /// This iPhone itself is sending something that would stop if iOS suspended the app: a TX or
    /// wand loop it times (every relay but the ESP32, which runs its loops on the chip), the random
    /// show, a replay or a send in progress. Scanning and logging are not counted: in the background
    /// the scan only looks for the relay (BleCentral.startScan) and iOS passes no band or wand
    /// packets, so they would only keep location on (scan is on by default). Keep-awake streams on
    /// the relay, and the relay link holds through `bluetooth-central` without this.
    private var backgroundWorkActive: Bool {
        let phoneLoops: Bool = relayBackend != .esp32 && (tx.txLoopEnabled || tx.starlightLoopEnabled || tx.playlistEnabled)
        return phoneLoops || tx.randomShowEnabled || tx.replayActive || tx.isTransmitting
    }

    /// Background location runs only while the setting is on and there is work; otherwise iOS may
    /// suspend the app as usual. Idempotent: the 2 s relay poll calls it too.
    func updateBackgroundKeepAlive() {
        // Scanning in the background: keep the no-filter scan from narrowing, and hold the app alive
        // with silent audio while it is backgrounded and actually scanning, so adverts keep coming.
        ble.setKeepFullScanInBackground(keepRunningInBackground)
        let wantAudioKeepAlive: Bool = keepRunningInBackground && scan.scanActive && appInBackground
        if wantAudioKeepAlive {
            audioKeepAlive.start()
        } else {
            audioKeepAlive.stop()
        }
        let work: Bool = backgroundWorkActive
        location.setBackgroundKeepAlive(keepRunningInBackground && work)
        let next: BackgroundKeepAlive
        if !keepRunningInBackground {
            next = .off
        } else if !location.isAuthorized {
            next = .needsLocation
        } else if !work {
            next = .idle
        } else {
            next = .running
        }
        if backgroundKeepAlive != next { backgroundKeepAlive = next }
    }

    private func observeAppLifecycle() {
        if !lifecycleObservers.isEmpty { return }
        let center: NotificationCenter = NotificationCenter.default
        let toBackground: NSObjectProtocol = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appLifecycleChanged(background: true)
            }
        }
        let toForeground: NSObjectProtocol = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appLifecycleChanged(background: false)
            }
        }
        lifecycleObservers = [toBackground, toForeground]
    }

    /// Decided with the work running right now before the tracker hears about the move, so
    /// updates that should keep the app alive are never stopped on the way to the background.
    private func appLifecycleChanged(background: Bool) {
        appInBackground = background
        updateBackgroundKeepAlive()
        location.setAppInBackground(background)
    }

    /// The scan filter switch belongs to the scan engine. A choice made with the older iPhone
    /// scan screen's switch (`iscan_show_control_only`) before the engine had one is kept.
    private func syncShowControlFilter() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "show_control_only") != nil { return }
        if defaults.object(forKey: "iscan_show_control_only") == nil { return }
        scan.showControlOnly = defaults.bool(forKey: "iscan_show_control_only")
    }

    var remoteLinkHint: String {
        // AUTO with neither link up: both are being looked for, nothing to tap.
        if relayMode == .auto, !relayCommandReady, !esp32PoweredOff, !esp32RadioSleepRestarting {
            return "Auto: looking for the ESP32 and the Android phone…"
        }
        switch relayBackend {
        case .esp32:
            if esp32FirmwareOutdated { return "Reflash the ESP32 — its firmware has no chip-side loops." }
            if relayGattReady { return "" }
            // Before the link check: a connect to the locked board stays pending while it is off.
            if esp32PoweredOff { return "The ESP32 is off — press RST on the board, then tap Retry BLE." }
            if ble.bleCentral.relayGatt.isLinkInProgress { return "Finishing ESP32 link…" }
            // Restarting to apply RADIO SLEEP: it is not off, and links again by itself.
            if esp32RadioSleepRestarting { return "The ESP32 is restarting — linking again…" }
            return "Power on the ESP32 — tap Retry BLE."
        case .androidBle:
            if relayCommandReady { return "" }
            if relayGattReady || ble.bleCentral.relayGatt.isLinkInProgress {
                return "Finishing Android link…"
            }
            return "Open LINK — tap Retry BLE, keep phones close."
        case .androidWifi:
            if remoteLinkReady { return "" }
            return "Open LINK — scan Android QR or join MagicMaker hotspot."
        }
    }

    private func handlePacket(hex: String, rssi: Int, address: String) {
        if isRelayEcho(hex) { return }
        // The scan engine learns, logs and answers every heard packet.
        scan.handleHeard(hex: hex, rssi: rssi, address: address)
    }

    /// True for a packet that is one of our own transmissions: one this iPhone handed to a relay
    /// (noted where it leaves, with the hex that is really on air and for the time it is), a loop
    /// or keep-awake stream a relay runs for us, or one the Android phone reports it sent itself.
    /// Every relay is a second radio, so the scan hears them all; RecentTx keeps them out of the
    /// store, the log and the auto-responder, whether or not a send is in progress.
    private func isRelayEcho(_ hex: String) -> Bool {
        return RecentTx.shared.matches(hex: hex, nowMs: RecentTx.nowMs())
    }

    func ensureRelayLink() {
        ble.ensureRelayLink()
    }

    /// The radio listens while the scan engine wants packets, except during a firmware transfer.
    private var wantsLocalScan: Bool {
        scan.scanActive && !firmware.isBusy
    }

    private func syncBleListenModes() {
        // Auto-responses come from the scan engine alone, so the coordinator's own responder
        // stays switched off and a packet is never answered twice.
        ble.updateModes(recording: false, auto: false, listening: wantsLocalScan)
    }

    func play(packet: MagicPacket) {
        ble.play(hex: packet.hex, label: packet.label, typeInfo: packet.typeInfo, category: packet.category)
    }

    func playHex(_ hex: String, label: String = "Packet") {
        guard let c = MagicClassifier.classify(hex) else {
            ble.play(hex: hex, label: label, typeInfo: "raw", category: .unknown)
            return
        }
        ble.play(hex: c.hex, label: label, typeInfo: c.typeInfo, category: c.category)
    }

    func loadIntoLab(hex: String, label: String = "") {
        store.loadIntoLab(hex: hex, label: label)
        statusMessage = "Loaded into Lab"
    }

    /// Sends a packet to the Lab from another screen: it becomes the Lab's packet (with its
    /// label), the Lab reloads, and the root view is asked to show the Lab tab.
    func loadInLab(hex: String, label: String) {
        let canonical = HexUtils.canonicalHex(hex)
        store.loadIntoLab(hex: canonical, label: label)
        androidLabHex = canonical
        labLoadTick += 1
        requestedTab = AppViewModel.labTabId
        statusMessage = "Loaded into Lab"
    }

    /// Adds the packets of the linked Android phone's library that the iPhone does not have
    /// yet. Returns how many were added.
    @discardableResult
    func importAndroidLibrary() -> Int {
        guard let catalog = androidCatalog else {
            statusMessage = "No Android library synced yet — LINK → Refresh"
            return 0
        }
        let added: Int = store.importAndroidCatalog(catalog)
        if added > 0 {
            statusMessage = "Imported \(added) packets from the Android library"
        } else {
            statusMessage = "Android library already imported"
        }
        return added
    }

    func vibrateBand() {
        playHex(PresetCatalog.vibratePacket, label: "Vibrate")
    }

    /// LINK → MY ANDROID PHONE: link only to the Android phone with this Bluetooth name ("" = any
    /// phone). A link to another phone is dropped and discovery starts over.
    func setMyAndroidPhone(_ name: String) {
        MyAndroidPhone.name = name
        myAndroidPhone = MyAndroidPhone.name
        guard relayMode.usesBleLinks else { return }
        // Only the Android link is dropped; the ESP32 link stays as it is.
        if relayBackend == .androidBle {
            androidRemote = nil
            relaySettingsPushed = false
        } else if standbyRemote != nil {
            standbyRemote = nil
        }
        if let manager = ble.bleCentral.activateIfNeeded() {
            ble.bleCentral.androidGatt.resetForRetry(central: manager)
        }
        reconnectRelay()
    }

    // MARK: - Two links and the transmit router
    //
    // The iPhone holds the ESP32 link and the Android link at the same time (BleCentral.espGatt /
    // androidGatt). `relayMode` is what LINK's selector picks; `relayBackend` stays the backend
    // sends go through right now, so every `relayBackend == .esp32` check in the app keeps its
    // meaning. In AUTO the router (Core/TransmitRouter) moves `relayBackend` between the two.

    /// LINK's selector: AUTO, or one transmitter pinned.
    @Published private(set) var relayMode: RelayMode = RelayMode.load()
    /// The last status of the link kept up beside the one that transmits (nil without one).
    @Published private(set) var standbyRemote: AndroidRemoteStatus?
    /// "TRANSMITTING VIA: ESP32 — preferred, both phones keep scanning" (LINK).
    @Published private(set) var transmitViaLine: String = ""
    private var router = TransmitRouter()
    private var routerTimer: Timer?
    /// The ESP32 was out of reach when sends moved away from it with a loop or keep-awake running
    /// on the chip: it is told to stop once it links again, so nothing runs twice.
    private var esp32StopOwed = false
    /// The packets the ESP32 reports it sends by itself (loops, keep-awake); the Android phone is
    /// told about them while they run.
    private var esp32StandingHexes: [String] = []
    private var lastStandingNoticeMs: Int64 = 0

    /// The ESP32's last status, whichever role its link has.
    var esp32LinkStatus: AndroidRemoteStatus? {
        switch relayBackend {
        case .esp32: return relayGattReady ? androidRemote : nil
        case .androidBle: return standbyRemote
        case .androidWifi: return nil
        }
    }

    /// The Android phone's last status, whichever role its link has (the hotspot included).
    var androidLinkStatus: AndroidRemoteStatus? {
        switch relayBackend {
        case .esp32: return standbyRemote
        case .androidBle, .androidWifi: return androidRemote
        }
    }

    /// LINK → ESP32 row: "LINKED · 82% · ~9H 40M LEFT" / "LINKING…" / "SEARCHING…".
    var esp32LinkRow: String {
        let gatt = ble.bleCentral.espGatt
        let linked: Bool = gatt.isCommandReady
        let battery: String? = linked ? esp32LinkStatus?.esp32BatteryText : nil
        return TransmitRouter.esp32Row(wanted: relayMode.usesBleLinks, linked: linked, linking: gatt.isLinkInProgress, battery: battery)
    }

    /// LINK → ANDROID row: "LINKED · SCANNING · <phone name>" / "SEARCHING…".
    var androidLinkRow: String {
        let gatt = ble.bleCentral.androidGatt
        let linked: Bool = gatt.isCommandReady
        var name: String = ""
        if linked {
            if let id = gatt.relayIdentifier, let known = MyAndroidPhone.known[id.uuidString] {
                name = known
            } else {
                name = gatt.relayName ?? ""
            }
        }
        let scanning: Bool? = linked ? androidLinkStatus?.scanActive : nil
        return TransmitRouter.androidRow(wanted: relayMode.usesBleLinks, linked: linked, linking: gatt.isLinkInProgress, scanning: scanning, name: name)
    }

    private func routerInputs() -> TransmitRouter.Inputs {
        let central = ble.bleCentral
        var esp = TransmitRouter.LinkState(ready: central.espGatt.isCommandReady)
        if esp32PoweredOff {
            esp.blocked = true
            esp.blockedReason = "ESP32 powering off"
        }
        let android = TransmitRouter.LinkState(ready: central.androidGatt.isCommandReady)
        let current: RelayLinkKind = relayBackend.link ?? .android
        return TransmitRouter.Inputs(mode: relayMode, esp32: esp, android: android, current: current)
    }

    /// Asks the router which link transmits and moves there when it is another one. `urgent`: a
    /// packet is about to go out. While a firmware update or a RADIO SLEEP restart has the ESP32,
    /// AUTO stays where it is (the board's link drops and comes back as part of both).
    @discardableResult
    private func evaluateRouter(urgent: Bool = false) -> TransmitRouter.Decision {
        let decision: TransmitRouter.Decision = router.decide(routerInputs(), nowMs: RecentTx.nowMs(), urgent: urgent)
        let line: String = TransmitRouter.viaLine(decision)
        if transmitViaLine != line { transmitViaLine = line }
        guard relayMode.usesBleLinks, let link = decision.link else { return decision }
        let target: RelayBackend = RelayBackend(link: link)
        if target == relayBackend { return decision }
        if relayMode == .auto && (firmware.isBusy || esp32RadioSleepRestarting) { return decision }
        switchTransmitBackend(to: target, why: decision.reason)
        return decision
    }

    /// One send through the link the router picks. In AUTO a send the link did not take is tried
    /// once more through the other link when that one is up (a duplicate is harmless: the band's
    /// repeat guard). Each attempt that really leaves is noted as ours in BleTransmitter.transmit.
    private func routedSend(hex: String, durationMs: Int, completion: @escaping (Bool) -> Void) {
        // No transmitter linked: the LED strip alone plays it (direct mode).
        if !remoteLinkReady && StripSettingsClient.shared.sendDirect(hex: hex) {
            let ms: Int = min(max(durationMs, 60), 10_000)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) {
                completion(true)
            }
            return
        }
        if relayMode.usesBleLinks { evaluateRouter(urgent: true) }
        let backend: RelayBackend = relayBackend
        // The ESP32 clamps a TX write to 60...12000 ms (0 means its default for the packet).
        let esp32: Bool = backend == .esp32
        let onAirMs: Int = esp32 ? max(durationMs, 60) : durationMs
        // The ESP32 replaces what it has on air with the newest write, so a send the TX
        // engine cut short (relayTakesNewestSend) is superseded rather than waited for.
        guard let link = backend.link else {
            ble.send(hex: hex, durationMs: onAirMs, supersede: false, onComplete: completion)
            return
        }
        // Refused because another send is still on air: that says nothing about the link.
        let busy: Bool = ble.isSendInProgress && !esp32
        ble.send(hex: hex, durationMs: onAirMs, supersede: esp32, via: link, onComplete: { [weak self] ok in
            Task { @MainActor in
                guard let self else {
                    completion(ok)
                    return
                }
                if ok {
                    self.router.noteSend(link: link, ok: true, nowMs: RecentTx.nowMs())
                    completion(true)
                    return
                }
                if busy {
                    completion(false)
                    return
                }
                self.router.noteSend(link: link, ok: false, nowMs: RecentTx.nowMs())
                let retry: RelayLinkKind? = self.router.retryLink(after: link, self.routerInputs())
                self.evaluateRouter(urgent: true)
                guard let retry, self.relayBackend.link == retry else {
                    completion(false)
                    return
                }
                self.statusMessage = "\(link.label) did not take the packet — sending through \(retry.label)"
                let retryEsp32: Bool = retry == .esp32
                let retryMs: Int = retryEsp32 ? max(durationMs, 60) : durationMs
                self.ble.send(hex: hex, durationMs: retryMs, supersede: retryEsp32, via: retry, onComplete: { [weak self] again in
                    Task { @MainActor in
                        self?.router.noteSend(link: retry, ok: again, nowMs: RecentTx.nowMs())
                        completion(again)
                    }
                })
            }
        })
    }

    /// A packet handed to the transmit link as a `transmit` command (the relay picks the burst):
    /// noted as ours for the burst this iPhone is set to.
    private func noteCommandedSend(_ hex: String) {
        if relayMode.usesBleLinks { evaluateRouter(urgent: true) }
        let canonical: String = HexUtils.canonicalHex(hex)
        let ms: Int = HexUtils.isStarlightPacket(canonical) ? store.getStarlightBurstMs() : store.getCommandBurstMs()
        BleTransmitter.noteOnAir(hex: canonical, durationMs: ms, link: relayBackend.link, central: ble.bleCentral)
    }

    /// What a relay reports it is sending by itself (loops, keep-awake) is ours for as long as
    /// it is listed. A status with `proto` is the ESP32's.
    private func noteRelayPrograms(_ s: AndroidRemoteStatus) {
        let fromEsp32: Bool = s.proto != nil
        let hexes: [String] = TransmitRouter.standingHexes(
            keepAwake: s.keepAwake ?? false,
            keepAwakeHex: s.keepAwakeHex,
            txLoop: s.txLoopEnabled,
            txLoopHex: s.txLoopHex,
            wandLoop: s.starlightLoopEnabled,
            wandLoopHex: s.starlightLoopHex,
            playlist: s.playlistEnabled,
            playlistHex: s.playlistHex
        )
        RecentTx.shared.setStanding(source: fromEsp32 ? "esp32" : "android", hexes: hexes, nowMs: RecentTx.nowMs())
        if fromEsp32 { esp32StandingHexes = hexes }
    }

    /// The keep-awake ping this iPhone asked a relay to stream is ours while the switch is on
    /// (an Android relay's status does not list the ping itself).
    private func refreshOwnStanding() {
        let hexes: [String] = keepAwakeActive ? [keepAwakeHex] : []
        RecentTx.shared.setStanding(source: "keepawake", hexes: hexes, nowMs: RecentTx.nowMs())
    }

    private func startRouterTimer() {
        if routerTimer != nil { return }
        routerTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.routerTick()
            }
        }
        evaluateRouter()
    }

    /// Every 2 s, whatever screen is up: the router looks again (a link came back, a hold ran
    /// out), the link beside the transmitting one is read, and the Android phone is kept told
    /// about what the ESP32 sends by itself.
    private func routerTick() {
        evaluateRouter()
        refreshOwnStanding()
        pollStandbyLink()
        noticeEsp32Programs()
    }

    /// Reads the status of the link that is up beside the transmitting one: the Android phone's
    /// scan state and own transmissions while the ESP32 transmits, the ESP32's battery while the
    /// Android phone does.
    private func pollStandbyLink() {
        guard relayMode.usesBleLinks, let active = relayBackend.link else {
            if standbyRemote != nil { standbyRemote = nil }
            return
        }
        let kind: RelayLinkKind = active.other
        let gatt = ble.bleCentral.gatt(kind)
        guard gatt.isCommandReady else {
            if standbyRemote != nil { standbyRemote = nil }
            return
        }
        if gatt.hasGattWorkQueued { return }
        if kind == .android && isCatalogSyncInFlight { return }
        gatt.readRemoteStatus { [weak self] status in
            Task { @MainActor in
                guard let self, let status else { return }
                // The roles changed while the read was on its way.
                guard self.relayBackend.link == active else { return }
                if self.standbyRemote != status { self.standbyRemote = status }
                self.noteRelayPrograms(status)
                switch kind {
                case .android:
                    let catalogMissing: Bool = self.androidCatalog?.transmitPresets.isEmpty ?? true
                    if status.storeRevision != self.lastCatalogRevision || catalogMissing {
                        self.refreshAndroidCatalog()
                    }
                case .esp32:
                    if self.esp32StopOwed {
                        self.esp32StopOwed = false
                        let running: Bool = (status.keepAwake ?? false) || status.txLoopEnabled || status.starlightLoopEnabled || status.playlistEnabled
                        if running { self.stopEsp32Programs() }
                    }
                }
            }
        }
    }

    /// While the ESP32 runs a loop or keep-awake by itself, the Android phone is told every 4 s
    /// that those packets are ours for the next 8 s, so its scan does not store them.
    private func noticeEsp32Programs() {
        if esp32StandingHexes.isEmpty { return }
        let android = ble.bleCentral.androidGatt
        guard android.isCommandReady else { return }
        let now: Int64 = RecentTx.nowMs()
        if now - lastStandingNoticeMs < 4_000 { return }
        lastStandingNoticeMs = now
        for hex in esp32StandingHexes {
            android.sendTxNotice(hex: hex, durationMs: 8_000, source: "esp32")
        }
    }

    /// Tells the ESP32 to stop whatever it runs by itself, over its own link, whichever link
    /// transmits. Nothing is sent when it takes no commands.
    private func stopEsp32Programs() {
        let gatt = ble.bleCentral.espGatt
        guard gatt.isCommandReady else { return }
        let bodies: [[String: Any]] = [
            ["action": "keep_awake", "enabled": false, "hex": keepAwakeHex],
            ["action": "set_tx_loop", "enabled": false],
            ["action": "set_starlight_loop", "enabled": false],
            ["action": "set_playlist", "enabled": false]
        ]
        for body in bodies {
            let kind: String = body["action"] as? String ?? ""
            gatt.sendRemoteCommandJson(body, coalesceKind: kind) { _ in }
        }
    }

    private func relayLinkReady(_ kind: RelayLinkKind) {
        switch kind {
        case .esp32:
            // The ESP32 keeps its settings in RAM only: they are checked again on every link.
            esp32SettingsPushed = false
            // A board that was powered off from here has been turned on again (RST).
            esp32PoweredOff = false
            // RADIO SLEEP is read again from this link's STATUS (a restart for it is over).
            resetEsp32RadioSleep()
            resetEsp32HubScan()
        case .android:
            relaySettingsPushed = false
        }
        // A new link may be to an updated relay.
        if relayBackend.link == kind { relayLacksRawBurst = false }
        evaluateRouter()
        // Only runs with the Android link up.
        refreshAndroidCatalog()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshAndroidRemote()
            self?.pollStandbyLink()
        }
    }

    private func relayLinkDown(_ kind: RelayLinkKind) {
        if relayBackend.link != kind, standbyRemote != nil { standbyRemote = nil }
        evaluateRouter()
        refreshRelayStatus()
    }

    /// LINK's selector. AUTO lets the router pick between the ESP32 and the Android phone; the
    /// other modes pin one transmitter. Both Bluetooth links stay up in every mode but WiFi.
    func setRelayMode(_ mode: RelayMode) {
        relayMode = mode
        RelayMode.save(mode)
        if let pinned = mode.pinnedBackend {
            switchTransmitBackend(to: pinned, why: "pinned")
        } else {
            // Out of the hotspot: a Bluetooth link transmits again, the router says which.
            if relayBackend.usesWifiRelay {
                switchTransmitBackend(to: .androidBle, why: "auto")
            }
            evaluateRouter(urgent: true)
        }
        ble.reconnectRelay()
        refreshRelayStatus()
        evaluateRouter()
        if mode == .auto {
            statusMessage = "Relay: Auto — " + relayBackend.label + " transmits now"
        }
        updateBackgroundKeepAlive()
    }

    /// Pins one transmitter (the selector before AUTO existed; the hotspot pairing uses it).
    func setRelayBackend(_ backend: RelayBackend) {
        switch backend {
        case .esp32: setRelayMode(.esp32)
        case .androidBle: setRelayMode(.androidBle)
        case .androidWifi: setRelayMode(.androidWifi)
        }
    }

    /// Sends go through `backend` from now on: the user pinned it, or the router moved. Neither
    /// Bluetooth link is dropped for it (only the hotspot does without them). What the previous
    /// transmitter ran by itself is handed over, so nothing runs twice and nothing stops: the
    /// ESP32 times loops and keep-awake on the chip, every other relay takes loops from this
    /// iPhone's timers and streams keep-awake itself.
    private func switchTransmitBackend(to backend: RelayBackend, why: String) {
        // Read before saving: afterwards both hold the new value.
        let previous: RelayBackend = RelayBackend.load()
        if backend == previous {
            if relayBackend != backend { relayBackend = backend }
            return
        }
        let central = ble.bleCentral
        let awake: Bool = keepAwakeActive
        let awakeHex: String = keepAwakeHex
        let chipLoops: Bool = previous == .esp32 && (tx.txLoopEnabled || tx.starlightLoopEnabled || tx.playlistEnabled)
        var esp32LeftRunning: Bool = false
        // First, while commands still go to the previous transmitter: it stops its own programs.
        if previous == .esp32 {
            pendingEsp32Commands = []
            if awake || chipLoops {
                if central.espGatt.isCommandReady {
                    stopEsp32Programs()
                } else {
                    // Out of reach: it keeps running until it links again and is told.
                    esp32StopOwed = true
                    esp32LeftRunning = true
                }
            }
        } else if awake {
            remote.sendCommand("keep_awake", params: ["enabled": false, "hex": awakeHex], central: central) { _ in }
        }

        relayBackend = backend
        RelayBackend.save(backend)

        let wifiInvolved: Bool = previous.usesWifiRelay || backend.usesWifiRelay
        // The two links swap roles, and their last statuses with them.
        let transmitStatus: AndroidRemoteStatus? = androidRemote
        androidRemote = wifiInvolved ? nil : standbyRemote
        standbyRemote = wifiInvolved ? nil : transmitStatus
        relaySettingsPushed = false
        relayLacksRawBurst = false
        esp32SettingsPushed = false
        esp32FirmwareOutdated = false
        esp32StatusMisses = 0
        if backend == .esp32 { esp32StopOwed = false }
        if wifiInvolved {
            esp32PoweredOff = false
            resetEsp32RadioSleep()
            resetEsp32HubScan()
            androidLivePackets = []
            // The hotspot uses no Bluetooth link; coming back from it, discovery starts clean.
            if let manager = central.activateIfNeeded() {
                central.espGatt.resetForRetry(central: manager)
                central.androidGatt.resetForRetry(central: manager)
            }
        }

        // Loops: the ESP32 runs them on the chip, every other relay takes them from this
        // iPhone's timers (`relayRunsLoops` already reads the new backend).
        if previous == .esp32 { tx.takeLoopsFromRelay() }
        if backend == .esp32 { tx.handOverLoopsToRelay() }
        // Keep-awake: started again on the new transmitter (a loop handed to the chip ends it).
        if awake && keepAwakeActive {
            setKeepAwake(true, hex: awakeHex)
        }

        if esp32LeftRunning {
            statusMessage = "Transmitting via \(backend.label) — the ESP32 is told to stop its loop or keep-awake when it links again"
        } else {
            statusMessage = "Transmitting via \(backend.label) — \(why)"
        }
        refreshRelayStatus()
        updateBackgroundKeepAlive()
    }

    func saveAndroidRelayIP(_ ip: String) {
        androidRelayIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        RelaySettings.androidRelayIP = androidRelayIP
        refreshRelayStatus()
    }

    var relayGattReady: Bool {
        ble.bleCentral.relayGatt.isReady
    }

    var relayCommandReady: Bool {
        switch relayBackend {
        case .androidBle, .esp32:
            return ble.bleCentral.relayGatt.isCommandReady
        case .androidWifi:
            return androidRemote?.running == true
        }
    }

    var remoteLinkReady: Bool {
        switch relayBackend {
        case .androidBle, .esp32:
            return relayCommandReady
        case .androidWifi:
            return androidRemote?.running == true
        }
    }

    /// The ESP32 is the selected backend and its relay link takes commands (BOARD FIRMWARE).
    var esp32Linked: Bool {
        relayBackend == .esp32 && relayCommandReady
    }

    func refreshRelayStatus() {
        relayBackend = RelayBackend.load()
        if relayBackend.usesWifiRelay {
            AndroidWifiRelayClient.shared.refreshStatus { [weak self] status in
                self?.relayStatus = status
            }
        } else {
            relayStatus = ble.relayStatus
        }
    }

    func reconnectRelay() {
        ble.reconnectRelay()
        refreshRelayStatus()
    }

    func refreshAndroidRemote() {
        // The Android link is busy with a library sync or queued work; the transmit link is that
        // same link unless the ESP32 transmits (its queue is its own, and no sync runs over it).
        let androidBusy: Bool = isCatalogSyncInFlight || ble.bleCentral.androidGatt.hasGattWorkQueued
        let skipGattPoll: Bool = relayBackend == .esp32 ? ble.bleCentral.espGatt.hasGattWorkQueued : androidBusy
        // A skipped GATT poll reads nothing, so the last status stays on LINK until the next one.
        if skipGattPoll && !relayBackend.usesWifiRelay {
            refreshAndroidLiveFeed(androidBusy: androidBusy)
            return
        }
        remote.refreshStatus(central: skipGattPoll ? nil : ble.bleCentral) { [weak self] status in
            Task { @MainActor in
                // STATUS can serve a command reply instead of the status (nil here); keep the
                // last status while the BLE link is up. WiFi, or a link that is down, clears it.
                if let status {
                    self?.androidRemote = status
                    self?.noteRelayPrograms(status)
                } else if self?.relayBackend == .androidWifi || self?.relayGattReady != true {
                    self?.noteEsp32LinkLost()
                    self?.androidRemote = nil
                }
                // Only a link that is really down resets this: a skipped GATT poll also gives nil.
                if self?.remoteLinkReady != true {
                    self?.relaySettingsPushed = false
                    self?.esp32SettingsPushed = false
                }
                if let self, self.relayBackend == .esp32 {
                    self.esp32StatusRead(status)
                    return
                }
                guard let status else { return }
                self?.pushRelaySettingsIfNeeded()
                self?.reconcileKeepAwake(status.keepAwake)
                self?.adoptRelayWandColor(status.wandDisplayColorIndex)
                let revisionChanged = status.storeRevision != self?.lastCatalogRevision
                let catalogMissing = self?.androidCatalog == nil
                    || self?.androidCatalog?.transmitPresets.isEmpty == true
                if revisionChanged || catalogMissing {
                    self?.refreshAndroidCatalog()
                }
            }
        }
        refreshAndroidLiveFeed(androidBusy: androidBusy)
    }

    /// The Android phone's live feed, always read from the Android link (or the hotspot): the
    /// ESP32 does not scan, so while it transmits the feed still comes from the phone beside it.
    private func refreshAndroidLiveFeed(androidBusy: Bool) {
        if androidBusy { return }
        if relayBackend == .esp32 && !ble.bleCentral.androidGatt.isCommandReady { return }
        remote.fetchLivePackets(central: ble.bleCentral) { [weak self] packets in
            Task { @MainActor in
                self?.androidLivePackets = packets
            }
        }
    }

    /// Settings changed on the iPhone while no Android relay took commands. The relay sends with
    /// its own stored values, so these are given to it on the next link; untouched settings are
    /// never pushed, so the Android keeps its own tuning. Capitalised: kept out of library exports.
    private static let pendingRelaySettingsKey = "MMRelayPendingSettings"

    /// SETTINGS calls this when a TX setting changes with no Android relay linked.
    func noteRelaySettingPending(_ name: String) {
        let defaults = UserDefaults.standard
        var pending: [String] = defaults.stringArray(forKey: Self.pendingRelaySettingsKey) ?? []
        if !pending.contains(name) { pending.append(name) }
        defaults.set(pending, forKey: Self.pendingRelaySettingsKey)
    }

    /// Once per link, sends the settings changed on the iPhone while the relay was away.
    private func pushRelaySettingsIfNeeded() {
        guard relayBackend != .esp32, remoteLinkReady, !relaySettingsPushed else { return }
        relaySettingsPushed = true
        let defaults = UserDefaults.standard
        let pending: [String] = defaults.stringArray(forKey: Self.pendingRelaySettingsKey) ?? []
        if pending.isEmpty { return }
        defaults.removeObject(forKey: Self.pendingRelaySettingsKey)
        for name in pending {
            switch name {
            case "tx_power":
                sendRelaySetting("set_tx_power", ["level": store.getTxPowerLevel()])
            case "tx_interleave":
                sendRelaySetting("set_tx_interleave", ["enabled": store.getTxInterleave()])
            case "show_control_only":
                sendRelaySetting("set_show_control_only", ["enabled": store.getShowControlOnly()])
            case "wakeup_preamble":
                setAndroidWakeupPreamble(store.getWakeupPreambleMs())
            case "command_burst":
                setAndroidCommandBurst(store.getCommandBurstMs())
            case "starlight_burst":
                setAndroidStarlightBurst(store.getStarlightBurstMs())
            default:
                break
            }
        }
    }

    // MARK: - ESP32 chip-side programs

    /// One ESP32 status poll: a real status (firmware 1.2+) is reconciled; three polls in a row
    /// without one on a live link mean older firmware, which answers STATUS with a bare {"ok":true}.
    private func esp32StatusRead(_ status: AndroidRemoteStatus?) {
        if let status {
            esp32StatusMisses = 0
            if esp32FirmwareOutdated { esp32FirmwareOutdated = false }
            noteEsp32RadioSleep(status)
            noteEsp32HubScan(status)
            reconcileEsp32(status)
            return
        }
        // Counted on a finished link only (STATUS found), so a link still being set up is no miss.
        guard relayCommandReady else {
            esp32StatusMisses = 0
            return
        }
        esp32StatusMisses += 1
        if esp32StatusMisses >= 3 && !esp32FirmwareOutdated {
            esp32FirmwareOutdated = true
            statusMessage = "ESP32 firmware is outdated — reflash it (firmware/esp32-transmitter)"
        }
    }

    /// The iPhone is the authority for the ESP32's settings (held in its RAM only), and the chip
    /// for what it runs: settings that differ are pushed once per link, changes made while it was
    /// away go out next, and otherwise the switches follow what the chip reports.
    private func reconcileEsp32(_ s: AndroidRemoteStatus) {
        if !esp32SettingsPushed {
            esp32SettingsPushed = true
            let preambleMs: Int = store.getWakeupPreambleMs()
            if s.wakeupPreambleMs != preambleMs { setAndroidWakeupPreamble(preambleMs) }
            let burstMs: Int = store.getCommandBurstMs()
            if s.commandBurstMs != burstMs { setAndroidCommandBurst(burstMs) }
            let starlightMs: Int = store.getStarlightBurstMs()
            if s.starlightBurstMs != starlightMs { setAndroidStarlightBurst(starlightMs) }
            let level: Int = store.getTxPowerLevel()
            if let reported = s.txPowerLevel, reported != level {
                sendRelaySetting("set_tx_power", ["level": level])
            }
            let interleave: Bool = store.getTxInterleave()
            if let reported = s.txInterleave, reported != interleave {
                sendRelaySetting("set_tx_interleave", ["enabled": interleave])
            }
        }
        if !pendingEsp32Commands.isEmpty || pendingEsp32Playlist != nil {
            let pending = pendingEsp32Commands
            pendingEsp32Commands = []
            let pendingPlaylist = pendingEsp32Playlist
            pendingEsp32Playlist = nil
            keepAwakeChangedAt = Date()
            for item in pending {
                sendEsp32Program(item.action, item.params)
            }
            if let p = pendingPlaylist {
                sendEsp32Playlist(enabled: p.enabled, loop: p.loop, steps: p.steps)
            }
            // This status predates them; the next one shows the result.
            return
        }
        // A status read around the time of a change may predate it.
        if Date().timeIntervalSince(keepAwakeChangedAt) < 4 { return }
        let awake: Bool = s.keepAwake ?? false
        if keepAwakeActive != awake { keepAwakeActive = awake }
        if awake, let hex = s.keepAwakeHex, !hex.isEmpty {
            keepAwakeHex = HexUtils.canonicalHex(hex)
        }
        tx.adoptRelayLoops(
            txOn: s.txLoopEnabled,
            txHex: s.txLoopHex,
            txLabel: s.txLoopLabel,
            txIntervalMs: Int(clamping: s.txLoopIntervalMs),
            wandOn: s.starlightLoopEnabled,
            wandHex: s.starlightLoopHex,
            wandLabel: s.starlightLoopLabel,
            wandIntervalMs: Int(clamping: s.starlightIntervalMs)
        )
        tx.adoptRelayPlaylist(
            on: s.playlistEnabled,
            index: s.playlistIndex,
            label: s.playlistLabel,
            loop: s.playlistLoop
        )
    }

    /// The TX engine changed a loop the ESP32 runs: the chip is told (now, or when it links).
    private func relayLoopChanged(_ loop: TxEngine.RelayLoop, enabled: Bool, hex: String?, label: String, intervalMs: Int) {
        let action: String
        switch loop {
        case .tx: action = "set_tx_loop"
        case .wand: action = "set_starlight_loop"
        }
        var params: [String: Any] = ["enabled": enabled]
        if enabled {
            guard let hex else { return }
            params["hex"] = HexUtils.canonicalHex(hex)
            params["intervalMs"] = intervalMs
            if !label.isEmpty { params["label"] = label }
            // The chip runs one program at a time: a loop ends its keep-awake stream.
            if keepAwakeActive { keepAwakeActive = false }
        }
        keepAwakeChangedAt = Date()
        sendEsp32Program(action, params)
    }

    /// The TX engine changed the playlist the ESP32 runs: the chip is told (now, or when it links).
    /// The push is one `set_playlist` (begin, with the step count) then one `playlist_step` per entry,
    /// in order; the chip starts cycling once it has them all.
    private func relayPlaylistChanged(_ enabled: Bool, loop: Bool, steps: [TxEngine.RelayPlaylistStep]) {
        keepAwakeChangedAt = Date()
        // The chip runs one program at a time: a playlist ends its keep-awake stream.
        if enabled && keepAwakeActive { keepAwakeActive = false }
        guard remoteLinkReady else {
            pendingEsp32Playlist = (enabled: enabled, loop: loop, steps: steps)
            statusMessage = "ESP32 not linked — playlist sent when it links"
            return
        }
        sendEsp32Playlist(enabled: enabled, loop: loop, steps: steps)
    }

    /// Writes the playlist to the ESP32 in order: `set_playlist` then a `playlist_step` per entry.
    /// Each write is queued (no coalescing), so they arrive in sequence for the chip to stage.
    private func sendEsp32Playlist(enabled: Bool, loop: Bool, steps: [TxEngine.RelayPlaylistStep]) {
        let gatt = ble.bleCentral.espGatt
        if !enabled || steps.isEmpty {
            let body: [String: Any] = ["action": "set_playlist", "enabled": false]
            gatt.sendRemoteCommandJson(body, coalesceKind: "set_playlist") { [weak self] json in
                Task { @MainActor in self?.handlePlaylistReply(json, on: false) }
            }
            return
        }
        let total: Int = min(steps.count, EffectPlaylist.limit)
        var begin: [String: Any] = ["action": "set_playlist", "enabled": true, "loop": loop]
        begin["total"] = total
        gatt.sendRemoteCommandJson(begin) { _ in }  // reply read on the last step
        for (i, step) in steps.prefix(total).enumerated() {
            var body: [String: Any] = ["action": "playlist_step", "seq": i, "hex": step.hex, "ms": step.stepMs]
            if !step.label.isEmpty { body["label"] = step.label }
            let isLast: Bool = i == total - 1
            gatt.sendRemoteCommandJson(body) { [weak self] json in
                guard isLast else { return }
                Task { @MainActor in self?.handlePlaylistReply(json, on: true) }
            }
        }
    }

    /// The reply to the last playlist write (STATUS when firmware 1.2+): adopt the chip's programs.
    private func handlePlaylistReply(_ json: [String: Any]?, on: Bool) {
        statusMessage = (json?["ok"] as? Bool == true) ? "ESP32 playlist \(on ? "ON" : "OFF")" : "ESP32 playlist failed"
        if let json, json["running"] != nil {
            let status = AndroidRemoteStatus.parse(json)
            noteRelayPrograms(status)
            guard relayBackend == .esp32 else { standbyRemote = status; return }
            androidRemote = status
            esp32StatusRead(status)
        } else {
            refreshAndroidRemote()
        }
    }

    /// set_tx_loop / set_starlight_loop for the ESP32: the packet itself and its label, no `packetId`.
    private func esp32LoopParams(enabled: Bool, intervalMs: Int?, hex: String?, label: String?) -> [String: Any] {
        var params: [String: Any] = ["enabled": enabled]
        if let hex, !hex.isEmpty { params["hex"] = HexUtils.canonicalHex(hex) }
        if let label, !label.isEmpty { params["label"] = label }
        if let intervalMs { params["intervalMs"] = intervalMs }
        return params
    }

    /// Sends a keep-awake or loop command to the ESP32. While it is not linked the newest command
    /// of each kind waits, and they go out in order on the next link.
    private func sendEsp32Program(_ action: String, _ params: [String: Any]) {
        guard remoteLinkReady else {
            pendingEsp32Commands.removeAll { $0.action == action }
            pendingEsp32Commands.append((action: action, params: params))
            statusMessage = "ESP32 not linked — sent when it links"
            return
        }
        let name: String
        switch action {
        case "keep_awake": name = "keep-awake"
        case "set_tx_loop": name = "TX loop"
        case "set_starlight_loop": name = "wand loop"
        default: name = action
        }
        let on: Bool = params["enabled"] as? Bool ?? false
        var body: [String: Any] = params
        body["action"] = action
        // Each of these sets one state outright, so one still waiting for the link is replaced by
        // a newer one of its kind (quick colour taps while the wand loop runs cost one command).
        // The chip starts at once, before its next status lists the program: ours from now on.
        if on, let hex = params["hex"] as? String, !hex.isEmpty {
            let now: Int64 = RecentTx.nowMs()
            RecentTx.shared.note(hex: hex, nowMs: now, durationMs: 6_000, source: "esp32")
            if action == "set_tx_loop", RecentTx.takesWakeLead(hex) {
                RecentTx.shared.note(hex: PacketBuilder.wakeupPing, nowMs: now, durationMs: 6_000, source: "esp32")
            }
            ble.bleCentral.androidGatt.sendTxNotice(hex: hex, durationMs: 6_000, source: "esp32")
        }
        ble.bleCentral.espGatt.sendRemoteCommandJson(body, coalesceKind: action) { [weak self] json in
            Task { @MainActor in
                guard let self else { return }
                let ok: Bool = json?["ok"] as? Bool == true
                self.statusMessage = ok ? "ESP32 \(name) \(on ? "ON" : "OFF")" : "ESP32 \(action) failed"
                // The reply is read from STATUS: the chip's whole status after this command
                // (firmware 1.2+). Taking it saves a second long read of the link while a loop runs.
                if let json, json["running"] != nil {
                    let status = AndroidRemoteStatus.parse(json)
                    self.noteRelayPrograms(status)
                    // The router may have moved to the Android phone while this was on its way.
                    guard self.relayBackend == .esp32 else {
                        self.standbyRemote = status
                        return
                    }
                    self.androidRemote = status
                    self.esp32StatusRead(status)
                } else {
                    self.refreshAndroidRemote()
                }
            }
        }
    }

    // MARK: - ESP32 board power (firmware 1.5+, docs/POWER_V3.md B11)

    /// SETTINGS → BOARD POWER in both themes: what the section shows for the selected ESP32.
    var esp32PowerSummary: Esp32PowerSummary {
        var out = Esp32PowerSummary()
        guard relayBackend == .esp32 else { return out }
        let linked: Bool = esp32Linked
        // A status counts only while the GATT link is up, as for the telemetry bar's battery token.
        let shown: AndroidRemoteStatus? = relayGattReady ? androidRemote : nil
        if let status = shown, status.proto != nil {
            out.batteryText = status.esp32BatteryText
            out.batteryLow = status.batteryLow && !status.charging
            out.cutoffMv = status.lowCutoffMv
        }
        // Told to power off from here: also in the second or so the board stays linked before it
        // disconnects (it answers every command with "powering off" by then), so no second POWER
        // OFF and no cutoff taps.
        out.cutoffEnabled = linked && !esp32PoweredOff
        // RADIO SLEEP (Heltec V3 builds with modem sleep): as last seen on this link, so a STATUS
        // without its diagnostics keeps the row. While the board restarts for a change made here,
        // the new choice stays up (dimmed) with the restart note until the board links again.
        let reported: Bool = (shown?.proto ?? 0) >= Esp32PowerCopy.minProto
        if let setting = esp32RadioSleep, reported || esp32RadioSleepRestarting {
            out.radioSleep = setting
            out.radioSleepEnabled = linked && !esp32PoweredOff && !firmware.isBusy && !esp32RadioSleepRestarting
            if esp32RadioSleepRestarting {
                out.radioSleepNote = Esp32PowerCopy.radioSleepRestartingNote
            } else {
                out.radioSleepNote = Esp32PowerCopy.radioSleepNote(setting, active: esp32RadioSleepActive)
                out.radioSleepNoteIsWarning = setting == Esp32PowerCopy.radioSleepOffByBoard
            }
        }
        // HUB SCANNER (2.1 images with the scanner): as last seen on this link; it applies at once,
        // so it has no restart window.
        if let on = esp32HubScan, linked {
            out.hubScan = on
            out.hubScanEnabled = !esp32PoweredOff && !firmware.isBusy && !esp32RadioSleepRestarting
            out.hubScanNote = Esp32PowerCopy.hubScanNote(on, learned: esp32HubLearned)
        }
        guard linked, !esp32PoweredOff else {
            if esp32PoweredOff {
                out.note = Esp32PowerCopy.poweredOffNote
                out.noteIsWarning = true
            } else if !esp32RadioSleepRestarting {
                // Restarting for RADIO SLEEP: the row's own note says so.
                out.note = Esp32PowerCopy.notLinkedNote
            }
            return out
        }
        guard let status = shown, let proto = status.proto else {
            out.note = esp32FirmwareOutdated ? Esp32PowerCopy.needsFirmwareNote : Esp32PowerCopy.readingNote
            return out
        }
        if proto >= Esp32PowerCopy.minProto {
            out.canPowerOff = true
        } else {
            out.note = Esp32PowerCopy.needsFirmwareNote
        }
        return out
    }

    /// The board's low-battery cutoff: 0 = off, or 3200 / 3300 / 3400 mV (`set_low_cutoff`). The
    /// board keeps it in its own flash and is the authority for it, so nothing is pushed on link
    /// and a change made while it is not linked is not kept for later.
    func setEsp32LowCutoff(_ mv: Int) {
        guard esp32Linked else {
            statusMessage = "ESP32 not linked — link it to change its cutoff"
            return
        }
        // The relay link takes no commands while a firmware update runs (BOARD FIRMWARE).
        guard !firmware.isBusy else {
            statusMessage = "ESP32 is receiving a firmware update — change its cutoff when it is done"
            return
        }
        let body: [String: Any] = ["action": "set_low_cutoff", "mv": mv]
        ble.bleCentral.espGatt.sendRemoteCommandJson(body, coalesceKind: "set_low_cutoff") { [weak self] json in
            Task { @MainActor in
                guard let self else { return }
                guard let json else {
                    self.statusMessage = "ESP32 cutoff not sent — try again"
                    return
                }
                let ok: Bool = json["ok"] as? Bool == true
                if ok {
                    self.statusMessage = mv == 0
                        ? "ESP32 low-battery cutoff OFF"
                        : "ESP32 low-battery cutoff " + String(format: "%.2fV", Double(mv) / 1000.0)
                } else {
                    self.statusMessage = "ESP32 cutoff failed: " + (json["error"] as? String ?? "no reply")
                }
                // The reply is the chip's whole status; it can be read before the board's loop has
                // applied the change, so an accepted value is shown at once and read again shortly.
                if json["running"] != nil {
                    var status = AndroidRemoteStatus.parse(json)
                    if ok && status.lowCutoffMv != nil { status.lowCutoffMv = mv }
                    self.androidRemote = status
                    self.esp32StatusRead(status)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.refreshAndroidRemote()
                }
            }
        }
    }

    /// RADIO SLEEP (asked to confirm first): the Heltec V3's Bluetooth modem sleep on or off
    /// (`set_radio_sleep`). The board keeps it in its own flash and applies it only at boot, so it
    /// restarts about a second after taking a change its radio is not running yet (a running
    /// program stops); the link drops and comes back by itself. As for the cutoff, nothing is
    /// pushed on link and a change made while it is not linked is not kept for later.
    func setEsp32RadioSleep(_ enabled: Bool) {
        guard esp32Linked else {
            statusMessage = "ESP32 not linked — link it to change its radio sleep"
            return
        }
        // The relay link takes no commands while a firmware update runs (BOARD FIRMWARE).
        guard !firmware.isBusy else {
            statusMessage = "ESP32 is receiving a firmware update — change its radio sleep when it is done"
            return
        }
        guard !esp32PoweredOff else {
            statusMessage = "ESP32 is powering off"
            return
        }
        guard !esp32RadioSleepRestarting else {
            statusMessage = "ESP32 is restarting — change its radio sleep once it has linked again"
            return
        }
        let body: [String: Any] = ["action": "set_radio_sleep", "enabled": enabled]
        ble.bleCentral.espGatt.sendRemoteCommandJson(body, coalesceKind: "set_radio_sleep") { [weak self] json in
            Task { @MainActor in
                guard let self else { return }
                guard let json else {
                    self.statusMessage = "ESP32 radio sleep not sent — try again"
                    return
                }
                let ok: Bool = json["ok"] as? Bool == true
                // The reply is the chip's whole status from before the change (it applies at boot);
                // it still says whether modem sleep runs now, which decides the restart below.
                if json["running"] != nil {
                    let status = AndroidRemoteStatus.parse(json)
                    self.androidRemote = status
                    self.esp32StatusRead(status)
                }
                if ok {
                    self.esp32RadioSleepAccepted(enabled)
                } else {
                    let error: String = json["error"] as? String ?? "no reply"
                    switch error {
                    case "busy":
                        self.statusMessage = "ESP32 is receiving a firmware update — change its radio sleep when it is done"
                    case "unsupported", "unknown action":
                        // No such setting on this board (or firmware from before it): the row goes.
                        self.esp32RadioSleepUnsupported = true
                        self.esp32RadioSleep = nil
                        self.statusMessage = "ESP32 has no radio sleep setting"
                    default:
                        self.statusMessage = "ESP32 radio sleep failed: " + error
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.refreshAndroidRemote()
                }
            }
        }
    }

    /// An accepted RADIO SLEEP change is shown at once. When the radio has to change, the board
    /// restarts to apply it: until it links again, or 15 s pass, the row stays on the new choice
    /// (dimmed) with the restart note, and the link loss is not read as the board being off.
    private func esp32RadioSleepAccepted(_ enabled: Bool) {
        esp32RadioSleep = enabled ? Esp32PowerCopy.radioSleepOn : 0
        let state: String = enabled ? "ON" : "OFF"
        guard enabled != esp32RadioSleepActive else {
            // The newest choice wins: an earlier one coalesced into this command expected a restart.
            endEsp32RadioSleepRestart()
            statusMessage = "ESP32 radio sleep " + state
            return
        }
        statusMessage = "ESP32 radio sleep " + state + " — the board restarts to apply it"
        esp32RadioSleepRestarting = true
        esp32RadioSleepRestartLast = androidRemote
        esp32RadioSleepRestartTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.esp32RadioSleepRestartTimedOut()
        }
        esp32RadioSleepRestartTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Esp32PowerCopy.radioSleepRestartSeconds, execute: timeout)
    }

    /// RADIO SLEEP from one STATUS: `radioSleep` (0 / 2) while the setting is off, else on while
    /// `btSleep` shows modem sleep running. Both are diagnostics a full STATUS leaves out, so one
    /// with neither keeps what this link showed last. While the board restarts for a change made
    /// here, that change stands (a STATUS from before it may still be on its way).
    private func noteEsp32RadioSleep(_ s: AndroidRemoteStatus) {
        if esp32RadioSleepUnsupported || esp32RadioSleepRestarting { return }
        let setting: Int
        if let off = s.radioSleep {
            setting = off
        } else if s.btModemSleep {
            // `radioSleep` follows `btSleep` and is dropped first at the size limit (a loop with a
            // long packet): with modem sleep still running, an OFF seen on this link stays.
            if esp32RadioSleepActive, let last = esp32RadioSleep, last != Esp32PowerCopy.radioSleepOn { return }
            setting = Esp32PowerCopy.radioSleepOn
        } else {
            return
        }
        esp32RadioSleepActive = s.btModemSleep
        if esp32RadioSleep != setting { esp32RadioSleep = setting }
    }

    /// HUB SCANNER (firmware 2.1 images with the scanner): turns on or off the board's scanner
    /// that adds new MagicBand patterns it hears in the park to the hub library
    /// (`{"action":"set_hub_scan","enabled":…}`). The board keeps it in its own flash and applies it
    /// at once; nothing is pushed on link and a change made while not linked is not kept.
    func setEsp32HubScan(_ enabled: Bool) {
        guard esp32Linked else {
            statusMessage = "ESP32 not linked — link it to change its hub scanner"
            return
        }
        guard !firmware.isBusy else {
            statusMessage = "ESP32 is receiving a firmware update — change its hub scanner when it is done"
            return
        }
        guard !esp32PoweredOff else {
            statusMessage = "ESP32 is powering off"
            return
        }
        let body: [String: Any] = ["action": "set_hub_scan", "enabled": enabled]
        ble.bleCentral.espGatt.sendRemoteCommandJson(body, coalesceKind: "set_hub_scan") { [weak self] json in
            Task { @MainActor in
                guard let self else { return }
                guard let json else {
                    self.statusMessage = "ESP32 hub scanner not sent — try again"
                    return
                }
                if json["running"] != nil {
                    let status = AndroidRemoteStatus.parse(json)
                    self.androidRemote = status
                    self.esp32StatusRead(status)
                }
                if json["ok"] as? Bool == true {
                    self.esp32HubScan = enabled
                    self.statusMessage = "ESP32 hub scanner " + (enabled ? "ON" : "OFF")
                } else {
                    let error: String = json["error"] as? String ?? "no reply"
                    switch error {
                    case "busy":
                        self.statusMessage = "ESP32 is receiving a firmware update — change its hub scanner when it is done"
                    case "unsupported", "unknown action":
                        // An image without the scanner (before 2.1): the row goes.
                        self.esp32HubScanUnsupported = true
                        self.esp32HubScan = nil
                        self.esp32HubLearned = nil
                        self.statusMessage = "ESP32 has no hub scanner (needs firmware 2.1)"
                    default:
                        self.statusMessage = "ESP32 hub scanner failed: " + error
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.refreshAndroidRemote()
                }
            }
        }
    }

    /// HUB SCANNER from one STATUS: the keys come only from images that have the scanner, so a
    /// STATUS without them keeps what this link showed last (a full STATUS can drop diagnostics).
    private func noteEsp32HubScan(_ s: AndroidRemoteStatus) {
        if esp32HubScanUnsupported { return }
        if let on = s.hubScan, esp32HubScan != on { esp32HubScan = on }
        if let n = s.hubLearned, esp32HubLearned != n { esp32HubLearned = n }
    }

    /// A new link, or another backend: HUB SCANNER is read again from this link's STATUS.
    private func resetEsp32HubScan() {
        if esp32HubScan != nil { esp32HubScan = nil }
        if esp32HubLearned != nil { esp32HubLearned = nil }
        esp32HubScanUnsupported = false
    }

    /// A new link, or another backend: RADIO SLEEP is read again, and a restart for it is over.
    private func resetEsp32RadioSleep() {
        if esp32RadioSleep != nil { esp32RadioSleep = nil }
        esp32RadioSleepActive = false
        esp32RadioSleepUnsupported = false
        endEsp32RadioSleepRestart()
    }

    private func endEsp32RadioSleepRestart() {
        esp32RadioSleepRestartTimeout?.cancel()
        esp32RadioSleepRestartTimeout = nil
        esp32RadioSleepRestartLast = nil
        if esp32RadioSleepRestarting { esp32RadioSleepRestarting = false }
    }

    /// The board has not linked again in time: its link loss is read as any other now, from its
    /// last status before the restart (a low battery there most likely turned it off).
    private func esp32RadioSleepRestartTimedOut() {
        let last: AndroidRemoteStatus? = esp32RadioSleepRestartLast
        endEsp32RadioSleepRestart()
        if !relayGattReady { noteEsp32LinkLost(last) }
    }

    /// POWER OFF (asked to confirm first): the board answers, then disconnects and goes into deep
    /// sleep; only RST (EN on a DevKit) turns it on again. Firmware 1.5+, both boards.
    func powerOffEsp32() {
        guard esp32Linked else {
            statusMessage = "ESP32 not linked"
            return
        }
        // The relay link takes no commands while a firmware update runs: the command would never
        // be sent, and "no reply" would read as if the board might have turned off.
        guard !firmware.isBusy else {
            statusMessage = "ESP32 is receiving a firmware update — power it off when it is done"
            return
        }
        let body: [String: Any] = ["action": "power_off", "confirm": true]
        ble.bleCentral.espGatt.sendRemoteCommandJson(body) { [weak self] json in
            Task { @MainActor in
                guard let self else { return }
                guard let json else {
                    self.statusMessage = "ESP32 power off: no reply — if its LED has stopped, it is off"
                    return
                }
                if json["ok"] as? Bool == true {
                    // Off: whatever it ran has stopped, and the router leaves it.
                    RecentTx.shared.setStanding(source: "esp32", hexes: [], nowMs: RecentTx.nowMs())
                    self.esp32StandingHexes = []
                    self.esp32PoweredOff = true
                    // Taken in the second before a RADIO SLEEP restart: the board turns off instead.
                    self.endEsp32RadioSleepRestart()
                    self.statusMessage = "ESP32 powering off — press RST on the board to turn it on"
                    return
                }
                let error: String = json["error"] as? String ?? "no reply"
                switch error {
                case "busy":
                    self.statusMessage = "ESP32 is receiving a firmware update — power it off when it is done"
                case "powering off":
                    self.esp32PoweredOff = true
                    self.endEsp32RadioSleepRestart()
                    self.statusMessage = "ESP32 is already powering off"
                default:
                    self.statusMessage = "ESP32 power off failed: " + error
                }
            }
        }
    }

    /// The ESP32's link went down. With a low battery in its last status the board has most likely
    /// turned itself off at its cutoff (one told to power off from here, or restarting after a
    /// firmware update or for RADIO SLEEP, is not reported as that). `saved`: the last status, when
    /// androidRemote no longer holds it.
    private func noteEsp32LinkLost(_ saved: AndroidRemoteStatus? = nil) {
        guard relayBackend == .esp32, !esp32PoweredOff, !firmware.isBusy, !esp32RadioSleepRestarting,
              let last = saved ?? androidRemote, last.batteryLow, !last.charging else { return }
        statusMessage = "ESP32 off: battery low — charge it, then press RST"
    }

    /// `force` (LINK → Refresh) skips the wait between re-syncs.
    func refreshAndroidCatalog(force: Bool = false) {
        // The ESP32 hosts no catalog, so never try to pull one over it — that would just fail and
        // spin. Rely on the persisted cache (synced once from Android) instead.
        // While the ESP32 transmits, the library still syncs over the Android link beside it.
        if relayBackend == .esp32 {
            guard ble.bleCentral.androidGatt.isCommandReady else { return }
        } else {
            guard relayCommandReady || relayCatalogReady else { return }
        }
        guard !catalogFetchInFlight else { return }
        guard Date() >= catalogSyncCooldownUntil else { return }
        // A scanning relay changes its library every few seconds. With a catalog in hand,
        // re-syncs wait a minute and the local scan keeps running during them.
        let haveCatalog: Bool = !(androidCatalog?.transmitPresets.isEmpty ?? true)
        let sinceLastSync: TimeInterval = Date().timeIntervalSince(lastCatalogSyncAt)
        if !force && haveCatalog && sinceLastSync < 60 { return }
        catalogSyncToken += 1
        let token: Int = catalogSyncToken
        catalogFetchInFlight = true
        isCatalogSyncInFlight = true
        catalogSyncDiagnostic = "starting…"
        let pauseScanForSync: Bool = wantsLocalScan && !haveCatalog
        if pauseScanForSync {
            ble.updateModes(recording: false, auto: false, listening: false)
        }
        catalogFetchTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.catalogSyncToken == token, self.catalogFetchInFlight else { return }
            // The chunk transfer cannot be cancelled: its late result is ignored (new token), and
            // the cooldown keeps the next poll from queueing a second transfer behind it.
            self.catalogSyncToken += 1
            self.catalogSyncCooldownUntil = Date().addingTimeInterval(30)
            self.catalogFetchInFlight = false
            self.isCatalogSyncInFlight = false
            if pauseScanForSync {
                self.syncBleListenModes()
            }
            if self.androidCatalog == nil {
                self.catalogSyncDiagnostic = "timed out"
                self.statusMessage = "Catalog sync timed out (\(self.catalogSyncDiagnostic)) — LINK → Refresh"
            }
        }
        catalogFetchTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: timeout)
        remote.fetchCatalog(central: ble.bleCentral, previousCatalog: androidCatalog, onDiagnostic: { [weak self] msg in
            Task { @MainActor in self?.catalogSyncDiagnostic = msg }
        }) { [weak self] catalog in
            Task { @MainActor in
                // A sync that timed out changes nothing: no timer, no scan, no flags.
                guard let self, self.catalogSyncToken == token else { return }
                timeout.cancel()
                if pauseScanForSync {
                    self.syncBleListenModes()
                }
                defer {
                    self.catalogFetchInFlight = false
                    self.isCatalogSyncInFlight = false
                }
                guard let catalog, !catalog.transmitPresets.isEmpty else {
                    self.catalogSyncCooldownUntil = Date().addingTimeInterval(30)
                    if self.androidCatalog == nil {
                        let detail: String = self.catalogSyncDiagnostic
                        self.statusMessage = "Catalog sync failed (\(detail)) — LINK → Refresh"
                    }
                    return
                }
                self.catalogSyncCooldownUntil = .distantPast
                self.lastCatalogSyncAt = Date()
                self.catalogSyncDiagnostic = "ok · \(catalog.transmitPresets.count) TX"
                self.applyAndroidCatalogFromParsed(catalog)
            }
        }
    }

    private var relayCatalogReady: Bool {
        ble.bleCentral.androidGatt.isCatalogReady
    }

    private func applyAndroidCatalog(_ json: [String: Any]?) {
        guard let json, let catalog = AndroidRemoteCatalog.parse(json), !catalog.transmitPresets.isEmpty else { return }
        applyAndroidCatalogFromParsed(catalog)
    }

    private     func applyAndroidCatalogFromParsed(_ catalog: AndroidRemoteCatalog) {
        androidCatalog = catalog
        // The Android phone's revision, whichever link transmits (the ESP32 has none).
        if let rev = androidLinkStatus?.storeRevision, rev >= 0 {
            lastCatalogRevision = rev
        }
        if androidLabHex.isEmpty {
            androidLabHex = "8301CC03000100"
        }
        persistCatalog(catalog, revision: lastCatalogRevision)
        statusMessage = "Android library synced (\(catalog.transmitPresets.count) TX, \(catalog.wandColors.count) wand, \(catalog.autoRules.count) auto)"
    }

    // MARK: - Catalog persistence
    //
    // Save the synced library (known presets + wand colors, NOT raw/unknown) to disk so the
    // phone doesn't re-pull it over BLE every launch. This is what makes an ESP32-only setup
    // usable: the ESP32 has no catalog, so we sync once from Android, then reuse the cache.

    private let catalogCacheKey = "android_catalog_cache_v2"

    private func persistCatalog(_ catalog: AndroidRemoteCatalog, revision: Int) {
        var trimmed = catalog
        // Keep only known packets — drop raw/unknown so the saved library stays clean.
        trimmed.transmitPresets = catalog.transmitPresets.filter { !isRawOrUnknown($0) }
        trimmed.wandColors = catalog.wandColors.filter { !isRawOrUnknown($0) }
        let payload = CachedCatalog(catalog: trimmed, revision: revision)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        UserDefaults.standard.set(data, forKey: catalogCacheKey)
    }

    private func loadCachedCatalog() {
        guard androidCatalog == nil,
              let data = UserDefaults.standard.data(forKey: catalogCacheKey),
              let payload = try? JSONDecoder().decode(CachedCatalog.self, from: data),
              !payload.catalog.transmitPresets.isEmpty || !payload.catalog.wandColors.isEmpty
        else { return }
        androidCatalog = payload.catalog
        lastCatalogRevision = payload.revision
    }

    private func isRawOrUnknown(_ p: AndroidRemotePreset) -> Bool {
        p.category.uppercased() == "UNKNOWN" || p.typeInfo.lowercased() == "raw"
    }

    private struct CachedCatalog: Codable {
        let catalog: AndroidRemoteCatalog
        let revision: Int
    }

    func refreshAndroidAutoFromRemote() {
        refreshAndroidRemote()
        refreshAndroidCatalog()
    }

    func mbleTapAndroid(tokenHex: String, durationMs: Int = 5000) {
        let via: String = relayBackend == .esp32 ? "ESP32" : "Android"
        remote.sendCommand("mble_tap", params: ["token": tokenHex, "durationMs": durationMs], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "MBLE tap ADV via \(via)" : "MBLE tap failed"
            }
        }
    }

    func setAndroidScan(_ enabled: Bool) {
        guard relayBackend != .esp32 else {
            statusMessage = "The ESP32 does not scan"
            return
        }
        remote.sendCommand("set_scan", params: ["enabled": enabled], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Android scan \(enabled ? "ON" : "OFF")" : "Scan command failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    /// Keep-awake runs on the relay (Android or ESP32): it streams a wake/control ping there (the
    /// Android relay keeps scanning meanwhile); a send goes out for the command interval with no preamble, then the
    /// pings resume. iOS can't broadcast manufacturer data itself.
    @Published var keepAwakeActive = false

    func setKeepAwake(_ enabled: Bool, hex: String = PacketBuilder.wakeupPing) {
        let turningOn: Bool = enabled && !keepAwakeActive
        keepAwakeActive = enabled
        keepAwakeChangedAt = Date()
        if turningOn {
            // One transmit loop at a time: the others would fight keep-awake for the radio.
            if tx.randomShowEnabled { tx.setRandomShow(enabled: false, intervalMs: nil) }
            if tx.txLoopEnabled { tx.setTxLoop(enabled: false, packetId: nil, intervalMs: nil) }
            if tx.starlightLoopEnabled { tx.setStarlightLoop(enabled: false, packetId: nil, intervalMs: nil) }
            if tx.playlistEnabled { tx.setPlaylist(enabled: false) }
        }
        let pingHex = HexUtils.canonicalHex(hex)
        // The relay keeps its earlier ping when it is given one too short to be a packet.
        if pingHex.count >= 8 { keepAwakeHex = pingHex }
        refreshOwnStanding()
        updateBackgroundKeepAlive()
        if relayBackend == .esp32 {
            // The ESP32 streams by itself, through phone disconnects; a refused command is put
            // right by the next status read.
            sendEsp32Program("keep_awake", ["enabled": enabled, "hex": pingHex])
            return
        }
        remote.sendCommand("keep_awake", params: ["enabled": enabled, "hex": pingHex], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                if !ok { self?.keepAwakeActive = !enabled }
                self?.statusMessage = ok ? (enabled ? "Keeping band awake" : "Keep-awake off") : "Keep-awake command failed"
            }
        }
    }

    /// The switch follows what the relay reports, so it is right after a relaunch or when the
    /// relay dropped keep-awake by itself. A status read around the time of a tap may predate
    /// it and is ignored.
    private func reconcileKeepAwake(_ reported: Bool?) {
        guard let reported else { return }
        if Date().timeIntervalSince(keepAwakeChangedAt) < 4 { return }
        if keepAwakeActive != reported {
            keepAwakeActive = reported
        }
    }

    func transmitAndroidHex(_ hex: String) {
        if let idx = starlightDisplayIndex(for: hex) {
            applyWandDisplayColorIndex(idx)
        }
        noteCommandedSend(hex)
        remote.sendCommand("transmit", params: ["hex": HexUtils.canonicalHex(hex)], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "TX → Android" : "Android TX failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    func transmitAndroidWandColor(_ preset: AndroidRemotePreset, intervalMs: Int? = nil) {
        let colorIdx = MagicClassifier.starlightColorIndex(preset.hex) & 0x1F
        applyWandDisplayColorIndex(colorIdx)

        if androidRemote?.starlightLoopEnabled == true {
            setAndroidStarlightLoop(
                enabled: true,
                packetId: preset.id,
                intervalMs: intervalMs ?? Int(androidRemote?.starlightIntervalMs ?? 3000),
                hex: preset.hex,
                label: preset.label
            )
            return
        }

        noteCommandedSend(preset.hex)
        remote.sendCommand("transmit", params: ["hex": HexUtils.canonicalHex(preset.hex)], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Wand TX → Android" : "Android TX failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    private func starlightDisplayIndex(for hex: String) -> Int? {
        guard HexUtils.isStarlightPacket(hex) else { return nil }
        return MagicClassifier.starlightColorIndex(hex) & 0x1F
    }

    private func applyWandDisplayColorIndex(_ index: Int) {
        let idx = index & 0x1F
        wandDisplayColorIndex = idx
        if var remote = androidRemote {
            remote.wandDisplayColorIndex = idx
            androidRemote = remote
        }
    }

    func interrogateAndroid() {
        remote.sendCommand("interrogate", central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Interrogate sent" : "Interrogate failed"
            }
        }
    }

    /// `hex` / `label` are for the ESP32, which has no library: it gets the packet, never a `packetId`.
    func setAndroidStarlightLoop(
        enabled: Bool,
        packetId: Int64? = nil,
        intervalMs: Int? = nil,
        hex: String? = nil,
        label: String? = nil
    ) {
        if relayBackend == .esp32 {
            sendEsp32Program("set_starlight_loop", esp32LoopParams(enabled: enabled, intervalMs: intervalMs, hex: hex, label: label))
            return
        }
        var params: [String: Any] = ["enabled": enabled]
        if let packetId { params["packetId"] = packetId }
        if let intervalMs { params["intervalMs"] = intervalMs }
        remote.sendCommand("set_starlight_loop", params: params, central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Wand loop \(enabled ? "ON" : "OFF")" : "Wand loop failed"
                self?.refreshAndroidRemote()
                self?.refreshAndroidCatalog()
            }
        }
    }

    func setAndroidTxLoop(
        enabled: Bool,
        packetId: Int64? = nil,
        intervalMs: Int? = nil,
        hex: String? = nil,
        label: String? = nil
    ) {
        if relayBackend == .esp32 {
            sendEsp32Program("set_tx_loop", esp32LoopParams(enabled: enabled, intervalMs: intervalMs, hex: hex, label: label))
            return
        }
        var params: [String: Any] = ["enabled": enabled]
        if let packetId { params["packetId"] = packetId }
        if let intervalMs { params["intervalMs"] = intervalMs }
        remote.sendCommand("set_tx_loop", params: params, central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "TX loop \(enabled ? "ON" : "OFF")" : "TX loop failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    func setAndroidWakeupPreamble(_ ms: Int) {
        remote.sendCommand("set_wakeup_preamble", params: ["ms": ms], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Preamble \(ms)ms" : "Preamble failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    func setAndroidCommandBurst(_ ms: Int) {
        remote.sendCommand("set_command_burst", params: ["ms": ms], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Command burst \(ms)ms" : "Burst failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    func setAndroidStarlightBurst(_ ms: Int) {
        remote.sendCommand("set_starlight_burst", params: ["ms": ms], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Starlight burst \(ms)ms" : "Starlight burst failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    /// Sends one settings command to the linked Android relay, which applies it to its own radio
    /// or scan filter (`set_tx_power {level}`, `set_tx_interleave {enabled}`,
    /// `set_show_control_only {enabled}`).
    func sendRelaySetting(_ action: String, _ params: [String: Any]) {
        remote.sendCommand(action, params: params, central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Relay \(action) OK" : "Relay \(action) failed"
                if ok { self?.refreshAndroidRemote() }
            }
        }
    }

    func saveAndroidCustomPreset(label: String, hex: String) {
        let canonical = HexUtils.canonicalHex(hex)
        remote.sendCommand(
            "save_custom_preset",
            params: ["label": label, "hex": canonical],
            central: ble.bleCentral
        ) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Added to Android TX library" : "Save to TX failed"
                if ok { self?.refreshAndroidCatalog() }
            }
        }
    }

    func removeAndroidRawLive(timestampMs: Int64, hex: String) {
        remote.sendCommand(
            "remove_raw_live",
            params: ["timestampMs": timestampMs, "hex": hex],
            central: ble.bleCentral
        ) { [weak self] ok in
            Task { @MainActor in
                if ok {
                    self?.androidLivePackets.removeAll { $0.timestampMs == timestampMs && $0.hex == hex }
                }
                self?.refreshAndroidRemote()
            }
        }
    }

    func removeAndroidUniqueLive(dedupeKey: String) {
        remote.sendCommand("remove_live", params: ["dedupeKey": dedupeKey], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                if ok {
                    self?.androidLivePackets.removeAll { $0.dedupeKey == dedupeKey }
                }
                self?.refreshAndroidRemote()
            }
        }
    }

    func loadAndroidLabHex(_ hex: String) {
        androidLabHex = HexUtils.canonicalHex(hex)
    }

    var androidUniqueLivePackets: [AndroidRemotePacket] {
        LivePacketSort.groupedLiveUnique(androidLivePackets)
    }

    func deleteAndroidWandColor(_ packetId: Int64) {
        remote.sendCommand("delete_wand_color", params: ["packetId": packetId], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Wand color deleted" : "Delete failed"
                self?.refreshAndroidRemote()
                self?.refreshAndroidCatalog()
            }
        }
    }

    func clearAndroidWandLibrary() {
        remote.sendCommand("clear_wand_library", central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Wand library cleared" : "Clear failed"
                self?.refreshAndroidRemote()
                self?.refreshAndroidCatalog()
            }
        }
    }

    func setAndroidAutoRuleEnabled(_ ruleId: Int64, enabled: Bool) {
        remote.sendCommand("set_auto_rule", params: ["ruleId": ruleId, "enabled": enabled], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Rule updated" : "Rule update failed"
                self?.refreshAndroidCatalog()
            }
        }
    }

    func deleteAndroidAutoRule(_ ruleId: Int64) {
        remote.sendCommand("delete_auto_rule", params: ["ruleId": ruleId], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Rule deleted" : "Delete failed"
                self?.refreshAndroidCatalog()
            }
        }
    }

    func setAndroidAuto(_ enabled: Bool) {
        guard relayBackend != .esp32 else {
            statusMessage = "The ESP32 does not scan"
            return
        }
        remote.sendCommand("set_auto", params: ["enabled": enabled], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Android auto \(enabled ? "ON" : "OFF")" : "Android auto command failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    func setAndroidRecording(_ enabled: Bool) {
        guard relayBackend != .esp32 else {
            statusMessage = "The ESP32 does not scan"
            return
        }
        remote.sendCommand("set_recording", params: ["enabled": enabled], central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Android log \(enabled ? "REC" : "OFF")" : "Android log command failed"
                self?.refreshAndroidRemote()
            }
        }
    }

    func clearAndroidLive() {
        remote.sendCommand("clear_live", central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Android RX cleared" : "Clear failed"
                if ok { self?.androidLivePackets = [] }
                self?.refreshAndroidRemote()
            }
        }
    }

    func applyPairing(_ info: AndroidPairingInfo) {
        setRelayBackend(.androidWifi)
        saveAndroidRelayIP(info.ip.isEmpty ? "192.168.43.1" : info.ip)
        RelaySettings.androidRelayPort = info.port
        statusMessage = "Joining \(info.ssid)…"
        WiFiJoiner.join(ssid: info.ssid, password: info.password) { [weak self] msg in
            self?.statusMessage = msg
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self?.refreshAndroidRemote()
                self?.refreshAndroidCatalog()
                self?.refreshRelayStatus()
            }
        }
    }

    func fetchAndroidPairing(central: BleCentral? = nil) {
        let c = central ?? ble.bleCentral
        remote.fetchPairing(central: c) { [weak self] info in
            Task { @MainActor in
                guard let info else {
                    self?.statusMessage = "Pairing info unavailable"
                    return
                }
                self?.applyPairing(info)
            }
        }
    }

    func vibrateAndroid() {
        remote.sendCommand("vibrate", central: ble.bleCentral) { [weak self] ok in
            Task { @MainActor in
                self?.statusMessage = ok ? "Vibrate sent to Android" : "Vibrate failed"
            }
        }
    }
}

// MARK: - ESP32 board power

/// SETTINGS → BOARD POWER (docs/POWER_V3.md B11), drawn the same way by both themes.
struct Esp32PowerSummary: Equatable {
    /// esp32BatteryText ("LOW · 8% · …"), or nil without a battery reading.
    var batteryText: String? = nil
    /// The board warns of a low battery (shown amber / ALARM).
    var batteryLow: Bool = false
    /// The board's low-battery cutoff in mV (0 = off); nil when it has none to set (the classic
    /// ESP32, or firmware before 1.5). The chips are shown only with one.
    var cutoffMv: Int? = nil
    /// The chips take taps (the board is linked); otherwise they are drawn dimmed.
    var cutoffEnabled: Bool = false
    /// RADIO SLEEP, the Heltec V3's Bluetooth modem sleep (firmware 1.5+ builds with it): 1 = on,
    /// 0 = turned off from an app, 2 = turned off by the board; nil hides the row (no such setting,
    /// none reported on this link yet, or the board is not linked).
    var radioSleep: Int? = nil
    /// The RADIO SLEEP chips take taps: linked, not powering off, no firmware update and no restart
    /// for RADIO SLEEP running; otherwise they are drawn dimmed.
    var radioSleepEnabled: Bool = false
    /// The line under the RADIO SLEEP chips ("" for none): the saving, off, off by the board, restarting.
    var radioSleepNote: String = ""
    /// The RADIO SLEEP note is a warning (the board turned it off itself).
    var radioSleepNoteIsWarning: Bool = false
    /// HUB SCANNER (firmware 2.1 images with the scanner): on / off; nil hides the row.
    var hubScan: Bool? = nil
    /// The HUB SCANNER chips take taps (not powering off, no firmware update, no restart running).
    var hubScanEnabled: Bool = false
    /// The line under the HUB SCANNER chips: what it does and how many it has learned since boot.
    var hubScanNote: String = ""
    /// POWER OFF is offered: linked, relay protocol 3 (firmware 1.5) or newer.
    var canPowerOff: Bool = false
    /// The line under the section ("" for none): powered off, not linked, reading, needs 1.5.
    var note: String = ""
    /// The note is a warning (amber / highlight), not a dim hint.
    var noteIsWarning: Bool = false
}

/// The BOARD POWER texts and the cutoff and RADIO SLEEP choices, shared by both themes.
enum Esp32PowerCopy {
    /// Relay protocol 3 (firmware 1.5) added power_off and set_low_cutoff.
    static let minProto: Int = 3
    /// OFF and the board's three cutoff levels, in mV, as the chips list them.
    static let cutoffOptionsMv: [Int] = [0, 3200, 3300, 3400]
    static let cutoffLabels: [String] = ["OFF", "3.20V", "3.30V", "3.40V"]
    static let cutoffTitle: String = "LOW-BATTERY CUTOFF"
    static let cutoffCaption: String = "Turns the board off at this voltage (about 5 / 10 / 18 % left) so the battery is never run flat. Press RST on the board to turn it on again after charging."
    static let powerOffLabel: String = "POWER OFF"
    static let powerOffTitle: String = "Power off the ESP32?"
    static let powerOffMessage: String = "It stops transmitting and disconnects. Press RST (EN on a DevKit) on the board to turn it on again. It still charges while off."
    static let poweredOffNote: String = "POWERED OFF — PRESS RST ON THE BOARD"
    static let notLinkedNote: String = "Link the ESP32 to change its low-battery cutoff or turn it off."
    static let readingNote: String = "Reading the board's status…"
    static let needsFirmwareNote: String = "Needs board firmware 1.5 — update it in BOARD FIRMWARE."

    /// The chip index for a cutoff in mV, or nil for a value the chips do not list.
    static func cutoffIndex(_ mv: Int) -> Int? {
        return cutoffOptionsMv.firstIndex(of: mv)
    }

    /// RADIO SLEEP (`set_radio_sleep`, Heltec V3): ON and OFF, as the chips list them.
    static let radioSleepLabels: [String] = ["ON", "OFF"]
    /// HUB SCANNER (`set_hub_scan`, firmware 2.1): ON and OFF, as the chips list them.
    static let hubScanLabels: [String] = ["ON", "OFF"]
    static let hubScanTitle: String = "HUB SCANNER"
    static func hubScanIndex(_ on: Bool) -> Int { on ? 0 : 1 }
    static func hubScanEnabled(index: Int) -> Bool { index == 0 }
    /// "Adds new MagicBand patterns it hears to the hub. 3 learned since the board started."
    static func hubScanNote(_ on: Bool, learned: Int?) -> String {
        var text: String = on ? "Adds new MagicBand patterns it hears to the hub." : "Off. The board does not add what it hears to the hub."
        if let n = learned {
            text += " \(n) learned since the board started."
        }
        return text
    }
    static let radioSleepTitle: String = "RADIO SLEEP"
    /// The setting values in Esp32PowerSummary.radioSleep (0, turned off from an app, is the rest).
    static let radioSleepOn: Int = 1
    static let radioSleepOffByBoard: Int = 2
    static let radioSleepMessage: String = "The board restarts to apply this. A running loop on the board stops."
    static let radioSleepActiveNote: String = "Saves an estimated 3–10 mA (unmeasured)."
    static let radioSleepOffNote: String = "Off."
    static let radioSleepOffByBoardNote: String = "Turned off automatically after Bluetooth trouble. Tap ON to try again."
    static let radioSleepRestartingNote: String = "Restarting the board…"
    /// How long the restart note (and the link hint that goes with it) waits for the board to link again.
    static let radioSleepRestartSeconds: Double = 15

    /// "Turn radio sleep on?" / "Turn radio sleep off?" for the confirm.
    static func radioSleepConfirmTitle(_ enabled: Bool) -> String {
        return enabled ? "Turn radio sleep on?" : "Turn radio sleep off?"
    }

    /// The confirm's button: TURN ON / TURN OFF.
    static func radioSleepConfirmLabel(_ enabled: Bool) -> String {
        return enabled ? "TURN ON" : "TURN OFF"
    }

    /// The chip index for a setting: ON for 1, OFF for 0 (from an app) and 2 (by the board).
    static func radioSleepIndex(_ setting: Int) -> Int {
        return setting == radioSleepOn ? 0 : 1
    }

    /// The setting a chip stands for: true = ON.
    static func radioSleepEnabled(index: Int) -> Bool {
        return index == 0
    }

    /// The note under the chips for a setting; `active`: modem sleep runs on the board now.
    static func radioSleepNote(_ setting: Int, active: Bool) -> String {
        if setting == radioSleepOn { return active ? radioSleepActiveNote : "" }
        if setting == radioSleepOffByBoard { return radioSleepOffByBoardNote }
        return radioSleepOffNote
    }
}
