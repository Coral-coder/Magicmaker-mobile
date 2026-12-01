package com.magicmaker.android.core

// The band engine's parameter file, named. Every effect — the built-in ones included — works by
// writing these 103 bytes: which source each LED reads, how bright, three oscillators, two
// gradients, four sequences, the blend / chase / twinkle settings. This file says what every
// parameter is, how to read a value written to it, and which values make sense, so the Lab can show
// a motion as "Brightness follows oscillator 1 · Oscillator 1: sine, 2 s" instead of hex, and let
// any parameter be set directly.
//
// Behaviour: docs/BAND_ENGINE.md §5–6 (checked against the band firmware through BandEngine).
// Mirror of iOS BandParams.swift (docs/BAND_PARAMETERS.md is generated from that list).

data class BandParam(
    val id: Int,
    val name: String,
    val group: Group,
    val kind: Kind,
    val doc: String,
) {
    enum class Group(val rawValue: String) {
        brightness("Brightness"),
        sources("What each LED shows"),
        osc1("Oscillator 1"),
        osc2("Oscillator 2"),
        osc3("Oscillator 3"),
        gradients("Gradients"),
        blend("Blend, chase, twinkle"),
        sequences("Sequences (patterns)"),
        clock("Clock & arrangement"),
        maths("Distance & maths"),
        slots("Colour slots (RGB)"),
        internalState("Engine state");

        val blurb: String
            get() = when (this) {
                brightness -> "Overall brightness and the two colour scalers. Each can be a fixed level or follow an oscillator, a pattern or random."
                sources -> "Each LED reads one source: its colour slot, a blend, a gradient, the chase, twinkle or shimmer."
                osc1, osc2, osc3 -> "A repeating wave (0–255) other parameters can follow: its shape, speed, range and phase."
                gradients -> "Two colour ramps the gradient sources read: which colours, where it starts, how far each LED is along it."
                blend -> "Settings of the blend, chase, twinkle and shimmer sources."
                sequences -> "Four step patterns other parameters can follow: two on/off bit patterns and two value lists."
                clock -> "The motion clock and how rotate / shuffle advance."
                maths -> "A distance falloff and a small calculator, for parameters that depend on others."
                slots -> "The five colours as raw RGB (written by the colour steps; each channel is stored halved)."
                internalState -> "Counters and scratch values the engine keeps; rarely written directly."
            }
    }

    /** How a byte written to the parameter is read. */
    enum class Kind {
        level,        // operand: 00–7F = fixed (x2), 80–FF = follows another parameter
        source,       // an LED source id
        oscMode,      // oscillator shape + flags
        selector,     // gradient selector
        seqControl,   // sequence length + one-shot flag
        pointer,      // the number of another parameter
        plain,        // just a number
    }

    val code: String get() = "%02X".format(id)
}

object BandParams {
    const val count: Int = 0x67

    /** An id with its name (a driver, an LED source, an oscillator shape). */
    data class Named(val id: Int, val name: String)

