package com.magicmaker.android.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/**
 * The parts of the Android catch-up that iOS has no check of its own for: share links
 * (EffectLink), the show playlist (EffectPlaylist), "more like this" (BandVariations), the band
 * display choice and the dot face (BandDisplay), the TX library's favourites and folders
 * (TxLibrary: the pure half of MagicStore), and the transmit engine's pacing rules (TxPacing).
 */
class TxFeaturesTest {
    private val effect = "8301E100E90A00250FB5B2B9B6A430B0"

    // MARK: EffectLink

    @Test
    fun effectLinkEncodesAndDecodes() {
        assertEquals("magicmaker://effect?hex=$effect&name=Blue%20wave", EffectLink.encode("Blue wave", effect))
        assertEquals("magicmaker://effect?hex=$effect", EffectLink.encode("  \n ", effect))
        // The hex goes in canonical form.
        assertEquals("magicmaker://effect?hex=$effect", EffectLink.encode("", "e1 00 e9 0a 00 25 0f b5 b2 b9 b6 a4 30 b0"))
        val back = EffectLink.decode(EffectLink.encode("Blue wave · 2", effect))
        assertEquals(EffectLink.Decoded("Blue wave · 2", effect), back)
        // Unreserved characters stay, everything else is %XX of its UTF-8 bytes.
        assertEquals("A-b_c.d~9", EffectLink.percentEncode("A-b_c.d~9"))
        assertEquals("caf%C3%A9%20%26%20%2B", EffectLink.percentEncode("café & +"))
        assertEquals("café & +", EffectLink.percentDecode("caf%C3%A9%20%26%20%2B"))
        assertEquals("a b", EffectLink.percentDecode("a+b"))
        assertEquals("100%", EffectLink.percentDecode("100%"))
        assertEquals("%zz", EffectLink.percentDecode("%zz"))
        // A link anywhere in a text, any case of the scheme, ends at white space; a fragment is dropped.
        assertEquals(EffectLink.Decoded("Hi there", effect),
            EffectLink.decode("Look at this: MAGICMAKER://effect/?name=Hi+there&hex=$effect#x and more"))
        assertEquals(EffectLink.Decoded("", effect), EffectLink.decode("magicmaker://effect?hex=${effect.lowercase()}"))
        // The first hex and the first name count.
        assertEquals(EffectLink.Decoded("a", effect), EffectLink.decode("magicmaker://effect?hex=$effect&hex=8301E9&name=a&name=b"))
        assertNull("no hex", EffectLink.decode("magicmaker://effect?name=x"))
        assertNull("no query", EffectLink.decode("magicmaker://effect"))
        assertNull("bad hex", EffectLink.decode("magicmaker://effect?hex=zz"))
        assertNull("odd digits", EffectLink.decode("magicmaker://effect?hex=8301E"))
        // Bare hex, with the separators people put between bytes.
        assertEquals(EffectLink.Decoded("", effect), EffectLink.decode(" 83:01:e1-00 e9,0a 00 25 0f b5 b2 b9 b6 a4 30 b0\n"))
        assertNull(EffectLink.decode("hello"))
        assertNull(EffectLink.decode(""))
        assertNull(EffectLink.decode("83"))
        // Labels: one line, trimmed, at most 60 characters.
        assertEquals("a b c", EffectLink.cleanLabel("  a\nb\tc  "))
        assertEquals(EffectLink.maxLabel, EffectLink.cleanLabel("x".repeat(200)).length)
        assertEquals(60, EffectLink.decode(EffectLink.encode("y".repeat(90), effect))!!.label.length)
        assertTrue(EffectLink.prefix.startsWith(EffectLink.scheme + "://"))
    }

    // MARK: EffectPlaylist

