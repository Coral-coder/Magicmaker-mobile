import CoreBluetooth
import Foundation

/// Hears Galaxy's Edge droids and talks to them, ported from ruthsarian's Droid Toolbox
/// (Droid-Toolbox.ino, v0.83). This is the half of the toolbox an iPhone can do natively: scanning
/// for droids and connecting over GATT to play sounds and set volume. Broadcasting beacons is not
/// here: iOS cannot put manufacturer data on air itself, so beacons go out through the app's relay
/// (see DroidsScreen).
///
/// It runs its own CBCentralManager, separate from the app's scan/relay central (BleCentral), so it
/// never disturbs transmit or the relay links. It only scans while the Droids screen is on and
/// stops once a droid is connected, to keep radio contention with the main scan low.
final class DroidController: NSObject, ObservableObject {

    // MARK: - GATT (droid service, from the .ino)

    static let serviceUUID = CBUUID(string: "09b600a0-3e42-41fc-b474-e9c0c8f0c801")
    static let cmdCharUUID = CBUUID(string: "09b600b1-3e42-41fc-b474-e9c0c8f0c801")
    static let notifyCharUUID = CBUUID(string: "09b600b0-3e42-41fc-b474-e9c0c8f0c801")

    /// Droid command bytes, exactly as the .ino writes them.
    private enum Cmd {
        static let login: [UInt8]      = [0x22, 0x20, 0x01]            // written twice on connect
        static let activateA: [UInt8]  = [0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x1f, 0x07]
        static let activateB: [UInt8]  = [0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x18, 0x00]
        static let playNext: [UInt8]   = [0x26, 0x42, 0x0f, 0x43, 0x44, 0x00, 0x1c]

        static func setGroup(_ group: Int) -> [UInt8] {
            return [0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x1f, UInt8(((group % 12) + 12) % 12)]
        }
        static func playTrack(_ track: Int) -> [UInt8] {
            return [0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x18, UInt8(track & 0xFF)]
        }
        /// Volume 0...31 (0x00...0x1f). The .ino maps a 0...100 scale with value = percent / 3.2.
        static func setVolume(percent: Int) -> [UInt8] {
            let clamped = min(max(percent, 0), 100)
            let value = UInt8(min(Int(Double(clamped) / 3.2), 0x1f))
            return [0x27, 0x42, 0x0f, 0x44, 0x44, 0x00, 0x0e, value]
        }
    }

    /// The number of sound groups a droid exposes (the .ino cycles groups 0...11).
    static let groupCount = 12

    // MARK: - Heard droids

    struct HeardDroid: Identifiable {
        let id: UUID
        var rssi: Int
        var personalityName: String
        var affiliationName: String
        var paired: Bool
        var lastSeen: Date
        var peripheral: CBPeripheral
    }

    @Published private(set) var droids: [HeardDroid] = []
    @Published private(set) var scanning = false
    @Published private(set) var bluetoothReady = false
    @Published private(set) var statusText = "Tap SCAN to look for droids"
    /// The connected droid's peripheral id, or nil when none.
    @Published private(set) var connectedId: UUID?
    @Published private(set) var connectingId: UUID?
    /// 0...100; the droid's scale is cosmetic (mapped to 0...31 on send).
    @Published var volumePercent: Double = 50

    var isConnected: Bool { connectedId != nil }

    /// Drop a heard droid this many seconds after its last advertisement.
    private let staleAfter: TimeInterval = 12

    private var manager: CBCentralManager?
    /// Retained so CoreBluetooth keeps the connection (it drops unreferenced peripherals).
    private var connected: CBPeripheral?
    private var cmdChar: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withoutResponse
    /// Pending writes, drained one every `writeGapMs` so a droid does not miss a burst.
    private var writeQueue: [[UInt8]] = []
    private var draining = false
    private let writeGapMs = 120

    // MARK: - Lifecycle

    /// Create the radio on first use (not at launch), like BleCentral.
    func activate() {
        if manager == nil {
            manager = CBCentralManager(delegate: self, queue: .main, options: nil)
        }
    }

    func startScan() {
        activate()
        guard let manager, manager.state == .poweredOn else {
            // centralManagerDidUpdateState starts it once the radio is ready.
            scanning = false
            return
        }
        guard connectedId == nil else { return }
        droids.removeAll()
        manager.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        scanning = true
        statusText = bluetoothReady ? "Scanning for droids…" : "Scanning · turn on Bluetooth"
    }

    func stopScan() {
        manager?.stopScan()
        scanning = false
    }

    func connect(_ droid: HeardDroid) {
        activate()
        guard let manager else { return }
        stopScan()
        connectingId = droid.id
        connectedId = nil
        connected = droid.peripheral
        droid.peripheral.delegate = self
        statusText = "Connecting to \(droid.personalityName)…"
        manager.connect(droid.peripheral, options: nil)
    }

    func disconnect() {
        if let manager, let connected {
            manager.cancelPeripheralConnection(connected)
        }
        clearConnection()
        statusText = "Disconnected"
    }

