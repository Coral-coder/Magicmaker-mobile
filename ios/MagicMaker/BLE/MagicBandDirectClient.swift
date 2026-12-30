import CoreBluetooth
import Foundation

/// Direct BLE GATT client for retail MagicBand+ hardware over the Amazon AMA service (`0xFE03`).
///
/// Works natively on iPhone (no relay required) because MagicBand+ customization uses standard
/// BLE GATT writes/notifications rather than manufacturer-data broadcasts.
final class MagicBandDirectClient: NSObject, ObservableObject {
    static let shared: MagicBandDirectClient = MagicBandDirectClient()

    enum Phase: Equatable {
        case idle
        case bluetoothOff
        case notAllowed
        case scanning
        case connecting
        case ready
        case busy
        case error

        var label: String {
            switch self {
            case .idle: return "NOT CONNECTED"
            case .bluetoothOff: return "BLUETOOTH OFF"
            case .notAllowed: return "NO PERMISSION"
            case .scanning: return "SCANNING"
            case .connecting: return "CONNECTING"
            case .ready: return "CONNECTED"
            case .busy: return "SENDING"
            case .error: return "ERROR"
            }
        }
    }

    struct FoundBand: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    private static let pairedIdKey: String = "magicband_direct_paired_id"
    private static let pairedNameKey: String = "magicband_direct_paired_name"

    private static let amaServiceUUID = CBUUID(string: MagicBandDirectProtocol.amaServiceShortUUIDString)
    private static let amaRxUUID = CBUUID(string: MagicBandDirectProtocol.amaRxCharUUIDString)
    private static let amaTxUUID = CBUUID(string: MagicBandDirectProtocol.amaTxCharUUIDString)

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var discovered: [FoundBand] = []
    @Published private(set) var pairedId: UUID? = {
        guard let raw = UserDefaults.standard.string(forKey: MagicBandDirectClient.pairedIdKey) else { return nil }
        return UUID(uuidString: raw)
    }()
    @Published private(set) var pairedName: String = UserDefaults.standard.string(forKey: MagicBandDirectClient.pairedNameKey) ?? ""
    @Published private(set) var connectedId: UUID? = nil
    @Published private(set) var connectedName: String = ""
    @Published private(set) var statusText: String = ""
    @Published private(set) var isError: Bool = false
    @Published private(set) var bandColors: [RGB8]? = nil
    @Published private(set) var busy: Bool = false

    var isReady: Bool {
        (phase == .ready || phase == .busy) && handshakeStage == .complete && connectedId != nil && rxChar != nil
    }

    var hasSavedBand: Bool {
        pairedId != nil
    }

    private enum HandshakeStage: Equatable {
        case none
        case waitVersion
        case waitDeviceFeatures
        case waitDiscoverResponse
        case waitCentralInfo
        case sendingCentralInfo
        case complete
    }

    private struct QueuedOp {
        let label: String
        let streamId: UInt8
        let payload: Data
        let rawPacket: Data?
        let isHandshake: Bool
        let completesHandshake: Bool
    }

    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var txChar: CBCharacteristic?
    private var pendingScan: Bool = false
    private var pendingConnectId: UUID? = nil
    private var scanTimer: Timer?
    private var writeTimer: Timer?
    private var handshakeTimer: Timer?
    private var handshakeStepTimer: Timer?
    private var handshakeStage: HandshakeStage = .none
    private var bandPacketSize: Int = 0
    private var nextTxnId: Int = 1
    private var nextMsgId: Int = 1
    private var opQueue: [QueuedOp] = []
    private var chunkQueue: [Data] = []
    private var currentOpLabel: String = ""
    private var currentOpIsHandshake: Bool = false
    private var currentOpCompletesHandshake: Bool = false
    private var writeInFlight: Bool = false
    private let reassembler = MagicBandDirectProtocol.AmaStreamReassembler()

    override init() {
        super.init()
    }

    // MARK: - Public lifecycle & pairing actions

    func startScan() {
        ensureCentral()
        pendingConnectId = nil
        pendingScan = true
        guard let cm = central else { return }
        if cm.state == .poweredOn {
            beginScanning(cm)
        } else {
            updateForCentralState(cm.state)
        }
    }

