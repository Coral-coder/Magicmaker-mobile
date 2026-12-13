import Foundation

// The iPhone's sync node: a port of Android's SyncNode (sync/SyncNode.kt), itself a port of
// tools/sync/gen_vectors.py `class Node`. It owns one SyncSession per link, executes the session's
// actions, serves and applies records through SyncNodeLibrary, routes live records and heartbeats,
// and builds this device's HB. The iPhone does not originate or relay heard-packet events
// (tracksEvents false), so EVT / EVT_SINCE / EVT_GAP are received and ignored. Single-threaded: every
// input arrives on the node's queue (the main queue in the app). Foundation only.

/// One link as the node sees it (SyncLinkChannel in the app).
protocol SyncNodeLink: AnyObject {
    var id: String { get }
    var mtu: Int { get }
    /// Queue one whole message.
    func send(type: UInt8, bytes: [UInt8])
    /// Flush what is queued (up to a second), then end the session.
    func disconnect(reason: String, retryMs: Int64?)
    /// Live RECs queued or in flight.
    var pendingLive: Int { get }
}

/// Time and timers. `now` is monotonic ms; `wallMs` is epoch ms.
protocol SyncNodeScheduler: AnyObject {
    func now() -> Int64
    func wallMs() -> Int64
    @discardableResult
    func at(_ due: Int64, _ block: @escaping () -> Void) -> SyncCancellable
}

final class SyncCancellable {
    private(set) var cancelled: Bool = false

    init() {}

    func cancel() {
        cancelled = true
    }
}

/// The identity file (§6): fixed deviceId, dbId for this launch, the group, issuedSeq.
protocol SyncNodeIdentity: AnyObject {
    var deviceId: [UInt8] { get }
    var dbId: [UInt8] { get }
    var group: SyncGroup? { get }
    func setGroup(_ group: SyncGroup?)
    /// issuedSeq >= `seq` on disk before a live REC carrying feed seq `seq - 1` is sent (§15.4).
    func ensureIssued(_ seq: Int64)
}

/// A persisted peer-table row plus when this phone last completed a pull from it (0 = never).
struct SyncStoredPeer {
    let dbId: [UInt8]
    let wm: Int64
    let excludeOk: Bool
    let lastSyncMs: Int64
}

/// The phone's ledger and rows.
protocol SyncNodeLibrary: AnyObject {
    func durableHigh() -> Int64
    func recordCount() -> Int
    func loadPeers() -> [String: SyncStoredPeer]
    /// Store a copy of the peer row (and `lastSyncMs` when non-nil); written with the next save.
    func putPeer(_ peerId: [UInt8], dbId: [UInt8], wm: Int64, excludeOk: Bool, lastSyncMs: Int64?)
    /// Serve a PULL durable-only (§15.2).
    func servePage(_ pull: SyncMessage, excludeOk: Bool, puller: [UInt8]) throws -> (recs: [[UInt8]], pageEnd: SyncPageEnd)
    /// Apply one received REC body. live: projected onto the rows at once; else at `commitPage`.
    func applyRemote(_ body: [UInt8], sender: [UInt8], nowMs: Int64?, live: Bool) -> SyncApplyResult
    /// A page completed: project pending records, store the peer, save now.
    func commitPage(_ peerId: [UInt8], dbId: [UInt8], wm: Int64, excludeOk: Bool, lastSyncMs: Int64)
    func requestSave()
}

/// What goes into this device's HB besides the sync state.
struct SyncSelfStatus {
    var uptimeS: Int64 = 0
    var battPct: Int64 = -1
    var battMv: Int64 = -1
    var charging: Int64 = -1
    var runtimeMin: Int64 = -1
    var state: Int64 = 0
}

struct SyncNodeConfig {
    let deviceId: [UInt8]
    let kind: UInt8
    let maxMsg: Int64
    let version: String?
    let name: String?
}

/// Per-session counters (status).
struct SyncSessionCounters {
    var pagesPulled: Int = 0
    var pagesServed: Int = 0
    var recsServed: Int = 0
    var accepted: Int = 0
    var duplicates: Int = 0
    var stale: Int = 0
    var rejected: Int = 0
    var errsReceived: Int = 0
}

