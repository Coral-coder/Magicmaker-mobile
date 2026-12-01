package com.magicmaker.android.core

import kotlin.random.Random

// Mirror of iOS BandVariations.swift.

/**
 * "More like this": relatives of one effect. Each variation keeps most of the original and
 * changes one thing — the colours (same motion), the timing or a knob of its built-in (same
 * colours), the colour layout, or the motion under the same colours. Every result is checked
 * with the band engine: it is only returned when the band plays it and lights, and when it
 * differs from the original and from the other results.
 */
object BandVariations {
    /** A variation: a short label of what changed, and the packet. */
    data class Made(val label: String, val hex: String)

    /** Palette entries that are visible colours (00...1C). */
    private const val colourCount: Int = 0x1D

    private fun pick(n: Int, rng: Random): Int = if (n <= 1) 0 else rng.nextInt(n)

    private fun code(colours: List<Int>): String = colours.joinToString(" ") { "%02X".format(it and 0x1F) }

    /** `n` palette colours, different from each other while luck holds. */
    private fun freshColours(n: Int, rng: Random): List<Int> {
        val out = ArrayList<Int>()
        var guardCount = 0
        while (out.size < n && guardCount < 60) {
            guardCount += 1
            val c = pick(colourCount, rng)
            if (!out.contains(c) || guardCount > 40) out.add(c)
        }
        return out
    }

    // MARK: - The single changes

    /** Same motion, new colours (a scene sequence gets new colours scene by scene). */
    private fun recoloured(hex: String, rng: Random): Made? {
        val scenes = BandScenes.scenes(hex)
        if (scenes != null && scenes.size >= 2) {
            val changed = ArrayList<BandScenes.Scene>()
            for (scene in scenes) {
                val colour = scene.colour.copyOf()
                val first = if (colour.isEmpty()) -1 else colour[0].toInt() and 0xFF
                if (first == 0x0E && colour.size >= 2) {
                    colour[1] = ((colour[1].toInt() and 0xE0) or pick(colourCount, rng)).toByte()
                } else if (first == 0x0F && colour.size >= 2) {
                    val n = minOf((colour[1].toInt() and 0xFF) shr 5, colour.size - 1)
                    if (n >= 1) {
                        for (k in 1..n) colour[k] = ((colour[k].toInt() and 0xE0) or pick(colourCount, rng)).toByte()
                    }
                }
                changed.add(BandScenes.Scene(colour, scene.hold))
            }
            val made = BandScenes.setting(hex, changed) ?: return null
            return Made("New colours, same scenes", made)
        }
        val cur = BandComposer.colours(hex) ?: return null
        val layout = cur.layout ?: return null
        if (layout.colourCount <= 0) return null
        val count = layout.colourCount
        var cols: MutableList<Int> = ArrayList()
        val way = pick(3, rng)
        if (way == 0 && count > 1) {
            // The same colours, moved round the LEDs.
            val by = 1 + pick(count - 1, rng)
            for (k in 0 until count) cols.add(cur.colours[(k + by) % cur.colours.size])
        } else if (way == 1 && count > 1) {
            // One colour replaced.
            cols = cur.colours.take(count).toMutableList()
            val at = pick(count, rng)
            cols[at] = pick(colourCount, rng)
        } else {
            cols = freshColours(count, rng).toMutableList()
        }
        val made = BandComposer.settingColours(hex, layout, cols) ?: return null
        return Made("Colours " + code(cols.take(count)), made)
    }

    /** Same colours and motion, another pace, fade or length. */
    private fun retimed(hex: String, rng: Random): Made? {
        var t = BandComposer.timing(hex) ?: return null
        val name: String
        val way = pick(4, rng)
        if (way == 0) {
            val speed = (t.speed + 1 + pick(3, rng)) and 3
            name = if (speed < t.speed) "Faster" else "Slower"
            t = t.copy(speed = speed)
        } else if (way == 1) {
            t = t.copy(fade = (t.fade + 1 + pick(3, rng)) and 3)
            name = if (t.fadeMs > 0) "Fade " + BandComposer.seconds(t.fadeMs) else "No fade"
        } else if (way == 2) {
            var repeats = 1 + pick(15, rng)
            if (repeats == t.repeats) repeats = repeats % 15 + 1
            name = if (repeats > t.repeats) "Longer" else "Shorter"
            t = t.copy(repeats = repeats)
        } else {
            val speed = (t.speed + 1 + pick(3, rng)) and 3
            val repeats = 2 + pick(8, rng)
            t = t.copy(speed = speed, repeats = repeats)
            name = "New pace"
        }
        val made = BandComposer.settingTiming(hex, t) ?: return null
        return Made(name + " · " + BandComposer.seconds(t.totalMs), made)
    }