    val all: List<BandParam> by lazy {
        val out = ArrayList<BandParam>()
        fun add(id: Int, name: String, g: BandParam.Group, k: BandParam.Kind, doc: String) {
            out.add(BandParam(id, name, g, k, doc))
        }
        val level = BandParam.Kind.level
        val plain = BandParam.Kind.plain
        // Brightness
        add(0x37, "Brightness", BandParam.Group.brightness, level, "How bright every LED is. Make it follow an oscillator for a pulse, a pattern for a flash sequence.")
        add(0x38, "Centre level", BandParam.Group.brightness, level, "Scales indirect source A (the centre in the centre + corners layout).")
        add(0x39, "Corner level", BandParam.Group.brightness, level, "Scales indirect sources B–E (the corners).")
        add(0x31, "LED mask", BandParam.Group.brightness, level, "Which LEDs are lit, one bit each (bit 1 = centre … bit 5 = top-left). FC lights all.")
        // Sources
        val ledNames = listOf("Centre LED", "Top-right LED", "Bottom-right LED", "Bottom-left LED", "Top-left LED")
        for (i in 0 until 5) {
            add(0x10 + i, ledNames[i] + " shows", BandParam.Group.sources, BandParam.Kind.source, "The source this LED reads.")
        }
        val indirect = listOf("A", "B", "C", "D", "E")
        for (i in 0 until 5) {
            add(0x15 + i, "Indirect source " + indirect[i], BandParam.Group.sources, BandParam.Kind.source,
                "What indirect source ${indirect[i]} really is. A is scaled by Centre level, B–E by Corner level.")
        }
        // Oscillators
        fun osc(n: Int, base: Int, g: BandParam.Group, phase: Boolean) {
            add(base, "Oscillator $n shape", g, BandParam.Kind.oscMode, "The wave: sine, triangle, saw, square, random pulse, noise, random walk — plus one-shot, inverted, duty and timing flags.")
            add(base + 1, "Oscillator $n period", g, level, "How long one cycle takes, in motion steps (a step is 100 ms unless the step period is changed).")
            add(base + 2, "Oscillator $n low", g, level, "The value at the bottom of the wave.")
            add(base + 3, "Oscillator $n high", g, level, "The value at the top of the wave.")
            if (phase) add(base + 4, "Oscillator $n phase", g, plain, "Where in the cycle it starts (0–255 = 0–100 %).")
        }
        osc(1, 0x3D, BandParam.Group.osc1, phase = false)
        osc(2, 0x41, BandParam.Group.osc2, phase = true)
        osc(3, 0x46, BandParam.Group.osc3, phase = true)
        add(0x4B, "Oscillator duty", BandParam.Group.osc1, level, "For oscillators with the duty flag: how much of the cycle is the rising part.")
        // Gradients
        add(0x0E, "Gradient 1 colours", BandParam.Group.gradients, BandParam.Kind.selector, "Which colour list gradient 1 uses: a built-in gradient, your own, or the whole palette.")
        add(0x4D, "Gradient 1 position", BandParam.Group.gradients, level, "Where along the gradient the first LED sits. Follow an oscillator to make the colours travel.")
        add(0x4E, "Gradient 1 spread", BandParam.Group.gradients, level, "How far along the gradient each next LED is. 0 = all LEDs the same colour.")
        add(0x0F, "Gradient 2 colours", BandParam.Group.gradients, BandParam.Kind.selector, "Which colour list gradient 2 uses.")
        add(0x4F, "Gradient 2 position", BandParam.Group.gradients, level, "Where along gradient 2 the first LED sits.")
        add(0x50, "Gradient 2 spread", BandParam.Group.gradients, level, "How far along gradient 2 each next LED is.")
        for (i in 0 until 5) add(0x1A + i, "Your gradient A colour ${i + 1}", BandParam.Group.gradients, plain, "A palette colour of your gradient A (selector FF).")
        for (i in 0 until 5) add(0x1F + i, "Your gradient B colour ${i + 1}", BandParam.Group.gradients, plain, "A palette colour of your gradient B (selector FE); the same bytes hold RGB gradient C.")
        // Blend, chase, twinkle
        add(0x64, "Blend position", BandParam.Group.blend, level, "For the blend sources: how far from colour A to colour B. Follow an oscillator for a crossfade.")
        add(0x65, "Per-LED offset / chance", BandParam.Group.blend, level, "Blend: how much further along each next LED is. Chase: the gap between lit LEDs. Twinkle / shimmer: how often a spark starts.")
        add(0x66, "Chase groups / decay", BandParam.Group.blend, level, "Chase: how many positions the chase cycles through. Twinkle / shimmer: how slowly a spark fades.")
        // Sequences
        val seqNames = listOf("Bit pattern 1", "Bit pattern 2", "Value list 1", "Value list 2")
        for (k in 0 until 4) {
            add(0x51 + k, seqNames[k] + " speed", BandParam.Group.sequences, level, "How long the whole pattern takes, in motion steps.")
            add(0x0A + k, seqNames[k] + " length", BandParam.Group.sequences, BandParam.Kind.seqControl, "How many steps the pattern has (1–127); +80 makes it play once and hold.")
            add(0x06 + k, seqNames[k] + " data at", BandParam.Group.sequences, BandParam.Kind.pointer, "The parameter number where the pattern's bytes start.")
        }
        for (i in 0 until 10) add(0x24 + i, "Pattern data ${i + 1}", BandParam.Group.sequences, plain, "Free bytes the patterns read (bit patterns: 8 steps a byte, first step = top bit).")
        // Clock & arrangement
        add(0x01, "Step period (ms)", BandParam.Group.clock, plain, "How long one motion step lasts. 100 unless changed.")
        add(0x36, "Arrangement hold", BandParam.Group.clock, level, "How long the colours stay put before Rotate / Shuffle moves them.")
        add(0x2E, "Tap counter", BandParam.Group.clock, plain, "Used by tap tempo.")
        // Distance & maths
        add(0x32, "Distance: position", BandParam.Group.maths, level, "The point the distance falloff is measured from.")
        add(0x34, "Distance: target", BandParam.Group.maths, level, "The point it is measured to.")
        add(0x35, "Distance: width", BandParam.Group.maths, level, "How wide the falloff is.")
        add(0x3A, "Calculator: operation", BandParam.Group.maths, plain, "0 ×, 1 ÷, 2 +, 3 −, 4 remainder, 5 ×/256, 6 larger, 7 smaller.")
        add(0x3B, "Calculator: first value", BandParam.Group.maths, level, "First input.")
        add(0x3C, "Calculator: second value", BandParam.Group.maths, level, "Second input.")
        add(0x4C, "Inverter input", BandParam.Group.maths, level, "The value the inverse and is-zero drivers read.")
        // Slots
        val ch = listOf("red", "green", "blue")
        for (s in 0 until 5) for (c in 0 until 3) {
            add(0x55 + 3 * s + c, "Slot ${s + 1} " + ch[c], BandParam.Group.slots, level, "Half the colour channel (7F = full).")
        }
        // Engine state
        add(0x00, "Step counter", BandParam.Group.internalState, plain, "Counts motion steps.")
        add(0x02, "Step counter ÷ 10", BandParam.Group.internalState, plain, "Counts every tenth step.")
        add(0x03, "Seed byte", BandParam.Group.internalState, plain, "A random byte fixed when the effect starts (or from the Party ID).")
        add(0x04, "Random byte", BandParam.Group.internalState, plain, "A new random byte every step.")
        for (i in listOf(0x05, 0x33)) add(i, "Unused " + hx(i), BandParam.Group.internalState, plain, "Not read by the engine.")
        for (i in 0x2F..0x30) add(i, "Saved state " + hx(i), BandParam.Group.internalState, plain, "Used by save / restore colours.")
        out.sortedBy { it.id }
    }

