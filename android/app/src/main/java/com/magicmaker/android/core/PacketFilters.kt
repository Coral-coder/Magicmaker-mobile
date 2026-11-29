package com.magicmaker.android.core

/**
 * Rewrites applied to a packet right before it is advertised (mirrors iOS PacketFilters.swift).
 *
 * STRIP CC03 (Settings): remove CC03 records from every packet before sending, so scanned park
 * packets (CC03 000100 E100 E9…) play at normal range instead of only a few centimetres away. On
 * the band a CC03 record ahead of an effect raises that effect's minimum signal strength (the band
 * firmware reads the byte after it, giving roughly -31 dBm), so the effect only plays when the
 * transmitter is very close. A packet with nothing but CC03 records and empty markers is sent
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

    /** Every enabled transmit rewrite for one canonical packet. */
    fun forTransmit(canonical: String, stripCC03: Boolean): String {
        return if (stripCC03) stripCC03(canonical) else canonical
    }
}
