package com.magicmaker.android.ui

import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandEngine
import com.magicmaker.android.core.BandFaceRender
import com.magicmaker.android.core.BandPattern
import com.magicmaker.android.core.BandRGB
import com.magicmaker.android.core.BandStored
import com.magicmaker.android.core.BandTimelineCache
import com.magicmaker.android.core.HexUtils
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The pure logic behind the Standard Lab's pages and the band face composables. */
class LabAndBandFaceTest {
    private val cells = BandFaceRender.size * BandFaceRender.size

    private fun look(): String = HexUtils.canonicalHex(BandBlocks.looks.first().hex).uppercase()

    // MARK: a picture as a silhouette

    @Test
    fun solidPictureUsesItsBrightness() {
        val side = BandFaceImage.side
        // Opaque everywhere: left half white, right half black.
        val argb = IntArray(side * side) { i -> if (i % side < side / 2) 0xFFFFFFFF.toInt() else 0xFF000000.toInt() }
        val made = BandFaceImage.make(argb, side, side)
        assertNotNull(made)
        assertEquals(cells, made!!.mask.size)
        assertEquals(cells * 3, made.rgb.size)
        val n = BandFaceRender.size
        assertTrue(made.mask[n * (n / 2) + 2] > 200)        // bright lets the light through
        assertTrue(made.mask[n * (n / 2) + n - 3] < 50)
        assertEquals(255, made.rgb[(n * (n / 2) + 2) * 3])
    }

    @Test
    fun pictureWithAClearBackgroundKeepsItsShape() {
        val side = BandFaceImage.side
        // A dark opaque disc on a clear background: the shape is the disc, whatever its colour.
        val argb = IntArray(side * side) { i ->
            val x = i % side - side / 2
            val y = i / side - side / 2
            if (x * x + y * y < 30 * 30) 0xFF101010.toInt() else 0x00000000
        }
        val made = BandFaceImage.make(argb, side, side)!!
        val n = BandFaceRender.size
        assertTrue(made.mask[n * (n / 2) + n / 2] > 200)    // inside the disc: opaque
        assertEquals(0, made.mask[2 * n + 2])               // the clear corner
    }

    @Test
    fun letterboxBarsAreNotAShape() {
        val side = BandFaceImage.side
        // A wide opaque grey picture drawn on the square: clear bars above and below it.
        val h = 40
        val top = (side - h) / 2
        val argb = IntArray(side * side) { i -> if (i / side in top until top + h) 0xFF808080.toInt() else 0 }
        val made = BandFaceImage.make(argb, side, h)!!
        val n = BandFaceRender.size
        // Brightness, not alpha: mid grey inside, dark bars.
        val inside = made.mask[n * (n / 2) + n / 2]
        assertTrue(inside in 100..160)
        assertEquals(0, made.mask[n + n / 2])
    }

    @Test
    fun tooFewPixelsIsNoPicture() {
        assertNull(BandFaceImage.make(IntArray(10), 5, 5))
    }

    // MARK: the band preview's words

    @Test
    fun previewTimingAndMadeOf() {
        val hex = look()
        val tl = BandTimelineCache.timeline(hex)
        assertNotNull(tl)
        val text = BandPreviewText.timingText(tl!!)
        assertTrue(text, text.contains(" · STEP ") && text.contains("×${tl.repeats}"))
        assertTrue(text.first().isDigit())
        val made = BandPreviewText.madeOf(hex)
        assertTrue(made, made.contains(" · "))
        assertTrue(made.endsWith(BandBlocks.motionName(BandComposer.motion(hex))))
    }

    // MARK: LED colours for the faces

    @Test
    fun unitLedsAreFiveAndOffIsNull() {
        val leds = bandUnitLeds(listOf(BandRGB.off, BandRGB(255, 0, 0)))
        assertEquals(5, leds.size)
        assertNull(leds[0])
        assertNotNull(leds[1])
        assertTrue(leds[1]!!.r > 0.9)
        assertNull(leds[4])
        assertNull(bandDisplayColor(BandRGB.off))
        assertNull(bandDisplayColor(null))
    }

    // MARK: sequences and the long effect

    @Test
    fun patternFollowedSeesADriver() {
        val now = BandEngine.defaultParameters.copyOf()
        // Brightness (37) follows bit pattern 1, hard.
        now[0x37] = 0x80 or BandPattern.driver(0)
        assertTrue(labPatternFollowed(now, 0))
        assertFalse(labPatternFollowed(now, 1))
    }

    @Test
    fun stepLinesNameEveryStepInRange() {
        val hex = look()
        val loc = BandComposer.locate(hex)!!
        val all = labStepLines(hex, 2, loc.bodyLength)
        val steps = BandComposer.steps(hex).filter { it.start >= 2 }
        assertEquals(steps.size, all.size)
        assertTrue(all.all { it.contains(" · ") && it == it.uppercase() })
        assertTrue(labStepLines(hex, 2, 2).isEmpty())
    }

    @Test
    fun longEffectEitherSplitsOrSaysWhy() {
        val before = BandEngine.storedEffects()
        for (l in BandBlocks.looks) {
            val hex = HexUtils.canonicalHex(l.hex).uppercase()
            val made = LabLongEffect.of(hex)
            if (made.split == null) {
                assertTrue(l.name, made.refusal.isNotEmpty())
            } else {
                assertNotNull(made.check)
                assertTrue(l.name, made.storeHex.isNotEmpty())
                assertTrue(made.firstBytes in 1..BandStored.size)
                assertTrue(made.firstLines.isNotEmpty())
                if (made.check!!.plays) assertNotNull(made.timeline)
            }
        }
        // Working a split out leaves what the engine holds alone.
        assertEquals(before.size, BandEngine.storedEffects().size)
    }
}
