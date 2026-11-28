package com.magicmaker.android.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Android `animagictotl` decoder (RENDER_SPEC) against the bundled MAP_ALICE samples, asserting
 * frame counts and specific RGB values that are identical to the iOS / Python reference. Ground
 * truth comes from decoding the same base64 the iOS MagicBandSamples.swift carries, so this is the
 * Android half of the cross-platform byte-for-byte check (the iOS verify asserted the same).
 */
class AnimagictotlTest {

    @Test
    fun allFifteenSlotsDecodeStrictly() {
        assertEquals(15, MagicBandSamples.slots.size)
        MagicBandSamples.slots.forEachIndexed { i, s ->
            assertEquals("slot id is its index", i, s.slot)
            val frames = Animagictotl.decode(s.base64)
            assertTrue("slot ${s.slot} has frames", frames.isNotEmpty())
            frames.forEach { f ->
                assertEquals("slot ${s.slot}: 5 LEDs per frame", 5, f.leds.size)
            }
        }
    }

    @Test
    fun slot0IsOneBlackFrame() {
        val frames = Animagictotl.decode(MagicBandSamples.sample(0)!!.base64)
        assertEquals(1, frames.size)
        assertEquals(100, frames[0].durationMs)
        assertEquals(List(5) { RGB8(0, 0, 0) }, frames[0].leds)
    }

    @Test
    fun slot2BlueBreatheMatchesTheReference() {
        // "BLUE BREATHE": 24 frames, all five LEDs the same colour each frame (a synchronous pulse).
        val frames = Animagictotl.decode(MagicBandSamples.sample(2)!!.base64)
        assertEquals(24, frames.size)
        // Example A -- frame 0: 100 ms, deep blue 00 04 44 on every LED.
        assertEquals(100, frames[0].durationMs)
        assertEquals(List(5) { RGB8(0, 4, 68) }, frames[0].leds)
        // Frame 3: 300 ms, the breathe peak 00 0F FF on every LED.
        assertEquals(300, frames[3].durationMs)
        assertEquals(List(5) { RGB8(0, 15, 255) }, frames[3].leds)
    }

    @Test
    fun slot3WhiteCometHasPerLedColours() {
        // "WHITE COMET": a head sweeping the corners with a fading tail -- the five LEDs differ.
        val frames = Animagictotl.decode(MagicBandSamples.sample(3)!!.base64)
        assertEquals(12, frames.size)
        assertEquals(75, frames[0].durationMs)
        assertEquals(
            listOf(
                RGB8(0, 0, 0),
                RGB8(255, 255, 255),
                RGB8(0, 0, 0),
                RGB8(0, 0, 0),
                RGB8(85, 85, 85),
            ),
            frames[0].leds,
        )
    }

    @Test
    fun personalizedColorGroupIsFromTheCapture() {
        assertEquals(
            listOf(RGB8(255, 86, 80), RGB8(255, 0, 0), RGB8(150, 1, 15)),
            MagicBandSamples.personalizedColorGroup,
        )
    }

    // MARK: strict validation

    @Test
    fun badBase64Rejected() {
        assertNull(Animagictotl.decodeOrNull("not*base*64*!!!"))
    }

    @Test(expected = Animagictotl.DecodeException.TooShort::class)
    fun tooShortRejected() {
        Animagictotl.decode(byteArrayOf(1, 2, 3))
    }

    @Test(expected = Animagictotl.DecodeException.BadMagic::class)
    fun badMagicRejected() {
        Animagictotl.decode(ByteArray(16) { 0 })
    }

    @Test
    fun frameCountMismatchRejected() {
        // Valid header saying 2 frames, but only one fram chunk present.
        val header = "animagictotl".toByteArray(Charsets.US_ASCII) + byteArrayOf(0, 0, 0, 2)
        val chunk = "fram".toByteArray(Charsets.US_ASCII) + ByteArray(19)
        try {
            Animagictotl.decode(header + chunk)
            throw AssertionError("expected FrameCountMismatch")
        } catch (e: Animagictotl.DecodeException.FrameCountMismatch) {
            assertEquals(2, e.header)
            assertEquals(1, e.chunks)
        }
    }

    @Test
    fun brightnessScalarIsIdentityAtFull() {
        val c = RGB8(0, 15, 255)
        assertSame(c, c.scaled(100))
        assertEquals(RGB8(0, 8, 128), c.scaled(50))
    }
}