    @Test
    fun effectPlaylistListWork() {
        var list: List<PlaylistEntry> = emptyList()
        list = EffectPlaylist.adding(list, "One", effect.lowercase(), 5)
        list = EffectPlaylist.adding(list, "Two", "8301E100E90500250EFBB0", 0)
        list = EffectPlaylist.adding(list, "One again", effect, 9000)
        assertEquals(listOf(1, 2, 3), list.map { it.id })
        assertEquals("canonical, upper case", effect, list[0].hex)
        assertEquals("seconds clamp", EffectPlaylist.maxSeconds, list[2].seconds)
        assertEquals("an empty hex adds nothing", list, EffectPlaylist.adding(list, "x", "", 5))
        // Ids are never reused while a higher one is in the list.
        val less = EffectPlaylist.removing(list, 2)
        assertEquals(listOf(1, 3), less.map { it.id })
        assertEquals(4, EffectPlaylist.adding(less, "n", effect, 1).last().id)
        assertEquals(list, EffectPlaylist.removing(list, 99))
        // Moving: ends stay ends.
        assertEquals(listOf(2, 1, 3), EffectPlaylist.moving(list, 1, 1).map { it.id })
        assertEquals(listOf(3, 1, 2), EffectPlaylist.moving(list, 3, -5).map { it.id })
        assertEquals(list, EffectPlaylist.moving(list, 1, -1))
        assertEquals(list, EffectPlaylist.moving(list, 99, 1))
        assertEquals(0, EffectPlaylist.settingSeconds(list, 1, -4)[0].seconds)
        assertEquals(30, EffectPlaylist.settingSeconds(list, 2, 30)[1].seconds)
        assertTrue(EffectPlaylist.timeText(0) == "ENDS" && EffectPlaylist.timeText(5) == "5 S")
        assertTrue(EffectPlaylist.clampSeconds(-1) == 0 && EffectPlaylist.clampSeconds(601) == 600)
        // Next position.
        assertEquals(1, EffectPlaylist.next(0, 3, false))
        assertNull(EffectPlaylist.next(2, 3, false))
        assertEquals(0, EffectPlaylist.next(2, 3, true))
        assertNull(EffectPlaylist.next(0, 0, true))
        assertEquals(0, EffectPlaylist.next(-5, 3, false))
        // Full at the limit.
        var full: List<PlaylistEntry> = emptyList()
        for (i in 0 until EffectPlaylist.limit + 5) full = EffectPlaylist.adding(full, "e$i", effect, 1)
        assertEquals(EffectPlaylist.limit, full.size)
        // Saved as JSON and back; the iPhone app's JSON reads the same.
        val odd = EffectPlaylist.adding(list, "Quote \" back\\slash\nline · é", effect, 3)
        assertEquals(odd, EffectPlaylist.decode(EffectPlaylist.encode(odd)))
        assertEquals(listOf(PlaylistEntry(7, "Finale", effect, 0)),
            EffectPlaylist.decode("[ {\"seconds\" : 0, \"hex\":\"$effect\", \"label\":\"Finale\", \"id\":7} ]"))
        assertTrue(EffectPlaylist.decode(null).isEmpty() && EffectPlaylist.decode("").isEmpty() && EffectPlaylist.decode("junk").isEmpty())
        assertTrue("an entry without a field refuses the list", EffectPlaylist.decode("[{\"id\":1,\"label\":\"a\"}]").isEmpty())
        assertEquals("[]", EffectPlaylist.encode(emptyList()))
        assertEquals(listOf(2, 3, 5, 8, 10, 15, 20, 30, 45, 60), EffectPlaylist.secondChoices)
    }

    // MARK: BandVariations

    @Test
    fun variationsDifferPlayAndKeepToOneChange() {
        val rng = Random(42)
        var total = 0
        for (look in BandBlocks.looks) {
            val original = HexUtils.canonicalHex(look.hex).uppercase()
            val made = BandVariations.of(look.hex, 8, rng)
            total += made.size
            assertEquals("${look.name}: variations differ from each other", made.size, made.map { it.hex }.toSet().size)
            for (v in made) {
                assertTrue("${look.name}: a variation is not the original", v.hex != original)
                assertEquals("canonical", HexUtils.canonicalHex(v.hex).uppercase(), v.hex)
                val c = BandCheck.check(v.hex)
                assertTrue("${look.name} -> ${v.label} ${v.hex}: ${c.headline}", c.plays && c.lit && c.level != BandCheck.Level.bad)
                assertTrue("a label says what changed", v.label.isNotEmpty())
            }
        }
        assertTrue("the looks have many variations ($total)", total > BandBlocks.looks.size * 4)
        val five = BandBlocks.looks.first { it.name == "Five colours" }.hex
        val labels = (0 until 6).flatMap { BandVariations.of(five, 8, Random(it)) }.map { it.label }
        assertTrue("colours change: $labels", labels.any { it.startsWith("Colours ") })
        assertTrue("timing changes: $labels", labels.any { it.contains(" · ") && (it.startsWith("Faster") || it.startsWith("Slower") ||
            it.startsWith("Longer") || it.startsWith("Shorter") || it.startsWith("New pace") || it.startsWith("Fade") || it.startsWith("No fade")) })
        assertTrue("the motion changes: $labels", labels.any { it.startsWith("Same colours · ") })
        // A scene sequence gets new colours scene by scene.
        val seq = BandScenes.starting("8301E100E90900250FB5B2B9B6A4B0")
        assertNotNull(seq)
        val ofSeq = (0 until 4).flatMap { BandVariations.of(seq!!, 6, Random(it)) }
        assertTrue("scenes recolour", ofSeq.any { it.label == "New colours, same scenes" && BandScenes.scenes(it.hex) != null })
        // Nothing to vary.
        assertTrue(BandVariations.of("8301CC03000100", 5, rng).isEmpty())
        assertTrue(BandVariations.of(five, 0, rng).isEmpty())
        assertTrue(BandVariations.of("", 5, rng).isEmpty())
    }

