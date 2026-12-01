package com.magicmaker.android.core

import kotlin.math.floor

// One-line summaries of a Lab packet, section by section, for the Lab's folded section rows
// ("3 MOTION · BREATHE · 2 KNOBS TURNED"), the list of the Lab's last packets, and the small
// helpers of its quick controls (stepping a short list of choices, an in-row level slider).
// Everything is read from the packet through BandComposer / BandBlocks / BandMotion.
// Mirror of iOS LabSummary.swift (its selfCheck is LabSummaryTest on Android).

object LabSummary {
    /** The Lab's numbered sections, in the order they are drawn. */
    enum class Section(val rawValue: String) {
        start("start"),
        colours("colours"),
        motion("motion"),
        timing("timing"),
        buzz("buzz"),
        reach("reach"),
        steps("steps"),
        params("params");

        val number: Int get() = ordinal + 1

        val title: String
            get() = when (this) {
                start -> "START FROM"
                colours -> "COLOURS"
                motion -> "MOTION"
                timing -> "TIMING"
                buzz -> "BUZZ"
                reach -> "WHO GETS IT"
                steps -> "EVERY STEP"
                params -> "EVERY PARAMETER"
            }

        /** Open unless the user folded it: COLOURS and MOTION. Everything else starts folded. */
        val openByDefault: Boolean get() = this == colours || this == motion

        companion object {
            fun from(raw: String): Section? = values().firstOrNull { it.rawValue == raw }
        }
    }

    /** The two stored lists of section names: the ones the user opened, the ones the user folded. */
    data class Lists(val opened: List<String>, val folded: List<String>)

    // MARK: - Which sections are open (stored as two lists of section names)

    /** Whether `section` is open, given the names the user opened and the names the user folded. */
    fun isOpen(section: Section, opened: List<String>, folded: List<String>): Boolean {
        if (opened.contains(section.rawValue)) return true
        if (folded.contains(section.rawValue)) return false
        return section.openByDefault
    }

    /** The two stored lists after `section` was tapped. */
    fun toggled(section: Section, opened: List<String>, folded: List<String>): Lists {
        val wasOpen = isOpen(section, opened, folded)
        val nextOpened = opened.filter { it != section.rawValue }.toMutableList()
        val nextFolded = folded.filter { it != section.rawValue }.toMutableList()
        if (wasOpen) nextFolded.add(section.rawValue) else nextOpened.add(section.rawValue)
        return Lists(nextOpened, nextFolded)
    }

    // MARK: - Summaries

    private fun canonical(hex: String): String = HexUtils.canonicalHex(hex).uppercase()

    /** The summary shown at the right of a folded section's row, uppercased. */
    fun text(section: Section, hex: String): String {
        val h = canonical(hex)
        return when (section) {
            Section.start -> start(h)
            Section.colours -> colours(h)
            Section.motion -> motion(h)
            Section.timing -> timing(h)
            Section.buzz -> buzz(h)
            Section.reach -> reach(h)
            Section.steps -> steps(h)
            Section.params -> params(h)
        }
    }

    /** The whole row: "3 MOTION · BREATHE · 2 KNOBS TURNED". */
    fun row(section: Section, hex: String): String =
        "${section.number} " + section.title + " · " + text(section, hex)

    /** The starting look this packet still is, or YOUR OWN PACKET. */
    fun start(hex: String): String {
        val h = canonical(hex)
        for (look in BandBlocks.looks) if (canonical(look.hex) == h) return look.name.uppercase()
        if (h == canonical(PacketBuilder.WAKEUP_PING)) return "WAKE PING ONLY"
        for (e in LabPacketBuilder.experiments) if (canonical(e.hex) == h) return ("Experiment: " + e.name).uppercase()
        return "YOUR OWN PACKET"
    }

