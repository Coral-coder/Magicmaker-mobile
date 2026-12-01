package com.magicmaker.android.ui

import com.magicmaker.android.core.EffectLink
import com.magicmaker.android.core.EffectPlaylist
import com.magicmaker.android.core.LivePacketSection
import com.magicmaker.android.core.MagicCategory
import com.magicmaker.android.core.MagicPacket
import com.magicmaker.android.core.MapHeatCell
import com.magicmaker.android.core.MapHeatMetric
import com.magicmaker.android.core.MapHeatRadius
import com.magicmaker.android.core.TxLibrary
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The pure rules behind the Standard theme's screens (tabs, skins, TX library, map, IMAGINE). */
class StandardUiRulesTest {

    // MARK: story skins

    @Test
    fun nineSkinsWithTheIPhonesNamesAndRawValues() {
        assertEquals(
            listOf("classic", "rose", "lagoon", "palace", "ball", "savanna", "ice", "storybook", "lair"),
            MMSkin.entries.map { it.rawValue },
        )
        assertEquals(
            listOf(
                "CLASSIC", "ENCHANTED ROSE", "LAGOON", "DESERT PALACE", "MIDNIGHT BALL", "SAVANNA SUNRISE",
                "ICE PALACE", "STORYBOOK", "VILLAIN'S LAIR",
            ),
            MMSkin.entries.map { it.label },
        )
        assertEquals("MMSkin", MMSkin.key)
    }

    @Test
    fun classicIsTheLookTheAppAlwaysHad() {
        val p = MMSkin.classic.palette
        assertEquals(0x060D18, p.navyHex)
        assertEquals(0x0C1E36, p.panelHex)
        assertEquals(0x1E3A5F, p.panelLineHex)
        assertEquals(0x5CE1E6, p.cyanHex)
        assertEquals(0x2A8FA0, p.cyanDimHex)
        assertEquals(0xFFB81C, p.amberHex)
        assertEquals(0xE8F4FF, p.textPrimaryHex)
        assertEquals(0x7FA3C4, p.textDimHex)
        assertEquals(0xFF6B6B, p.errorHex)
        assertEquals(4, p.radius)
        assertFalse(p.serif)
        assertFalse(p.light)
    }

    @Test
    fun skinPalettesMatchTheIPhones() {
        fun row(s: MMSkin): List<Int> = with(s.palette) {
            listOf(navyHex, panelHex, panelLineHex, cyanHex, cyanDimHex, amberHex, textPrimaryHex, textDimHex, errorHex, radius)
        }
        assertEquals(listOf(0x1C0810, 0x3A1220, 0x7A4A2A, 0xE9C46A, 0xB8892C, 0xFF5A78, 0xFFF3DF, 0xC9A58F, 0xFF7A6B, 4), row(MMSkin.rose))
        assertEquals(listOf(0x04202B, 0x0B4756, 0x1F7F86, 0x39D0C8, 0x1F8F8C, 0xFF8F7A, 0xEAFFFB, 0x8FC9C9, 0xFF6B6B, 16), row(MMSkin.lagoon))
        assertEquals(listOf(0x150F3A, 0x27195C, 0x5A3FA8, 0xFFD166, 0xC29A3A, 0x35D0C0, 0xFFF6E0, 0xB9A8E0, 0xFF7A8A, 3), row(MMSkin.palace))
        assertEquals(listOf(0x0B1433, 0x16224D, 0x3A5296, 0xBCDCFF, 0x7FA8E8, 0xFFE9A8, 0xF2F8FF, 0x93A8D6, 0xFF8A9A, 12), row(MMSkin.ball))
        assertEquals(listOf(0x2A0F06, 0x47200D, 0x8A4A1E, 0xFFB347, 0xC97A2A, 0xFFE08A, 0xFFF0D6, 0xD9A57A, 0xFF6B5A, 6), row(MMSkin.savanna))
        assertEquals(listOf(0x0D2A47, 0x17456F, 0x5FA8D8, 0xE8F8FF, 0x8FD3FF, 0x6FD0FF, 0xFFFFFF, 0xA9CFE8, 0xFF8A9A, 2), row(MMSkin.ice))
        assertEquals(listOf(0xF4EAD2, 0xFBF4E2, 0xB8892C, 0xA32A2A, 0x7C1F1F, 0x8A5A00, 0x2B1D10, 0x7A654A, 0xB3261E, 4), row(MMSkin.storybook))
        assertEquals(listOf(0x0A0612, 0x1A0F2C, 0x4A2A80, 0x8DFF4A, 0x5FB52E, 0x8A4DFF, 0xF0E8FF, 0x9A86C0, 0xFF5A7A, 0), row(MMSkin.lair))
        // Serif titles, and the one light skin.
        assertEquals(
            setOf(MMSkin.rose, MMSkin.palace, MMSkin.ball, MMSkin.storybook, MMSkin.lair),
            MMSkin.entries.filter { it.palette.serif }.toSet(),
        )
        assertEquals(listOf(MMSkin.storybook), MMSkin.entries.filter { it.palette.light })
    }