    func stopScan() {
        pendingScan = false
        scanTimer?.invalidate()
        scanTimer = nil
        central?.stopScan()
        if phase == .scanning {
            phase = isReady ? .ready : .idle
            if discovered.isEmpty {
                statusText = "No MagicBand+ found — hold back button until blue pulse"
            } else {
                statusText = "Tap a band to pair and connect"
            }
            isError = false
        }
    }

    func connect(id: UUID, name: String = "") {
        ensureCentral()
        stopScan()
        pendingConnectId = id
        if !name.isEmpty {
            connectedName = name
        }
        guard let cm = central else { return }
        if cm.state == .poweredOn {
            beginConnect(cm, id: id)
        } else {
            updateForCentralState(cm.state)
        }
    }

    func reconnectSaved() {
        if let saved = pairedId {
            connect(id: saved, name: pairedName)
        } else {
            startScan()
        }
    }

    func disconnect() {
        stopScan()
        pendingConnectId = nil
        let existing = peripheral
        clearLink()
        if let p = existing {
            central?.cancelPeripheralConnection(p)
        }
        phase = .idle
        statusText = "Disconnected"
        isError = false
    }

    func forgetPaired() {
        disconnect()
        pairedId = nil
        pairedName = ""
        bandColors = nil
        UserDefaults.standard.removeObject(forKey: Self.pairedIdKey)
        UserDefaults.standard.removeObject(forKey: Self.pairedNameKey)
        statusText = "Paired band forgotten"
        isError = false
    }

    // MARK: - High-level MagicBand+ commands

    func readPersonalizedColor() {
        let env: Data = MagicBandDirectProtocol.buildGetPersonalizedColorDirective(messageId: nextId())
        enqueueDirective(label: "Reading band colors", envelope: env)
    }

    func setPersonalizedColor(_ palette: MagicBandDirectProtocol.ColorPalette) {
        let setEnv: Data = MagicBandDirectProtocol.buildSetPersonalizedColorDirective(palette, messageId: nextId())
        enqueueDirective(label: "Palette: \(palette.name)", envelope: setEnv)
        let getEnv: Data = MagicBandDirectProtocol.buildGetPersonalizedColorDirective(messageId: nextId())
        enqueueDirective(label: "Confirming colors", envelope: getEnv)
    }

    func previewSequence(_ frames: [AnimagictotlFrame], loopCount: Int = 2, label: String = "Preview") {
        let env: Data = MagicBandDirectProtocol.buildPlayCustomAnimationDirective(
            frames: frames,
            loopCount: loopCount,
            messageId: nextId()
        )
        enqueueDirective(label: "Preview: \(label)", envelope: env)
    }

    func setDefaultTheme(
        palette: MagicBandDirectProtocol.ColorPalette,
        frames: [AnimagictotlFrame],
        target: MagicBandDirectProtocol.AssetTarget = .defaultTheme
    ) {
        let colorEnv: Data = MagicBandDirectProtocol.buildSetPersonalizedColorDirective(palette, messageId: nextId())
        enqueueDirective(label: "Palette: \(palette.name)", envelope: colorEnv)
        for slotId in target.slotIds {
            if let assetEnv = MagicBandDirectProtocol.buildCustomizeAssetDirective(
                assetId: slotId,
                frames: frames,
                messageId: nextId()
            ) {
                enqueueDirective(label: "Writing slot \(slotId)", envelope: assetEnv)
            }
        }
        let playEnv: Data = MagicBandDirectProtocol.buildPlayCustomAnimationDirective(
            frames: frames,
            loopCount: 1,
            messageId: nextId()
        )
        enqueueDirective(label: "Playing \(palette.name)", envelope: playEnv)
    }

    // MARK: - Internal BLE management

