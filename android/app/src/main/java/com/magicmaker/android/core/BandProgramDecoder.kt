package com.magicmaker.android.core

/**
 * Explains an E9 effect body byte by byte: the header fields and every instruction in the program
 * (body[2..]). The long "data" hex a packet ends with is not opaque — it is real engine
 * instructions (set a colour, rotate, set a parameter, buzz). This walks them the way the band does
 * (opcode -> size) and labels each slice in plain English. Mirror of iOS BandProgramDecoder.swift;
 * behaviour follows docs/BAND_ENGINE.md.
 */
data class ProgramStep(
    /** Byte offset within the body (body[0] is the start byte). */
    val start: Int,
    val length: Int,
    /** The bytes, as hex. */
    val hex: String,
    /** Short label, e.g. "Solid colour" or "Rotate". */
    val title: String,
    /** One line of plain English. */
    val detail: String,
    /** The parts of this step a person can change, each one byte (or part of a byte) of the step. */
    val fields: List<StepField> = emptyList(),
)

/** One editable part of a step: which byte (offset inside the step) and what kind of value it is. */
data class StepField(
    val offset: Int,
    val kind: Kind,
    val label: String,
    /**
     * For a plain value that is written to an engine parameter: which one (so the right choices
     * can be offered and the value read in words).
     */
    val param: Int? = null,
) {
    enum class Kind {
        startDelay,   // header byte 0, low 6 bits: x 20 ms
        hold,         // header byte 0, top 2 bits: 0 / 0.5 / 1 / 2 s
        speed,        // header byte 1, top 2 bits: 50 / 100 / 250 / 500 ms per frame
        fade,         // header byte 1, bits 4-5: 0 / 0.5 / 1 / 2 s
        repeats,      // header byte 1, low 4 bits: 1...15
        palette,      // low 5 bits = palette colour, the top 3 bits stay
        leds,         // top 3 bits of a solid colour byte: which LEDs
        buzz,         // low 4 bits of a Bx byte: 0 = none, 1...15 = pattern
        arrange,      // the whole byte: 30 rotate / 31 shuffle
        subEffect,    // the whole byte: built-in effect id 80...B9
        value,        // the whole byte, any value
    }
}

object BandProgramDecoder {
    fun explain(body: ByteArray): List<ProgramStep> {
        if (body.size < 2) {
            if (body.isEmpty()) return emptyList()
            return listOf(ProgramStep(0, body.size, hex(body), "Too short",
                "An effect body needs at least the two header bytes."))
        }
        val out = ArrayList<ProgramStep>()
        val b0 = body[0].toInt() and 0xFF
        val pre = (b0 and 0x3F) * 20
        val head = intArrayOf(0, 500, 1000, 2000)[b0 shr 6]
        out.add(ProgramStep(0, 1, b(body[0]), "Start / hold",
            (if (pre == 0) "No delay" else "Wait $pre ms") + " before starting" +
                (if (head == 0) "" else "; hold the last image ${ms(head)} into the fade"),
            listOf(StepField(0, StepField.Kind.startDelay, "Start delay"),
                StepField(0, StepField.Kind.hold, "Hold at the end"))))
        val b1 = body[1].toInt() and 0xFF
        val step = if (b1 == 0) 100 else intArrayOf(50, 100, 250, 500)[b1 shr 6]
        val fade = if (b1 == 0) 0 else intArrayOf(0, 500, 1000, 2000)[(b1 shr 4) and 3]
        val reps = if (b1 == 0) 1 else maxOf(1, b1 and 0x0F)
        out.add(ProgramStep(1, 1, b(body[1]), "Timing",
            "$step ms per frame · plays ${reps}×" + (if (fade == 0) " · no fade" else " · ${ms(fade)} fade"),
            listOf(StepField(0, StepField.Kind.speed, "Speed"),
                StepField(0, StepField.Kind.repeats, "Plays"),
                StepField(0, StepField.Kind.fade, "Fade out"))))
        val prog = body.copyOfRange(2, body.size)
        if (prog.isEmpty()) {
            out.add(ProgramStep(2, 0, "", "No program", "Nothing after the header — the band ignores this packet."))
            return out
        }
        var i = 0
        var guard = 0
        while (i < prog.size && guard < 64) {
            guard++
            val s = step(prog, i)
            val len = maxOf(1, minOf(s.length, prog.size - i))
            out.add(ProgramStep(2 + i, len, hex(prog.copyOfRange(i, i + len)), s.title, s.detail,
                fields(prog, i, len)))
            i += len
        }
        return out
    }

