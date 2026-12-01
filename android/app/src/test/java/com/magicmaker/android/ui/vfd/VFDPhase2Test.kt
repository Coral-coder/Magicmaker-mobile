package com.magicmaker.android.ui.vfd

import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandFaceRender
import com.magicmaker.android.core.BandFaceStyle
import com.magicmaker.android.core.EffectLink
import com.magicmaker.android.core.TxQuick
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The pure pieces of the VFD theme's IMAGINE tab, ON AIR bar, row faces and settings helpers. */
class VFDPhase2Test {
    /** The rainbow wheel on five LEDs (the settings demo): a packet the band face can play. */
    private val wheel: String = BandComposer.compose(
        BandComposer.Layout.five, listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.Motion.builtIn(0xB0), 0,
        BandComposer.Timing(startDelay = 0, hold = 0, speed = 1, fade = 0, repeats = 15), BandComposer.Reach.plain, 0,
    )

    private fun lit(fb: VFDFrameBuffer, c: Int, r: Int, w: Int, h: Int): Int {
        var n = 0
        for (y in r until r + h) {
            for (x in c until c + w) {
                if (fb.get(x, y) != VFDInk.unlit) n += 1
            }
        }
        return n
    }

    // MARK: tabs

    @Test
    fun imagineTakesTheMapTabsPlace() {
        assertEquals(10, VFDRenderer.tabKeys.size)
        assertEquals("imagine", VFDRenderer.tabKeys[6])
        assertFalse("map" in VFDRenderer.tabKeys)
        assertEquals("imagine", VFDRenderer.tabKey("map"))
        assertEquals("diag", VFDRenderer.tabKey("diag"))
        assertTrue(VFDRenderer.screen("imagine") === VFDImagineScreen)
        assertTrue(VFDRenderer.screen("map") === VFDImagineScreen)
        assertTrue(VFDRenderer.screen("diag") === VFDDiagScreen)
        val L = VFDLayout(78, 170, 0, 0)
        val labels: List<String> = VFDRenderer.androidTabs(L).map { it.label }
        assertTrue(labels[6] == "IMAGINE" || labels[6] == "IMAGIN")
        assertEquals("RELAY", labels[4])
    }

    // MARK: ON AIR bar

    @Test
    fun onAirLeftText() {
        assertEquals("", VFDOnAirBar.leftText(null))
        assertEquals("", VFDOnAirBar.leftText(0L))
        assertEquals("1 S", VFDOnAirBar.leftText(1L))
        assertEquals("4 S", VFDOnAirBar.leftText(3_001L))
        assertEquals("59 S", VFDOnAirBar.leftText(59_000L))
        assertEquals("1:00", VFDOnAirBar.leftText(60_000L))
        assertEquals("1:05", VFDOnAirBar.leftText(64_500L))
    }

    @Test
    fun onAirTextKeepsTheTimeWhileThereIsRoom() {
        val line = TxQuick.OnAirLine("ON AIR", "BLUE WAVE", "SHOW")
        assertEquals("ON AIR: BLUE WAVE · SHOW · 4 S", VFDOnAirBar.text(line, "4 S", 60))
        assertEquals(line.text, VFDOnAirBar.text(line, "", 60))
        // Too narrow for the time: the line alone, shortened as TxQuick shortens it.
        assertEquals(line.fitted(12), VFDOnAirBar.text(line, "4 S", 12))
        val cut: String = VFDOnAirBar.text(line, "4 S", 26)
        assertTrue(cut.length <= 26)
        assertTrue(cut.endsWith(" · 4 S"))
    }

    @Test
    fun onAirBarDrawsItsButtonsAboveTheTabBar() {
        val L = VFDLayout(78, 170, 0, 0)
        val fb = VFDFrameBuffer(78, 170)
        var pressed = ""
        val line = TxQuick.OnAirLine("ON AIR", "BLUE WAVE", "SHOW")
        VFDOnAirBar.draw(fb, L, line, running = true, canAgain = true, canSkip = true, leftMs = 4_000L,
                         onAgain = { pressed = "again" }, onSkip = { pressed = "skip" }, onStop = { pressed = "stop" })
        val names: List<String> = fb.taps.map { it.name }
        assertTrue("onair:STOP" in names)
        assertTrue("onair:SKIP" in names)
        val top: Int = L.contentBottom - VFDOnAirBar.rows
        for (hit in fb.taps) {
            assertTrue(hit.r >= top - 1)
            assertTrue(hit.r + hit.h <= L.contentBottom + 1)
        }
        fb.taps.first { it.name == "onair:STOP" }.action?.invoke()
        assertEquals("stop", pressed)
        fb.taps.first { it.name == "onair:SKIP" }.action?.invoke()
        assertEquals("skip", pressed)
        // The rule and the text are in the bar's rows, nothing above them.
        assertTrue(lit(fb, 0, top, fb.cols, VFDOnAirBar.rows) > 0)
        assertEquals(0, lit(fb, 0, 0, fb.cols, top))
        // The shorter layout the screens get ends where the bar starts.
        val shorter = VFDLayout(78, 170, 0, VFDOnAirBar.rows)
        assertEquals(top, shorter.contentBottom)
    }