    private func ensureCentral() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: DispatchQueue.main)
        }
    }

    private func nextId() -> String {
        let s = "mm-\(nextMsgId)"
        nextMsgId += 1
        return s
    }

    private func clearLink() {
        writeTimer?.invalidate()
        writeTimer = nil
        handshakeTimer?.invalidate()
        handshakeTimer = nil
        handshakeStepTimer?.invalidate()
        handshakeStepTimer = nil
        handshakeStage = .none
        bandPacketSize = 0
        writeInFlight = false
        opQueue = []
        chunkQueue = []
        currentOpLabel = ""
        currentOpIsHandshake = false
        currentOpCompletesHandshake = false
        reassembler.reset()
        peripheral?.delegate = nil
        peripheral = nil
        rxChar = nil
        txChar = nil
        connectedId = nil
        connectedName = ""
        busy = false
    }

    private func updateForCentralState(_ state: CBManagerState) {
        switch state {
        case .poweredOff:
            phase = .bluetoothOff
            statusText = "Bluetooth is off"
            isError = true
        case .unauthorized:
            phase = .notAllowed
            statusText = "Bluetooth permission required in iOS Settings"
            isError = true
        case .unsupported:
            phase = .error
            statusText = "Bluetooth LE unavailable"
            isError = true
        default:
            break
        }
    }

    private func beginScanning(_ cm: CBCentralManager) {
        pendingScan = false
        // Include already-connected or known bands advertising/exposing AMA 0xFE03.
        let existingConnected: [CBPeripheral] = cm.retrieveConnectedPeripherals(withServices: [Self.amaServiceUUID])
        for p in existingConnected {
            peripherals[p.identifier] = p
            upsertFound(id: p.identifier, name: p.name ?? "MagicBand+", rssi: -45)
        }
        if let saved = pairedId {
            let known: [CBPeripheral] = cm.retrievePeripherals(withIdentifiers: [saved])
            for p in known {
                peripherals[p.identifier] = p
                let label: String = (p.name?.isEmpty == false) ? (p.name ?? "MagicBand+") : (pairedName.isEmpty ? "MagicBand+" : pairedName)
                upsertFound(id: p.identifier, name: label, rssi: -55)
            }
        }
        phase = isReady ? phase : .scanning
        statusText = "Hold the band's back button until it pulses blue..."
        isError = false
        cm.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: false) { [weak self] _ in
            self?.stopScan()
        }
    }

    private func beginConnect(_ cm: CBCentralManager, id: UUID) {
        pendingConnectId = nil
        var target: CBPeripheral? = peripherals[id]
        if target == nil {
            let known: [CBPeripheral] = cm.retrievePeripherals(withIdentifiers: [id])
            target = known.first
        }
        guard let p = target else {
            // Fall back to scanning so we discover it fresh.
            pendingConnectId = id
            beginScanning(cm)
            return
        }
        let existing = peripheral
        clearLink()
        if let old = existing, old.identifier != p.identifier {
            cm.cancelPeripheralConnection(old)
        }
        peripherals[p.identifier] = p
        peripheral = p
        p.delegate = self
        let display: String = (p.name?.isEmpty == false) ? (p.name ?? "MagicBand+") : (pairedName.isEmpty ? "MagicBand+" : pairedName)
        connectedName = display
        phase = .connecting
        statusText = "Connecting to \(display)..."
        isError = false
        cm.connect(p, options: nil)
    }

    private func upsertFound(id: UUID, name: String, rssi: Int) {
        var next: [FoundBand] = discovered.filter { $0.id != id }
        next.append(FoundBand(id: id, name: name.isEmpty ? "MagicBand+" : name, rssi: rssi))
        next.sort { $0.rssi > $1.rssi }
        discovered = next
    }

    private func looksLikeMagicBand(name: String?, advertServices: [CBUUID]) -> Bool {
        if advertServices.contains(Self.amaServiceUUID) { return true }
        guard let raw = name else { return false }
        let upper: String = raw.uppercased()
        return upper.contains("MAGICBAND") || upper.hasPrefix("MGC_")
    }

    // MARK: - AMA + AGT Handshake State Machine

    private func beginHandshakeWatchdog() {
        handshakeTimer?.invalidate()
        handshakeTimer = Timer.scheduledTimer(withTimeInterval: 25.0, repeats: false) { [weak self] _ in
            guard let self = self, self.handshakeStage != .complete, self.handshakeStage != .none else { return }
            self.phase = .error
            self.busy = false
            self.statusText = "Pairing handshake timed out — hold band button until blue pulse and retry"
            self.isError = true
            if let p = self.peripheral {
                self.central?.cancelPeripheralConnection(p)
            }
        }
    }

    private func startAmaControlHandshake() {
        guard handshakeStage == .waitVersion else { return }
        handshakeStepTimer?.invalidate()
        handshakeStepTimer = nil
        handshakeStage = .waitDeviceFeatures
        phase = .connecting
        statusText = "Handshake 1/3: Reading band info & features..."
        isError = false
        enqueueOp(
            QueuedOp(
                label: "Handshake 1/3: Device info",
                streamId: MagicBandDirectProtocol.amaStreamControl,
                payload: MagicBandDirectProtocol.buildGetDeviceInformationControl(),
                rawPacket: nil,
                isHandshake: true,
                completesHandshake: false
            )
        )
        enqueueOp(
            QueuedOp(
                label: "Handshake 1/3: Device features",
                streamId: MagicBandDirectProtocol.amaStreamControl,
                payload: MagicBandDirectProtocol.buildGetDeviceFeaturesControl(),
                rawPacket: nil,
                isHandshake: true,
                completesHandshake: false
            )
        )
    }

    private func sendDiscoverHandshake() {
        guard handshakeStage == .waitDeviceFeatures else { return }
        handshakeStage = .waitDiscoverResponse
        statusText = "Handshake 2/3: Discovering MagicBand+..."
        isError = false
        enqueueOp(
            QueuedOp(
                label: "Handshake 2/3: Discover",
                streamId: MagicBandDirectProtocol.amaStreamGadget,
                payload: MagicBandDirectProtocol.buildDiscoverDirective(messageId: nextId()),
                rawPacket: nil,
                isHandshake: true,
                completesHandshake: false
            )
        )
    }

    private func sendCentralInfoReply() {
        handshakeStepTimer?.invalidate()
        handshakeStepTimer = nil
        let finishing: Bool = (handshakeStage != .complete)
        if finishing {
            handshakeStage = .sendingCentralInfo
            statusText = "Handshake 3/3: Confirming iPhone platform..."
            isError = false
        }
        enqueueOp(
            QueuedOp(
                label: "Handshake 3/3: Platform info",
                streamId: MagicBandDirectProtocol.amaStreamControl,
                payload: MagicBandDirectProtocol.buildCentralInformationResponse(
                    name: "MagicMaker",
                    platform: MagicBandDirectProtocol.platformIOS
                ),
                rawPacket: nil,
                isHandshake: finishing,
                completesHandshake: finishing
            )
        )
    }

    private func completeHandshake() {
        guard let p = peripheral else { return }
        handshakeTimer?.invalidate()
        handshakeTimer = nil
        handshakeStepTimer?.invalidate()
        handshakeStepTimer = nil
        handshakeStage = .complete
        let name: String = (p.name?.isEmpty == false) ? (p.name ?? "MagicBand+") : (connectedName.isEmpty ? "MagicBand+" : connectedName)
        connectedId = p.identifier
        connectedName = name
        savePaired(id: p.identifier, name: name)
        phase = .ready
        busy = false
        statusText = "Paired & connected to \(name)"
        isError = false
        readPersonalizedColor()
    }

    private func enqueueDirective(label: String, envelope: Data) {
        guard isReady, peripheral != nil, rxChar != nil else {
            statusText = "Connect a MagicBand+ in Settings first"
            isError = true
            return
        }
        enqueueOp(
            QueuedOp(
                label: label,
                streamId: MagicBandDirectProtocol.amaStreamGadget,
                payload: envelope,
                rawPacket: nil,
                isHandshake: false,
                completesHandshake: false
            )
        )
    }

    private func enqueueOp(_ op: QueuedOp, front: Bool = false) {
        if front {
            opQueue.insert(op, at: 0)
        } else {
            opQueue.append(op)
        }
        pumpQueue()
    }

    private func effectiveWriteType(for rx: CBCharacteristic) -> CBCharacteristicWriteType {
        if rx.properties.contains(.write) {
            return .withResponse
        }
        return .withoutResponse
    }

    private func pumpQueue() {
        guard let p = peripheral, let rx = rxChar else { return }
        if writeInFlight { return }

        if chunkQueue.isEmpty {
            if currentOpCompletesHandshake {
                currentOpCompletesHandshake = false
                currentOpIsHandshake = false
                completeHandshake()
                return
            }
            if opQueue.isEmpty {
                if handshakeStage == .complete {
                    phase = .ready
                    busy = false
                    if !currentOpLabel.isEmpty && !currentOpIsHandshake {
                        statusText = "Done: \(currentOpLabel)"
                    }
                    isError = false
                }
                return
            }
            let nextOp: QueuedOp = opQueue.removeFirst()
            currentOpLabel = nextOp.label
            currentOpIsHandshake = nextOp.isHandshake
            currentOpCompletesHandshake = nextOp.completesHandshake
            if let raw = nextOp.rawPacket {
                chunkQueue = [raw]
            } else {
                let tid: Int = nextTxnId
                nextTxnId = nextTxnId >= 15 ? 1 : (nextTxnId + 1)
                let writeType: CBCharacteristicWriteType = effectiveWriteType(for: rx)
                let localMax: Int = max(20, min(244, p.maximumWriteValueLength(for: writeType)))
                let maxLen: Int = bandPacketSize >= 20 ? min(localMax, bandPacketSize) : localMax
                chunkQueue = MagicBandDirectProtocol.frameAmaPacket(
                    streamId: nextOp.streamId,
                    payload: nextOp.payload,
                    txnId: tid,
                    maxWriteBytes: maxLen,
                    requestAck: false
                )
            }
            if !nextOp.isHandshake {
                phase = .busy
                busy = true
                statusText = "\(nextOp.label)..."
                isError = false
            }
        }

        let chunk: Data = chunkQueue.removeFirst()
        let writeType: CBCharacteristicWriteType = effectiveWriteType(for: rx)
        writeInFlight = true
        writeTimer?.invalidate()
        if writeType == .withResponse {
            writeTimer = Timer.scheduledTimer(withTimeInterval: 6.0, repeats: false) { [weak self] _ in
                guard let self = self, self.writeInFlight else { return }
                self.writeInFlight = false
                self.chunkQueue = []
                self.opQueue = []
                self.currentOpCompletesHandshake = false
                self.phase = self.isReady ? .ready : .error
                self.busy = false
                self.statusText = "Band did not confirm write — keep band awake and retry"
                self.isError = true
            }
            p.writeValue(chunk, for: rx, type: .withResponse)
        } else {
            p.writeValue(chunk, for: rx, type: .withoutResponse)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self = self else { return }
                self.writeInFlight = false
                self.pumpQueue()
            }
        }
    }

    private func savePaired(id: UUID, name: String) {
        pairedId = id
        pairedName = name
        UserDefaults.standard.set(id.uuidString, forKey: Self.pairedIdKey)
        UserDefaults.standard.set(name, forKey: Self.pairedNameKey)
    }
}

