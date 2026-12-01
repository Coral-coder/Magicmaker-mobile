package com.magicmaker.android.core

// Mirror of iOS EffectPlaylist.swift.

/** One step of a show playlist: an effect and how long it has before the next one. */
data class PlaylistEntry(
    val id: Int,
    val label: String,
    /** Canonical hex, upper case. */
    val hex: String,
    /** Seconds until the next entry; 0 = when the effect has played out. */
    val seconds: Int,
)

/**
 * The show playlist as a plain list: saved effects played in order, each with its own time.
 * Pure list work, so it is the same on every screen that edits it. MagicStore keeps the list
 * ("tx_show_playlist_json", the same JSON the iPhone app stores).
 */
object EffectPlaylist {
    const val limit: Int = 100
    const val defaultSeconds: Int = 5
    const val maxSeconds: Int = 600
    /** The times offered when setting an entry's time. */
    val secondChoices: List<Int> = listOf(2, 3, 5, 8, 10, 15, 20, 30, 45, 60)

    fun clampSeconds(seconds: Int): Int = minOf(maxOf(seconds, 0), maxSeconds)

    /** "5 S", or "ENDS" for an entry that waits for its effect. */
    fun timeText(seconds: Int): String = if (seconds <= 0) "ENDS" else "$seconds S"

    /**
     * `list` with a new entry at the end (the same effect may be in it more than once). The
     * list is returned unchanged when it is full or the hex is empty.
     */
    fun adding(list: List<PlaylistEntry>, label: String, hex: String, seconds: Int): List<PlaylistEntry> {
        val canonical = HexUtils.canonicalHex(hex).uppercase()
        if (canonical.isEmpty() || list.size >= limit) return list
        var nextId = 1
        for (entry in list) if (entry.id >= nextId) nextId = entry.id + 1
        return list + PlaylistEntry(nextId, label, canonical, clampSeconds(seconds))
    }

    fun removing(list: List<PlaylistEntry>, id: Int): List<PlaylistEntry> = list.filter { it.id != id }

    /** The entry `id` moved `by` places (negative = towards the start); ends stay ends. */
    fun moving(list: List<PlaylistEntry>, id: Int, by: Int): List<PlaylistEntry> {
        val from = list.indexOfFirst { it.id == id }
        if (from < 0) return list
        val to = minOf(maxOf(from + by, 0), list.size - 1)
        if (to == from) return list
        val out = list.toMutableList()
        val entry = out.removeAt(from)
        out.add(to, entry)
        return out
    }

    fun settingSeconds(list: List<PlaylistEntry>, id: Int, seconds: Int): List<PlaylistEntry> =
        list.map { if (it.id == id) it.copy(seconds = clampSeconds(seconds)) else it }

    /**
     * The position to play after `index`: the next one, the first again when looping, null at
     * the end otherwise (or when the list is empty).
     */
    fun next(after: Int, count: Int, loop: Boolean): Int? {
        if (count <= 0) return null
        val following = after + 1
        if (following < count) return maxOf(0, following)
        return if (loop) 0 else null
    }

    private fun quote(text: String): String {
        val sb = StringBuilder("\"")
        for (ch in text) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (ch < ' ') sb.append("\\u%04x".format(ch.code)) else sb.append(ch)
            }
        }
        return sb.append('"').toString()
    }

    /** The list (at most `limit` entries) as JSON text: an array of {id, label, hex, seconds}. */
    fun encode(list: List<PlaylistEntry>): String =
        list.take(limit).joinToString(",", "[", "]") {
            "{\"id\":${it.id},\"label\":${quote(it.label)},\"hex\":${quote(it.hex)},\"seconds\":${it.seconds}}"
        }

    /**
     * The list in [encode] text (or the iPhone app's JSON); empty for null, for text that is not
     * such an array, or when any entry lacks a field (as the iOS decoder refuses the whole list).
     */
    fun decode(text: String?): List<PlaylistEntry> {
        if (text.isNullOrBlank()) return emptyList()
        val parsed = MiniJson.parse(text) as? List<*> ?: return emptyList()
        val out = ArrayList<PlaylistEntry>()
        for (item in parsed) {
            val o = item as? Map<*, *> ?: return emptyList()
            val id = (o["id"] as? Number)?.toInt() ?: return emptyList()
            val label = o["label"] as? String ?: return emptyList()
            val hex = o["hex"] as? String ?: return emptyList()
            val seconds = (o["seconds"] as? Number)?.toInt() ?: return emptyList()
            out.add(PlaylistEntry(id, label, hex, seconds))
        }
        return out.take(limit)
    }
}

