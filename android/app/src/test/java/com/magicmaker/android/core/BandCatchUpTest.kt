package com.magicmaker.android.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

private typealias K = BandShowOptions.Kind

/**
 * Kotlin port of ios/BandBlocksCheck/main.swift sections 17–20 (tune the show, gradients as
 * colours, patterns as cells, a long effect in two parts), with the same packets and the same
 * invariants. (Swift's generator is seeded with its own xorshift; here kotlin.random.Random is,
 * so the effects made differ but every assertion is the same.)
 */
class BandCatchUpTest {

    private fun hx(v: Int): String = "%02X".format(v)

    // 17. Tune the show: the options are honoured, the default changes nothing, and whatever is
    // switched off the generator still returns something the band plays and lights.

    private fun make(o: BandShowOptions, n: Int, seed: Long = 0x1234567887654321L): List<BandShowGenerator.Made> {
        val rng = Random(seed)
        val out = ArrayList<BandShowGenerator.Made>()
        for (i in 0 until n) {
            val made = BandShowGenerator.next(o, rng)
            val v = BandCheck.check(made.hex)
            assertTrue("tuned show ${made.label} ${made.hex}: ${v.headline}", v.plays && v.lit)
            assertNull("tuned show fits: ${made.hex}", HexUtils.legacyAdvertiseRejectReason(made.hex))
            out.add(made)
        }
        return out
    }

    /** Every palette entry the program names in a colour step. */
    private fun paletteUsed(hex: String): List<Int> {
        val loc = BandComposer.locate(hex) ?: return emptyList()
        val out = ArrayList<Int>()
        for (s in BandComposer.steps(hex)) {
            if (s.start < 2 || !BandComposer.isColourStep(s)) continue
            for (f in s.fields) if (f.kind == StepField.Kind.palette) out.add(loc.body[s.start + f.offset].toInt() and 0x1F)
        }
        return out
    }

    private fun nameOf(label: String): String = (label.drop(6).split("·").firstOrNull() ?: "").trim()

    private val all = BandShowOptions.all

    @Test
    fun showOptionsDefaultAllowsEverythingAndChangesNothing() {
        assertTrue("the default allows everything", all.isEverything && all.summary == "Everything")
        // Nothing restricted: exactly what the generator makes without options.
        val r1 = Random(77)
        val r2 = Random(77)
        for (i in 0 until 60) {
            val a = BandShowGenerator.next(r1)
            val b = BandShowGenerator.next(all, r2)
            assertTrue("default options change nothing", a.hex == b.hex && a.label == b.label)
        }
    }

    @Test
    fun showOptionsFlashingListsAreRealAndTheEngineSeesAStrobe() {
        for (id in BandShowOptions.flashingBuiltIns) assertNotNull("flashing built-in $id exists", BandBlocks.builtIn(id))
        for (name in BandShowOptions.flashingRecipes) {
            assertTrue("flashing recipe $name exists", BandBlocks.recipes.any { it.name == name })
        }
        fun saysFlash(name: String): Boolean = BandShowOptions.flashingWords.any { name.lowercase().contains(it) }
        for (b in BandBlocks.builtIns) if (saysFlash(b.name)) {
            assertTrue("${b.name} is listed as flashing", BandShowOptions.isFlashingBuiltIn(b.id))
        }
        for (r in BandBlocks.recipes) if (saysFlash(r.name)) {
            assertTrue("${r.name} is listed as flashing", BandShowOptions.isFlashingRecipe(r.name))
        }
        val strobe = BandComposer.compose(
            BandComposer.Layout.all, listOf(0x1B),
            BandComposer.Motion.custom(byteArrayOf(0xD1.toByte(), 0x3D, 0x07, 0x01, 0xD0.toByte(), 0x37, 0xF0.toByte())), 0,
            BandComposer.Timing(startDelay = 0, hold = 0, speed = 0, fade = 0, repeats = 2), BandComposer.Reach.plain, 1,
        )
        assertTrue("the engine sees the strobe flash", BandShowOptions.flashes(strobe))
        assertFalse("a steady colour does not flash", BandShowOptions.flashes("8301E100E90500250EFBB0"))
        assertFalse("rotating colours do not flash", BandShowOptions.flashes("8301E100E90A00250FB5B2B9B6A430B0"))
    }

