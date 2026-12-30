import CoreBluetooth
import Foundation

protocol BleCentralDelegate: AnyObject {
    /// `address` identifies the advertiser: its CoreBluetooth identifier as an uppercased UUID
    /// string (iOS never exposes the radio address).
    func bleCentral(didReceive hex: String, rssi: Int, address: String)
    func bleCentral(didUpdate status: String)
    func bleCentralScanningChanged(_ scanning: Bool)
    /// The Bluetooth radio changed state; `description` is `BleCentral.stateDescription`.
    func bleCentralStateChanged(_ description: String)
}

final class BleCentral: NSObject, CBCentralManagerDelegate, RelayGattScanning {
    weak var delegate: BleCentralDelegate?

    private var central: CBCentralManager?
    private(set) var isScanning = false
    private var isRelayScanning = false
    private var pausedDisneyScanForRelay = false
    /// "Bluetooth ready", "Turn on Bluetooth", "Allow Bluetooth in Settings" or
    /// "Bluetooth unavailable" (also the value until the radio first reports).
    private(set) var stateDescription: String = "Bluetooth unavailable"
    /// The two relay links, held at the same time: the ESP32 board and the Android phone.
    let espGatt = AndroidRelayGattClient(kind: .esp32)
    let androidGatt = AndroidRelayGattClient(kind: .android)
    /// The link sends go through right now (the transmit router's choice in AUTO, else the
    /// pinned backend). ESP32-only work (firmware updates, board power, chip-run loops) addresses
    /// `espGatt` and Android-only work (library sync, live feed, tx_notice) `androidGatt` directly.
    var relayGatt: AndroidRelayGattClient {
        RelayBackend.load() == .esp32 ? espGatt : androidGatt
    }
    private var gattClients: [AndroidRelayGattClient] { [espGatt, androidGatt] }

    func gatt(_ kind: RelayLinkKind) -> AndroidRelayGattClient {
        switch kind {
        case .esp32: return espGatt
        case .android: return androidGatt
        }
    }

    /// A relay link went down (the client has already cleared its state).
    var onRelayLinkDown: ((RelayLinkKind) -> Void)?
    /// When each dropped link is tried again (2 s, 4 s, 8 s, 15 s, then every 30 s).
    private var espBackoff = LinkBackoff()
    private var androidBackoff = LinkBackoff()
    private var healTimer: Timer?
    var disneyScanRequested: (() -> Bool)?
    /// The app is in the background, where a scan with no service filter delivers nothing: the
    /// scan then looks for the relay service, so a relay link that drops can come back.
    var inBackground = false
    /// Keep the full (no-filter) Disney scan running in the background instead of narrowing to the
    /// relay service. Set when "Keep running in background" is on and a silent-audio keep-alive holds
    /// the app out of the suspended state (see BackgroundAudioKeepAlive). While this is true and the
    /// app is backgrounded, the scan is never restarted: a scan started while backgrounded falls
    /// under iOS background rules (nil services deliver nothing), but the foreground scan, once it is
    /// running, keeps delivering every advert for as long as the app stays alive.
    var keepFullScanInBackground = false

    /// While a firmware update runs, the update link (espGatt) has the radio to itself: the
    /// Disney scan and relay discovery stay off, the heal timer leaves the other link alone, and
    /// only the update link is re-established after a drop, without a broad scan.
    private(set) var firmwareBusy = false

    override init() {
        super.init()
        espGatt.scanCoordinator = self
        androidGatt.scanCoordinator = self
        espGatt.isClaimedElsewhere = { [weak self] id in
            self?.androidGatt.ownsPeripheral(id) ?? false
        }
        androidGatt.isClaimedElsewhere = { [weak self] id in
            self?.espGatt.ownsPeripheral(id) ?? false
        }
        espGatt.onLinkDown = { [weak self] in
            self?.relayLinkWentDown(.esp32)
        }
        androidGatt.onLinkDown = { [weak self] in
            self?.relayLinkWentDown(.android)
        }
    }