    fun param(id: Int): BandParam? {
        for (p in all) if (p.id == id) return p
        return null
    }

    fun name(id: Int): String = param(id)?.name ?: ("Parameter " + hx(id and 0xFF))

    fun inGroup(g: BandParam.Group): List<BandParam> = all.filter { it.group == g }

    // MARK: - Drivers (what a "follows" value reads)

    /** The values a level can follow: computed drivers first, the most useful on top. */
    val drivers: List<Named> = listOf(
        Named(0x70, "Oscillator 1"), Named(0x72, "Oscillator 2"), Named(0x74, "Oscillator 3"),
        Named(0x71, "Oscillator 1 phase (ramp)"), Named(0x73, "Oscillator 2 phase (ramp)"), Named(0x75, "Oscillator 3 phase (ramp)"),
        Named(0x68, "Bit pattern 1 (hard steps)"), Named(0x69, "Bit pattern 1 (smooth)"),
        Named(0x6A, "Bit pattern 2 (hard steps)"), Named(0x6B, "Bit pattern 2 (smooth)"),
        Named(0x6C, "Value list 1 (hard steps)"), Named(0x6D, "Value list 1 (smooth)"),
        Named(0x6E, "Value list 2 (hard steps)"), Named(0x6F, "Value list 2 (smooth)"),
        Named(0x76, "Random, new every read"), Named(0x04, "Random, new every step"), Named(0x03, "Seed byte (fixed per play)"),
        Named(0x7A, "Inverse of the inverter input"), Named(0x79, "Full when the inverter input is zero"),
        Named(0x77, "Distance falloff (straight)"), Named(0x7D, "Distance falloff (rounded)"), Named(0x78, "Calculator result"),
        Named(0x00, "Step counter"), Named(0x7C, "Always full"), Named(0x7B, "Always 1"),
    )

    fun driverName(id: Int): String {
        for (d in drivers) if (d.id == id) return d.name
        if (id <= 0x66) return name(id)
        return "driver " + hx(id)
    }

    // MARK: - Reading a value