/// One session as the status view sees it.
struct SyncSessionInfo {
    let linkId: String
    let state: SyncSessionState
    let peerId: [UInt8]?
    let peerKind: Int64?
    let peerName: String?
    let peerVersion: String?
    let mtu: Int
    let upAtMs: Int64
    let wm: Int64?
    let peerFeedHigh: Int64
    let pendingLive: Int
    let counters: SyncSessionCounters
    let lastErr: String?
}

/// What is remembered about a link after its session closed.
struct SyncLinkMemo {
    let linkId: String
    let peerId: [UInt8]?
    let peerKind: Int64?
    let lastState: SyncSessionState
    let atMs: Int64
    let everSynced: Bool
    let lastSyncedWallMs: Int64?
}

struct SyncNodeSnapshot {
    let deviceId: [UInt8]
    let group: SyncGroup?
    let dbId: [UInt8]
    let durableHigh: Int64
    let records: Int
    let sessions: [SyncSessionInfo]
    let memos: [SyncLinkMemo]
}

final class SyncNode {
    final class Session {
        let link: SyncNodeLink
        let core: SyncSession
        let ctx: SyncSessionContext
        let upAtMs: Int64
        var counters: SyncSessionCounters = SyncSessionCounters()
        var lastErr: String?
        var scheduled: Set<String> = []
        var wasAuthed: Bool = false
        var wasSynced: Bool = false
        var uncommittedPageAccepts: Int = 0

        init(link: SyncNodeLink, core: SyncSession, ctx: SyncSessionContext, upAtMs: Int64) {
            self.link = link
            self.core = core
            self.ctx = ctx
            self.upAtMs = upAtMs
        }

        var id: String {
            return link.id
        }

        var peerId: [UInt8]? {
            return core.peerId
        }

        var peerSubs: Int64 {
            return core.peerSubs
        }
    }

    /// Live pushes per trailing second before local changes count as bulk (spec §3.8).
    static let bulkMaxLive: Int = 4
    static let bulkWindowMs: Int64 = 1000

    let cfg: SyncNodeConfig
    let identity: SyncNodeIdentity
    let library: SyncNodeLibrary
    let sched: SyncNodeScheduler
    let bootId: Int64
    private let selfStatus: () -> SyncSelfStatus

    private var sessions: [String: Session] = [:]
    private var order: [String] = []
    private let peers: SyncPeerTable = SyncPeerTable()
    private var persisted: [String: SyncStoredPeer] = [:]
    private var peerFeedHigh: [String: Int64] = [:]
    private var memos: [String: SyncLinkMemo] = [:]
    private var memoOrder: [String] = []
    private var rxRaw: [UInt8]?
    private var hbSeq: Int64 = 0
    private var lastHbT: Int64 = Int64.min / 4
    private var hbRoundPending: Bool = false
    private var pageAccepted: Bool = false
    private var bulkPending: Bool = false
    private var recentLocal: [Int64] = []

    /// A Group action or leaveGroup(): the identity changed.
    var onGroupChanged: ((SyncGroup?) -> Void)?
    /// NodeRequest FOREIGN on a link.
    var onForeign: ((String) -> Void)?
    /// Anything the status view shows may have changed.
    var onChanged: (() -> Void)?

    init(cfg: SyncNodeConfig, identity: SyncNodeIdentity, library: SyncNodeLibrary, sched: SyncNodeScheduler,
         bootId: Int64, selfStatus: @escaping () -> SyncSelfStatus) {
        self.cfg = cfg
        self.identity = identity
        self.library = library
        self.sched = sched
        self.bootId = bootId
        self.selfStatus = selfStatus
        for (k, v) in library.loadPeers() {
            guard let id = SyncHex.decode(k) else {
                continue
            }
            let ps: SyncPeerState = peers.getOrCreate(id)
            ps.dbId = v.dbId
            ps.wm = v.wm
            ps.excludeOk = v.excludeOk
            persisted[SyncHex.encode(id)] = v
        }
    }

    // MARK: - Accessors

    func wallOrZero() -> Int64 {
        return sched.wallMs()
    }