    @Test
    fun skinFromAStoredValue() {
        assertEquals(MMSkin.lagoon, MMSkin.from("lagoon"))
        assertEquals(MMSkin.classic, MMSkin.from(null))
        assertEquals(MMSkin.classic, MMSkin.from("no such skin"))
        // The colour is opaque.
        assertEquals(1f, MMSkin.color(0x123456).alpha, 0f)
        assertEquals(0x12 / 255f, MMSkin.color(0x123456).red, 0.002f)
    }

    @Test
    fun diceIsTheSwiftSequence() {
        // state = state &* 1664525 &+ 1013904223; value = ((state >> 8) & 0xFFFF) / 65535
        var state = 3u
        val dice = MMSkinDice(3)
        repeat(50) {
            state = state * 1664525u + 1013904223u
            val expected = ((state shr 8) and 0xFFFFu).toDouble() / 65535.0
            assertEquals(expected, dice.next(), 0.0)
        }
        val a = MMSkinDice(11)
        val b = MMSkinDice(11)
        repeat(20) {
            val v = a.next()
            assertEquals(v, b.next(), 0.0)
            assertTrue(v in 0.0..1.0)
        }
    }

    // MARK: the tab bar and the ON AIR bar

    @Test
    fun tenTabsMakeTwoRowsOfFive() {
        val rows = gridTabRows((1..10).toList(), 5)
        assertEquals(listOf(listOf(1, 2, 3, 4, 5), listOf(6, 7, 8, 9, 10)), rows)
        assertEquals(listOf(listOf(1, 2, 3), listOf(4)), gridTabRows(listOf(1, 2, 3, 4), 3))
        assertTrue(gridTabRows(emptyList<Int>(), 5).isEmpty())
        // A column count of nothing is one column, never a crash.
        assertEquals(3, gridTabRows(listOf(1, 2, 3), 0).size)
    }

    @Test
    fun onAirTimeLeft() {
        assertNull(onAirLeftText(null))
        assertNull(onAirLeftText(0))
        assertNull(onAirLeftText(-5))
        assertEquals("1 S LEFT", onAirLeftText(1))
        assertEquals("1 S LEFT", onAirLeftText(1000))
        assertEquals("2 S LEFT", onAirLeftText(1001))
        assertEquals("4 S LEFT", onAirLeftText(3600))
    }

    // MARK: IMAGINE

    @Test
    fun imagineLabelsAndFacts() {
        assertEquals("Blue wave", ImagineText.plainLabel("Show: Blue wave"))
        assertEquals("Blue wave", ImagineText.plainLabel("Blue wave"))
        assertEquals("BLUE WAVE", ImagineText.nowPlaying("Show: Blue wave", showOn = true))
        assertEquals("ROLLING THE DICE…", ImagineText.nowPlaying("", showOn = true))
        assertEquals("NOTHING YET — START THE SHOW OR SKIP", ImagineText.nowPlaying("Show: ", showOn = false))
        assertEquals("2.4 S · MOVES · BUZZ", ImagineText.facts(true, "x", 2449, moves = true, buzzes = true))
        assertEquals("2.5 S · STEADY · NO BUZZ", ImagineText.facts(true, "x", 2450, moves = false, buzzes = false))
        assertEquals("BAND IGNORES THIS", ImagineText.facts(false, "Band ignores this", 0, moves = false, buzzes = false))
    }

    // MARK: the TX library