    private func clearConnection() {
        connected = nil
        cmdChar = nil
        connectedId = nil
        connectingId = nil
        writeQueue.removeAll()
        draining = false
    }

    // MARK: - Droid commands

    func playActivation() {
        enqueue([Cmd.activateA, Cmd.activateB])
    }

    func playTrack(group: Int, track: Int) {
        enqueue([Cmd.setGroup(group), Cmd.playTrack(track)])
    }

    func playNextTrack() {
        enqueue([Cmd.playNext])
    }

    func sendVolume() {
        enqueue([Cmd.setVolume(percent: Int(volumePercent.rounded()))])
    }

    // MARK: - Write queue

    private func enqueue(_ commands: [[UInt8]]) {
        guard connectedId != nil, cmdChar != nil else {
            statusText = "Connect to a droid first"
            return
        }
        writeQueue.append(contentsOf: commands)
        drainWrites()
    }

    private func drainWrites() {
        if draining { return }
        guard let peripheral = connected, let cmdChar, !writeQueue.isEmpty else { return }
        draining = true
        let bytes = writeQueue.removeFirst()
        peripheral.writeValue(Data(bytes), for: cmdChar, type: writeType)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(writeGapMs)) { [weak self] in
            guard let self else { return }
            self.draining = false
            self.drainWrites()
        }
    }

    // MARK: - Scan upkeep

    private func upsert(_ peripheral: CBPeripheral, rssi: Int, decoded: DroidBeacons.DecodedDroid) {
        let id = peripheral.identifier
        let now = Date()
        if let index = droids.firstIndex(where: { $0.id == id }) {
            droids[index].rssi = rssi
            droids[index].personalityName = decoded.personalityName
            droids[index].affiliationName = decoded.affiliationName
            droids[index].paired = decoded.paired
            droids[index].lastSeen = now
            droids[index].peripheral = peripheral
        } else {
            droids.append(HeardDroid(
                id: id,
                rssi: rssi,
                personalityName: decoded.personalityName,
                affiliationName: decoded.affiliationName,
                paired: decoded.paired,
                lastSeen: now,
                peripheral: peripheral
            ))
        }
        droids.removeAll(where: { now.timeIntervalSince($0.lastSeen) > staleAfter && $0.id != connectedId })
        droids.sort(by: { $0.rssi > $1.rssi })
    }
}

// MARK: - CBCentralManagerDelegate

extension DroidController: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothReady = central.state == .poweredOn
        switch central.state {
        case .poweredOn:
            if scanning, connectedId == nil {
                startScan()
            } else if !scanning {
                statusText = "Tap SCAN to look for droids"
            }
        case .poweredOff:
            scanning = false
            statusText = "Turn on Bluetooth"
            clearConnection()
        case .unauthorized:
            statusText = "Allow Bluetooth in Settings"
        default:
            statusText = "Bluetooth unavailable"
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        // A real droid advertises under the local name "DROID".
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        guard advName == "DROID" else { return }
        guard let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data else { return }
        guard let decoded = DroidBeacons.decodeDroid(manufacturerData: [UInt8](mfg)) else { return }
        // 127 is CoreBluetooth's "RSSI not available".
        let rssi = RSSI.intValue
        if rssi == 127 { return }
        upsert(peripheral, rssi: rssi, decoded: decoded)
        if scanning { statusText = "Heard \(droids.count) droid\(droids.count == 1 ? "" : "s")" }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        statusText = "Finding droid controls…"
        peripheral.delegate = self
        peripheral.discoverServices([DroidController.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        clearConnection()
        statusText = "Couldn't connect — try again"
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        if peripheral.identifier == connectedId || peripheral.identifier == connectingId {
            clearConnection()
            statusText = error == nil ? "Droid disconnected" : "Droid link dropped"
        }
    }
}

// MARK: - CBPeripheralDelegate

extension DroidController: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else {
            disconnect()
            statusText = "Droid service not found"
            return
        }
        guard let service = services.first(where: { $0.uuid == DroidController.serviceUUID }) else {
            disconnect()
            statusText = "Droid service not found"
            return
        }
        peripheral.discoverCharacteristics(
            [DroidController.cmdCharUUID, DroidController.notifyCharUUID],
            for: service
        )
    }

    func peripheral(_ peripheral: CBPeripheral,
                   didDiscoverCharacteristicsFor service: CBService,
                   error: Error?) {
        guard error == nil, let characteristics = service.characteristics else {
            disconnect()
            statusText = "Droid controls not found"
            return
        }
        guard let cmd = characteristics.first(where: { $0.uuid == DroidController.cmdCharUUID }) else {
            disconnect()
            statusText = "Droid controls not found"
            return
        }
        cmdChar = cmd
        writeType = cmd.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        connectedId = peripheral.identifier
        connectingId = nil
        statusText = "Connected"
        // Log in (twice, as the droid expects), then the activation chirp, as the .ino does.
        enqueue([Cmd.login, Cmd.login, Cmd.activateA, Cmd.activateB])
    }
}
