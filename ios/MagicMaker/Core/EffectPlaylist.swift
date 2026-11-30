import Foundation

/// One step of a show playlist: an effect and how long it has before the next one.
struct PlaylistEntry: Equatable, Codable, Identifiable {
    var id: Int
    var label: String
    /// Canonical hex, upper case.
    var hex: String
    /// Seconds until the next entry; 0 = when the effect has played out.
    var seconds: Int
}

/// The show playlist as a plain list: saved effects played in order, each with its own time.
/// Pure list work, so it is the same on every screen that edits it.
enum EffectPlaylist {
    static let limit: Int = 100
    static let defaultSeconds: Int = 5
    static let maxSeconds: Int = 600
    /// The times offered when setting an entry's time.
    static let secondChoices: [Int] = [2, 3, 5, 8, 10, 15, 20, 30, 45, 60]

    static func clampSeconds(_ seconds: Int) -> Int {
        return min(max(seconds, 0), maxSeconds)
    }

    /// "5 S", or "ENDS" for an entry that waits for its effect.
    static func timeText(_ seconds: Int) -> String {
        return seconds <= 0 ? "ENDS" : "\(seconds) S"
    }

    /// `list` with a new entry at the end (the same effect may be in it more than once). The
    /// list is returned unchanged when it is full or the hex is empty.
    static func adding(_ list: [PlaylistEntry], label: String, hex: String, seconds: Int) -> [PlaylistEntry] {
        let canonical: String = HexUtils.canonicalHex(hex).uppercased()
        if canonical.isEmpty || list.count >= limit { return list }
        var nextId: Int = 1
        for entry in list where entry.id >= nextId { nextId = entry.id + 1 }
        var out: [PlaylistEntry] = list
        out.append(PlaylistEntry(id: nextId, label: label, hex: canonical, seconds: clampSeconds(seconds)))
        return out
    }

    static func removing(_ list: [PlaylistEntry], id: Int) -> [PlaylistEntry] {
        return list.filter { (entry: PlaylistEntry) -> Bool in entry.id != id }
    }

    /// The entry `id` moved `by` places (negative = towards the start); ends stay ends.
    static func moving(_ list: [PlaylistEntry], id: Int, by: Int) -> [PlaylistEntry] {
        guard let from = list.firstIndex(where: { (entry: PlaylistEntry) -> Bool in entry.id == id }) else { return list }
        let to: Int = min(max(from + by, 0), list.count - 1)
        if to == from { return list }
        var out: [PlaylistEntry] = list
        let entry: PlaylistEntry = out.remove(at: from)
        out.insert(entry, at: to)
        return out
    }

    static func settingSeconds(_ list: [PlaylistEntry], id: Int, seconds: Int) -> [PlaylistEntry] {
        var out: [PlaylistEntry] = list
        for index in out.indices where out[index].id == id {
            out[index].seconds = clampSeconds(seconds)
        }
        return out
    }

    /// The position to play after `index`: the next one, the first again when looping, nil at
    /// the end otherwise (or when the list is empty).
    static func next(after index: Int, count: Int, loop: Bool) -> Int? {
        if count <= 0 { return nil }
        let following: Int = index + 1
        if following < count { return max(0, following) }
        return loop ? 0 : nil
    }

    static func encode(_ list: [PlaylistEntry]) -> Data? {
        return try? JSONEncoder().encode(Array(list.prefix(limit)))
    }

    static func decode(_ data: Data?) -> [PlaylistEntry] {
        guard let data, let list = try? JSONDecoder().decode([PlaylistEntry].self, from: data) else { return [] }
        return Array(list.prefix(limit))
    }
}
