import Foundation

/// One of the two Bluetooth relay links the iPhone can hold at the same time.
enum RelayLinkKind: String, Equatable {
    case esp32
    case android

    var label: String {
        switch self {
        case .esp32: return "ESP32"
        case .android: return "ANDROID"
        }
    }

    var other: RelayLinkKind {
        switch self {
        case .esp32: return .android
        case .android: return .esp32
        }
    }
}

/// What the LINK screen's selector picks: AUTO lets the router choose between the ESP32 and the
/// Android phone; the others pin one transmitter, as the single backend did before.
enum RelayMode: String, CaseIterable, Identifiable {
    case auto
    case esp32
    case androidBle
    case androidWifi

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .esp32: return "ESP32"
        case .androidBle: return "Android BLE"
        case .androidWifi: return "WiFi Hotspot"
        }
    }

    /// Both Bluetooth links are kept up in every mode but the WiFi hotspot.
    var usesBleLinks: Bool { self != .androidWifi }

    /// The link a pinned Bluetooth mode always transmits through; nil for AUTO and WiFi.
    var pinnedLink: RelayLinkKind? {
        switch self {
        case .esp32: return .esp32
        case .androidBle: return .android
        case .auto, .androidWifi: return nil
        }
    }

    /// The mode for what is stored: a stored mode wins; without one, a backend saved by an
    /// earlier build becomes that backend pinned; with neither (a new install, or a selector that
    /// was never touched) it is AUTO.
    static func resolve(storedMode: String?, storedBackend: String?) -> RelayMode {
        if let storedMode, let mode = RelayMode(rawValue: storedMode) { return mode }
        guard let storedBackend else { return .auto }
        switch storedBackend {
        case "esp32": return .esp32
        case "androidBle", "androidLocal": return .androidBle
        case "androidWifi": return .androidWifi
        default: return .auto
        }
    }
}

/// Chooses the link every send goes through.
///
/// AUTO prefers the ESP32 whenever it is linked and healthy: it never scans, so the Android phone
/// and the iPhone keep scanning undisturbed. Without it the Android phone transmits (it can
/// advertise while it scans). A link that dropped or failed a send is not preferred again until
/// it has been back for `holdMs`, so the choice cannot flap.
struct TransmitRouter {
    /// How long a link that dropped or failed must be back before AUTO prefers it again.
    static let holdMs: Int64 = 10_000
    /// On a periodic check (not a send) AUTO waits this long after launch before leaving a link
    /// that has not come up yet, so both links get the chance to connect first.
    static let startupGraceMs: Int64 = 6_000

    /// One link, as the caller sees it right now.
    struct LinkState: Equatable {
        /// Linked and taking commands.
        var ready: Bool = false
        /// Linked but must not be sent through (a firmware update holds the ESP32, it was told
        /// to power off); `blockedReason` says why.
        var blocked: Bool = false
        var blockedReason: String = ""

        init(ready: Bool = false, blocked: Bool = false, blockedReason: String = "") {
            self.ready = ready
            self.blocked = blocked
            self.blockedReason = blockedReason
        }
    }

    struct Inputs: Equatable {
        var mode: RelayMode
        var esp32: LinkState
        var android: LinkState
        /// The link sends go through at the moment.
        var current: RelayLinkKind

        init(mode: RelayMode, esp32: LinkState, android: LinkState, current: RelayLinkKind) {
            self.mode = mode
            self.esp32 = esp32
            self.android = android
            self.current = current
        }
    }

    struct Decision: Equatable {
        /// The link to transmit through; nil on the WiFi hotspot.
        var link: RelayLinkKind?
        /// That link can take a packet now.
        var usable: Bool
        /// Short, for the LINK screen ("preferred — phones keep scanning").
        var reason: String
    }

    /// What the router remembers about one link.
    private struct Memory {
        var ready: Bool = false
        var readySinceMs: Int64 = 0
        var everReady: Bool = false
        /// It dropped after being up, or failed a send: the hold applies from then on.
        var troubled: Bool = false
        var lastFailMs: Int64? = nil
        var failures: Int = 0
        var lastOkMs: Int64? = nil
    }

    private var esp32Memory: Memory = Memory()
    private var androidMemory: Memory = Memory()
    private var firstSeenMs: Int64? = nil

    init() {}

    private func memory(_ link: RelayLinkKind) -> Memory {
        switch link {
        case .esp32: return esp32Memory
        case .android: return androidMemory
        }
    }

    private mutating func setMemory(_ link: RelayLinkKind, _ value: Memory) {
        switch link {
        case .esp32: esp32Memory = value
        case .android: androidMemory = value
        }
    }

    /// Consecutive sends `link` has failed.
    func failures(_ link: RelayLinkKind) -> Int {
        return memory(link).failures
    }

    /// When `link` last sent a packet successfully (nil: never).
    func lastOkMs(_ link: RelayLinkKind) -> Int64? {
        return memory(link).lastOkMs
    }

