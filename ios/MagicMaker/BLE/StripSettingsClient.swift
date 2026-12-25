import CoreBluetooth
import Foundation

/// Bluetooth link to a MagicBand LED strip (firmware/magicband-esp32s3, 1.1+) for its settings.
///
/// The strip advertises service 3F040001 while it is awake. SETTINGS (3F040002, read) holds its
/// settings as "key=value" lines; COMMAND (3F040003, write) takes one console command such as
/// "leds 24"; REPLY (3F040004, notify) answers "ok", "ok restarting", "ok sleeping" or
/// "error: ...". After each "ok" the settings are read again. A command that restarts the strip
/// drops the link; the client links again on its own when the strip is back.
///
/// While the page is open and no strip is linked, the phone advertises service 3F040010: the
/// nRF52840 wake board (firmware/magicband-wake-nrf52840) hears it and wakes a sleeping strip.
///
/// Direct mode (firmware 1.2+, "SEND MY PATTERNS HERE"): the link stays up after the page closes,
/// and every packet the app transmits is also written to the strip as "packet HEX"
/// (BleTransmitter), so the strip plays the app's patterns with no transmitter.
enum StripUUIDs {
    static let service = CBUUID(string: "3F040001-74B3-44E0-ADD8-BD9661C7E3FA")
    static let settings = CBUUID(string: "3F040002-74B3-44E0-ADD8-BD9661C7E3FA")
    static let command = CBUUID(string: "3F040003-74B3-44E0-ADD8-BD9661C7E3FA")
    static let reply = CBUUID(string: "3F040004-74B3-44E0-ADD8-BD9661C7E3FA")
    static let wake = CBUUID(string: "3F040010-74B3-44E0-ADD8-BD9661C7E3FA")
}

/// Header pins of the Seeed Studio XIAO ESP32-S3: label and GPIO number.
struct StripPin: Identifiable, Equatable {
    let label: String
    let gpio: Int
    var id: Int { gpio }

    static let all: [StripPin] = [
        StripPin(label: "D0", gpio: 1), StripPin(label: "D1", gpio: 2), StripPin(label: "D2", gpio: 3),
        StripPin(label: "D3", gpio: 4), StripPin(label: "D4", gpio: 5), StripPin(label: "D5", gpio: 6),
        StripPin(label: "D6", gpio: 43), StripPin(label: "D7", gpio: 44), StripPin(label: "D8", gpio: 7),
        StripPin(label: "D9", gpio: 8), StripPin(label: "D10", gpio: 9),
    ]

    /// Pins that can wake the chip from deep sleep (D6 and D7 cannot).
    static let wakeCapable: [StripPin] = all.filter { $0.gpio >= 1 && $0.gpio <= 9 }

    static func label(_ gpio: Int) -> String {
        if gpio < 0 { return "NONE" }
        return all.first(where: { $0.gpio == gpio })?.label ?? "GPIO\(gpio)"
    }
}

final class StripSettingsClient: NSObject, ObservableObject {
    /// One link for the settings page and direct mode.
    static let shared: StripSettingsClient = StripSettingsClient()

    enum Phase: Equatable {
        case idle
        case bluetoothOff
        case notAllowed
        case searching
        case connecting
        case reading
        case ready
        case restarting
    }

    struct Found: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var found: [Found] = []
    @Published private(set) var linkedID: UUID?
    @Published private(set) var linkedName: String = ""
    /// The strip's settings, from its SETTINGS characteristic.
    @Published private(set) var values: [String: String] = [:]
    @Published private(set) var replyText: String = ""
    @Published private(set) var replyIsError: Bool = false
    /// A command is waiting for the strip's answer.
    @Published private(set) var busy: Bool = false
    /// The phone is advertising the wake call for the nRF wake board.
    @Published private(set) var callingAwake: Bool = false

    private static let lastStripKey = "strip_settings_last_id"
    private static let directKey = "strip_direct"

    /// Send every pattern the app transmits to this strip too (kept on between launches).
    @Published private(set) var direct: Bool = UserDefaults.standard.bool(forKey: StripSettingsClient.directKey)
    private var pageOpen: Bool = false
    /// The command written last, waiting for its answer.
    private var inFlight: String = ""
    /// Patterns the strip heard and kept (firmware 2.1 `learn on`), read one at a time with `heard N`.
    @Published private(set) var heardRead: [(hex: String, rssi: Int)] = []
    @Published private(set) var heardReading: Bool = false
    private var heardWanted: Int = 0

    private var central: CBCentralManager?
    private var advertiser: CBPeripheralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var settingsChar: CBCharacteristic?
    private var commandChar: CBCharacteristic?
    private var active: Bool = false
    private var queue: [String] = []
    private var wanted: UUID? = {
        guard let text = UserDefaults.standard.string(forKey: StripSettingsClient.lastStripKey) else { return nil }
        return UUID(uuidString: text)
    }()