    @Test
    fun onAirBarWithoutLoopsHasNoStop() {
        val L = VFDLayout(90, 170, 0, 0)
        val fb = VFDFrameBuffer(90, 170)
        VFDOnAirBar.draw(fb, L, TxQuick.OnAirLine("SENT", "BLUE", ""), running = false, canAgain = true,
                         canSkip = false, leftMs = null, onAgain = {}, onSkip = {}, onStop = {})
        assertEquals(listOf("onair:AGAIN"), fb.taps.map { it.name })
    }

    // MARK: band faces

    @Test
    fun bandFaceLevels() {
        assertEquals(0, VFDBandFace.quantize(0))
        assertEquals(0, VFDBandFace.quantize(25))
        assertEquals(51, VFDBandFace.quantize(26))
        assertEquals(255, VFDBandFace.quantize(255))
        assertEquals(255, VFDBandFace.quantize(999))
        for (v in 0..255) {
            assertEquals(0, VFDBandFace.quantize(v) % 51)
        }
    }

    @Test
    fun bandFaceDrawsDiffusedStylesOnly() {
        val fb = VFDFrameBuffer(80, 80)
        val leds: List<VFDRGB?> = listOf(VFDRGB(255, 0, 0), VFDRGB(0, 255, 0), null, VFDRGB(0, 0, 255), VFDRGB(255, 255, 0))
        assertFalse(VFDBandFace.draw(fb, 2, 2, leds, BandFaceStyle(kind = BandFaceStyle.Kind.dots)))
        assertEquals(0, lit(fb, 0, 0, 80, 80))
        for (kind in listOf(BandFaceStyle.Kind.glow, BandFaceStyle.Kind.ring, BandFaceStyle.Kind.frosted,
                            BandFaceStyle.Kind.puck)) {
            val b = VFDFrameBuffer(80, 80)
            assertTrue(VFDBandFace.draw(b, 2, 2, leds, BandFaceStyle(kind = kind)))
            assertTrue(kind.name, lit(b, 2, 2, BandFaceRender.size, BandFaceRender.size) > 0)
            // Nothing outside the face's square.
            assertEquals(lit(b, 0, 0, 80, 80), lit(b, 2, 2, BandFaceRender.size, BandFaceRender.size))
        }
        val small = VFDFrameBuffer(40, 40)
        assertTrue(VFDBandFace.draw(small, 1, 1, leds, BandFaceStyle(kind = BandFaceStyle.Kind.glow), 19))
        assertEquals(lit(small, 0, 0, 40, 40), lit(small, 1, 1, 19, 19))
        // Fewer than five LEDs are the rest dark, not a crash.
        assertTrue(VFDBandFace.draw(VFDFrameBuffer(40, 40), 1, 1, listOf(VFDRGB(255, 255, 255)),
                                    BandFaceStyle(kind = BandFaceStyle.Kind.glow), 19))
    }

    @Test
    fun bandLedsOfAPlayableAndAnUnplayablePacket() {
        assertTrue(VFDRowFace.plays(wheel))
        assertFalse(VFDRowFace.plays(""))
        assertFalse(VFDRowFace.plays("0000"))
        var any = false
        var t = 0.0
        while (t < 3.0) {
            val leds: List<VFDRGB?> = VFDColors.bandLEDs(wheel, t)
            assertEquals(5, leds.size)
            if (leds.any { it != null }) any = true
            assertEquals(5, VFDRowFace.leds(wheel, t).size)
            t += 0.1
        }
        assertTrue(any)
        assertEquals(listOf<VFDRGB?>(null, null, null, null, null), VFDColors.bandLEDs("0000", 1.0))
        // A clock before the epoch or a broken one never throws.
        assertEquals(5, VFDColors.bandLEDs(wheel, -12.5).size)
        assertEquals(5, VFDColors.bandLEDs(wheel, Double.NaN).size)
    }

