package com.magicmaker.android.ui.vfd

import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandEngine
import com.magicmaker.android.core.BandFaceStyle
import com.magicmaker.android.core.BandLayout
import com.magicmaker.android.core.BandPattern
import com.magicmaker.android.core.BandRGB
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.ui.BandBuzzPlayer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The pure parts of the VFD Lab: band faces on the grid, the buzz waveform, the gallery ticker,
 *  the pinned bar's button places, middle truncation and "does anything follow this pattern". */
class VFDLabPartsTest {
    private fun colourAt(fb: VFDFrameBuffer, col: Int, row: Int): VFDRGB? {
        val v: Int = fb.get(col, row)
        if (v < VFDInk.firstTrueColor) return null
        return fb.trueColors[v - VFDInk.firstTrueColor]
    }

    // MARK: faces

    @Test
    fun engineColoursBecomeScreenColoursAndOffStaysOff() {
        val out: List<VFDRGB?> = VFDLabFaces.colours(listOf(BandRGB(0, 0, 0), BandRGB(255, 0, 0)))
        assertEquals(5, out.size)
        assertNull(out[0])
        val red: VFDRGB = out[1]!!
        assertEquals(255, red.r)
        assertEquals(0, red.g)
        assertEquals(0, red.b)
        assertNull(out[4])
    }

    @Test
    fun everyStartingLookPlaysAndLightsAtSomeTime() {
        for (look in BandBlocks.looks) {
            val hex: String = HexUtils.canonicalHex(look.hex).uppercase()
            assertTrue(look.name, VFDRowFace.plays(hex))
            var lit = false
            var t = 0.0
            while (t < 30.0 && !lit) {
                lit = VFDLabFaces.leds(hex, t).any { it != null }
                t += 0.25
            }
            // The recorded "off" effects turn the band dark.
            if (!look.name.lowercase().endsWith(" off")) assertTrue(look.name, lit)
        }
    }

    @Test
    fun aPacketTheBandDoesNotPlayIsDark() {
        assertFalse(VFDRowFace.plays(""))
        assertEquals(listOf<VFDRGB?>(null, null, null, null, null), VFDLabFaces.leds("", 1.0))
        assertEquals(listOf<VFDRGB?>(null, null, null, null, null), VFDLabFaces.leds("8301CC03000100", 1.0))
    }

    @Test
    fun dotsStyleIsLeftToTheCallerAndSmallFaceDrawsFiveDiscs() {
        val dots = BandFaceStyle()
        assertEquals(BandFaceStyle.Kind.dots, dots.kind)
        val fb = VFDFrameBuffer(80, 80)
        val green = VFDRGB(0, 255, 0)
        val leds: List<VFDRGB?> = listOf(green, null, green, null, green)
        assertFalse(VFDBandFace.draw(fb, 0, 0, leds, dots))
        BandFaceStyle.setCurrent(dots)
        VFDLabFaces.smallFace(fb, 10, 10, leds, size = 29)
        // 29 cells: a 7-cell disc every 9 cells; the disc's centre is 3 cells in.
        for ((z, spot) in BandLayout.spot.withIndex()) {
            val cx: Int = 10 + 2 + spot.col * 9 + 3
            val cy: Int = 10 + 2 + spot.row * 9 + 3
            val got: VFDRGB? = colourAt(fb, cx, cy)
            if (leds[z] != null) {
                assertEquals("LED $z", green.packed, got?.packed)
            } else {
                assertNull("LED $z", got)
            }
        }
    }

    @Test
    fun aDiffusedStylePaintsTheFaceInSixLevelsAChannel() {
        val glow = BandFaceStyle(kind = BandFaceStyle.Kind.glow)
        val fb = VFDFrameBuffer(80, 80)
        val leds: List<VFDRGB?> = listOf(VFDRGB(255, 0, 0), VFDRGB(0, 0, 255), null, null, null)
        assertTrue(VFDBandFace.draw(fb, 5, 5, leds, glow, size = 29))
        var painted = 0
        for (row in 5 until 34) {
            for (col in 5 until 34) {
                val c: VFDRGB = colourAt(fb, col, row) ?: continue
                painted += 1
                assertEquals(0, c.r % 51)
                assertEquals(0, c.g % 51)
                assertEquals(0, c.b % 51)
            }
        }
        assertTrue(painted > 20)
        // Nothing outside the face.
        assertEquals(VFDInk.unlit, fb.get(4, 20))
        assertEquals(VFDInk.unlit, fb.get(34, 20))
        assertEquals(0, VFDBandFace.quantize(0))
        assertEquals(255, VFDBandFace.quantize(255))
        assertEquals(153, VFDBandFace.quantize(140))
    }

    // MARK: buzz

    @Test
    fun noBuzzHasNoWaveform() {
        assertEquals(0, BandBuzzPlayer.waveform(0).first.size)
        assertEquals(0, BandBuzzPlayer.waveform(12).first.size)
    }