    func session(_ linkId: String) -> Session? {
        return sessions[linkId]
    }

    var authedSessions: [Session] {
        var out: [Session] = []
        for id in order {
            if let s = sessions[id], s.core.state.isAuthedPlus {
                out.append(s)
            }
        }
        return out
    }

    func sessionFor(_ peerId: [UInt8]) -> Session? {
        for s in authedSessions where s.peerId == peerId {
            return s
        }
        return nil
    }

    // MARK: - Inputs

    /// A link is up. Creates the session and feeds linkUp.
    @discardableResult
    func linkUp(_ link: SyncNodeLink, mtu: Int, peerKindHint: UInt8?) -> Session {
        if sessions[link.id] != nil {
            linkDown(link.id)
        }
        let scfg: SyncSessionConfig = SyncSessionConfig(role: .central, deviceId: cfg.deviceId, kind: cfg.kind,
                                                        bootId: bootId, maxMsg: cfg.maxMsg, version: cfg.version,
                                                        name: cfg.name, peerKind: peerKindHint, tracksEvents: false)
        let ctx: SyncSessionContext = SyncSessionContext(group: identity.group, dbId: identity.dbId,
                                                         feedHigh: library.durableHigh(),
                                                         clock: { [weak self] _ in self?.wallOrZero() ?? 0 },
                                                         ready: true, peers: peers)
        let s: Session = Session(link: link, core: SyncSession(config: scfg, ctx: ctx), ctx: ctx, upAtMs: sched.now())
        sessions[link.id] = s
        order.append(link.id)
        input(s, .linkUp(mtu: mtu))
        return s
    }

    func linkDown(_ linkId: String) {
        guard let s = sessions[linkId] else {
            return
        }
        input(s, .linkDown)
        remember(s)
        sessions.removeValue(forKey: linkId)
        order.removeAll { $0 == linkId }
        // Records of a page that never committed are in the ledger but not on the rows: a save
        // projects them.
        if s.uncommittedPageAccepts > 0 {
            library.requestSave()
        }
        changed()
    }

    /// One reassembled message from `linkId`.
    func onMessage(_ linkId: String, _ bytes: [UInt8]) {
        guard let s = sessions[linkId] else {
            return
        }
        if let first = bytes.first, first == SyncMsgType.pageEnd {
            notePageEnd(s, bytes)
        }
        rxRaw = bytes
        input(s, .rx(bytes))
        rxRaw = nil
    }

    /// Local edits / learns, in seq order.
    func onLocalChanges(_ entries: [SyncLedgerEntry], bulk: Bool) {
        if entries.isEmpty {
            return
        }
        let now: Int64 = sched.now()
        if !bulk {
            for _ in entries {
                recentLocal.append(now)
            }
            while let f = recentLocal.first, now - f >= SyncNode.bulkWindowMs {
                recentLocal.removeFirst()
            }
        }
        if bulk || recentLocal.count > SyncNode.bulkMaxLive {
            bulkPending = true
        } else {
            var pushed: Bool = true
            for e in entries {
                pushed = pushLocal(e) && pushed
            }
            // A change no session took live is announced by the on-change HB after its write.
            if !pushed {
                bulkPending = true
            }
        }
        changed()
    }

    /// A store write completed.
    func onDurable() {
        if pageAccepted || bulkPending {
            pageAccepted = false
            bulkPending = false
            requestHb()
        }
        changed()
    }

    /// A node-level pull trigger on every session.
    func pullNow() {
        for s in authedSessions {
            input(s, .pullNow)
        }
    }

    /// The identity's group changed outside a session (a new group was made): every session
    /// re-checks it.
    func groupChangedLocally() {
        for id in order {
            if let s = sessions[id] {
                input(s, .groupChanged)
            }
        }
        onGroupChanged?(identity.group)
        changed()
    }

    // MARK: - Session plumbing

    private func refresh(_ s: Session) {
        s.ctx.group = identity.group
        s.ctx.dbId = identity.dbId
        s.ctx.feedHigh = library.durableHigh()
        s.ctx.ready = true
    }

