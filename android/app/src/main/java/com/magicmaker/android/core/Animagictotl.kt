package com.magicmaker.android.core

// A decoder and player for MagicBand+ `animagictotl` light sequences, implementing docs/RENDER_SPEC
// (the Amazon ACE LedMgr format: an "animagic"+"totl" header, then fixed-size `fram` chunks, each a
// per-frame duration in milliseconds and 5 LEDs x RGB). The emulator plays the decoded bytes
// verbatim, at full brightness, stepping frame to frame with no interpolation.
// Byte-for-byte port of ios/MagicMaker/Core/Animagictotl.swift (and scratchpad/mbp-fw/RENDER_SPEC).
// Kotlin stdlib only (no android.*): it also runs in plain JVM unit tests.

/** One LED colour: linear 8-bit per channel, straight from the sequence (no gamma, no LUT). */
data class RGB8(val r: Int, val g: Int, val b: Int) {
    /**
     * RENDER_SPEC §3: one global brightness scalar (0..100) dims every channel. The emulator runs at
     * 100 (full brightness), so this is the identity there; kept faithful to the spec.
     */
    fun scaled(brightnessPct: Int): RGB8 {
        val p: Int = maxOf(0, minOf(100, brightnessPct))
        if (p == 100) return this
        fun s(v: Int): Int = (v * p + 50) / 100
        return RGB8(s(r), s(g), s(b))
    }

    /** Opaque 0xAARRGGBB (an Android colour int), handy for the renderers. */
    val argb: Int get() = (0xFF shl 24) or (r shl 16) or (g shl 8) or b

    /** True when any channel is lit. */
    val lit: Boolean get() = r != 0 || g != 0 || b != 0
}

/** One frame: all 5 LEDs' colours, held for [durationMs] before the next frame replaces them. */
data class AnimagictotlFrame(
    /** How long this frame is shown, in milliseconds (RENDER_SPEC §2). */
    val durationMs: Int,
    /** Exactly 5 entries, hardware index 0..4 (RENDER_SPEC §4: no remap in the render engine). */
    val leds: List<RGB8>,
)

/** Decoder for the base64 `animagictotl` container (RENDER_SPEC §1). Big-endian throughout. */
object Animagictotl {
    /** Why a sequence failed to decode (mirrors the Swift DecodeError cases). */
    sealed class DecodeException(message: String) : Exception(message) {
        object BadBase64 : DecodeException("not valid base64")
        object TooShort : DecodeException("shorter than the 16-byte header")
        object BadMagic : DecodeException("not an animagictotl header")
        /** Body is not a whole number of 23-byte `fram` chunks. */
        object BadLength : DecodeException("body is not a whole number of fram chunks")

        /** Header frame_count disagrees with the number of chunks the buffer holds. */
        class FrameCountMismatch(val header: Int, val chunks: Int) :
            DecodeException("header frame_count $header != $chunks chunks")

        /** A chunk's tag was not "fram". */
        class BadTag(val frame: Int) : DecodeException("chunk $frame is not a fram tag")
    }

    private val headMagic: ByteArray = "animagic".toByteArray(Charsets.US_ASCII) // bytes [0..8)
    private val tailMagic: ByteArray = "totl".toByteArray(Charsets.US_ASCII) // bytes [8..12)
    private val framTag: ByteArray = "fram".toByteArray(Charsets.US_ASCII)

    /** 4 (tag) + 4 (duration) + 15 (5 LEDs x RGB). */
    const val FRAME_SIZE: Int = 23
    const val HEADER_SIZE: Int = 16

    /** Decode a base64 string to frames in play order (RENDER_SPEC §1 parser), validating strictly. */
    @Throws(DecodeException::class)
    fun decode(base64: String): List<AnimagictotlFrame> {
        // The firmware's own base64; tolerate surrounding whitespace / newlines from a capture.
        val trimmed: String = base64.trim()
        val data: ByteArray = try {
            // Mirror Swift's `.ignoreUnknownCharacters`: strip anything that is not a base64 glyph.
            val cleaned: String = trimmed.filter { it.isBase64Char() }
            java.util.Base64.getDecoder().decode(cleaned)
        } catch (e: IllegalArgumentException) {
            throw DecodeException.BadBase64
        }
        return decode(data)
    }