    /// A send through `link` ended. A failure makes AUTO avoid the link for `holdMs`.
    mutating func noteSend(link: RelayLinkKind, ok: Bool, nowMs: Int64) {
        var m: Memory = memory(link)
        if ok {
            m.failures = 0
            m.lastOkMs = nowMs
        } else {
            m.failures += 1
            m.lastFailMs = nowMs
            m.troubled = true
        }
        setMemory(link, m)
    }

    private mutating func observe(_ link: RelayLinkKind, ready: Bool, nowMs: Int64) {
        var m: Memory = memory(link)
        if ready && !m.ready {
            m.readySinceMs = nowMs
            m.everReady = true
        }
        if !ready && m.ready {
            m.troubled = true
        }
        m.ready = ready
        setMemory(link, m)
    }

    /// Milliseconds until a troubled link is trusted again (0: it is).
    private func holdLeftMs(_ link: RelayLinkKind, nowMs: Int64) -> Int64 {
        let m: Memory = memory(link)
        if !m.troubled { return 0 }
        var since: Int64 = m.readySinceMs
        if let failed = m.lastFailMs, failed > since { since = failed }
        let left: Int64 = TransmitRouter.holdMs - (nowMs - since)
        return left > 0 ? left : 0
    }

    /// Ready, not blocked and no failed send in the last `holdMs`.
    private func healthy(_ link: RelayLinkKind, _ state: LinkState, nowMs: Int64) -> Bool {
        if !state.ready || state.blocked { return false }
        if let failed = memory(link).lastFailMs, nowMs - failed < TransmitRouter.holdMs { return false }
        return true
    }

    private static func seconds(_ ms: Int64) -> Int {
        return Int((ms + 999) / 1000)
    }

    /// Why the ESP32 is not the transmitter, for the reason line.
    private func esp32Trouble(_ state: LinkState, nowMs: Int64) -> String {
        if !state.ready { return "ESP32 not linked" }
        if state.blocked { return state.blockedReason.isEmpty ? "ESP32 busy" : state.blockedReason }
        let m: Memory = esp32Memory
        if let failed = m.lastFailMs, nowMs - failed < TransmitRouter.holdMs {
            let left: Int64 = TransmitRouter.holdMs - (nowMs - failed)
            return "ESP32 send failed, back in \(TransmitRouter.seconds(left)) s"
        }
        let left: Int64 = holdLeftMs(.esp32, nowMs: nowMs)
        if left > 0 { return "ESP32 is back, switching in \(TransmitRouter.seconds(left)) s" }
        return "ESP32 unavailable"
    }

    /// The link to transmit through now. `urgent`: a packet is about to be sent, so a link that
    /// is not up is left at once (no startup grace).
    mutating func decide(_ inputs: Inputs, nowMs: Int64, urgent: Bool = false) -> Decision {
        if firstSeenMs == nil { firstSeenMs = nowMs }
        observe(.esp32, ready: inputs.esp32.ready, nowMs: nowMs)
        observe(.android, ready: inputs.android.ready, nowMs: nowMs)

        switch inputs.mode {
        case .androidWifi:
            return Decision(link: nil, usable: true, reason: "WiFi hotspot selected")
        case .esp32:
            return pinned(.esp32, inputs.esp32)
        case .androidBle:
            return pinned(.android, inputs.android)
        case .auto:
            break
        }

        let espHealthy: Bool = healthy(.esp32, inputs.esp32, nowMs: nowMs)
        let androidHealthy: Bool = healthy(.android, inputs.android, nowMs: nowMs)
        let espTrusted: Bool = espHealthy && holdLeftMs(.esp32, nowMs: nowMs) == 0

        if espTrusted {
            return Decision(link: .esp32, usable: true, reason: "preferred, both phones keep scanning")
        }
        if espHealthy && inputs.current == .esp32 {
            // Back after a drop with nothing better in between: no reason to leave it.
            return Decision(link: .esp32, usable: true, reason: "linked again")
        }
        if androidHealthy {
            // Launch: give the link that has not come up yet a moment before leaving it.
            if !urgent, inputs.current == .esp32, !esp32Memory.everReady, !inputs.esp32.blocked,
               let first = firstSeenMs, nowMs - first < TransmitRouter.startupGraceMs {
                return Decision(link: .esp32, usable: false, reason: "looking for the ESP32")
            }
            return Decision(link: .android, usable: true, reason: esp32Trouble(inputs.esp32, nowMs: nowMs))
        }
        if espHealthy {
            let left: Int64 = holdLeftMs(.esp32, nowMs: nowMs)
            return Decision(link: .esp32, usable: true, reason: left > 0 ? "Android unavailable" : "preferred")
        }
        // Neither is healthy: a link that is at least up beats none. The one in use first.
        let currentState: LinkState = inputs.current == .esp32 ? inputs.esp32 : inputs.android
        let otherState: LinkState = inputs.current == .esp32 ? inputs.android : inputs.esp32
        if currentState.ready && !currentState.blocked {
            return Decision(link: inputs.current, usable: true, reason: "only link up, last send failed")
        }
        if otherState.ready && !otherState.blocked {
            return Decision(link: inputs.current.other, usable: true, reason: "only link up, last send failed")
        }
        return Decision(link: inputs.current, usable: false, reason: "no relay linked, searching")
    }