    private data class Ins(val length: Int, val title: String, val detail: String)

    /** An operand as the engine reads it: 80+ is "the value of" a parameter or driver, below that a
     *  fixed number (the byte doubled). */
    private fun operandText(v: Int): String {
        if (v and 0x80 != 0) return BandParams.driverName(v and 0x7F)
        return "${v * 2}"
    }

    private val primaries: List<String> = listOf("off", "blue", "green", "cyan", "red", "magenta", "yellow", "white")

    /** The instructions whose behaviour is spelled out exactly from the engine's interpreter. */
    private fun exact(p: ByteArray, i: Int): Ins? {
        val op = p[i].toInt() and 0xFF
        fun b(k: Int): Int = if (i + k < p.size) p[i + k].toInt() and 0xFF else 0
        val rest = p.size - i
        return when (op) {
            0x03, 0x04, 0x05, 0x07, 0x08, in 0x15..0x1F, in 0x35..0x43, 0x49, 0x4B, 0x4D, 0x4F, in 0x90..0x9F, in 0xE0..0xEF ->
                Ins(rest, "Stop", "${hx(op)} is not an instruction: the band stops reading the program here" +
                    (if (rest > 1) " and ignores the ${rest - 1} byte(s) after it." else "."))
            in 0x80..0x8F -> {
                val kind = op and 7
                val x = operandText(b(1))
                val y = operandText(b(2))
                val test = when (kind) {
                    0 -> "$x equals $y"
                    1 -> "$x is less than $y"
                    2 -> "$x and $y share a set bit"
                    3 -> "$x or $y is not zero"
                    4 -> "$y is between $x and ${operandText(b(3))}"
                    else -> ""
                }
                val size = if (kind == 4) 4 else 3
                if (test.isEmpty()) {
                    Ins(size, "Condition", if (op and 8 != 0) "Never true: the program stops here." else "Always passes: carries on.")
                } else {
                    Ins(size, "Condition", (if (op and 8 != 0) "Carry on only if " else "Stop here if ") + test + ".")
                }
            }
            0x44 -> Ins(2, "Wait", "Hold for ${operandText(b(1))} ticks of 0.1 s, then carry on with the rest (which must sit in the first 19 program bytes).")
            0x45 -> Ins(2, "Wait and loop", "Hold for ${operandText(b(1))} ticks of 0.1 s, then run the program again from its start.")
            0x46, 0x47 -> Ins(1, "Wait until", "Hold here; carry on when the condition right after this is met.")
            0xF0 -> Ins(rest, "Hold forever", "The program rests here for good: what is showing stays" +
                (if (rest > 1) " and the ${rest - 1} byte(s) after it never run." else "."))
            in 0xF1..0xFF -> Ins(1, "Wait", "Hold for ${op and 0x0F} tick(s) of 0.1 s, then carry on with the rest (which must sit in the first 19 program bytes).")
            0x4C, 0x4E -> Ins(if (op == 0x4E) 3 else 2, "Call effect",
                "Run built-in effect ${hx(b(1))}" + (BandBlocks.builtIn(b(1))?.let { ": " + it.name } ?: "") + ".")
            0x14 -> Ins(rest, "Store effect", "Keep the bytes after the first three on the band as stored effect ${hx(b(2) and 0x7F)} (key ${hx(b(1) and 0x3F)}); a later packet can run it with 48 ${hx(b(2) and 0x7F)}. This packet itself plays nothing.")
            0x01 -> {
                val x = b(1)
                val how = if (x == 0) "freshly at random"
                else if (x == 0xFF) "from this band's own ID (each band differs, the same every time)"
                else "to ${operandText(x)} (every band then makes the same \"random\" choices)"
                Ins(2, "Seed random", "Set the random generator $how.")
            }
            0x02 -> Ins(3, "Copy parameter", "${BandParams.name(b(1))} = the value of ${BandParams.driverName(b(2) and 0x7F)} right now.")
            0x06 -> Ins(3, "Halve toward", "${BandParams.name(b(1))} moves halfway toward ${b(2)}.")
            0x0A -> {
                val ctl = b(2)
                val n = minOf(ctl and 0x0F, 8)
                val vals = (0 until n).joinToString(" ") { hx(b(3 + it)) }
                val how = if (ctl and 0x80 != 0) "by the seeded random byte (the same choice until reseeded)"
                else if (ctl and 0x40 != 0) "by the distance position" else "at random each time"
                Ins(n + 3, "Pick from list", "${BandParams.name(b(1))} = one of $vals, chosen $how.")
            }
            0x0B -> Ins(2, "Set clock", "Jump the motion clock to step ${b(1)}.")
            0x0C -> Ins(2, "Reset clock", "Engine tick back to 100 ms and the motion clock to step ${b(1)}.")
            in 0xA0..0xAF -> Ins(1, "Reset clock", "Engine tick back to 100 ms and the motion clock to step ${op and 0x0F}.")
            0x0D -> Ins(1, "Random clock", "Start the motion clock at a random step and a random moment, so bands drift apart.")
            0x7C -> Ins(1, "Reset + random clock", "Reset the engine, then start the motion clock at a random step and moment.")
            0x10 -> Ins(6, "LED order", "The order Rotate and Shuffle use: positions " + (1..5).joinToString(" ") { "${b(it) % 5 + 1}" } + ".")
            0x13 -> {
                val cols = (0 until 5).joinToString(" ") { k ->
                    val x = b(1 + k)
                    "#" + hx(((x shr 4) and 3) * 85) + hx(((x shr 2) and 3) * 85) + hx((x and 3) * 85)
                }
                Ins(6, "Packed RGB", "Centre, then the corners clockwise: $cols (2 bits per channel).")
            }
            0x12 -> {
                val n = b(1) and 0x0F
                Ins(n + 2, "Gradient colours",
                    if (n in 1..3) "Gradient C = $n palette colour(s): " + (0 until n).joinToString(", ") { colourName(b(2 + it) and 0x1F) } + "."
                    else "Needs 1–3 colours; with $n the band changes nothing.")
            }
            0x28 -> {
                val n = b(1) and 0x0F
                Ins(n + 2, "Gradient RGB",
                    if (n in 3..9) "Gradient C = ${n / 3} RGB colour(s), three bytes each."
                    else "Needs 3–9 bytes; with $n the band changes nothing.")
            }
            0x29 -> {
                val n = b(1) and 0x0F
                val which = if (b(1) and 0x10 != 0) "B" else "A"
                Ins(n + 2, "Gradient palette",
                    if (n in 1..5) "Your gradient $which = $n palette colour(s): " + (0 until n).joinToString(", ") { colourName(b(2 + it) and 0x1F) } + "."
                    else "Needs 1–5 colours; with $n the band changes nothing.")
            }
            0x24 -> Ins(1, "Reset engine", "Everything back to idle; all LEDs on colour slot 1, which is black.")
            0x25 -> Ins(1, "Freeze frame", "Reset the engine but keep what the LEDs show right now as the five slot colours.")
            0x26 -> Ins(1, "Load defaults", "Parameters back to their idle values; all LEDs on colour slot 1, which is black.")
            0x27 -> Ins(1, "Engine init", "Does nothing unless followed by 06 04 86 (full engine re-initialise).")
            0x2C -> Ins(1, "Save frame", "Copy what the LEDs show right now into parameters 23–31 (gradient B and pattern data).")
            0x2D -> Ins(1, "Restore frame", "Put the frame saved by 2C back as the five slot colours.")
            0x2A, 0x2B -> Ins(2, "Tap tempo", "Count a tap; on tap ${b(1)} the time since the last one becomes the engine tick" +
                (if (op == 0x2A) " and the clock restarts." else "."))
            0x2E, 0x2F -> {
                val d = b(2).toByte().toInt()
                Ins(3, "Add to parameter", "${BandParams.name(b(1))} ${if (d < 0) "−" else "+"} ${Math.abs(d)}" +
                    (if (op == 0x2F) ", stopping at 0 and 255." else ", wrapping round."))
            }
            in 0x60..0x67 -> Ins(1, "Quick colour", "Reset the colours, then all five LEDs ${primaries[op and 7]}.")
            in 0x68..0x6F -> Ins(1, "Quick colour", "Reset the colours, then the top-right LED ${primaries[op and 7]}; the others go dark.")
            0x71, 0x73, 0x75 -> {
                val id = 0x37 + (op - 0x71) / 2
                Ins(1, "Level full", "${BandParams.name(id)} = full.")
            }
            0x72, 0x74, 0x76 -> {
                val id = 0x37 + (op - 0x72) / 2
                Ins(1, "Level zero", "${BandParams.name(id)} = 0.")
            }
            0x77 -> Ins(1, "LED layout", "Each LED shows its own colour slot (centre 1, corners 2–5); centre and corner levels full.")
            0x78 -> Ins(1, "LED layout", "Centre shows colour slot 1, all four corners slot 2; centre and corner levels full.")
            0x79 -> Ins(1, "LED layout", "Centre off; top corners show colour slot 2, bottom corners slot 1; levels full.")
            0x7B -> Ins(2, "Set hold", "${BandParams.name(0x36)} = ${BandParams.valueText(0x36, b(1))}.")
            in 0xC0..0xCF -> {
                val n = op and 0x0F
                val names = (0..n).joinToString(", ") { BandParams.name(b(1) + it) }
                Ins(n + 3, "Set by pointer", "Write ${n + 1} value(s) to the parameters that $names point at.")
            }
            else -> null
        }
    }

