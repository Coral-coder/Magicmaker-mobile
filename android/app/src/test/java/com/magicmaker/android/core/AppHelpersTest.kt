package com.magicmaker.android.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.ln

/**
 * The self-checks of the app-side helpers, ported from the iOS sources they live in:
 * MapHeat.selfCheck(), LabSummary.selfCheck() and TxQuick.selfCheck() (ios/BandBlocksCheck runs
 * them), with the same values.
 */
class AppHelpersTest {

    // MARK: MapHeat.selfCheck

    @Test
    fun mapHeatBuilderWeightsColoursAndRaster() {
        val maxCells = MapHeat.maxCells
        val levels = MapHeat.levels
        // Builder: three packets in one cell, one in another, junk rows dropped.
        val builder = MapHeat.Builder()
        builder.add(28.41850, -81.58120, -70)
        builder.add(28.41851, -81.58121, -50)
        builder.add(28.41849, -81.58119, -90)
        builder.add(28.42000, -81.58000, -60)
        builder.add(0.0, 0.0, -40)
        builder.add(Double.NaN, 1.0, -40)
        builder.add(91.0, 1.0, -40)
        val cells = builder.build()
        assertEquals("builder: expected 2 cells", 2, cells.size)
        assertTrue("builder: counts", cells[0].count == 3 && cells[1].count == 1)
        assertEquals("builder: best RSSI", -50, cells[0].bestRssi)
        assertEquals("builder: RSSI sum", -210, cells[0].sumRssi)
        assertTrue("builder: mean RSSI ${cells[0].meanRssi}", abs(cells[0].meanRssi + 70.0) < 1e-9)
        assertTrue("builder: cell centre", abs(cells[0].lat - 28.4185) < 1e-9 && abs(cells[0].lng + 81.5812) < 1e-9)
        assertEquals("builder: key", "284185,-815812", cells[0].key)
        // A positive or absurd RSSI counts as the weakest reading.
        val odd = MapHeat.Builder()
        odd.add(10.0, 10.0, 20)
        odd.add(10.0, 10.0, -4000)
        val oddCells = odd.build()
        assertTrue("builder: implausible RSSI not clamped",
            oddCells.size == 1 && oddCells[0].bestRssi == -127 && oddCells[0].sumRssi == -254)
        // The cap keeps the heaviest cells.
        val many = MapHeat.Builder()
        for (i in 0 until maxCells + 50) many.add(10.0 + i * 0.001, 20.0, -80)
        many.add(10.0 + (maxCells + 10) * 0.001, 20.0, -80)
        val capped = many.build()
        assertEquals("builder: cap", maxCells, capped.size)
        assertEquals("builder: heaviest cell is not first", 2, capped.first().count)

        // Weights.
        assertTrue("weights: empty in, empty out", MapHeat.weights(emptyList(), MapHeatMetric.packets).isEmpty())
        val wp = MapHeat.weights(cells, MapHeatMetric.packets)
        assertEquals(2, wp.size)
        assertTrue("weights: packets max is ${wp[0]}", abs(wp[0] - 1.0) < 1e-12)
        assertTrue("weights: packets second is ${wp[1]}", abs(wp[1] - ln(2.0) / ln(4.0)) < 1e-12)
        val ws = MapHeat.weights(cells, MapHeatMetric.signal)
        // Strengths 50 (-50 dBm) and 40 (-60 dBm).
        assertTrue("weights: signal $ws", ws.size == 2 && abs(ws[0] - 1.0) < 1e-12 && abs(ws[1] - 0.8) < 1e-12)
        val weak = MapHeatCell("k", 1.0, 1.0, 0, -127, 0)
        assertEquals("weights: no strength gives 0", listOf(0.0), MapHeat.weights(listOf(weak), MapHeatMetric.packets))
        assertEquals("weights: lone weak signal is the maximum", listOf(1.0), MapHeat.weights(listOf(weak), MapHeatMetric.signal))
        for (w in wp + ws) assertTrue("weights: $w outside 0...1", w in 0.0..1.0)

        // Colour ramp: the four anchors, clamping, and no channel out of range on the way.
        assertEquals("color(0)", MapHeat.RGB(0, 0, 255), MapHeat.color(0.0))
        assertEquals("color(1/3)", MapHeat.RGB(0, 255, 0), MapHeat.color(1.0 / 3.0))
        assertEquals("color(2/3)", MapHeat.RGB(255, 255, 0), MapHeat.color(2.0 / 3.0))
        assertEquals("color(1)", MapHeat.RGB(255, 0, 0), MapHeat.color(1.0))
        val under = MapHeat.color(-3.0)
        val over = MapHeat.color(7.0)
        val nan = MapHeat.color(Double.NaN)
        assertTrue("color: not clamped", under.b == 255 && over.r == 255 && over.g == 0 && nan.b == 255)
        var lastRed = -1
        var lastBlue = 256
        for (i in 0..300) {
            val c = MapHeat.color(i / 300.0)
            assertTrue("color($i/300) out of range: $c", c.r in 0..255 && c.g in 0..255 && c.b in 0..255)
            assertTrue("color: red falls at $i/300", c.r >= lastRed)
            assertTrue("color: blue rises at $i/300", c.b <= lastBlue)
            lastRed = c.r
            lastBlue = c.b
        }

        // Levels.
        assertTrue("level: no heat is 0",
            MapHeat.level(0.0) == 0 && MapHeat.level(-1.0) == 0 && MapHeat.level(Double.NaN) == 0 && MapHeat.level(0.01) == 0)
        assertTrue("level(1)", MapHeat.level(1.0) == levels && MapHeat.level(5.0) == levels)
        assertEquals("level(0.03)", 1, MapHeat.level(0.03))
        var lastLevel = 0
        for (i in 0..100) {
            val l = MapHeat.level(i / 100.0)
            assertTrue("level: not rising at $i/100", l >= lastLevel && l <= levels)
            lastLevel = l
        }
        val dimLow = MapHeat.levelColor(1)
        val dimHigh = MapHeat.levelColor(levels)
        assertTrue("levelColor(1) is $dimLow", dimLow.b > 0 && dimLow.b < 255 && dimLow.r == 0)
        assertTrue("levelColor(max) is $dimHigh", dimHigh.r > dimLow.b && dimHigh.g == 0 && dimHigh.b == 0)

        // Raster.
        assertTrue("raster: empty plot", MapHeat.raster(0, 5, emptyList(), 3).isEmpty())
        val none = MapHeat.raster(4, 3, emptyList(), 3)
        assertTrue("raster: no spots, no heat", none.size == 12 && none.all { it == 0 })
        val one = MapHeat.raster(21, 21, listOf(MapHeat.Spot(10, 10, 1.0)), 5)
        assertEquals("raster: size", 441, one.size)
        assertEquals("raster: centre", levels, one[10 * 21 + 10])
        assertTrue("raster: no falloff", one[10 * 21 + 13] < one[10 * 21 + 10] && one[10 * 21 + 13] > 0)
        assertTrue("raster: not symmetric", one[10 * 21 + 13] == one[13 * 21 + 10] && one[10 * 21 + 7] == one[10 * 21 + 13])
        assertTrue("raster: heat past the radius", one[10 * 21 + 16] == 0 && one[0] == 0)
        // The stronger of two overlapping spots wins; a spot off the plot still reaches in.
        val two = MapHeat.raster(12, 5, listOf(MapHeat.Spot(3, 2, 0.3), MapHeat.Spot(4, 2, 1.0)), 4)
        assertEquals(60, two.size)
        assertEquals("raster: overlap centre", levels, two[2 * 12 + 4])
        assertTrue("raster: the weaker spot won the overlap", two[2 * 12 + 3] > MapHeat.level(0.3))
        val edge = MapHeat.raster(6, 6, listOf(MapHeat.Spot(-2, 3, 1.0)), 4)
        assertTrue("raster: off-plot spot", edge.size == 36 && edge[3 * 6] > 0 && edge[3 * 6 + 5] == 0)
        val far = MapHeat.raster(6, 6, listOf(MapHeat.Spot(500, 3, 1.0)), 4)
        assertTrue("raster: far spot leaked in", far.all { it == 0 })

        // Labels and radii.
        assertTrue("radius: not rising",
            MapHeatRadius.small.meters < MapHeatRadius.medium.meters && MapHeatRadius.medium.meters < MapHeatRadius.large.meters)
        assertTrue("metric raw values", MapHeatMetric.from("signal") == MapHeatMetric.signal && MapHeatMetric.from("x") == null)
        assertEquals("PACKETS", MapHeatMetric.packets.label)
        assertEquals("LARGE", MapHeatRadius.large.label)
        // iOS MapMath.roundToInt: halves up, NaN 0, clamped.
        assertTrue(MapHeat.roundToInt(2.5) == 3 && MapHeat.roundToInt(-2.5) == -2 && MapHeat.roundToInt(Double.NaN) == 0 &&
            MapHeat.roundToInt(1e12) == Int.MAX_VALUE && MapHeat.roundToInt(-1e12) == Int.MIN_VALUE)
    }

