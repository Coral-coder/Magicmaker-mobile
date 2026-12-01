package com.magicmaker.android.core

/**
 * The packets our own devices put on air in the last minute, so a scan result that is only the
 * echo of one of them is never stored or auto-answered as a heard packet.
 *
 * Entries come from this phone's advertiser (every manufacturer burst) and from `tx_notice`
 * relay commands (the iPhone sending through another relay, e.g. the ESP32). All times are the
 * caller's monotonic milliseconds (SystemClock.elapsedRealtime on the phone): this class has no
 * clock and no Android imports.
 *
 * Bursts of the same packet from the same source that touch or nearly touch ([MERGE_GAP_MS]) are
 * one entry whose end moves forward, so a keep-awake stream or an interleaved send does not fill
 * the ring.
 */
class RecentTx(private val capacity: Int = CAPACITY) {
    /** `remote`: another device sent it (a `tx_notice`), not this phone's advertiser. */
    data class Snapshot(val hex: String, val agoMs: Long, val durationMs: Long, val source: String, val remote: Boolean = false)

    private class Entry(val key: String, val hex: String, val startMs: Long, var endMs: Long, val source: String, val remote: Boolean)

    private val entries = ArrayDeque<Entry>()

    /** `hex` goes on air at `nowMs` for `durationMs`; `remote` when another device is the sender. */
    fun note(hex: String, nowMs: Long, durationMs: Long, source: String, remote: Boolean = false) {
        val key = keyOf(hex)
        if (key.isEmpty()) return
        val end = nowMs + durationMs.coerceIn(0L, MAX_DURATION_MS)
        synchronized(entries) {
            prune(nowMs)
            val open = entries.lastOrNull { it.key == key && it.source == source && it.remote == remote }
            if (open != null && nowMs >= open.startMs && nowMs <= open.endMs + MERGE_GAP_MS) {
                if (end > open.endMs) open.endMs = end
                return
            }
            entries.addLast(Entry(key, displayHex(hex), nowMs, end, source, remote))
            while (entries.size > capacity) entries.removeFirst()
        }
    }

    /** True when `hex` (any repeat-guard marker) was on air around `nowMs`: from 500 ms before a burst starts to 1500 ms after it ends. */
    fun matches(hex: String, nowMs: Long): Boolean = sourceOf(hex, nowMs) != null

    /** The source of the transmission `hex` echoes at `nowMs` (the newest one), or null when it is not ours. */
    fun sourceOf(hex: String, nowMs: Long): String? {
        val key = keyOf(hex)
        if (key.isEmpty()) return null
        synchronized(entries) {
            prune(nowMs)
            return entries.lastOrNull {
                it.key == key && nowMs >= it.startMs - LEAD_MS && nowMs <= it.endMs + TRAIL_MS
            }?.source
        }
    }

    /**
     * The newest transmissions first (at most [SNAPSHOT_MAX]) that ended less than 30 s ago.
     * `agoMs` is the time since the burst started, so it was on air from `agoMs` ago for
     * `durationMs`.
     */
    fun snapshot(nowMs: Long): List<Snapshot> = synchronized(entries) {
        prune(nowMs)
        entries.asReversed()
            .filter { nowMs - it.endMs < SNAPSHOT_AGE_MS }
            .take(SNAPSHOT_MAX)
            .map { Snapshot(it.hex, (nowMs - it.startMs).coerceAtLeast(0L), it.endMs - it.startMs, it.source, it.remote) }
    }

    fun size(): Int = synchronized(entries) { entries.size }

    private fun prune(nowMs: Long) {
        entries.removeAll { nowMs - it.endMs > KEEP_MS }
    }

    companion object {
        const val CAPACITY = 64
        const val LEAD_MS = 500L
        const val TRAIL_MS = 1500L
        const val MERGE_GAP_MS = 1000L
        const val SNAPSHOT_MAX = 12
        const val SNAPSHOT_AGE_MS = 30_000L
        const val KEEP_MS = 60_000L
        const val MAX_DURATION_MS = 600_000L

        /** Upper-case hex digits only, starting with the `8301` company id. */
        fun displayHex(hex: String): String = "8301" + payloadHex(hex)

        /**
         * The packet in the form two sends of the same effect share: hex digits only, upper case,
         * without the leading `8301` (or a whole `len FF 83 01` advertising-structure header), and
         * without the zero-length `E0`/`E1`/`E2`/`E3` records. Those are the repeat-guard markers
         * that RE-FIRE EVERY SEND changes on each send (PacketFilters.rotatingGuard). Records are
         * walked as rotatingGuard walks them (type byte, then a length in the low 5 bits); bytes
         * after a record that runs past the end are kept as they are.
         */
        fun keyOf(hex: String): String {
            val b = HexUtils.hexToBytes(payloadHex(hex))
            val out = StringBuilder(b.size * 2)
            var i = 0
            while (i < b.size) {
                val type = b[i].toInt() and 0xFF
                if (i + 1 >= b.size) {
                    out.append("%02X".format(type))
                    break
                }
                val n = b[i + 1].toInt() and 0x1F
                val end = i + 2 + n
                if (end > b.size) {
                    for (k in i until b.size) out.append("%02X".format(b[k].toInt() and 0xFF))
                    break
                }
                if (!(type in 0xE0..0xE3 && n == 0)) {
                    for (k in i until end) out.append("%02X".format(b[k].toInt() and 0xFF))
                }
                i = end
            }
            return out.toString()
        }

        /** Hex digits after the manufacturer framing, upper case, whole bytes only. */
        private fun payloadHex(hex: String): String {
            var clean = hex.uppercase().filter { it in "0123456789ABCDEF" }
            if (clean.length % 2 == 1) clean = clean.dropLast(1)
            if (clean.length >= 8 && clean.startsWith("FF8301", 2) && clean.substring(0, 2).toInt(16) == clean.length / 2 - 1) {
                return clean.substring(8)
            }
            return if (clean.startsWith("8301")) clean.substring(4) else clean
        }
    }
}
