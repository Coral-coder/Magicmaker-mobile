package com.magicmaker.android.core

import kotlin.random.Random

// Mirror of iOS BandShowGenerator.swift.

/**
 * Makes new effects for the random show out of everything the Lab can build: a colour layout,
 * palette or any-colour values, a motion (rotate, shuffle, a built-in, a built-in with a knob
 * turned, a parameter-built motion, or a scene sequence), timing and sometimes a buzz. Every
 * result is checked with the band engine: it is only returned when the band plays it and lights.
 */
object BandShowGenerator {
    /** A generated effect: its label for the log and the packet. */
    data class Made(val label: String, val hex: String)

    /** Palette entries that are visible colours (00...1C). */
    private const val colourCount: Int = 0x1D

    private fun pick(n: Int, rng: Random): Int = if (n <= 1) 0 else rng.nextInt(n)

    private fun colours(n: Int, rng: Random): List<Int> {
        val out = ArrayList<Int>()
        var guardCount = 0
        while (out.size < n && guardCount < 60) {
            guardCount += 1
            val c = pick(colourCount, rng)
            if (!out.contains(c) || guardCount > 40) out.add(c)
        }
        return out
    }

    private fun one(rng: Random): Made? {
        val layouts = listOf(BandComposer.Layout.all, BandComposer.Layout.centreRing, BandComposer.Layout.centreRing,
            BandComposer.Layout.five, BandComposer.Layout.five, BandComposer.Layout.five)
        val layout = layouts[pick(layouts.size, rng)]
        val cols = colours(maxOf(1, layout.colourCount), rng)
        val hold = pick(3, rng)
        val speed = pick(4, rng)
        val fade = pick(4, rng)
        val repeats = 2 + pick(6, rng)
        val timing = BandComposer.Timing(startDelay = 0, hold = hold, speed = speed, fade = fade, repeats = repeats)
        val buzz = if (pick(5, rng) == 0) 1 + pick(11, rng) else 0
        var hex = BandComposer.compose(layout, cols, BandComposer.Motion.still, buzz, timing, BandComposer.Reach.everyone, 1)
        var name = "Steady"
        val kind = pick(20, rng)
        if (kind < 2) {
            name = "Steady"
        } else if (kind < 5) {
            val m: BandComposer.Motion = if (pick(2, rng) == 0) BandComposer.Motion.rotate else BandComposer.Motion.shuffle
            val e = BandComposer.settingMotion(hex, m) ?: return null
            hex = e; name = BandBlocks.motionName(m)
        } else if (kind < 10) {
            // A built-in, mostly the ones that animate your colours.
            val pool = BandBlocks.builtIns.filter { it.featured && (it.usesColours || pick(3, rng) == 0) }
            if (pool.isEmpty()) return null
            val b = pool[pick(pool.size, rng)]
            val e = BandComposer.settingMotion(hex, BandComposer.Motion.builtIn(b.id)) ?: return null
            hex = e; name = b.name
        } else if (kind < 13) {
            // A built-in with one of its knobs turned.
            val pool = knobbed
            if (pool.isEmpty()) return null
            val b = pool[pick(pool.size, rng)]
            var e = BandComposer.settingMotion(hex, BandComposer.Motion.builtIn(b.id)) ?: return null
            val knobs = BandCall.arguments(b.id)
            val knob = knobs[pick(knobs.size, rng)]
            val first = knob.params.firstOrNull()
            if (first != null) {
                val options = BandParams.options(first)
                if (options.isNotEmpty()) {
                    BandCall.setting(e, knob.index, options[pick(options.size, rng)].value)?.let { e = it }
                }
            }
            hex = e; name = b.name + ", " + knob.name.lowercase() + " turned"
        } else if (kind < 17) {
            val r = BandBlocks.recipes[pick(BandBlocks.recipes.size, rng)]
            val e = BandComposer.settingMotion(hex, BandComposer.Motion.custom(r.bytes)) ?: return null
            hex = e; name = r.name
        } else {
            // A scene sequence: two to four looks in turn.
            val count = 2 + pick(3, rng)
            val scenes = ArrayList<BandScenes.Scene>()
            val holds = listOf(2, 3, 4, 5, 6, 8, 10)
            for (i in 0 until count) {
                val two = count <= 3 && pick(2, rng) == 0
                val c = colours(2, rng)
                val step = if (two) BandComposer.colourStep(BandComposer.Layout.centreRing, c)
                else BandComposer.colourStep(BandComposer.Layout.all, c)
                scenes.add(BandScenes.Scene(step, holds[pick(holds.size, rng)]))
            }
            val e = BandScenes.setting(hex, scenes) ?: return null
            hex = e; name = "$count scenes"
        }
        // Sometimes one LED's colour is an RGB from outside the palette.
        if (kind < 17 && pick(5, rng) == 0 && BandComposer.colours(hex) != null) {
            val rgb = BandComposer.SlotRGB(pick(128, rng), pick(128, rng), pick(128, rng))
            val e = BandComposer.settingCustomColour(hex, 0, rgb)
            if (e != null && BandCheck.check(e).plays) { hex = e; name += " + RGB" }
        }
        val verdict = BandCheck.check(hex)
        if (!verdict.plays || !verdict.lit || verdict.level == BandCheck.Level.bad) return null
        val code = cols.take(layout.colourCount).joinToString(" ") { "%02X".format(it) }
        return Made("Show: $name · $code", hex)
    }

    /** The built-ins that take knobs (worked out once: it runs the engine). */
    private val knobbed: List<BandBlocks.BuiltIn> by lazy {
        BandBlocks.builtIns.filter { BandCall.arguments(it.id).isNotEmpty() }
    }

    /** A new effect the band plays and lights. Falls back to a starting look if luck runs out. */
    fun next(rng: Random = Random.Default): Made {
        for (i in 0 until 24) {
            one(rng)?.let { return it }
        }
        val looks = BandBlocks.looks
        val l = looks[pick(looks.size, rng)]
        return Made("Show: " + l.name, l.hex)
    }
}

/**
 * What the show has made, newest first, kept across launches so a good one can be found again,
 * sent again and saved to the Transmit library.
 */
data class ShowHistoryEntry(val id: Int, val label: String, val hex: String, val at: Double)

/** Pure list handling for the show history; MagicStore keeps the list across launches. */
object ShowHistoryLog {
    const val limit: Int = 200

    /** `list` with a new entry in front (an identical packet already there moves to the front). */
    fun adding(list: List<ShowHistoryEntry>, label: String, hex: String, at: Double): List<ShowHistoryEntry> {
        val canonical = HexUtils.canonicalHex(hex).uppercase()
        val out = ArrayList<ShowHistoryEntry>(list.filter { it.hex != canonical })
        val nextId = (list.maxOfOrNull { it.id } ?: 0) + 1
        out.add(0, ShowHistoryEntry(nextId, label, canonical, at))
        return out.take(limit)
    }
}
