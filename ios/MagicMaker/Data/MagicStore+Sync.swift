import Foundation

// Hub sync bound to the library rows: a port of Android's LibrarySync, LibraryRows, LibraryMigration
// and LibraryDiff (sync/*.kt). The rows are the projection of the ledger: a local edit applies the
// same projection as the matching remote record, so a local and a remote change of one key leave
// identical rows. Everything here runs on the main actor with the store.

// MARK: - Row rules (Android LibraryRows)

/// One library row with the list it is in.
struct LibPlaced {
    let place: UInt8
    let row: MagicPacket

    var isUserPreset: Bool {
        return place == SyncPlace.presets && row.userRecorded
    }
}

/// One local change from an import (Android LocalEditOp). Hexes are canonical.
enum LibEditOp {
    case user(hex: String, label: String, category: UInt8, kind: String?, note: String?, place: UInt8, preset: Bool,
              userEdited: Bool)
    case reset(hex: String, note: String?)
    case tombstone(hex: String)
    case removeRows(hex: String)
    case learn(hex: String)
    case addRaw(hex: String, label: String?)
    case newWand(hex: String, name: String?)
}

enum LibRows {
    /// HexUtils.canonicalHex without work when the text is already canonical.
    static func canon(_ hex: String) -> String {
        if hex.utf8.count >= 4 && hex.hasPrefix("8301") {
            var ok: Bool = true
            for b in hex.utf8 {
                let digit: Bool = b >= 0x30 && b <= 0x39
                let upper: Bool = b >= 0x41 && b <= 0x46
                if !digit && !upper {
                    ok = false
                    break
                }
            }
            if ok {
                return hex
            }
        }
        return HexUtils.canonicalHex(hex)
    }

    /// The generated raw-label forms for canonical `h`.
    static func isRawLabelForm(_ h: String, _ label: String) -> Bool {
        if label == MagicClassifier.rawLabel(h) || label == "Raw: \(h)" {
            return true
        }
        return label == "Raw: \(h.prefix(16))…\(h.suffix(4))"
    }

    /// The record key for `hex` in `ns`, or nil when the hex is not a valid packet (not syncable).
    static func keyFor(_ hex: String, ns: UInt8 = SyncNs.lib) -> SyncKey? {
        let h: String = canon(hex)
        if h.utf8.count % 2 != 0 {
            return nil
        }
        guard let packet = SyncHex.decode(h) else {
            return nil
        }
        do {
            try SyncKey.checkPacket(packet)
        } catch {
            return nil
        }
        return SyncKey(ns: ns, packet: packet)
    }

    static func libKeyString(_ canonicalHex: String) -> String {
        return String(SyncNs.lib) + ":" + canonicalHex
    }

    static func categoryCode(_ c: MagicCategory) -> UInt8 {
        switch c {
        case .unknown: return SyncCategory.unknown
        case .show: return SyncCategory.show
        case .animation: return SyncCategory.animation
        case .color: return SyncCategory.color
        }
    }

    static func categoryOf(_ code: UInt8?) -> MagicCategory {
        switch code {
        case SyncCategory.show?: return .show
        case SyncCategory.animation?: return .animation
        case SyncCategory.color?: return .color
        default: return .unknown
        }
    }

    private static let builtIns: [String: MagicPacket] = {
        var m: [String: MagicPacket] = [:]
        for p in PresetCatalog.asMagicPackets() {
            let h: String = canon(p.hex)
            if m[h] == nil {
                m[h] = p
            }
        }
        return m
    }()

    static func builtIn(_ hex: String) -> MagicPacket? {
        return builtIns[canon(hex)]
    }

    struct Derived {
        let label: String
        let category: MagicCategory
    }

    /// Built-in preset label/category, else the classifier's, else the raw label / UNKNOWN.
    static func derived(_ hex: String) -> Derived {
        let h: String = canon(hex)
        if let b = builtIns[h] {
            return Derived(label: b.label, category: b.category)
        }
        if let c = MagicClassifier.classify(h) {
            return Derived(label: c.label, category: c.category)
        }
        return Derived(label: MagicClassifier.rawLabel(h), category: .unknown)
    }

    /// The label was produced by the app, not typed.
    static func isGeneratedLabel(_ hex: String, _ label: String, _ typeInfo: String) -> Bool {
        guard let n = SyncText.normalizeLabel(label) else {
            return true
        }
        if typeInfo == "imported" {
            return true
        }
        let h: String = canon(hex)
        if isRawLabelForm(h, n) {
            return true
        }
        if n == SyncText.normalizeLabel(derived(h).label) {
            return true
        }
        if let c = MagicClassifier.classify(h), n == SyncText.normalizeLabel(c.label) {
            return true
        }
        return false
    }

    static func isDerivedCategory(_ hex: String, _ category: MagicCategory) -> Bool {
        if category == derived(hex).category {
            return true
        }
        return MagicClassifier.classify(canon(hex))?.category == category
    }

    /// A row carries user state: marked user-edited, or a typed label, or a changed category.
    static func rowHasUserState(_ hex: String, _ row: MagicPacket) -> Bool {
        if row.userEdited == true {
            return true
        }
        let h: String = canon(hex)
        if row.category == .unknown && isRawLabelForm(h, row.label) {
            return false
        }
        return !isGeneratedLabel(h, row.label, row.typeInfo) || !isDerivedCategory(h, row.category)
    }

