package com.magicmaker.android.core

// The Lab's library of building blocks. Everything listed here was run on the MagicBand+ firmware
// (colour layout x motion, every built-in effect, every starting look): the labels say what the band
// was seen to do, and the list leaves out what stays dark. BandBlocksTest re-checks it against the
// same engine the preview uses. Mirror of iOS BandBlocks.swift.

object BandBlocks {
    // MARK: - Colours and buzz

    fun colourLabel(index: Int): String {
        val i = index and 0x1F
        return "#" + "%02X".format(i) + " " + StarlightColors.nameFor(i)
    }

    /** One LED target a solid colour step can light (top three bits of its colour byte). */
    data class SolidTarget(val field: Int, val label: String)

    /** The LEDs a solid colour step can light (top three bits of its colour byte). */
    val solidTargets: List<SolidTarget> = listOf(
        SolidTarget(7, "All five LEDs"),
        SolidTarget(1, "Top-right only"),
        SolidTarget(2, "Bottom-right only"),
        SolidTarget(3, "Bottom-left only"),
        SolidTarget(4, "Top-left only"),
    )

    data class BuzzPattern(val id: Int, val name: String, val detail: String)

    /**
     * The band's vibration patterns, exactly as its firmware stores them (pulse lengths and
     * strengths). There are eleven; B0 stops the motor and BC–BF do nothing.
     */
    val buzzPatterns: List<BuzzPattern> = listOf(
        BuzzPattern(0, "No buzz", "B0 stops / no vibration."),
        BuzzPattern(1, "Short tap", "One 85 ms tap."),
        BuzzPattern(2, "Double tap", "Two 85 ms taps, 250 ms apart (0.4 s)."),
        BuzzPattern(3, "Triple tap", "Three 85 ms taps, 250 ms apart (0.8 s)."),
        BuzzPattern(4, "Rising three", "85 ms, 200 ms, 300 ms buzzes (0.8 s)."),
        BuzzPattern(5, "Six-tap burst", "Six quick 85 ms taps (1 s)."),
        BuzzPattern(6, "Short-long-short", "Three short, three long, three short (2 s)."),
        BuzzPattern(7, "Long swell", "Strength ramps up and down twice (1.7 s)."),
        BuzzPattern(8, "Pulsing swell", "Ten pulses that grow then fade (1.2 s)."),
        BuzzPattern(9, "Short buzz", "One 150 ms buzz."),
        BuzzPattern(10, "Medium buzz", "One 350 ms buzz."),
        BuzzPattern(11, "Long buzz", "One 700 ms buzz."),
    )

    /** One pulse of a buzz: how long, and how strong (0...255; 0 is a pause). */
    data class BuzzPulse(val ms: Int, val strength: Int)

    /**
     * A buzz pattern as the band's motor plays it: (milliseconds, strength 0...255) in order;
     * strength 0 is a pause. Empty for "no buzz" and the ids the band ignores.
     */
    fun buzzPulses(pattern: Int): List<BuzzPulse> {
        fun taps(on: List<Int>, gap: Int): List<BuzzPulse> {
            val out = ArrayList<BuzzPulse>()
            for ((n, d) in on.withIndex()) {
                if (n > 0) out.add(BuzzPulse(gap, 0))
                out.add(BuzzPulse(d, 255))
            }
            return out
        }
        return when (pattern and 0x0F) {
            1 -> taps(listOf(85), 0)
            2 -> taps(listOf(85, 85), 250)
            3 -> taps(listOf(85, 85, 85), 250)
            4 -> taps(listOf(85, 200, 300), 100)
            5 -> taps(listOf(85, 85, 85, 85, 85, 85), 100)
            6 -> taps(listOf(85, 85, 85), 85) + listOf(BuzzPulse(85, 0)) + taps(listOf(170, 170, 170), 170) +
                listOf(BuzzPulse(170, 0)) + taps(listOf(85, 85, 85), 85)
            7 -> {
                // Strength climbs, falls and climbs again in 20 ms steps.
                val ramp = (0 until 28).map { k -> minOf(246, 1 + k * 245 / 27) }
                (ramp + ramp.reversed() + ramp).map { BuzzPulse(20, it) }
            }
            8 -> {
                val out = ArrayList<BuzzPulse>()
                for ((n, v) in listOf(10, 55, 110, 155, 210, 255, 210, 155, 110, 55).withIndex()) {
                    if (n > 0) out.add(BuzzPulse(35, 0))
                    out.add(BuzzPulse(85, v))
                }
                out
            }
            9 -> listOf(BuzzPulse(150, 255))
            10 -> listOf(BuzzPulse(350, 255))
            11 -> listOf(BuzzPulse(700, 255))
            else -> emptyList()
        }
    }