    @Test
    fun mapPrefsDefaultsAndStoredValues() {
        val before = CorePrefs.main
        try {
            val store = MemoryKeyValueStore()
            CorePrefs.main = store
            assertTrue("defaults", MapPrefs.mode == 0 && MapPrefs.heatOn && MapPrefs.pinsOn && !MapPrefs.standardMap &&
                !MapPrefs.standardBand && !MapPrefs.diagMapCollapsed &&
                MapPrefs.heatBy == MapHeatMetric.packets && MapPrefs.heatRadius == MapHeatRadius.medium)
            MapPrefs.mode = 2
            MapPrefs.heatOn = false
            MapPrefs.pinsOn = false
            MapPrefs.heatBy = MapHeatMetric.signal
            MapPrefs.heatRadius = MapHeatRadius.large
            MapPrefs.standardMap = true
            MapPrefs.diagMapCollapsed = true
            assertTrue(MapPrefs.mode == 2 && !MapPrefs.heatOn && !MapPrefs.pinsOn && MapPrefs.standardMap && MapPrefs.diagMapCollapsed &&
                MapPrefs.heatBy == MapHeatMetric.signal && MapPrefs.heatRadius == MapHeatRadius.large)
            // The iPhone app's key names.
            assertEquals(2, store.getInt("map_mode"))
            assertEquals(false, store.getBoolean("map_heat_on"))
            assertEquals(false, store.getBoolean("map_pins_on"))
            assertEquals("signal", store.getString("map_heat_by"))
            assertEquals("large", store.getString("map_heat_radius"))
            assertEquals(true, store.getBoolean("vfd_map_standard"))
            assertEquals(true, store.getBoolean("diag_map_collapsed"))
            // A value out of range, or of another type (restored from an iPhone library file).
            store.putInt("map_mode", 7)
            assertEquals(0, MapPrefs.mode)
            store.putString("map_heat_on", "TRUE")
            assertTrue(MapPrefs.heatOn)
            store.putString("map_heat_by", "nonsense")
            assertEquals(MapHeatMetric.packets, MapPrefs.heatBy)
        } finally {
            CorePrefs.main = before
        }
    }