    override init() {
        super.init()
    }

    // MARK: Page lifetime

    func start() {
        pageOpen = true
        activate()
    }

    func stop() {
        pageOpen = false
        if !direct { deactivate() }
    }

    /// Turns direct mode on or off. On keeps the link up when the page closes.
    func setDirect(_ on: Bool) {
        direct = on
        UserDefaults.standard.set(on, forKey: Self.directKey)
        if on {
            activate()
        } else {
            queue.removeAll(where: { $0.hasPrefix("packet ") })
            if !pageOpen { deactivate() }
        }
    }

    /// At launch: links the strip again when direct mode was left on.
    func resumeDirectIfOn() {
        if direct { activate() }
    }

    /// Direct mode is on and the strip is linked, so sends can go to it.
    var directReady: Bool {
        direct && phase == .ready && commandChar != nil
    }

    /// Direct mode: hands a packet the app is transmitting to the strip. True when the strip is
    /// linked and will get it. A newer packet replaces one still waiting to go.
    @discardableResult
    func sendDirect(hex: String) -> Bool {
        guard direct, phase == .ready, commandChar != nil else { return false }
        let clean = String(hex.uppercased().filter { $0.isHexDigit })
        guard clean.count >= 4, clean.count <= 62, clean.count % 2 == 0 else { return false }
        queue.removeAll(where: { $0.hasPrefix("packet ") })
        queue.append("packet " + clean)
        pump()
        return true
    }

    private func activate() {
        active = true
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main, options: nil)
        } else {
            beginSearch()
        }
        if advertiser == nil {
            advertiser = CBPeripheralManager(delegate: self, queue: .main, options: nil)
        } else {
            updateWakeCall()
        }
    }

    private func deactivate() {
        active = false
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        // Forget the handle so a reopen searches and reconnects instead of waiting on a dead one.
        peripheral = nil
        advertiser?.stopAdvertising()
        callingAwake = false
        // A read in progress ends with the link, so the UI doesn't stay stuck on "READING".
        heardReading = false
        heardWanted = 0
        queue.removeAll()
        busy = false
        phase = .idle
    }

    // MARK: Actions

    /// Links to another strip from the list.
    func choose(_ id: UUID) {
        guard id != linkedID else { return }
        wanted = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastStripKey)
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        resetLink()
        if let p = peripherals[id] { connect(p) }
    }

    /// Sends one console command (see the firmware README); the answer lands in `replyText`.
    func send(_ command: String) {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        queue.append(text)
        pump()
    }

    /// Queues `heard 0` to `heard count-1`; the answers collect in `heardRead`.
    func readHeard(count: Int) {
        guard count > 0, !heardReading else { return }
        heardRead = []
        heardWanted = count
        heardReading = true
        for i in 0..<count { queue.append("heard \(i)") }
        pump()
    }

    func refresh() {
        guard let peripheral, let settingsChar else { return }
        peripheral.readValue(for: settingsChar)
    }

    // MARK: Values

    func string(_ key: String) -> String { values[key] ?? "" }

    func int(_ key: String) -> Int? { values[key].flatMap { Int($0) } }

    func flag(_ key: String, on: String) -> Bool { values[key] == on }

    // MARK: Internals

    private func pump() {
        guard !busy, !queue.isEmpty, phase == .ready, let peripheral, let commandChar else { return }
        let text = queue.removeFirst()
        busy = true
        inFlight = text
        // Patterns from the app don't fill the page's answer line.
        if !text.hasPrefix("packet ") {
            replyText = "SENDING: " + text.uppercased()
            replyIsError = false
        }
        peripheral.writeValue(Data(text.utf8), for: commandChar, type: .withResponse)
    }

    private func beginSearch() {
        guard active, let central, central.state == .poweredOn else { return }
        if peripheral == nil { phase = .searching }
        central.scanForPeripherals(withServices: [StripUUIDs.service],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        // A strip linked before, still known to iOS, can be linked without hearing it first.
        if peripheral == nil, let wanted,
           let known = central.retrievePeripherals(withIdentifiers: [wanted]).first {
            peripherals[wanted] = known
        }
        updateWakeCall()
    }

    private func connect(_ p: CBPeripheral) {
        guard let central else { return }
        peripheral = p
        p.delegate = self
        linkedID = p.identifier
        linkedName = found.first(where: { $0.id == p.identifier })?.name ?? (p.name ?? "STRIP")
        phase = .connecting
        central.connect(p, options: nil)
        updateWakeCall()
    }

    private func resetLink() {
        heardReading = false
        heardWanted = 0
        peripheral = nil
        settingsChar = nil
        commandChar = nil
        linkedID = nil
        busy = false
        queue.removeAll()
    }

    private func updateWakeCall() {
        guard let advertiser else { return }
        let want = active && advertiser.state == .poweredOn && phase != .ready && phase != .reading
        if want && !advertiser.isAdvertising {
            advertiser.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [StripUUIDs.wake]])
        } else if !want && advertiser.isAdvertising {
            advertiser.stopAdvertising()
        }
        callingAwake = want
    }

    private func setPhase(_ next: Phase) {
        phase = next
        updateWakeCall()
    }

    private func handleReply(_ text: String) {
        busy = false
        let sent = inFlight
        inFlight = ""
        if sent.hasPrefix("packet "), text == "ok" {
            pump()
            return
        }
        if heardReading, sent.hasPrefix("heard "), sent != "heard clear" {
            // "ok heard <rssi> <hex>"
            let parts = text.split(separator: " ")
            if parts.count == 4, parts[0] == "ok", parts[1] == "heard", let rssi = Int(parts[2]) {
                heardRead.append((hex: String(parts[3]), rssi: rssi))
            }
            heardWanted -= 1
            if heardWanted <= 0 || !queue.contains(where: { $0.hasPrefix("heard ") }) {
                heardReading = false
                heardWanted = 0
                replyText = ""
            }
            pump()
            return
        }
        replyIsError = text.hasPrefix("error")
        replyText = text.uppercased()
        if text.hasPrefix("ok restarting") {
            queue.removeAll()
            setPhase(.restarting)
        } else if text.hasPrefix("ok sleeping") {
            queue.removeAll()
            setPhase(.restarting)
        } else {
            refresh()
            pump()
        }
    }

    static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<eq])
            let value = String(line[line.index(after: eq)...])
            out[key] = value
        }
        return out
    }
}