    /** (value, label) for a buzz picker. */
    val buzzOptions: List<Pair<Int, String>> =
        buzzPatterns.map { it.id to (if (it.id == 0) it.name else it.name + " · " + it.detail) }

    fun buzzLabel(pattern: Int): String {
        val p = pattern and 0x0F
        for (b in buzzPatterns) if (b.id == p) return b.name
        return "Nothing (B" + "%X".format(p) + " is ignored)"
    }

    // MARK: - Built-in effects (program step 48 xx)

    data class BuiltIn(
        val id: Int,
        val name: String,
        /**
         * True when it animates the colours of the colour step in front of it; false when it
         * brings its own colours (the colour step then makes no difference).
         */
        val usesColours: Boolean,
        /** Worth showing first: it visibly moves on its own. */
        val featured: Boolean,
    ) {
        val label: String
            get() = name + " · " + "%02X".format(id) + (if (usesColours) "" else " (own colours)")
    }

    /**
     * Every built-in the band lights up with when called on its own after a colour step. Five ids
     * (86, 87, 8B, 8E, 99) stay dark alone — they are parts used by other built-ins — and are left out.
     */
    val builtIns: List<BuiltIn> = listOf(
        BuiltIn(0xA2, "Breathe", usesColours = true, featured = true),
        BuiltIn(0x81, "Fade in, again and again", usesColours = true, featured = true),
        BuiltIn(0x8C, "Blink", usesColours = true, featured = true),
        BuiltIn(0x93, "Slow flash", usesColours = true, featured = true),
        BuiltIn(0x8F, "Centre and corners take turns", usesColours = true, featured = true),
        BuiltIn(0x9F, "Centre / corners flip", usesColours = true, featured = true),
        BuiltIn(0xAE, "Sparkle", usesColours = true, featured = true),
        BuiltIn(0xA5, "Red sparks over your colours", usesColours = true, featured = true),
        BuiltIn(0xA8, "Twinkle sparks", usesColours = true, featured = true),
        BuiltIn(0xA9, "Twinkle sparks (variant)", usesColours = true, featured = false),
        BuiltIn(0xAF, "Slow build-up", usesColours = true, featured = true),
        BuiltIn(0x97, "Rainbow, smooth", usesColours = false, featured = true),
        BuiltIn(0x85, "Rainbow steps", usesColours = false, featured = true),
        BuiltIn(0x84, "Rainbow, slow", usesColours = false, featured = false),
        BuiltIn(0x9B, "Rainbow wave", usesColours = false, featured = true),
        BuiltIn(0xA6, "Rainbow chase", usesColours = false, featured = true),
        BuiltIn(0xB0, "Rainbow wheel", usesColours = false, featured = true),
        BuiltIn(0x90, "Yellow chase", usesColours = false, featured = true),
        BuiltIn(0x91, "Yellow / red flash", usesColours = false, featured = true),
        BuiltIn(0xAA, "Blue-purple-red drift", usesColours = false, featured = false),
        BuiltIn(0x80, "Blue blip, one corner", usesColours = false, featured = false),
        BuiltIn(0x88, "Rainbow steps, then fade", usesColours = false, featured = false),
        BuiltIn(0x89, "Rainbow, slow (variant)", usesColours = false, featured = false),
        BuiltIn(0x96, "Green-to-red steps", usesColours = false, featured = false),
        BuiltIn(0x9C, "Red to green, slowly", usesColours = false, featured = false),
        BuiltIn(0xA0, "Rainbow steps (variant)", usesColours = false, featured = false),
        BuiltIn(0xA1, "Rainbow, slow (variant 2)", usesColours = false, featured = false),
        BuiltIn(0xA7, "Rainbow chase (variant)", usesColours = false, featured = false),
        BuiltIn(0xAD, "Rainbow steps (variant 2)", usesColours = false, featured = false),
        BuiltIn(0x8D, "Centre and corners, then centre", usesColours = true, featured = false),
        BuiltIn(0x9E, "Centre and corners, then corners", usesColours = true, featured = false),
        BuiltIn(0x92, "Flash with a white centre", usesColours = true, featured = false),
        BuiltIn(0x98, "Quick flashes", usesColours = true, featured = false),
        BuiltIn(0x9D, "Quick flashes (variant)", usesColours = true, featured = false),
        BuiltIn(0x82, "Steady, corners dimmed", usesColours = true, featured = false),
        BuiltIn(0x83, "Steady, centre dimmed", usesColours = true, featured = false),
        BuiltIn(0x8A, "Steady (needs parameters to move)", usesColours = true, featured = false),
        BuiltIn(0x94, "Steady (94, needs parameters)", usesColours = true, featured = false),
        BuiltIn(0x95, "Steady (95, needs parameters)", usesColours = true, featured = false),
        BuiltIn(0x9A, "Steady (9A, needs parameters)", usesColours = true, featured = false),
        BuiltIn(0xA3, "Steady (A3, needs parameters)", usesColours = true, featured = false),
        BuiltIn(0xA4, "Steady (A4, needs parameters)", usesColours = true, featured = false),
        BuiltIn(0xAB, "Steady (AB, needs parameters)", usesColours = true, featured = false),
        BuiltIn(0xAC, "Green-aqua-blue, steady", usesColours = false, featured = false),
        BuiltIn(0xB1, "Centre + bottom-right turn red", usesColours = true, featured = false),
        BuiltIn(0xB2, "Centre + bottom-right turn green", usesColours = true, featured = false),
        BuiltIn(0xB3, "Centre + bottom-right turn blue", usesColours = true, featured = false),
        BuiltIn(0xB4, "Centre + bottom-right turn cyan", usesColours = true, featured = false),
        BuiltIn(0xB5, "Centre + bottom-right turn magenta", usesColours = true, featured = false),
        BuiltIn(0xB6, "Centre + bottom-right turn yellow", usesColours = true, featured = false),
        BuiltIn(0xB7, "Centre + bottom-right turn pink", usesColours = true, featured = false),
        BuiltIn(0xB8, "Centre + bottom-right turn red (B8)", usesColours = true, featured = false),
        BuiltIn(0xB9, "Centre + bottom-right turn white", usesColours = true, featured = false),
    )