    // MARK: BandDisplay / BandTimelineCache / BandDotFace

    @Test
    fun bandDisplayModeInheritsUntilChosen() {
        val main = CorePrefs.main
        val ui = CorePrefs.ui
        try {
            CorePrefs.main = MemoryKeyValueStore()
            CorePrefs.ui = MemoryKeyValueStore()
            assertTrue("the Standard theme shows the smooth band", BandDisplay.mode == BandDisplayMode.smooth && !BandDisplay.isChosen)
            CorePrefs.ui.putString(BandDisplay.themeKey, "VFD")
            assertEquals("the VFD theme shows the dot matrix", BandDisplayMode.dotMatrix, BandDisplay.mode)
            CorePrefs.main.putBoolean(BandDisplay.legacyStandardBandKey, true)
            assertEquals("unless its old switch was on", BandDisplayMode.smooth, BandDisplay.inherited)
            BandDisplay.set(BandDisplayMode.dotMatrix)
            assertTrue("a choice holds", BandDisplay.isChosen && BandDisplay.mode == BandDisplayMode.dotMatrix && !BandDisplay.isSmooth)
            assertEquals("dots", CorePrefs.main.getString("band_display_mode"))
            CorePrefs.ui.putString(BandDisplay.themeKey, "standard")
            assertEquals("in both themes", BandDisplayMode.dotMatrix, BandDisplay.mode)
            CorePrefs.main.putString(BandDisplay.key, "nonsense")
            assertTrue("a bad stored value is no choice", !BandDisplay.isChosen && BandDisplay.mode == BandDisplayMode.smooth)
            assertTrue(BandDisplayMode.dotMatrix.label == "DOT MATRIX" && BandDisplayMode.smooth.label == "SMOOTH" &&
                BandDisplayMode.from("smooth") == BandDisplayMode.smooth && BandDisplayMode.smooth.id == "smooth")
        } finally {
            CorePrefs.main = main
            CorePrefs.ui = ui
        }
    }