    @Test
    fun showWithNoFlashingIsCalmAndStillVaried() {
        val calm = all.copy(noFlashing = true)
        val calmNames = HashSet<String>()
        for (made in make(calm, 300)) {
            assertFalse("no flashing: ${made.label} ${made.hex}", BandShowOptions.flashes(made.hex))
            val name = nameOf(made.label)
            calmNames.add(name)
            for (r in BandShowOptions.flashingRecipes) {
                assertTrue("no flashing left out $r: ${made.label}", name != r && name != "$r + RGB")
            }
            val m = BandComposer.motion(made.hex)
            if (m is BandComposer.Motion.builtIn) {
                assertFalse("no flashing built-in: ${made.label}", BandShowOptions.isFlashingBuiltIn(m.id))
            }
            BandCall.site(made.hex)?.let {
                assertFalse("no flashing call: ${made.label}", BandShowOptions.isFlashingBuiltIn(it.id))
            }
        }
        assertTrue("a calm show is still varied (${calmNames.size})", calmNames.size > 15)
    }

    @Test
    fun showOfOnlyOneKindMakesOnlyThatKind() {
        for (made in make(all.kindsOnly(listOf(K.scenes)), 60)) {
            assertNotNull("only scenes: ${made.label} ${made.hex}", BandScenes.scenes(made.hex))
        }
        for (made in make(all.kindsOnly(listOf(K.steady)), 40)) {
            assertTrue("only steady: ${made.label}", BandComposer.motion(made.hex) == BandComposer.Motion.still)
        }
        for (made in make(all.kindsOnly(listOf(K.arrange)), 40)) {
            val m = BandComposer.motion(made.hex)
            assertTrue("only rotate / shuffle: ${made.label}", m == BandComposer.Motion.rotate || m == BandComposer.Motion.shuffle)
        }
        for (made in make(all.kindsOnly(listOf(K.builtIn)), 80)) {
            assertTrue("only built-ins: ${made.label} ${made.hex}", BandComposer.motion(made.hex) is BandComposer.Motion.builtIn)
            assertTrue("RGB off: ${made.label}", BandComposer.customColours(made.hex).isEmpty())
        }
        for (made in make(all.kindsOnly(listOf(K.recipe)), 80)) {
            val m = BandComposer.motion(made.hex)
            assertTrue("only parameter motions: ${made.label} ${made.hex}",
                m is BandComposer.Motion.custom && BandBlocks.recipes.any { it.bytes.contentEquals(m.raw) })
        }
        for (made in make(all.kindsOnly(listOf(K.knob)), 80)) {
            assertNotNull("only knobs: ${made.label}", BandCall.site(made.hex))
        }
        var anyRGB = 0
        for (made in make(all.kindsOnly(listOf(K.steady, K.rgb)), 80)) {
            if (BandComposer.customColours(made.hex).isNotEmpty()) anyRGB += 1
        }
        assertTrue("RGB shows up when allowed ($anyRGB)", anyRGB > 3)
    }

    @Test
    fun showInOnlyYourColoursNamesAndLightsNoOther() {
        // Only your colours: every colour named is one of them, no RGB, no built-in with its own colours.
        for (pal in listOf(listOf(0x15, 0x04), listOf(0x1B), listOf(0x19), listOf(0x00, 0x08, 0x10, 0x16, 0x19, 0x1C))) {
            val o = all.copy(palette = pal)
            assertTrue("palette kept", o.restrictsColours && o.allowedColours == pal)
            val kindsSeen = HashSet<String>()
            for (made in make(o, 250)) {
                val used = paletteUsed(made.hex)
                assertTrue("only your colours $pal: ${made.label} ${made.hex}", used.isNotEmpty() && used.all { pal.contains(it) })
                assertTrue("no RGB with only your colours: ${made.label}", BandComposer.customColours(made.hex).isEmpty())
                val site = BandCall.site(made.hex)
                val b = if (site == null) null else BandBlocks.builtIn(site.id)
                if (b != null) {
                    assertTrue("no own-colour built-in: ${made.label}",
                        b.usesColours && !BandShowOptions.colourAddingBuiltIns.contains(b.id))
                }
                assertTrue("the band shows no other colour: ${made.label} ${made.hex}", o.staysInColours(made.hex))
                if (pal == listOf(0x15, 0x04)) {
                    val tl = BandFrameGenerator.timeline(made.hex)
                    if (tl != null) {
                        assertTrue("red and blue only: no green anywhere ${made.hex}", tl.main.all { f -> f.leds.all { it.g == 0 } })
                    }
                }
                kindsSeen.add(made.label.drop(6).split("·").firstOrNull() ?: "")
            }
            assertTrue("a show in your colours is still varied (${kindsSeen.size})", kindsSeen.size > 10)
        }
    }

