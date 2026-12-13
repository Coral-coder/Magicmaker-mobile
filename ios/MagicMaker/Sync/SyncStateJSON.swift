import Foundation

// The `sync` section of the store file (PROTOCOL §6.1; Android's SyncStateJson, same keys): the
// ledger by key string and the peer table. Every field is optional so a partial or older section
// still decodes; restore validates each entry and drops what does not check out. Foundation only.

struct SyncLedgerEntryJSON: Codable, Equatable {
    /// updatedAt.
    var u: Int64?
    /// origin hex (absent for PRESENCE).
    var o: String?
    /// body CRC-32.
    var c: Int64?
    /// canonical body, base64 (absent for PRESENCE: rebuilt).
    var b: String?
    /// local feed seq.
    var s: Int64?
    /// syncFrom hex.
    var f: String?

    init(_ e: SyncLedgerEntry) {
        u = e.version.updatedAt
        o = e.origin.map { SyncHex.encode($0) }
        c = Int64(e.version.crc)
        b = e.cls == .presence ? nil : Data(e.body).base64EncodedString()
        s = e.seq
        f = e.syncFrom.map { SyncHex.encode($0) }
    }
}

struct SyncPeerJSON: Codable, Equatable {
    var dbId: String?
    var wm: Int64?
    var excludeOk: Bool?
    var lastSyncMs: Int64?
}

struct SyncStateJSON: Codable, Equatable {
    static let schemaVersion: Int = 1

    var schema: Int?
    var nextSyncSeq: Int64?
    var lastLocalStamp: Int64?
    var ledger: [String: SyncLedgerEntryJSON]?
    var peers: [String: SyncPeerJSON]?

    init(schema: Int? = SyncStateJSON.schemaVersion, nextSyncSeq: Int64? = 1, lastLocalStamp: Int64? = 0,
         ledger: [String: SyncLedgerEntryJSON]? = [:], peers: [String: SyncPeerJSON]? = [:]) {
        self.schema = schema
        self.nextSyncSeq = nextSyncSeq
        self.lastLocalStamp = lastLocalStamp
        self.ledger = ledger
        self.peers = peers
    }

    static func snapshot(ledger: SyncLedger, peers: [String: SyncStoredPeer]) -> SyncStateJSON {
        var l: [String: SyncLedgerEntryJSON] = [:]
        for e in ledger.sortedBySeq {
            l[e.keyString] = SyncLedgerEntryJSON(e)
        }
        var p: [String: SyncPeerJSON] = [:]
        for (k, sp) in peers {
            p[k] = SyncPeerJSON(dbId: SyncHex.encode(sp.dbId), wm: sp.wm, excludeOk: sp.excludeOk,
                                lastSyncMs: sp.lastSyncMs)
        }
        return SyncStateJSON(nextSyncSeq: ledger.nextSyncSeq, lastLocalStamp: ledger.lastLocalStamp, ledger: l, peers: p)
    }
}

struct SyncRestored {
    let entries: [SyncLedgerEntry]
    let nextSyncSeq: Int64
    let lastLocalStamp: Int64
    let peers: [String: SyncStoredPeer]
    /// At least one stored entry or peer was invalid and dropped.
    let corrupt: Bool
}

enum SyncStateCodec {
    /// Rebuild the ledger entries and peer table. A bad entry is dropped and makes the result corrupt;
    /// then nextSyncSeq = max(s) + 1 (§3.6 "corrupt ledger").
    static func restore(_ json: SyncStateJSON) -> SyncRestored {
        var dropped: Int = 0
        var good: [SyncLedgerEntry] = []
        var seqs: Set<Int64> = []
        let raw: [(String, SyncLedgerEntryJSON)] = (json.ledger ?? [:]).sorted { a, b in
            let sa: Int64 = a.value.s ?? Int64.max
            let sb: Int64 = b.value.s ?? Int64.max
            if sa != sb {
                return sa < sb
            }
            return a.key < b.key
        }.map { ($0.key, $0.value) }
        for (k, j) in raw {
            guard let e = entry(k, j), !seqs.contains(e.seq) else {
                dropped += 1
                continue
            }
            seqs.insert(e.seq)
            good.append(e)
        }
        var maxSeq: Int64 = 0
        for e in good {
            maxSeq = max(maxSeq, e.seq)
        }
        var next: Int64 = json.nextSyncSeq ?? (maxSeq + 1)
        if next < 1 {
            next = 1
        }
        let corruptLedger: Bool = dropped > 0 || json.nextSyncSeq == nil
        if corruptLedger {
            next = maxSeq + 1
        }
        var peers: [String: SyncStoredPeer] = [:]
        var badPeer: Bool = false
        for (id, p) in json.peers ?? [:] {
            guard let pid = hex8(id), let db = p.dbId.flatMap({ hex8($0) }), let wm = p.wm, wm >= 0 else {
                badPeer = true
                continue
            }
            peers[SyncHex.encode(pid)] = SyncStoredPeer(dbId: db, wm: wm, excludeOk: p.excludeOk ?? false,
                                                       lastSyncMs: p.lastSyncMs ?? 0)
        }
        return SyncRestored(entries: good, nextSyncSeq: max(next, maxSeq + 1), lastLocalStamp: json.lastLocalStamp ?? 0,
                            peers: peers, corrupt: corruptLedger || badPeer)
    }

    /// nil when `j` is not a valid stored entry for map key `k`.
    static func entry(_ k: String, _ j: SyncLedgerEntryJSON) -> SyncLedgerEntry? {
        guard let key = SyncKey.parse(keyString: k), let s = j.s, s >= 1 else {
            return nil
        }
        var from: [UInt8]? = nil
        if let f = j.f {
            guard let h = hex8(f) else {
                return nil
            }
            from = h
        }
        let bytes: [UInt8]
        if let b = j.b {
            guard let d = Data(base64Encoded: b) else {
                return nil
            }
            bytes = [UInt8](d)
        } else {
            if j.u != SyncConst.uPresence || j.o != nil {
                return nil
            }
            guard let enc = try? SyncBodyCodec.encode(SyncBody(key: key, updatedAt: SyncConst.uPresence)) else {
                return nil
            }
            bytes = enc
        }
        guard let e = try? SyncLedgerEntry(body: bytes, seq: s, syncFrom: from) else {
            return nil
        }
        if e.keyString != k || e.version.updatedAt != j.u || e.origin.map({ SyncHex.encode($0) }) != j.o
            || Int64(e.version.crc) != j.c {
            return nil
        }
        return e
    }

    /// 16 hex digits -> 8 bytes, else nil.
    static func hex8(_ s: String) -> [UInt8]? {
        if s.utf8.count != 16 {
            return nil
        }
        return SyncHex.decode(s)
    }
}