    @Test
    fun timelineCacheAndDotFace() {
        val tl = BandTimelineCache.timeline(effect)
        assertNotNull(tl)
        assertTrue("built once", BandTimelineCache.timeline(effect) === tl)
        assertTrue(BandTimelineCache.plays(effect) && !BandTimelineCache.plays("8301CC03000100") && !BandTimelineCache.plays(""))
        assertEquals(tl!!.leds(0), BandTimelineCache.leds(effect, 0.0))
        // It loops with a gap of dark.
        val loop = (tl.totalMs + 600) / 1000.0
        assertEquals(BandTimelineCache.leds(effect, 0.1), BandTimelineCache.leds(effect, 0.1 + loop))
        assertEquals(List(5) { BandRGB.off }, BandTimelineCache.leds("8301CC03000100", 1.0))
        assertEquals(tl.leds(0), BandTimelineCache.leds(tl, Double.NaN))

        val dim = BandDotFace.Dim(40, 20, 0)
        val red = BandFaceRender.Led(1.0, 0.0, 0.0)
        val n = 55
        val dots = BandDotFace.cells(listOf(red, null, null, null, null), BandFaceStyle(), n, dim, outline = true)
        assertEquals(n * n * 3, dots.size)
        fun at(img: IntArray, x: Int, y: Int): Triple<Int, Int, Int> { val i = (y * n + x) * 3; return Triple(img[i], img[i + 1], img[i + 2]) }
        assertEquals("the centre LED is a red disc", Triple(255, 0, 0), at(dots, 27, 27))
        assertEquals("the outline is drawn in the dim colour", Triple(40, 20, 0), at(dots, 10, 0))
        assertEquals("the corners are cut", Triple(0, 0, 0), at(dots, 0, 0))
        // An off LED is a dotted ring: some dim cells round its spot, none in its middle.
        assertEquals("an off LED has a dark middle", Triple(0, 0, 0), at(dots, 8 + 5, 8 + 5))
        var ring = 0
        for (y in 8 until 19) for (x in 8 until 19) if (at(dots, x, y) == Triple(40, 20, 0)) ring += 1
        assertTrue("an off LED is a dotted ring ($ring)", ring in 6..30)
        val plain = BandDotFace.cells(listOf(red), BandFaceStyle(), n, dim, outline = false)
        assertEquals("no outline", Triple(0, 0, 0), at(plain, 10, 0))
        // A diffused style: BandFaceRender's picture in six levels a channel.
        val glow = BandDotFace.cells(listOf(red, null, null, null, null), BandFaceStyle(kind = BandFaceStyle.Kind.glow), n, dim, outline = false)
        assertTrue("six levels a channel", glow.all { it % 51 == 0 })
        assertTrue("the centre glows red", at(glow, 27, 30).first >= 102 && at(glow, 27, 30).third == 0)
        // Small faces, and sizes that are not drawn.
        for (small in listOf(5, 17, 25, 50)) assertEquals(small * small * 3, BandDotFace.cells(listOf(red), BandFaceStyle(), small, dim, false).size)
        assertTrue(BandDotFace.cells(listOf(red), BandFaceStyle(), 4, dim, false).isEmpty() &&
            BandDotFace.cells(listOf(red), BandFaceStyle(), 161, dim, false).isEmpty())
    }

    // MARK: TxLibrary (favourites and folders)

    @Test
    fun favouritesAndFolders() {
        val a = effect
        val b = "8301E100E90500250EFBB0"
        // Favourites.
        var fav = TxLibrary.favourites(listOf(a.lowercase(), "", "E100E90500250EFBB0"))
        assertEquals("canonical hexes", setOf(a, b), fav)
        assertNull("already a favourite", TxLibrary.settingFavourite(fav, a, true))
        assertNull("no packet", TxLibrary.settingFavourite(fav, "", true))
        fav = TxLibrary.settingFavourite(fav, a.lowercase(), false)!!
        assertEquals(setOf(b), fav)
        assertNull("not a favourite", TxLibrary.settingFavourite(fav, a, false))
        assertEquals(setOf(a, b), TxLibrary.settingFavourite(fav, a, true))

        // Folder names: one line, trimmed, at most 24 characters, no "|".
        assertEquals("My show", TxLibrary.folderName("  My   show \n"))
        assertEquals("a b", TxLibrary.folderName("a|b"))
        assertEquals(TxLibrary.maxFolderName, TxLibrary.folderName("x".repeat(40)).length)
        assertEquals("", TxLibrary.folderName(" | "))

        // Folders: create by assigning, case-insensitive match, move, take out.
        var folders: Map<String, String> = emptyMap()
        folders = TxLibrary.settingFolder(folders, a, "Fireworks")!!
        assertEquals(mapOf(a to "Fireworks"), folders)
        assertNull("already there", TxLibrary.settingFolder(folders, a.lowercase(), "Fireworks"))
        folders = TxLibrary.settingFolder(folders, b, "  fireworks ")!!
        assertEquals("a name that only differs in case means that folder", "Fireworks", folders[b])
        assertEquals(listOf("Fireworks"), TxLibrary.folderNames(folders))
        folders = TxLibrary.settingFolder(folders, b, "calm")!!
        assertEquals("sorted without regard to case", listOf("calm", "Fireworks"), TxLibrary.folderNames(folders))
        assertNull("no packet", TxLibrary.settingFolder(folders, "", "x"))
        assertNull("not in a folder", TxLibrary.settingFolder(emptyMap(), a, null))
        // Stored as "HEX|name" lines and back.
        val lines = TxLibrary.folderLines(folders)
        assertEquals(listOf("$b|calm", "$a|Fireworks").sorted(), lines)
        assertEquals(folders, TxLibrary.folders(lines))
        assertEquals("bad lines are dropped", mapOf(a to "X"), TxLibrary.folders(listOf("nobar", "|name", "$a|X", "$b|  ")))
        // Rename and delete a folder (Android only).
        val renamed = TxLibrary.renamingFolder(folders, "FIREWORKS", "Finale")!!
        assertEquals(mapOf(a to "Finale", b to "calm"), renamed)
        assertEquals("renaming into an existing folder joins it", mapOf(a to "calm", b to "calm"),
            TxLibrary.renamingFolder(folders, "Fireworks", "CALM"))
        assertEquals("a change of case only", mapOf(a to "FIREWORKS", b to "calm"), TxLibrary.renamingFolder(folders, "Fireworks", "FIREWORKS"))
        assertNull("no such folder", TxLibrary.renamingFolder(folders, "nope", "x"))
        assertNull("the same name", TxLibrary.renamingFolder(folders, "Fireworks", "Fireworks"))
        val deleted = TxLibrary.renamingFolder(folders, "calm", null)!!
        assertEquals(mapOf(a to "Fireworks"), deleted)
        folders = TxLibrary.settingFolder(deleted, a, " ")!!
        assertTrue("taking the last packet out ends the folder", folders.isEmpty() && TxLibrary.folderNames(folders).isEmpty())

        // The playlist's checks.
        assertEquals("Nothing to add", TxLibrary.playlistRefusal(emptyList(), ""))
        assertNull(TxLibrary.playlistRefusal(emptyList(), a))
        val tooLong = "8301CC0400010080E100E91A00252905151219160448A1D00EFFD14DF419D146060FD04E20B1"
        assertNotNull("too long to advertise", TxLibrary.playlistRefusal(emptyList(), tooLong))
        var full: List<PlaylistEntry> = emptyList()
        for (i in 0 until EffectPlaylist.limit) full = EffectPlaylist.adding(full, "e", a, 1)
        assertEquals("Playlist is full (100)", TxLibrary.playlistRefusal(full, a))
        // The iPhone app's key names.
        assertTrue(TxLibrary.favouritesKey == "tx_favourite_hexes" && TxLibrary.foldersKey == "tx_packet_folders" &&
            TxLibrary.playlistKey == "tx_show_playlist_json" && TxLibrary.playlistLoopKey == "tx_playlist_loop")
    }