    @Test
    fun showKeepsToTheAllowedSpeedsAndFallsBackToSteady() {
        // How fast.
        for (speeds in listOf(listOf(3), listOf(0), listOf(1, 2))) {
            val o = all.copy(speeds = speeds)
            val seen = HashSet<Int>()
            for (made in make(o, 80)) {
                val sp = BandComposer.timing(made.hex)?.speed ?: -1
                assertTrue("speed $sp not in $speeds: ${made.label}", speeds.contains(sp))
                seen.add(sp)
            }
            assertEquals("every allowed speed is used $speeds", speeds.size, seen.size)
        }
        // Everything switched off, and combinations that leave nothing: steady, in the allowed colours.
        val none = all.kindsOnly(emptyList()).copy(palette = listOf(0x04, 0x15), speeds = listOf(2))
        for (made in make(none, 30)) {
            assertTrue("nothing allowed falls back to steady: ${made.label}", BandComposer.motion(made.hex) == BandComposer.Motion.still)
            assertTrue("fallback keeps colours and speed",
                paletteUsed(made.hex).all { it == 0x04 || it == 0x15 } && BandComposer.timing(made.hex)?.speed == 2)
        }
        val odd = all.kindsOnly(listOf(BandShowOptions.Kind.rgb)).copy(noFlashing = true)
        for (made in make(odd, 20)) {
            assertTrue("RGB alone is steady: ${made.label}", BandComposer.motion(made.hex) == BandComposer.Motion.still)
        }
        val tight = tightOptions()
        for (made in make(tight, 120)) {
            assertTrue("tight options: ${made.label} ${made.hex}",
                !BandShowOptions.flashes(made.hex) && paletteUsed(made.hex).all { it == 0x12 })
        }
    }

    private fun tightOptions(): BandShowOptions {
        return all.kindsOnly(listOf(K.builtIn, K.knob, K.recipe, K.scenes))
            .copy(noFlashing = true, palette = listOf(0x12), speeds = listOf(0))
    }

    @Test
    fun showOptionSwitchesSummaryAndSaving() {
        var o = all.setting(K.scenes, false)
        assertTrue("a kind switches off and on",
            !o.allows(K.scenes) && o.allows(K.steady) && !o.isEverything && o.setting(K.scenes, true) == all)
        o = all.togglingColour(0x15)
        assertTrue("colours toggle",
            o.palette == listOf(0x15) && o.togglingColour(0x04).palette == listOf(0x04, 0x15) && o.togglingColour(0x15) == all)
        assertTrue("only visible colours can be picked", all.togglingColour(0x1D) == all && all.togglingColour(-1) == all)
        o = all.togglingSpeed(0)
        assertTrue("speeds toggle", o.allowedSpeeds == listOf(1, 2, 3) && o.togglingSpeed(0) == all)
        val last = all.copy(speeds = listOf(2))
        assertEquals("the last speed stays on", last, last.togglingSpeed(2))
        val tight = tightOptions()
        assertEquals("options survive saving", tight, BandShowOptions.decode(tight.encode()))
        assertEquals("the default survives saving", all, BandShowOptions.decode(all.encode()))
        // The iPhone app's JSON (key order and spacing differ) reads the same.
        assertEquals(tight, BandShowOptions.decode(
            "{ \"speeds\" : [0], \"palette\":[18],\"noFlashing\":true,\"kinds\":[\"builtIn\",\"knob\",\"recipe\",\"scenes\"] }"))
        assertNull("text that is not options", BandShowOptions.decode("nonsense"))
        assertTrue("summary: ${tight.summary}", tight.summary.contains("no flashing") && tight.summary.contains("1 colour"))
        assertEquals("steady only · no RGB", all.kindsOnly(emptyList()).summary)
        assertEquals("no RGB", all.setting(K.rgb, false).summary)
        assertEquals(listOf("Fast · 50 ms", "Medium · 100 ms", "Slow · 250 ms", "Very slow · 500 ms"), BandShowOptions.speedLabels)
        // Kept across launches through CorePrefs (in memory here).
        val before = CorePrefs.main
        try {
            CorePrefs.main = MemoryKeyValueStore()
            BandShowOptions.resetCache()
            assertEquals("nothing saved is everything", all, BandShowOptions.load())
            BandShowOptions.save(tight)
            assertEquals(tight, BandShowOptions.load())
            BandShowOptions.resetCache()
            assertEquals("read back from the store", tight, BandShowOptions.load())
            assertEquals(tight.encode(), CorePrefs.main.getString(BandShowOptions.key))
        } finally {
            CorePrefs.main = before
            BandShowOptions.resetCache()
        }
    }

