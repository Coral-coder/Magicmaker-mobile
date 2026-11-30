package com.magicmaker.android.core

/**
 * Rewrites applied to a packet right before it is advertised (mirrors iOS PacketFilters.swift).
 *
 * Both deal with a CC record's signal-strength gate: on the band the 4th value byte of a CC record
 * sets the minimum signal strength for the effects that follow. A CC03 has only 3 value bytes, so
 * the band reads whatever byte comes next (E1 -> ~-31 dBm, E9 -> ~-23 dBm), limiting the effect to a
 * few centimetres.
 *
 * WAKE ALL BANDS (default on): widen every CC03 to CC04 with a 4th byte 0x80, which the band clamps
 * to -90 dBm, its most permissive — so every band in range reacts, not only one held against the
 * phone (checked on the band firmware).
 *
 * STRIP CC03 (off by default): instead, drop CC03 records entirely; the effect then plays at the
 * band's default -90 dBm range. A packet with nothing but CC03 records and empty markers is sent
 * unchanged.
 */
object PacketFilters {
    fun stripCC03(canonical: String): String {
        val b = HexUtils.hexToBytes(canonical)
        if (b.size < 4 || (b[0].toInt() and 0xFF) != 0x83 || (b[1].toInt() and 0xFF) != 0x01) return canonical
        val out = ArrayList<Byte>(b.size)
        out.add(b[0]); out.add(b[1])
        var kept = 0
        var removed = 0
        var i = 2
        while (i < b.size) {
            if (i + 1 >= b.size) { for (k in i until b.size) out.add(b[k]); break }
            val len = b[i + 1].toInt() and 0xFF
            val end = i + 2 + len
            if (end > b.size) { for (k in i until b.size) out.add(b[k]); break }
            if ((b[i].toInt() and 0xFF) == 0xCC && len == 3) {
                removed++
            } else {
                for (k in i until end) out.add(b[k])
                if (len > 0) kept++
            }
            i = end
        }
        if (removed == 0 || kept == 0) return canonical
        return HexUtils.bytesToHex(out.toByteArray()).uppercase()
    }

    /**
     * Every CC03 record widened to CC04 with a 4th byte 0x80, so the effects it gates play on every
     * band in range (-90 dBm). Unchanged if the widened packet would no longer fit a legacy
     * advertisement, or if it is not a well-formed 8301 record chain.
     */
    fun widenCC03(canonical: String): String {
        val b = HexUtils.hexToBytes(canonical)
        if (b.size < 4 || (b[0].toInt() and 0xFF) != 0x83 || (b[1].toInt() and 0xFF) != 0x01) return canonical
        val out = ArrayList<Byte>(b.size + 4)
        out.add(b[0]); out.add(b[1])
        var changed = false
        var i = 2
        while (i < b.size) {
            if (i + 1 >= b.size) { for (k in i until b.size) out.add(b[k]); break }
            val len = b[i + 1].toInt() and 0xFF
            val end = i + 2 + len
            if (end > b.size) { for (k in i until b.size) out.add(b[k]); break }
            if ((b[i].toInt() and 0xFF) == 0xCC && len == 3) {
                out.add(0xCC.toByte()); out.add(4)
                for (k in i + 2 until end) out.add(b[k])
                out.add(0x80.toByte())
                changed = true
            } else {
                for (k in i until end) out.add(b[k])
            }
            i = end
        }
        if (!changed) return canonical
        val wide = HexUtils.bytesToHex(out.toByteArray()).uppercase()
        return if (HexUtils.legacyAdvertiseRejectReason(wide) == null) wide else canonical
    }

    private val sendCount = java.util.concurrent.atomic.AtomicInteger(0)

    /**
     * `canonical` with the repeat guard in front of its effect (a zero-length E0…E3 record)
     * changed to marker `turn and 3`. Bands ignore a packet whose marker they took in the last 5 s,
     * so a different marker on each send makes every send play. Packets without a guard or without
     * an effect are returned unchanged.
     */
    fun rotatingGuard(canonical: String, turn: Int): String {
        val b = HexUtils.hexToBytes(canonical)
        if (b.size < 4 || (b[0].toInt() and 0xFF) != 0x83 || (b[1].toInt() and 0xFF) != 0x01) return canonical
        var i = 2
        var marker = -1
        while (i + 1 < b.size) {
            val type = b[i].toInt() and 0xFF
            val n = b[i + 1].toInt() and 0x1F
            if (type == 0xE9) {
                if (marker < 0) return canonical
                b[marker] = (0xE0 + (turn and 3)).toByte()
                return HexUtils.bytesToHex(b).uppercase()
            }
            if (type in 0xE0..0xE3 && n == 0 && marker < 0) marker = i
            i += 2 + n
        }
        return canonical
    }

    /**
     * [forTransmit], plus the repeat-guard rotation when `refire` (RE-FIRE EVERY SEND) is on. Call
     * it once per send, not to preview and not per advertisement burst: every call takes the next
     * marker.
     */
    fun forSending(canonical: String, stripCC03: Boolean, wakeAll: Boolean, refire: Boolean = true): String {
        val hex = forTransmit(canonical, stripCC03, wakeAll)
        return if (refire) rotatingGuard(hex, sendCount.incrementAndGet()) else hex
    }

    /** Every enabled transmit rewrite for one canonical packet. */
    fun forTransmit(canonical: String, stripCC03: Boolean, wakeAll: Boolean): String {
        val stripped = if (stripCC03) stripCC03(canonical) else canonical
        return if (wakeAll) widenCC03(stripped) else stripped
    }
}