    private func input(_ s: Session, _ inp: SyncSessionInput, t: Int64? = nil) {
        guard let cur = sessions[s.id], cur === s else {
            return
        }
        refresh(s)
        let acts: [SyncSessionAction] = s.core.handle(t: t ?? sched.now(), inp)
        var deferred: [(SyncGroup, Bool)] = []
        for a in acts {
            switch a {
            case .send(let type, let bytes):
                s.link.send(type: type, bytes: bytes)
            case .state(let to):
                onState(s, to)
            case .deliver(let m):
                deliver(s, m)
            case .commit:
                commit(s)
            case .group(let g, let rekey):
                identity.setGroup(g)
                deferred.append((g, rekey))
            case .node(let what):
                switch what {
                case .sendHb:
                    sendHb([s])
                case .evtSince:
                    break  // the iPhone keeps no event ring
                case .foreign:
                    onForeign?(s.id)
                }
            case .disconnect(let reason, let retryMs):
                s.link.disconnect(reason: reason.rawValue, retryMs: retryMs)
            }
        }
        if let still = sessions[s.id], still === s {
            syncTimers(s)
        }
        for (g, rekey) in deferred {
            for id in order where id != s.id {
                guard let o = sessions[id] else {
                    continue
                }
                if rekey && o.core.state.isAuthedPlus {
                    input(o, .rekey)
                } else {
                    input(o, .groupChanged)
                }
            }
            onGroupChanged?(g)
        }
        persistPeers()
        changed()
    }

    private func syncTimers(_ s: Session) {
        for (name, due) in s.core.timers {
            let tag: String = name.rawValue + "@" + String(due)
            if s.scheduled.contains(tag) {
                continue
            }
            s.scheduled.insert(tag)
            sched.at(due) { [weak self, weak s] in
                guard let self = self, let s = s else {
                    return
                }
                s.scheduled.remove(tag)
                guard let cur = self.sessions[s.id], cur === s, s.core.timers[name] == due else {
                    return
                }
                self.input(s, .timer(name), t: due)
            }
        }
    }

    private func onState(_ s: Session, _ to: SyncSessionState) {
        let authed: Bool = to.isAuthedPlus
        let synced: Bool = to == .synced
        if synced {
            remember(s, synced: true)
        }
        if to == .foreign || to == .incompatible || to == .noGroup {
            remember(s)
        }
        let edge: Bool = authed != s.wasAuthed || synced != s.wasSynced
        s.wasAuthed = authed
        s.wasSynced = synced
        if edge {
            requestHb()
        }
        if let p = s.core.peer, let id = p.bytes("deviceId") {
            let k: String = SyncHex.encode(id)
            peerFeedHigh[k] = max(peerFeedHigh[k] ?? -1, p.int("feedHigh") ?? -1)
        }
    }

    private func remember(_ s: Session, synced: Bool = false) {
        let old: SyncLinkMemo? = memos[s.id]
        let now: Int64 = sched.now()
        let state: SyncSessionState = s.core.state
        let ever: Bool = synced || (old?.everSynced ?? false) || state == .synced
        var last: SyncSessionState = state
        if state == .closed, let o = old, o.lastState != .synced, o.lastState != .closed {
            last = o.lastState
        }
        memos[s.id] = SyncLinkMemo(linkId: s.id, peerId: s.peerId ?? old?.peerId,
                                   peerKind: s.core.peer?.int("kind") ?? old?.peerKind, lastState: last, atMs: now,
                                   everSynced: ever,
                                   lastSyncedWallMs: (synced || state == .synced) ? sched.wallMs() : old?.lastSyncedWallMs)
        memoOrder.removeAll { $0 == s.id }
        memoOrder.append(s.id)
        while memoOrder.count > 16 {
            memos.removeValue(forKey: memoOrder.removeFirst())
        }
    }

    private func persistPeers() {
        for (k, ps) in peers.byId {
            let p: SyncStoredPeer? = persisted[k]
            if p == nil || p!.dbId != ps.dbId || p!.wm != ps.wm || p!.excludeOk != ps.excludeOk {
                persisted[k] = SyncStoredPeer(dbId: ps.dbId, wm: ps.wm, excludeOk: ps.excludeOk,
                                              lastSyncMs: p?.lastSyncMs ?? 0)
                if let id = SyncHex.decode(k) {
                    library.putPeer(id, dbId: ps.dbId, wm: ps.wm, excludeOk: ps.excludeOk, lastSyncMs: nil)
                }
            }
        }
    }