    // 18. Gradients as colours: your gradient A / B read back from the engine's parameters, set
    // through one `29` step that never grows, and every selector value has its colours.
    @Test
    fun gradientsReadBackSetThroughOneStepAndEverySelectorHasColours() {
        val travelling = BandBlocks.looks.firstOrNull { it.name == "Your gradient, travelling" }?.hex ?: ""
        assertEquals("the look's gradient A", listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.gradient(travelling, 0))
        assertEquals("selector FF shows gradient A", listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.gradientColours(travelling, 0xFF))
        assertEquals("an unset gradient is five 'off' entries", List(5) { 0x1D }, BandComposer.gradient("8301E90500250EFBB0", 0))
        assertTrue("no such gradient",
            BandComposer.gradient("8301E90500250EFBB0", 2).isEmpty() && BandComposer.gradient("83", 0).isEmpty())
        for (base in listOf("8301E90900250FB5B2B9B6A4B0", "8301E90500250EFBB0", "8301E90500254897B0", "8301E90600250F5B55B0",
            travelling, "8301CC0400010080E100E90700250EE848A2B0")) {
            for (which in 0 until 2) {
                val first = if (which == 0) 0x1A else 0x1F
                var hex = base
                val sizes = ArrayList<Int>()
                for (cols in listOf(listOf(0x04, 0x15, 0x19, 0x12, 0x08), listOf(0x16, 0x00, 0x1D, 0x1C, 0x0A),
                    listOf(0x15, 0x04, 0x19), listOf(0x02), listOf(0x1B, 0x15, 0x04, 0x12, 0x19))) {
                    val e = BandComposer.settingGradient(hex, which, cols)
                    assertNotNull("gradient nil $base $which $cols", e)
                    e!!
                    assertEquals("gradient $which reads back $cols in $e", cols, BandComposer.gradient(e, which))
                    val loc = BandComposer.locate(e)
                    val p = if (loc == null) null else BandEngine.parameters(loc.body)
                    assertNotNull("gradient packet not read: $e", p)
                    assertEquals("the engine's parameters hold gradient $which: $e", cols, p!!.toList().subList(first, first + cols.size))
                    if (HexUtils.legacyAdvertiseRejectReason(e) == null) {
                        assertEquals("still plays with a gradient: $e", BandCheck.check(base).plays, BandCheck.check(e).plays)
                    }
                    assertEquals("selector shows it", cols, BandComposer.gradientColours(e, if (which == 0) 0xFF else 0xFE))
                    // The other gradient, the colours and the buzz are untouched.
                    assertEquals("the other gradient stays", BandComposer.gradient(hex, 1 - which), BandComposer.gradient(e, 1 - which))
                    assertTrue("colours and buzz stay",
                        BandComposer.colours(e)?.colours == BandComposer.colours(base)?.colours && BandComposer.buzz(e) == BandComposer.buzz(base))
                    sizes.add(e.length)
                    hex = e
                }
                // Same number of colours: the packet does not grow.
                val again = BandComposer.settingGradient(hex, which, listOf(0x01, 0x02, 0x03, 0x04, 0x05))
                assertNotNull("gradient again nil", again)
                again!!
                assertTrue("setting a gradient twice does not grow the packet",
                    again.length == hex.length && again.length == sizes[0] && sizes[1] == sizes[0])
                val extra = if (base == travelling && which == 0) 0 else 1
                assertEquals("one 29 step per gradient: $again",
                    BandComposer.steps(base).count { it.title == "Gradient palette" } + extra,
                    BandComposer.steps(again).count { it.title == "Gradient palette" })
            }
        }
        // Both in one packet, and using it: gradient 1 reads your gradient A and the LEDs show its colours.
        val a = BandComposer.settingGradient("8301E100E90500250EFBB0", 0, List(5) { 0x15 })
        val b = if (a == null) null else BandComposer.settingGradient(a, 1, listOf(0x04, 0x12))
        assertNotNull("two gradients nil", b)
        b!!
        assertTrue("A and B together: $b",
            BandComposer.gradient(b, 0) == List(5) { 0x15 } && BandComposer.gradient(b, 1) == listOf(0x04, 0x12))
        val sel = BandMotion.setting(b, 0x0E, 0xFF)
        val s1 = if (sel == null) null else BandMotion.setting(sel, 0x10, 0x0C)
        val tl = if (s1 == null) null else BandFrameGenerator.timeline(s1)
        val red = BandEngine.paletteColour(0x15)
        assertTrue("gradient use nil", tl != null && red != null)
        assertEquals("the centre LED shows gradient A's colour: $s1", red, tl!!.main.firstOrNull()?.leds?.firstOrNull())
        assertTrue("bad gradients refused",
            BandComposer.settingGradient("8301E90500250EFBB0", 0, emptyList()) == null &&
                BandComposer.settingGradient("8301E90500250EFBB0", 0, listOf(1, 2, 3, 4, 5, 6)) == null &&
                BandComposer.settingGradient("8301E90500250EFBB0", 0, listOf(0x1E)) == null &&
                BandComposer.settingGradient("8301E90500250EFBB0", 2, listOf(1)) == null)
        // Selectors: every option of parameter 0E has colours.
        for (o in BandParams.options(0x0E)) {
            if (o.value == 0x7F) {
                assertNull("the RGB gradient is not palette entries", BandComposer.gradientColours(travelling, o.value))
                continue
            }
            val cols = BandComposer.gradientColours(travelling, o.value) ?: emptyList()
            assertTrue("selector ${o.label} has colours", cols.isNotEmpty() && cols.all { it in 0..0x1D })
            if (o.value and 0x80 != 0 && o.value < 0xFE) {
                assertEquals("built-in gradient ${o.value and 0x7F}", BandEngine.builtInGradient(o.value and 0x7F) ?: emptyList<Int>(), cols)
            }
        }
        assertEquals("the whole palette is 30 entries", 30, BandComposer.gradientColours(travelling, 0x00)?.size)
        assertEquals("the RGB gradient has three colours until set", 3, BandComposer.rgbGradient("8301E90500250EFBB0").size)
        val rgbG = BandComposer.rgbGradient("8301E90C00250EFB2806FF000000FF00")
        assertTrue("an RGB gradient reads back: $rgbG",
            rgbG.size == 2 && rgbG.first() == listOf(0xFF, 0, 0) && rgbG.last() == listOf(0, 0xFF, 0))
    }