    @Test
    fun rowFaceFrameIsAlwaysDrawn() {
        val measured = VFDFrameBuffer(60, 60)
        VFDRowFace.draw(measured, 3, 10, VFDRowFace.minRowH, wheel, 1.0, live = false)
        val frame: Int = lit(measured, 0, 0, 60, 60)
        assertTrue(frame > 0)
        assertFalse(measured.wantsAnimation)
        // All of it inside the box, in the row.
        assertEquals(frame, lit(measured, 3, 12, VFDRowFace.box, VFDRowFace.box))
        val live = VFDFrameBuffer(60, 60)
        VFDRowFace.draw(live, 3, 10, VFDRowFace.minRowH, wheel, 1.0, live = true)
        assertTrue(live.wantsAnimation)
        assertTrue(lit(live, 0, 0, 60, 60) >= frame)
        // A row too short for a face gets none.
        val short = VFDFrameBuffer(60, 60)
        VFDRowFace.draw(short, 3, 10, VFDRowFace.minRowH - 1, wheel, 1.0, live = true)
        assertEquals(0, lit(short, 0, 0, 60, 60))
        // A row scrolled out of the clip draws the frame's cells nowhere and asks for no animation.
        val clipped = VFDFrameBuffer(60, 60)
        clipped.pushClip(0, 40, 60, 20)
        VFDRowFace.draw(clipped, 3, 10, VFDRowFace.minRowH, wheel, 1.0, live = true)
        clipped.popClip()
        assertEquals(0, lit(clipped, 0, 0, 60, 60))
        assertFalse(clipped.wantsAnimation)
    }

    @Test
    fun smallFacesInTheDotsStyleStayInTheirSquare() {
        val before: BandFaceStyle = VFDBandFace.style
        try {
            VFDBandFace.set(BandFaceStyle(kind = BandFaceStyle.Kind.dots))
            val leds: List<VFDRGB?> = listOf(VFDRGB(255, 0, 0), null, VFDRGB(0, 255, 0), null, VFDRGB(0, 0, 255))
            val fb = VFDFrameBuffer(60, 60)
            VFDRowFace.drawFace(fb, 5, 5, leds, 19)
            assertTrue(lit(fb, 0, 0, 60, 60) > 0)
            assertEquals(lit(fb, 0, 0, 60, 60), lit(fb, 5, 5, 19, 19))
            val big = VFDFrameBuffer(60, 60)
            VFDRowFace.drawBigFace(big, 5, 5, leds, 35)
            assertTrue(lit(big, 0, 0, 60, 60) > 0)
            assertEquals(lit(big, 0, 0, 60, 60), lit(big, 5, 5, 35, 35))
            VFDBandFace.set(BandFaceStyle(kind = BandFaceStyle.Kind.frosted))
            val diffused = VFDFrameBuffer(60, 60)
            VFDRowFace.drawBigFace(diffused, 5, 5, leds, 35)
            assertEquals(lit(diffused, 0, 0, 60, 60), lit(diffused, 5, 5, 35, 35))
        } finally {
            VFDBandFace.set(before)
        }
    }

    @Test
    fun runningLabelShift() {
        assertEquals(0, VFDRowFace.runningShift(0.0, 50))
        assertEquals(18, VFDRowFace.runningShift(1.0, 50))
        assertEquals(4, VFDRowFace.runningShift(3.0, 50))
        assertEquals(0, VFDRowFace.runningShift(1.0, 0))
        assertEquals(0, VFDRowFace.runningShift(Double.NaN, 50))
        val before: Int = VFDRowFace.runningShift(-1.0, 50)
        assertTrue(before in 0 until 50)
        // A real clock (epoch seconds) stays in range too.
        assertTrue(VFDRowFace.runningShift(1.8e9, 73) in 0 until 73)
    }

    // MARK: IMAGINE

    @Test
    fun imagineIntervalSnapsToItsSteps() {
        assertEquals(500.0, VFDImagineScreen.snap(0.0), 0.0)
        assertEquals(500.0, VFDImagineScreen.snap(Double.NaN), 0.0)
        assertEquals(3000.0, VFDImagineScreen.snap(3000.0), 0.0)
        assertEquals(3000.0, VFDImagineScreen.snap(3124.0), 0.0)
        assertEquals(3250.0, VFDImagineScreen.snap(3125.0), 0.0)
        assertEquals(30000.0, VFDImagineScreen.snap(99_999.0), 0.0)
        assertEquals(3000L, VFDImagineScreen.showMilliseconds(Double.NaN))
        assertEquals(0L, VFDImagineScreen.showMilliseconds(-5.0))
        assertEquals(3_600_000L, VFDImagineScreen.showMilliseconds(1e12))
        assertEquals(2750L, VFDImagineScreen.showMilliseconds(2750.9))
    }