    /** "5 LEDS · 15 12 19 16 04": the layout and the palette codes of its colours. */
    fun colours(hex: String): String {
        val now = BandComposer.colours(canonical(hex)) ?: return "EFFECT'S OWN COLOURS"
        val codes = now.colours.joinToString(" ") { "%02X".format(it and 0x1F) }
        var head = "CUSTOM · ${now.colours.size} COLOUR" + (if (now.colours.size == 1) "" else "S")
        when (now.layout) {
            BandComposer.Layout.all -> head = "ONE COLOUR"
            BandComposer.Layout.centreRing -> head = "CENTRE + CORNERS"
            BandComposer.Layout.five -> head = "5 LEDS"
            BandComposer.Layout.none -> head = "EFFECT'S OWN COLOURS"
            null -> {}
        }
        return if (codes.isEmpty()) head else "$head · $codes"
    }

    /**
     * "BREATHE · 2 KNOBS TURNED": the motion's name and how many knobs of the built-in effect it
     * calls are handed a value of their own.
     */
    fun motion(hex: String): String {
        val h = canonical(hex)
        if (BandComposer.locate(h) == null) return "NO EFFECT"
        var out = BandBlocks.motionName(BandComposer.motion(h)).uppercase()
        var knobs = 0
        for (fact in BandMotion.facts(h)) {
            val slot = fact.arg ?: continue
            val given = BandCall.value(h, slot) ?: continue
            if (given != BandCall.idleArgument) knobs += 1
        }
        if (knobs > 0) out += " · $knobs KNOB" + (if (knobs == 1) "" else "S") + " TURNED"
        return out
    }

    private val speedWords: List<String> = listOf("FAST", "MEDIUM", "SLOW", "VERY SLOW")

    /** "FAST · 5 PLAYS · 1 S FADE" (+ a hold and a late start when the packet has them). */
    fun timing(hex: String): String {
        val t = BandComposer.timing(canonical(hex)) ?: return "NO EFFECT"
        val parts = arrayListOf(speedWords[t.speed and 3])
        val plays = maxOf(1, t.repeats)
        parts.add(if (plays == 1) "PLAYS ONCE" else "$plays PLAYS")
        parts.add(if (t.fadeMs > 0) BandComposer.seconds(t.fadeMs).uppercase() + " FADE" else "NO FADE")
        if (t.hold > 0) parts.add("HOLD " + BandComposer.seconds(BandComposer.Timing.holdMs[t.hold and 3]).uppercase())
        if (t.startDelay > 0) parts.add("AFTER " + BandComposer.seconds(t.startDelay * 20).uppercase())
        return parts.joinToString(" · ")
    }

    /** "NONE", or the pattern's name. */
    fun buzz(hex: String): String {
        val h = canonical(hex)
        if (BandComposer.locate(h) == null) return "NO EFFECT"
        val pattern = BandComposer.buzz(h)
        if (pattern == 0) return "NONE"
        return BandBlocks.buzzLabel(pattern).uppercase()
    }

    /**
     * "EVERY BAND · GUARD ON": the range (the weakest signal a band still reacts to; NO WAKE when
     * the packet has no wake record) and whether the packet carries a repeat-guard marker.
     */
    fun reach(hex: String): String {
        val h = canonical(hex)
        var range = "NO WAKE"
        val dbm = BandComposer.rangeDbm(h)
        if (dbm != null) range = if (dbm <= -90) "EVERY BAND" else "$dbm DBM"
        val guardOn = BandComposer.channel(h) != 0
        return range + " · " + (if (guardOn) "GUARD ON" else "GUARD OFF")
    }

    /** "6 STEPS · 14/31 BYTES": the program's rows and how much of the body is used. */
    fun steps(hex: String): String {
        val h = canonical(hex)
        val loc = BandComposer.locate(h) ?: return "NO EFFECT"
        val count = BandComposer.steps(h).size
        return "$count STEP" + (if (count == 1) "" else "S") + " · ${loc.bodyLength}/${BandComposer.maxBody} BYTES"
    }