    // 19. Patterns as cells: a bit pattern reads as on/off steps in the engine's bit order, toggling
    // a cell flips exactly that step of what the band plays, and a value list sets one level.
    @Test
    fun patternsReadAsCellsAndToggleExactlyOneStep() {
        val t = BandComposer.Timing(startDelay = 0, hold = 0, speed = 1, fade = 0, repeats = 1)
        fun lit(hex: String): List<Boolean> =
            BandFrameGenerator.timeline(hex)?.main?.map { f -> f.leds.any { !it.isOff } } ?: emptyList()
        fun custom(vararg b: Int): BandComposer.Motion = BandComposer.Motion.custom(ByteArray(b.size) { b[it].toByte() })
        val flash = BandBlocks.recipes.firstOrNull { it.name == "Flash pattern" }
        assertNotNull("no Flash pattern recipe", flash)
        // 8 steps over 0.8 s, 100 ms frames: frame j shows step j % 8.
        val base = BandComposer.compose(BandComposer.Layout.all, listOf(0x15), BandComposer.Motion.custom(flash!!.bytes), 2, t,
            BandComposer.Reach.plain, 1)
        val bits = BandPattern.bits(base, 0)
        assertEquals("Flash pattern is AA", listOf(true, false, true, false, true, false, true, false), bits)
        val before = lit(base)
        assertTrue("the band plays the pattern step by step", before.size == 30 && (0 until 30).all { before[it] == bits[it % 8] })
        for (step in 0 until 8) {
            val e = BandPattern.togglingBit(base, 0, step)
            assertNotNull("toggle nil $step", e)
            e!!
            val want = bits.toMutableList()
            want[step] = !want[step]
            assertEquals("cell $step flipped", want, BandPattern.bits(e, 0))
            val after = lit(e)
            assertTrue("toggling cell $step flips exactly that step: $e",
                after.size == 30 && (0 until 30).all { after[it] == (if (it % 8 == step) !before[it] else before[it]) })
            assertTrue("a knob's pattern byte is edited in place: $e", e.length == base.length && BandComposer.buzz(e) == 2)
            assertEquals("toggling twice is back where it was", base, BandPattern.togglingBit(e, 0, step))
        }
        assertTrue("no such cell", BandPattern.togglingBit(base, 0, 8) == null && BandPattern.togglingBit(base, 0, -1) == null &&
            BandPattern.togglingBit(base, 2, 0) == null)
        // A plain program: brightness follows bit pattern 1 (16 steps over 1.6 s), cells written as D0 steps.
        var own = BandComposer.compose(BandComposer.Layout.all, listOf(0x04), custom(0xD0, 0x37, 0xE8, 0xD0, 0x51, 0x08), 0, t,
            BandComposer.Reach.plain, 1)
        assertTrue("an empty pattern is dark", BandPattern.bits(own, 0) == List(16) { false } && !lit(own).contains(true))
        val want = MutableList(16) { false }
        for (step in listOf(0, 3, 8, 9, 15)) {
            val e = BandPattern.togglingBit(own, 0, step)
            assertNotNull("own toggle nil $step", e)
            want[step] = true
            own = e!!
            assertEquals("own pattern after $step", want, BandPattern.bits(own, 0))
            val now = lit(own)
            assertTrue("the band plays the edited pattern: $own", now.size == 30 && (0 until 30).all { now[it] == want[it % 16] })
        }
        val grown = own.length
        val e1 = BandPattern.togglingBit(own, 0, 1)
        val f1 = if (e1 == null) null else BandPattern.togglingBit(e1, 0, 2)
        assertNotNull("own toggle again nil", f1)
        assertEquals("more cells in a byte already written do not grow the packet", grown, f1!!.length)
        // The second pattern has its own bytes: editing it leaves the first alone.
        val e2 = BandPattern.togglingBit(own, 1, 5)
        assertNotNull("pattern 2 toggle nil", e2)
        assertTrue("pattern 2 is separate",
            BandPattern.bits(e2!!, 0) == want && BandPattern.bits(e2, 1)[5] && BandPattern.bits(e2, 1).count { it } == 1)
        // The pieces: bit order, where a step lives, what is editable.
        val idle = BandEngine.defaultParameters
        assertTrue("first step is the top bit",
            BandPattern.bitMask(0) == 0x80 && BandPattern.bitMask(7) == 0x01 && BandPattern.bitMask(8) == 0x80)
        assertTrue("pattern 1 lives at 28",
            BandPattern.length(idle, 0) == 16 && BandPattern.dataParam(idle, 0, 0) == 0x28 && BandPattern.dataParam(idle, 0, 8) == 0x29)
        assertTrue("the other pointers",
            BandPattern.dataParam(idle, 1, 0) == 0x2A && BandPattern.dataParam(idle, 2, 1) == 0x25 && BandPattern.dataParam(idle, 3, 0) == 0x28)
        assertTrue("only the free pattern bytes are editable", BandPattern.editable(idle, 0, 47) && !BandPattern.editable(idle, 0, 48))
        assertTrue("the sequence's parameters",
            BandPattern.driver(0) == 0x68 && BandPattern.driver(3) == 0x6E && BandPattern.speedParam(2) == 0x53 && BandPattern.lengthParam(1) == 0x0B)
        assertEquals(listOf("Bit pattern 1", "Bit pattern 2", "Value list 1", "Value list 2"), BandPattern.names)
        assertTrue(BandPattern.isBits(0) && BandPattern.isBits(1) && !BandPattern.isBits(2) && BandPattern.pointerParam(3) == 0x09)
        // Value list 1: four levels, brightness follows it in hard steps (4 steps over 0.8 s).
        var list = BandComposer.compose(BandComposer.Layout.all, listOf(0x1B), custom(0xD0, 0x37, 0xEC, 0xD0, 0x53, 0x04), 0, t,
            BandComposer.Reach.plain, 1)
        assertEquals("an empty value list", listOf(0, 0, 0, 0), BandPattern.values(list, 2))
        for ((step, v) in listOf(0 to 0xFF, 2 to 0x40, 3 to 0x80)) {
            val e = BandPattern.settingValue(list, 2, step, v)
            assertNotNull("value nil $step", e)
            list = e!!
            assertEquals("value $step = $v", v, BandPattern.values(list, 2)[step])
        }
        assertEquals("the value list", listOf(0xFF, 0, 0x40, 0x80), BandPattern.values(list, 2))
        val lv = BandFrameGenerator.timeline(list)?.main?.map { it.leds[0].r } ?: emptyList()
        // 200 ms a step, 100 ms frames: two frames per level.
        assertTrue("the band plays the levels: ${lv.take(10)}",
            lv.size == 30 && lv[0] == lv[1] && lv[2] == 0 && lv[3] == 0 && lv[0] > lv[6] && lv[6] > lv[4] && lv[4] > 0 && lv[8] == lv[0])
        assertTrue("bits and values keep apart",
            BandPattern.settingValue(list, 2, 4, 1) == null && BandPattern.settingValue(list, 0, 0, 1) == null &&
                BandPattern.values(list, 0).isEmpty() && BandPattern.bits(list, 2).isEmpty())
    }