    /// The USER body source: the first qualifying row in list order.
    static func userSource(_ hex: String, _ rows: [LibPlaced]) -> LibPlaced? {
        return rows.first { $0.isUserPreset || rowHasUserState(hex, $0.row) }
    }

    struct View: Equatable {
        let label: String?
        let category: UInt8
        let note: String?
        let preset: Bool
    }

    static func viewOf(_ hex: String, _ rows: [LibPlaced]) -> View {
        let preset: Bool = rows.contains { $0.isUserPreset }
        let note: String? = rows.lazy.compactMap { $0.row.note }.first.flatMap { SyncText.normalizeNote($0) }
        guard let src = userSource(hex, rows) else {
            return View(label: nil, category: categoryCode(derived(hex).category), note: note, preset: false)
        }
        let label: String? = SyncText.normalizeLabel(src.row.label) ?? SyncText.normalizeLabel(derived(hex).label)
        return View(label: label, category: categoryCode(src.row.category), note: note, preset: preset)
    }

    /// Re-hearing a packet that already has a row (spec §5.4): never rewrites `hex`; follows the
    /// classifier's label only while the row is not user-edited; a starlight row takes the heard
    /// colours and keeps / gains `wandVerified`.
    static func relabelOnRehear(_ existing: MagicPacket, heard: MagicPacket, verified: Bool = false) -> MagicPacket {
        var out: MagicPacket = existing
        if existing.userEdited != true && existing.label != heard.label {
            out.label = heard.label
        }
        if existing.typeInfo == "starlight" {
            let v: Bool = verified || existing.wandVerified
            if out.colors != heard.colors || out.wandVerified != v {
                out.colors = heard.colors
                out.wandVerified = v
            }
        }
        return out
    }

    /// Canonical hex -> its rows, hexes in first-visit order (presets, colors, library, raw).
    static func byHex(_ lists: [(UInt8, [MagicPacket])]) -> (order: [String], rows: [String: [LibPlaced]]) {
        var order: [String] = []
        var rows: [String: [LibPlaced]] = [:]
        for (place, list) in lists {
            for r in list {
                let h: String = canon(r.hex)
                if rows[h] == nil {
                    order.append(h)
                    rows[h] = []
                }
                rows[h]?.append(LibPlaced(place: place, row: r))
            }
        }
        return (order, rows)
    }

    /// The `newwand_names` text -> canonical HEX -> name.
    static func parseNewWandJSON(_ text: String?) -> [String: String] {
        guard let t = text, let d = t.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (k, v) in o {
            if let s = v as? String {
                out[k.uppercased()] = s
            }
        }
        return out
    }

    /// The import diff (Android LibraryDiff): the incoming rows against these, as local edits.
    static func diff(internalLists: [(UInt8, [MagicPacket])], internalNames: [String: String],
                     externalLists: [(UInt8, [MagicPacket])], externalNames: [String: String],
                     isSyncable: (String) -> Bool) -> [LibEditOp] {
        var ops: [LibEditOp] = []
        let iBy = byHex(internalLists)
        let eBy = byHex(externalLists)
        for hex in eBy.order {
            guard let eRows = eBy.rows[hex] else {
                continue
            }
            let iRows: [LibPlaced]? = iBy.rows[hex]
            if keyFor(hex) == nil && iRows == nil {
                continue
            }
            let eView: View = viewOf(hex, eRows)
            if let iRows = iRows {
                if viewOf(hex, iRows) != eView {
                    ops.append(opFor(hex, eRows, eView))
                }
                continue
            }
            let learned: Bool = eRows.contains { $0.place == SyncPlace.colors || $0.place == SyncPlace.library }
            let classified: Bool = (MagicClassifier.classify(hex)?.category ?? .unknown) != .unknown
            if learned && classified {
                ops.append(.learn(hex: hex))
            } else if let raw = eRows.first(where: { $0.place == SyncPlace.raw }) {
                ops.append(.addRaw(hex: hex, label: raw.row.label))
            } else if learned {
                ops.append(.addRaw(hex: hex, label: eRows[0].row.label))
            }
            if eView.label != nil {
                ops.append(opFor(hex, eRows, eView))
            }
        }
        for hex in iBy.order where eBy.rows[hex] == nil {
            ops.append(isSyncable(hex) ? .tombstone(hex: hex) : .removeRows(hex: hex))
        }
        func norm(_ m: [String: String]) -> [String: String] {
            var out: [String: String] = [:]
            for (k, v) in m {
                if let n = SyncText.normalizeLabel(v) {
                    out[canon(k)] = n
                }
            }
            return out
        }
        let iNames: [String: String] = norm(internalNames)
        let eNames: [String: String] = norm(externalNames)
        for hex in eNames.keys.sorted() where iNames[hex] != eNames[hex] {
            ops.append(.newWand(hex: hex, name: eNames[hex]))
        }
        for hex in iNames.keys.sorted() where eNames[hex] == nil {
            ops.append(.newWand(hex: hex, name: nil))
        }
        return ops
    }

    private static func opFor(_ hex: String, _ eRows: [LibPlaced], _ v: View) -> LibEditOp {
        guard let label = v.label else {
            return .reset(hex: hex, note: v.note)
        }
        let src: LibPlaced = userSource(hex, eRows) ?? eRows[0]
        let edited: Bool = eRows.contains { rowHasUserState(hex, $0.row) }
        return .user(hex: hex, label: label, category: v.category, kind: SyncText.normalizeKind(src.row.typeInfo),
                     note: v.note, place: v.preset ? SyncPlace.presets : src.place, preset: v.preset,
                     userEdited: edited || !v.preset)
    }
}