    val sourceNames: List<Named> = listOf(
        Named(0x00, "Colour slot 1"), Named(0x01, "Colour slot 2"), Named(0x02, "Colour slot 3"), Named(0x03, "Colour slot 4"), Named(0x04, "Colour slot 5"),
        Named(0x05, "Indirect source A"), Named(0x06, "Indirect source B"), Named(0x07, "Indirect source C"), Named(0x08, "Indirect source D"), Named(0x09, "Indirect source E"),
        Named(0x0A, "Blend A → B"), Named(0x0B, "Blend B → A"),
        Named(0x0C, "Gradient 1, hard steps"), Named(0x0D, "Gradient 1, smooth"),
        Named(0x0E, "Gradient 2, hard steps"), Named(0x0F, "Gradient 2, smooth"),
        Named(0x10, "Chase"), Named(0x11, "Off (black)"), Named(0x12, "Twinkle"), Named(0x13, "Shimmer"),
    )

    val oscShapes: List<Named> = listOf(
        Named(2, "Sine"), Named(9, "Triangle"), Named(6, "Saw (ramp up)"), Named(7, "Square (on / off)"), Named(4, "Half sine (bumps)"),
        Named(5, "Cosine"), Named(8, "Random pulses"), Named(10, "Smooth noise"), Named(11, "Random walk"), Named(0, "Flat (off)"),
    )

    fun oscModeText(v: Int): String {
        var s = "shape ${v and 15}"
        for (o in oscShapes) if (o.id == (v and 15)) s = o.name
        if (v and 0x80 != 0) s += ", plays once"
        if (v and 0x40 != 0) s += ", inverted"
        if (v and 0x10 != 0) s += ", duty"
        if (v and 0x20 != 0) s += ", period in ms"
        return s
    }

    fun selectorText(v: Int): String = when (v) {
        0xFF -> "Your gradient A"
        0xFE -> "Your gradient B"
        0x7F -> "Your RGB gradient"
        else -> if (v and 0x80 != 0) "Built-in gradient ${(v and 0x7F) + 1}" else "The whole palette"
    }

    fun levelText(v: Int): String {
        if (v and 0x80 != 0) return "follows " + driverName(v and 0x7F)
        if (v == 0x7F) return "full (7F)"
        return "${v * 100 / 0x7F} % (" + hx(v) + ")"
    }

    /** Parameters whose level is a time: an oscillator period or a pattern speed. */
    private fun isPeriod(id: Int): Boolean = id == 0x3E || id == 0x42 || id == 0x47 || (id in 0x51..0x54)

    /** A value written to parameter `id`, in words. */
    fun valueText(id: Int, v: Int): String {
        val p = param(id) ?: return hx(v)
        return when (p.kind) {
            BandParam.Kind.level -> {
                if (isPeriod(id)) {
                    if (v and 0x80 != 0) "follows " + driverName(v and 0x7F)
                    else "${v * 2} steps (" + hx(v) + ")"
                } else levelText(v)
            }
            BandParam.Kind.source -> {
                for (s in sourceNames) if (s.id == v) return s.name
                "source " + hx(v)
            }
            BandParam.Kind.oscMode -> oscModeText(v)
            BandParam.Kind.selector -> selectorText(v)
            BandParam.Kind.seqControl -> "${v and 0x7F} steps" + (if (v and 0x80 != 0) ", plays once" else ", repeats")
            BandParam.Kind.pointer -> "parameter " + hx(v) + " (" + name(v) + ")"
            BandParam.Kind.plain -> "$v (" + hx(v) + ")"
        }
    }

    // MARK: - Choices for a picker

