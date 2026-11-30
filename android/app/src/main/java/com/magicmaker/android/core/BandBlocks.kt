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

    fun buzzLabel(pattern: Int): String {
        val p = pattern and 0x0F
        if (p == 0) return "No buzz"
        for (v in LabPacketBuilder.vibrationPatterns) if (v.id == p) return "Buzz · " + v.label
        return "Buzz · pattern $p"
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

    /** The motions the simple builder offers, most useful first. */
    val motions: List<MotionChoice> = run {
        val out = ArrayList<MotionChoice>()
        out.add(MotionChoice(BandComposer.Motion.still, "Steady", "The colours just glow, then fade."))
        out.add(MotionChoice(BandComposer.Motion.rotate, "Rotate", "Your colours circle the band."))
        out.add(MotionChoice(BandComposer.Motion.shuffle, "Shuffle", "Your colours swap places."))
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
        is BandComposer.Motion.builtIn -> builtIn(m.id)?.name ?: ("Built-in " + "%02X".format(m.id))
        is BandComposer.Motion.custom -> "Custom (" + HexUtils.bytesToHex(m.raw).uppercase() + ")"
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
                timing = t, reach = BandComposer.Reach.plain, channel = 0))
        val out = ArrayList<Look>()
        out.add(make("One colour", BandComposer.Layout.all, listOf(0x16), BandComposer.Motion.still))
        out.add(make("Centre + corners", BandComposer.Layout.centreRing, listOf(0x1B, 0x15), BandComposer.Motion.still))
        out.add(make("Five colours", BandComposer.Layout.five, listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.Motion.still))
        out.add(make("Rotating colours", BandComposer.Layout.five, listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.Motion.rotate))
        out.add(make("Shuffling colours", BandComposer.Layout.five, listOf(0x08, 0x16, 0x08, 0x16, 0x1B), BandComposer.Motion.shuffle))
        out.add(make("Breathe", BandComposer.Layout.all, listOf(0x08), BandComposer.Motion.builtIn(0xA2)))
        out.add(make("Sparkle", BandComposer.Layout.five, listOf(0x1B, 0x16, 0x1B, 0x16, 0x1B), BandComposer.Motion.builtIn(0xAE)))
        out.add(make("Twinkle sparks", BandComposer.Layout.all, listOf(0x19), BandComposer.Motion.builtIn(0xA8)))
        out.add(make("Rainbow", BandComposer.Layout.none, emptyList(), BandComposer.Motion.builtIn(0x97)))
        out.add(make("Rainbow chase", BandComposer.Layout.none, emptyList(), BandComposer.Motion.builtIn(0xA6)))
        out.add(make("Rainbow wheel", BandComposer.Layout.none, emptyList(), BandComposer.Motion.builtIn(0xB0)))
        for (show in LabPacketBuilder.showEffects) {
            out.add(Look(show.first, HexUtils.canonicalHex(show.second)))
        }
        out
    }
}