    private fun packet(id: Long, hex: String, label: String) = MagicPacket(
        id = id, hex = hex, label = label, category = MagicCategory.COLOR, typeInfo = "", colors = "", simKey = hex,
    )

    private val red = packet(1, "8301E905000F0F35B0", "Red glow")
    private val blue = packet(2, "8301E905000F0E35B0", "Blue wave")
    private val green = packet(3, "8301E905000F0D35B0", "Green hills")

    @Test
    fun libraryGroupsAreFavouritesThenFoldersThenSections() {
        val all = listOf(red, blue, green)
        val favourites = setOf(TxLibrary.canonical(blue.hex))
        val folders = mapOf(TxLibrary.canonical(red.hex) to "Parade", TxLibrary.canonical(green.hex) to "castle")
        val groups = TxGroups.build(all, favourites, folders, LivePacketSection.entries.toSet())

        assertEquals(TxGroups.FAVOURITES, groups[0].key)
        assertEquals(listOf(blue), groups[0].packets)
        assertFalse(groups[0].builtIn)
        // Folders in name order, whatever their case.
        assertEquals(TxGroups.folderKey("castle"), groups[1].key)
        assertEquals("castle", groups[1].folder)
        assertEquals(listOf(green), groups[1].packets)
        assertEquals(TxGroups.folderKey("Parade"), groups[2].key)
        assertEquals("PARADE", groups[2].title)
        // Every packet is still in its section.
        val sections = groups.drop(3)
        assertTrue(sections.isNotEmpty())
        assertTrue(sections.all { it.builtIn && it.folder == null })
        assertEquals(3, sections.sumOf { it.packets.size })
        // The keys are the iPhone's, and never a section's name.
        assertEquals("*FAV", TxGroups.FAVOURITES)
        assertEquals("*F:Parade", TxGroups.folderKey("Parade"))
        assertTrue(LivePacketSection.entries.none { it.name.startsWith("*") })
    }

    @Test
    fun libraryGroupsLeaveOutWhatIsEmptyOrHidden() {
        val all = listOf(red, blue)
        val none = TxGroups.build(all, emptySet(), emptyMap(), LivePacketSection.entries.toSet())
        assertTrue(none.all { it.builtIn })
        // The CLASS filter hides sections but never the user's own groups.
        val hidden = TxGroups.build(all, setOf(TxLibrary.canonical(red.hex)), emptyMap(), emptySet())
        assertEquals(listOf(TxGroups.FAVOURITES), hidden.map { it.key })
        // A favourite that is not in the library makes no group; the same hex twice is one row.
        val twice = TxGroups.build(listOf(red, red.copy(id = 9)), setOf(TxLibrary.canonical(red.hex), "8301FFFF"), emptyMap(), emptySet())
        assertEquals(1, twice.single().packets.size)
        assertTrue(TxGroups.build(emptyList(), setOf("8301FFFF"), mapOf("8301FFFF" to "x"), LivePacketSection.entries.toSet()).isEmpty())
    }

    @Test
    fun librarySearchAndLastSent() {
        val all = listOf(red, blue, green)
        assertTrue(TxGroups.search(all, "   ").isEmpty())
        assertEquals(listOf(blue), TxGroups.search(all, "blue"))
        assertEquals(listOf(blue), TxGroups.search(all, "WAVE blue"))
        assertTrue(TxGroups.search(all, "purple").isEmpty())
        assertNull(TxGroups.lastSentLine("Blue wave", ""))
        assertEquals("LAST: BLUE WAVE", TxGroups.lastSentLine(" Blue wave ", blue.hex))
        assertTrue(TxGroups.lastSentLine("", blue.hex)!!.startsWith("LAST: 8301"))
    }

    @Test
    fun playlistTimeChoicesCycle() {
        assertEquals(0, TxDialogRules.secondCycle.first())
        assertEquals(EffectPlaylist.secondChoices, TxDialogRules.secondCycle.drop(1))
        assertEquals(2, TxDialogRules.nextSeconds(0))
        assertEquals(8, TxDialogRules.nextSeconds(5))
        assertEquals(0, TxDialogRules.nextSeconds(60))
        // A time that is not a choice steps to the next larger one, or round to ENDS.
        assertEquals(8, TxDialogRules.nextSeconds(7))
        assertEquals(0, TxDialogRules.nextSeconds(600))
        assertEquals("Imported effect", TxDialogRules.importName("  "))
        assertEquals("Blue wave", TxDialogRules.importName(" Blue wave "))
    }

