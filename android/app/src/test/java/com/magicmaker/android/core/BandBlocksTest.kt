package com.magicmaker.android.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Checks the Lab's building blocks (BandBlocks / BandComposer / BandCheck) with the band engine:
 * every starting look, every colour layout x motion, every addable step and every field edit must
 * give a packet the band plays, with the record length right. Kotlin port of ios/BandBlocksCheck/
 * main.swift; asserts the same invariants.
 *
 * Note: these assertions depend on BandEngine / BandFrameGenerator (BandCheck draws its verdict from
 * the firmware's own frames), so they turn green only once the engine lands.
 */
class BandBlocksTest {

    private fun canon(hex: String): String = HexUtils.canonicalHex(hex)

    // 1. Starting looks: played, lit, and the decoder covers the body exactly.
    @Test
    fun startingLooksPlayLitAndTileTheBody() {
        for (look in BandBlocks.looks) {
            val c = BandCheck.check(look.hex)
            val meantDark = look.name.lowercase().contains("off")   // "lights off" effects
            assertTrue("look ${look.name} ${look.hex}: ${c.headline}", c.plays && (c.lit || meantDark))
            val loc = BandComposer.locate(look.hex)
            assertNotNull("look ${look.name}: no effect", loc)
            loc!!
            val steps = BandComposer.steps(look.hex)
            var at = 0
            for (s in steps) {
                assertEquals("look ${look.name}: step at ${s.start}, expected $at", at, s.start)
                at += s.length
            }
            assertEquals("look ${look.name}: steps cover $at of ${loc.bodyLength}", loc.bodyLength, at)
            // Setting every field to its own value changes nothing.
            for (s in steps) {
                for (f in s.fields) {
                    val v = BandComposer.value(look.hex, s, f)
                    assertNotNull("no value ${s.title}.${f.label}", v)
                    v!!
                    val again = BandComposer.setting(look.hex, s, f, v)
                    val b1zero = s.start == 1 && (loc.body[1].toInt() and 0xFF) == 0
                    if (!b1zero) {
                        assertEquals("look ${look.name}: ${s.title}.${f.label} identity gave $again",
                            canon(look.hex), again)
                    }
                    // Every offered option still gives a packet the band reads.
                    for (o in BandComposer.options(f)) {
                        val e = BandComposer.setting(look.hex, s, f, o.value)
                        assertNotNull("option nil", e)
                        e!!
                        val ce = BandCheck.check(e)
                        assertTrue("look ${look.name}: ${s.title}.${f.label}=${o.label} -> $e: ${ce.headline}", ce.plays)
                    }
                }
            }
        }
    }

    // 2. Every layout x motion composes into a lit effect; the simple view reads back what was set.
    @Test
    fun everyLayoutTimesMotionComposesLitAndReadsBack() {
        val t = BandComposer.Timing(startDelay = 0, hold = 0, speed = 0, fade = 2, repeats = 5)
        val palettes = mapOf(
            BandComposer.Layout.all to listOf(0x15),
            BandComposer.Layout.centreRing to listOf(0x0F, 0x19),
            BandComposer.Layout.five to listOf(0x15, 0x19, 0x04, 0x12, 0x1C),
            BandComposer.Layout.none to emptyList(),
        )
        for (layout in BandComposer.Layout.values()) {
            for (m in BandBlocks.motions) {
                val mm = m.motion
                if (layout == BandComposer.Layout.none && mm is BandComposer.Motion.builtIn &&
                    BandBlocks.builtIn(mm.id)?.usesColours == true
                ) {
                    continue
                }
                if (layout == BandComposer.Layout.none &&
                    (mm == BandComposer.Motion.still || mm == BandComposer.Motion.rotate || mm == BandComposer.Motion.shuffle)
                ) {
                    continue
                }
                if (layout == BandComposer.Layout.none && mm is BandComposer.Motion.custom) continue
                val hex = BandComposer.compose(
                    layout = layout, colours = palettes[layout]!!, motion = mm, buzz = 3, timing = t,
                    reach = BandComposer.Reach.everyone, channel = 1,
                )
                val c = BandCheck.check(hex)
                // The longest recipes with five colours, a wake record and a channel run past one
                // advertisement; that is reported to the person, never built silently.
                if (c.headline.contains("Too long")) continue
                assertTrue("${layout.rawValue} + ${m.name}: $hex: ${c.headline}", c.plays && c.lit)
                assertEquals("${layout.rawValue} + ${m.name}: motion reads back ${BandComposer.motion(hex)}",
                    mm, BandComposer.motion(hex))
                assertEquals("buzz reads back", 3, BandComposer.buzz(hex))
                assertEquals("timing reads back", t, BandComposer.timing(hex))
                assertTrue("reach/channel read back",
                    BandComposer.reach(hex) == BandComposer.Reach.everyone && BandComposer.channel(hex) == 1)
                if (layout != BandComposer.Layout.none) {
                    val cur = BandComposer.colours(hex)
                    assertTrue("${layout.rawValue} + ${m.name}: colours read back ${cur?.colours}",
                        cur?.layout == layout && cur?.colours == palettes[layout]!!)
                }
            }
        }
    }

    // 3. Simple edits on a recorded park effect keep it playable and keep the rest byte-for-byte.
    @Test
    fun simpleEditsRoundTripAndKeepTheRest() {
        for (look in BandBlocks.looks) {
            val h = canon(look.hex)
            for (r in BandComposer.Reach.values()) {
                val e = BandComposer.settingReach(h, r)
                assertNotNull("reach nil", e)
                e!!
                assertEquals("${look.name}: reach ${r.rawValue} reads ${BandComposer.reach(e).rawValue}",
                    r, BandComposer.reach(e))
                assertTrue("${look.name}: reach changed the effect",
                    BandComposer.locate(e)?.body.contentEqualsNullable(BandComposer.locate(h)?.body))
            }
            for (ch in 0..3) {
                val e = BandComposer.settingChannel(h, ch)
                assertNotNull("channel nil", e)
                e!!
                assertEquals("${look.name}: channel $ch", ch, BandComposer.channel(e))
            }
            BandComposer.settingBuzz(h, 5)?.let { e ->
                assertTrue("${look.name}: buzz 5 -> $e", BandComposer.buzz(e) == 5 && BandCheck.check(e).plays)
            }
            val cur = BandComposer.colours(h)
            val layout = cur?.layout
            if (cur != null && layout != null) {
                val swapped = cur.colours.map { ((it + 3) and 0x1F) % 0x1C }
                BandComposer.settingColours(h, layout, swapped)?.let { e ->
                    assertTrue("${look.name}: colours -> $e",
                        BandComposer.colours(e)?.colours == swapped && BandCheck.check(e).plays)
                    assertEquals("${look.name}: colour edit changed the size", h.length, e.length)
                }
            }
            for (add in BandBlocks.addableSteps) {
                BandComposer.appendingStep(h, add.bytes)?.let { e ->
                    val c = BandCheck.check(e)
                    // Adding can run past one advertisement; that is reported, never silently built.
                    assertTrue("${look.name} + ${add.name} -> $e: ${c.headline}",
                        c.plays || c.headline.contains("Too long") || c.headline.contains("too long"))
                    val st = BandComposer.steps(e)
                    val wanted = HexUtils.bytesToHex(add.bytes).uppercase()
                    val added = st.lastOrNull { it.hex == wanted }
                    if (added != null) {
                        BandComposer.removingStep(e, added)?.let { back ->
                            assertEquals("${look.name}: add+remove ${add.name} gave $back", h, back)
                        }
                    }
                }
            }
        }
    }

    // 4. The verdict catches the usual duds.
    @Test
    fun verdictCatchesDuds() {
        assertFalse("empty program should not play", BandCheck.check("8301E90200").plays)
        assertFalse("cut-short record should not play", BandCheck.check("8301E905002E0EF5").plays)
        assertFalse("palette 1D is off: dark", BandCheck.check("8301E905002E0EFDB0").lit)
        assertFalse("ping only: no effect", BandCheck.check("8301CC03000100").plays)
    }

    // 5. Every band control: its template parses, the decoder covers its bytes, and a control that
    //    lights on its own, dropped after a solid colour, gives a packet the band plays and lights.
    @Test
    fun everyControlParsesAndSelfLightsAfterAColour() {
        val header = byteArrayOf(0x00, 0x25)
        val colour = byteArrayOf(0x0E, 0xFB.toByte())
        for (ctl in BandControls.all) {
            val body = header + colour + ctl.bytes + byteArrayOf(0xB0.toByte())
            val hex = "8301E9" + "%02X".format(body.size) + HexUtils.bytesToHex(body).uppercase()
            val steps = BandProgramDecoder.explain(body)
            var covered = 0
            for (s in steps) covered += s.length
            assertEquals("control ${ctl.name}: decoder covers $covered of ${body.size}", body.size, covered)
            if (ctl.lightsOnItsOwn) {
                val c = BandCheck.check(hex)
                assertTrue("control ${ctl.name} $hex: ${c.headline}", c.plays && c.lit)
            }
            // Round-trip: inserting the template then removing it returns the base.
            val base = "8301E90400250EFBB0"
            BandComposer.appendingStep(base, ctl.bytes)?.let { added ->
                val addedSteps = BandComposer.steps(added)
                val step = addedSteps.firstOrNull { it.hex == ctl.hex }
                if (step != null) {
                    BandComposer.removingStep(added, step)?.let { back ->
                        assertEquals("control ${ctl.name}: add+remove gave $back", base, back)
                    }
                }
            }
        }
        // Every family has at least one control.
        for (f in BandControl.Family.values()) {
            assertTrue("family ${f.rawValue} is empty", BandControls.inFamily(f).isNotEmpty())
        }
    }

    // 6. Parameters: every one is named once; setting any parameter through BandMotion reads back.
    @Test
    fun everyParameterIsNamedOnceAndSetsThroughBandMotion() {
        val seen = HashSet<Int>()
        for (p in BandParams.all) assertTrue("parameter ${p.code} listed twice", seen.add(p.id))
        val base = "8301E90900250FB5B2B9B6A4B0"
        for (p in BandParams.all) {
            if (p.group == BandParam.Group.internalState || p.group == BandParam.Group.slots) continue
            for (o in BandParams.options(p.id).take(40)) {
                val e = BandMotion.setting(base, p.id, o.value)
                assertNotNull("set ${p.name}=${o.label} gave nil", e)
                e!!
                assertEquals("set ${p.name}=${o.label} reads ${BandMotion.value(e, p.id)}", o.value, BandMotion.value(e, p.id))
                assertTrue("no text", BandParams.valueText(p.id, o.value).isNotEmpty())
            }
        }
        // Setting the same parameter twice edits in place (the packet does not grow).
        val a1 = BandMotion.setting(base, 0x37, 0xF0)
        val a2 = a1?.let { BandMotion.setting(it, 0x37, 0x40) }
        if (a1 != null && a2 != null) {
            assertEquals("second set of a parameter grew the packet", a1.length, a2.length)
        }
        assertTrue("crossfade facts",
            BandMotion.facts("8301E91100480F555958F44882D146040FD0650AB3").any { it.param == 0x64 && it.text.contains("Oscillator 3") })
    }

    // 7. The wake record and the repeat guard.
    @Test
    fun wakeRecordAndRepeatGuard() {
        val base = "8301E90900250FB5B2B9B6A4B0"
        assertEquals("no wake record: no range", null, BandComposer.rangeDbm(base))
        val baseBody = BandComposer.locate(base)!!.body
        for (o in BandComposer.rangeOptions) {
            val e = BandComposer.settingRange(base, o.dbm)
            assertNotNull("range nil", e)
            e!!
            assertEquals("range ${o.dbm} in $e", o.dbm, BandComposer.rangeDbm(e))
            assertTrue("range changed the effect", BandComposer.locate(e)?.body.contentEqualsNullable(baseBody))
            for (f in BandComposer.WakeField.values()) {
                for (opt in f.options) {
                    val w = BandComposer.settingWake(e, f, opt.value)
                    assertNotNull("wake nil", w)
                    w!!
                    assertEquals("wake ${f.rawValue}=${opt.value} in $w", opt.value, BandComposer.wakeValue(w, f))
                    assertEquals("wake ${f.rawValue}=${opt.value} kept the range in $w", o.dbm, BandComposer.rangeDbm(w))
                }
            }
            assertEquals("removing the wake record restores the packet", base, BandComposer.settingRange(e, null))
        }
        assertEquals("CC03 before E1 reads -31", -31, BandComposer.rangeDbm("8301CC03000100E100E90500250EFBB0"))
        assertEquals("CC03 before E9 reads -23", -23, BandComposer.rangeDbm("8301CC03000100E90500250EFBB0"))
        assertEquals("CC04 80 reads -90", -90, BandComposer.rangeDbm("8301CC0400010080E90500250EFBB0"))
        for (ch in 0..4) {
            val e = BandComposer.settingChannel(base, ch) ?: ""
            assertEquals("guard $ch", ch, BandComposer.channel(e))
        }
        val g = "8301E100E90500250EFBB0"
        val seen = HashSet<String>()
        for (turn in 0 until 4) seen.add(PacketFilters.rotatingGuard(g, turn))
        assertEquals("the guard rotates through four markers", 4, seen.size)
        assertEquals("no guard: unchanged", base, PacketFilters.rotatingGuard(base, 1))
        assertEquals("no effect: unchanged", "8301CC03000100", PacketFilters.rotatingGuard("8301CC03000100", 1))
        // forSending takes the next marker on every call; forTransmit stays pure; refire off = forTransmit.
        val s1 = PacketFilters.forSending(g, stripCC03 = false, wakeAll = true)
        val s2 = PacketFilters.forSending(g, stripCC03 = false, wakeAll = true)
        assertTrue("two sends carry different guards: $s1 $s2", s1 != s2)
        assertEquals("forTransmit is pure", g, PacketFilters.forTransmit(g, stripCC03 = false, wakeAll = true))
        assertEquals("refire off: unchanged", g, PacketFilters.forSending(g, stripCC03 = false, wakeAll = true, refire = false))
        assertEquals("forTransmit leaves a sent packet alone", s1, PacketFilters.forTransmit(s1, stripCC03 = false, wakeAll = true))
    }

    // 8. Knobs: every argument of every built-in can be set, reads back, and lands in its parameter.
    @Test
    fun knobsOfEveryBuiltInSetReadBackAndLandInTheirParameters() {
        var withKnobs = 0
        for (id in 0x80..0xB9) {
            val knobs = BandCall.arguments(id)
            if (knobs.isEmpty()) continue
            withKnobs++
            val body = byteArrayOf(0x00, 0x25, 0x0F, 0xB5.toByte(), 0xB2.toByte(), 0xB9.toByte(), 0xB6.toByte(),
                0xA4.toByte(), 0x48, id.toByte(), 0xB0.toByte())
            val base = "8301E9" + "%02X".format(body.size) + HexUtils.bytesToHex(body).uppercase()
            assertEquals("site of $base", id, BandCall.site(base)?.id)
            for (k in knobs) {
                for (v in listOf(0x00, 0x07, 0x40, 0x7F)) {
                    val e = BandCall.setting(base, k.index, v)
                    assertNotNull("knob nil", e)
                    e!!
                    assertEquals("knob ${k.name} of $id reads back", v, BandCall.value(e, k.index))
                    for (q in k.params) {
                        assertEquals("knob ${k.name} of ${id.toString(16)} -> P${q.toString(16)} in $e", v, BandMotion.value(e, q))
                    }
                    // Setting it again edits in place; the other knobs keep their values.
                    val again = BandCall.setting(e, k.index, 0x11)
                    if (again != null) {
                        assertEquals("second knob set grew the packet", e.length, again.length)
                        for (other in knobs) {
                            if (other.index == k.index) continue
                            assertEquals("other knob moved", BandCall.value(e, other.index), BandCall.value(again, other.index))
                        }
                    }
                    // The decoder names the value after the knob.
                    assertTrue("arguments step names ${k.name}: $e",
                        BandComposer.steps(e).any { it.title == "Arguments" && it.detail.contains(k.name) })
                }
                // A single-parameter knob set through BandMotion goes in as an argument.
                if (k.params.size == 1) {
                    val e = BandMotion.setting(base, k.params[0], 0x33)
                    if (e != null) assertEquals("BandMotion.setting used the knob for ${k.name}", 0x33, BandCall.value(e, k.index))
                }
                assertTrue("facts list knob ${k.name}", BandMotion.facts(base).any { it.arg == k.index })
            }
        }
        assertTrue("only $withKnobs built-ins with knobs", withKnobs >= 25)
        assertEquals("82 takes the blend position", listOf(listOf(0x64)), BandCall.arguments(0x82).map { it.params })
        assertEquals("AD sets what every LED shows", "Every LED shows", BandCall.arguments(0xAD).firstOrNull()?.name)
        assertTrue("adjusted built-in is named",
            BandBlocks.motionName(BandComposer.motion("8301E90C00250FB5B2B9B6A458F44882B0")).contains("adjusted"))
    }

    // 9. Any colour: an RGB written into a slot shows on that slot's LEDs, survives motion edits,
    //    round-trips, and goes away again.
    @Test
    fun anyColourShowsSurvivesMotionEditsRoundTripsAndGoesAway() {
        val five = "8301E90900250FB5B2B9B6A4B0"
        val all = "8301E90500250EFBB0"
        val ring = "8301E90600250F5B55B0"
        for ((base, slots) in listOf(five to 5, all to 1, ring to 2)) {
            var e = base
            for (slot in 0 until slots) {
                val c = BandComposer.SlotRGB(10 + 20 * slot, 127 - 25 * slot, 5 * slot)
                val next = BandComposer.settingCustomColour(e, slot, c)
                assertNotNull("custom nil", next)
                e = next!!
                assertEquals("custom slot $slot reads back in $e", c, BandComposer.customColours(e)[slot])
                val v = BandCheck.check(e)
                assertTrue("custom $e: ${v.headline}", (v.plays && v.lit) || v.headline.contains("Too long"))
            }
            assertEquals("all $slots custom slots kept", slots, BandComposer.customColours(e).size)
            assertEquals("custom colours are not motion: $e", BandComposer.motion(base), BandComposer.motion(e))
            assertEquals("layout kept", BandComposer.colours(base)?.layout, BandComposer.colours(e)?.layout)
            val m = BandComposer.settingMotion(e, BandComposer.Motion.rotate)
            if (m != null) {
                assertTrue("motion edit keeps custom colours",
                    BandComposer.customColours(m).size == slots && BandComposer.motion(m) == BandComposer.Motion.rotate)
            }
            var back = e
            for (slot in 0 until slots) back = BandComposer.settingCustomColour(back, slot, null) ?: ""
            assertEquals("removing custom colours restores $base: $back", base, back)
            // The LEDs really show it: slot 0 = centre.
            val c0 = BandComposer.SlotRGB(127, 0, 64)
            val one = BandComposer.settingCustomColour(base, 0, c0)
            val f = one?.let { BandComposer.locate(it) }?.let { BandEngine.render(it.body) }?.main?.firstOrNull()
            assertNotNull("custom render", f)
            assertEquals("centre LED shows the custom colour in $one", BandComposer.led(c0), f!!.leds[0])
        }
        // Changing to a smaller layout drops the overrides it no longer has.
        val small = BandComposer.settingCustomColour(five, 4, BandComposer.SlotRGB(1, 2, 3))
            ?.let { BandComposer.settingColours(it, BandComposer.Layout.all, listOf(0x1B)) }
        assertNotNull("layout change nil", small)
        assertTrue("layout change dropped the override: $small", BandComposer.customColours(small!!).isEmpty())
        // Display colour -> slot -> display colour comes back close.
        for (want in listOf("FF0000", "00FF00", "0000FF", "FF8800", "FF69B4", "40E0D0", "800080", "FFFFFF", "202020", "C0FFEE")) {
            val slot = BandComposer.slotRGB(want)
            assertNotNull("slot nil", slot)
            val got = BandComposer.displayHex(slot!!)
            val a = want.toInt(16)
            val b = got.toInt(16)
            val d = maxOf(Math.abs((a shr 16) - (b shr 16)),
                maxOf(Math.abs(((a shr 8) and 255) - ((b shr 8) and 255)), Math.abs((a and 255) - (b and 255))))
            assertTrue("display $want -> slot $slot -> $got (off by $d)", d <= 48)
        }
        assertEquals("short hex rejected", null, BandComposer.slotRGB("12"))
    }

    // 10. Scenes: a sequence reads back, plays each look for its hold, loops, and keeps the buzz.
    @Test
    fun scenesReadBackPlayEachLookForItsHoldLoopAndKeepTheBuzz() {
        val bases = listOf("8301E90900250FB5B2B9B6A4B0", "8301E90500250EFBB0", "8301E90600250F5B55B0",
            "8301E1E0E9070025480F8830B3".replace("E1E0", "E100"))
        for (base in bases) {
            val two = BandScenes.starting(base)
            val sc = two?.let { BandScenes.scenes(it) }
            assertNotNull("starting $base", sc)
            two!!; sc!!
            assertTrue("two scenes from $base: $sc", sc.size == 2 && sc[0].hold == 5 && sc[1].hold == 6)
            assertEquals("buzz kept", BandComposer.buzz(base), BandComposer.buzz(two))
            assertTrue("sequence $two plays and moves", BandCheck.check(two).plays && BandCheck.check(two).moves)
            assertEquals("named", "Scene sequence", BandBlocks.motionName(BandComposer.motion(two)))
            // Every hold option reads back as the band will use it.
            for (h in BandScenes.holdOptions) {
                for (at in 0 until 2) {
                    val edit = sc.toMutableList()
                    edit[at] = edit[at].copy(hold = h)
                    val e = BandScenes.setting(two, edit)
                    val back = e?.let { BandScenes.scenes(it) }
                    assertNotNull("hold $h nil", back)
                    back!!
                    assertEquals("hold $h at $at", BandScenes.roundedHold(h, last = at == 1), back[at].hold)
                    assertEquals("other scene kept", sc[1 - at], back[1 - at])
                }
            }
            // The frames follow the holds: scene 1 for 5 steps, scene 2 for 6, then scene 1 again.
            val frames = BandComposer.locate(two)?.let { BandFrameGenerator.timeline(it.body) }?.main
            assertTrue("sequence render", frames != null && frames.size >= 12)
            frames!!
            // A hold counts 0.1 s engine ticks, whatever the speed setting.
            fun at(ms: Int): List<BandRGB> {
                var t = 0
                for (f in frames) { if (ms < t + f.durationMs) return f.leds; t += f.durationMs }
                return frames[frames.size - 1].leds
            }
            assertTrue("holds in frames of $two", at(0) == at(450) && at(500) == at(1050) && at(1100) == at(0))
            assertTrue("scene 2 differs in $two", at(450) != at(500))
        }
        // Six one-colour scenes fit; a seventh does not.
        val many = ArrayList<BandScenes.Scene>()
        for (c in listOf(0xE4, 0xF5, 0xFB, 0xE6, 0xF2, 0xF9)) many.add(BandScenes.Scene(byteArrayOf(0x0E, c.toByte()), 2))
        val six = BandScenes.setting("8301E90500250EFBB0", many)
        val frames = six?.let { BandComposer.locate(it) }?.let { BandFrameGenerator.timeline(it.body) }?.main
        assertNotNull("six scenes nil", frames)
        val seen = ArrayList<List<BandRGB>>()
        for (f in frames!!) if (!seen.contains(f.leds)) seen.add(f.leds)
        assertEquals("six scenes show six looks", 6, seen.size)
        assertEquals("six scenes read back", 6, BandScenes.scenes(six!!)?.size)
        many.add(BandScenes.Scene(byteArrayOf(0x0E, 0xE8.toByte()), 2))
        assertEquals("seven scenes do not fit", null, BandScenes.setting("8301E90500250EFBB0", many))
        assertEquals("a plain look is not a sequence", null, BandScenes.scenes("8301E90900250FB5B2B9B6A4B0"))
        assertEquals("rotate is not a sequence", null, BandScenes.scenes("8301E90600250EFB30B0"))
    }

    // 11. Stored effects: store, then call - the call plays what was stored; unknown ids do not play.
    @Test
    fun storedEffectsStoreThenCallPlaysWhatWasStored() {
        val look = "8301E100E90A00250FB5B2B9B6A430B3"
        BandStored.remember(0x60, null)
        try {
            val prog = BandStored.program(look)
            val store = prog?.let { BandStored.storePacket(it, 0x60) }
            val call = BandStored.callPacket(look, 0x60)
            assertTrue("stored nil", prog != null && store != null && call != null)
            prog!!; store!!; call!!
            assertTrue("store packet fits: $store", prog.size == 17 && HexUtils.legacyAdvertiseRejectReason(store) == null)
            assertFalse("a store packet plays nothing", BandCheck.check(store).plays)
            assertFalse("calling an effect that was never stored does not play", BandCheck.check(call).plays)
            BandStored.remember(0x60, prog)
            assertTrue("remembered", BandStored.known(0x60).contentEqualsNullable(prog))
            assertTrue("the call plays once stored: ${BandCheck.check(call).headline}", BandCheck.check(call).plays && BandCheck.check(call).lit)
            val a = BandComposer.locate(look)
            val b = BandComposer.locate(call)
            if (a != null && b != null) {
                assertEquals("the call plays the stored program",
                    BandFrameGenerator.timeline(a.body)?.main, BandFrameGenerator.timeline(b.body)?.main)
            }
            assertEquals("the call keeps the buzz", 3, BandComposer.buzz(call))
            assertTrue("named: ${BandBlocks.motionName(BandComposer.motion(call))}",
                BandBlocks.motionName(BandComposer.motion(call)).contains("Stored 1"))
            assertEquals("too long to store", null,
                BandStored.program("8301E91800250FB5B2B9B6A4DE550A7F001E6605324D0A46340F5A1B14"))
            // The saved form round-trips (Android keeps it in MagicStore).
            val saved = BandStored.snapshot()
            BandStored.remember(0x60, null)
            assertFalse("forgotten again", BandCheck.check(call).plays)
            BandStored.load(saved)
            assertTrue("loaded", BandStored.known(0x60).contentEqualsNullable(prog))
        } finally {
            BandStored.remember(0x60, null)
        }
        assertEquals("nothing left stored", emptyList<BandEngine.StoredEffect>(), BandEngine.storedEffects())
    }

    // 12. Reset: a set parameter goes back and the packet is as it was; a knob goes back to idle.
    @Test
    fun resetPutsAParameterAndAKnobBack() {
        val base = "8301E90900250FB5B2B9B6A4B0"
        val set = BandMotion.setting(base, 0x37, 0x40)
        assertNotNull("reset set nil", set)
        assertEquals("reset removes the write", base, BandMotion.resetting(set!!, 0x37, null))
        val call = "8301E90B00250FB5B2B9B6A44882B0"
        val k = BandCall.setting(call, 0, 0x55)
        val back = k?.let { BandMotion.resetting(it, 0x64, 0) }
        assertNotNull("knob reset nil", back)
        assertEquals("knob reset to idle", BandCall.idleArgument, BandCall.value(back!!, 0))
    }

    // 13. Buzz pulses: every pattern has pulses that add up to the firmware's total.
    @Test
    fun buzzPulsesAddUpToThePatternTotals() {
        val totals = mapOf(1 to 85, 2 to 420, 3 to 755, 4 to 785, 5 to 1010, 6 to 1955, 7 to 1680, 8 to 1165,
            9 to 150, 10 to 350, 11 to 700)
        for ((id, want) in totals) {
            assertEquals("buzz $id lasts", want, BandBlocks.buzzPulses(id).sumOf { it.ms })
        }
        assertTrue("no pulses for none / ignored", BandBlocks.buzzPulses(0).isEmpty() && BandBlocks.buzzPulses(12).isEmpty())
    }

    // 14. The show generator: everything it makes plays, lights and fits; it is varied; history keeps order.
    @Test
    fun showGeneratorMakesVariedEffectsThatPlayLightAndFit() {
        val rng = kotlin.random.Random(0x9E3779B9)
        val seen = HashSet<String>()
        val names = HashSet<String>()
        var moving = 0
        for (i in 0 until 400) {
            val made = BandShowGenerator.next(rng)
            val v = BandCheck.check(made.hex)
            assertTrue("show effect ${made.label} ${made.hex}: ${v.headline}", v.plays && v.lit)
            assertEquals("show effect fits: ${made.hex}", null, HexUtils.legacyAdvertiseRejectReason(made.hex))
            if (v.moves) moving += 1
            seen.add(made.hex)
            names.add(made.label.split("·").firstOrNull() ?: "")
        }
        assertTrue("show effects are varied (${seen.size} of 400 differ)", seen.size > 300)
        assertTrue("show uses many motions (${names.size})", names.size > 25)
        assertTrue("most show effects move ($moving)", moving > 250)
        var h: List<ShowHistoryEntry> = emptyList()
        h = ShowHistoryLog.adding(h, "a", "8301E90400250EFB", 1.0)
        h = ShowHistoryLog.adding(h, "b", "8301E90400250EE4", 2.0)
        h = ShowHistoryLog.adding(h, "a again", "8301e90400250efb", 3.0)
        assertTrue("history: newest first, no doubles", h.size == 2 && h[0].label == "a again" && h[1].label == "b")
    }

    // 15. Colour slots as colours: read, set in any program, set twice without growing.
    @Test
    fun colourSlotsReadAndSetInAnyProgram() {
        for (base in listOf("8301E90900250FB5B2B9B6A4B0", "8301E90500250EFBB0", "8301E90500254897B0", "8301E90600250F5B55B0")) {
            assertEquals("five slots in $base", 5, BandComposer.slots(base).size)
            for (slot in 0 until 5) {
                val c = BandComposer.SlotRGB(100, 20 + slot, 3)
                val e = BandComposer.settingSlot(base, slot, c)
                assertNotNull("slot nil $base $slot", e)
                e!!
                assertEquals("slot $slot set in $e", c, BandComposer.slots(e)[slot])
                val c2 = BandComposer.SlotRGB(1, 2, 90)
                val again = BandComposer.settingSlot(e, slot, c2)
                assertNotNull("slot again nil", again)
                assertTrue("slot set twice: $again", again!!.length == e.length && BandComposer.slots(again)[slot] == c2)
            }
        }
        assertTrue("palette slot values",
            BandComposer.paletteSlot(0x1B) != null && BandComposer.paletteSlot(4) != BandComposer.paletteSlot(5))
    }

    // 16. Band face styles: every style renders, light lands where its LED is, off stays dark.
    @Test
    fun bandFaceStylesRenderWithLightWhereItsLedIs() {
        val n = BandFaceRender.size
        val red = BandFaceRender.Led(1.0, 0.0, 0.0)
        val blue = BandFaceRender.Led(0.0, 0.0, 1.0)
        fun at(img: IntArray, x: Int, y: Int): Triple<Int, Int, Int> {
            val i = (y * n + x) * 3
            return Triple(img[i], img[i + 1], img[i + 2])
        }
        var style = BandFaceStyle()
        assertTrue("dots style is drawn as discs", BandFaceRender.render(listOf(red, null, null, null, null), style).isEmpty())
        for (kind in listOf(BandFaceStyle.Kind.glow, BandFaceStyle.Kind.ring, BandFaceStyle.Kind.frosted)) {
            style = style.copy(kind = kind)
            for (sil in BandFaceStyle.Silhouette.values()) {
                style = style.copy(silhouette = sil)
                val img = BandFaceRender.render(listOf(red, blue, null, null, null), style)
                assertEquals("$kind renders", n * n * 3, img.size)
                val c = at(img, n / 2, n / 2 + 2)
                assertTrue("$kind/$sil: the centre is red $c", c.first > c.third && c.first > 30)
                val tr = at(img, n - 9, 8)
                assertTrue("$kind/$sil: top-right is blue $tr", tr.third > tr.first && tr.third > 30)
                val bl = at(img, 8, n - 9)
                assertTrue("$kind: the unlit corner is darker",
                    bl.first + bl.second + bl.third < tr.first + tr.second + tr.third)
                assertEquals("$kind: outside the puck is black", Triple(0, 0, 0), at(img, 0, 0))
            }
            val dark = BandFaceRender.render(listOf(null, null, null, null, null), style)
            assertTrue("$kind: all off is dark", (dark.maxOrNull() ?: 0) < 20)
        }
        // Small faces: the same style at tile and row size.
        style = style.copy(kind = BandFaceStyle.Kind.glow, silhouette = BandFaceStyle.Silhouette.classic)
        for (small in listOf(17, 19, 29)) {
            val img = BandFaceRender.render(listOf(red, blue, null, null, null), style, small)
            assertEquals("face at $small", small * small * 3, img.size)
            val i = ((small / 2) * small + small / 2) * 3
            assertTrue("small face $small: centre red", img[i] > 30 && img[i] > img[i + 2])
        }
        // Stencil: light only through the cut; invert swaps it.
        style = style.copy(kind = BandFaceStyle.Kind.frosted, stencil = true, silhouetteOpacity = 1.0, hardness = 1.0)
        val white = BandFaceRender.Led(1.0, 1.0, 1.0)
        val carved = BandFaceRender.render(listOf(white, white, white, white, white), style)
        fun lum(img: IntArray, x: Int, y: Int): Int { val i = (y * n + x) * 3; return img[i] + img[i + 1] + img[i + 2] }
        assertTrue("stencil: lit in the cut, dark beside it", lum(carved, n / 2, n / 2 + 3) > 300 && lum(carved, n / 2, n - 12) < 60)
        style = style.copy(invert = true)
        val inverted = BandFaceRender.render(listOf(white, white, white, white, white), style)
        assertTrue("inverted stencil swaps", lum(inverted, n / 2, n / 2 + 3) < 60 && lum(inverted, n / 2, n - 12) > 300)
        // The saved form round-trips (Android keeps it in MagicStore).
        assertEquals("style round-trips", style, BandFaceStyle.fromMap(style.toMap()))
        assertEquals("nothing saved is the default", BandFaceStyle(), BandFaceStyle.fromMap(emptyMap()))
        style = BandFaceStyle()
        // A picture with a dark shape on a light ground: its brightness is how much light it lets through.
        val pix = IntArray(100 * 100) { 240 }
        for (y in 30 until 70) for (x in 30 until 70) pix[y * 100 + x] = 10
        val mask = BandFaceRender.mask(pix, IntArray(0), 100, 100)
        assertTrue("mask from a picture: brightness is translucency",
            mask.size == n * n && mask[(n / 2) * n + n / 2] < 40 && mask[0] > 200)
        val own = BandFaceStyle(kind = BandFaceStyle.Kind.glow, silhouette = BandFaceStyle.Silhouette.custom, customMask = mask)
        assertEquals("a style with a picture round-trips", own, BandFaceStyle.fromMap(own.toMap()))
        // Puck: a ring from the corners, the artwork backlit by the centre, the plain face dark.
        style = BandFaceStyle(kind = BandFaceStyle.Kind.puck, silhouette = BandFaceStyle.Silhouette.classic, silhouetteOpacity = 1.0)
        val wbbbb = listOf(white, blue, blue, blue, blue)
        val puck = BandFaceRender.render(wbbbb, style)
        val ringCell = at(puck, n / 2, 6)
        val artCell = at(puck, n / 2, n / 2 + 3)
        val plainCell = at(puck, n / 2, n - 13)
        assertTrue("puck: the ring is blue $ringCell", ringCell.third > 120 && ringCell.third > ringCell.first)
        assertTrue("puck: the artwork is lit white $artCell", artCell.first > 120 && artCell.second > 120)
        assertTrue("puck: the plain face is dark $plainCell", plainCell.first + plainCell.second + plainCell.third < 90)
        // Three rings: lit on the outline, dark in the middle of the big circle; and it can get large.
        style = style.copy(silhouette = BandFaceStyle.Silhouette.rings, silhouetteSize = 0.6)
        val rings = BandFaceRender.render(wbbbb, style)
        var brightest = 0
        for (x in 0 until n) { val c = at(rings, x, n / 2 + 4); brightest = maxOf(brightest, c.first + c.second + c.third) }
        val hollow = at(rings, n / 2, n / 2 + 4)
        assertTrue("rings: outline lit ($brightest), middle hollow $hollow",
            brightest > 300 && hollow.first + hollow.second + hollow.third < brightest / 2)
        style = style.copy(silhouette = BandFaceStyle.Silhouette.classic, silhouetteSize = 1.0)
        val large = BandFaceRender.render(wbbbb, style)
        val far = at(large, n / 2, n - 14)
        assertTrue("artwork at full size reaches the bottom of the face $far", far.first > 120)
        style = style.copy(silhouetteSize = 0.25)
        assertEquals("style survives packing", style, BandFaceStyle.fromPacked(style.packed()))
        assertEquals("the puck style round-trips", style, BandFaceStyle.fromMap(style.toMap()))
        style = style.copy(silhouetteOpacity = 0.3)
        val seeThrough = BandFaceRender.render(wbbbb, style)
        val lit = at(seeThrough, n / 2, n - 13)
        assertTrue("puck: a thinner layer glows",
            lit.first + lit.second + lit.third > plainCell.first + plainCell.second + plainCell.third + 60)
        // SHOW THE BAND'S BODY is saved with the style; a style saved without it shows the body.
        val noBody = style.copy(showBody = false)
        assertEquals("the body switch is saved", false, noBody.toMap()["body"])
        assertEquals("a style without the body round-trips", noBody, BandFaceStyle.fromMap(noBody.toMap()))
        assertEquals("and as packed text", noBody, BandFaceStyle.fromPacked(noBody.packed()))
        assertTrue("nothing saved: the body shows", BandFaceStyle.fromMap(mapOf("kind" to 4)).showBody)
        assertTrue("a wrong type keeps the default", BandFaceStyle.fromMap(mapOf("body" to "no")).showBody)
        // An older saved size (before the slider's range grew) keeps the size it had.
        val old = BandFaceStyle.fromMap(mapOf("silSize" to 0.5))
        assertEquals("an older saved size is carried over", (0.05 + 0.9 * 0.5) / 2.4, old.silhouetteSize, 1e-12)
        assertEquals("a new saved size is kept", 0.5, BandFaceStyle.fromMap(mapOf("silSize" to 0.5, "sizeV" to 2)).silhouetteSize, 1e-12)
        // A picture's colours: kept at the face's size, and they round-trip with the style.
        val rgb = IntArray(100 * 100 * 3) { if (it % 3 == 0) 200 else 20 }
        val cols = BandFaceRender.colours(rgb, 100, 100)
        assertTrue("colours of a picture", cols.size == n * n * 3 && cols[0] == 200 && cols[1] == 20)
        val tinted = BandFaceStyle(kind = BandFaceStyle.Kind.puck, silhouette = BandFaceStyle.Silhouette.custom,
            customMask = List(n * n) { 255 }, customRGB = cols, silhouetteOpacity = 1.0, tint = 1.0)
        assertEquals("a style with a coloured picture round-trips", tinted, BandFaceStyle.fromMap(tinted.toMap()))
        val through = at(BandFaceRender.render(listOf(white, null, null, null, null), tinted), n / 2, n / 2)
        assertTrue("the picture's colour tints the light $through", through.first > through.second + 40)
        // The style in use is shared.
        BandFaceStyle.setCurrent(tinted)
        assertEquals(tinted, BandFaceStyle.current)
        BandFaceStyle.setCurrent(BandFaceStyle())
    }

    private fun ByteArray?.contentEqualsNullable(other: ByteArray?): Boolean =
        if (this == null || other == null) this === other else this.contentEquals(other)
}