    // MARK: TxPacing (the transmit engine's rules)

    @Test
    fun pacingOfLoopsShowAndPlaylist() {
        assertTrue(TxPacing.clampInterval(10) == 500 && TxPacing.clampInterval(90_000) == 60_000 && TxPacing.clampInterval(3000) == 3000)
        val length = BandCheck.check(effect).durationMs
        assertTrue("the effect has a length", length > 0)
        assertEquals(length, TxPacing.effectLengthMs(effect))
        assertTrue(TxPacing.effectLengthMs(null) == 0 && TxPacing.effectLengthMs("") == 0 && TxPacing.effectLengthMs("8301CC03000100") == 0)
        // On a timer: the interval. When the effect ends: its own length plus a little, clamped.
        assertEquals(3000, TxPacing.gapMs(false, effect, 3000))
        assertEquals(TxPacing.clampInterval(length + 150), TxPacing.gapMs(true, effect, 3000))
        assertEquals("a packet the band does not play keeps the interval", 3000, TxPacing.gapMs(true, "8301CC03000100", 3000))
        assertEquals(3000, TxPacing.gapMs(true, null, 3000))
        val long = BandComposer.compose(BandComposer.Layout.all, listOf(0x15), BandComposer.Motion.still, 0,
            BandComposer.Timing(startDelay = 0, hold = 0, speed = 3, fade = 3, repeats = 15), BandComposer.Reach.plain, 1)
        assertEquals("a very long effect waits at most a minute", 60_000, TxPacing.gapMs(true, long, 3000))
        // Playlist entries: their seconds, else the effect's length, else the default time.
        assertEquals(8000, TxPacing.playlistGapMs(PlaylistEntry(1, "a", effect, 8)))
        assertEquals(60_000, TxPacing.playlistGapMs(PlaylistEntry(1, "a", effect, 600)))
        assertEquals(TxPacing.clampInterval(length + 150), TxPacing.playlistGapMs(PlaylistEntry(1, "a", effect, 0)))
        assertEquals(5000, TxPacing.playlistGapMs(PlaylistEntry(1, "a", "8301CC03000100", 0)))
        // The playlist's order: in turn, round again when looping, finished otherwise.
        assertEquals(TxPacing.PlaylistStep.Play(0), TxPacing.playlistStep(0, 3, false))
        assertEquals(TxPacing.PlaylistStep.Play(2), TxPacing.playlistStep(2, 3, false))
        assertEquals(TxPacing.PlaylistStep.Stop("Playlist finished"), TxPacing.playlistStep(3, 3, false))
        assertEquals(TxPacing.PlaylistStep.Play(0), TxPacing.playlistStep(3, 3, true))
        assertEquals(TxPacing.PlaylistStep.Stop("Playlist is empty"), TxPacing.playlistStep(0, 0, true))
        assertEquals("entries removed while it plays", TxPacing.PlaylistStep.Play(0), TxPacing.playlistStep(7, 2, true))
        assertEquals(TxPacing.PlaylistStep.Play(0), TxPacing.playlistStep(-3, 2, false))
    }