// MARK: - Sync state held by the store

final class StoreSyncState {
    var ledger: SyncLedger = SyncLedger()
    var peers: [String: SyncStoredPeer] = [:]
    var pendingKeys: [String] = []
    var pendingSet: Set<String> = []
    var durable: Int64 = 0
    var skippedPresence: Int = 0
    var rejected: Int = 0
    /// importHexesToLibrary: learned hexes collect here for one bulk PRESENCE batch.
    var learnBatch: [String]?
    /// The PRESENCE projection is running the learn routine (no record, no serial pref).
    var learningFromSync: Bool = false
    /// The ledger is loaded and the store can be written: sync may run.
    var installed: Bool = false
    var identity: SyncIdentityStore?
    var onLocalChanges: (([SyncLedgerEntry], Bool) -> Void)?
    var onDurable: (() -> Void)?
    /// The New-Wand names pref changed (the view model re-reads it).
    var onNewWandNames: (() -> Void)?
}

private enum SyncProj {
    case tombstone
    case user(label: String, category: UInt8, kind: String?, note: String?, place: UInt8, preset: Bool)
    case reset(note: String?)
    case presence
}

// MARK: - Store binding (Android LibrarySync)

extension MagicStore {
    private static let newWandNamesKey: String = "newwand_names"

    private var ss: StoreSyncState {
        return syncState
    }

    var syncNewWandNames: [String: String] {
        get {
            return LibRows.parseNewWandJSON(UserDefaults.standard.string(forKey: Self.newWandNamesKey))
        }
        set {
            var text: String = "{}"
            if let d = try? JSONSerialization.data(withJSONObject: newValue, options: [.sortedKeys]),
               let s = String(data: d, encoding: .utf8) {
                text = s
            }
            UserDefaults.standard.set(text, forKey: Self.newWandNamesKey)
            ss.onNewWandNames?()
        }
    }

    private func allocPacketId() -> Int64 {
        let id: Int64 = nextPacketId
        nextPacketId += 1
        return id
    }

    private func selfId() -> [UInt8] {
        return ss.identity?.deviceId ?? SyncConst.zero8
    }

    private static func wallMs() -> Int64 {
        return Int64(Date().timeIntervalSince1970 * 1000)
    }

    private var rowLists: [(UInt8, [MagicPacket])] {
        return [(SyncPlace.presets, presets), (SyncPlace.colors, learnedColors), (SyncPlace.library, learnedLibrary),
                (SyncPlace.raw, learnedRaw)]
    }

    // MARK: Load

    /// Restores the stored ledger or migrates the rows (once), then applies the identity rules.
    /// `stored`: the store file's `sync` section; `hadBase`: a store file was read. Returns true
    /// when the store should be written now.
    func syncInstall(stored: SyncStateJSON?, hadBase: Bool) -> Bool {
        let identity: SyncIdentityStore = SyncIdentityStore.load(nowMs: Self.wallMs())
        ss.identity = identity
        var corrupt: Bool = false
        var migrated: Bool = false
        let ledger: SyncLedger = SyncLedger()
        var peers: [String: SyncStoredPeer] = [:]
        if let stored = stored {
            let r: SyncRestored = SyncStateCodec.restore(stored)
            ledger.reset(entries: r.entries, nextSyncSeq: r.nextSyncSeq, lastLocalStamp: r.lastLocalStamp)
            peers = r.peers
            corrupt = r.corrupt
        } else if hadBase {
            migrate(into: ledger, selfId: identity.deviceId)
            migrated = true
        }
        let durableHigh: Int64 = (hadBase && stored != nil) ? ledger.nextSyncSeq - 1 : 0
        // Android IdentityReconcile.decide (no external file on the iPhone).
        var newDbId: Bool = false
        var resetPeers: Bool = false
        var issued: Int64? = nil
        if !identity.wasPresent {
            resetPeers = true
            issued = ledger.nextSyncSeq
        } else if corrupt || ledger.nextSyncSeq < identity.issuedSeq || (migrated && identity.issuedSeq > 0) {
            newDbId = true
            resetPeers = true
            issued = ledger.nextSyncSeq
        }
        identity.reconcile(newDbId: newDbId, issuedSeq: issued)
        if resetPeers {
            for (k, p) in peers {
                peers[k] = SyncStoredPeer(dbId: p.dbId, wm: 0, excludeOk: false, lastSyncMs: p.lastSyncMs)
            }
        }
        ss.ledger = ledger
        ss.peers = peers
        ss.pendingKeys = []
        ss.pendingSet = []
        ss.durable = durableHigh
        ss.installed = true
        return migrated || newDbId || resetPeers
    }

