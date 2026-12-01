package com.magicmaker.android.core

// The pure parts of the TX tab's favourites and folders (iOS: MagicStore's "Favourites, folders
// and the show playlist" section). MagicStore keeps them in the preferences under the same keys
// as the iPhone app — favourites as canonical hexes, folders as "HEX|folder name" — and uses
// these functions for everything that is not storage.

object TxLibrary {
    /** Preference keys (string sets in SharedPreferences "magicmaker"; string arrays on iOS). */
    const val favouritesKey: String = "tx_favourite_hexes"
    const val foldersKey: String = "tx_packet_folders"
    /** The show playlist as one JSON string (EffectPlaylist.encode). */
    const val playlistKey: String = "tx_show_playlist_json"
    /** After the playlist's last entry: start over (true, the default) or stop. */
    const val playlistLoopKey: String = "tx_playlist_loop"
    /** The longest folder name kept (characters). */
    const val maxFolderName: Int = 24

    /** The key a packet is kept under: its canonical hex, upper case ("" for no packet). */
    fun canonical(hex: String): String = HexUtils.canonicalHex(hex)

    /** A folder name as it is kept: one line, trimmed, at most `maxFolderName` characters. */
    fun folderName(raw: String): String {
        // "|" parts the hex from the name where the folders are kept; runs of spaces become one.
        val words = raw.replace("|", " ").split(Regex("\\s+")).filter { it.isNotEmpty() }
        val line = words.joinToString(" ")
        val cut = if (line.codePointCount(0, line.length) <= maxFolderName) line
        else line.substring(0, line.offsetByCodePoints(0, maxFolderName))
        return cut.trim()
    }

    /** The stored favourites as a set of canonical hexes (blank entries dropped). */
    fun favourites(stored: Collection<String>): Set<String> {
        val out = LinkedHashSet<String>()
        for (hex in stored) {
            val key = canonical(hex)
            if (key.isNotEmpty()) out.add(key)
        }
        return out
    }

    /**
     * `current` with `hex` starred (`on`) or not; null when nothing changes (already so, or no
     * packet).
     */
    fun settingFavourite(current: Set<String>, hex: String, on: Boolean): Set<String>? {
        val key = canonical(hex)
        if (key.isEmpty()) return null
        if (on == current.contains(key)) return null
        return if (on) current + key else current - key
    }

    /** The stored "HEX|folder name" lines as canonical hex -> folder name (bad lines dropped). */
    fun folders(lines: Collection<String>): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        // Sorted, so the result does not depend on the order a string set happens to give.
        for (line in lines.sorted()) {
            val bar = line.indexOf('|')
            if (bar < 0) continue
            val key = canonical(line.substring(0, bar))
            val name = folderName(line.substring(bar + 1))
            if (key.isEmpty() || name.isEmpty()) continue
            out[key] = name
        }
        return out
    }

    /** The lines to store for `folders`, sorted. */
    fun folderLines(folders: Map<String, String>): List<String> =
        folders.map { (hex, name) -> "$hex|$name" }.sorted()

    /** The folders in use, by name, sorted without regard to case (a folder exists while a packet is in it). */
    fun folderNames(folders: Map<String, String>): List<String> =
        folders.values.distinct().sortedWith { a, b ->
            val c = a.compareTo(b, ignoreCase = true)
            if (c != 0) c else a.compareTo(b)
        }

    /**
     * `current` with the packet put in `folder` (a name that only differs in case from an
     * existing folder means that folder), or taken out of its folder when `folder` is null or
     * blank. null when nothing changes.
     */
    fun settingFolder(current: Map<String, String>, hex: String, folder: String?): Map<String, String>? {
        val key = canonical(hex)
        if (key.isEmpty()) return null
        var name = folderName(folder ?: "")
        current.values.firstOrNull { it.equals(name, ignoreCase = true) }?.let { name = it }
        val next = LinkedHashMap(current)
        if (name.isEmpty()) {
            if (next.remove(key) == null) return null
        } else {
            if (next[key] == name) return null
            next[key] = name
        }
        return next
    }

    /**
     * Every packet of folder `from` moved to folder `to` (Android only: iOS has no rename; a
     * folder is renamed by moving its packets). `to` blank empties the folder, i.e. deletes it.
     * null when nothing changes.
     */
    fun renamingFolder(current: Map<String, String>, from: String, to: String?): Map<String, String>? {
        val old = folderName(from)
        var name = folderName(to ?: "")
        current.values.firstOrNull { it.equals(name, ignoreCase = true) && !it.equals(old, ignoreCase = true) }
            ?.let { name = it }
        var changed = false
        val next = LinkedHashMap<String, String>()
        for ((hex, folder) in current) {
            if (folder.equals(old, ignoreCase = true)) {
                if (name.isEmpty()) { changed = true; continue }
                if (folder != name) changed = true
                next[hex] = name
            } else {
                next[hex] = folder
            }
        }
        return if (changed) next else null
    }

    /** Why an effect cannot go on the playlist, or null when it can (iOS MagicStore.addToPlaylist's checks). */
    fun playlistRefusal(list: List<PlaylistEntry>, hex: String): String? {
        val canonical = HexUtils.canonicalHex(hex)
        if (canonical.isEmpty()) return "Nothing to add"
        HexUtils.legacyAdvertiseRejectReason(canonical)?.let { return it }
        if (list.size >= EffectPlaylist.limit) return "Playlist is full (${EffectPlaylist.limit})"
        return null
    }
}