    /// A link dropped: it is looked for again at once, in the background, and then with backoff
    /// (healRelayLinks) until it is back. A turn later: the client is still inside its own
    /// bookkeeping when it reports this.
    private func relayLinkWentDown(_ kind: RelayLinkKind) {
        switch kind {
        case .esp32: espBackoff.reset()
        case .android: androidBackoff.reset()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onRelayLinkDown?(kind)
            if self.firmwareBusy {
                // During an update only the update link comes back, and without a broad scan.
                if kind == .esp32, let central = self.central { self.healOtaLinkExclusively(central) }
                return
            }
            self.startRelayDiscovery()
        }
    }

    /// True while either link is being connected or set up (the scan is paused for it).
    var isAnyRelayLinkInProgress: Bool {
        espGatt.isLinkInProgress || androidGatt.isLinkInProgress
    }

    /// Called when a firmware update starts (true) or ends (false). While it runs, the update
    /// link (espGatt) is protected and left alone: the Disney scan and relay discovery stop, and
    /// only the update link is re-established after a drop (no broad scan). The other link is
    /// NOT dropped: an idle second connection is left up exactly as it was before the update, so
    /// iOS keeps the radio in the same state it used on the previous build, which transferred at
    /// full speed. Dropping it (the earlier approach) was what slowed the transfer.
    func setFirmwareExclusive(_ busy: Bool) {
        guard busy != firmwareBusy else { return }
        firmwareBusy = busy
        guard let central, central.state == .poweredOn else { return }
        if busy {
            // Free the radio of the Disney scan and relay discovery, but leave the other link up.
            stopScan()
            stopRelayDiscovery()
            healOtaLinkExclusively(central)
        } else {
            espBackoff.reset()
            androidBackoff.reset()
            startRelayDiscovery()
            healRelayLinks()
        }
    }

    /// Re-establish only the update link (espGatt) after a drop, without a broad scan: reuse the
    /// held or system connection if it is still there, else a brief service-filtered scan (no
    /// duplicates). Only the update link is touched; the other link is left as it is.
    private func healOtaLinkExclusively(_ central: CBCentralManager) {
        guard RelayMode.load().usesBleLinks else { return }
        if espGatt.isCommandReady || espGatt.isReady { return }
        if espGatt.isLinkInProgress && !espGatt.isLinkStuck { return }
        if espGatt.isLinkStuck { espGatt.resetForRetry(central: central) }
        if espGatt.ensureLink(central: central) { return }
        // The peripheral handle was cleared on the drop: find the pager again with a narrow,
        // duplicates-off scan. handleDiscovery links it and stops the scan.
        guard !isScanning, !isRelayScanning, !espGatt.isLinkInProgress else { return }
        central.scanForPeripherals(
            withServices: [AndroidRelayGattClient.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        isRelayScanning = true
    }

    /// Runs every 3 s from the moment Bluetooth is first used: a link that is down is looked for
    /// again without anyone tapping Retry. Discovery itself runs all the time (the relay scan, or
    /// the Disney scan, which also sees relay adverts), so a relay that comes back links at once;
    /// what is spaced out here is the clean restart of a link that got stuck and of the scan.
    private func healRelayLinks() {
        guard let central, central.state == .poweredOn else { return }
        guard RelayMode.load().usesBleLinks else { return }
        if firmwareBusy { healOtaLinkExclusively(central); return }
        let now: Int64 = RecentTx.nowMs()
        var missing: Bool = false
        var retry: Bool = false
        for client in gattClients {
            if client.isCommandReady {
                switch client.linkKind {
                case .esp32: espBackoff.reset()
                case .android: androidBackoff.reset()
                }
                continue
            }
            // Being connected or set up right now, and still making progress.
            if client.isLinkInProgress && !client.isLinkStuck { continue }
            let due: Bool
            switch client.linkKind {
            case .esp32: due = espBackoff.due(nowMs: now)
            case .android: due = androidBackoff.due(nowMs: now)
            }
            if !due {
                missing = true
                continue
            }
            // Wedged (dropped, or connected but never finished discovery): start it over.
            if client.isLinkStuck {
                client.resetForRetry(central: central)
            }
            if client.ensureLink(central: central) { continue }
            missing = true
            retry = true
        }
        guard missing else { return }
        if retry && !isAnyRelayLinkInProgress {
            // A fresh scan reports a relay again that an earlier one already listed once.
            if isRelayScanning && !isScanning {
                central.stopScan()
                isRelayScanning = false
            } else if isScanning && inBackground && !keepFullScanInBackground {
                // Narrowing to the relay service means restarting the scan; with the full-scan
                // keep-alive on we must not restart while backgrounded, so the full scan (which
                // also sees relay adverts) is left running and the relay link comes back through it.
                issueDisneyScan(central)
            }
        }
        startRelayDiscovery()
    }

    /// Creates CBCentralManager on first use so launch finishes before CoreBluetooth starts.
    @discardableResult
    func activateIfNeeded() -> CBCentralManager? {
        if let central { return central }
        let manager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: nil
        )
        central = manager
        if healTimer == nil {
            healTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                self?.healRelayLinks()
            }
        }
        return manager
    }