/**
 * A small JSON reader for core (core does not use org.json, which is only a stub in JVM unit
 * tests): objects become Map<String, Any?>, arrays List<Any?>, numbers Double or Long, plus
 * String, Boolean and null. [parse] gives [invalid] for text that is not JSON.
 */
object MiniJson {
    /** What [parse] returns for text that is not JSON (null is a valid JSON value). */
    val invalid: Any = Any()

    fun parse(text: String): Any? {
        val p = Parser(text)
        return try {
            p.skip()
            val v = p.value()
            p.skip()
            if (p.i != text.length) invalid else v
        } catch (e: Exception) {
            invalid
        }
    }

    private class Parser(val s: String) {
        var i = 0

        fun skip() { while (i < s.length && s[i].isWhitespace()) i++ }

        fun value(): Any? {
            skip()
            if (i >= s.length) throw IllegalArgumentException("end")
            return when (val ch = s[i]) {
                '{' -> obj()
                '[' -> arr()
                '"' -> str()
                't' -> word("true", true)
                'f' -> word("false", false)
                'n' -> word("null", null)
                else -> if (ch == '-' || ch.isDigit()) num() else throw IllegalArgumentException("char")
            }
        }

        private fun word(w: String, v: Any?): Any? {
            if (!s.startsWith(w, i)) throw IllegalArgumentException(w)
            i += w.length
            return v
        }

        private fun num(): Any {
            val start = i
            if (s[i] == '-') i++
            while (i < s.length && (s[i].isDigit() || s[i] in ".eE+-")) i++
            val t = s.substring(start, i)
            return t.toLongOrNull() ?: t.toDouble()
        }

        private fun str(): String {
            i++
            val sb = StringBuilder()
            while (true) {
                if (i >= s.length) throw IllegalArgumentException("string")
                val ch = s[i++]
                if (ch == '"') return sb.toString()
                if (ch != '\\') { sb.append(ch); continue }
                if (i >= s.length) throw IllegalArgumentException("escape")
                when (val e = s[i++]) {
                    'n' -> sb.append('\n')
                    'r' -> sb.append('\r')
                    't' -> sb.append('\t')
                    'b' -> sb.append('\b')
                    'f' -> sb.append('\u000C')
                    'u' -> { sb.append(s.substring(i, i + 4).toInt(16).toChar()); i += 4 }
                    else -> sb.append(e)
                }
            }
        }

        private fun arr(): List<Any?> {
            i++
            val out = ArrayList<Any?>()
            skip()
            if (i < s.length && s[i] == ']') { i++; return out }
            while (true) {
                out.add(value())
                skip()
                if (i >= s.length) throw IllegalArgumentException("array")
                if (s[i] == ',') { i++; continue }
                if (s[i] == ']') { i++; return out }
                throw IllegalArgumentException("array")
            }
        }

        private fun obj(): Map<String, Any?> {
            i++
            val out = LinkedHashMap<String, Any?>()
            skip()
            if (i < s.length && s[i] == '}') { i++; return out }
            while (true) {
                skip()
                if (i >= s.length || s[i] != '"') throw IllegalArgumentException("key")
                val k = str()
                skip()
                if (i >= s.length || s[i] != ':') throw IllegalArgumentException("colon")
                i++
                out[k] = value()
                skip()
                if (i >= s.length) throw IllegalArgumentException("object")
                if (s[i] == ',') { i++; continue }
                if (s[i] == '}') { i++; return out }
                throw IllegalArgumentException("object")
            }
        }
    }
}