    /// Schema 0 -> 1 (spec §5.2, u = LEGACY_USER_IOS).
    private func migrate(into ledger: SyncLedger, selfId: [UInt8]) {
        let by = LibRows.byHex(rowLists)
        var projected: [String: SyncBody] = [:]
        for hex in by.order {
            guard let placed = by.rows[hex], let key = LibRows.keyFor(hex) else {
                continue
            }
            if let src = LibRows.userSource(hex, placed) {
                let preset: Bool = placed.contains { $0.isUserPreset }
                let edited: Bool = placed.contains { LibRows.rowHasUserState(hex, $0.row) }
                guard let label = SyncText.normalizeLabel(src.row.label) ?? SyncText.normalizeLabel(LibRows.derived(hex).label) else {
                    continue
                }
                var flags: UInt8 = 0
                if edited || !preset {
                    flags |= SyncFlag.userEdited
                }
                if preset {
                    flags |= SyncFlag.preset
                }
                let body: SyncBody = SyncBody(key: key, updatedAt: SyncConst.uLegacyIos, origin: selfId, flags: flags,
                                              label: label, category: LibRows.categoryCode(src.row.category),
                                              note: src.row.note.flatMap { SyncText.normalizeNote($0) },
                                              kind: SyncText.normalizeKind(src.row.typeInfo), place: src.place)
                if let bytes = try? SyncBodyCodec.encode(body), (try? ledger.insertLocal(bytes)) != nil {
                    projected[hex] = body
                }
            } else if placed.contains(where: { $0.place == SyncPlace.colors || $0.place == SyncPlace.library }) {
                _ = try? ledger.localLearn(packet: key.packet)
            }
        }
        let names: [String: String] = syncNewWandNames
        var normNames: [String: String] = [:]
        for k in names.keys.sorted(by: { LibRows.canon($0) < LibRows.canon($1) }) {
            let h: String = LibRows.canon(k)
            guard let label = SyncText.normalizeLabel(names[k] ?? "") else {
                continue
            }
            normNames[h] = label
            guard let key = LibRows.keyFor(h, ns: SyncNs.newWand) else {
                continue
            }
            let body: SyncBody = SyncBody(key: key, updatedAt: SyncConst.uLegacyIos, origin: selfId, label: label)
            if let bytes = try? SyncBodyCodec.encode(body) {
                _ = try? ledger.insertLocal(bytes)
            }
        }
        if !projected.isEmpty {
            func project(_ list: [MagicPacket]) -> [MagicPacket] {
                return list.map { r in
                    guard let b = projected[LibRows.canon(r.hex)], let label = b.label else {
                        return r
                    }
                    var o: MagicPacket = r
                    o.label = label
                    o.category = LibRows.categoryOf(b.category)
                    o.note = b.note
                    o.userEdited = true
                    return o
                }
            }
            presets = project(presets)
            learnedColors = project(learnedColors)
            learnedLibrary = project(learnedLibrary)
            learnedRaw = project(learnedRaw)
            rebuildRawIndex()
        }
        if normNames != names {
            syncNewWandNames = normNames
        }
    }

    // MARK: Store write

    /// The `sync` section for a store write; page records still waiting for their commit are
    /// projected first.
    func syncSnapshot() -> SyncStateJSON? {
        if !ss.installed {
            return nil
        }
        projectPending()
        return SyncStateJSON.snapshot(ledger: ss.ledger, peers: ss.peers)
    }

    var syncInstalled: Bool {
        return ss.installed
    }

    var syncNextSeq: Int64 {
        return ss.ledger.nextSyncSeq
    }

    /// A store write holding every seq below `seqAtSnapshot` completed (§3.5).
    func syncOnSaved(_ seqAtSnapshot: Int64) {
        if !ss.installed {
            return
        }
        if seqAtSnapshot - 1 > ss.durable {
            ss.durable = seqAtSnapshot - 1
        }
        ss.identity?.ensureIssued(seqAtSnapshot)
        ss.onDurable?()
    }

    private func projectPending() {
        if ss.pendingKeys.isEmpty {
            return
        }
        var entries: [SyncLedgerEntry] = []
        for k in ss.pendingKeys {
            if let e = ss.ledger.entries[k] {
                entries.append(e)
            }
        }
        ss.pendingKeys = []
        ss.pendingSet = []
        projectEntries(entries, remote: true)
        bumpRevision()
    }

    // MARK: Library port (called by the engine)

    var syncDurableHigh: Int64 {
        return ss.durable
    }

    var syncRecordCount: Int {
        return ss.ledger.entries.count
    }

    var syncStats: (records: Int, tombstones: Int, skippedPresence: Int, rejected: Int) {
        return (ss.ledger.entries.count, ss.ledger.tombstoneCount, ss.skippedPresence, ss.rejected)
    }

    var syncPeers: [String: SyncStoredPeer] {
        return ss.peers
    }

    func syncPutPeer(_ peerId: [UInt8], dbId: [UInt8], wm: Int64, excludeOk: Bool, lastSyncMs: Int64?) {
        let k: String = SyncHex.encode(peerId)
        let old: SyncStoredPeer? = ss.peers[k]
        ss.peers[k] = SyncStoredPeer(dbId: dbId, wm: wm, excludeOk: excludeOk, lastSyncMs: lastSyncMs ?? old?.lastSyncMs ?? 0)
        save()
    }

    func syncServePage(_ pull: SyncMessage, excludeOk: Bool, puller: [UInt8]) throws -> (recs: [[UInt8]], pageEnd: SyncPageEnd) {
        let since: Int64 = pull.int("since") ?? 0
        let limit: Int64 = pull.int("limit") ?? SyncConst.pullLimitDefault
        let maxBytes: Int64 = pull.int("maxBytes") ?? SyncConst.pullMaxBytesDefault
        let exclude: Bool = (pull.int("exclude") ?? 0) == 1 && excludeOk
        let reqId: Int64 = pull.int("reqId") ?? 1
        return try SyncFeed.servePage(entries: ss.ledger.feed, durableHigh: ss.durable, since: since, limit: limit,
                                      maxBytes: maxBytes, excludeActive: exclude, puller: puller, reqId: reqId)
    }