    /** Sensible values for parameter `id`, as (byte, label). Any byte can still be typed. */
    fun options(id: Int): List<BandComposer.Option> {
        val p = param(id) ?: return emptyList()
        val out = ArrayList<BandComposer.Option>()
        when (p.kind) {
            BandParam.Kind.source ->
                for (s in sourceNames) out.add(BandComposer.Option(s.id, s.name))
            BandParam.Kind.oscMode -> {
                for (s in oscShapes) out.add(BandComposer.Option(s.id, s.name))
                for (s in oscShapes) if (s.id != 0) out.add(BandComposer.Option(s.id or 0x80, s.name + ", plays once"))
                for (s in oscShapes) if (s.id != 0) out.add(BandComposer.Option(s.id or 0x40, s.name + ", inverted"))
                for (s in oscShapes) if (s.id != 0) out.add(BandComposer.Option(s.id or 0xC0, s.name + ", once, inverted"))
            }
            BandParam.Kind.selector -> {
                for (k in 0 until BandEngine.builtInGradientCount) out.add(BandComposer.Option(0x80 or k, "Built-in gradient ${k + 1}"))
                out.add(BandComposer.Option(0x00, "The whole palette"))
                out.add(BandComposer.Option(0xFF, "Your gradient A"))
                out.add(BandComposer.Option(0xFE, "Your gradient B"))
                out.add(BandComposer.Option(0x7F, "Your RGB gradient"))
            }
            BandParam.Kind.seqControl -> {
                for (n in listOf(2, 4, 8, 16, 24, 32)) out.add(BandComposer.Option(n, "$n steps, repeats"))
                for (n in listOf(2, 4, 8, 16, 24, 32)) out.add(BandComposer.Option(n or 0x80, "$n steps, plays once"))
            }
            BandParam.Kind.level -> {
                if (isPeriod(id)) {
                    for (v in listOf(1, 2, 3, 5, 8, 10, 15, 20, 30, 40, 60, 90, 0x7F)) {
                        out.add(BandComposer.Option(v, "${v * 2} steps · " + BandComposer.seconds(v * 200)))
                    }
                } else {
                    for (v in listOf(0x00, 0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x7F)) out.add(BandComposer.Option(v, levelText(v)))
                }
                for (d in drivers) out.add(BandComposer.Option(0x80 or d.id, "Follows " + d.name))
            }
            BandParam.Kind.pointer ->
                for (v in 0x24..0x2D) out.add(BandComposer.Option(v, "parameter " + hx(v)))
            BandParam.Kind.plain -> {}
        }
        return out
    }

    private fun hx(v: Int): String = "%02X".format(v)
}

// MARK: - A motion in words, and setting any parameter

/** One thing a program set up: a parameter that differs from an idle engine. */
data class BandMotionFact(
    val param: Int,
    val name: String,
    val value: Int,
    val text: String,
    val group: BandParam.Group,
    /** Set when this is a KNOB of the built-in effect the program calls: its argument slot. */
    val arg: Int? = null,
)

object BandMotion {
    /**
     * Parameters that only say "this LED shows its own colour" in the plain layouts, and the RGB
     * slots themselves: they are the COLOURS, not the motion.
     */
    private fun isColourPlumbing(id: Int, value: Int): Boolean {
        if (id in 0x55..0x63) return true
        if (id in 0x10..0x14 && value in 0x05..0x09) return true
        return false
    }

    /**
     * Everything the effect's program set up, in words: each parameter it leaves different from
     * an idle engine (colour plumbing left out unless `includeColours`).
     */
    fun facts(hex: String, includeColours: Boolean = false): List<BandMotionFact> {
        val loc = BandComposer.locate(hex) ?: return emptyList()
        val now = BandEngine.parameters(loc.body) ?: return emptyList()
        val idle = BandEngine.defaultParameters
        val out = ArrayList<BandMotionFact>()
        val knobbed = HashSet<Int>()
        val site = BandCall.site(hex)
        if (site != null) {
            for (k in BandCall.arguments(site.id)) {
                val first = k.params.firstOrNull() ?: continue
                if (first >= now.size) continue
                knobbed.addAll(k.params)
                out.add(BandMotionFact(first, k.name, now[first], BandParams.valueText(first, now[first]),
                    BandParams.param(first)?.group ?: BandParam.Group.internalState, k.index))
            }
        }
        for (g in BandParam.Group.values()) {
            if (g == BandParam.Group.internalState) continue
            for (p in BandParams.inGroup(g)) {
                if (p.id >= now.size || now[p.id] == idle[p.id] || p.id in knobbed) continue
                if (!includeColours && isColourPlumbing(p.id, now[p.id])) continue
                out.add(BandMotionFact(p.id, p.name, now[p.id], BandParams.valueText(p.id, now[p.id]), g))
            }
        }
        return out
    }

    /** The current value of parameter `id` once the program has run (null when the band ignores it). */
    fun value(hex: String, id: Int): Int? {
        val loc = BandComposer.locate(hex) ?: return null
        val now = BandEngine.parameters(loc.body) ?: return null
        if (id < 0 || id >= now.size) return null
        return now[id]
    }