    // MARK: LabSummary.selfCheck

    private fun look(name: String): String {
        val l = BandBlocks.looks.firstOrNull { it.name == name }
        assertNotNull("no look named $name", l)
        return HexUtils.canonicalHex(l!!.hex).uppercase()
    }

    @Test
    fun labSummarySectionsAndRows() {
        val S = LabSummary.Section.values()
        // Sections: the numbers run 1...8 in order, two are open by default.
        for ((i, s) in S.withIndex()) assertEquals("section number ${s.rawValue}", i + 1, s.number)
        assertEquals("two open by default", 2, S.count { it.openByDefault })
        val none = emptyList<String>()
        assertTrue("colours and motion open",
            LabSummary.isOpen(LabSummary.Section.colours, none, none) && LabSummary.isOpen(LabSummary.Section.motion, none, none))
        assertTrue("the rest folded",
            !LabSummary.isOpen(LabSummary.Section.timing, none, none) && !LabSummary.isOpen(LabSummary.Section.start, none, none))
        var lists = LabSummary.toggled(LabSummary.Section.timing, none, none)
        assertTrue("timing opens", LabSummary.isOpen(LabSummary.Section.timing, lists.opened, lists.folded))
        lists = LabSummary.toggled(LabSummary.Section.timing, lists.opened, lists.folded)
        assertFalse("timing folds again", LabSummary.isOpen(LabSummary.Section.timing, lists.opened, lists.folded))
        lists = LabSummary.toggled(LabSummary.Section.colours, lists.opened, lists.folded)
        assertFalse("colours folds", LabSummary.isOpen(LabSummary.Section.colours, lists.opened, lists.folded))
        assertTrue("stored lists hold each name once", lists.opened.isEmpty() && lists.folded == listOf("timing", "colours"))
        lists = LabSummary.toggled(LabSummary.Section.colours, lists.opened, lists.folded)
        assertTrue("colours opens again", LabSummary.isOpen(LabSummary.Section.colours, lists.opened, lists.folded))
        assertEquals(LabSummary.Section.reach, LabSummary.Section.from("reach"))
        assertEquals("WHO GETS IT", LabSummary.Section.reach.title)

        // Five colours, steady.
        val five = look("Five colours")
        assertEquals("FIVE COLOURS", LabSummary.start(five))
        assertEquals("5 LEDS · 15 12 19 16 04", LabSummary.colours(five))
        assertEquals("STEADY", LabSummary.motion(five))
        assertEquals("FAST · 5 PLAYS · 1 S FADE", LabSummary.timing(five))
        assertEquals("NONE", LabSummary.buzz(five))
        assertEquals("NO WAKE · GUARD ON", LabSummary.reach(five))
        assertTrue("steps: " + LabSummary.steps(five),
            LabSummary.steps(five).endsWith("/31 BYTES") && LabSummary.steps(five).contains(" STEPS · "))
        assertTrue("params: " + LabSummary.params(five),
            LabSummary.params(five) == "NONE SET" || LabSummary.params(five).endsWith(" SET"))
        assertEquals("4 TIMING · FAST · 5 PLAYS · 1 S FADE", LabSummary.row(LabSummary.Section.timing, five))
        assertEquals("1 START FROM · FIVE COLOURS", LabSummary.row(LabSummary.Section.start, five))
        assertTrue("one line: " + LabSummary.oneLine(five), LabSummary.oneLine(five).startsWith("FIVE LEDS · STEADY · "))

        // One colour; a built-in motion; the rainbow brings its own colours.
        val one = look("One colour")
        assertEquals("ONE COLOUR · 16", LabSummary.colours(one))
        val breathe = look("Breathe")
        assertTrue("breathe: " + LabSummary.motion(breathe), LabSummary.motion(breathe).startsWith("BREATHE"))
        assertTrue("breathe sets parameters", LabSummary.paramsSet(breathe) > 0)
        assertEquals("${LabSummary.paramsSet(breathe)} SET", LabSummary.params(breathe))
        val rainbow = look("Rainbow")
        assertEquals("EFFECT'S OWN COLOURS", LabSummary.colours(rainbow))
        assertTrue("rainbow one line: " + LabSummary.oneLine(rainbow), LabSummary.oneLine(rainbow).startsWith("OWN COLOURS · "))

        // Edits show up: buzz, timing, range, guard.
        val buzzed = BandComposer.settingBuzz(five, 2)
        assertNotNull("settingBuzz refused", buzzed)
        assertEquals("DOUBLE TAP", LabSummary.buzz(buzzed!!))
        assertEquals("edited packet is your own", "YOUR OWN PACKET", LabSummary.start(buzzed))
        assertTrue("one line names the buzz: " + LabSummary.oneLine(buzzed), LabSummary.oneLine(buzzed).contains(" · BUZZ · "))
        val t = BandComposer.timing(five)
        assertNotNull("no timing in Five colours", t)
        val slow = BandComposer.settingTiming(five, t!!.copy(speed = 2, repeats = 1, fade = 0, hold = 1, startDelay = 50))
        assertNotNull("settingTiming refused", slow)
        assertEquals("SLOW · PLAYS ONCE · NO FADE · HOLD 0.5 S · AFTER 1 S", LabSummary.timing(slow!!))
        val wide = BandComposer.settingRange(five, -90)
        assertNotNull("settingRange refused", wide)
        assertEquals("EVERY BAND · GUARD ON", LabSummary.reach(wide!!))
        BandComposer.settingRange(wide, -60)?.let { assertEquals("-60 DBM · GUARD ON", LabSummary.reach(it)) }
        BandComposer.settingChannel(wide, 0)?.let { assertEquals("EVERY BAND · GUARD OFF", LabSummary.reach(it)) }

        // A knob turned shows in the motion line.
        val site = BandCall.site(breathe)
        val knob = if (site == null) null else BandCall.arguments(site.id).firstOrNull()
        if (knob != null) {
            val turned = BandCall.setting(breathe, knob.index, 0x22)
            assertNotNull(turned)
            assertTrue("a turned knob is counted: " + LabSummary.motion(turned!!), LabSummary.motion(turned).contains("KNOB"))
        }

        // Not an effect.
        val ping = HexUtils.canonicalHex(PacketBuilder.WAKEUP_PING).uppercase()
        assertEquals("WAKE PING ONLY", LabSummary.start(ping))
        assertTrue("ping has no effect",
            LabSummary.motion(ping) == "NO EFFECT" && LabSummary.timing(ping) == "NO EFFECT" && LabSummary.steps(ping) == "NO EFFECT")
        assertTrue("ping one line: " + LabSummary.oneLine(ping), LabSummary.oneLine(ping).endsWith("NO EFFECT"))
        assertEquals("NO PACKET", LabSummary.oneLine(""))
    }