    /** Same colours, one knob of the effect's built-in turned. */
    private fun knobTurned(hex: String, rng: Random): Made? {
        val site = BandCall.site(hex) ?: return null
        val knobs = BandCall.arguments(site.id)
        if (knobs.isEmpty()) return null
        val knob = knobs[pick(knobs.size, rng)]
        val first = knob.params.firstOrNull() ?: return null
        val options = BandParams.options(first)
        if (options.isEmpty()) return null
        val option = options[pick(options.size, rng)]
        if (BandCall.value(hex, knob.index) == option.value) return null
        val made = BandCall.setting(hex, knob.index, option.value) ?: return null
        return Made(knob.name + ": " + option.label, made)
    }

    /** The same colours on another layout (colours the new layout needs more of repeat). */
    private fun relaidOut(hex: String, rng: Random): Made? {
        val cur = BandComposer.colours(hex) ?: return null
        if (cur.colours.isEmpty()) return null
        val others = listOf(BandComposer.Layout.all, BandComposer.Layout.centreRing, BandComposer.Layout.five)
            .filter { it != cur.layout }
        val layout = others[pick(others.size, rng)]
        val cols = ArrayList<Int>()
        val offset = pick(cur.colours.size, rng)
        for (k in 0 until layout.colourCount) cols.add(cur.colours[(k + offset) % cur.colours.size])
        // A wider layout with one colour would look the same: give it a second colour.
        if (layout.colourCount > 1 && cols.toSet().size == 1) {
            cols[layout.colourCount - 1] = (cols[0] + 5 + pick(12, rng)) % colourCount
            if (layout == BandComposer.Layout.five) cols[2] = cols[4]
        }
        val made = BandComposer.settingColours(hex, layout, cols) ?: return null
        return Made(layout.label + " · " + code(cols), made)
    }

    /** The same colours under another motion. */
    private fun remotioned(hex: String, rng: Random): Made? {
        // Only where the colours are the effect's own colour step, so they stay what is seen.
        if (BandComposer.colours(hex) == null || BandScenes.scenes(hex) != null) return null
        val now = BandComposer.motion(hex)
        val pool = ArrayList<BandBlocks.MotionChoice>()
        for (choice in BandBlocks.motions) {
            if (choice.motion == now) continue
            val m = choice.motion
            if (m is BandComposer.Motion.builtIn) {
                val known = BandBlocks.builtIn(m.id)
                if (known != null && !known.usesColours) continue
            }
            pool.add(choice)
        }
        if (pool.isEmpty()) return null
        val choice = pool[pick(pool.size, rng)]
        val made = BandComposer.settingMotion(hex, choice.motion) ?: return null
        return Made("Same colours · " + choice.name, made)
    }

    // MARK: - The set

    /**
     * Up to `count` variations of `hex`, each with a short label of what changed. Fewer (or none)
     * when the packet carries no light effect or leaves little to change.
     */
    fun of(hex: String, count: Int, rng: Random = Random.Default): List<Made> {
        val original = HexUtils.canonicalHex(hex).uppercase()
        if (count <= 0 || BandComposer.locate(original) == null) return emptyList()
        val out = ArrayList<Made>()
        val seen = hashSetOf(original)
        // Colours and timing most often; a turn of every kind before any kind repeats much.
        val kinds = listOf(0, 1, 2, 3, 0, 4, 1, 0, 3, 2, 4, 0)
        var attempt = 0
        val limit = count * 12 + 24
        while (out.size < count && attempt < limit) {
            val kind = if (attempt < kinds.size * 2) kinds[attempt % kinds.size] else pick(5, rng)
            attempt += 1
            val candidate: Made = when (kind) {
                0 -> recoloured(original, rng)
                1 -> retimed(original, rng)
                2 -> knobTurned(original, rng)
                3 -> relaidOut(original, rng)
                else -> remotioned(original, rng)
            } ?: continue
            val canonical = HexUtils.canonicalHex(candidate.hex).uppercase()
            if (seen.contains(canonical)) continue
            val verdict = BandCheck.check(canonical)
            if (!verdict.plays || !verdict.lit || verdict.level == BandCheck.Level.bad) continue
            seen.add(canonical)
            out.add(Made(candidate.label, canonical))
        }
        return out
    }
}