// MARK: - CBCentralManagerDelegate

extension MagicBandDirectClient: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            if let id = pendingConnectId {
                beginConnect(central, id: id)
            } else if pendingScan {
                beginScanning(central)
            }
        } else {
            updateForCentralState(central.state)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let services: [CBUUID] = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let localName: String? = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let matchesSaved: Bool = (pairedId == peripheral.identifier)
        if !matchesSaved && !looksLikeMagicBand(name: localName, advertServices: services) {
            return
        }
        peripherals[peripheral.identifier] = peripheral
        let label: String = (localName?.isEmpty == false) ? (localName ?? "MagicBand+") : "MagicBand+"
        upsertFound(id: peripheral.identifier, name: label, rssi: RSSI.intValue)
        if pendingConnectId == peripheral.identifier {
            beginConnect(central, id: peripheral.identifier)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        statusText = "Discovering MagicBand+ services..."
        isError = false
        peripheral.discoverServices([Self.amaServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        clearLink()
        phase = .error
        statusText = "Connect failed: \(error?.localizedDescription ?? "unknown")"
        isError = true
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let wasHandshaking: Bool = handshakeStage != .none && handshakeStage != .complete
        let hadError: Bool = error != nil || wasHandshaking
        clearLink()
        phase = wasHandshaking ? .error : .idle
        if wasHandshaking {
            statusText = "Band disconnected during handshake — hold band button until blue pulse and retry"
        } else {
            statusText = hadError ? "Band disconnected — tap Reconnect" : "Disconnected"
        }
        isError = hadError
    }
}

// MARK: - CBPeripheralDelegate

extension MagicBandDirectClient: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let err = error {
            phase = .error
            statusText = "Service discovery failed: \(err.localizedDescription)"
            isError = true
            return
        }
        guard let svc = peripheral.services?.first(where: { $0.uuid == Self.amaServiceUUID }) else {
            phase = .error
            statusText = "MagicBand+ control service (0xFE03) not found"
            isError = true
            return
        }
        peripheral.discoverCharacteristics([Self.amaRxUUID, Self.amaTxUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let err = error {
            phase = .error
            statusText = "Characteristics failed: \(err.localizedDescription)"
            isError = true
            return
        }
        let chars: [CBCharacteristic] = service.characteristics ?? []
        rxChar = chars.first(where: { $0.uuid == Self.amaRxUUID })
        txChar = chars.first(where: { $0.uuid == Self.amaTxUUID })
        guard rxChar != nil, let tx = txChar else {
            phase = .error
            statusText = "MagicBand+ AMA characteristics missing"
            isError = true
            return
        }
        // Enabling notifications on the encrypted TX characteristic triggers iOS Bluetooth pairing
        // and causes the band to send its 20-byte AMA Version packet (FE 03 03 00 ...).
        handshakeStage = .waitVersion
        statusText = "Accept Bluetooth pairing prompt if shown..."
        peripheral.setNotifyValue(true, for: tx)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let err = error {
            handshakeStage = .none
            phase = .error
            statusText = "Pairing required: \(err.localizedDescription)"
            isError = true
            return
        }
        beginHandshakeWatchdog()
        if handshakeStage == .waitVersion {
            statusText = "Waiting for MagicBand+ AMA handshake..."
            isError = false
            handshakeStepTimer?.invalidate()
            handshakeStepTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                self?.startAmaControlHandshake()
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        writeTimer?.invalidate()
        writeTimer = nil
        writeInFlight = false
        if let err = error {
            chunkQueue = []
            opQueue = []
            currentOpCompletesHandshake = false
            phase = isReady ? .ready : .error
            busy = false
            statusText = "Write failed: \(err.localizedDescription)"
            isError = true
            return
        }
        pumpQueue()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }

        // 1. Check for the 20-byte AMA Transport Version Packet (FE 03 03 00 <pktSize> <maxTx> ...).
        if let ver = MagicBandDirectProtocol.parseAmaVersionPacket(data) {
            if ver.packetSize >= 20 {
                bandPacketSize = max(20, min(244, ver.packetSize))
            }
            if handshakeStage == .waitVersion {
                startAmaControlHandshake()
            }
            return
        }

        // 2. Feed multi-stream AMA reassembler (Stream 0 Control & Stream 6 Alexa Gadgets).
        guard let frame = reassembler.feed(data) else { return }
        if frame.ackRequested {
            let ack: Data = MagicBandDirectProtocol.buildAmaAck(streamId: frame.streamId, txnId: frame.txnId, success: true)
            enqueueOp(
                QueuedOp(
                    label: "AMA ACK",
                    streamId: frame.streamId,
                    payload: Data(),
                    rawPacket: ack,
                    isHandshake: true,
                    completesHandshake: false
                ),
                front: true
            )
        }

        if frame.streamId == MagicBandDirectProtocol.amaStreamControl {
            guard let ctrl = MagicBandDirectProtocol.parseControlEnvelope(frame.payload) else { return }
            if ctrl.isResponse {
                if ctrl.command == MagicBandDirectProtocol.cmdGetDeviceInformation && !ctrl.deviceName.isEmpty {
                    connectedName = ctrl.deviceName
                } else if ctrl.command == MagicBandDirectProtocol.cmdGetDeviceFeatures {
                    sendDiscoverHandshake()
                }
            } else if ctrl.command == MagicBandDirectProtocol.cmdGetCentralInformation {
                sendCentralInfoReply()
            }
            return
        }

        if frame.streamId == MagicBandDirectProtocol.amaStreamGadget {
            guard let evt = MagicBandDirectProtocol.parseEnvelope(frame.payload) else { return }
            if evt.name == MagicBandDirectProtocol.evtDiscoverResponse {
                if handshakeStage == .waitDiscoverResponse {
                    handshakeStage = .waitCentralInfo
                    statusText = "Handshake 3/3: Confirming link..."
                    isError = false
                    handshakeStepTimer?.invalidate()
                    handshakeStepTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
                        guard let self = self, self.handshakeStage == .waitCentralInfo else { return }
                        self.completeHandshake()
                    }
                }
            } else if evt.name == "PersonalizedColorStatus" {
                if let colors = MagicBandDirectProtocol.parsePersonalizedColorStatus(evt.innerProtobuf) {
                    bandColors = colors
                }
            } else if evt.name == "Ack" {
                if handshakeStage == .complete {
                    statusText = "Band confirmed: \(currentOpLabel)"
                    isError = false
                }
            }
        }
    }
}