    private fun step(p: ByteArray, i: Int): Ins {
        val op = p[i].toInt() and 0xFF
        fun b(k: Int): Int = if (i + k < p.size) p[i + k].toInt() and 0xFF else 0
        exact(p, i)?.let { return it }
        return when (op) {
            0x0E -> { val o = b(1); Ins(2, "Solid colour", "${colourName(o and 0x1F)} on ${ledsForField(o shr 5)}") }
            0x0F -> {
                val f = b(1) shr 5
                val n = maxOf(1, minOf(f, 7))
                val count = maxOf(1, minOf(f, 5))
                val cols = (0 until count).joinToString(", ") { "${ledLabel(it, count)} ${colourName(b(1 + it) and 0x1F)}" }
                Ins(n + 1, "Per-LED colours",
                    cols + (if (count == 1 || count == 3 || count == 4) "; the other LEDs stay off" else ""))
            }
            0x13 -> Ins(6, "Packed RGB", "Five LEDs, a coarse red/green/blue each.")
            0x30 -> Ins(1, "Rotate", "The colours rotate around the band over time.")
            0x31 -> Ins(1, "Shuffle", "The colours shuffle between LEDs over time.")
            0x09 -> Ins(1, "Restart clock", "Restart the motion clock from zero.")
            0x0B -> Ins(2, "Set clock", "Set the motion clock to ${b(1)}.")
            0x0C -> Ins(2, "Reset clock", "Reset the motion clock (100 ms period).")
            in 0xA0..0xAF -> Ins(1, "Reset clock", "Reset the motion clock to ${op and 0x0F}.")
            0x0D, 0x7C -> Ins(1, "Random speed", "Start the motion clock at a random point/speed.")
            0x01, 0x36, 0x37 -> Ins(2, "Reseed random", "Reseed the random generator (changes random colours).")
            0x02 -> Ins(3, "Set parameter", "${BandParams.name(b(1))} = the value of ${BandParams.driverName(b(2))}.")
            0x06 -> Ins(3, "Blend parameter", "Blend parameter ${hx(b(1))} toward ${b(2)}.")
            0x2E, 0x2F -> Ins(3, "Adjust parameter", "${if (op == 0x2F) "Clamp" else "Wrap"}-adjust parameter ${hx(b(1))} by ${b(2).toByte()}.")
            0x0A -> { val n = minOf(b(2) and 0x0F, 8); Ins(n + 3, "Pick from list", "Set parameter ${hx(b(1))} to one of $n values.") }
            0x22 -> Ins(4, "Random parameter", "${BandParams.name(b(1))} = a random value from ${b(2)} to ${b(3)}.")
            0x23 -> Ins(5, "Random parameter", "Set parameter ${hx(b(1))} to a random, quantised value.")
            0x10 -> Ins(6, "LED order", "Set which colour each LED takes (arrangement table).")
            0x11 -> {
                val level = if ((b(1) and 0x0F) <= 3) b(1) and 0x0F else 1
                Ins(2, "Temporary brightness", "LED brightness level $level for ${((b(1) shr 4) + 1) * 15} s (not shown in the preview).")
            }
            0xB0 -> Ins(1, "No buzz", "Tail / no vibration.")
            in 0xB1..0xBF -> {
                val n = op and 0x0F
                if (n > 11) Ins(1, "No-op", "B${"%X".format(n)} is not a vibration pattern; the band ignores it.")
                else Ins(1, "Vibration", BandBlocks.buzzPatterns[n].name + ": " + BandBlocks.buzzPatterns[n].detail)
            }
            0x12 -> { val n = b(1) and 0x0F; Ins(n + 2, "Gradient colours", "Define a $n-colour gradient to sweep across the LEDs.") }
            0x28 -> { val n = b(1); Ins(maxOf(2, n + 2), "Gradient data", "Define a gradient ($n bytes) to sweep across the LEDs.") }
            0x29 -> { val n = b(1) and 0x0F; Ins(n + 2, "Gradient palette", "Define a $n-colour palette gradient.") }
            0x20 -> Ins(1, "Resume now", "Resume a paused program immediately.")
            0x21 -> Ins(1, "Cancel wait", "Cancel a pending wait.")
            0x24, 0x25, 0x26 -> Ins(1, "Reset colours", "Reset the colour state.")
            0x27 -> Ins(1, "Engine init", "Re-initialise the engine.")
            0x2A, 0x2B -> Ins(2, "Tap tempo", "Set the speed from a tap interval.")
            0x2C -> Ins(1, "Save colours", "Remember the current colours.")
            0x2D -> Ins(1, "Restore colours", "Restore the remembered colours.")
            0x32 -> Ins(5, "Band match", "Only continue on a specific band (ignored by generic bands).")
            0x33 -> Ins(3, "Band match", "Only continue on a specific band (ignored by generic bands).")
            0x44, 0x45 -> Ins(2, "Wait", "Pause for ${b(1)} motion steps, then carry on.")
            0x46, 0x47 -> Ins(1, "Wait until", "Pause until a condition holds, then carry on.")
            0x48 -> if (BandStored.ids.contains(b(1))) {
                val have = BandStored.known(b(1)) != null
                Ins(2, "Call effect", "Run ${BandStored.name(b(1))}, the effect stored on the band as ${hx(b(1))}." +
                    (if (have) "" else " The app has not stored one there: the band ignores the packet unless it has."))
            } else {
                val knobs = BandCall.arguments(b(1))
                val takes = if (knobs.isEmpty()) "" else " Knobs: " + knobs.joinToString(", ") { it.name } + "."
                Ins(2, "Call effect",
                    "Run built-in effect ${hx(b(1))}" + (BandBlocks.builtIn(b(1))?.let { ": " + it.name } ?: "") + "." + takes)
            }
            0x4A -> Ins(3, "Call effect",
                "Run built-in effect ${hx(b(1))}" + (BandBlocks.builtIn(b(1))?.let { ": " + it.name } ?: "") + ", with one argument.")
            in 0x50..0x5F -> {
                val n = op and 0x07
                if (op and 0x08 != 0) {
                    val vals = (0..n).joinToString(" ") { hx(b(1 + it)) }
                    // Followed directly by a call: say what each value becomes inside that built-in.
                    val after = i + n + 2
                    if (after + 1 < p.size && (p[after].toInt() and 0xFF) == 0x48) {
                        val id = p[after + 1].toInt() and 0xFF
                        val knobs = BandCall.arguments(id)
                        val parts = (0..n).map { k ->
                            val v = b(1 + k)
                            val knob = knobs.firstOrNull { it.index == k }
                            val first = knob?.params?.firstOrNull()
                            if (knob != null && first != null) knob.name + " = " + BandParams.valueText(first, v)
                            else "slot ${k + 1} = " + hx(v) + " (not used)"
                        }
                        val who = BandBlocks.builtIn(id)?.name ?: ("built-in " + hx(id))
                        Ins(n + 2, "Arguments", "For $who: " + parts.joinToString("; ") + ".")
                    } else Ins(n + 2, "Arguments", "Hand ${n + 1} value(s) to the built-in effect called next: $vals.")
                } else {
                    val names = (0..n).joinToString(", ") { BandParams.name(b(1 + it)) }
                    Ins(n + 2, "Take arguments", "Put the handed-over value(s) into: $names.")
                }
            }
            in 0x60..0x6F -> Ins(1, "Quick colour", "Light one zone from the opcode's bits.")
            0x70, 0x00, 0x34, 0x7D, 0x7E, 0x7F -> Ins(1, "No-op", "Does nothing.")
            in 0x71..0x79 -> Ins(1, "Preset", "Set a brightness / colour-source preset.")
            0x7A -> Ins(2, "Set mask", "LED mask = ${BandParams.valueText(0x31, b(1))}.")
            0x7B -> Ins(2, "Set hold", "Set the arrangement hold time.")
            in 0x80..0x87 -> { val four = op == 0x84; Ins(if (four) 4 else 3, "Condition", "Continue only if a parameter test passes.") }
            in 0xC0..0xCF -> { val n = op and 0x0F; Ins(n + 3, "Set parameters", "Write ${n + 1} parameter(s) indirectly.") }
            in 0xD0..0xDF -> {
                val n = op and 0x0F
                val parts = ArrayList<String>()
                // Whole RGB triples written into the colour slots: any colour, outside the palette.
                if (b(1) >= 0x55 && b(1) + n + 1 <= 0x64 && (b(1) - 0x55) % 3 == 0 && (n + 1) % 3 == 0 && i + 2 + n < p.size) {
                    for (t in 0 until (n + 1) / 3) {
                        val slot = (b(1) - 0x55) / 3 + t
                        val c = BandComposer.SlotRGB(b(2 + 3 * t), b(3 + 3 * t), b(4 + 3 * t))
                        parts.add("slot ${slot + 1} = #" + BandComposer.displayHex(c))
                    }
                    return Ins(n + 3, "Any colour", "RGB straight into the colour slots: " + parts.joinToString("; ") + ".")
                }
                for (k in 0..n) if (i + 2 + k < p.size) {
                    val id = b(1) + k
                    parts.add(BandParams.name(id) + " = " + BandParams.valueText(id, b(2 + k)))
                }
                Ins(n + 3, "Set parameters", if (parts.isEmpty()) "Write ${n + 1} engine parameter(s)." else parts.joinToString("; "))
            }
            in 0xF0..0xFF -> Ins(1, "Wait", "Pause for a number of motion steps.")
            else -> Ins(1, "Data", "Engine operand / rarely-used instruction (0x${hx(op)}).")
        }
    }

