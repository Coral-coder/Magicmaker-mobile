import Foundation

/// Our own transmissions, so the scan pipeline never stores or answers a packet we put on air.
///
/// The iPhone sends through relays that are separate radios (an ESP32 board, an Android phone),
/// so its own scan hears every one of them. Each send is noted here with the time it is on air;
/// a heard packet that matches a noted one inside that window is ours and is dropped.
///
/// Packets are compared by `key`: the payload without its `8301` header and without the
/// zero-length repeat-guard records (E0 00 … E3 00) that RE-FIRE EVERY SEND rotates (the Android
/// relay uses the same form). On top of that, here only, a widened `CC 04 … 80` record is read as
/// the `CC 03` it came from, so a relay that widens a packet itself still matches.
///
/// Times are milliseconds on a monotonic clock (`RecentTx.nowMs()`), never the wall clock.
final class RecentTx {
    static let shared: RecentTx = RecentTx()

    /// Most transmissions remembered.
    static let capacity: Int = 64
    /// A packet heard this long before the noted start still matches (the relay's clock and the
    /// link's latency are not exact).
    static let leadMs: Int64 = 500
    /// A packet heard this long after the noted end still matches (a burst that ran long, a
    /// scan result delivered late).
    static let tailMs: Int64 = 1_500
    /// Two reports of the same remote transmission start within this of each other.
    static let remoteDedupeMs: Int64 = 1_500

    struct Entry: Equatable {
        var key: String
        var startMs: Int64
        var endMs: Int64
        var source: String
    }

    private var entries: [Entry] = []
    /// source → keys a relay sends by itself for as long as they are listed (chip-run loops,
    /// keep-awake).
    private var standing: [String: [String]] = [:]
    private let lock: NSLock = NSLock()

    init() {}

    /// Milliseconds on the monotonic clock every call site uses.
    static func nowMs() -> Int64 {
        return Int64(ProcessInfo.processInfo.systemUptime * 1000.0)
    }

    // MARK: - Key

    /// The form two packets are compared in, as the Android relay builds it too: hex digits only,
    /// upper case, an odd trailing digit dropped; a leading `8301` (or a whole `<len>FF8301`
    /// advertising header whose length byte fits) removed; then the records walked as
    /// PacketFilters.rotatingGuard walks them, every zero-length E0…E3 record dropped and a
    /// record that runs past the end kept as it is. `8301E100E9050102030405` → `E9050102030405`.
    /// "" for an empty packet (never matches).
    static func key(_ hex: String) -> String {
        let b: [UInt8] = HexUtils.hexToBytes(hex)
        if b.isEmpty { return "" }
        var i: Int = 0
        if b.count >= 2 && b[0] == 0x83 && b[1] == 0x01 {
            i = 2
        } else if b.count >= 4 && b[1] == 0xFF && b[2] == 0x83 && b[3] == 0x01 && Int(b[0]) == b.count - 1 {
            i = 4
        }
        var out: [UInt8] = []
        while i < b.count {
            // A cut-off record: kept as it is.
            guard i + 1 < b.count else {
                out.append(contentsOf: b[i...])
                break
            }
            // The record parser of PacketFilters.rotatingGuard: the length is the low 5 bits.
            let n: Int = Int(b[i + 1] & 0x1F)
            let end: Int = i + 2 + n
            guard end <= b.count else {
                out.append(contentsOf: b[i...])
                break
            }
            let type: UInt8 = b[i]
            if type >= 0xE0 && type <= 0xE3 && n == 0 {
                // The repeat-guard marker: differs from send to send, never part of the identity.
            } else if type == 0xCC && b[i + 1] == 0x04 && b[end - 1] == 0x80 {
                // PacketFilters.widenCC03 made this from a CC 03 record.
                out.append(0xCC)
                out.append(0x03)
                out.append(contentsOf: b[(i + 2)..<(end - 1)])
            } else {
                out.append(contentsOf: b[i..<end])
            }
            i = end
        }
        return HexUtils.bytesToHex(out)
    }

    /// The wake ping a relay sends ahead of a band command, as a key.
    static let wakeKey: String = RecentTx.key(PacketBuilder.wakeupPing)

    /// Whether a relay sends its wake ping ahead of this packet (a band command: not a wand
    /// colour, not the ping itself).
    static func takesWakeLead(_ hex: String) -> Bool {
        let canonical: String = HexUtils.canonicalHex(hex)
        if canonical.isEmpty { return false }
        if HexUtils.isStarlightPacket(canonical) { return false }
        if RecentTx.key(canonical) == RecentTx.wakeKey { return false }
        return true
    }

    // MARK: - Noting

    /// A transmission that starts now and is on air for `durationMs`.
    func note(hex: String, nowMs: Int64, durationMs: Int, source: String) {
        let key: String = RecentTx.key(hex)
        if key.isEmpty { return }
        let length: Int64 = Int64(max(durationMs, 0))
        lock.lock()
        append(Entry(key: key, startMs: nowMs, endMs: nowMs + length, source: source))
        lock.unlock()
    }

