import Foundation
import UIKit

@MainActor
final class BleCoordinator: NSObject, BleCentralDelegate {
    private let central = BleCentral()
    private lazy var transmitter: BleTransmitter = {
        let t = BleTransmitter(central: central)
        t.onStatus = { [weak self] msg in
            Task { @MainActor in self?.onStatus?(msg) }
        }
        return t
    }()
    private var autoCooldownUntil = Date.distantPast
    private var isTransmitting = false
    // Each `send` gets a number, so a result the relay link reports twice is acted on once.
    private var sendSerial = 0
    private var activeSendSerial = 0

    /// hex, RSSI, source id (the advertiser's CoreBluetooth identifier, uppercased).
    var onPacket: ((String, Int, String) -> Void)?
    var onStatus: ((String) -> Void)?
    /// "Bluetooth ready", "Turn on Bluetooth", "Allow Bluetooth in Settings" or "Bluetooth unavailable".
    var onBluetoothState: ((String) -> Void)?
    var onAutoResponse: ((String, String) -> Void)?
    /// A relay link finished setting up and takes commands (either link, whichever transmits).
    var onRelayLinkReady: ((RelayLinkKind) -> Void)?
    /// A relay link went down.
    var onRelayLinkDown: ((RelayLinkKind) -> Void)?
    var onCatalogReceived: (([String: Any]?) -> Void)?

    var store: MagicStore?
    var isRecording = false
    var isAutoEnabled = false
    var isLocalListening = false

    private var shouldListenForDisney: Bool {
        isRecording || isAutoEnabled || isLocalListening
    }