    /**
     * Which LED the k-th colour of a per-LED colour step lights, when the step carries `count`
     * colours (checked on the band firmware): the first is always the centre; with two colours the
     * second fills all four corners; otherwise they go round the corners from top-right, clockwise.
     */
    fun ledLabel(k: Int, of: Int): String {
        if (k == 0) return "Centre"
        if (of == 2) return "Corners"
        return when (k) {
            1 -> "Top-right"
            2 -> "Bottom-right"
            3 -> "Bottom-left"
            else -> "Top-left"
        }
    }

    /** The editable parts of the step at `i` of program `p`, `length` bytes long. */
    private fun fields(p: ByteArray, i: Int, length: Int): List<StepField> {
        val op = p[i].toInt() and 0xFF
        fun b(k: Int): Int = if (i + k < p.size) p[i + k].toInt() and 0xFF else 0
        return when (op) {
            0x0E -> {
                if (length < 2) emptyList()
                else listOf(StepField(1, StepField.Kind.palette, "Colour"),
                    StepField(1, StepField.Kind.leds, "Which LEDs"))
            }
            0x0F -> {
                val count = minOf(length - 1, 5)
                if (count <= 0) emptyList()
                else (0 until count).map { StepField(1 + it, StepField.Kind.palette, ledLabel(it, count)) }
            }
            0x12, 0x29 -> {
                if (length <= 2) emptyList()
                else (2 until length).map { StepField(it, StepField.Kind.palette, "Gradient colour ${it - 1}") }
            }
            0x30, 0x31 -> listOf(StepField(0, StepField.Kind.arrange, "Movement"))
            in 0xB0..0xBF -> listOf(StepField(0, StepField.Kind.buzz, "Vibration"))
            0x48, 0x4A -> {
                val out = ArrayList<StepField>()
                if (length >= 2) out.add(StepField(1, StepField.Kind.subEffect, "Built-in effect"))
                if (length >= 3) out.add(StepField(2, StepField.Kind.value, "Argument"))
                out
            }
            in 0xD0..0xDF -> {
                // Direct writes: value k goes to parameter (first + k).
                val out = ArrayList<StepField>()
                if (length >= 3) {
                    val first = b(1)
                    for (k in 2 until length) {
                        val id = first + (k - 2)
                        out.add(StepField(k, StepField.Kind.value, BandParams.name(id), id))
                    }
                }
                out
            }
            in 0xC0..0xCF -> {
                val out = ArrayList<StepField>()
                if (length >= 2) out.add(StepField(1, StepField.Kind.value, "First pointer parameter"))
                if (length >= 3) for (k in 2 until length) out.add(StepField(k, StepField.Kind.value, "Value ${k - 1}"))
                out
            }
            in 0x58..0x5F -> {
                // Hand-over values: named after what the built-in called next does with each.
                val after = i + length
                val knobs = if (after + 1 < p.size && (p[after].toInt() and 0xFF) == 0x48)
                    BandCall.arguments(p[after + 1].toInt() and 0xFF) else emptyList()
                (1 until length).map { k ->
                    val knob = knobs.firstOrNull { it.index == k - 1 }
                    if (knob != null) StepField(k, StepField.Kind.value, knob.name, knob.params.firstOrNull())
                    else StepField(k, StepField.Kind.value, "Argument $k")
                }
            }
            in 0x50..0x57 -> {
                if (length <= 1) emptyList()
                else (1 until length).map { StepField(it, StepField.Kind.value, "Argument $it goes to parameter") }
            }
            0x02, 0x06, 0x2E, 0x2F, 0x22, 0x23, 0x0A -> {
                val out = ArrayList<StepField>()
                out.add(StepField(1, StepField.Kind.value, "Parameter number"))
                if (length >= 3) for (k in 2 until length) out.add(StepField(k, StepField.Kind.value, "Value ${k - 1}"))
                out
            }
            else -> {
                if (length <= 1) emptyList()
                else (1 until length).map { StepField(it, StepField.Kind.value, if (length == 2) "Value" else "Value $it") }
            }
        }
    }

