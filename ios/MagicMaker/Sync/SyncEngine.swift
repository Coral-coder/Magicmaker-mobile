import Foundation
import UIKit

// The iPhone's hub sync runtime (Android: sync/SyncEngine.kt + HubClient.kt, cut to what the
// iPhone does): one SyncNode over the SYNC characteristic of each linked relay (the board's hub
// and an Android phone), the library bound through MagicStore+Sync.swift. Sync runs whenever a
// linked relay exposes SYNC, as on Android (no setting). Everything runs on the main queue.

/// Time and timers on the main queue: `now` is monotonic ms (system uptime), `wallMs` epoch ms.
final class SyncMainScheduler: SyncNodeScheduler {
    func now() -> Int64 {
        return Int64(ProcessInfo.processInfo.systemUptime * 1000)
    }

    func wallMs() -> Int64 {
        return Int64(Date().timeIntervalSince1970 * 1000)
    }

    @discardableResult
    func at(_ due: Int64, _ block: @escaping () -> Void) -> SyncCancellable {
        let c: SyncCancellable = SyncCancellable()
        let delayMs: Int64 = max(0, due - now())
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(min(delayMs, Int64(Int32.max))))) {
            if !c.cancelled {
                block()
            }
        }
        return c
    }
}

/// The node's view of the store (all calls arrive on the main queue).
final class SyncStoreLibrary: SyncNodeLibrary {
    private let store: MagicStore

    init(store: MagicStore) {
        self.store = store
    }

    func durableHigh() -> Int64 {
        return MainActor.assumeIsolated { store.syncDurableHigh }
    }

    func recordCount() -> Int {
        return MainActor.assumeIsolated { store.syncRecordCount }
    }

    func loadPeers() -> [String: SyncStoredPeer] {
        return MainActor.assumeIsolated { store.syncPeers }
    }

    func putPeer(_ peerId: [UInt8], dbId: [UInt8], wm: Int64, excludeOk: Bool, lastSyncMs: Int64?) {
        MainActor.assumeIsolated {
            store.syncPutPeer(peerId, dbId: dbId, wm: wm, excludeOk: excludeOk, lastSyncMs: lastSyncMs)
        }
    }

    func servePage(_ pull: SyncMessage, excludeOk: Bool, puller: [UInt8]) throws -> (recs: [[UInt8]], pageEnd: SyncPageEnd) {
        return try MainActor.assumeIsolated {
            try store.syncServePage(pull, excludeOk: excludeOk, puller: puller)
        }
    }

    func applyRemote(_ body: [UInt8], sender: [UInt8], nowMs: Int64?, live: Bool) -> SyncApplyResult {
        return MainActor.assumeIsolated {
            store.syncApplyRemote(body, sender: sender, nowMs: nowMs, live: live)
        }
    }

    func commitPage(_ peerId: [UInt8], dbId: [UInt8], wm: Int64, excludeOk: Bool, lastSyncMs: Int64) {
        MainActor.assumeIsolated {
            store.syncCommitPage(peerId, dbId: dbId, wm: wm, excludeOk: excludeOk, lastSyncMs: lastSyncMs)
        }
    }

    func requestSave() {
        MainActor.assumeIsolated {
            store.save()
        }
    }
}

/// The SYNC characteristic of one relay link (the board or an Android phone).
final class SyncGattLink: SyncFrameLink {
    let client: AndroidRelayGattClient
    let prefix: String
    let peerKind: UInt8
    weak var engine: SyncEngine?
    private(set) var id: String
    private(set) var peripheralId: String?
    var channel: SyncLinkChannel?
    var resubscribe: SyncCancellable?

    init(client: AndroidRelayGattClient, prefix: String, peerKind: UInt8) {
        self.client = client
        self.prefix = prefix
        self.peerKind = peerKind
        self.id = prefix
    }

    var mtu: Int {
        return client.syncMtu
    }

    func bind(_ peripheral: UUID) {
        peripheralId = peripheral.uuidString
        id = prefix + peripheral.uuidString
    }

    func writeFrame(_ frame: [UInt8]) -> Bool {
        return client.syncWrite(Data(frame))
    }

