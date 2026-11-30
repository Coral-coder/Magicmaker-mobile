package com.magicmaker.android.relay

/**
 * What fits in the relay's 31-byte scan response: the phone's own Bluetooth name (so an iPhone can
 * pick this phone by name) and, when there is room left, the relay tag as 32-bit-UUID service data.
 * The name is only read; nothing here renames the phone.
 */
object RelayAdvName {
    const val MAX_BYTES: Int = 31
    /** Length and type bytes of one AD structure. */
    private const val HEADER: Int = 2
    /** The relay service UUID goes out in its 32-bit form. */
    private const val UUID_BYTES: Int = 4

    /** A name of [nameBytes] UTF-8 bytes fits whole (a name that does not fit is left out). */
    fun nameFits(nameBytes: Int): Boolean = nameBytes in 1..(MAX_BYTES - HEADER)

    /** The tag still fits beside the name (or alone, when the name is left out). */
    fun tagFits(nameBytes: Int, tagBytes: Int): Boolean {
        val name: Int = if (nameFits(nameBytes)) HEADER + nameBytes else 0
        return name + HEADER + UUID_BYTES + tagBytes <= MAX_BYTES
    }
}