    private func changed() {
        onChanged?()
    }

    // MARK: - Delivered messages

    private func deliver(_ s: Session, _ m: SyncMessage) {
        switch m.type {
        case SyncMsgType.pull:
            servePull(s, m)
        case SyncMsgType.rec:
            onRec(s, m)
        case SyncMsgType.hb:
            onHb(s, m)
        case SyncMsgType.err:
            s.counters.errsReceived += 1
            var t: String = SyncErrorCode.name(UInt8(clamping: m.int("code") ?? 0))
            if let r = m.int("refType") {
                t += " ref " + SyncMsgType.name(UInt8(clamping: r))
            }
            s.lastErr = t
        default:
            break  // SUB (the core keeps peerSubs), EVT, EVT_SINCE, EVT_GAP
        }
    }

    private func servePull(_ s: Session, _ m: SyncMessage) {
        guard let peer = s.peerId else {
            return
        }
        let ps: SyncPeerState = peers.getOrCreate(peer)
        guard let page = try? library.servePage(m, excludeOk: ps.excludeOk, puller: peer),
              let pe = try? page.pageEnd.encode() else {
            return
        }
        for r in page.recs {
            s.link.send(type: SyncMsgType.rec, bytes: r)
        }
        s.link.send(type: SyncMsgType.pageEnd, bytes: pe)
        s.counters.pagesServed += 1
        s.counters.recsServed += page.recs.count
        if page.pageEnd.more == 0 {
            ps.excludeOk = true
        }
    }

    /// The key TLV (0x10) of a REC body that failed to decode, for the ERR.
    private static func errKey(_ body: [UInt8]) -> SyncKey? {
        guard let tlvs = try? SyncTlvCodec.parse(body) else {
            return nil
        }
        for t in tlvs where t.tag == 0x10 {
            return try? SyncKey.decode(t.value)
        }
        return nil
    }

    private func sendErr(_ s: Session, code: UInt8, key: SyncKey?) {
        var f: [String: SyncValue] = ["code": .int(Int64(code)), "refType": .int(Int64(SyncMsgType.rec))]
        if let k = key {
            f["key"] = .key(k)
        }
        if let bytes = try? SyncMessageCodec.encode(type: SyncMsgType.err, fields: f) {
            s.link.send(type: SyncMsgType.err, bytes: bytes)
        }
    }

    private func onRec(_ s: Session, _ m: SyncMessage) {
        guard let peer = s.peerId else {
            return
        }
        let live: Bool = (m.int("reqId") ?? 0) == 0
        if let bodyErr = m.bodyError {
            s.counters.rejected += 1
            let code: UInt8 = bodyErr.code == SyncErrorCode.clock ? SyncErrorCode.clock : SyncErrorCode.badMsg
            sendErr(s, code: code, key: SyncNode.errKey(m.body))
            return
        }
        guard let fields = m.bodyFields else {
            return
        }
        let r: SyncApplyResult = library.applyRemote(m.body, sender: peer, nowMs: wallOrZero(), live: live)
        switch r.status {
        case .badMsg, .clock:
            s.counters.rejected += 1
            sendErr(s, code: r.status == .clock ? SyncErrorCode.clock : SyncErrorCode.badMsg, key: fields.key)
        case .duplicate:
            s.counters.duplicates += 1
        case .stale:
            s.counters.stale += 1
        case .accept:
            s.counters.accepted += 1
            if !live {
                pageAccepted = true
                s.uncommittedPageAccepts += 1
                return
            }
            guard let e = r.entry else {
                return
            }
            let route: SyncRoute = SyncRouting.liveRec(selfId: cfg.deviceId, sender: peer, origin: e.origin,
                                                       seenBy: m.bytesList("seenBy"), sessions: routeSessions(SyncSubs.records))
            if route.targets.isEmpty {
                return
            }
            identity.ensureIssued(e.seq + 1)
            guard let msg = try? SyncMessageCodec.rec(seq: e.seq, reqId: 0, seenBy: route.seenBy, body: e.body) else {
                return
            }
            for tgt in route.targets {
                sessionFor(tgt)?.link.send(type: SyncMsgType.rec, bytes: msg)
            }
        }
    }