    @Test
    fun imagineFactsLine() {
        assertEquals("", VFDImagineScreen.factsLine(""))
        val facts: String = VFDImagineScreen.factsLine(wheel)
        assertTrue(facts, facts.contains(" S · "))
        assertTrue(facts, facts.contains("MOVES") || facts.contains("STEADY"))
        assertTrue(facts, facts.endsWith("BUZZ"))
        // A packet the band would not play gives the engine's verdict, in display case.
        val verdict: String = VFDImagineScreen.factsLine("0000")
        assertTrue(verdict.isNotEmpty())
        assertEquals(VFDW.upper(verdict), verdict)
    }

    @Test
    fun plainLabelDropsTheShowPrefix() {
        assertEquals("Blue wave", VFDTxScreen.plainLabel("Show: Blue wave"))
        assertEquals("Blue wave", VFDTxScreen.plainLabel("Blue wave"))
        assertEquals("", VFDTxScreen.plainLabel("Show: "))
    }

    // MARK: share and import

    @Test
    fun clipboardTextIsOfferedOnlyWhenItIsAnEffectLink() {
        val link: String = EffectLink.encode("Blue wave", wheel)
        assertEquals(link, VFDEffectShare.linkIn("  $link\n"))
        assertNotNull(EffectLink.decode(VFDEffectShare.linkIn("look: $link")))
        assertEquals("", VFDEffectShare.linkIn(""))
        assertEquals("", VFDEffectShare.linkIn("hello there"))
        // Bare hex decodes as a packet, but any clipboard text of hex digits would: not offered.
        assertEquals("", VFDEffectShare.linkIn(wheel))
        assertEquals("", VFDEffectShare.linkIn(EffectLink.prefix + "?hex=zz"))
    }

    // MARK: my silhouette

    @Test
    fun silhouetteSampleSize() {
        assertEquals(1, VFDSilhouetteReader.sampleSize(200, 100))
        assertEquals(1, VFDSilhouetteReader.sampleSize(439, 300))
        assertEquals(2, VFDSilhouetteReader.sampleSize(440, 300))
        assertEquals(16, VFDSilhouetteReader.sampleSize(4000, 3000))
        assertEquals(64, VFDSilhouetteReader.sampleSize(1_000_000, 10))
    }

    @Test
    fun silhouetteFromPixels() {
        // A white disc on black, opaque: the mask is the picture's brightness.
        val w = 110
        val h = 110
        val pixels = IntArray(w * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                val dx: Int = x - 55
                val dy: Int = y - 55
                val inside: Boolean = dx * dx + dy * dy < 30 * 30
                pixels[y * w + x] = if (inside) 0xFFFFFFFF.toInt() else 0xFF000000.toInt()
            }
        }
        val made: VFDSilhouette? = VFDSilhouetteReader.fromPixels(pixels, w, h)
        assertNotNull(made)
        val n: Int = BandFaceRender.size
        assertEquals(n * n, made!!.mask.size)
        assertEquals(n * n * 3, made.colours.size)
        assertEquals(255, made.mask[(n / 2) * n + n / 2])
        assertEquals(0, made.mask[0])
        assertEquals(255, made.colours[((n / 2) * n + n / 2) * 3])
        // A red shape on a clear background: the mask is its alpha, the colours its red.
        for (i in pixels.indices) {
            pixels[i] = if (pixels[i] == 0xFFFFFFFF.toInt()) 0xFFFF0000.toInt() else 0x00000000
        }
        val clear: VFDSilhouette = VFDSilhouetteReader.fromPixels(pixels, w, h)!!
        val mid: Int = (n / 2) * n + n / 2
        assertEquals(255, clear.mask[mid])
        assertEquals(0, clear.mask[0])
        assertEquals(255, clear.colours[mid * 3])
        assertEquals(0, clear.colours[mid * 3 + 1])
        assertNull(VFDSilhouetteReader.fromPixels(IntArray(3), 2, 2))
        assertNull(VFDSilhouetteReader.fromPixels(IntArray(0), 0, 0))
    }
}
