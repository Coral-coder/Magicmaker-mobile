package com.magicmaker.android.core

// Mirror of iOS EffectLink.swift.

/**
 * An effect as a line of text another phone can take in (a QR code, a message):
 * `magicmaker://effect?hex=<HEX>&name=<percent-encoded label>`.
 */
object EffectLink {
    /** What a link or pasted text holds: the label ("" when it names none) and the canonical hex. */
    data class Decoded(val label: String, val hex: String)

    const val scheme: String = "magicmaker"
    const val prefix: String = "magicmaker://effect"
    /** The longest label a link carries or gives back (characters). */
    const val maxLabel: Int = 60

    private const val hexDigits: String = "0123456789ABCDEF"

    /** RFC 3986 unreserved characters stay; every other UTF-8 byte becomes %XX. */
    fun percentEncode(text: String): String {
        val sb = StringBuilder()
        for (b in text.toByteArray(Charsets.UTF_8)) {
            val byte = b.toInt() and 0xFF
            val alpha = (byte in 0x41..0x5A) || (byte in 0x61..0x7A)
            val digit = byte in 0x30..0x39
            if (alpha || digit || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E) {
                sb.append(byte.toChar())
            } else {
                sb.append('%')
                sb.append(hexDigits[byte shr 4])
                sb.append(hexDigits[byte and 0x0F])
            }
        }
        return sb.toString()
    }

    private fun nibble(byte: Int): Int? = when (byte) {
        in 0x30..0x39 -> byte - 0x30
        in 0x41..0x46 -> byte - 0x41 + 10
        in 0x61..0x66 -> byte - 0x61 + 10
        else -> null
    }

    /**
     * %XX back to bytes and "+" to a space; a stray "%" stays as it is. Bytes that are not
     * UTF-8 come back as the replacement character.
     */
    fun percentDecode(text: String): String {
        val bytes = text.toByteArray(Charsets.UTF_8)
        val out = java.io.ByteArrayOutputStream()
        var i = 0
        while (i < bytes.size) {
            val byte = bytes[i].toInt() and 0xFF
            val high = if (byte == 0x25 && i + 2 < bytes.size) nibble(bytes[i + 1].toInt() and 0xFF) else null
            val low = if (high != null) nibble(bytes[i + 2].toInt() and 0xFF) else null
            if (high != null && low != null) {
                out.write((high shl 4) or low)
                i += 3
            } else if (byte == 0x2B) {
                out.write(0x20)
                i += 1
            } else {
                out.write(byte)
                i += 1
            }
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }

    private fun isNewline(ch: Char): Boolean =
        ch == '\n' || ch == '\r' || ch == '\u000B' || ch == '\u000C' || ch == '\u0085' || ch == ' ' || ch == ' '

    /** A label as a link carries it: one line, trimmed, at most `maxLabel` characters. */
    fun cleanLabel(label: String): String {
        val line = StringBuilder()
        for (ch in label) {
            if (isNewline(ch) || ch == '\t') line.append(' ') else line.append(ch)
        }
        val trimmed = line.toString().trim()
        // Characters, not UTF-16 units: a label is not cut in the middle of a surrogate pair.
        if (trimmed.codePointCount(0, trimmed.length) <= maxLabel) return trimmed
        return trimmed.substring(0, trimmed.offsetByCodePoints(0, maxLabel))
    }

    /** The link for an effect. The hex goes in canonical form (83 01 first, upper case). */
    fun encode(label: String, hex: String): String {
        val canonical = HexUtils.canonicalHex(hex)
        val name = cleanLabel(label)
        if (name.isEmpty()) return "$prefix?hex=$canonical"
        return prefix + "?hex=" + canonical + "&name=" + percentEncode(name)
    }

    /** Only hex digits and the separators people put between bytes. */
    private fun plainHex(text: String): String? {
        val digits = StringBuilder()
        for (ch in text) {
            if ((ch in '0'..'9') || (ch in 'a'..'f') || (ch in 'A'..'F')) {
                digits.append(ch)
            } else if (ch == ' ' || ch == ':' || ch == '-' || ch == ',' || isNewline(ch) || ch == '\t') {
                continue
            } else {
                return null
            }
        }
        if (digits.length < 4 || digits.length % 2 != 0) return null
        return digits.toString().uppercase()
    }

    /**
     * The effect in a pasted or scanned text: a `magicmaker://effect?...` link anywhere in it,
     * or bare hex (spaces, colons and dashes between bytes allowed). The hex comes back
     * canonical; the label is "" when the text names none. null when the text holds neither.
     * Whether the band plays the packet is the caller's check (BandCheck).
     */
    fun decode(text: String): Decoded? {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return null
        val start = trimmed.indexOf(prefix, ignoreCase = true)
        if (start >= 0) {
            var rest = trimmed.substring(start + prefix.length)
            // The link ends at the first white space.
            val end = rest.indexOfFirst { it.isWhitespace() }
            if (end >= 0) rest = rest.substring(0, end)
            if (rest.startsWith("/")) rest = rest.substring(1)
            if (!rest.startsWith("?")) return null
            rest = rest.substring(1)
            val hash = rest.indexOf('#')
            if (hash >= 0) rest = rest.substring(0, hash)
            var hexValue: String? = null
            var nameValue = ""
            for (pair in rest.split("&")) {
                if (pair.isEmpty()) continue
                val eq = pair.indexOf('=')
                if (eq < 0) continue
                val key = pair.substring(0, eq).lowercase()
                val value = pair.substring(eq + 1)
                if (key == "hex" && hexValue == null) {
                    hexValue = percentDecode(value)
                } else if (key == "name" && nameValue.isEmpty()) {
                    nameValue = percentDecode(value)
                }
            }
            val raw = hexValue ?: return null
            val digits = plainHex(raw) ?: return null
            return Decoded(cleanLabel(nameValue), HexUtils.canonicalHex(digits))
        }
        val digits = plainHex(trimmed) ?: return null
        return Decoded("", HexUtils.canonicalHex(digits))
    }
}