    /// One send handed to a relay now: the packet for `durationMs` and, ahead of a band command,
    /// the relay's wake ping for up to `wakeLeadMs`. The packet's window covers both.
    func noteSend(hex: String, nowMs: Int64, durationMs: Int, wakeLeadMs: Int, source: String) {
        let lead: Int = RecentTx.takesWakeLead(hex) ? max(wakeLeadMs, 0) : 0
        note(hex: hex, nowMs: nowMs, durationMs: max(durationMs, 0) + lead, source: source)
        if lead > 0 {
            // Band commands interleave wake and command for the whole burst.
            note(hex: PacketBuilder.wakeupPing, nowMs: nowMs, durationMs: max(durationMs, 0) + lead, source: source)
        }
    }

    /// A transmission another device reports: it started `agoMs` before `nowMs` (our clock at the
    /// moment the report arrived) and ran for `durationMs`. A report of one already noted (same
    /// packet and source, about the same start) only extends it.
    func noteRemote(hex: String, agoMs: Int64, durationMs: Int, nowMs: Int64, source: String) {
        let key: String = RecentTx.key(hex)
        if key.isEmpty { return }
        let start: Int64 = nowMs - max(agoMs, 0)
        let end: Int64 = start + Int64(max(durationMs, 0))
        lock.lock()
        defer { lock.unlock() }
        for index in entries.indices {
            let known: Entry = entries[index]
            if known.key == key && known.source == source && abs(known.startMs - start) <= RecentTx.remoteDedupeMs {
                if end > known.endMs { entries[index].endMs = end }
                if start < known.startMs { entries[index].startMs = start }
                return
            }
        }
        append(Entry(key: key, startMs: start, endMs: end, source: source))
    }

    /// The `recentTx` list of an Android status: [{"hex","agoMs","durationMs","source"}]. Entries
    /// that are not objects, or have no hex, are skipped. Returns how many were taken.
    @discardableResult
    func noteRemoteList(_ list: Any?, nowMs: Int64, source: String) -> Int {
        guard let items = list as? [Any] else { return 0 }
        var taken: Int = 0
        for item in items {
            guard let object = item as? [String: Any] else { continue }
            guard let hex = object["hex"] as? String, !hex.isEmpty else { continue }
            let ago: Int64 = RecentTx.int64(object["agoMs"]) ?? 0
            let duration: Int64 = RecentTx.int64(object["durationMs"]) ?? 0
            let named: String = (object["source"] as? String) ?? ""
            let from: String = named.isEmpty ? source : source + ":" + named
            let clamped: Int = Int(min(max(duration, 0), 600_000))
            noteRemote(hex: hex, agoMs: ago, durationMs: clamped, nowMs: nowMs, source: from)
            taken += 1
        }
        return taken
    }

    /// A JSON number as Int64 (JSONSerialization gives Int, Int64, Double or NSNumber).
    static func int64(_ value: Any?) -> Int64? {
        if let v = value as? Int64 { return v }
        if let v = value as? Int { return Int64(v) }
        if let v = value as? Double {
            if v.isNaN || v.isInfinite { return nil }
            if v > 9.0e15 || v < -9.0e15 { return nil }
            return Int64(v)
        }
        if let v = value as? NSNumber { return v.int64Value }
        return nil
    }

    /// The packets `source` sends by itself right now (a loop or keep-awake stream a relay runs):
    /// they match for as long as they stay listed. One that is no longer listed keeps matching
    /// for `graceMs` more (its last burst may still be on air).
    func setStanding(source: String, hexes: [String], nowMs: Int64, graceMs: Int = 4_000) {
        var keys: [String] = []
        for hex in hexes {
            let key: String = RecentTx.key(hex)
            if !key.isEmpty && !keys.contains(key) { keys.append(key) }
        }
        lock.lock()
        defer { lock.unlock() }
        let before: [String] = standing[source] ?? []
        if before == keys { return }
        for gone in before where !keys.contains(gone) {
            append(Entry(key: gone, startMs: nowMs, endMs: nowMs + Int64(max(graceMs, 0)), source: source))
        }
        if keys.isEmpty {
            standing[source] = nil
        } else {
            standing[source] = keys
        }
    }

    /// The keys `source` has standing now.
    func standingKeys(source: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return standing[source] ?? []
    }

    // MARK: - Matching

    /// True when a packet heard at `nowMs` is one of our own transmissions.
    func matches(hex: String, nowMs: Int64) -> Bool {
        let key: String = RecentTx.key(hex)
        if key.isEmpty { return false }
        lock.lock()
        defer { lock.unlock() }
        for (_, keys) in standing {
            if keys.contains(key) { return true }
        }
        for entry in entries {
            if entry.key != key { continue }
            if nowMs >= entry.startMs - RecentTx.leadMs && nowMs <= entry.endMs + RecentTx.tailMs {
                return true
            }
        }
        return false
    }

    /// Every remembered transmission, oldest first.
    var snapshot: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        standing.removeAll()
        lock.unlock()
    }

    /// Call with the lock held.
    private func append(_ entry: Entry) {
        entries.append(entry)
        if entries.count > RecentTx.capacity {
            entries.removeFirst(entries.count - RecentTx.capacity)
        }
    }
}
