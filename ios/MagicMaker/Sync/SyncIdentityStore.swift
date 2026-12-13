import Foundation
import Security

// The iPhone's sync identity (PROTOCOL §2, §6; Android's SyncIdentityFile): a fixed deviceId, the
// dbId of this ledger, issuedSeq (the highest feed seq that may have left the phone) in
// `Application Support/sync_identity.json`, excluded from backup, and the group key in the Keychain
// (after first unlock). The iPhone founds the group: with no key in the Keychain it makes one.
// Used on the main queue only.

final class SyncIdentityStore: SyncNodeIdentity {
    private struct FileJSON: Codable, Equatable {
        var v: Int?
        var deviceId: String?
        var dbId: String?
        var issuedSeq: Int64?
        var createdMs: Int64?
    }

    static let fileName: String = "sync_identity.json"
    private static let keychainService: String = "com.magicmaker.sync"
    private static let keychainAccount: String = "groupKey"

    private let url: URL
    private var data: FileJSON
    private var groupCache: SyncGroup?
    /// False when the file was missing or invalid at load (a fresh identity was made).
    let wasPresent: Bool
    /// Hub / relay peripherals of another group (FOREIGN), by CoreBluetooth identifier.
    private(set) var foreign: Set<String> = []

    private init(url: URL, data: FileJSON, wasPresent: Bool) {
        self.url = url
        self.data = data
        self.wasPresent = wasPresent
    }

    var deviceId: [UInt8] {
        return SyncHex.decode(data.deviceId ?? "") ?? SyncConst.zero8
    }

    var dbId: [UInt8] {
        return SyncHex.decode(data.dbId ?? "") ?? SyncConst.zero8
    }

    var issuedSeq: Int64 {
        return data.issuedSeq ?? 0
    }

    var group: SyncGroup? {
        return groupCache
    }

    /// A JOIN / rekey accepted, or a new group: the key goes to the Keychain.
    func setGroup(_ group: SyncGroup?) {
        if group == groupCache {
            return
        }
        if let g = group {
            if SyncGroupAuth.groupId(key: g.groupKey) != g.groupId || g.groupId == SyncConst.zero8 {
                return
            }
            if !Self.keychainWrite(g.groupKey) {
                CrashLog.record(NSError(domain: "SyncIdentity", code: 1), "SyncIdentity.setGroup keychain")
            }
        } else {
            Self.keychainDelete()
        }
        groupCache = group
        foreign.removeAll()
    }

    /// issuedSeq = max(issuedSeq, seq) on disk.
    func ensureIssued(_ seq: Int64) {
        if seq <= (data.issuedSeq ?? 0) {
            return
        }
        data.issuedSeq = seq
        write()
    }

    func markForeign(_ peripheralId: String) {
        foreign.insert(peripheralId)
    }

    func isForeign(_ peripheralId: String) -> Bool {
        return foreign.contains(peripheralId)
    }

    /// Load-time reconcile (§6 rollback rule, Android IdentityReconcile): a new dbId and/or issuedSeq.
    func reconcile(newDbId: Bool, issuedSeq: Int64?) {
        var d: FileJSON = data
        if newDbId {
            d.dbId = SyncHex.encode(Self.randomId())
        }
        if let s = issuedSeq {
            d.issuedSeq = s
        }
        if d != data {
            data = d
            write()
        }
    }

    private func write() {
        do {
            let enc: JSONEncoder = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            let bytes: Data = try enc.encode(data)
            try bytes.write(to: url, options: .atomic)
            var u: URL = url
            var values: URLResourceValues = URLResourceValues()
            values.isExcludedFromBackup = true
            try? u.setResourceValues(values)
        } catch {
            CrashLog.record(error, "SyncIdentity.write")
        }
    }

    // MARK: - Load

    /// Reads the file (a missing or invalid one makes a fresh identity) and the Keychain group
    /// (none: a new group is made and stored).
    static func load(nowMs: Int64) -> SyncIdentityStore {
        let fm: FileManager = FileManager.default
        let dir: URL = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
                                    create: true)) ?? fm.temporaryDirectory
        let url: URL = dir.appendingPathComponent(fileName)
        var parsed: FileJSON? = nil
        if let bytes = try? Data(contentsOf: url), let j = try? JSONDecoder().decode(FileJSON.self, from: bytes),
           isValid(j) {
            parsed = j
        }
        let store: SyncIdentityStore
        if let p = parsed {
            store = SyncIdentityStore(url: url, data: p, wasPresent: true)
        } else {
            let fresh: FileJSON = FileJSON(v: 1, deviceId: SyncHex.encode(randomId()), dbId: SyncHex.encode(randomId()),
                                           issuedSeq: 0, createdMs: nowMs)
            store = SyncIdentityStore(url: url, data: fresh, wasPresent: false)
            store.write()
        }
        if let key = keychainRead(), key.count == 16 {
            let gid: [UInt8] = SyncGroupAuth.groupId(key: key)
            if gid != SyncConst.zero8 {
                store.groupCache = SyncGroup(groupId: gid, groupKey: key)
            }
        }
        if store.groupCache == nil {
            store.setGroup(SyncGroupAuth.newGroup())
        }
        return store
    }

    static func randomId() -> [UInt8] {
        while true {
            let b: [UInt8] = SyncRandom.bytes(8)
            if b != SyncConst.zero8 {
                return b
            }
        }
    }

    private static func id8(_ s: String?) -> Bool {
        guard let s = s, s.utf8.count == 16, let b = SyncHex.decode(s) else {
            return false
        }
        return b != SyncConst.zero8
    }

    private static func isValid(_ j: FileJSON) -> Bool {
        return j.v == 1 && id8(j.deviceId) && id8(j.dbId) && (j.issuedSeq ?? 0) >= 0
    }

    // MARK: - Keychain

    private static func baseQuery() -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
    }

    private static func keychainRead() -> [UInt8]? {
        var q: [String: Any] = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status: OSStatus = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let d = out as? Data else {
            return nil
        }
        return [UInt8](d)
    }

    private static func keychainWrite(_ key: [UInt8]) -> Bool {
        let value: Data = Data(key)
        let update: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status: OSStatus = SecItemUpdate(baseQuery() as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add: [String: Any] = baseQuery()
            add[kSecValueData as String] = value
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    private static func keychainDelete() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