    func close(reason: String, retryMs: Int64?) {
        engine?.linkClosed(self, reason: reason, retryMs: retryMs)
    }
}

/// What the settings screens show.
struct HubSyncStatus: Equatable {
    struct Link: Equatable {
        let name: String
        let state: String
        let peerName: String?
    }

    var running: Bool = false
    var links: [Link] = []
    var records: Int = 0
    var lastSyncedWallMs: Int64?

    static let title: String = "HUB SYNC"
    static let caption: String = "Learned patterns and New Wand names sync with the board's hub and the Android app while either is linked. Always on."

    /// "2 MIN AGO", or "NEVER".
    var lastSyncText: String {
        guard let t = lastSyncedWallMs else {
            return "NEVER"
        }
        let ago: Int64 = max(0, (Int64(Date().timeIntervalSince1970 * 1000) - t) / 1000)
        if ago < 60 {
            return "JUST NOW"
        }
        if ago < 3600 {
            return "\(ago / 60) MIN AGO"
        }
        if ago < 86400 {
            return "\(ago / 3600) H AGO"
        }
        return "\(ago / 86400) D AGO"
    }

    var summary: String {
        if !running {
            return "Off (library file unavailable)"
        }
        if links.isEmpty {
            return "Waiting for a board or Android with sync"
        }
        let parts: [String] = links.map { l in
            let who: String = l.peerName.map { "\(l.name) (\($0))" } ?? l.name
            return "\(who): \(l.state.lowercased())"
        }
        return parts.joined(separator: ", ")
    }
}

final class SyncEngine {
    /// The hub keeps a connection with no subscribed session for 10 s (hub_node.h T_DEADLINE_MS):
    /// after a closed session the SYNC notify comes back on well inside that, so the relay link
    /// itself is not dropped.
    static let resubscribeMinMs: Int64 = 1000
    static let resubscribeMaxMs: Int64 = 5000

    private let store: MagicStore
    private let identity: SyncIdentityStore
    private let sched: SyncMainScheduler
    private let node: SyncNode
    private var links: [SyncGattLink] = []
    private var statusPending: Bool = false
    private(set) var status: HubSyncStatus = HubSyncStatus()
    var onStatus: ((HubSyncStatus) -> Void)?

    /// nil when the store did not install its ledger (the library file cannot be written).
    @MainActor
    init?(store: MagicStore, board: AndroidRelayGattClient, android: AndroidRelayGattClient) {
        guard store.syncInstalled, let identity = store.syncState.identity else {
            return nil
        }
        self.store = store
        self.identity = identity
        let version: String? = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap { SyncText.normalize($0, maxBytes: 16) }
        let cfg: SyncNodeConfig = SyncNodeConfig(deviceId: identity.deviceId, kind: SyncKind.ios,
                                                 maxMsg: Int64(SyncConst.phoneMaxMsg), version: version,
                                                 name: SyncText.normalize("iPhone", maxBytes: 20))
        UIDevice.current.isBatteryMonitoringEnabled = true
        let clock: SyncMainScheduler = SyncMainScheduler()
        self.sched = clock
        let started: Int64 = clock.now()
        node = SyncNode(cfg: cfg, identity: identity, library: SyncStoreLibrary(store: store), sched: clock,
                        bootId: Int64.random(in: 0..<0x10000), selfStatus: {
                            var s: SyncSelfStatus = SyncSelfStatus()
                            s.uptimeS = (clock.now() - started) / 1000
                            let level: Float = UIDevice.current.batteryLevel
                            if level >= 0 {
                                s.battPct = Int64((level * 100).rounded())
                            }
                            switch UIDevice.current.batteryState {
                            case .charging, .full: s.charging = 1
                            case .unplugged: s.charging = 0
                            default: s.charging = -1
                            }
                            return s
                        })
        links = [SyncGattLink(client: board, prefix: "hub:", peerKind: SyncKind.hub),
                 SyncGattLink(client: android, prefix: "android:", peerKind: SyncKind.android)]
        node.onForeign = { [weak self] linkId in
            self?.markForeign(linkId)
        }
        node.onChanged = { [weak self] in
            self?.scheduleStatus()
        }
        node.onGroupChanged = { [weak self] _ in
            self?.scheduleStatus()
        }
        store.syncState.onLocalChanges = { [weak self] entries, bulk in
            self?.node.onLocalChanges(entries, bulk: bulk)
        }
        store.syncState.onDurable = { [weak self] in
            self?.node.onDurable()
        }
        for link in links {
            link.engine = self
            let c: AndroidRelayGattClient = link.client
            c.onSyncLinkChanged = { [weak self, weak link] on in
                guard let self, let link else { return }
                if on {
                    self.linkUp(link)
                } else {
                    self.linkDown(link)
                }
            }
            c.onSyncFrame = { [weak link] data in
                link?.channel?.onFrame([UInt8](data))
            }
            c.onSyncWriteReady = { [weak link] in
                link?.channel?.onFrameSent()
            }
            // A relay that linked before the engine started.
            if c.syncNotifying {
                linkUp(link)
            }
        }
        refreshStatus()
    }