// MARK: - CBCentralManagerDelegate

extension StripSettingsClient: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            beginSearch()
            if let wanted, let p = peripherals[wanted], peripheral == nil { connect(p) }
        case .unauthorized:
            setPhase(.notAllowed)
        case .poweredOff:
            resetLink()
            setPhase(.bluetoothOff)
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard active else { return }
        let id = peripheral.identifier
        peripherals[id] = peripheral
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = (advName ?? peripheral.name ?? "STRIP").uppercased()
        let rssi = RSSI.intValue == 127 ? -127 : RSSI.intValue
        if let index = found.firstIndex(where: { $0.id == id }) {
            found[index].name = name
            found[index].rssi = rssi
        } else {
            found.append(Found(id: id, name: name, rssi: rssi))
        }
        if id == linkedID { linkedName = name }
        // Link the strip linked last time, or the first one heard.
        if self.peripheral == nil && (wanted == nil || wanted == id) {
            wanted = id
            connect(peripheral)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastStripKey)
        setPhase(.reading)
        peripheral.discoverServices([StripUUIDs.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier, active else { return }
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        settingsChar = nil
        commandChar = nil
        busy = false
        guard active else { return }
        // Links again when the strip is back (after a restart, or when it wakes).
        if phase != .restarting { setPhase(.connecting) }
        updateWakeCall()
        central.connect(peripheral, options: nil)
    }
}

// MARK: - CBPeripheralDelegate

extension StripSettingsClient: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == StripUUIDs.service }) else { return }
        peripheral.discoverCharacteristics([StripUUIDs.settings, StripUUIDs.command, StripUUIDs.reply], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            switch c.uuid {
            case StripUUIDs.settings: settingsChar = c
            case StripUUIDs.command: commandChar = c
            case StripUUIDs.reply: peripheral.setNotifyValue(true, for: c)
            default: break
            }
        }
        if let settingsChar { peripheral.readValue(for: settingsChar) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        let text = String(decoding: data, as: UTF8.self)
        if characteristic.uuid == StripUUIDs.settings {
            values = Self.parse(text)
            if let name = values["name"], !name.isEmpty { linkedName = name.uppercased() }
            if phase != .ready {
                setPhase(.ready)
                if replyText.hasPrefix("OK RESTARTING") || replyText.hasPrefix("OK SLEEPING") {
                    replyText = "BACK ONLINE"
                }
            }
            pump()
        } else if characteristic.uuid == StripUUIDs.reply {
            handleReply(text)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            busy = false
            replyIsError = true
            replyText = "WRITE FAILED: " + error.localizedDescription.uppercased()
            pump()
        }
    }
}

// MARK: - CBPeripheralManagerDelegate (the wake call)

extension StripSettingsClient: CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        updateWakeCall()
    }
}