    /** How many engine parameters (the engine's own state left out) the program leaves off idle. */
    fun paramsSet(hex: String): Int {
        val loc = BandComposer.locate(canonical(hex)) ?: return 0
        val now = BandEngine.parameters(loc.body) ?: return 0
        val idle = BandEngine.defaultParameters
        var changed = 0
        for (group in BandParam.Group.values()) {
            if (group == BandParam.Group.internalState) continue
            for (p in BandParams.inGroup(group)) {
                if (p.id < now.size && p.id < idle.size && now[p.id] != idle[p.id]) changed += 1
            }
        }
        return changed
    }

    /** "9 SET", or "NONE SET". */
    fun params(hex: String): String {
        val h = canonical(hex)
        if (BandComposer.locate(h) == null) return "NO EFFECT"
        val n = paramsSet(h)
        return if (n == 0) "NONE SET" else "$n SET"
    }

    /** One line for the pinned bar: the colours' layout, the motion and the length. */
    fun oneLine(hex: String): String {
        val h = canonical(hex)
        if (BandComposer.locate(h) == null) {
            return if (h.isEmpty()) "NO PACKET" else "${h.length / 2} BYTES · NO EFFECT"
        }
        val parts = ArrayList<String>()
        val now = BandComposer.colours(h)
        if (now != null) parts.add((now.layout?.label ?: "Custom colours").uppercase()) else parts.add("OWN COLOURS")
        parts.add(BandBlocks.motionName(BandComposer.motion(h)).uppercase())
        if (BandComposer.buzz(h) > 0) parts.add("BUZZ")
        parts.add("${h.length / 2} B")
        return parts.joinToString(" · ")
    }

    // MARK: - The last packets the Lab held

    const val historyLimit: Int = 6

    /**
     * `list` (oldest first, newest last) after the Lab took `hex`: distinct packets, the newest
     * at the end, at most `limit` of them. A packet already in the list moves to the end.
     */
    fun pushHistory(list: List<String>, hex: String, limit: Int = historyLimit): List<String> {
        val h = canonical(hex)
        if (h.isEmpty()) return list
        val out = ArrayList<String>()
        for (item in list) {
            val c = canonical(item)
            if (c.isEmpty() || c == h || out.contains(c)) continue
            out.add(c)
        }
        out.add(h)
        val cap = maxOf(1, limit)
        return if (out.size > cap) out.subList(out.size - cap, out.size).toList() else out
    }

    // MARK: - Quick controls

    /**
     * The choice `delta` places from `current` in an ordered list of values, or null at either
     * end. A current value that is not in the list steps to the nearest listed value in that
     * direction (by size).
     */
    fun neighbour(values: List<Int>, current: Int, delta: Int): Int? {
        if (values.isEmpty() || delta == 0) return null
        val at = values.indexOf(current)
        if (at >= 0) {
            val next = at + delta
            if (next < 0 || next >= values.size) return null
            return values[next]
        }
        if (delta > 0) return values.filter { it > current }.minOrNull()
        return values.filter { it < current }.maxOrNull()
    }

    /** A parameter whose value is a time (one cycle in steps of 0.2 s) rather than a percent. */
    fun isPeriod(id: Int): Boolean = id == 0x3E || id == 0x42 || id == 0x47 || (id in 0x51..0x54)

    /**
     * Whether parameter `id`, now `value`, gets a bar in its row: a level (percent or time) that
     * is a fixed number now (a value that FOLLOWS something has no place on a bar).
     */
    fun hasSlider(id: Int, value: Int): Boolean {
        val p = BandParams.param(id) ?: return false
        if (p.kind != BandParam.Kind.level) return false
        return value >= 0 && value < 0x80
    }

    /** The byte for a finger at `fraction` (0...1) of the bar: 00...7F, a time never 0. */
    fun sliderValue(id: Int, fraction: Double): Int {
        val f = if (fraction.isNaN() || fraction.isInfinite()) 0.0 else minOf(maxOf(fraction, 0.0), 1.0)
        val v = floor(f * 127.0 + 0.5).toInt()
        val low = if (isPeriod(id)) 1 else 0
        return maxOf(low, minOf(0x7F, v))
    }

    /** Where `value` sits on the bar, 0...1. */
    fun sliderFraction(value: Int): Double = maxOf(0, minOf(0x7F, value)).toDouble() / 127.0
}