    @Test
    fun labSummaryHistoryAndQuickControls() {
        val five = look("Five colours")
        val one = look("One colour")
        // History: distinct, newest last, capped.
        var h: List<String> = emptyList()
        h = LabSummary.pushHistory(h, five)
        h = LabSummary.pushHistory(h, one)
        h = LabSummary.pushHistory(h, five)
        assertEquals("history moves a repeat to the end", listOf(one, five), h)
        h = LabSummary.pushHistory(h, "")
        assertEquals("history ignores an empty packet", 2, h.size)
        var many: List<String> = emptyList()
        for (l in BandBlocks.looks.take(9)) many = LabSummary.pushHistory(many, l.hex)
        assertEquals("history keeps ${LabSummary.historyLimit}", LabSummary.historyLimit, many.size)
        if (BandBlocks.looks.size >= 9) {
            assertEquals("history newest last", HexUtils.canonicalHex(BandBlocks.looks[8].hex).uppercase(), many.last())
        }

        // Stepping a short list.
        assertTrue("neighbour steps",
            LabSummary.neighbour(listOf(0, 1, 2, 3), 1, 1) == 2 && LabSummary.neighbour(listOf(0, 1, 2, 3), 1, -1) == 0)
        assertTrue("neighbour stops at the ends",
            LabSummary.neighbour(listOf(0, 1, 2, 3), 3, 1) == null && LabSummary.neighbour(listOf(0, 1, 2, 3), 0, -1) == null)
        assertTrue("neighbour from an unlisted value",
            LabSummary.neighbour(listOf(0, 5, 10, 25), 7, 1) == 10 && LabSummary.neighbour(listOf(0, 5, 10, 25), 7, -1) == 5)
        assertTrue("neighbour of nothing",
            LabSummary.neighbour(emptyList(), 1, 1) == null && LabSummary.neighbour(listOf(1, 2), 1, 0) == null)

        // The in-row bar.
        assertTrue("periods", LabSummary.isPeriod(0x3E) && LabSummary.isPeriod(0x51) && !LabSummary.isPeriod(0x00))
        assertTrue("slider ends", LabSummary.sliderValue(0x00, 0.0) == 0 && LabSummary.sliderValue(0x00, 1.0) == 0x7F &&
            LabSummary.sliderValue(0x00, 2.0) == 0x7F)
        assertEquals("a time is never 0", 1, LabSummary.sliderValue(0x3E, 0.0))
        assertEquals("slider NaN", 0, LabSummary.sliderValue(0x00, Double.NaN))
        assertTrue("slider round trip", abs(LabSummary.sliderFraction(LabSummary.sliderValue(0x00, 0.5)) - 0.5) < 0.01)
        val level = BandParams.all.firstOrNull { it.kind == BandParam.Kind.level }
        assertNotNull("no level parameter", level)
        assertTrue("slider only for a fixed level",
            LabSummary.hasSlider(level!!.id, 0x40) && !LabSummary.hasSlider(level.id, 0xF0) && !LabSummary.hasSlider(level.id, -1))
        BandParams.all.firstOrNull { it.kind != BandParam.Kind.level }?.let {
            assertFalse("no slider for other kinds", LabSummary.hasSlider(it.id, 0x10))
        }
    }