    private func routeSessions(_ sub: Int64) -> [SyncRouteSession] {
        var out: [SyncRouteSession] = []
        for s in authedSessions {
            if let p = s.peerId {
                out.append(SyncRouteSession(peer: p, subscribed: (s.peerSubs & sub) != 0, up: true))
            }
        }
        return out
    }

    private func commit(_ s: Session) {
        guard let peer = s.peerId, let ps = peers.get(peer) else {
            return
        }
        s.counters.pagesPulled += 1
        s.uncommittedPageAccepts = 0
        let wall: Int64 = sched.wallMs()
        persisted[SyncHex.encode(peer)] = SyncStoredPeer(dbId: ps.dbId, wm: ps.wm, excludeOk: ps.excludeOk,
                                                        lastSyncMs: wall)
        library.commitPage(peer, dbId: ps.dbId, wm: ps.wm, excludeOk: ps.excludeOk, lastSyncMs: wall)
    }

    private func notePageEnd(_ s: Session, _ bytes: [UInt8]) {
        guard let peer = s.peerId, let m = (try? SyncMessageCodec.decode(bytes)) ?? nil,
              m.type == SyncMsgType.pageEnd, let fh = m.int("feedHigh") else {
            return
        }
        let k: String = SyncHex.encode(peer)
        peerFeedHigh[k] = max(peerFeedHigh[k] ?? -1, fh)
    }

    private func onHb(_ s: Session, _ hb: SyncMessage) {
        guard let peer = s.peerId else {
            return
        }
        let direct: Bool = hb.int("hops") == 0 && hb.bytes("deviceId") == peer
        if !direct {
            return
        }
        let k: String = SyncHex.encode(peer)
        peerFeedHigh[k] = max(peerFeedHigh[k] ?? -1, hb.int("feedHigh") ?? -1)
        guard let raw = rxRaw else {
            return
        }
        let targets: [[UInt8]] = SyncRouting.hbForward(selfId: cfg.deviceId, sender: peer, deviceId: peer, hops: 0,
                                                      sessions: routeSessions(SyncSubs.heartbeats))
        if targets.isEmpty {
            return
        }
        guard let fwd = try? SyncMessageCodec.hbSetHops(raw, hops: 1) else {
            return
        }
        for tgt in targets {
            sessionFor(tgt)?.link.send(type: SyncMsgType.hb, bytes: fwd)
        }
    }

    // MARK: - Local changes

    /// Push one local entry live; false when no session took it.
    private func pushLocal(_ e: SyncLedgerEntry) -> Bool {
        let route: SyncRoute = SyncRouting.localRec(selfId: cfg.deviceId, sessions: routeSessions(SyncSubs.records))
        if route.targets.isEmpty {
            return false
        }
        identity.ensureIssued(e.seq + 1)
        guard let msg = try? SyncMessageCodec.rec(seq: e.seq, reqId: 0, seenBy: route.seenBy, body: e.body) else {
            return false
        }
        for tgt in route.targets {
            sessionFor(tgt)?.link.send(type: SyncMsgType.rec, bytes: msg)
        }
        return true
    }

    // MARK: - Heartbeats

    /// One on-change HB round at max(now, last HB + 5 s) to every AUTHED+ session subscribed to HBs.
    func requestHb() {
        if hbRoundPending {
            return
        }
        hbRoundPending = true
        let due: Int64 = max(sched.now(), lastHbT + SyncConst.hbSpacingMs)
        sched.at(due) { [weak self] in
            self?.hbRound()
        }
    }

    private func hbRound() {
        hbRoundPending = false
        let targets: [Session] = authedSessions.filter { ($0.peerSubs & SyncSubs.heartbeats) != 0 }
        if !targets.isEmpty {
            sendHb(targets)
        }
    }