    fun builtIn(id: Int): BuiltIn? {
        for (b in builtIns) if (b.id == id) return b
        return null
    }

    // MARK: - Motion choices

    data class MotionChoice(
        val motion: BandComposer.Motion,
        val name: String,
        val note: String,
    )

    /**
     * Motions built straight from engine parameters (each checked on the band engine and
     * firmware). They are ordinary steps: every value in them can be changed afterwards.
     */
    data class Recipe(
        val name: String,
        val note: String,
        val bytes: ByteArray,
    ) {
        override fun equals(other: Any?): Boolean =
            other is Recipe && name == other.name && note == other.note && bytes.contentEquals(other.bytes)

        override fun hashCode(): Int = (name.hashCode() * 31 + note.hashCode()) * 31 + bytes.contentHashCode()
    }

    private fun recipe(name: String, note: String, vararg b: Int): Recipe =
        Recipe(name, note, ByteArray(b.size) { b[it].toByte() })

    val recipes: List<Recipe> by lazy {
        listOf(
            recipe("Pulse", "Brightness follows a 2 s sine.", 0xD1, 0x3D, 0x02, 0x0A, 0xD0, 0x37, 0xF0),
            recipe("Pulse, fast", "Brightness follows a 0.6 s sine.", 0xD1, 0x3D, 0x02, 0x03, 0xD0, 0x37, 0xF0),
            recipe("Heartbeat", "Brightness follows half-sine bumps.", 0xD1, 0x3D, 0x04, 0x06, 0xD0, 0x37, 0xF0),
            recipe("Strobe", "On / off every 0.2 s.", 0xD1, 0x3D, 0x07, 0x01, 0xD0, 0x37, 0xF0),
            recipe("Slow blink", "On / off every 2 s.", 0xD1, 0x3D, 0x07, 0x0A, 0xD0, 0x37, 0xF0),
            recipe("Fade in, once", "Brightness ramps up over 4 s and stays.", 0xD1, 0x3D, 0x86, 0x14, 0xD0, 0x37, 0xF0),
            recipe("Fade out, once", "Brightness ramps down over 4 s.", 0xD1, 0x3D, 0xC6, 0x14, 0xD0, 0x37, 0xF0),
            recipe("Flicker", "Brightness follows smooth noise.", 0xD1, 0x3D, 0x0A, 0x02, 0xD0, 0x37, 0xF0),
            recipe("Random flashes", "Brightness follows random pulses.", 0xD1, 0x3D, 0x08, 0x03, 0xD0, 0x37, 0xF0),
            recipe("Random brightness", "A new brightness every step.", 0xD0, 0x37, 0x84),
            recipe("Crossfade", "Centre and corners swap colours smoothly.", 0x58, 0xF4, 0x48, 0x82, 0xD1, 0x46, 0x02, 0x0F),
            recipe("Crossfade wave", "The swap ripples from LED to LED.", 0x58, 0xF4, 0x48, 0x82, 0xD1, 0x46, 0x02, 0x0F, 0xD0, 0x65, 0x0A),
            recipe("LEDs take turns", "The LED mask follows a ramp.", 0xD0, 0x31, 0xF0),
            recipe("Twinkle", "Sparks start at random and fade.", 0x59, 0x20, 0x60, 0x48, 0xAE),
            recipe("Twinkle, busy", "More sparks, quicker fade.", 0x59, 0x70, 0x40, 0x48, 0xAE),
            recipe("Flash pattern", "Brightness follows an on/off bit pattern.", 0x5B, 0x04, 0x08, 0xAA, 0x00, 0x48, 0x9D),
        )
    }