    // MARK: TxQuick.selfCheck

    @Test
    fun txQuickOnAirBarAndLibrarySearch() {
        fun text(s: TxQuick.OnAirState): String? = TxQuick.onAirText(s)
        assertTrue("seconds text",
            TxQuick.secondsText(3000) == "3.0" && TxQuick.secondsText(500) == "0.5" && TxQuick.secondsText(15250) == "15.3")

        var s = TxQuick.OnAirState()
        assertTrue("idle: no bar", text(s) == null && !TxQuick.running(s))
        s = s.copy(lastLabel = "Rainbow", lastAge = 1.0)
        assertEquals("recent send", "SENT: RAINBOW", text(s))
        s = s.copy(transmitting = true)
        assertEquals("sending", "ON AIR: RAINBOW", text(s))
        s = s.copy(sendFailed = true)
        assertEquals("a send that did not go out", "NOT SENT: RAINBOW", text(s))
        s = s.copy(sendFailed = false, transmitting = false, lastAge = TxQuick.lastSendSeconds + 0.1)
        assertNull("an old send leaves the bar", text(s))
        s = s.copy(lastAge = -1.0, transmitting = true, lastLabel = "")
        assertEquals("sending with no label", "ON AIR: SENDING", text(s))
        s = s.copy(transmitting = false)

        s = s.copy(loopOn = true, loopLabel = "Blue wave", loopIntervalMs = 3000)
        assertEquals("loop", "ON AIR: BLUE WAVE · LOOP 3.0 S", text(s))
        assertTrue("a loop runs", TxQuick.running(s))
        s = s.copy(loopWhenEffectEnds = true)
        assertEquals("loop by effect length", "ON AIR: BLUE WAVE · LOOP", text(s))
        s = s.copy(loopLabel = "none")
        assertEquals("loop with no packet named", "ON AIR: LOOP", text(s))
        s = s.copy(showOn = true, showLabel = "Sparkle")
        assertEquals("the show wins over the loop", "ON AIR: SPARKLE · SHOW", text(s))
        s = s.copy(playlistOn = true, playlistIndex = 2, playlistCount = 6, playlistLabel = "Finale")
        assertEquals("playlist", "ON AIR: FINALE · PLAYLIST 3/6", text(s))
        val long = TxQuick.onAirLine(s)
        assertNotNull("no line for a playlist", long)
        long!!
        assertEquals("a line that fits is not cut", long.text, long.fitted(100))
        assertEquals("the label is cut first", "ON AIR: FIN… · PLAYLIST 3/6", long.fitted(27))
        assertEquals("then the rest", "ON AIR: F…", long.fitted(10))
        assertTrue("no room", long.fitted(0) == "" && long.fitted(1) == "…")
        assertEquals("a send's label is cut", "SENT: A LON…", TxQuick.OnAirLine("SENT", "A LONG EFFECT NAME", "").fitted(12))
        val w = TxQuick.OnAirState(wandLoopOn = true, wandLoopLabel = "Red", wandLoopIntervalMs = 1500)
        assertEquals("wand loop", "ON AIR: RED · WAND LOOP 1.5 S", text(w))
        val r = TxQuick.OnAirState(replayOn = true, replayProgress = 4, replayTotal = 20)
        assertTrue("replay", text(r) == "ON AIR: REPLAY 4/20" && TxQuick.running(r))

        assertTrue("empty query matches", TxQuick.matches("Blue Wave", "8301E905", ""))
        assertTrue("label, any case", TxQuick.matches("Blue Wave", "8301E905", " wave "))
        assertTrue("every word", TxQuick.matches("Blue Wave", "8301E905", "wave blue"))
        assertFalse("a missing word", TxQuick.matches("Blue Wave", "8301E905", "wave red"))
        assertTrue("hex", TxQuick.matches("Blue Wave", "8301E905", "e905"))
        assertTrue("hex with spaces", TxQuick.matches("Blue Wave", "8301E905", "83 01 e9"))
        assertFalse("no match", TxQuick.matches("Blue Wave", "8301E905", "ffff"))
        assertFalse("one hex digit is not a hex search", TxQuick.matches("Blue Wave", "8301E905", "9"))
        assertTrue("found text", TxQuick.foundText(0) == "NONE FOUND" && TxQuick.foundText(12) == "12 FOUND")
    }
}