    /**
     * The packet with parameter `id` set to `value`: an existing direct write of it is changed in
     * place, otherwise a `D0 id value` step is added at the end of the program (before the buzz).
     * null when it does not fit, or when the program overrides it again afterwards.
     */
    fun setting(hex: String, id: Int, to: Int): String? {
        val loc = BandComposer.locate(hex) ?: return null
        val body = loc.body
        val want = to and 0xFF
        val write = byteArrayOf(0xD0.toByte(), (id and 0xFF).toByte(), want.toByte())
        var edited: String? = null
        var found = false
        // The last top-level Dx step that writes this parameter.
        for (s in BandComposer.steps(hex).asReversed()) {
            if (s.start < 2 || s.length < 3) continue
            val op = body[s.start].toInt() and 0xFF
            if (op and 0xF0 != 0xD0) continue
            val first = body[s.start + 1].toInt() and 0xFF
            val n = minOf((op and 0x0F) + 1, s.length - 2)
            if (id >= first && id < first + n) {
                val at = s.start + 2 + (id - first)
                edited = BandComposer.replacingBody(hex, at, at + 1, byteArrayOf(want.toByte()))
                found = true
                break
            }
        }
        if (edited == null) {
            // A knob of the built-in the program calls: hand it over as an argument (one byte less).
            val site = BandCall.site(hex)
            val knob = if (site == null) null else BandCall.arguments(site.id).firstOrNull { it.params == listOf(id) }
            val viaArg = if (knob == null) null else BandCall.setting(hex, knob.index, to)
            if (viaArg != null && value(viaArg, id) == want) return viaArg
        }
        if (!found || edited == null) {
            edited = BandComposer.appendingStep(hex, write)
        }
        if (edited != null && value(edited, id) == want) return edited
        // An in-place edit can be overridden later in the program: fall back to a write at the end.
        val appended = BandComposer.appendingStep(hex, write)
        if (appended != null && value(appended, id) == want) return appended
        return null
    }

    /** Set a motion fact: a knob goes in as the built-in's argument, anything else as a parameter. */
    fun setting(hex: String, id: Int, arg: Int?, to: Int): String? {
        if (arg != null) BandCall.setting(hex, arg, to)?.let { return it }
        return setting(hex, id, to)
    }

    /**
     * Put a parameter (or a knob) back to what it is when nothing sets it: a step that only wrote
     * this parameter is removed, a knob goes back to the idle argument, anything else is written
     * back to its idle value. null when nothing can be changed.
     */
    fun resetting(hex: String, id: Int, arg: Int?): String? {
        if (arg != null) return BandCall.setting(hex, arg, BandCall.idleArgument)
        val loc = BandComposer.locate(hex) ?: return null
        val body = loc.body
        for (s in BandComposer.steps(hex).reversed()) {
            if (s.start < 2 || s.length != 3) continue
            if ((body[s.start].toInt() and 0xFF) == 0xD0 && (body[s.start + 1].toInt() and 0xFF) == id) {
                BandComposer.removingStep(hex, s)?.let { return it }
            }
        }
        val idle = BandEngine.defaultParameters
        if (id < 0 || id >= idle.size) return null
        return setting(hex, id, idle[id])
    }

    /** One line for a motion nobody named: its facts joined, or "" when it sets nothing up. */
    fun summary(hex: String): String {
        val f = facts(hex)
        if (f.isEmpty()) return ""
        return f.take(4).joinToString(" · ") { it.name + " " + it.text } +
            (if (f.size > 4) " · +${f.size - 4} more" else "")
    }
}

// MARK: - The four sequences as pictures: two on/off bit patterns, two value lists

/**
 * The engine's sequences read their steps from the parameter file itself: a "data at" pointer
 * (06…09) says where, a length (0A…0D) how many steps. A bit pattern reads one BIT per step, the
 * first step being the top bit of the first byte; a value list reads one BYTE per step. This
 * turns them into rows of cells and back (the same reading as the engine's sequence drivers
 * 68…6F). Mirror of iOS BandPattern.
 */
object BandPattern {
    /** Sequence numbers: 0 and 1 are bit patterns 1 and 2, 2 and 3 are value lists 1 and 2. */
    val names: List<String> = listOf("Bit pattern 1", "Bit pattern 2", "Value list 1", "Value list 2")
    /** The free bytes patterns are meant to live in. */
    val dataRange: IntRange = 0x24..0x2D

    fun isBits(which: Int): Boolean = which == 0 || which == 1
    fun pointerParam(which: Int): Int = 0x06 + which
    fun lengthParam(which: Int): Int = 0x0A + which
    fun speedParam(which: Int): Int = 0x51 + which
    /** The driver a level follows to read this sequence in hard steps (68, 6A, 6C, 6E). */
    fun driver(which: Int): Int = 0x68 + 2 * which

