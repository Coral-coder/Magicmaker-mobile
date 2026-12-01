package com.magicmaker.android.core

// Text helpers of the TX quick controls: the one-line ON AIR bar shown above the tab bar while
// something is being sent, and the library search. Mirror of iOS TxQuick.swift (its selfCheck is
// TxQuickTest on Android).

object TxQuick {
    /** How long (seconds) the bar keeps showing a single send after it was asked for. */
    const val lastSendSeconds: Double = 6.0

    /** What the transmitter is doing, as the ON AIR bar needs it. */
    data class OnAirState(
        /** The last single send is the packet on air right now. */
        val transmitting: Boolean = false,
        /** The last send did not go out (no relay, or the relay refused it). */
        val sendFailed: Boolean = false,
        val loopOn: Boolean = false,
        val loopLabel: String = "",
        val loopIntervalMs: Int = 0,
        val loopWhenEffectEnds: Boolean = false,
        val wandLoopOn: Boolean = false,
        val wandLoopLabel: String = "",
        val wandLoopIntervalMs: Int = 0,
        val showOn: Boolean = false,
        val showLabel: String = "",
        val playlistOn: Boolean = false,
        val playlistIndex: Int = -1,
        val playlistCount: Int = 0,
        val playlistLabel: String = "",
        val replayOn: Boolean = false,
        val replayProgress: Int = 0,
        val replayTotal: Int = 0,
        val lastLabel: String = "",
        /** Seconds since the last single send was asked for; negative = never. */
        val lastAge: Double = -1.0,
    )

    /** One decimal, as the loop interval reads elsewhere ("3.0"). */
    fun secondsText(ms: Int): String {
        val tenths = (maxOf(0, ms) + 50) / 100
        return "${tenths / 10}.${tenths % 10}"
    }

    private fun named(label: String): String {
        val trimmed = label.trim()
        if (trimmed.isEmpty() || trimmed.lowercase() == "none") return ""
        return trimmed.uppercase()
    }

    /**
     * The bar's line in parts, so a long label can be shortened and the rest kept:
     * "ON AIR: BLUE WAVE · LOOP 3.0 S" is lead "ON AIR", label "BLUE WAVE", tail "LOOP 3.0 S".
     */
    data class OnAirLine(val lead: String, val label: String, val tail: String) {
        val text: String
            get() {
                var rest = label
                if (tail.isNotEmpty()) rest = if (rest.isEmpty()) tail else "$rest · $tail"
                return if (rest.isEmpty()) lead else "$lead: $rest"
            }

        /**
         * The line in at most `maxChars` characters: the label is cut (with …) before anything
         * else is.
         */
        fun fitted(maxChars: Int): String {
            val full = text
            if (maxChars <= 0) return ""
            if (full.length <= maxChars) return full
            val fixed = lead.length + 2 + (if (tail.isEmpty()) 0 else 3 + tail.length)
            val room = maxChars - fixed
            if (label.isNotEmpty() && room >= 3) {
                val cut = label.take(room - 1) + "…"
                return lead + ": " + (if (tail.isEmpty()) cut else "$cut · $tail")
            }
            if (maxChars == 1) return "…"
            return full.take(maxChars - 1) + "…"
        }
    }

    private fun line(label: String, tail: String): OnAirLine = OnAirLine("ON AIR", named(label), tail)

    /** Whether something keeps sending by itself (STOP has something to stop). */
    fun running(s: OnAirState): Boolean = s.loopOn || s.wandLoopOn || s.showOn || s.playlistOn || s.replayOn

    /** The bar's line as text, or null when nothing is on air. */
    fun onAirText(s: OnAirState): String? = onAirLine(s)?.text

    /**
     * The bar's line, or null when nothing is on air: a running loop, show, playlist or replay,
     * else the single send going out or asked for in the last few seconds.
     */
    fun onAirLine(s: OnAirState): OnAirLine? {
        if (s.playlistOn) {
            var tail = "PLAYLIST"
            if (s.playlistCount > 0 && s.playlistIndex >= 0) {
                tail = "PLAYLIST ${minOf(s.playlistIndex + 1, s.playlistCount)}/${s.playlistCount}"
            }
            return line(s.playlistLabel, tail)
        }
        if (s.showOn) return line(s.showLabel, "SHOW")
        if (s.loopOn) {
            val tail = if (s.loopWhenEffectEnds) "LOOP" else "LOOP " + secondsText(s.loopIntervalMs) + " S"
            return line(s.loopLabel, tail)
        }
        if (s.wandLoopOn) return line(s.wandLoopLabel, "WAND LOOP " + secondsText(s.wandLoopIntervalMs) + " S")
        if (s.replayOn) {
            if (s.replayTotal > 0) {
                return line("", "REPLAY ${minOf(maxOf(0, s.replayProgress), s.replayTotal)}/${s.replayTotal}")
            }
            return line("", "REPLAY")
        }
        val recent = s.lastAge >= 0 && s.lastAge < lastSendSeconds
        if (s.transmitting || recent) {
            val name = named(s.lastLabel)
            if (name.isEmpty()) return if (s.transmitting) line("", "SENDING") else null
            if (s.sendFailed) return OnAirLine("NOT SENT", name, "")
            return OnAirLine(if (s.transmitting) "ON AIR" else "SENT", name, "")
        }
        return null
    }

    // MARK: - Library search

    /** The query as it is matched: trimmed, lower case. */
    fun normalized(query: String): String = query.trim().lowercase()

    private fun isHexDigit(ch: Char): Boolean = (ch in '0'..'9') || (ch in 'a'..'f') || (ch in 'A'..'F')

    /**
     * Whether a library row matches: every word of the query is in its label, or the query
     * (spaces left out) is part of its hex.
     */
    fun matches(label: String, hex: String, query: String): Boolean {
        val q = normalized(query)
        if (q.isEmpty()) return true
        val name = label.lowercase()
        var all = true
        var any = false
        for (word in q.split(" ")) {
            if (word.isEmpty()) continue
            any = true
            if (!name.contains(word)) {
                all = false
                break
            }
        }
        if (any && all) return true
        val digits = q.filter { it != ' ' }
        if (digits.length >= 2 && digits.all { isHexDigit(it) }) return hex.lowercase().contains(digits)
        return false
    }

    /** "12 FOUND" / "1 FOUND" / "NONE FOUND". */
    fun foundText(count: Int): String = if (count <= 0) "NONE FOUND" else "$count FOUND"
}