    func syncApplyRemote(_ body: [UInt8], sender: [UInt8], nowMs: Int64?, live: Bool) -> SyncApplyResult {
        let r: SyncApplyResult = ss.ledger.applyRemote(body, from: sender, nowMs: nowMs)
        switch r.status {
        case .accept:
            if let e = r.entry {
                if live {
                    projectEntries([e], remote: true)
                    bumpRevision()
                } else if ss.pendingSet.insert(e.keyString).inserted {
                    ss.pendingKeys.append(e.keyString)
                }
            }
        case .badMsg, .clock:
            ss.rejected += 1
        case .duplicate, .stale:
            break
        }
        if r.status == .accept && live {
            save()
        }
        return r
    }

    func syncCommitPage(_ peerId: [UInt8], dbId: [UInt8], wm: Int64, excludeOk: Bool, lastSyncMs: Int64) {
        projectPending()
        ss.peers[SyncHex.encode(peerId)] = SyncStoredPeer(dbId: dbId, wm: wm, excludeOk: excludeOk, lastSyncMs: lastSyncMs)
        save()
        flushSave()
    }

    // MARK: Local-edit hooks

    func syncIsSyncable(_ hex: String) -> Bool {
        return ss.ledger.entries[LibRows.libKeyString(LibRows.canon(hex))] != nil
    }

    /// Learn paths skip a tombstoned hex (spec §2.7).
    func syncIsTombstoned(_ hex: String) -> Bool {
        return ss.ledger.entries[LibRows.libKeyString(LibRows.canon(hex))]?.isDeleted == true
    }

    /// Rename / recategorise / note, applied to every row with the hex. nil = unchanged; a blank
    /// label = RESET; a blank note clears it.
    @discardableResult
    func syncUserEdit(_ hex: String, label: String?, category: UInt8?, note: String?) -> SyncLedgerEntry? {
        let h: String = LibRows.canon(hex)
        let placed: [LibPlaced] = rowsOf(h)
        guard let first = placed.first else {
            return nil
        }
        let newNote: String? = note != nil ? SyncText.normalizeNote(note ?? "") : currentNote(placed)
        let e: SyncLedgerEntry?
        if let l = label, SyncText.normalizeLabel(l) == nil {
            e = localReset(h, note: newNote)
        } else {
            let newLabel: String = SyncText.normalizeLabel(label ?? first.row.label)
                ?? SyncText.normalizeLabel(LibRows.derived(h).label) ?? h
            e = localUser(hex: h, label: newLabel, category: category ?? LibRows.categoryCode(first.row.category),
                          kind: SyncText.normalizeKind(first.row.typeInfo), note: newNote, place: first.place,
                          preset: placed.contains { $0.isUserPreset }, userEdited: true)
        }
        finishLocal(e.map { [$0] } ?? [], bulk: false)
        return e
    }

    /// A note: USER when any row with the hex is user-edited, else RESET carrying the note.
    func syncNote(_ hex: String, note: String) {
        let h: String = LibRows.canon(hex)
        let placed: [LibPlaced] = rowsOf(h)
        if placed.isEmpty {
            return
        }
        if placed.contains(where: { $0.row.userEdited == true }) {
            syncUserEdit(h, label: nil, category: nil, note: note)
            return
        }
        let e: SyncLedgerEntry? = localReset(h, note: SyncText.normalizeNote(note))
        finishLocal(e.map { [$0] } ?? [], bulk: false)
    }

    /// saveCustomPreset (USER|PRESET). Call after the user preset row is in `presets`.
    func syncSavePreset(_ hex: String, label: String, userTyped: Bool) {
        let h: String = LibRows.canon(hex)
        let placed: [LibPlaced] = rowsOf(h)
        guard let preset = placed.first(where: { $0.isUserPreset }) else {
            return
        }
        var useLabel: String = label
        var edited: Bool = userTyped
        if !userTyped, let renamed = placed.first(where: { !$0.isUserPreset && $0.row.userEdited == true }) {
            useLabel = renamed.row.label
            edited = true
        }
        let nLabel: String = SyncText.normalizeLabel(useLabel) ?? SyncText.normalizeLabel(LibRows.derived(h).label) ?? h
        let e: SyncLedgerEntry? = localUser(hex: h, label: nLabel, category: LibRows.categoryCode(preset.row.category),
                                            kind: SyncText.normalizeKind(preset.row.typeInfo), note: currentNote(placed),
                                            place: SyncPlace.presets, preset: true, userEdited: edited)
        finishLocal(e.map { [$0] } ?? [], bulk: false)
    }

    /// Deletes: every learned row and user preset with each hex goes, built-ins reset; a TOMBSTONE
    /// for each syncable key. Multi-key deletes are bulk.
    func syncDelete(_ hexes: [String], bulk: Bool = false) {
        var out: [SyncLedgerEntry] = []
        var projs: [String: SyncProj] = [:]
        var order: [String] = []
        for hex in hexes {
            let h: String = LibRows.canon(hex)
            if projs[h] != nil {
                continue
            }
            projs[h] = .tombstone
            order.append(h)
            if let e = tombstoneRecord(h) {
                out.append(e)
            }
        }
        projectLib(projs, order: order, remote: false)
        finishLocal(out, bulk: bulk || hexes.count > 1)
    }