    @Test
    fun aWaveformFollowsThePatternPulseForPulse() {
        for (pattern in 1..11) {
            val pulses: List<BandBlocks.BuzzPulse> = BandBlocks.buzzPulses(pattern).filter { it.ms > 0 }
            val wave: Pair<LongArray, IntArray> = BandBuzzPlayer.waveform(pattern)
            assertEquals("pattern $pattern", pulses.size, wave.first.size)
            assertEquals(wave.first.size, wave.second.size)
            assertEquals(pulses.sumOf { it.ms }.toLong(), wave.first.sum())
            for ((i, p) in pulses.withIndex()) {
                assertEquals(p.ms.toLong(), wave.first[i])
                assertTrue(wave.second[i] in 0..255)
                assertEquals(p.strength > 0, wave.second[i] > 0)
            }
        }
        // Two short taps with a pause between them.
        val two: Pair<LongArray, IntArray> = BandBuzzPlayer.waveform(2)
        assertEquals(listOf(85L, 250L, 85L), two.first.toList())
        assertEquals(listOf(255, 0, 255), two.second.toList())
    }

    // MARK: gallery ticker

    @Test
    fun theTickerRunsEighteenCellsASecondAndWrapsAfterTheLabelAndItsGap() {
        assertEquals(0, VFDLabComposer.tickerShift(0.0, 100))
        assertEquals(18, VFDLabComposer.tickerShift(1.0, 100))
        assertEquals(113, VFDLabComposer.tickerShift(113.0 / 18.0 + 0.001, 100))
        // Period = 100 + 14.
        assertEquals(0, VFDLabComposer.tickerShift(114.0 / 18.0 + 0.001, 100))
        assertEquals(0, VFDLabComposer.tickerShift(Double.NaN, 100))
        // A real clock (seconds since 1970) stays in range.
        val shift: Int = VFDLabComposer.tickerShift(1.8e9 + 0.37, 61)
        assertTrue(shift in 0 until 75)
    }

    // MARK: pinned bar

    @Test
    fun thePinnedButtonsSitBesideTheFaceWhenTheyFit() {
        val spots: List<VFDSpan> = VFDLabPinned.buttonSpots(listOf(34, 34, 34, 52), beside = true, tx = 37, c = 3,
                                                            w = 200) { emptyList() }
        assertEquals(listOf(VFDSpan(37, 34), VFDSpan(74, 34), VFDSpan(111, 34), VFDSpan(148, 52)), spots)
    }

    @Test
    fun underTheFaceTheButtonsShareTheWholeWidth() {
        val widths: List<Int> = listOf(34, 34, 34, 52)
        val spots: List<VFDSpan> = VFDLabPinned.buttonSpots(widths, beside = false, tx = 37, c = 3, w = 180) { emptyList() }
        // need = 154 + 9 = 163; 17 left, 4 each.
        assertEquals(listOf(VFDSpan(3, 38), VFDSpan(44, 38), VFDSpan(85, 38), VFDSpan(126, 56)), spots)
        assertTrue(spots.last().c + spots.last().w <= 3 + 180)
    }

    @Test
    fun aNarrowScreenSplitsTheRowEvenly() {
        val layout = VFDLayout(120, 300, 10, 10)
        val spots: List<VFDSpan> = VFDLabPinned.buttonSpots(listOf(34, 34, 34, 52), beside = false, tx = 37, c = 3,
                                                            w = 114) { n -> layout.split(n, gap = 3, c = 3, w = 114) }
        assertEquals(4, spots.size)
        assertEquals(3, spots[0].c)
        assertTrue(spots[3].c + spots[3].w <= 3 + 114)
    }

    // MARK: text

    @Test
    fun fitMiddleKeepsTheHeadAndTheTail() {
        val room: Int = VFDText.width(count = 8)
        assertEquals("0F5B55", VFDLabScreen.fitMiddle("0F5B55", room))
        val cut: String = VFDLabScreen.fitMiddle("0FB5B2B9B6A4", room)
        assertEquals(VFDText.maxChars(room), VFDText.length(cut))
        assertTrue(cut.startsWith("0FB5"))
        assertTrue(cut.endsWith("6A4"))
        assertTrue(cut.contains(VFDText.ellipsis))
    }

    // MARK: patterns

    @Test
    fun aPatternIsFollowedOnlyWhenALevelNamesItsDriver() {
        val idle: IntArray = BandEngine.defaultParameters.copyOf()
        for (which in 0 until 4) {
            assertFalse(VFDLabEditors.patternFollowed(idle, which))
        }
        val hard: IntArray = idle.copyOf()
        hard[0x37] = 0x80 or BandPattern.driver(2)
        assertTrue(VFDLabEditors.patternFollowed(hard, 2))
        assertFalse(VFDLabEditors.patternFollowed(hard, 0))
        val smooth: IntArray = idle.copyOf()
        smooth[0x37] = (0x80 or BandPattern.driver(1)) + 1
        assertTrue(VFDLabEditors.patternFollowed(smooth, 1))
    }

    // MARK: the composer's choices all make packets the gallery can play

    @Test
    fun everyMotionAndLayoutChoiceOfAStartingLookIsAPacket() {
        val look: BandBlocks.Look = BandBlocks.looks.first()
        val hex: String = HexUtils.canonicalHex(look.hex).uppercase()
        var motions = 0
        for (choice in BandBlocks.motions) {
            val made: String = BandComposer.settingMotion(hex, choice.motion) ?: continue
            assertTrue(choice.name, BandComposer.locate(made) != null)
            motions += 1
        }
        assertTrue(motions > 3)
        for (layout in BandComposer.Layout.values()) {
            val made: String? = BandComposer.settingColours(hex, layout, listOf(0x1B, 0x15, 0x19, 0x16, 0x04))
            if (made != null) assertTrue(layout.label, BandComposer.locate(made) != null)
        }
    }
}
