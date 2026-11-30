import Foundation

/// "My Android phone": the one Android relay the iPhone may link to, picked by the phone's own
/// Bluetooth name (the Android app sends that name in its scan response and never changes it).
/// With no name picked, any Android relay is linked, as before. The ESP32 is not affected.
enum MyAndroidPhone {
    private static let nameKey: String = "relay_my_android_name"
    private static let knownKey: String = "relay_android_known_names"
    /// Most names kept per list.
    private static let limit: Int = 24

    /// Trimmed, case-folded form two names are compared in.
    static func fold(_ name: String?) -> String {
        (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The picked name, or "" for any phone.
    static var name: String {
        get { (UserDefaults.standard.string(forKey: nameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: nameKey) }
    }

    /// Peripheral id → the name that phone was last seen with (kept, so a phone found again
    /// without its scan response is still recognised).
    static var known: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: knownKey) as? [String: String]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: knownKey) }
    }

    /// Android relays seen while the app has been open, by name, newest first.
    private(set) static var seenNames: [String] = []

    /// A relay advert or link from the peripheral `id`, with whatever name is known for it.
    static func noteSeen(id: String, name: String?) {
        let shown: String = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shown.isEmpty else { return }
        var all: [String: String] = known
        if all[id] != shown {
            if all.count >= limit, all[id] == nil, let drop = all.keys.sorted().first {
                all[drop] = nil
            }
            all[id] = shown
            known = all
        }
        if seenNames.first.map({ fold($0) }) == fold(shown) { return }
        seenNames.removeAll(where: { fold($0) == fold(shown) })
        seenNames.insert(shown, at: 0)
        if seenNames.count > limit { seenNames.removeLast() }
    }

    /// The names to offer in the picker: phones seen now first, then ones remembered from before.
    static func choices() -> [String] {
        var out: [String] = seenNames
        for remembered in known.values.sorted() where !out.contains(where: { fold($0) == fold(remembered) }) {
            out.append(remembered)
        }
        let picked: String = name
        if !picked.isEmpty, !out.contains(where: { fold($0) == fold(picked) }) {
            out.append(picked)
        }
        return out
    }

    /// May the iPhone link to this Android relay? Any phone when nothing is picked; else only one
    /// whose advertised, GAP or remembered name is the picked name. A phone with no name known
    /// at all is not linked while a name is picked.
    static func allows(picked: String, names: [String?]) -> Bool {
        let want: String = fold(picked)
        if want.isEmpty { return true }
        return names.contains(where: { fold($0) == want })
    }

    static func allows(id: String, advertised: String?, peripheral: String?) -> Bool {
        allows(picked: name, names: [advertised, peripheral, known[id]])
    }
}