    /// A learn path created a row in colors / library: PRESENCE iff no entry (not from sync).
    func syncLearned(_ hex: String) {
        if !ss.installed || ss.learningFromSync {
            return
        }
        if ss.learnBatch != nil {
            ss.learnBatch?.append(hex)
            return
        }
        let e: SyncLedgerEntry? = presenceRecord(LibRows.canon(hex))
        finishLocal(e.map { [$0] } ?? [], bulk: false)
    }

    func syncLearnedAll(_ hexes: [String]) {
        if !ss.installed {
            return
        }
        var out: [SyncLedgerEntry] = []
        for h in hexes {
            if let e = presenceRecord(LibRows.canon(h)) {
                out.append(e)
            }
        }
        finishLocal(out, bulk: true)
    }

    func syncBeginLearnBatch() {
        ss.learnBatch = []
    }

    func syncEndLearnBatch() {
        let batch: [String] = ss.learnBatch ?? []
        ss.learnBatch = nil
        if !batch.isEmpty {
            syncLearnedAll(batch)
        }
    }

    var syncLearningFromSync: Bool {
        return ss.learningFromSync
    }

    /// New-Wand name (NEWWAND; blank = deleted). Updates `newwand_names`.
    func syncNewWandName(_ hex: String, name: String) {
        let e: SyncLedgerEntry? = newWandEdit(LibRows.canon(hex), name: name)
        finishLocal(e.map { [$0] } ?? [], bulk: false)
    }

    /// An import as local edits: every op stamped now, origin self, bulk.
    func syncDiff(_ ops: [LibEditOp]) {
        var out: [SyncLedgerEntry] = []
        for op in ops {
            switch op {
            case let .user(hex, label, category, kind, note, place, preset, userEdited):
                let h: String = LibRows.canon(hex)
                if let e = localUser(hex: h, label: label, category: category, kind: kind, note: note, place: place,
                                     preset: preset, userEdited: userEdited) {
                    out.append(e)
                }
            case let .reset(hex, note):
                if let e = localReset(LibRows.canon(hex), note: note.flatMap { SyncText.normalizeNote($0) }) {
                    out.append(e)
                }
            case let .tombstone(hex):
                let h: String = LibRows.canon(hex)
                if let e = tombstoneRecord(h) {
                    out.append(e)
                }
                projectLib([h: .tombstone], order: [h], remote: false)
            case let .removeRows(hex):
                removeRows(LibRows.canon(hex))
            case let .learn(hex):
                let h: String = LibRows.canon(hex)
                if !syncIsTombstoned(h) && rowsOf(h).isEmpty && learnFromSync(h), let e = presenceRecord(h) {
                    out.append(e)
                }
            case let .addRaw(hex, label):
                let h: String = LibRows.canon(hex)
                if !syncIsTombstoned(h) && rowsOf(h).isEmpty {
                    addRawRow(h, label: label)
                }
            case let .newWand(hex, name):
                if let e = newWandEdit(LibRows.canon(hex), name: name ?? "") {
                    out.append(e)
                }
            }
        }
        finishLocal(out, bulk: true)
    }

    // MARK: Record building

    private func localUser(hex h: String, label: String, category: UInt8, kind: String?, note: String?, place: UInt8,
                           preset: Bool, userEdited: Bool) -> SyncLedgerEntry? {
        let nLabel: String = SyncText.normalizeLabel(label) ?? SyncText.normalizeLabel(LibRows.derived(h).label) ?? h
        var proj: SyncProj = .user(label: nLabel, category: category, kind: kind.flatMap { SyncText.normalizeKind($0) },
                                   note: note.flatMap { SyncText.normalizeNote($0) }, place: place, preset: preset)
        var entry: SyncLedgerEntry? = nil
        if ss.installed, let key = LibRows.keyFor(h), case let .user(l, c, k, n, p, pr) = proj {
            if let r = try? ss.ledger.localEdit(.user, key: key, nowMs: Self.wallMs(), selfId: selfId(), label: l,
                                                category: c, kind: k, place: p, note: n, preset: pr,
                                                userEdited: userEdited || !pr) {
                entry = r.entry
                proj = Self.projOf(r.entry)
            }
        }
        projectLib([h: proj], order: [h], remote: false)
        return entry
    }

    private func localReset(_ h: String, note: String?) -> SyncLedgerEntry? {
        var proj: SyncProj = .reset(note: note)
        var entry: SyncLedgerEntry? = nil
        if ss.installed, let key = LibRows.keyFor(h),
           let r = try? ss.ledger.localEdit(.reset, key: key, nowMs: Self.wallMs(), selfId: selfId(), note: note) {
            entry = r.entry
            proj = Self.projOf(r.entry)
        }
        projectLib([h: proj], order: [h], remote: false)
        return entry
    }

    /// TOMBSTONE iff the key has a live (non-deleted) entry. No projection.
    private func tombstoneRecord(_ h: String) -> SyncLedgerEntry? {
        guard ss.installed, let key = LibRows.keyFor(h), let cur = ss.ledger.get(key), !cur.isDeleted else {
            return nil
        }
        return try? ss.ledger.localEdit(.tombstone, key: key, nowMs: Self.wallMs(), selfId: selfId()).entry
    }

    private func presenceRecord(_ h: String) -> SyncLedgerEntry? {
        guard ss.installed, let key = LibRows.keyFor(h) else {
            return nil
        }
        return (try? ss.ledger.localLearn(packet: key.packet)) ?? nil
    }

