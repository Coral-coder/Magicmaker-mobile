import SwiftUI
import CoreBluetooth

/// Stage 1 of the direct MagicBand+ ("Hawkeye") connection: scan for the band's AMA service
/// (0xFE03), connect, pair, discover the TX/RX characteristics, subscribe, and read device info.
/// No firmware is ever written to the band. This is the connection foundation; colour/animation
/// senders build on the same client in later stages.
///
/// Mirrors the project's existing GATT client style: a plain NSObject with a main-queue
/// CBCentralManager, so delegate callbacks land on the main thread and @Published updates are safe.
final class HawkeyeBandClient: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = HawkeyeBandClient()

    struct Found: Identifiable, Equatable {
        let id: UUID
        let name: String
        let rssi: Int
    }

    @Published var status: String = "Idle"
    @Published var scanning: Bool = false
    @Published var connected: Bool = false
    @Published var servicesReady: Bool = false
    @Published var found: [Found] = []
    @Published var deviceInfoHex: String = ""
    @Published var lastResponseHex: String = ""
    @Published var log: [String] = []

    private let serviceUUID = CBUUID(string: HawkeyeBand.serviceUUID)
    private let txUUID = CBUUID(string: HawkeyeBand.txCharacteristicUUID)
    private let rxUUID = CBUUID(string: HawkeyeBand.rxCharacteristicUUID)

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var wantScan: Bool = false

    private func note(_ s: String) {
        log.append(s)
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    func start() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        }
        wantScan = true
        if central?.state == .poweredOn { beginScan() }
    }

    private func beginScan() {
        guard let central, central.state == .poweredOn else { return }
        found = []
        peripherals = [:]
        scanning = true
        status = "Scanning for MagicBand+…"
        note("scan: looking for AMA service 0xFE03")
        central.scanForPeripherals(withServices: [serviceUUID], options: nil)
    }

    func stopScan() {
        central?.stopScan()
        scanning = false
    }

    func connect(_ id: UUID) {
        guard let central, let p = peripherals[id] else { return }
        stopScan()
        peripheral = p
        p.delegate = self
        status = "Connecting to \(p.name ?? "band")…"
        note("connect: \(p.name ?? id.uuidString)")
        central.connect(p, options: nil)
    }

    func disconnect() {
        if let central, let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        connected = false
        servicesReady = false
        tx = nil
        rx = nil
        status = "Disconnected"
    }

    /// Send a parameterless read command (e.g. GetDeviceInformation) as a ControlEnvelope.
    /// Best-effort probe: if the band needs the AMA transport handshake first, it may not reply —
    /// that is expected at stage 1 and does not affect the connect/subscribe milestone.
    func readDeviceInformation() {
        send(HawkeyeBand.readEnvelope(.getDeviceInformation), label: "GetDeviceInformation")
    }

    func readFirmwareInformation() {
        send(HawkeyeBand.readEnvelope(.getFirmwareInformation), label: "GetFirmwareInformation (read-only)")
    }

    private func send(_ bytes: [UInt8], label: String) {
        guard let p = peripheral, let tx else {
            note("send \(label): not ready (no TX characteristic)")
            return
        }
        let type: CBCharacteristicWriteType = tx.properties.contains(.write) ? .withResponse : .withoutResponse
        p.writeValue(Data(bytes), for: tx, type: type)
        note("send \(label): \(HawkeyeProtobuf.hex(bytes))")
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            note("bluetooth on")
            if wantScan { beginScan() }
        case .poweredOff:
            status = "Bluetooth is off"
        case .unauthorized:
            status = "Bluetooth permission needed (Settings → MagicMaker)"
        default:
            status = "Bluetooth unavailable"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        peripherals[id] = peripheral
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? "MagicBand+"
        let entry = Found(id: id, name: name, rssi: RSSI.intValue)
        if let idx = found.firstIndex(where: { $0.id == id }) {
            found[idx] = entry
        } else {
            found.append(entry)
            note("found: \(name) (\(RSSI.intValue) dBm)")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connected = true
        status = "Connected — discovering services…"
        note("connected; discovering 0xFE03")
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connected = false
        status = "Connect failed: \(error?.localizedDescription ?? "unknown")"
        note("connect failed: \(error?.localizedDescription ?? "unknown")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        connected = false
        servicesReady = false
        tx = nil
        rx = nil
        status = "Disconnected"
        note("disconnected: \(error?.localizedDescription ?? "clean")")
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            note("service discovery error: \(error.localizedDescription)")
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            status = "AMA service not found on this device"
            note("0xFE03 not present")
            return
        }
        note("service 0xFE03 found; discovering characteristics")
        peripheral.discoverCharacteristics([txUUID, rxUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            note("characteristic discovery error: \(error.localizedDescription)")
            return
        }
        for ch in service.characteristics ?? [] {
            if ch.uuid == txUUID { tx = ch; note("TX characteristic ready") }
            if ch.uuid == rxUUID {
                rx = ch
                peripheral.setNotifyValue(true, for: ch)
                note("RX characteristic ready; subscribing (may prompt to pair)")
            }
        }
        if tx != nil && rx != nil {
            servicesReady = true
            status = "Ready — band connected"
        } else {
            status = "Connected, but TX/RX characteristics missing"
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            note("subscribe error: \(error.localizedDescription)")
            return
        }
        if characteristic.uuid == rxUUID && characteristic.isNotifying {
            note("subscribed to RX — reading device info")
            readDeviceInformation()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { note("write error: \(error.localizedDescription)") }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            note("notify error: \(error.localizedDescription)")
            return
        }
        guard let data = characteristic.value else { return }
        let hex = HawkeyeProtobuf.hex([UInt8](data))
        lastResponseHex = hex
        if deviceInfoHex.isEmpty { deviceInfoHex = hex }
        note("RX \(data.count)B: \(hex)")
    }
}

/// The "Connect to MagicBand" screen, presented from Settings in either theme.
struct HawkeyeBandView: View {
    @ObservedObject private var client = HawkeyeBandClient.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                Section {
                    Text(client.status)
                        .font(.system(.footnote, design: .monospaced))
                    HStack {
                        Button(client.scanning ? "Scanning…" : "Scan") { client.start() }
                            .disabled(client.scanning)
                        Spacer()
                        if client.connected {
                            Button("Disconnect", role: .destructive) { client.disconnect() }
                        }
                    }
                } header: {
                    Text("Status")
                }

                if !client.found.isEmpty && !client.connected {
                    Section {
                        ForEach(client.found) { band in
                            Button {
                                client.connect(band.id)
                            } label: {
                                HStack {
                                    Text(band.name)
                                    Spacer()
                                    Text("\(band.rssi) dBm").foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text("MagicBands found")
                    }
                }

                if client.servicesReady {
                    Section {
                        Button("Read device info") { client.readDeviceInformation() }
                        Button("Read firmware version (read-only)") { client.readFirmwareInformation() }
                        if !client.lastResponseHex.isEmpty {
                            Text("Last reply: \(client.lastResponseHex)")
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    } header: {
                        Text("Band")
                    } footer: {
                        Text("Stage 1 proves the connection. Colour and animation controls come next.")
                    }
                }

                Section {
                    ForEach(Array(client.log.suffix(40).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Log")
                }
            }
            .navigationTitle("Connect to MagicBand")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
