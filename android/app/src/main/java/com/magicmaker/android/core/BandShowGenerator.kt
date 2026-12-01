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

    private fun pick(n: Int, rng: Random): Int = if (n <= 1) 0 else rng.nextInt(n)

    /** `n` colours out of `allowed`, different from one another while there are enough of them. */
    private fun colours(n: Int, allowed: List<Int>, rng: Random): List<Int> {
        val out = ArrayList<Int>()
        var guardCount = 0
        if (allowed.isEmpty()) return List(n) { 0x1B }
        while (out.size < n && guardCount < 60) {
            guardCount += 1
            val c = allowed[pick(allowed.size, rng)]
            if (!out.contains(c) || guardCount > 40 || out.size >= allowed.size) out.add(c)
        }
        while (out.size < n) out.add(allowed[0])
        return out
    }

    /**
     * The kind of effect to build: one of the allowed whole-effect kinds, by their usual weights
     * (null when none is allowed).
     */
    private fun kind(options: BandShowOptions, rng: Random): BandShowOptions.Kind? {
        val allowed = options.allowedBases
        val total = allowed.sumOf { it.weight }
        if (total <= 0) return null
        var r = pick(total, rng)
        for (k in allowed) {
            if (r < k.weight) return k
            r -= k.weight
        }
        return allowed.lastOrNull()
    }

    /** May the show use this built-in under `options`? */
    fun allows(b: BandBlocks.BuiltIn, options: BandShowOptions): Boolean {
        if (options.noFlashing && BandShowOptions.isFlashingBuiltIn(b.id)) return false
        if (options.restrictsColours && (!b.usesColours || BandShowOptions.colourAddingBuiltIns.contains(b.id))) return false
        return true
    }

    /** May the show use this parameter-built motion under `options`? */
    fun allows(r: BandBlocks.Recipe, options: BandShowOptions): Boolean =
        !(options.noFlashing && BandShowOptions.isFlashingRecipe(r.name))

    private fun one(options: BandShowOptions, rng: Random): Made? {
        val layouts = listOf(BandComposer.Layout.all, BandComposer.Layout.centreRing, BandComposer.Layout.centreRing,
            BandComposer.Layout.five, BandComposer.Layout.five, BandComposer.Layout.five)
        val layout = layouts[pick(layouts.size, rng)]
        val palette = options.allowedColours
        val speeds = options.allowedSpeeds
        val cols = colours(maxOf(1, layout.colourCount), palette, rng)
        val hold = pick(3, rng)
        val speed = speeds[pick(speeds.size, rng)]
        val fade = pick(4, rng)
        val repeats = 2 + pick(6, rng)
        val timing = BandComposer.Timing(startDelay = 0, hold = hold, speed = speed, fade = fade, repeats = repeats)
        val buzz = if (pick(5, rng) == 0) 1 + pick(11, rng) else 0
        var hex = BandComposer.compose(layout, cols, BandComposer.Motion.still, buzz, timing, BandComposer.Reach.everyone, 1)
        var name = "Steady"
        val kind = kind(options, rng) ?: return null
        when (kind) {
            BandShowOptions.Kind.steady, BandShowOptions.Kind.rgb -> name = "Steady"
            BandShowOptions.Kind.arrange -> {
                val m: BandComposer.Motion = if (pick(2, rng) == 0) BandComposer.Motion.rotate else BandComposer.Motion.shuffle
                val e = BandComposer.settingMotion(hex, m) ?: return null
                hex = e; name = BandBlocks.motionName(m)
            }
            BandShowOptions.Kind.builtIn -> {
                // A built-in, mostly the ones that animate your colours.
                val pool = BandBlocks.builtIns.filter { it.featured && (it.usesColours || pick(3, rng) == 0) }
                    .filter { allows(it, options) }
                if (pool.isEmpty()) return null
                val b = pool[pick(pool.size, rng)]
                val e = BandComposer.settingMotion(hex, BandComposer.Motion.builtIn(b.id)) ?: return null
                hex = e; name = b.name
            }
            BandShowOptions.Kind.knob -> {
                // A built-in with one of its knobs turned.
                val pool = knobbed.filter { allows(it, options) }
                if (pool.isEmpty()) return null
                val b = pool[pick(pool.size, rng)]
                var e = BandComposer.settingMotion(hex, BandComposer.Motion.builtIn(b.id)) ?: return null
                var knobs = BandCall.arguments(b.id)
                if (options.restrictsColours) {
                    // A knob that picks a gradient or what an LED shows would bring other colours in.
                    knobs = knobs.filter { k ->
                        !k.params.any { q ->
                            val g = BandParams.param(q)?.group
                            g == BandParam.Group.gradients || g == BandParam.Group.sources || g == BandParam.Group.slots
                        }
                    }
                }
                if (knobs.isEmpty()) return null
                val knob = knobs[pick(knobs.size, rng)]
                val first = knob.params.firstOrNull()
                if (first != null) {
                    val choices = BandParams.options(first)
                    if (choices.isNotEmpty()) {
                        BandCall.setting(e, knob.index, choices[pick(choices.size, rng)].value)?.let { e = it }
                    }
                }
                hex = e; name = b.name + ", " + knob.name.lowercase() + " turned"
            }
            BandShowOptions.Kind.recipe -> {
                val pool = BandBlocks.recipes.filter { allows(it, options) }
                if (pool.isEmpty()) return null
                val r = pool[pick(pool.size, rng)]
                val e = BandComposer.settingMotion(hex, BandComposer.Motion.custom(r.bytes)) ?: return null
                hex = e; name = r.name
            }
            BandShowOptions.Kind.scenes -> {
                // A scene sequence: two to four looks in turn.
                val count = 2 + pick(3, rng)
                val scenes = ArrayList<BandScenes.Scene>()
                // With "no flashing" a look stays for at least half a second.
                val holds = if (options.noFlashing) listOf(5, 6, 8, 10) else listOf(2, 3, 4, 5, 6, 8, 10)
                for (i in 0 until count) {
                    val two = count <= 3 && pick(2, rng) == 0
                    val c = colours(2, palette, rng)
                    val step = if (two) BandComposer.colourStep(BandComposer.Layout.centreRing, c)
                    else BandComposer.colourStep(BandComposer.Layout.all, c)
                    scenes.add(BandScenes.Scene(step, holds[pick(holds.size, rng)]))
                }
                val e = BandScenes.setting(hex, scenes) ?: return null
                hex = e; name = "$count scenes"
            }
        }
        // Sometimes one LED's colour is an RGB from outside the palette (never when the show is
        // kept to chosen colours).
        if (kind != BandShowOptions.Kind.scenes && options.allows(BandShowOptions.Kind.rgb) && !options.restrictsColours &&
            pick(5, rng) == 0 && BandComposer.colours(hex) != null
        ) {
            val rgb = BandComposer.SlotRGB(pick(128, rng), pick(128, rng), pick(128, rng))
            val e = BandComposer.settingCustomColour(hex, 0, rgb)
            if (e != null && BandCheck.check(e).plays) { hex = e; name += " + RGB" }
        }
        val verdict = BandCheck.check(hex)
        if (!verdict.plays || !verdict.lit || verdict.level == BandCheck.Level.bad) return null
        if (options.noFlashing && BandShowOptions.flashes(hex)) return null
        if (!options.staysInColours(hex)) return null
        val code = cols.take(layout.colourCount).joinToString(" ") { "%02X".format(it) }
        return Made("Show: $name · $code", hex)
    }

    /** The effect to fall back on when the options leave nothing else: the allowed colours, steady. */
    private fun steady(options: BandShowOptions, rng: Random): Made {
        val palette = options.allowedColours
        val speeds = options.allowedSpeeds
        val layouts = listOf(BandComposer.Layout.all, BandComposer.Layout.centreRing, BandComposer.Layout.five)
        var last = Made("Show: Steady", "8301CC0400010080E100E90500250EFBB0")
        for (i in 0 until 12) {
            val layout = layouts[pick(layouts.size, rng)]
            val cols = colours(layout.colourCount, palette, rng)
            val speed = speeds[pick(speeds.size, rng)]
            val fade = 1 + pick(3, rng)
            val repeats = 2 + pick(4, rng)
            val timing = BandComposer.Timing(startDelay = 0, hold = 0, speed = speed, fade = fade, repeats = repeats)
            val hex = BandComposer.compose(layout, cols, BandComposer.Motion.still, 0, timing, BandComposer.Reach.everyone, 1)
            val code = cols.joinToString(" ") { "%02X".format(it) }
            last = Made("Show: Steady · $code", hex)
            val verdict = BandCheck.check(hex)
            if (verdict.plays && verdict.lit) return last
        }
        return last
    }

    /** The built-ins that take knobs (worked out once: it runs the engine). */
    private val knobbed: List<BandBlocks.BuiltIn> by lazy {
        BandBlocks.builtIns.filter { BandCall.arguments(it.id).isNotEmpty() }
    }

    /**
     * A new effect the band plays and lights, within `options`. When luck runs out it falls back
     * to a starting look (nothing restricted) or to the allowed colours, steady.
     */
    fun next(options: BandShowOptions, rng: Random = Random.Default): Made {
        if (options.allowedBases.isNotEmpty()) {
            for (i in 0 until 24) {
                one(options, rng)?.let { return it }
            }
        }
        if (options.isEverything) {
            val looks = BandBlocks.looks
            val l = looks[pick(looks.size, rng)]
            return Made("Show: " + l.name, l.hex)
        }
        return steady(options, rng)
    }

    /** A new effect with nothing restricted. */
    fun next(rng: Random): Made = next(BandShowOptions.all, rng)

    /** A new effect within the saved options (TUNE THE SHOW). */
    fun next(): Made = next(BandShowOptions.load(), Random.Default)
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