    /** How many steps the sequence has (0...127) in parameter file `p`. */
    fun length(p: IntArray, which: Int): Int {
        if (which < 0 || which >= 4 || p.size <= lengthParam(which)) return 0
        return p[lengthParam(which)] and 0x7F
    }

    /**
     * The parameter that holds step `step` of the sequence (for a bit pattern: the byte the
     * step's bit is in), or null when it lies outside the parameter file.
     */
    fun dataParam(p: IntArray, which: Int, step: Int): Int? {
        if (which < 0 || which >= 4 || step < 0 || p.size <= pointerParam(which)) return null
        val id = p[pointerParam(which)] + (if (isBits(which)) step shr 3 else step)
        return if (id < BandParams.count && id < p.size) id else null
    }

    /**
     * True when that step's byte is one of the free pattern bytes (24…2D), so changing it changes
     * nothing else.
     */
    fun editable(p: IntArray, which: Int, step: Int): Boolean {
        val id = dataParam(p, which, step) ?: return false
        return id in dataRange
    }

    /** The mask of step `step`'s bit inside its byte: the first step is the top bit. */
    fun bitMask(step: Int): Int = 0x80 shr (step and 7)

    /** Bit pattern `which` (0 or 1) in parameter file `p`: one on/off per step. */
    fun bits(p: IntArray, which: Int): List<Boolean> {
        if (!isBits(which)) return emptyList()
        return (0 until length(p, which)).map { step ->
            val id = dataParam(p, which, step)
            id != null && p[id] and bitMask(step) != 0
        }
    }

    /** Value list `which` (2 or 3) in parameter file `p`: one byte 0...255 per step. */
    fun values(p: IntArray, which: Int): List<Int> {
        if (which != 2 && which != 3) return emptyList()
        return (0 until length(p, which)).map { step ->
            val id = dataParam(p, which, step)
            if (id == null) 0 else p[id] and 0xFF
        }
    }

    private fun file(hex: String): IntArray? {
        val loc = BandComposer.locate(hex) ?: return null
        return BandEngine.parameters(loc.body)
    }

    /** Bit pattern `which` of the packet's program (empty when the band ignores the packet). */
    fun bits(hex: String, which: Int): List<Boolean> {
        val p = file(hex) ?: return emptyList()
        return bits(p, which)
    }

    /** Value list `which` of the packet's program. */
    fun values(hex: String, which: Int): List<Int> {
        val p = file(hex) ?: return emptyList()
        return values(p, which)
    }

    /**
     * The packet with step `step` of bit pattern `which` flipped: the byte that holds the bit is
     * rewritten through `BandMotion.setting`. null when the step does not exist, its byte is not a
     * free pattern byte, or the packet has no room.
     */
    fun togglingBit(hex: String, which: Int, step: Int): String? {
        if (!isBits(which)) return null
        val p = file(hex) ?: return null
        if (step < 0 || step >= length(p, which)) return null
        val id = dataParam(p, which, step) ?: return null
        if (id !in dataRange) return null
        return BandMotion.setting(hex, id, p[id] xor bitMask(step))
    }

    /** The packet with step `step` of value list `which` set to `value` (0...255). */
    fun settingValue(hex: String, which: Int, step: Int, to: Int): String? {
        if (which != 2 && which != 3) return null
        val p = file(hex) ?: return null
        if (step < 0 || step >= length(p, which)) return null
        val id = dataParam(p, which, step) ?: return null
        if (id !in dataRange) return null
        return BandMotion.setting(hex, id, to and 0xFF)
    }
}

// MARK: - The knobs of a built-in effect

/** One argument of a built-in effect: the engine parameter(s) it ends up in. */
data class BandCallArg(
    /** Argument slot, 0...7 (the position after a 58–5F "hand over" step). */
    val index: Int,
    val params: List<Int>,
    val name: String,
)

/**
 * Built-in effects are small programs that TAKE ARGUMENTS: a `58–5F` step in front of the call
 * hands over up to eight values and the built-in copies them into engine parameters. This works
 * out, by running the engine, which parameter each argument of each built-in lands in — so every
 * built-in's knobs can be named and set.
 */
object BandCall {
    /** The value an argument has when the program never hands one over. */
    const val idleArgument: Int = 0x0C

    private val cache = HashMap<Int, List<BandCallArg>>()