    @Test
    fun onlyAMagicmakerLinkIsOffered() {
        PendingEffectLink.text = null
        assertFalse(PendingEffectLink.offer(null))
        assertFalse(PendingEffectLink.offer("https://example.com/?hex=8301"))
        assertFalse(PendingEffectLink.offer("magicmaker" + "x".repeat(5000)))
        assertFalse(PendingEffectLink.offer("magicmaker://effect?hex=" + "0".repeat(5000)))
        assertNull(PendingEffectLink.text)
        val link = EffectLink.encode("Blue wave", blue.hex)
        assertTrue(PendingEffectLink.offer("  $link "))
        assertEquals(link, PendingEffectLink.text)
        assertEquals("Blue wave", EffectLink.decode(PendingEffectLink.text!!)!!.label)
        PendingEffectLink.text = null
    }

    // MARK: the map's heat

    private fun cell(key: String, count: Int, best: Int) = MapHeatCell(key, 1.0, 2.0, count, best, best * count)

    @Test
    fun heatSpotsAreTheHeaviestLightestFirst() {
        // By signal a cell's strength is its best RSSI + 100: 60, 30, 1 and 10 here.
        val cells = listOf(cell("a", 3, -40), cell("b", 3, -70), cell("c", 3, -99), cell("d", 3, -90))
        val spots = mapHeatSpots(cells, MapHeatMetric.signal)
        // "c" weighs under 0.02 of the top cell: too faint to draw.
        assertEquals(3, spots.size)
        assertEquals(10.0 / 60, spots[0].weight, 1e-9)
        assertEquals(0.5, spots[1].weight, 1e-9)
        assertEquals(1.0, spots[2].weight, 1e-9)
        // Only the heaviest when there are more than the limit, still lightest first.
        assertEquals(listOf(0.5, 1.0), mapHeatSpots(cells, MapHeatMetric.signal, limit = 2).map { it.weight })
        assertTrue(mapHeatSpots(emptyList(), MapHeatMetric.signal).isEmpty())
        assertTrue(mapHeatSpots(cells, MapHeatMetric.packets, limit = 0).isEmpty())
    }

    @Test
    fun heatColourIsSeeThroughAndRadiusSteps() {
        val faint = mapHeatArgb(0.0)
        val strong = mapHeatArgb(1.0)
        assertTrue(kotlin.math.abs((faint ushr 24) - (0.22 * 255).toInt()) <= 1)
        assertTrue(kotlin.math.abs((strong ushr 24) - (0.50 * 255).toInt()) <= 1)
        assertNotEquals(faint and 0xFFFFFF, strong and 0xFFFFFF)
        // Out of range weights do not leave the alpha range.
        assertEquals(strong ushr 24, mapHeatArgb(7.0) ushr 24)
        assertEquals(MapHeatRadius.medium, nextHeatRadius(MapHeatRadius.small))
        assertEquals(MapHeatRadius.large, nextHeatRadius(MapHeatRadius.medium))
        assertEquals(MapHeatRadius.small, nextHeatRadius(MapHeatRadius.large))
    }

    @Test
    fun scanControlsBarSummary() {
        assertEquals("SCAN:ON | LOG:REC | RX:12", scanControlsSummary(scanActive = true, recording = true, heard = 12))
        assertEquals("SCAN:OFF | RX:0", scanControlsSummary(scanActive = false, recording = false, heard = 0))
    }

    // MARK: settings

    @Test
    fun keepAwakeLineSaysWhatItDoesNow() {
        assertTrue(keepAwakeExplanation(active = true, running = true).startsWith("STREAMING WAKE PINGS"))
        assertTrue(keepAwakeExplanation(active = false, running = false).contains("STARTS THE SERVICE"))
        assertTrue(keepAwakeExplanation(active = false, running = true).startsWith("OFF."))
        assertNotEquals(
            keepAwakeExplanation(active = false, running = true),
            keepAwakeExplanation(active = false, running = false),
        )
    }
}