    @Test
    fun showStepUsesClassicOnlyWhenNothingIsRuledOut() {
        val classic = BandShowGenerator.Made("Show: classic", "8301E100E90500250EFBB3")
        var classics = 0
        val rng = Random(5)
        for (i in 0 until 200) {
            val made = TxPacing.nextShowStep(BandShowOptions.all, true, rng) { classic }
            if (made == classic) classics += 1
        }
        assertTrue("about one step in five is a classic one ($classics)", classics in 20..70)
        // TUNE THE SHOW restricts something: never a classic step.
        val tuned = BandShowOptions.all.copy(noFlashing = true)
        for (i in 0 until 200) {
            val made = TxPacing.nextShowStep(tuned, true, rng) { classic }
            assertTrue("no classic step in a tuned show", made.label != classic.label)
            assertFalse(BandShowOptions.flashes(made.hex))
        }
        // Buzz off: every step goes out with its buzz removed.
        var hadBuzz = 0
        for (i in 0 until 200) {
            val loud = TxPacing.nextShowStep(BandShowOptions.all, true, Random(i)) { classic }
            val quiet = TxPacing.nextShowStep(BandShowOptions.all, false, Random(i)) { classic }
            if (BandComposer.buzz(loud.hex) != 0) hadBuzz += 1
            assertEquals("no buzz: ${quiet.label} ${quiet.hex}", 0, BandComposer.buzz(quiet.hex))
            assertEquals(loud.label, quiet.label)
        }
        assertTrue("some steps buzz when allowed ($hadBuzz)", hadBuzz > 10)
        // The real classic steps are packets too.
        val real = TxPacing.nextShowStep(BandShowOptions.all, true, Random(0))
        assertTrue(real.hex.isNotEmpty() && real.label.startsWith("Show"))
    }

    // MARK: CorePrefs

    @Test
    fun memoryStoreReadsWhateverTypeWasStored() {
        val s = MemoryKeyValueStore()
        assertTrue(s.getString("k") == null && s.getBoolean("k") == null && s.getInt("k") == null && s.getStrings("k").isEmpty())
        s.putString("k", "12")
        assertTrue(s.getString("k") == "12" && s.getInt("k") == 12 && s.getBoolean("k") == false)
        s.putBoolean("k", true)
        assertTrue(s.getBoolean("k") == true && s.getString("k") == "true")
        s.putInt("k", 0)
        assertTrue(s.getInt("k") == 0 && s.getBoolean("k") == false)
        s.putStrings("k", listOf("b", "a"))
        assertTrue(s.getStrings("k") == listOf("b", "a") && s.getString("k") == null)
        s.remove("k")
        assertNull(s.getString("k"))
    }

    @Test
    fun miniJsonReadsWhatTheAppsWrite() {
        assertEquals(mapOf("a" to 1L, "b" to listOf(true, null, "x\n\"é"), "c" to 1.5),
            MiniJson.parse(" {\"a\":1, \"b\" : [true,null,\"x\\n\\\"\\u00e9\"], \"c\":1.5} "))
        assertEquals(emptyList<Any?>(), MiniJson.parse("[]"))
        assertTrue(MiniJson.parse("[1,") === MiniJson.invalid && MiniJson.parse("") === MiniJson.invalid &&
            MiniJson.parse("{} x") === MiniJson.invalid)
        assertNull(MiniJson.parse("null"))
    }
}