    // On-screen colour of a 5-bit palette index: the band's raw palette through its colour
    // correction (same as iOS BandEngine.paletteColour), as "#rrggbb".
    private val RAW_PALETTE = hexBytes(
        "64c8ff4489ff1050fd2800ff0000ffb74dffd799ff6009e3af00fff361f3c336c3c10bc1ff00e8ff00c8ff" +
            "000aff8205ffa020ff8c05ffff00ff6400ff3200ff000000ffff32ffc800c87800ff006eff00e6e6ffffffff000000")

    private fun colourName(index: Int): String = when (index) {
        0x1D -> "off"
        0x1E -> "the band's own colour"
        0x1F -> "a random colour"
        else -> {
            if (index in 0..0x1C && (index + 1) * 3 <= RAW_PALETTE.size) {
                fun clamp(v: Int) = if (v > 0xF9) 0xFF else v
                val r = clamp(RAW_PALETTE[index * 3].toInt() and 0xFF)
                val g = clamp(RAW_PALETTE[index * 3 + 1].toInt() and 0xFF)
                val bl = clamp(RAW_PALETTE[index * 3 + 2].toInt() and 0xFF)
                "#%02x%02x%02x (palette %d)".format(r, g, bl, index)
            } else "palette $index"
        }
    }

    private fun ledsForField(field: Int): String = when (field) {
        1 -> "LED 1 (top-right)"
        2 -> "LED 2 (bottom-right)"
        3 -> "LED 3 (bottom-left)"
        4 -> "LED 4 (top-left)"
        6 -> "LED 1"
        else -> "all five LEDs"
    }

    private fun ms(v: Int): String = if (v % 1000 == 0) "${v / 1000} s" else "%.1f s".format(v / 1000.0)
    private fun b(x: Byte): String = "%02X".format(x.toInt() and 0xFF)
    private fun hx(v: Int): String = "%02X".format(v and 0xFF)
    private fun hex(a: ByteArray): String = a.joinToString("") { "%02X".format(it.toInt() and 0xFF) }
    private fun hexBytes(s: String): ByteArray =
        ByteArray(s.length / 2) { ((Character.digit(s[it * 2], 16) shl 4) + Character.digit(s[it * 2 + 1], 16)).toByte() }
}