    private fun file(id: Int, args: ByteArray): IntArray? =
        BandEngine.parameters(byteArrayOf(0x00, 0x00, 0x5F) + args + byteArrayOf(0x48, (id and 0xFF).toByte()))

    /** The arguments built-in `id` reads, in slot order. Empty when it takes none. */
    fun arguments(id: Int): List<BandCallArg> {
        synchronized(cache) { cache[id] }?.let { return it }
        val out = ArrayList<BandCallArg>()
        if (BandEngine.builtInProgram(id) != null) {
            val probes = intArrayOf(0x04, 0x22, 0x55)
            for (k in 0 until 8) {
                val files = ArrayList<IntArray>()
                for (v in probes) {
                    val args = ByteArray(8) { 0x10 }
                    args[k] = v.toByte()
                    file(id, args)?.let { files.add(it) }
                }
                if (files.size != probes.size) continue
                // The parameter carries the argument itself, whatever it is.
                val fed = files[0].indices.filter { i -> probes.indices.all { files[it][i] == probes[it] } }
                if (fed.isEmpty()) continue
                out.add(BandCallArg(k, fed, knobName(fed)))
            }
        }
        synchronized(cache) { cache[id] = out }
        return out
    }

    private fun knobName(params: List<Int>): String {
        if (params == listOf(0x10, 0x11, 0x12, 0x13, 0x14)) return "Every LED shows"
        if (params == listOf(0x3D, 0x41, 0x46)) return "All three oscillators: shape"
        if (params == listOf(0x3E, 0x42, 0x47)) return "All three oscillators: period"
        if (params.size == 1) return BandParams.name(params[0])
        return BandParams.name(params[0]) + " (+${params.size - 1} more)"
    }

    /**
     * Where a program calls a built-in: the call step, the built-in, and the hand-over step
     * directly in front of it (if any).
     */
    data class Site(
        val call: ProgramStep,
        val id: Int,
        val handOver: ProgramStep?,
        /** The values handed over, slot 0 first. */
        val given: List<Int>,
    )

    /** The first built-in call of the packet's program. */
    fun site(hex: String): Site? {
        val loc = BandComposer.locate(hex) ?: return null
        val body = loc.body
        fun at(k: Int): Int = body[k].toInt() and 0xFF
        val all = BandComposer.steps(hex)
        for ((n, s) in all.withIndex()) {
            if (s.start < 2 || s.length < 2) continue
            val op = at(s.start)
            if (op != 0x48 && op != 0x4A) continue
            val id = at(s.start + 1)
            if (op == 0x4A) {
                return Site(s, id, null, if (s.length >= 3) listOf(at(s.start + 2)) else emptyList())
            }
            if (n > 0) {
                val prev = all[n - 1]
                if (prev.start >= 2 && at(prev.start) and 0xF8 == 0x58 && prev.length >= 2) {
                    return Site(s, id, prev, (1 until prev.length).map { at(prev.start + it) })
                }
            }
            return Site(s, id, null, emptyList())
        }
        return null
    }

    /** Argument `index` of the program's built-in call as it stands (the idle value when not given). */
    fun value(hex: String, index: Int): Int? {
        val s = site(hex) ?: return null
        return if (index < s.given.size) s.given[index] else idleArgument
    }

    /**
     * The packet with argument `index` of its built-in call set to `value`: the hand-over step is
     * changed, widened or added. null when there is no call or it does not fit.
     */
    fun setting(hex: String, index: Int, to: Int): String? {
        if (index < 0 || index >= 8) return null
        val s = site(hex) ?: return null
        val loc = BandComposer.locate(hex) ?: return null
        val v = (to and 0xFF).toByte()
        if ((loc.body[s.call.start].toInt() and 0xFF) == 0x4A) {
            if (index != 0 || s.call.length < 3) return null
            return BandComposer.replacingBody(hex, s.call.start + 2, s.call.start + 3, byteArrayOf(v))
        }
        val given = ArrayList<Byte>(s.given.map { (it and 0xFF).toByte() })
        while (given.size <= index) given.add(idleArgument.toByte())
        given[index] = v
        val step = byteArrayOf((0x58 + given.size - 1).toByte()) + given.toByteArray()
        val old = s.handOver
        if (old != null) return BandComposer.replacingStep(hex, old, step)
        return BandComposer.insertingStep(hex, step, s.call.start)
    }
}