    private func newWandEdit(_ h: String, name: String) -> SyncLedgerEntry? {
        let n: String? = SyncText.normalizeLabel(name)
        var entry: SyncLedgerEntry? = nil
        if ss.installed, let key = LibRows.keyFor(h, ns: SyncNs.newWand) {
            entry = try? ss.ledger.localEdit(.newWand, key: key, nowMs: Self.wallMs(), selfId: selfId(), label: n).entry
        }
        var m: [String: String] = syncNewWandNames
        if let n = n {
            m[h] = n
        } else {
            m.removeValue(forKey: h)
        }
        syncNewWandNames = m
        return entry
    }

    private func finishLocal(_ entries: [SyncLedgerEntry], bulk: Bool) {
        if entries.isEmpty {
            return
        }
        ss.onLocalChanges?(entries, bulk)
        save()
    }

    // MARK: Projection (spec §2.6)

    /// The projection of a LIB entry by its record class (NEWWAND is not a LIB projection).
    private static func projOf(_ e: SyncLedgerEntry) -> SyncProj {
        let b: SyncBody = e.fields
        switch e.cls {
        case .tombstone:
            return .tombstone
        case .user:
            return .user(label: b.label ?? "", category: b.category ?? SyncCategory.unknown, kind: b.kind, note: b.note,
                         place: b.place ?? SyncPlace.library, preset: (b.flags & SyncFlag.preset) != 0)
        case .reset:
            return .reset(note: b.note)
        case .presence, .newWand:
            return .presence
        }
    }

    /// Current entries: LIB in one pass per list, NEWWAND onto `newwand_names`.
    private func projectEntries(_ entries: [SyncLedgerEntry], remote: Bool) {
        var lib: [String: SyncProj] = [:]
        var order: [String] = []
        var names: [String: String]? = nil
        for e in entries {
            let h: String = SyncHex.encode(e.key.packet)
            if e.key.ns == SyncNs.newWand {
                var m: [String: String] = names ?? syncNewWandNames
                if e.isDeleted || e.fields.label == nil {
                    m.removeValue(forKey: h)
                } else if let l = e.fields.label {
                    m[h] = l
                }
                names = m
            } else {
                if lib[h] == nil {
                    order.append(h)
                }
                lib[h] = Self.projOf(e)
            }
        }
        if let n = names, n != syncNewWandNames {
            syncNewWandNames = n
        }
        projectLib(lib, order: order, remote: remote)
    }

    /// Applies `projs` (canonical hex -> projection) to the rows: one pass per list, then the adds.
    private func projectLib(_ projs: [String: SyncProj], order: [String], remote: Bool) {
        if projs.isEmpty {
            return
        }
        var present: Set<String> = []
        var userPreset: Set<String> = []
        var touched: [Bool] = [false, false, false, false, false]
        for (place, list) in rowLists {
            for r in list {
                let h: String = LibRows.canon(r.hex)
                if projs[h] == nil {
                    continue
                }
                present.insert(h)
                touched[Int(place)] = true
                if place == SyncPlace.presets && r.userRecorded {
                    userPreset.insert(h)
                }
            }
        }
        var kept: Set<String> = []
        if touched[Int(SyncPlace.presets)] {
            var out: [MagicPacket] = []
            for r in presets {
                let h: String = LibRows.canon(r.hex)
                guard let p = projs[h] else {
                    out.append(r)
                    continue
                }
                var row: MagicPacket? = r
                switch p {
                case .tombstone:
                    row = r.userRecorded ? nil : Self.resetBuiltIn(r)
                case let .user(_, _, _, _, _, preset):
                    row = (r.userRecorded && !preset) ? nil : Self.applyUser(r, p)
                case .reset:
                    row = Self.applyReset(r, p)
                case .presence:
                    break
                }
                if let row = row {
                    out.append(row)
                    kept.insert(h)
                }
            }
            presets = out
        }
        func learned(_ list: [MagicPacket]) -> [MagicPacket] {
            var out: [MagicPacket] = []
            out.reserveCapacity(list.count)
            for r in list {
                let h: String = LibRows.canon(r.hex)
                guard let p = projs[h] else {
                    out.append(r)
                    continue
                }
                switch p {
                case .tombstone:
                    continue
                case .user:
                    out.append(Self.applyUser(r, p))
                case .reset:
                    out.append(Self.applyReset(r, p))
                case .presence:
                    out.append(r)
                }
                kept.insert(h)
            }
            return out
        }
        if touched[Int(SyncPlace.colors)] {
            learnedColors = learned(learnedColors)
        }
        if touched[Int(SyncPlace.library)] {
            learnedLibrary = learned(learnedLibrary)
        }
        var rawChanged: Bool = false
        if touched[Int(SyncPlace.raw)] {
            let before: Int = learnedRaw.count
            learnedRaw = learned(learnedRaw)
            rawChanged = learnedRaw.count != before
        }
        var libraryAdded: Bool = false
        for h in order {
            guard let p = projs[h] else {
                continue
            }
            switch p {
            case .tombstone:
                break
            case let .user(_, _, _, _, place, preset):
                if preset && !userPreset.contains(h) {
                    presets.append(newRow(h, p, place: SyncPlace.presets))
                } else if !preset && !kept.contains(h) {
                    let at: UInt8 = place == SyncPlace.presets ? SyncPlace.library : place
                    let row: MagicPacket = newRow(h, p, place: at)
                    if at == SyncPlace.colors {
                        learnedColors.append(row)
                    } else if at == SyncPlace.raw {
                        learnedRaw.append(row)
                        rawChanged = true
                    } else {
                        learnedLibrary.append(row)
                        libraryAdded = true
                    }
                }
            case .reset, .presence:
                if !present.contains(h) {
                    if !learnFromSync(h) && remote {
                        ss.skippedPresence += 1
                    }
                }
            }
        }
        if libraryAdded {
            resortLibrary()
        }
        if rawChanged {
            rebuildRawIndex()
        }
    }