    // 20. A long effect in two parts: the first stored on the band, the packet calling it and running
    // the rest plays exactly what the whole program would, and never touches what the app remembers.
    @Test
    fun longEffectSplitsInTwoPartsThatPlayLikeTheWhole() {
        BandStored.remember(0x60, null)
        fun prog(hex: String): List<Int> =
            (BandComposer.locate(hex)?.body ?: ByteArray(0)).drop(2).map { it.toInt() and 0xFF }
        fun ints(b: ByteArray): List<Int> = b.map { it.toInt() and 0xFF }
        var splitCount = 0
        var tooLong = 0
        var nowFits = 0
        var compared = 0
        var overflowing = 0
        fun verify(hex: String, what: String) {
            val parts = BandStored.split(hex) ?: return
            splitCount += 1
            val whole = BandComposer.locate(hex)
            val call = BandComposer.locate(parts.call)
            assertTrue("$what: no effect", whole != null && call != null)
            whole!!; call!!
            val wb = ints(whole.body)
            val cb = ints(call.body)
            val store = ints(parts.store)
            assertEquals("$what: part 1 is 17 bytes", BandStored.size, store.size)
            // Part 1 + part 2 are the program, cut at a step boundary; header, guard, wake record and buzz stay.
            val rest = cb.drop(4)
            assertTrue("$what: part 2 calls Stored 1 first: ${parts.call}", cb.size >= 5 && cb[2] == 0x48 && cb[3] == 0x60)
            val original = prog(hex)
            val first = original.take(maxOf(0, original.size - rest.size))
            assertTrue("$what: the two parts are the program: ${parts.call}",
                first.isNotEmpty() && first.size <= 17 && rest.isNotEmpty() && first + rest == original &&
                    store == first + List(17 - minOf(17, first.size)) { 0 })
            assertTrue("$what: cut at a step boundary", BandComposer.steps(hex).any { it.start == 2 + first.size })
            assertTrue("$what: part 2 fits the band's program slot", cb.size - 2 <= BandStored.slotBytes)
            assertTrue("$what: timing, buzz, guard and range stay",
                cb.take(2) == wb.take(2) && BandComposer.buzz(parts.call) == BandComposer.buzz(hex) &&
                    BandComposer.channel(parts.call) == BandComposer.channel(hex) &&
                    BandComposer.rangeDbm(parts.call) == BandComposer.rangeDbm(hex))
            // Not stored yet: the band cannot play part 2.
            assertFalse("$what: part 2 alone does not play", BandCheck.check(parts.call).plays)
            assertNull("$what: splitting stores nothing", BandStored.known(0x60))
            // Stored: part 2 plays exactly the original's timeline (the original run directly through
            // the engine). A program over 21 bytes overflows the band's program slot and has no
            // trustworthy frames of its own: there the engine must end in the same state.
            BandStored.remember(0x60, parts.store)
            val a = BandFrameGenerator.timeline(whole.body)
            val b = BandFrameGenerator.timeline(parts.call)
            if (original.size <= BandStored.slotBytes) {
                compared += 1
                assertTrue("$what: the two parts play like the whole $hex -> ${parts.call}", a != null && a == b)
                assertFalse("$what: fits the slot", BandStored.overflowsSlot(hex))
            } else {
                overflowing += 1
                assertTrue("$what: part 2 plays ${parts.call}", b != null && BandStored.overflowsSlot(hex))
            }
            assertTrue("$what: the engine ends in the same state",
                BandEngine.parameters(whole.body)?.toList() == BandEngine.parameters(call.body)?.toList())
            BandStored.remember(0x60, null)
            val v = BandStored.check(parts.call, 0x60, parts.store)
            if (HexUtils.legacyAdvertiseRejectReason(parts.call) == null) {
                val lit = (b?.main ?: emptyList()).any { f -> f.leds.any { !it.isOff } } ||
                    (b?.fade ?: emptyList()).any { f -> f.leds.any { !it.isOff } }
                assertTrue("$what: the verdict assumes part 1: ${v.headline}", v.plays && v.lit == lit)
            } else {
                assertFalse("$what: a part 2 too long to send is called out", v.plays)
            }
            assertNull("$what: the verdict stores nothing", BandStored.known(0x60))
            val storeHex = BandStored.storePacket(parts.store, 0x60, parts.call)
            assertNotNull("$what: no store packet", storeHex)
            storeHex!!
            assertTrue("$what: the store packet fits and plays nothing",
                HexUtils.legacyAdvertiseRejectReason(storeHex) == null && !BandCheck.check(storeHex).plays)
            assertTrue("$what: the two packets carry different guards",
                BandComposer.channel(storeHex) != BandComposer.channel(parts.call) || BandComposer.channel(parts.call) == 0)
            assertTrue("$what: the store packet carries part 1",
                prog(storeHex).drop(3) == store && prog(storeHex).take(3) == listOf(0x14, 0x01, 0x60))
            if (HexUtils.legacyAdvertiseRejectReason(hex) != null) {
                tooLong += 1
                if (HexUtils.legacyAdvertiseRejectReason(parts.call) == null) nowFits += 1
            }
            assertNull("$what: no refusal for a split packet", BandStored.splitRefusal(hex))
        }
        fun bytes(vararg b: Int): ByteArray = ByteArray(b.size) { b[it].toByte() }
        // Every starting look, and every look with motions and steps added until it is long.
        for (look in BandBlocks.looks) {
            verify(look.hex, "look ${look.name}")
            for (r in BandBlocks.recipes) {
                val e = BandComposer.settingMotion(look.hex, BandComposer.Motion.custom(r.bytes)) ?: continue
                verify(e, "look ${look.name} + ${r.name}")
                var long: String = e
                for (extra in listOf(bytes(0xD0, 0x4E, 0x20), bytes(0xD1, 0x41, 0x02, 0x08), bytes(0xD0, 0x38, 0xF2),
                    bytes(0x29, 0x03, 0x15, 0x04, 0x19), bytes(0xD0, 0x65, 0x0A))) {
                    val more = BandComposer.appendingStep(long, extra) ?: break
                    long = more
                    verify(long, "look ${look.name} + ${r.name} + ${extra.size} more")
                }
            }
            for (b in BandBlocks.builtIns) {
                if (!b.featured) continue
                val e = BandComposer.settingMotion(look.hex, BandComposer.Motion.builtIn(b.id)) ?: continue
                val more = BandComposer.appendingStep(e, bytes(0xD0, 0x4E, 0x18)) ?: continue
                val wide = BandComposer.settingReach(more, BandComposer.Reach.everyone) ?: continue
                verify(wide, "look ${look.name} + ${b.name}")
            }
        }
        assertTrue("many programs split ($splitCount)", splitCount > 300)
        assertTrue("frames compared for $compared programs, state for $overflowing that overflow the slot",
            compared > 300 && overflowing > 20)
        assertTrue("programs too long for one packet split into two that fit ($nowFits of $tooLong)",
            tooLong > 20 && nowFits * 10 >= tooLong * 9)
        // A program too long to broadcast in one packet, in the Lab's usual framing.
        val big = "8301CC0400010080E100E91A00252905151219160448A1D00EFFD14DF419D146060FD04E20B1"
        assertTrue("the long packet cannot be sent whole",
            HexUtils.legacyAdvertiseRejectReason(big) != null && !BandCheck.check(big).plays)
        val parts = BandStored.split(big)
        assertNotNull("the long packet does not split", parts)
        parts!!
        assertEquals("part 1 is the longest that fits",
            listOf(0x29, 0x05, 0x15, 0x12, 0x19, 0x16, 0x04, 0x48, 0xA1, 0xD0, 0x0E, 0xFF, 0xD1, 0x4D, 0xF4, 0x19, 0x00),
            ints(parts.store))
        assertEquals("part 2", "8301CC0400010080E100E90C00254860D146060FD04E20B1", parts.call)
        val v = BandStored.check(parts.call, 0x60, parts.store)
        assertTrue("part 2 plays once part 1 is stored: ${v.headline}", v.plays && v.lit && v.moves && v.buzzes)
        assertTrue("the whole overflows the band's slot, part 2 does not",
            BandStored.overflowsSlot(big) && !BandStored.overflowsSlot(parts.call))
        // Programs that wait are not split, and say why.
        for (op in listOf(listOf(0xF5), listOf(0x44, 0x03), listOf(0x45, 0x03), listOf(0x46, 0x80), listOf(0x47, 0x80))) {
            assertTrue("${hx(op[0])} waits", BandStored.isWait(op[0]))
            val motion = bytes(0x30) + ByteArray(op.size) { op[it].toByte() } + bytes(0x0E, 0xE4)
            val hex = BandComposer.compose(BandComposer.Layout.five, listOf(1, 2, 3, 4, 5), BandComposer.Motion.custom(motion), 0,
                BandComposer.Timing(startDelay = 0, hold = 0, speed = 1, fade = 1, repeats = 2), BandComposer.Reach.plain, 1)
            assertNull("a program with a wait is not split: $hex", BandStored.split(hex))
            assertTrue("and says why: ${BandStored.splitRefusal(hex)}", (BandStored.splitRefusal(hex) ?: "").contains("wait"))
        }
        val seq = BandScenes.starting("8301E100E90900250FB5B2B9B6A4B0")
        assertNotNull("no sequence", seq)
        assertNull("a scene sequence is not split", BandStored.split(seq!!))
        assertTrue("ordinary steps do not wait",
            !BandStored.isWait(0x48) && !BandStored.isWait(0x0E) && !BandStored.isWait(0xD0) && !BandStored.isWait(0x43))
        // One step, nothing, a test in front, a call of Stored 1 itself: no split.
        assertTrue("nothing to split", BandStored.split("8301E100E90500250EFBB0") == null &&
            BandStored.split("8301CC03000100") == null && BandStored.split("") == null)
        assertEquals("There is no program to split.", BandStored.splitRefusal(""))
        assertNull("a program that already calls Stored 1 is not split", BandStored.split("8301E100E90A0025486030D04E20B0"))
        BandStored.split("8301E100E90D00258983510EF1D04E2030B0")?.let {
            assertTrue("a test never goes into the stored part", ints(it.store).take(3) != listOf(0x89, 0x83, 0x51))
        }
        assertTrue("nothing left stored", BandStored.known(0x60) == null && BandEngine.storedEffects().isEmpty())
    }
}
