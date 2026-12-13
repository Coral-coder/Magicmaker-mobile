import Foundation

@MainActor
final class BleTransmitter {
    var onStatus: ((String) -> Void)?

    private unowned let central: BleCentral
    private let wifiRelay = AndroidWifiRelayClient.shared

    /// esp32_magicband timing: 420ms wakeup prelude, 2s command burst
    private enum Timing {
        static let burstMs = 2_000.0
        static let wakeupGapMs = 420.0
        static let wakeupPreludeMs = 420.0
        static let pingBurstMs = 2_000.0
        static let starlightBurstMs = 500.0
    }

    var relayBackend: RelayBackend = RelayBackend.load() {
        didSet { RelayBackend.save(relayBackend) }
    }

    init(central: BleCentral) {
        self.central = central
        // Both links report: the one that transmits and the one kept up beside it.
        central.espGatt.onStatus = { [weak self] msg in
            guard RelayBackend.load().usesBleRelayLink else { return }
            self?.onStatus?(msg)
        }
        central.androidGatt.onStatus = { [weak self] msg in
            guard RelayBackend.load().usesBleRelayLink else { return }
            self?.onStatus?(msg)
        }
        wifiRelay.onStatus = { [weak self] msg in
            guard RelayBackend.load().usesWifiRelay else { return }
            self?.onStatus?(msg)
        }
        // Direct mode left on last time: link the strip again.
        StripSettingsClient.shared.resumeDirectIfOn()
    }

    var relayStatus: String {
        switch relayBackend {
        case .androidWifi:
            return wifiRelay.lastStatus
        case .androidBle, .esp32:
            return central.relayStatus
        }
    }

    var androidRelayReady: Bool {
        relayBackend = RelayBackend.load()
        switch relayBackend {
        case .androidBle, .esp32:
            return central.relayGatt.isReady
        case .androidWifi:
            return wifiRelay.lastStatus.contains("Connected")
        }
    }

    func reconnectRelay() {
        relayBackend = RelayBackend.load()
        guard relayBackend.usesBleRelayLink else {
            if relayBackend.usesWifiRelay {
                wifiRelay.refreshStatus()
            }
            return
        }
        central.reconnectRelay()
    }

    func startRelayDiscovery() {
        relayBackend = RelayBackend.load()
        guard relayBackend.usesBleRelayLink else { return }
        central.startRelayDiscovery()
    }

    func transmitPacket(_ packet: MagicPacket, onComplete: @escaping () -> Void) {
        if packet.typeInfo == "starlight" {
            transmit(hex: packet.hex, durationMs: Timing.starlightBurstMs, onComplete: onComplete)
        } else if packet.typeInfo == "ping" || packet.hex.uppercased() == PresetCatalog.wakeupPing.uppercased() {
            transmit(hex: packet.hex, durationMs: Timing.pingBurstMs, onComplete: onComplete)
        } else {
            transmitWithWakeup(hex: packet.hex, onComplete: onComplete)
        }
    }

    func transmit(hex: String, durationMs: Double, onComplete: @escaping () -> Void) {
        transmit(hex: hex, durationMs: durationMs, onResult: { _ in onComplete() })
    }

    /// The wake preamble the relays are set to (SETTINGS), as MagicStore reads it: how long a
    /// relay's own wake ping runs ahead of a band command.
    private static func wakeLeadMs() -> Int {
        let value: Any? = UserDefaults.standard.object(forKey: "wakeup_preamble_ms")
        var ms: Int = TransmitTiming.defaultWakeupPreludeMs
        if let number = value as? NSNumber {
            ms = number.intValue
        } else if let text = value as? String, let parsed = Int(text) {
            ms = parsed
        }
        return min(max(ms, TransmitTiming.minWakeupPreludeMs), TransmitTiming.maxWakeupPreludeMs)
    }

    /// Every packet this iPhone hands to a relay passes here on its way out, with the hex that
    /// really goes on air: it is noted as our own (RecentTx), so the scan never stores or answers
    /// it, and when the ESP32 sends it the Android phone is told first (`tx_notice`), so its scan
    /// does not store it either. The notice goes to the other link and never holds up the send.
    /// `wake`: the relay sends its wake ping ahead of a band command (false for a raw burst).
    static func noteOnAir(hex: String, durationMs: Int, link: RelayLinkKind?, central: BleCentral, wake wakeAllowed: Bool = true) {
        let lead: Int = wakeAllowed ? wakeLeadMs() : 0
        let source: String = link?.rawValue ?? "wifi"
        if link == .esp32, central.androidGatt.isCommandReady {
            let wake: Bool = lead > 0 && RecentTx.takesWakeLead(hex)
            let onAirMs: Int = max(durationMs, 0) + (wake ? lead : 0)
            central.androidGatt.sendTxNotice(hex: hex, durationMs: onAirMs, source: "esp32")
            if wake {
                central.androidGatt.sendTxNotice(hex: PacketBuilder.wakeupPing, durationMs: onAirMs, source: "esp32")
            }
        }
        RecentTx.shared.noteSend(hex: hex, nowMs: RecentTx.nowMs(), durationMs: durationMs, wakeLeadMs: lead, source: source)
    }

    /// The same send, reporting whether the relay took the packet. `via`: the Bluetooth link to
    /// use; nil for the one sends go through right now.
    func transmit(hex: String, durationMs: Double, via: RelayLinkKind? = nil, onResult: @escaping (Bool) -> Void) {
        relayBackend = RelayBackend.load()
        // Direct mode: the LED strip plays it too (once per send, not for a second link's copy).
        let stripTook: Bool = (via == nil || via == relayBackend.link)
            && StripSettingsClient.shared.sendDirect(hex: hex)

        switch relayBackend {
        case .androidWifi:
            BleTransmitter.noteOnAir(hex: hex, durationMs: Int(durationMs), link: nil, central: central)
            wifiRelay.transmit(hex: hex, durationMs: durationMs) { [weak self] success in
                if !success && !stripTook {
                    self?.onStatus?("Transmit failed — join Android hotspot, verify IP on LINK")
                }
                onResult(success || stripTook)
            }
        case .androidBle, .esp32:
            let link: RelayLinkKind = via ?? relayBackend.link ?? .android
            if !central.gatt(link).isReady && stripTook {
                // No transmitter, but the strip has it.
                onResult(true)
                return
            }
            if !central.gatt(link).isReady {
                let target: String = AndroidRelayGattClient.targetLabel(for: RelayBackend(link: link))
                onStatus?("Waiting for \(target) — looking for it")
                central.reconnectRelay()
                onResult(false)
                return
            }
            BleTransmitter.noteOnAir(hex: hex, durationMs: Int(durationMs), link: link, central: central)
            // The relay (Android or ESP32 firmware) adds the wakeup preamble for band packets.
            central.transmitViaRelayGatt(hex: hex, durationMs: durationMs, via: link) { [weak self] success in
                if !success {
                    self?.onStatus?("Transmit failed — check relay")
                }
                onResult(success)
            }
        }
    }

    /// Band commands: Android handles wakeup prelude when relaying over GATT.
    private func transmitWithWakeup(hex: String, onComplete: @escaping () -> Void) {
        transmit(hex: hex, durationMs: Timing.burstMs, onComplete: onComplete)
    }
}