    private static func applyUser(_ r: MagicPacket, _ p: SyncProj) -> MagicPacket {
        guard case let .user(label, category, kind, note, _, _) = p else {
            return r
        }
        let cat: MagicCategory = LibRows.categoryOf(category)
        let k: String = kind ?? r.typeInfo
        if r.label == label && r.category == cat && r.typeInfo == k && r.note == note && r.userEdited == true {
            return r
        }
        var o: MagicPacket = r
        o.label = label
        o.category = cat
        o.typeInfo = k
        o.note = note
        o.userEdited = true
        return o
    }

    private static func applyReset(_ r: MagicPacket, _ p: SyncProj) -> MagicPacket {
        guard case let .reset(note) = p else {
            return r
        }
        let d: LibRows.Derived = LibRows.derived(r.hex)
        if r.label == d.label && r.category == d.category && r.userEdited == nil && r.note == note {
            return r
        }
        var o: MagicPacket = r
        o.label = d.label
        o.category = d.category
        o.userEdited = nil
        o.note = note
        return o
    }

    private static func resetBuiltIn(_ r: MagicPacket) -> MagicPacket {
        var o: MagicPacket = r
        o.userEdited = nil
        o.note = nil
        if let b = LibRows.builtIn(r.hex) {
            o.label = b.label
            o.category = b.category
            o.typeInfo = b.typeInfo
        }
        return o
    }

    /// A row created by a USER projection: classifier colours / simKey when known.
    private func newRow(_ h: String, _ p: SyncProj, place: UInt8) -> MagicPacket {
        guard case let .user(label, category, kind, note, _, _) = p else {
            return MagicPacket(hex: h, label: h, category: .unknown, typeInfo: "raw", simKey: "RAW:\(h)")
        }
        let cat: MagicCategory = LibRows.categoryOf(category)
        var row: MagicPacket
        if place == SyncPlace.raw {
            row = MagicPacket(id: allocPacketId(), hex: h, label: label, category: cat, typeInfo: kind ?? "raw",
                              colors: "", simKey: "RAW:\(h)", userRecorded: false)
        } else {
            let c: ClassifiedPacket? = MagicClassifier.classify(h)
            row = MagicPacket(id: allocPacketId(), hex: h, label: label, category: cat,
                              typeInfo: kind ?? c?.typeInfo ?? "raw", colors: c?.colors ?? "",
                              simKey: c?.simKey ?? "USER:\(h)", userRecorded: true)
        }
        row.note = note
        row.userEdited = true
        return row
    }

    private func addRawRow(_ h: String, label: String?) {
        let row: MagicPacket = MagicPacket(id: allocPacketId(), hex: h,
                                           label: label.flatMap { SyncText.normalizeLabel($0) } ?? MagicClassifier.rawLabel(h),
                                           category: .unknown, typeInfo: "raw", simKey: "RAW:\(h)", userRecorded: true)
        learnedRaw.append(row)
        rebuildRawIndex()
    }

    private func removeRows(_ h: String) {
        func drop(_ list: [MagicPacket]) -> [MagicPacket] {
            return list.filter { LibRows.canon($0.hex) != h }
        }
        let p: [MagicPacket] = drop(presets)
        if p.count != presets.count {
            presets = p
        }
        let c: [MagicPacket] = drop(learnedColors)
        if c.count != learnedColors.count {
            learnedColors = c
        }
        let l: [MagicPacket] = drop(learnedLibrary)
        if l.count != learnedLibrary.count {
            learnedLibrary = l
        }
        let r: [MagicPacket] = drop(learnedRaw)
        if r.count != learnedRaw.count {
            learnedRaw = r
            rebuildRawIndex()
        }
    }

    /// The rows of `h` in list order (presets, colors, library, raw).
    private func rowsOf(_ h: String) -> [LibPlaced] {
        var out: [LibPlaced] = []
        for (place, list) in rowLists {
            for r in list where LibRows.canon(r.hex) == h {
                out.append(LibPlaced(place: place, row: r))
            }
        }
        return out
    }

    private func currentNote(_ placed: [LibPlaced]) -> String? {
        return placed.lazy.compactMap { $0.row.note }.first.flatMap { SyncText.normalizeNote($0) }
    }

    /// The PRESENCE projection: the learn routine without a record, serial pref or rssi.
    private func learnFromSync(_ hex: String) -> Bool {
        let canonical: String = HexUtils.canonicalHex(hex)
        if MagicClassifier.isLibraryNoise(canonical) {
            return false
        }
        guard let classified = MagicClassifier.classify(canonical) else {
            return false
        }
        if classified.category == .unknown || classified.typeInfo == "ping" {
            return false
        }
        ss.learningFromSync = true
        defer {
            ss.learningFromSync = false
        }
        return addClassifiedToLibrary(classified, rawHex: canonical, rssi: 0).added
    }
}