    /// This device's HB fields (§9.1); consumes one hbSeq.
    func buildHb() -> [String: SyncValue] {
        hbSeq += 1
        var links: [SyncValue] = []
        for s in authedSessions {
            guard let p = s.core.peer, let pid = p.bytes("deviceId") else {
                continue
            }
            var fl: UInt8 = s.core.state == .synced ? SyncMsgFlag.linkSynced : 0
            let caps: Int64 = p.int("caps") ?? SyncCaps.forKind(UInt8(clamping: p.int("kind") ?? 0))
            if (caps & SyncCaps.transmitter) != 0 {
                fl |= SyncMsgFlag.linkTxReady
            }
            let kind: UInt8 = UInt8(clamping: p.int("kind") ?? 1)
            links.append(.link(SyncHbLink(peerId: pid, peerKind: max(1, min(3, kind)), flags: fl)))
            if links.count >= SyncConst.hbLinksMax {
                break
            }
        }
        let st: SyncSelfStatus = selfStatus()
        var f: [String: SyncValue] = [
            "deviceId": .bytes(cfg.deviceId),
            "kind": .int(Int64(cfg.kind)),
            "bootId": .int(bootId & 0xFFFF),
            "hbSeq": .int(hbSeq & 0xFFFF_FFFF),
            "ts": .int(max(0, wallOrZero())),
            "uptimeS": .int(max(0, min(0xFFFF_FFFF, st.uptimeS))),
            "battPct": .int(max(-1, min(100, st.battPct))),
            "battMv": .int(max(-1, min(0x7FFF, st.battMv))),
            "charging": .int(max(-1, min(1, st.charging))),
            "runtimeMin": .int(max(-1, min(5999, st.runtimeMin))),
            "state": .int(st.state & 0xFFFF),
            "hops": .int(0),
            "feedHigh": .int(library.durableHigh()),
            "dbId": .bytes(identity.dbId),
            "records": .int(Int64(library.recordCount())),
        ]
        if let v = cfg.version {
            f["version"] = .text(SyncNode.utf8Prefix(v, 16))
        }
        if let n = cfg.name {
            f["name"] = .text(SyncNode.utf8Prefix(n, 20))
        }
        if !links.isEmpty {
            f["link"] = .list(links)
        }
        return f
    }

    /// The longest prefix of `s` that fits in `max` UTF-8 bytes.
    static func utf8Prefix(_ s: String, _ max: Int) -> String {
        var out: String = ""
        var n: Int = 0
        for ch in s {
            let c: Int = String(ch).utf8.count
            if n + c > max {
                break
            }
            out.append(ch)
            n += c
        }
        return out
    }

    private func sendHb(_ targets: [Session]) {
        let f: [String: SyncValue] = buildHb()
        lastHbT = sched.now()
        guard let bytes = try? SyncMessageCodec.encode(type: SyncMsgType.hb, fields: f) else {
            return
        }
        for s in targets {
            s.link.send(type: SyncMsgType.hb, bytes: bytes)
        }
    }

    // MARK: - Status

    func snapshot() -> SyncNodeSnapshot {
        var infos: [SyncSessionInfo] = []
        for id in order {
            guard let s = sessions[id] else {
                continue
            }
            let p: SyncMessage? = s.core.peer
            let pid: [UInt8]? = p?.bytes("deviceId")
            infos.append(SyncSessionInfo(linkId: s.id, state: s.core.state, peerId: pid, peerKind: p?.int("kind"),
                                         peerName: p?.text("name"), peerVersion: p?.text("version"), mtu: s.link.mtu,
                                         upAtMs: s.upAtMs, wm: pid.flatMap { peers.get($0)?.wm },
                                         peerFeedHigh: pid.flatMap { peerFeedHigh[SyncHex.encode($0)] } ?? -1,
                                         pendingLive: s.link.pendingLive, counters: s.counters, lastErr: s.lastErr))
        }
        var ms: [SyncLinkMemo] = []
        for id in memoOrder {
            if let m = memos[id] {
                ms.append(m)
            }
        }
        return SyncNodeSnapshot(deviceId: cfg.deviceId, group: identity.group, dbId: identity.dbId,
                                durableHigh: library.durableHigh(), records: library.recordCount(), sessions: infos,
                                memos: ms)
    }
}