    /** The motions the simple builder offers, most useful first. */
    val motions: List<MotionChoice> = run {
        val out = ArrayList<MotionChoice>()
        out.add(MotionChoice(BandComposer.Motion.still, "Steady", "The colours just glow, then fade."))
        out.add(MotionChoice(BandComposer.Motion.rotate, "Rotate", "Your colours circle the band."))
        out.add(MotionChoice(BandComposer.Motion.shuffle, "Shuffle", "Your colours swap places."))
        for (r in recipes) out.add(MotionChoice(BandComposer.Motion.custom(r.bytes), r.name, r.note))
        for (b in builtIns) if (b.featured) {
            out.add(MotionChoice(BandComposer.Motion.builtIn(b.id), b.name,
                if (b.usesColours) "Moves your colours." else "Brings its own colours."))
        }
        for (b in builtIns) if (!b.featured) {
            out.add(MotionChoice(BandComposer.Motion.builtIn(b.id), b.name,
                if (b.usesColours) "Uses your colours." else "Brings its own colours."))
        }
        out
    }

    fun motionName(m: BandComposer.Motion): String = when (m) {
        is BandComposer.Motion.still -> "Steady"
        is BandComposer.Motion.rotate -> "Rotate"
        is BandComposer.Motion.shuffle -> "Shuffle"
        is BandComposer.Motion.builtIn ->
            if (BandStored.ids.contains(m.id)) BandStored.name(m.id) + " (on the band)"
            else builtIn(m.id)?.name ?: ("Built-in " + "%02X".format(m.id))
        is BandComposer.Motion.custom -> recipes.firstOrNull { it.bytes.contentEquals(m.raw) }?.name ?: run {
            // A built-in with its knobs turned: name the built-in.
            val b = m.raw
            var at = 0
            if (b.isNotEmpty() && (b[0].toInt() and 0xF8) == 0x58) at = (b[0].toInt() and 0x07) + 2
            val known = if (at + 1 < b.size && (b[at].toInt() and 0xFF) == 0x48) builtIn(b[at + 1].toInt() and 0xFF) else null
            if (known != null) known.name + ", adjusted"
            // A wait first and a wait-and-loop last: a sequence of scenes.
            else if (b.isNotEmpty() && ((b[0].toInt() and 0xF0) == 0xF0 || (b[0].toInt() and 0xFF) == 0x44) &&
                b.size >= 4 && (b[b.size - 2].toInt() and 0xFF) == 0x45) "Scene sequence"
            else "Custom"
        }
    }

    // MARK: - Steps a person can add

    data class StepChoice(
        val name: String,
        val note: String,
        val bytes: ByteArray,
    ) {
        override fun equals(other: Any?): Boolean =
            other is StepChoice && name == other.name && note == other.note && bytes.contentEquals(other.bytes)

        override fun hashCode(): Int = (name.hashCode() * 31 + note.hashCode()) * 31 + bytes.contentHashCode()
    }