    override init() {
        super.init()
        central.delegate = self
        central.disneyScanRequested = { [weak self] in
            self?.shouldListenForDisney ?? false
        }
        central.espGatt.onCommandReady = { [weak self] in
            Task { @MainActor in self?.onRelayLinkReady?(.esp32) }
        }
        central.androidGatt.onCommandReady = { [weak self] in
            Task { @MainActor in self?.onRelayLinkReady?(.android) }
        }
        central.onRelayLinkDown = { [weak self] kind in
            Task { @MainActor in self?.onRelayLinkDown?(kind) }
        }
        // Only the Android phone has a library.
        central.androidGatt.onCatalogReceived = { [weak self] json in
            Task { @MainActor in self?.onCatalogReceived?(json) }
        }
        // What the Android phone transmitted on its own (its status lists it with relative
        // ages): noted as ours, so this iPhone's scan does not store or answer it.
        central.androidGatt.onStatusJson = { json in
            _ = RecentTx.shared.noteRemoteList(json["recentTx"], nowMs: RecentTx.nowMs(), source: "android")
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenLocked),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenUnlocked),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
    }

    /// Deferred from init — starts CoreBluetooth after UIKit finishes launching.
    func activateBluetooth() {
        central.activateIfNeeded()
        transmitter.startRelayDiscovery()
    }

    func updateModes(recording: Bool, auto: Bool, listening: Bool = false) {
        isRecording = recording
        isAutoEnabled = auto
        isLocalListening = listening
        if shouldListenForDisney {
            central.startScan()
        } else {
            central.stopScan()
            onStatus?("BLE idle")
        }
    }

    func play(hex: String, label: String, typeInfo: String, category: MagicCategory, onComplete: (() -> Void)? = nil) {
        if isTransmitting {
            onStatus?("Wait — still transmitting")
            onComplete?()
            return
        }
        if HexUtils.legacyAdvertiseRejectReason(hex) != nil && !transmitter.androidRelayReady {
            onStatus?("Link Android relay on LINK tab — iPhone cannot TX locally")
            onComplete?()
            return
        }
        isTransmitting = true
        // The scan keeps running: every relay is another radio, and RecentTx (noted where the
        // packet leaves, BleTransmitter.transmit) keeps our own packets out of the scan results.
        onStatus?("Transmitting \(label)")

        let packet = MagicPacket(hex: hex, label: label, category: category, typeInfo: typeInfo, colors: "", simKey: "")
        transmitter.transmitPacket(packet) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isTransmitting = false
                onComplete?()
            }
        }
    }

    /// One packet on air for exactly `durationMs` through the linked relay (`via`: that Bluetooth
    /// link; nil for the one sends go through right now). The local scan keeps running, as in
    /// `play`. Reports false when no relay is ready (nothing is sent),
    /// when another send is still on air, or when the relay did not take the packet.
    /// `supersede`: the relay replaces what it has on air with the newest write (the ESP32), so a
    /// send still on air does not refuse this one; it is replaced, its result is dropped (its
    /// caller has already moved on).
    func send(hex: String, durationMs: Int, supersede: Bool = false, via: RelayLinkKind? = nil, onComplete: @escaping (Bool) -> Void) {
        if isTransmitting && !supersede {
            onStatus?("Wait — still transmitting")
            onComplete(false)
            return
        }
        guard relayReadyToSend(via: via) else {
            onComplete(false)
            return
        }
        isTransmitting = true

        // A new number also retires the send this one replaces: its result fails the checks below.
        sendSerial += 1
        let serial = sendSerial
        activeSendSerial = serial
        let startedAt: TimeInterval = ProcessInfo.processInfo.systemUptime
        transmitter.transmit(hex: hex, durationMs: Double(durationMs), via: via, onResult: { [weak self] success in
            Task { @MainActor in
                guard let self else { return }
                guard self.activeSendSerial == serial else { return }
                if success {
                    // The BLE link answers once the burst is over, the WiFi relay as soon as it
                    // has queued the packet. Either way the send ends when durationMs has passed.
                    let elapsed: TimeInterval = ProcessInfo.processInfo.systemUptime - startedAt
                    let elapsedMs = Int(elapsed * 1000)
                    var remainingMs = durationMs - elapsedMs
                    if remainingMs > durationMs { remainingMs = durationMs }
                    if remainingMs > 600_000 { remainingMs = 600_000 }
                    if remainingMs > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(remainingMs) * 1_000_000)
                    }
                    // Replaced by a newer send, or this result already acted on, while waiting.
                    guard self.activeSendSerial == serial else { return }
                }
                self.activeSendSerial = 0
                self.isTransmitting = false
                onComplete(success)
            }
        })
    }

    /// A relay that can take a packet right now. The WiFi relay keeps no link to check; its
    /// answer to the request decides.
    private func relayReadyToSend(via: RelayLinkKind?) -> Bool {
        switch RelayBackend.load() {
        case .androidBle, .esp32:
            if let via { return central.gatt(via).isReady }
            return central.relayGatt.isReady
        case .androidWifi:
            return true
        }
    }

    /// A send is on air right now: one that does not supersede it would be refused, which says
    /// nothing about the link.
    var isSendInProgress: Bool { isTransmitting }

    func bleCentral(didReceive hex: String, rssi: Int, address: String) {
        onPacket?(hex, rssi, address)
        guard isAutoEnabled, !isTransmitting else { return }
        guard Date() >= autoCooldownUntil else { return }
        guard let store else { return }

        let classified: ClassifiedPacket
        if let c = MagicClassifier.classify(hex) {
            classified = c
        } else {
            let canonical = HexUtils.canonicalHex(hex)
            guard HexUtils.isDisneyBlePacket(canonical) else { return }
            classified = ClassifiedPacket(
                hex: canonical,
                label: "Raw packet",
                category: .unknown,
                typeInfo: "raw",
                colors: "",
                simKey: "RAW:\(canonical)"
            )
        }

        guard let responseHex = store.findAutoResponse(classified: classified, rawHex: hex) else { return }

        autoCooldownUntil = Date().addingTimeInterval(0.8)
        onAutoResponse?(classified.label, responseHex)
        if let responseClassified = MagicClassifier.classify(responseHex) {
            play(hex: responseHex, label: "Auto → \(classified.label)", typeInfo: responseClassified.typeInfo, category: responseClassified.category)
        } else {
            play(hex: responseHex, label: "Auto → \(classified.label)", typeInfo: "raw", category: .unknown)
        }
    }

    func bleCentral(didUpdate status: String) {
        onStatus?(status)
    }

    func bleCentralScanningChanged(_ scanning: Bool) {
        if scanning, shouldListenForDisney {
            onStatus?("Listening (background OK)")
        }
    }

    func bleCentralStateChanged(_ description: String) {
        onBluetoothState?(description)
    }

    /// The Bluetooth radio's state right now, in the words `onBluetoothState` reports.
    var bluetoothState: String {
        central.stateDescription
    }

    func reconnectRelay() {
        transmitter.reconnectRelay()
        onStatus?("Looking for relay…")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.resumeListeningIfDropped()
        }
    }

    func ensureRelayLink() {
        central.ensureRelayLink()
        resumeListeningIfDropped()
    }

    /// A relay retry stops the Disney scan until the relay links. With no relay in range that
    /// never happens, so listening is picked up again once no link attempt is running; the
    /// relay is still found through that scan.
    private func resumeListeningIfDropped() {
        guard shouldListenForDisney, !isTransmitting else { return }
        guard !central.isScanning, !central.isAnyRelayLinkInProgress else { return }
        central.startScan()
    }

    var relayStatus: String {
        transmitter.relayStatus
    }

    var bleCentral: BleCentral { central }

    /// Turns the background full-scan keep-alive on or off for the scan engine. Driven by the
    /// "Keep running in background" setting through AppViewModel.
    func setKeepFullScanInBackground(_ on: Bool) {
        central.keepFullScanInBackground = on
    }

    @objc private func screenLocked() {
        // Set first: the restarted scan picks its filter from it.
        central.inBackground = true
        guard shouldListenForDisney else { return }
        // With the full-scan keep-alive on, leave the foreground scan running instead of
        // restarting it: a scan started while backgrounded delivers nothing with no service filter.
        if central.keepFullScanInBackground { return }
        central.restartScan()
    }

    @objc private func screenUnlocked() {
        central.inBackground = false
        guard shouldListenForDisney else { return }
        central.restartScan()
    }
}