    private func linkUp(_ link: SyncGattLink) {
        link.resubscribe?.cancel()
        link.resubscribe = nil
        guard let pid = link.client.linkedPeripheralId else {
            return
        }
        if identity.isForeign(pid.uuidString) {
            // A hub of another group: no session on this connection (the hub may then drop it).
            link.client.syncSetNotify(false)
            return
        }
        if link.channel != nil {
            linkDown(link)
        }
        link.bind(pid)
        let linkId: String = link.id
        let ch: SyncLinkChannel = SyncLinkChannel(link: link, sched: sched, maxMsg: SyncConst.phoneMaxMsg) { [weak self] bytes in
            self?.node.onMessage(linkId, bytes)
        }
        link.channel = ch
        node.linkUp(ch, mtu: link.mtu, peerKindHint: link.peerKind)
        scheduleStatus()
    }

    private func linkDown(_ link: SyncGattLink) {
        guard let ch = link.channel else {
            return
        }
        link.channel = nil
        ch.linkLost()
        node.linkDown(link.id)
        scheduleStatus()
    }

    /// The channel closed the session (flushed): end it, turn SYNC notify off, and back on after a
    /// short wait unless the peer is of another group. The relay link itself stays up.
    fileprivate func linkClosed(_ link: SyncGattLink, reason: String, retryMs: Int64?) {
        if link.channel != nil {
            link.channel = nil
            node.linkDown(link.id)
        }
        let pid: String? = link.peripheralId
        link.client.syncSetNotify(false)
        scheduleStatus()
        if let pid, identity.isForeign(pid) {
            return
        }
        let wait: Int64 = min(max(retryMs ?? 0, Self.resubscribeMinMs), Self.resubscribeMaxMs)
        link.resubscribe?.cancel()
        link.resubscribe = sched.at(sched.now() + wait) { [weak link] in
            guard let link else { return }
            link.resubscribe = nil
            let c: AndroidRelayGattClient = link.client
            if c.hasSyncCharacteristic, !c.syncNotifying, c.linkedPeripheralId?.uuidString == pid {
                c.syncSetNotify(true)
            }
        }
    }

    private func markForeign(_ linkId: String) {
        for link in links where link.id == linkId {
            if let pid = link.peripheralId {
                identity.markForeign(pid)
            }
        }
        scheduleStatus()
    }

    private func scheduleStatus() {
        if statusPending {
            return
        }
        statusPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            guard let self else { return }
            self.statusPending = false
            self.refreshStatus()
        }
    }

    private func refreshStatus() {
        let snap: SyncNodeSnapshot = node.snapshot()
        var s: HubSyncStatus = HubSyncStatus()
        s.running = true
        s.records = snap.records
        for info in snap.sessions {
            let name: String = info.linkId.hasPrefix("hub:") ? "Board" : "Android"
            s.links.append(HubSyncStatus.Link(name: name, state: info.state.rawValue, peerName: info.peerName))
        }
        for m in snap.memos {
            if let t = m.lastSyncedWallMs, t > (s.lastSyncedWallMs ?? 0) {
                s.lastSyncedWallMs = t
            }
        }
        if s != status {
            status = s
            onStatus?(s)
        }
    }
}