    /**
     * Ready-made steps for "ADD A STEP". Each is complete (its length is right) and editable
     * afterwards like any other step.
     */
    val addableSteps: List<StepChoice> = listOf(
        StepChoice("One colour, all LEDs", "0E — a solid colour.", byteArrayOf(0x0E, 0xFB.toByte())),
        StepChoice("Centre + corners", "0F — two colours.", byteArrayOf(0x0F, 0x5B, 0x55)),
        StepChoice("Five LED colours", "0F — one colour per LED.", byteArrayOf(0x0F, 0xB5.toByte(), 0xB2.toByte(), 0xB9.toByte(), 0xB6.toByte(), 0xA4.toByte())),
        StepChoice("Rotate", "30 — the colours circle the band.", byteArrayOf(0x30)),
        StepChoice("Shuffle", "31 — the colours swap places.", byteArrayOf(0x31)),
        StepChoice("Built-in effect", "48 xx — pick which one afterwards.", byteArrayOf(0x48, 0xA2.toByte())),
        StepChoice("Set a parameter", "D0 — one engine parameter (number, value).", byteArrayOf(0xD0.toByte(), 0x37, 0xF4.toByte())),
        StepChoice("Vibration", "Bx — a buzz pattern.", byteArrayOf(0xB1.toByte())),
    )

    // MARK: - Starting looks

    data class Look(val name: String, val hex: String)

    /**
     * Whole effects to start from: the simple shapes first, then the recorded park effects. Every
     * one is accepted and lights up on the band firmware.
     */
    val looks: List<Look> = run {
        val t = BandComposer.Timing(startDelay = 0, hold = 0, speed = 0, fade = 2, repeats = 5)
        fun make(name: String, layout: BandComposer.Layout, colours: List<Int>, motion: BandComposer.Motion): Look =
            Look(name, BandComposer.compose(layout = layout, colours = colours, motion = motion, buzz = 0,
                timing = t, reach = BandComposer.Reach.plain, channel = 1))
        val out = ArrayList<Look>()
        out.add(make("One colour", BandComposer.Layout.all, listOf(0x16), BandComposer.Motion.still))
        out.add(make("Centre + corners", BandComposer.Layout.centreRing, listOf(0x1B, 0x15), BandComposer.Motion.still))
        out.add(make("Five colours", BandComposer.Layout.five, listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.Motion.still))
        out.add(make("Rotating colours", BandComposer.Layout.five, listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.Motion.rotate))
        out.add(make("Shuffling colours", BandComposer.Layout.five, listOf(0x08, 0x16, 0x08, 0x16, 0x1B), BandComposer.Motion.shuffle))
        out.add(make("Breathe", BandComposer.Layout.all, listOf(0x08), BandComposer.Motion.builtIn(0xA2)))
        out.add(make("Sparkle", BandComposer.Layout.five, listOf(0x1B, 0x16, 0x1B, 0x16, 0x1B), BandComposer.Motion.builtIn(0xAE)))
        out.add(make("Twinkle sparks", BandComposer.Layout.all, listOf(0x19), BandComposer.Motion.builtIn(0xA8)))
        out.add(make("Your gradient, travelling", BandComposer.Layout.none, emptyList(),
            BandComposer.Motion.custom(byteArrayOf(0x29, 0x05, 0x15, 0x12, 0x19, 0x16, 0x04, 0x48, 0xA1.toByte(), 0xD0.toByte(), 0x0E,
                0xFF.toByte(), 0xD1.toByte(), 0x4D, 0xF4.toByte(), 0x19, 0xD1.toByte(), 0x46, 0x06, 0x0F))))
        out.add(make("Rainbow", BandComposer.Layout.none, emptyList(), BandComposer.Motion.builtIn(0x97)))
        out.add(make("Rainbow chase", BandComposer.Layout.none, emptyList(), BandComposer.Motion.builtIn(0xA6)))
        out.add(make("Rainbow wheel", BandComposer.Layout.none, emptyList(), BandComposer.Motion.builtIn(0xB0)))
        for (show in LabPacketBuilder.showEffects) {
            out.add(Look(show.first, HexUtils.canonicalHex(show.second)))
        }
        out
    }
}