    private func pinned(_ link: RelayLinkKind, _ state: LinkState) -> Decision {
        if !state.ready {
            return Decision(link: link, usable: false, reason: "pinned, not linked")
        }
        if state.blocked {
            let why: String = state.blockedReason.isEmpty ? "busy" : state.blockedReason
            return Decision(link: link, usable: false, reason: "pinned, " + why)
        }
        return Decision(link: link, usable: true, reason: "pinned")
    }

    /// After a send through `failed` did not go out: the link to try once more through, or nil
    /// when there is none (pinned modes never retry elsewhere; the other link must be up).
    func retryLink(after failed: RelayLinkKind, _ inputs: Inputs) -> RelayLinkKind? {
        guard inputs.mode == .auto else { return nil }
        let other: RelayLinkKind = failed.other
        let state: LinkState = other == .esp32 ? inputs.esp32 : inputs.android
        if state.ready && !state.blocked { return other }
        return nil
    }

    // MARK: - LINK screen texts

    /// "TRANSMITTING VIA: ESP32 — preferred, both phones keep scanning"
    static func viaLine(_ decision: Decision) -> String {
        let name: String = decision.link?.label ?? "WIFI HOTSPOT"
        if decision.reason.isEmpty { return "TRANSMITTING VIA: " + name }
        return "TRANSMITTING VIA: " + name + " — " + decision.reason
    }

    /// The ESP32's row: "LINKED · 82%" / "LINKING…" / "SEARCHING…" / "OFF (WIFI MODE)".
    static func esp32Row(wanted: Bool, linked: Bool, linking: Bool, battery: String?) -> String {
        if !wanted { return "OFF (WIFI MODE)" }
        if linked {
            if let battery, !battery.isEmpty { return "LINKED · " + battery }
            return "LINKED"
        }
        return linking ? "LINKING…" : "SEARCHING…"
    }

    /// The Android phone's row: "LINKED · SCANNING · Pixel" / "LINKED · SCAN OFF" / "SEARCHING…".
    /// `scanning` is nil until its status has been read.
    static func androidRow(wanted: Bool, linked: Bool, linking: Bool, scanning: Bool?, name: String) -> String {
        if !wanted { return "OFF (WIFI MODE)" }
        if !linked { return linking ? "LINKING…" : "SEARCHING…" }
        var parts: [String] = ["LINKED"]
        if let scanning { parts.append(scanning ? "SCANNING" : "SCAN OFF") }
        let shown: String = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shown.isEmpty { parts.append(shown) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Packets a relay sends by itself

    /// The packets a relay reports it is sending by itself (its status): the keep-awake ping and
    /// its loops' packets, plus the wake ping it sends ahead of a looped band command. For
    /// `RecentTx.setStanding`.
    static func standingHexes(
        keepAwake: Bool, keepAwakeHex: String?,
        txLoop: Bool, txLoopHex: String?,
        wandLoop: Bool, wandLoopHex: String?,
        playlist: Bool = false, playlistHex: String? = nil
    ) -> [String] {
        var out: [String] = []
        if keepAwake {
            if let hex = keepAwakeHex, !hex.isEmpty {
                out.append(hex)
            } else {
                out.append(PacketBuilder.wakeupPing)
            }
        }
        if txLoop, let hex = txLoopHex, !hex.isEmpty {
            out.append(hex)
            if RecentTx.takesWakeLead(hex) { out.append(PacketBuilder.wakeupPing) }
        }
        if wandLoop, let hex = wandLoopHex, !hex.isEmpty {
            out.append(hex)
        }
        // The playlist step the chip is bursting now (it changes as the playlist advances).
        if playlist, let hex = playlistHex, !hex.isEmpty {
            out.append(hex)
            if RecentTx.takesWakeLead(hex) { out.append(PacketBuilder.wakeupPing) }
        }
        return out
    }
}

/// When to try a dropped link again: 2 s, 4 s, 8 s, 15 s, then every 30 s until it is back.
struct LinkBackoff {
    static let stepsMs: [Int64] = [2_000, 4_000, 8_000, 15_000, 30_000]

    private(set) var attempts: Int = 0
    private(set) var nextMs: Int64 = 0

    init() {}

    /// True when an attempt is due at `nowMs`; the next one is then scheduled.
    mutating func due(nowMs: Int64) -> Bool {
        if nowMs < nextMs { return false }
        let index: Int = min(attempts, LinkBackoff.stepsMs.count - 1)
        nextMs = nowMs + LinkBackoff.stepsMs[index]
        attempts += 1
        return true
    }

    /// The link is up: the next drop starts from the shortest wait again.
    mutating func reset() {
        attempts = 0
        nextMs = 0
    }
}