    /** Decode already-base64-decoded bytes to frames in play order. */
    @Throws(DecodeException::class)
    fun decode(data: ByteArray): List<AnimagictotlFrame> {
        if (data.size < HEADER_SIZE) throw DecodeException.TooShort
        if (!region(data, 0, headMagic) || !region(data, 8, tailMagic)) throw DecodeException.BadMagic
        val frameCount: Int = beU32(data, HEADER_SIZE - 4)
        val body: Int = data.size - HEADER_SIZE
        if (body % FRAME_SIZE != 0) throw DecodeException.BadLength
        val chunks: Int = body / FRAME_SIZE
        if (chunks != frameCount) throw DecodeException.FrameCountMismatch(frameCount, chunks)

        val frames = ArrayList<AnimagictotlFrame>(frameCount)
        var off: Int = HEADER_SIZE
        for (index in 0 until frameCount) {
            if (!region(data, off, framTag)) throw DecodeException.BadTag(index)
            val duration: Int = beU32(data, off + 4)
            val payload: Int = off + 8 // 15 bytes of LED data
            val leds = ArrayList<RGB8>(5)
            for (led in 0 until 5) {
                val p: Int = payload + led * 3
                leds.add(RGB8(data[p].toInt() and 0xFF, data[p + 1].toInt() and 0xFF, data[p + 2].toInt() and 0xFF))
            }
            frames.add(AnimagictotlFrame(duration, leds))
            off += FRAME_SIZE
        }
        return frames
    }

    /** Maximum payload size accepted by CustomizeAsset on MagicBand+ firmware (0x2EE = 750 bytes). */
    const val MAX_CUSTOM_ASSET_BYTES: Int = 750

    /** Maximum number of 23-byte `fram` chunks that fit inside [MAX_CUSTOM_ASSET_BYTES]: (750 - 16) / 23 = 31. */
    const val MAX_CUSTOM_ASSET_FRAMES: Int = (MAX_CUSTOM_ASSET_BYTES - HEADER_SIZE) / FRAME_SIZE

    /** Encode frames into the big-endian `animagictotl` container format (inverse of [decode]). */
    fun encode(frames: List<AnimagictotlFrame>): ByteArray {
        val count: Int = frames.size
        val out = ByteArray(HEADER_SIZE + count * FRAME_SIZE)
        System.arraycopy(headMagic, 0, out, 0, headMagic.size)
        System.arraycopy(tailMagic, 0, out, 8, tailMagic.size)
        putBeU32(out, 12, count)
        var off: Int = HEADER_SIZE
        for (frame in frames) {
            System.arraycopy(framTag, 0, out, off, framTag.size)
            putBeU32(out, off + 4, maxOf(1, frame.durationMs))
            var p: Int = off + 8
            for (led in 0 until 5) {
                val c: RGB8 = frame.leds.getOrElse(led) { RGB8(0, 0, 0) }
                out[p] = (c.r and 0xFF).toByte()
                out[p + 1] = (c.g and 0xFF).toByte()
                out[p + 2] = (c.b and 0xFF).toByte()
                p += 3
            }
            off += FRAME_SIZE
        }
        return out
    }

    /** Decode, returning null (never throwing) — the UI's safe path. */
    fun decodeOrNull(base64: String): List<AnimagictotlFrame>? = runCatching { decode(base64) }.getOrNull()

    private fun region(b: ByteArray, at: Int, magic: ByteArray): Boolean {
        if (at + magic.size > b.size) return false
        for (i in magic.indices) {
            if (b[at + i] != magic[i]) return false
        }
        return true
    }

    private fun beU32(b: ByteArray, i: Int): Int {
        return ((b[i].toInt() and 0xFF) shl 24) or
            ((b[i + 1].toInt() and 0xFF) shl 16) or
            ((b[i + 2].toInt() and 0xFF) shl 8) or
            (b[i + 3].toInt() and 0xFF)
    }

    private fun putBeU32(b: ByteArray, i: Int, v: Int) {
        b[i] = ((v ushr 24) and 0xFF).toByte()
        b[i + 1] = ((v ushr 16) and 0xFF).toByte()
        b[i + 2] = ((v ushr 8) and 0xFF).toByte()
        b[i + 3] = (v and 0xFF).toByte()
    }

    private fun Char.isBase64Char(): Boolean =
        this in 'A'..'Z' || this in 'a'..'z' || this in '0'..'9' || this == '+' || this == '/' || this == '='
}
