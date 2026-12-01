import Foundation

enum RelayBackend: String, CaseIterable, Identifiable {
    case androidBle
    case esp32
    case androidWifi

    var id: String { rawValue }

    var label: String {
        switch self {
        case .androidBle: return "Android BLE"
        case .esp32: return "ESP32"
        case .androidWifi: return "WiFi Hotspot"
        }
    }

    // Both BLE backends link over the same relay GATT service; the ESP32 firmware
    // implements the same contract, so the transmit path is identical.
    var usesBleRelayLink: Bool { self == .androidBle || self == .esp32 }
    var usesWifiRelay: Bool { self == .androidWifi }

    static func load() -> RelayBackend {
        let raw = UserDefaults.standard.string(forKey: "relay_backend") ?? RelayBackend.androidBle.rawValue
        if raw == "androidLocal" { return .androidBle }
        return RelayBackend(rawValue: raw) ?? .androidBle
    }

    static func save(_ backend: RelayBackend) {
        UserDefaults.standard.set(backend.rawValue, forKey: "relay_backend")
    }
}

extension RelayBackend {
    /// The Bluetooth link this backend transmits through; nil for the WiFi hotspot.
    var link: RelayLinkKind? {
        switch self {
        case .esp32: return .esp32
        case .androidBle: return .android
        case .androidWifi: return nil
        }
    }

    init(link: RelayLinkKind) {
        switch link {
        case .esp32: self = .esp32
        case .android: self = .androidBle
        }
    }
}

/// The LINK selector's choice (AUTO, or one transmitter pinned). `RelayBackend.load()` stays the
/// backend sends go through right now: in AUTO the transmit router writes it, in a pinned mode it
/// is that mode's backend.
extension RelayMode {
    /// Capitalised: a choice for this device, kept out of library exports.
    private static let storeKey: String = "MMRelayMode"
    private static var cached: RelayMode? = nil

    /// Read on every advertisement, so the stored value is read once and kept.
    static func load() -> RelayMode {
        if let cached { return cached }
        let defaults = UserDefaults.standard
        let mode: RelayMode = RelayMode.resolve(
            storedMode: defaults.string(forKey: storeKey),
            storedBackend: defaults.string(forKey: "relay_backend")
        )
        // Settled now: a backend saved later (the router's own choice in AUTO) never re-reads as a pin.
        if defaults.string(forKey: storeKey) == nil {
            defaults.set(mode.rawValue, forKey: storeKey)
        }
        cached = mode
        return mode
    }

    static func save(_ mode: RelayMode) {
        cached = mode
        UserDefaults.standard.set(mode.rawValue, forKey: storeKey)
    }

    /// The backend this mode pins; nil for AUTO.
    var pinnedBackend: RelayBackend? {
        switch self {
        case .auto: return nil
        case .esp32: return .esp32
        case .androidBle: return .androidBle
        case .androidWifi: return .androidWifi
        }
    }
}

enum RelaySettings {
    private static let ipKey = "android_relay_ip"
    private static let portKey = "android_relay_port"

    static var androidRelayIP: String {
        get { UserDefaults.standard.string(forKey: ipKey) ?? "192.168.43.1" }
        set { UserDefaults.standard.set(newValue, forKey: ipKey) }
    }

    static var androidRelayPort: Int {
        get {
            let p = UserDefaults.standard.integer(forKey: portKey)
            return p == 0 ? 8765 : p
        }
        set { UserDefaults.standard.set(newValue, forKey: portKey) }
    }

    // The IP is raw user text saved on every keystroke, so never force-unwrap it.
    static var androidBaseURL: URL {
        var host: String = androidRelayIP
        var port: Int = androidRelayPort
        // Android's RELAY tab shows the address with its port; a pasted "ip:port" is split here
        // rather than in the field, which is saved on every keystroke.
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
           let pastedPort = Int(parts[1]), pastedPort > 0, pastedPort <= 65_535 {
            host = String(parts[0])
            port = pastedPort
        }
        if let url = URL(string: "http://\(host):\(port)") { return url }
        if let fallback = URL(string: "http://192.168.43.1:\(port)") { return fallback }
        return URL(fileURLWithPath: "/")
    }
}

struct AndroidPairingInfo: Equatable {
    var ssid = ""
    var password = ""
    var ip = ""
    var port = 8765

    static func parse(_ json: [String: Any]) -> AndroidPairingInfo? {
        guard json["magicmaker"] as? Bool == true || json["ssid"] != nil else { return nil }
        var info = AndroidPairingInfo()
        info.ssid = json["ssid"] as? String ?? ""
        info.password = json["password"] as? String ?? ""
        info.ip = json["ip"] as? String ?? ""
        info.port = json["port"] as? Int ?? 8765
        return info.ssid.isEmpty ? nil : info
    }

    static func parseWiFiQR(_ string: String) -> AndroidPairingInfo? {
        guard string.hasPrefix("WIFI:") else { return nil }
        var ssid = ""
        var password = ""
        let parts = string.dropFirst(5).split(separator: ";", omittingEmptySubsequences: false)
        for part in parts {
            let p = String(part)
            if p.hasPrefix("S:") { ssid = String(p.dropFirst(2)).replacingOccurrences(of: "\\;", with: ";") }
            if p.hasPrefix("P:") { password = String(p.dropFirst(2)).replacingOccurrences(of: "\\;", with: ";") }
        }
        guard !ssid.isEmpty else { return nil }
        var info = AndroidPairingInfo()
        info.ssid = ssid
        info.password = password
        info.ip = "192.168.43.1"
        info.port = 8765
        return info
    }
}