    var relayStatus: String { relayGatt.statusLabel }

    /// The one pause the scan still takes for a relay: while a GATT connection to a relay is
    /// being established and its services read (a second or two). The radio shares its time
    /// between scanning and connecting, and a connect that competes with a duplicate-reporting
    /// scan is slow and times out more often. Sends never pause the scan.
    func pauseScanForRelayConnect() {
        if inBackground && keepFullScanInBackground && isScanning {
            // Keep the full background scan alive: restarting it on resume would fall under iOS
            // background-scan rules (nil services deliver nothing). The relay connect shares the
            // radio with the scan and is a little slower, which is fine in the background.
            pausedDisneyScanForRelay = false
            return
        }
        // A second link starting while the first is still paused must not forget the scan.
        pausedDisneyScanForRelay = pausedDisneyScanForRelay || isScanning
        central?.stopScan()
        isScanning = false
        isRelayScanning = false
    }

    func resumeScanAfterRelayConnect(restartDisneyScan: Bool) {
        // During an update the radio is the update link's alone: no scan is resumed; the update
        // link is re-established on its own (healOtaLinkExclusively).
        if firmwareBusy {
            if restartDisneyScan { pausedDisneyScanForRelay = true }
            if let central, !espGatt.isCommandReady { healOtaLinkExclusively(central) }
            return
        }
        // The other link is still being set up: the scan comes back when that one ends.
        if isAnyRelayLinkInProgress {
            if restartDisneyScan { pausedDisneyScanForRelay = true }
            return
        }
        let wantDisney = restartDisneyScan || pausedDisneyScanForRelay || (disneyScanRequested?() ?? false)
        pausedDisneyScanForRelay = false
        if wantDisney {
            startScan()
        } else {
            // Starts nothing when both links are up.
            startRelayDiscovery()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        stateDescription = Self.describe(central.state)
        switch central.state {
        case .poweredOn:
            // Any earlier scan ended when the radio left the powered-on state.
            isScanning = false
            isRelayScanning = false
            reportState()
            var reclaimed: Bool = false
            for client in gattClients {
                if client.reclaimConnectedRelay(central: central) { reclaimed = true }
            }
            if reclaimed {
                // The scan starts when that link is set up (resumeScanAfterRelayConnect).
                return
            }
            let wantDisney: Bool = disneyScanRequested?() ?? false
            if wantDisney {
                // Listening was asked for before the radio was ready, or Bluetooth was switched
                // back on. The relay is still found through this scan (see ensureRelayLink).
                startScan()
            } else {
                startRelayDiscovery()
            }
        case .poweredOff:
            stopScan()
            stopRelayDiscovery()
            // No didDisconnectPeripheral arrives when the radio goes down, so drop the relay link
            // here; otherwise it still looks ready and the next power-on never relinks.
            espGatt.resetForRetry(central: central)
            androidGatt.resetForRetry(central: central)
            reportState()
        default:
            espGatt.resetForRetry(central: central)
            androidGatt.resetForRetry(central: central)
            reportState()
        }
    }

    private static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn:
            return "Bluetooth ready"
        case .poweredOff:
            return "Turn on Bluetooth"
        case .unauthorized:
            return "Allow Bluetooth in Settings"
        default:
            return "Bluetooth unavailable"
        }
    }

    private func reportState() {
        delegate?.bleCentralStateChanged(stateDescription)
        delegate?.bleCentral(didUpdate: stateDescription)
    }

    func startScan() {
        // An update owns the radio: the Disney scan stays off until it ends.
        if firmwareBusy { return }
        guard let central = activateIfNeeded(), central.state == .poweredOn else { return }
        stopRelayDiscovery()
        guard !isScanning else { return }
        issueDisneyScan(central)
        isScanning = true
        pausedDisneyScanForRelay = false
        delegate?.bleCentralScanningChanged(true)
        delegate?.bleCentral(didUpdate: "Listening for Disney BLE…")
    }

    private func issueDisneyScan(_ central: CBCentralManager) {
        let narrow: Bool = inBackground && !keepFullScanInBackground
        central.scanForPeripherals(
            withServices: narrow ? [AndroidRelayGattClient.serviceUUID] : nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: !narrow]
        )
    }

    func stopScan() {
        guard isScanning else { return }
        central?.stopScan()
        isScanning = false
        delegate?.bleCentralScanningChanged(false)
        startRelayDiscovery()
    }

    func restartScan() {
        stopScan()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.startScan()
        }
    }

    /// Retry (LINK), or a send found no link: every link that is down is looked for again now.
    /// A link that is up, or being set up, is left alone, and so is the Disney scan (it sees
    /// relay adverts too).
    func reconnectRelay() {
        guard let central = activateIfNeeded(), central.state == .poweredOn else { return }
        guard RelayMode.load().usesBleLinks else { return }
        if firmwareBusy { healOtaLinkExclusively(central); return }
        var missing: Bool = false
        for client in gattClients {
            if client.isCommandReady { continue }
            if client.ensureLink(central: central) { continue }
            if client.isLinkInProgress { continue }
            client.resetForRetry(central: central)
            missing = true
        }
        espBackoff.reset()
        androidBackoff.reset()
        guard missing else { return }
        if isRelayScanning && !isScanning && !isAnyRelayLinkInProgress {
            // A fresh scan, so a relay the running one already listed is reported again.
            central.stopScan()
            isRelayScanning = false
        }
        startRelayDiscovery()
    }

    /// Called every 2 s by the screens while the transmit link is down; the heal timer does the
    /// same on its own, so this only brings its next look forward.
    func ensureRelayLink() {
        healRelayLinks()
    }

    /// Starts the scan that finds relays, for whichever link is down. Never stops anything: a
    /// running Disney scan already sees relay adverts, a link being set up keeps its pause, and
    /// the other link's connection is not touched.
    func startRelayDiscovery() {
        guard let central = activateIfNeeded(), central.state == .poweredOn else { return }
        guard RelayMode.load().usesBleLinks else { return }
        // During an update the update link is re-established on its own, without a broad scan.
        if firmwareBusy { healOtaLinkExclusively(central); return }
        var missing: [RelayLinkKind] = []
        for client in gattClients {
            if client.isCommandReady || client.isReady { continue }
            if client.isLinkInProgress { continue }
            if client.reclaimConnectedRelay(central: central) { continue }
            missing.append(client.linkKind)
        }
        guard !missing.isEmpty else { return }
        // The scan is paused for a link being set up; it restarts when that ends.
        if isAnyRelayLinkInProgress { return }
        guard !isRelayScanning else { return }
        if isScanning {
            return
        }
        central.scanForPeripherals(
            withServices: [AndroidRelayGattClient.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        isRelayScanning = true
        let names: [String] = missing.map({ (kind: RelayLinkKind) -> String in
            AndroidRelayGattClient.targetLabel(for: RelayBackend(link: kind))
        })
        delegate?.bleCentral(didUpdate: "Scanning for \(names.joined(separator: " and "))…")
    }

    func stopRelayDiscovery() {
        guard isRelayScanning else { return }
        if !isScanning {
            central?.stopScan()
        }
        isRelayScanning = false
    }

    /// `via`: the link to send through; nil for the one sends go through right now.
    func transmitViaRelayGatt(hex: String, durationMs: Double, via: RelayLinkKind? = nil, completion: @escaping (Bool) -> Void) {
        guard let central = activateIfNeeded() else {
            completion(false)
            return
        }
        let client: AndroidRelayGattClient
        if let via {
            client = gatt(via)
        } else {
            client = relayGatt
        }
        client.transmit(hex: hex, durationMs: durationMs, central: central, onComplete: completion)
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        // No restore identifier — state restoration disabled for launch stability.
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        if espGatt.handleDiscovery(peripheral, advertisementData: advertisementData, central: central) {
            return
        }
        if androidGatt.handleDiscovery(peripheral, advertisementData: advertisementData, central: central) {
            return
        }

        // Nothing a relay's own radio sends is a heard packet, whichever link transmits: the
        // ESP32 puts the loops and keep-awake it runs on air from the address it is linked by.
        if espGatt.isRelayPeripheral(peripheral) || androidGatt.isRelayPeripheral(peripheral) {
            return
        }
        if let known = peripheral.name, AndroidRelayGattClient.isEsp32Name(known) {
            return
        }

        guard isScanning else { return }
        // An "MM:<hex>" name is another phone asking a relay to send, not a packet on air.
        if let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
           HexUtils.hexFromMagicMakerLocalName(name) != nil {
            return
        }
        // A relay's own advertisement is never a heard packet, whichever relay is selected.
        if advertisesRelayService(advertisementData) { return }
        guard let hex = extractHex(from: advertisementData) else { return }
        // 127 is CoreBluetooth's 'RSSI not available' marker, but the advert still carries a real
        // 0x0183 packet, so it is passed on and captured; only the signal reading is unknown. It
        // used to be dropped here, which lost those packets from the log.

        // Every advertisement is passed on: counts, logs and signal weighting need them all.
        let address = peripheral.identifier.uuidString.uppercased()
        delegate?.bleCentral(didReceive: hex, rssi: RSSI.intValue, address: address)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        espGatt.onCentralDidConnect(peripheral)
        androidGatt.onCentralDidConnect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        espGatt.onCentralDidFailToConnect(peripheral, central: central, error: error)
        androidGatt.onCentralDidFailToConnect(peripheral, central: central, error: error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        espGatt.onCentralDidDisconnect(peripheral)
        androidGatt.onCentralDidDisconnect(peripheral)
        startRelayDiscovery()
    }

    /// The relay service UUID, or the relay's service-data tag (the Android relay's "MM_AND").
    private func advertisesRelayService(_ advertisementData: [String: Any]) -> Bool {
        AndroidRelayGattClient.advertisesRelayService(advertisementData)
    }

    /// The best Disney payload in one advertisement, as canonical hex. Every place a payload can
    /// sit is a candidate (manufacturer data, service UUIDs, service data) and the highest-ranked
    /// one wins, as on Android.
    private func extractHex(from advertisementData: [String: Any]) -> String? {
        var manufacturer: [UInt8]? = nil
        if let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            manufacturer = [UInt8](mfg)
        }

        var serviceData: [[UInt8]] = []
        if let entries = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            // A fixed order, so two equally ranked entries always resolve the same way.
            let keys: [CBUUID] = entries.keys.sorted { $0.uuidString < $1.uuidString }
            for key in keys {
                if let value = entries[key] {
                    serviceData.append([UInt8](value))
                }
            }
        }

        var serviceUUIDs: [[UInt8]] = []
        if let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            for uuid in uuids {
                serviceUUIDs.append([UInt8](uuid.data))
            }
        }

        let candidates: [String] = HexUtils.extractDisneyCandidates(
            manufacturerData: manufacturer,
            serviceData: serviceData,
            serviceUUIDBytes: serviceUUIDs,
            localName: nil
        )
        if candidates.isEmpty { return nil }
        return HexUtils.bestDisneyHex(candidates: candidates)
    }
}
