package com.magicmaker.android.core

// The Lab's model of a band packet, read the way the band firmware reads it: a chain of records,
// one of which (E9) is the light effect — two timing bytes followed by a program of steps.
// Everything here is a pure function from one packet hex to another, so every screen (standard and
// VFD) edits packets the same way and can never produce a record with a wrong length byte.
//
//  - BandComposer   locate the effect, edit a step / a field, add and remove steps, and the simple
//                   "colours + motion + buzz + timing + range" view of a packet.
//  - BandCheck      what the band will do with a packet (BandEngine: the firmware's own frames).
//
// Behaviour is documented in docs/PACKET_REFERENCE.md and docs/BAND_ENGINE.md. Mirror of iOS
// BandComposer.swift. Kotlin ByteArray bytes are signed, so every byte is masked with `and 0xFF`
// where Swift reads a UInt8 as an Int.

import kotlin.math.pow

object BandComposer {
    // MARK: - Locating the effect

    /** Where the E9 effect record sits in a packet. */
    class Located(
        val bytes: ByteArray,   // the whole packet
        val lengthIndex: Int,   // index of the E9 record's length byte
        val bodyStart: Int,     // index of body[0]
        val bodyLength: Int,    // bytes of body actually present
    ) {
        val body: ByteArray get() = bytes.copyOfRange(bodyStart, bodyStart + bodyLength)
    }

    /** One record of the chain: type byte, length byte, value. */
    data class RawRecord(
        val type: Int,
        val lengthByte: Int,
        val value: ByteArray,
    ) {
        val bytes: ByteArray get() = byteArrayOf(type.toByte(), lengthByte.toByte()) + value
    }

    /**
     * The records after the 83 01 company id, or null when this is not a band packet. A record cut
     * short by the end of the packet keeps what is there.
     */
    fun records(hex: String): List<RawRecord>? {
        val b = HexUtils.hexToBytes(HexUtils.canonicalHex(hex))
        if (b.size < 2 || (b[0].toInt() and 0xFF) != 0x83 || (b[1].toInt() and 0xFF) != 0x01) return null
        val out = ArrayList<RawRecord>()
        var i = 2
        while (i < b.size) {
            if (i + 1 >= b.size) {
                out.add(RawRecord(b[i].toInt() and 0xFF, 0, ByteArray(0)))
                break
            }
            val n = b[i + 1].toInt() and 0x1F
            val end = minOf(b.size, i + 2 + n)
            out.add(RawRecord(b[i].toInt() and 0xFF, b[i + 1].toInt() and 0xFF, b.copyOfRange(i + 2, end)))
            i = end
        }
        return out
    }

    private fun join(records: List<RawRecord>): String {
        var b = byteArrayOf(0x83.toByte(), 0x01)
        for (r in records) b += r.bytes
        return HexUtils.bytesToHex(b).uppercase()
    }

    fun locate(hex: String): Located? {
        val b = HexUtils.hexToBytes(HexUtils.canonicalHex(hex))
        if (b.size < 4 || (b[0].toInt() and 0xFF) != 0x83 || (b[1].toInt() and 0xFF) != 0x01) return null
        var i = 2
        while (i + 1 < b.size) {
            val n = b[i + 1].toInt() and 0x1F
            if ((b[i].toInt() and 0xFF) == 0xE9) {
                val start = i + 2
                return Located(b, i + 1, start, maxOf(0, minOf(n, b.size - start)))
            }
            i += 2 + n
        }
        return null
    }

    /** The effect's header and program as explained steps ([] when the packet has no effect). */
    fun steps(hex: String): List<ProgramStep> {
        val loc = locate(hex) ?: return emptyList()
        return BandProgramDecoder.explain(loc.body)
    }

    // MARK: - Byte-level edits (always keep the record length right)

    /** The longest effect body one record can carry (5-bit length). */
    const val maxBody: Int = 31

    /** The packet with body bytes [lo, hi) replaced by `new`; null when the body would not fit. */
    fun replacingBody(hex: String, lo: Int, hi: Int, new: ByteArray): String? {
        val loc = locate(hex) ?: return null
        if (lo < 0 || hi > loc.bodyLength || lo > hi) return null
        val old = loc.body
        val body = old.copyOfRange(0, lo) + new + old.copyOfRange(hi, old.size)
        if (body.size > maxBody) return null
        var out = loc.bytes.copyOfRange(0, loc.bodyStart)
        out[loc.lengthIndex] = ((loc.bytes[loc.lengthIndex].toInt() and 0xE0) or body.size).toByte()
        out += body
        out += loc.bytes.copyOfRange(loc.bodyStart + loc.bodyLength, loc.bytes.size)
        return HexUtils.bytesToHex(out).uppercase()
    }

    fun replacingStep(hex: String, step: ProgramStep, new: ByteArray): String? =
        replacingBody(hex, step.start, step.start + step.length, new)

    /** Remove one program step (the two timing bytes cannot be removed). */
    fun removingStep(hex: String, step: ProgramStep): String? {
        if (step.start < 2 || step.length == 0) return null
        return replacingBody(hex, step.start, step.start + step.length, ByteArray(0))
    }

    /** Insert `bytes` as a new step in front of body offset `at` (2 = first program step). */
    fun insertingStep(hex: String, bytes: ByteArray, at: Int): String? {
        if (at < 2) return null
        return replacingBody(hex, at, at, bytes)
    }

    /**
     * Insert a step where it belongs when the person just says "add this": before the trailing
     * vibration byte when there is one, else at the end.
     */
    fun appendingStep(hex: String, bytes: ByteArray): String? {
        val all = steps(hex)
        val loc = locate(hex) ?: return null
        if (loc.bodyLength < 2) return null
        val last = all.lastOrNull()
        if (last != null && last.start >= 2 && isBuzz(last)) {
            return insertingStep(hex, bytes, last.start)
        }
        return insertingStep(hex, bytes, loc.bodyLength)
    }

    // MARK: - Field values

    /**
     * The current value of one field of a step (as the field's own number: palette index, buzz
     * pattern, a 0...3 table index, …).
     */
    fun value(hex: String, step: ProgramStep, field: StepField): Int? {
        val loc = locate(hex) ?: return null
        val at = step.start + field.offset
        if (at < 0 || at >= loc.bodyLength) return null
        val v = loc.bytes[loc.bodyStart + at].toInt() and 0xFF
        return when (field.kind) {
            StepField.Kind.startDelay -> v and 0x3F
            StepField.Kind.hold -> v shr 6
            StepField.Kind.speed -> v shr 6
            StepField.Kind.fade -> (v shr 4) and 0x03
            StepField.Kind.repeats -> v and 0x0F
            StepField.Kind.palette -> v and 0x1F
            StepField.Kind.leds -> v shr 5
            StepField.Kind.buzz -> v and 0x0F
            StepField.Kind.arrange, StepField.Kind.subEffect, StepField.Kind.value -> v
        }
    }

    /** The packet with one field of a step set to `value` (same meaning as [value]). */
    fun setting(hex: String, step: ProgramStep, field: StepField, to: Int): String? {
        val loc = locate(hex) ?: return null
        val at = step.start + field.offset
        if (at < 0 || at >= loc.bodyLength) return null
        val old = loc.bytes[loc.bodyStart + at].toInt() and 0xFF
        var new = when (field.kind) {
            StepField.Kind.startDelay -> (old and 0xC0) or (to and 0x3F)
            StepField.Kind.hold -> (old and 0x3F) or ((to and 0x03) shl 6)
            StepField.Kind.speed -> (old and 0x3F) or ((to and 0x03) shl 6)
            StepField.Kind.fade -> (old and 0xCF) or ((to and 0x03) shl 4)
            StepField.Kind.repeats -> (old and 0xF0) or (to and 0x0F)
            StepField.Kind.palette -> (old and 0xE0) or (to and 0x1F)
            StepField.Kind.leds -> (old and 0x1F) or ((to and 0x07) shl 5)
            StepField.Kind.buzz -> 0xB0 or (to and 0x0F)
            StepField.Kind.arrange, StepField.Kind.subEffect, StepField.Kind.value -> to and 0xFF
        }
        // A timing byte of exactly 00 means "defaults" to the band; keep an explicit choice explicit.
        if (step.start == 1 && new == 0 &&
            (field.kind == StepField.Kind.speed || field.kind == StepField.Kind.fade || field.kind == StepField.Kind.repeats)
        ) {
            new = 0x01
        }
        return replacingBody(hex, at, at + 1, byteArrayOf((new and 0xFF).toByte()))
    }

    /** One choice a field offers. */
    data class Option(val value: Int, val label: String)

    /** The choices a field offers, as (value, label). Empty for a plain `.value` (any byte 00...FF). */
    fun options(field: StepField): List<Option> {
        return when (field.kind) {
            StepField.Kind.startDelay ->
                listOf(0, 5, 10, 25, 50, 63).map { Option(it, if (it == 0) "Starts at once" else "After ${seconds(it * 20)}") }
            StepField.Kind.hold ->
                listOf(Option(0, "No hold"), Option(1, "Hold 0.5 s"), Option(2, "Hold 1 s"), Option(3, "Hold 2 s"))
            StepField.Kind.speed ->
                listOf(
                    Option(0, "Fast · 50 ms a frame (1.5 s a pass)"), Option(1, "Medium · 100 ms (3 s a pass)"),
                    Option(2, "Slow · 250 ms (7.5 s a pass)"), Option(3, "Very slow · 500 ms (15 s a pass)"),
                )
            StepField.Kind.fade ->
                listOf(Option(0, "No fade"), Option(1, "0.5 s fade"), Option(2, "1 s fade"), Option(3, "2 s fade"))
            StepField.Kind.repeats ->
                (1..15).map { Option(it, if (it == 1) "Plays once" else "Plays $it times") }
            StepField.Kind.palette ->
                (0..0x1F).map { Option(it, BandBlocks.colourLabel(it)) }
            StepField.Kind.leds ->
                BandBlocks.solidTargets.map { Option(it.field, it.label) }
            StepField.Kind.buzz ->
                BandBlocks.buzzOptions.map { Option(it.first, it.second) }
            StepField.Kind.arrange ->
                listOf(Option(0x30, "Rotate · colours circle the band"), Option(0x31, "Shuffle · colours swap places"))
            StepField.Kind.subEffect ->
                BandBlocks.builtIns.map { Option(it.id, it.label) }
            StepField.Kind.value -> {
                val id = field.param
                if (id != null) BandParams.options(id) else emptyList()
            }
        }
    }

    fun seconds(ms: Int): String {
        if (ms % 1000 == 0) return "${ms / 1000} s"
        return "%.1f s".format(ms / 1000.0)
    }

    // MARK: - The simple view: colours + motion + buzz

    enum class Layout(val rawValue: String) {
        all("all"),                 // one colour on every LED            0E E0|c
        centreRing("centreRing"),   // centre + the four corners          0F 4c 4c
        five("five"),               // five separate LEDs                 0F Ac Ac Ac Ac Ac
        none("none");               // the effect brings its own colours (no colour step)

        val label: String
            get() = when (this) {
                all -> "One colour"
                centreRing -> "Centre + corners"
                five -> "Five LEDs"
                none -> "Effect's own colours"
            }

        val colourCount: Int
            get() = when (this) {
                all -> 1
                centreRing -> 2
                five -> 5
                none -> 0
            }

        /** What each colour of this layout lights. */
        fun slotLabel(k: Int): String = when (this) {
            all -> "All LEDs"
            centreRing, five -> BandProgramDecoder.ledLabel(k, colourCount)
            none -> ""
        }
    }

    fun isColourStep(s: ProgramStep): Boolean = s.title == "Solid colour" || s.title == "Per-LED colours"
    fun isBuzz(s: ProgramStep): Boolean = s.title == "Vibration" || s.title == "No buzz"

    /** The bytes of a colour step for a layout. Missing colours repeat the last one given. */
    fun colourStep(layout: Layout, colours: List<Int>): ByteArray {
        fun c(k: Int): Int = (if (k < colours.size) colours[k] else (colours.lastOrNull() ?: 0x1B)) and 0x1F
        return when (layout) {
            Layout.all -> byteArrayOf(0x0E, (0xE0 or c(0)).toByte())
            Layout.centreRing -> byteArrayOf(0x0F, (0x40 or c(0)).toByte(), (0x40 or c(1)).toByte())
            Layout.five -> byteArrayOf(0x0F) + ByteArray(5) { (0xA0 or c(it)).toByte() }
            Layout.none -> ByteArray(0)
        }
    }

    /** The leading colour step and the colours it carries. */
    data class Colours(val step: ProgramStep, val layout: Layout?, val colours: List<Int>)

    /**
     * The leading colour step of the program, if it starts with one: its layout (null when it is a
     * colour step of another shape, e.g. three colours or one single LED) and palette colours.
     */
    fun colours(hex: String): Colours? {
        val loc = locate(hex) ?: return null
        val all = steps(hex)
        if (all.size <= 2 || !isColourStep(all[2])) return null
        val s = all[2]
        val body = loc.body
        val list = ArrayList<Int>()
        for (f in s.fields) if (f.kind == StepField.Kind.palette) list.add(body[s.start + f.offset].toInt() and 0x1F)
        var layout: Layout? = null
        if (s.title == "Solid colour") {
            val field = (body[s.start + 1].toInt() and 0xFF) shr 5
            if (field == 0 || field == 5 || field == 7) layout = Layout.all
        } else if (list.size == 2) {
            layout = Layout.centreRing
        } else if (list.size == 5) {
            layout = Layout.five
        }
        return Colours(s, layout, list)
    }

    /**
     * Give the effect this colour layout: replaces the leading colour step, or adds one in front.
     * `.none` removes it.
     */
    fun settingColours(hex: String, layout: Layout, colours: List<Int>): String? {
        val new = colourStep(layout, colours)
        val cur = colours(hex)
        if (cur != null) {
            // Any-colour overrides of LEDs the new layout no longer has go with them.
            var base: String = hex
            for (slot in customColours(hex).keys) {
                if (slot >= maxOf(1, layout.colourCount) || layout == Layout.none) {
                    base = settingCustomColour(base, slot, null) ?: base
                }
            }
            val again = colours(base) ?: return null
            return replacingStep(base, again.step, new)
        }
        if (new.isEmpty()) return HexUtils.canonicalHex(hex)
        return insertingStep(hex, new, 2)
    }

    // MARK: - Any colour (RGB written straight into a colour slot)

    /** A colour slot's value as the engine stores it: red, green, blue, each 0...127. */
    data class SlotRGB(val r: Int, val g: Int, val b: Int) {
        val bytes: ByteArray
            get() = byteArrayOf(r.coerceIn(0, 127).toByte(), g.coerceIn(0, 127).toByte(), b.coerceIn(0, 127).toByte())
    }

    /**
     * The slot value that looks like display colour `rrggbb` on the band (the inverse of
     * `BandRGB.display`), or null when the text is not six hex digits.
     */
    fun slotRGB(displayHex: String): SlotRGB? {
        val digits = displayHex.uppercase().filter { it in "0123456789ABCDEF" }
        if (digits.length != 6) return null
        val v = digits.toIntOrNull(16) ?: return null
        val r = ((v shr 16) and 0xFF).toDouble() / 255.0
        val g = ((v shr 8) and 0xFF).toDouble() / 255.0
        val b = (v and 0xFF).toDouble() / 255.0
        val level = maxOf(r, maxOf(g, b))
        if (level <= 0) return SlotRGB(0, 0, 0)
        val m = 255.0 * level.pow(2.2)
        fun ch(c: Double): Int = Math.round(m * (c / level).pow(1.0 / 1.15) / 2.0).toInt().coerceIn(0, 127)
        var out = SlotRGB(ch(r), ch(g), ch(b))
        // Never round a visible colour down to dark.
        if (out.r == 0 && out.g == 0 && out.b == 0) {
            out = if (r >= g && r >= b) out.copy(r = 1) else if (g >= b) out.copy(g = 1) else out.copy(b = 1)
        }
        return out
    }

    /** What the band's LED shows for a slot value (the engine's own output for it). */
    fun led(c: SlotRGB): BandRGB {
        val key = ((c.r and 0x7F) shl 14) or ((c.g and 0x7F) shl 7) or (c.b and 0x7F)
        synchronized(ledCache) { ledCache[key]?.let { return it } }
        val body = byteArrayOf(0x00, 0x25, 0xD2.toByte(), 0x55) + c.bytes
        val out = BandEngine.render(body)?.main?.firstOrNull()?.leds?.firstOrNull() ?: BandRGB.off
        synchronized(ledCache) {
            if (ledCache.size > 4096) ledCache.clear()
            ledCache[key] = out
        }
        return out
    }
    private val ledCache = HashMap<Int, BandRGB>()

    /** The display colour of a slot value as "RRGGBB". */
    fun displayHex(c: SlotRGB): String {
        val d = led(c).display()
        fun h(v: Double): String = "%02X".format(Math.round(v * 255.0).toInt().coerceIn(0, 255))
        return h(d.first) + h(d.second) + h(d.third)
    }

    /** The colour slot that colour `k` of the leading colour step fills. */
    fun slotOfColour(hex: String, k: Int): Int? {
        val cur = colours(hex) ?: return null
        val loc = locate(hex) ?: return null
        if (k < 0 || k >= cur.colours.size) return null
        if (cur.step.title == "Solid colour") {
            val f = (loc.body[cur.step.start + 1].toInt() and 0xFF) shr 5
            return if (f == 7) 0 else f % 5
        }
        return k
    }

    private class CustomBlock(val lo: Int, val hi: Int, val values: Map<Int, SlotRGB>)

    /** The any-colour block: the direct slot writes that sit right after the colour step. */
    private fun customBlock(hex: String): CustomBlock? {
        val loc = locate(hex) ?: return null
        val all = steps(hex)
        if (all.size <= 2 || !isColourStep(all[2])) return null
        val body = loc.body
        val from = all[2].start + all[2].length
        var to = from
        val values = LinkedHashMap<Int, SlotRGB>()
        for (s in all.drop(3)) {
            if (s.start != to || s.length < 5) break
            val op = body[s.start].toInt() and 0xFF
            val first = body[s.start + 1].toInt() and 0xFF
            val n = s.length - 2
            if ((op and 0xF0) != 0xD0 || (op and 0x0F) + 1 != n || n % 3 != 0) break
            if (first < 0x55 || first + n > 0x64 || (first - 0x55) % 3 != 0) break
            for (t in 0 until n / 3) {
                val at = s.start + 2 + 3 * t
                values[(first - 0x55) / 3 + t] = SlotRGB(body[at].toInt() and 0xFF, body[at + 1].toInt() and 0xFF, body[at + 2].toInt() and 0xFF)
            }
            to = s.start + s.length
        }
        return CustomBlock(from, to, values)
    }

    /** Slots given any-colour values: slot (0...4) to its RGB. */
    fun customColours(hex: String): Map<Int, SlotRGB> = customBlock(hex)?.values ?: emptyMap()

    /**
     * The packet with colour slot `slot` set to any RGB (null: back to its palette colour). The
     * program must start with a colour step; the RGB is written right after it. null when it does
     * not fit.
     */
    fun settingCustomColour(hex: String, slot: Int, colour: SlotRGB?): String? {
        if (slot < 0 || slot >= 5) return null
        val block = customBlock(hex) ?: return null
        val values = HashMap(block.values)
        if (colour == null) values.remove(slot) else values[slot] = colour
        var bytes = ByteArray(0)
        var k = 0
        while (k < 5) {
            if (values[k] == null) { k += 1; continue }
            var run = ByteArray(0)
            val first = k
            while (k < 5) {
                val v = values[k] ?: break
                run += v.bytes
                k += 1
            }
            bytes += byteArrayOf((0xD0 or (run.size - 1)).toByte(), (0x55 + 3 * first).toByte()) + run
        }
        return replacingBody(hex, block.lo, block.hi, bytes)
    }

    /** The five colour slots as the program leaves them (each one colour: red, green, blue). */
    fun slots(hex: String): List<SlotRGB> {
        val loc = locate(hex) ?: return emptyList()
        val p = BandEngine.parameters(loc.body) ?: return emptyList()
        if (p.size <= 0x63) return emptyList()
        return (0 until 5).map { SlotRGB(p[0x55 + 3 * it] and 0x7F, p[0x56 + 3 * it] and 0x7F, p[0x57 + 3 * it] and 0x7F) }
    }

    /** The slot value palette colour `index` stands for. */
    fun paletteSlot(index: Int): SlotRGB? {
        val p = BandEngine.parameters(byteArrayOf(0x00, 0x25, 0x0E, (0xE0 or (index and 0x1F)).toByte())) ?: return null
        if (p.size <= 0x57) return null
        return SlotRGB(p[0x55] and 0x7F, p[0x56] and 0x7F, p[0x57] and 0x7F)
    }

    /**
     * Give colour slot `slot` this colour, whatever the program looks like: as an any-colour value
     * behind a leading colour step that fills the slot, otherwise as one write at the end of the
     * program (an earlier such write of the same slot is replaced). null when it does not fit.
     */
    fun settingSlot(hex: String, slot: Int, colour: SlotRGB): String? {
        if (slot < 0 || slot >= 5) return null
        fun took(out: String?): Boolean {
            if (out == null) return false
            val now = slots(out)
            return now.size == 5 && now[slot] == colour
        }
        val cur = colours(hex)
        if (cur != null) {
            for (k in cur.colours.indices) {
                if (slotOfColour(hex, k) != slot) continue
                val out = settingCustomColour(hex, slot, colour)
                if (took(out)) return out
            }
        }
        val step = byteArrayOf(0xD2.toByte(), (0x55 + 3 * slot).toByte()) + colour.bytes
        val loc = locate(hex)
        if (loc != null) {
            for (s in steps(hex).reversed()) {
                if (s.start < 2 || s.length != 5) continue
                if (loc.body[s.start] == 0xD2.toByte() && loc.body[s.start + 1] == step[1]) {
                    val out = replacingStep(hex, s, step)
                    if (took(out)) return out
                }
            }
        }
        return appendingStep(hex, step)
    }

    /** What moves the colours: the steps between the colour step and the trailing buzz. */
    sealed class Motion {
        object still : Motion()
        object rotate : Motion()
        object shuffle : Motion()
        data class builtIn(val id: Int) : Motion()
        class custom(val raw: ByteArray) : Motion() {
            override fun equals(other: Any?): Boolean = other is custom && raw.contentEquals(other.raw)
            override fun hashCode(): Int = raw.contentHashCode()
        }

        val bytes: ByteArray
            get() = when (this) {
                is still -> ByteArray(0)
                is rotate -> byteArrayOf(0x30)
                is shuffle -> byteArrayOf(0x31)
                is builtIn -> byteArrayOf(0x48, (id and 0xFF).toByte())
                is custom -> raw
            }
    }

    private fun motionRange(hex: String): Pair<Int, Int>? {
        val loc = locate(hex) ?: return null
        if (loc.bodyLength < 2) return null
        val all = steps(hex)
        var from = 2
        if (all.size > 2 && isColourStep(all[2])) from = customBlock(hex)?.hi ?: (all[2].start + all[2].length)
        var to = loc.bodyLength
        val last = all.lastOrNull()
        if (last != null && last.start >= from && isBuzz(last)) to = last.start
        return Pair(from, maxOf(from, to))
    }

    fun motion(hex: String): Motion {
        val loc = locate(hex) ?: return Motion.still
        val r = motionRange(hex) ?: return Motion.still
        val b = loc.body.copyOfRange(r.first, r.second)
        if (b.isEmpty()) return Motion.still
        if (b.size == 1 && (b[0].toInt() and 0xFF) == 0x30) return Motion.rotate
        if (b.size == 1 && (b[0].toInt() and 0xFF) == 0x31) return Motion.shuffle
        if (b.size == 2 && (b[0].toInt() and 0xFF) == 0x48) return Motion.builtIn(b[1].toInt() and 0xFF)
        return Motion.custom(b)
    }

    fun settingMotion(hex: String, motion: Motion): String? {
        val r = motionRange(hex) ?: return null
        return replacingBody(hex, r.first, r.second, motion.bytes)
    }

    /** The trailing vibration pattern (0 = none, also when the program has no vibration byte). */
    fun buzz(hex: String): Int {
        val loc = locate(hex) ?: return 0
        val last = steps(hex).lastOrNull() ?: return 0
        if (last.start < 2 || !isBuzz(last) || last.length != 1) return 0
        return loc.body[last.start].toInt() and 0x0F
    }

    fun settingBuzz(hex: String, pattern: Int): String? {
        val loc = locate(hex) ?: return null
        if (loc.bodyLength < 2) return null
        val byte = byteArrayOf((0xB0 or (pattern and 0x0F)).toByte())
        val last = steps(hex).lastOrNull()
        if (last != null && last.start >= 2 && isBuzz(last) && last.length == 1) {
            return replacingStep(hex, last, byte)
        }
        return insertingStep(hex, byte, loc.bodyLength)
    }

    // MARK: - Your gradients (opcode 29) and what a gradient selector shows

    /**
     * The last top-level `29` step that sets your gradient `which` (0 = A, 1 = B) with a usable
     * count, and that count.
     */
    private fun gradientStep(hex: String, which: Int): Pair<ProgramStep, Int>? {
        val loc = locate(hex) ?: return null
        val body = loc.body
        for (s in steps(hex).asReversed()) {
            if (s.start < 2 || s.length < 3) continue
            if ((body[s.start].toInt() and 0xFF) != 0x29) continue
            val ctl = body[s.start + 1].toInt() and 0xFF
            val n = ctl and 0x0F
            if ((ctl and 0x10 != 0) == (which == 1) && n in 1..5 && s.length == n + 2) return Pair(s, n)
        }
        return null
    }

    /**
     * Your gradient `which` (0 = A, 1 = B) as the program leaves it: its palette entries, as many
     * as it has colours (five when the program never sets it; an entry of 1D is "off"). Empty when
     * the band ignores the packet.
     */
    fun gradient(hex: String, which: Int): List<Int> {
        if (which != 0 && which != 1) return emptyList()
        val loc = locate(hex) ?: return emptyList()
        val p = BandEngine.parameters(loc.body) ?: return emptyList()
        val first = if (which == 0) 0x1A else 0x1F
        if (p.size < first + 5) return emptyList()
        val count = gradientStep(hex, which)?.second ?: 5
        return (0 until count).map { p[first + it] }
    }

    /**
     * The packet with your gradient `which` set to these palette entries (one to five, each
     * 00...1D): the `29` step that sets it is rewritten, or one is added after the colours. null
     * when it does not fit or the engine would not read it back.
     */
    fun settingGradient(hex: String, which: Int, colours: List<Int>): String? {
        if (which != 0 && which != 1) return null
        if (colours.isEmpty() || colours.size > 5 || !colours.all { it in 0..0x1D }) return null
        val step = byteArrayOf(0x29, ((which shl 4) or colours.size).toByte()) + colours.map { it.toByte() }.toByteArray()
        val candidates = ArrayList<String?>()
        val old = gradientStep(hex, which)
        if (old != null) {
            candidates.add(replacingStep(hex, old.first, step))
        } else {
            motionRange(hex)?.let { candidates.add(insertingStep(hex, step, it.first)) }
            candidates.add(appendingStep(hex, step))
        }
        for (made in candidates) {
            if (made != null && gradient(made, which) == colours) return made
        }
        return null
    }

    /**
     * The RGB gradient (selector 7F) as the program leaves it: one to three colours, each
     * [red, green, blue] 0...255. It shares its bytes with your gradient B.
     */
    fun rgbGradient(hex: String): List<List<Int>> {
        val loc = locate(hex) ?: return emptyList()
        val p = BandEngine.parameters(loc.body) ?: return emptyList()
        if (p.size < 0x1F + 9) return emptyList()
        val body = loc.body
        var count = 3
        for (s in steps(hex).asReversed()) {
            if (s.start < 2 || s.length < 3) continue
            val op = body[s.start].toInt() and 0xFF
            val n = body[s.start + 1].toInt() and 0x0F
            if (op == 0x28 && n in 3..9) { count = n / 3; break }
            if (op == 0x12 && n in 1..3) { count = n; break }
        }
        val out = ArrayList<List<Int>>()
        for (k in 0 until count) {
            val at = 0x1F + 3 * k
            out.add(listOf(p[at], p[at + 1], p[at + 2]))
        }
        return out
    }

    /**
     * The palette entries a gradient selector value stands for in this packet: a built-in
     * gradient (80 | k), the whole palette (below 80), your gradient A (FF) or B (FE). null for the
     * RGB gradient (7F), which is not made of palette entries — see `rgbGradient`.
     */
    fun gradientColours(hex: String, selector: Int): List<Int>? = when (selector and 0xFF) {
        0x7F -> null
        0xFF -> gradient(hex, 0)
        0xFE -> gradient(hex, 1)
        else ->
            if (selector and 0x80 != 0) {
                val k = selector and 0x7F
                BandEngine.builtInGradient(if (k < BandEngine.builtInGradientCount) k else 0) ?: emptyList()
            } else (0 until 30).toList()
    }

    // MARK: - Timing

    data class Timing(
        val startDelay: Int,   // 0...63, x 20 ms
        val hold: Int,         // 0...3
        val speed: Int,        // 0...3
        val fade: Int,         // 0...3
        val repeats: Int,      // 1...15
    ) {
        val frameMs: Int get() = stepMs[speed and 3]
        val passMs: Int get() = frameMs * 30
        val fadeMs: Int get() = holdMs[fade and 3]
        val totalMs: Int get() = startDelay * 20 + passMs * maxOf(1, repeats) + fadeMs

        val bytes: ByteArray
            get() {
                val b0 = ((hold and 3) shl 6) or (startDelay and 0x3F)
                var b1 = ((speed and 3) shl 6) or ((fade and 3) shl 4) or (maxOf(1, minOf(15, repeats)))
                if (b1 == 0) b1 = 1
                return byteArrayOf(b0.toByte(), b1.toByte())
            }

        /** "plays 21 s" in words. */
        val summary: String
            get() = "${seconds(passMs * maxOf(1, repeats))} of light" +
                (if (fadeMs > 0) " + ${seconds(fadeMs)} fade" else "") +
                (if (startDelay > 0) ", starting after ${seconds(startDelay * 20)}" else "")

        companion object {
            val stepMs: List<Int> = listOf(50, 100, 250, 500)
            val holdMs: List<Int> = listOf(0, 500, 1000, 2000)
        }
    }

    fun timing(hex: String): Timing? {
        val loc = locate(hex) ?: return null
        if (loc.bodyLength < 2) return null
        val b0 = loc.body[0].toInt() and 0xFF
        val b1 = loc.body[1].toInt() and 0xFF
        if (b1 == 0) {   // the band's defaults: 100 ms frames, once, no fade
            return Timing(startDelay = b0 and 0x3F, hold = b0 shr 6, speed = 1, fade = 0, repeats = 1)
        }
        return Timing(
            startDelay = b0 and 0x3F, hold = b0 shr 6, speed = b1 shr 6,
            fade = (b1 shr 4) and 3, repeats = maxOf(1, b1 and 0x0F),
        )
    }

    fun settingTiming(hex: String, t: Timing): String? {
        val loc = locate(hex) ?: return null
        if (loc.bodyLength < 2) return null
        return replacingBody(hex, 0, 2, t.bytes)
    }

    // MARK: - Range (the CC record) and channel

    enum class Reach(val rawValue: String) {
        everyone("everyone"),   // CC 04 00 01 00 80: every band in Bluetooth range
        close("close"),         // CC 03 00 01 00: only a band held right at the transmitter
        plain("plain");         // no CC record: the band's own default range

        val label: String
            get() = when (this) {
                everyone -> "Every band in range"
                close -> "Only a band held close"
                plain -> "No wake record"
            }

        val bytes: ByteArray
            get() = when (this) {
                everyone -> byteArrayOf(0xCC.toByte(), 0x04, 0x00, 0x01, 0x00, 0x80.toByte())
                close -> byteArrayOf(0xCC.toByte(), 0x03, 0x00, 0x01, 0x00)
                plain -> ByteArray(0)
            }
    }

    fun reach(hex: String): Reach {
        val recs = records(hex) ?: return Reach.plain
        for (r in recs) {
            if (r.type == 0xE9) break
            if (r.type == 0xCC) {
                return if ((rangeDbm(hex) ?: -90) <= -90) Reach.everyone else Reach.close
            }
        }
        return Reach.plain
    }

    fun settingReach(hex: String, reach: Reach): String? {
        val recs = records(hex) ?: return null
        val effectAt = recs.indexOfFirst { it.type == 0xE9 }.let { if (it < 0) recs.size else it }
        val kept = ArrayList<RawRecord>()
        recs.forEachIndexed { i, r -> if (!(r.type == 0xCC && i < effectAt)) kept.add(r) }
        val b = reach.bytes
        if (b.isNotEmpty()) {
            kept.add(0, RawRecord(b[0].toInt() and 0xFF, b[1].toInt() and 0xFF, b.copyOfRange(2, b.size)))
        }
        return join(kept)
    }

    // MARK: - The wake record in full (checked on the band firmware)

    /**
     * The fields of the CC wake record in front of the effect. The record lights nothing: it sets
     * how strong the signal must be for the effects that follow, and how long the band stays
     * engaged afterwards.
     */
    enum class WakeField(val rawValue: String) {
        hold("hold"),               // value 0 low 3 bits (bit 3 forces 30 min)
        duration("duration"),       // value 0 high nibble
        repeatGap("repeatGap"),     // value 1 high nibble
        wakeChannel("wakeChannel"); // value 1 low nibble

        val label: String
            get() = when (this) {
                hold -> "Stays engaged"
                duration -> "Wake length"
                repeatGap -> "Repeat gap"
                wakeChannel -> "Wake channel"
            }

        val options: List<Option>
            get() = when (this) {
                hold -> listOf(Option(1, "30 s"), Option(2, "1 min"), Option(3, "5 min"), Option(4, "10 min"),
                    Option(5, "15 min"), Option(6, "20 min"), Option(0, "30 min"))
                duration -> listOf(Option(1, "80 ms"), Option(2, "160 ms"), Option(5, "320 ms"), Option(6, "800 ms"),
                    Option(0, "1.6 s"), Option(4, "8 s"))
                repeatGap -> listOf(Option(0, "None"), Option(1, "5 min"), Option(2, "10 min"), Option(3, "15 min"),
                    Option(4, "30 min"))
                wakeChannel -> listOf(Option(0, "0"), Option(1, "1"), Option(2, "2"))
            }
    }

    /** One RANGE choice: the signal strength a band needs, and its name. */
    data class RangeOption(val dbm: Int, val label: String)

    /** Signal strengths offered for RANGE, strongest requirement last. −90 accepts every band. */
    val rangeOptions: List<RangeOption> = listOf(
        RangeOption(-90, "Every band in range"), RangeOption(-80, "Most of a room (−80 dBm)"),
        RangeOption(-70, "A few metres (−70 dBm)"), RangeOption(-60, "About a metre (−60 dBm)"),
        RangeOption(-50, "Arm's length (−50 dBm)"), RangeOption(-40, "A hand away (−40 dBm)"),
        RangeOption(-30, "Almost touching (−30 dBm)"), RangeOption(-20, "Touching (−20 dBm)"),
    )

    private fun wakeIndex(recs: List<RawRecord>): Int? {
        for ((i, r) in recs.withIndex()) {
            if (r.type == 0xE9) return null
            if (r.type == 0xCC) return i
        }
        return null
    }

    /**
     * The weakest signal (dBm) at which a band still plays the effect, or null when the packet has
     * no wake record (the band then uses its own setting, normally −90: every band). A 3-byte
     * wake record has no strength byte, so the band reads the next record's type byte instead
     * (E1 → −31, E9 → −23): that is why scanned park packets only work up close.
     */
    fun rangeDbm(hex: String): Int? {
        val recs = records(hex) ?: return null
        val i = wakeIndex(recs) ?: return null
        val r = recs[i]
        var byte = 0
        if (r.value.size >= 4) {
            byte = r.value[3].toInt() and 0xFF
        } else if (i + 1 < recs.size) {
            byte = recs[i + 1].type and 0xFF
        }
        val signed = if (byte >= 0x80) byte - 256 else byte
        return if (signed in -89..-11) signed else -90
    }

    /**
     * Set the signal strength the effect needs (−90 … −11 dBm), adding a wake record when there
     * is none; null removes the wake record. The record's other fields are kept.
     */
    fun settingRange(hex: String, dbm: Int?): String? {
        val recs = (records(hex) ?: return null).toMutableList()
        val level = dbm ?: return settingReach(hex, Reach.plain)
        val byte: Byte = if (level <= -90 || level > -11) 0x80.toByte() else level.toByte()
        val i = wakeIndex(recs)
        if (i != null) {
            val v = ArrayList<Byte>(recs[i].value.take(3))
            while (v.size < 3) v.add(if (v.size == 1) 0x01 else 0x00)
            v.add(byte)
            recs[i] = RawRecord(0xCC, 0x04, v.toByteArray())
        } else {
            recs.add(0, RawRecord(0xCC, 0x04, byteArrayOf(0x00, 0x01, 0x00, byte)))
        }
        return join(recs)
    }

    fun wakeValue(hex: String, field: WakeField): Int? {
        val recs = records(hex) ?: return null
        val i = wakeIndex(recs) ?: return null
        if (recs[i].value.size < 2) return null
        val v0 = recs[i].value[0].toInt() and 0xFF
        val v1 = recs[i].value[1].toInt() and 0xFF
        return when (field) {
            WakeField.hold -> if (v0 and 0x08 != 0) 0 else v0 and 0x07
            WakeField.duration -> v0 shr 4
            WakeField.repeatGap -> v1 shr 4
            WakeField.wakeChannel -> v1 and 0x0F
        }
    }

    fun settingWake(hex: String, field: WakeField, value: Int): String? {
        val recs = (records(hex) ?: return null).toMutableList()
        val i = wakeIndex(recs) ?: return null
        if (recs[i].value.size < 2) return null
        val v = recs[i].value.copyOf()
        val v0 = v[0].toInt() and 0xFF
        val v1 = v[1].toInt() and 0xFF
        when (field) {
            WakeField.hold -> v[0] = ((v0 and 0xF0) or (value and 0x07)).toByte()
            WakeField.duration -> v[0] = ((v0 and 0x0F) or ((value and 0x0F) shl 4)).toByte()
            WakeField.repeatGap -> v[1] = ((v1 and 0x0F) or ((value and 0x0F) shl 4)).toByte()
            WakeField.wakeChannel -> v[1] = ((v1 and 0xF0) or (value and 0x0F)).toByte()
        }
        recs[i] = RawRecord(0xCC, recs[i].lengthByte, v)
        return join(recs)
    }

    /**
     * The repeat guard in front of the effect: 0 none, 1...3 = E1/E2/E3, 4 = E0. Bands that just
     * took a packet with a marker ignore every packet with the SAME marker for 5 s; a different
     * marker (or none) plays at once.
     * (Older name: the channel marker.)
     */
    fun channel(hex: String): Int {
        val recs = records(hex) ?: return 0
        for (r in recs) {
            if (r.type == 0xE9) break
            if (r.type in 0xE1..0xE3 && r.value.isEmpty()) return r.type - 0xE0
            if (r.type == 0xE0 && r.value.isEmpty()) return 4
        }
        return 0
    }

    fun settingChannel(hex: String, channel: Int): String? {
        val recs = records(hex) ?: return null
        val effectAt = recs.indexOfFirst { it.type == 0xE9 }.let { if (it < 0) recs.size else it }
        val kept = ArrayList<RawRecord>()
        recs.forEachIndexed { i, r -> if (!(r.type in 0xE0..0xE3 && r.value.isEmpty() && i < effectAt)) kept.add(r) }
        if (channel in 1..4) {
            val at = kept.indexOfFirst { it.type == 0xE9 }.let { if (it < 0) kept.size else it }
            kept.add(at, RawRecord(0xE0 + (channel and 3), 0, ByteArray(0)))
        }
        return join(kept)
    }

    // MARK: - Building from nothing

    /**
     * A complete packet from the simple choices. Always a packet the band plays (checked for every
     * layout x motion on the band firmware; see BandBlocks).
     */
    fun compose(
        layout: Layout,
        colours: List<Int>,
        motion: Motion,
        buzz: Int,
        timing: Timing,
        reach: Reach,
        channel: Int,
    ): String {
        var body = timing.bytes
        body += colourStep(layout, colours)
        body += motion.bytes
        body += byteArrayOf((0xB0 or (buzz and 0x0F)).toByte())
        var b = byteArrayOf(0x83.toByte(), 0x01)
        b += reach.bytes
        if (channel in 1..3) b += byteArrayOf((0xE0 + channel).toByte(), 0x00)
        b += byteArrayOf(0xE9.toByte(), minOf(body.size, maxBody).toByte())
        b += body.copyOfRange(0, minOf(body.size, maxBody))
        return HexUtils.bytesToHex(b).uppercase()
    }
}

// MARK: - What the band will do

/**
 * The verdict on a packet, from the same engine that draws the preview (the band firmware's own
 * frames): will the band play it, and what will be seen.
 */
data class BandCheck(
    val level: Level,
    /** One short line: "Band plays this · 21 s · moves" / "Band ignores this: …". */
    val headline: String,
    /** Extra facts and cautions, each one line. */
    val notes: List<String>,
    val plays: Boolean,
    val lit: Boolean,
    val moves: Boolean,
    val buzzes: Boolean,
    val durationMs: Int,
) {
    enum class Level(val rawValue: String) { ok("ok"), warn("warn"), bad("bad") }

    companion object {
        fun check(hexRaw: String, wakeAll: Boolean = true): BandCheck {
            val hex = HexUtils.canonicalHex(hexRaw)
            fun bad(line: String, notes: List<String> = emptyList()): BandCheck =
                BandCheck(Level.bad, line, notes, plays = false, lit = false, moves = false, buzzes = false, durationMs = 0)

            if (hex.isEmpty()) return bad("Nothing to send yet")
            val recs = BandComposer.records(hex)
                ?: return bad("Not a band packet", listOf("A band only reads packets that start 83 01."))
            val notes = ArrayList<String>()
            HexUtils.legacyAdvertiseRejectReason(hex)?.let { reject ->
                return bad("Too long to transmit", listOf(reject, "Remove a step or the wake record."))
            }
            // A record whose length runs past the end of the packet.
            for (r in recs) {
                if ((r.lengthByte and 0x1F) != r.value.size) {
                    return bad(
                        "Band ignores this: a record is cut short",
                        listOf("Record %02X says %d bytes but only %d follow.".format(r.type, r.lengthByte and 0x1F, r.value.size)),
                    )
                }
            }
            val loc = BandComposer.locate(hex)
                ?: return BandCheck(
                    Level.warn, "No light effect in this packet",
                    listOf("It carries no E9 record, so the LEDs do not change."),
                    plays = false, lit = false, moves = false, buzzes = false, durationMs = 0,
                )
            val body = loc.body
            if (body.size < 3) return bad("Band ignores this: the effect has no program", listOf("Add a colour step."))
            if (body.size - 2 > 28) {
                return bad(
                    "Band ignores this: the program is too long",
                    listOf("${body.size - 2} program bytes; the band takes 28 at most."),
                )
            }
            val tl = BandFrameGenerator.timeline(body)
                ?: return bad(
                    "Band ignores this: it cannot read the program",
                    listOf("A step is malformed — check the last step you changed."),
                )
            val lit = (tl.main + tl.fade).any { f -> f.leds.any { !it.isOff } }
            val steps = BandProgramDecoder.explain(body)
            val buzzes = steps.any { it.title == "Vibration" }
            val reach = BandComposer.reach(hex)
            val dbm = BandComposer.rangeDbm(hex)
            if (reach == BandComposer.Reach.close && dbm != null) {
                val short = recs.any { it.type == 0xCC && it.value.size < 4 }
                if (short) {
                    notes.add(
                        if (wakeAll) "Close-range wake record ($dbm dBm): WAKE ALL BANDS (Settings) widens it when sending."
                        else "Close-range wake record: only a band within $dbm dBm (a few cm) reacts.",
                    )
                } else {
                    notes.add("Only bands that hear this at $dbm dBm or stronger react.")
                }
            }
            if (BandComposer.channel(hex) == 0) {
                notes.add("No repeat guard: the effect may restart on every repeat of the broadcast. Add one in WHO GETS IT.")
            }
            if (steps.any { it.title == "Band match" }) {
                notes.add("Has a band-match step: only specific bands continue past it.")
            }
            val seconds = BandComposer.seconds(tl.totalMs)
            if (!lit) {
                if (buzzes) {
                    return BandCheck(
                        Level.warn, "Band buzzes, LEDs stay dark", notes,
                        plays = true, lit = false, moves = false, buzzes = true, durationMs = tl.totalMs,
                    )
                }
                return BandCheck(
                    Level.bad, "Band plays it, but every LED stays dark",
                    notes + listOf("Add a colour step, or pick a different built-in effect."),
                    plays = true, lit = false, moves = false, buzzes = false, durationMs = tl.totalMs,
                )
            }
            var line = "Band plays this · " + seconds + (if (tl.animates) " · moves" else " · steady")
            if (buzzes) line += " · buzz"
            return BandCheck(
                if (notes.isEmpty()) Level.ok else Level.warn, line, notes,
                plays = true, lit = true, moves = tl.animates, buzzes = buzzes, durationMs = tl.totalMs,
            )
        }
    }
}

// MARK: - Scenes: a sequence of looks, each held for a while, looping

/**
 * A program can WAIT and carry on, and wait-and-start-over. That makes a sequence: look 1 for a
 * few steps, look 2 for a few steps, … and round again. Confirmed on the band's firmware; the
 * looped part has to fit the band's 19-byte continuation, which `setting` enforces.
 */
object BandScenes {
    class Scene(
        /** The scene's colour step (0E… / 0F…) and any any-colour writes after it. */
        val colour: ByteArray,
        /** How long it shows, in engine ticks of 0.1 s (the speed setting does not change this). */
        val hold: Int,
    ) {
        fun copy(colour: ByteArray = this.colour, hold: Int = this.hold): Scene = Scene(colour, hold)
        override fun equals(other: Any?): Boolean = other is Scene && colour.contentEquals(other.colour) && hold == other.hold
        override fun hashCode(): Int = colour.contentHashCode() * 31 + hold
        override fun toString(): String =
            "Scene(colour=" + colour.joinToString("") { "%02X".format(it.toInt() and 0xFF) } + ", hold=" + hold + ")"
    }

    /** The most program bytes a sequence can have: the band resumes from a 19-byte copy. */
    const val maxBytes: Int = 19

    val holdOptions: List<Int> = listOf(1, 2, 3, 4, 5, 6, 8, 10, 12, 14, 16, 20, 30, 40, 60, 100)

    /** A hold in words: "0.5 s". */
    fun holdText(hold: Int): String =
        if (hold % 10 == 0) "${hold / 10} s" else "%.1f s".format(hold / 10.0)

    /** The hold the band will really use: the last scene (and any hold over 15) counts in twos. */
    fun roundedHold(hold: Int, last: Boolean): Int {
        val h = maxOf(1, minOf(254, hold))
        if (last || h > 15) return maxOf(2, (h + 1) / 2 * 2)
        return h
    }

    /** The holds on offer for a scene, as the band will use them (no doubles). */
    fun holdChoices(last: Boolean): List<Int> {
        val out = ArrayList<Int>()
        for (h in holdOptions) {
            val real = roundedHold(h, last)
            if (!out.contains(real)) out.add(real)
        }
        return out
    }

    private fun waitBytes(hold: Int, last: Boolean): ByteArray {
        val h = roundedHold(hold, last)
        if (last) return byteArrayOf(0x45, (h / 2).toByte())
        if (h <= 15) return byteArrayOf((0xF0 or h).toByte())
        return byteArrayOf(0x44, (h / 2).toByte())
    }

    fun bytes(scenes: List<Scene>): ByteArray {
        var out = ByteArray(0)
        scenes.forEachIndexed { n, s -> out += s.colour + waitBytes(s.hold, n == scenes.size - 1) }
        return out
    }

    /** Where the sequence sits in the body: after the header, before a trailing buzz. */
    private fun range(hex: String): Pair<Int, Int>? {
        val loc = BandComposer.locate(hex) ?: return null
        if (loc.bodyLength < 2) return null
        var to = loc.bodyLength
        val last = BandComposer.steps(hex).lastOrNull()
        if (last != null && last.start >= 2 && BandComposer.isBuzz(last)) to = last.start
        return 2 to maxOf(2, to)
    }

    /** The scenes of the packet, or null when its program is not a plain looping sequence. */
    fun scenes(hex: String): List<Scene>? {
        val loc = BandComposer.locate(hex) ?: return null
        val r = range(hex) ?: return null
        val body = loc.body
        val out = ArrayList<Scene>()
        var colourFrom: Int? = null
        var done = false
        for (s in BandComposer.steps(hex)) {
            if (s.start < r.first || s.start >= r.second) continue
            if (done) return null
            val op = body[s.start].toInt() and 0xFF
            if (BandComposer.isColourStep(s)) {
                if (colourFrom != null) return null
                colourFrom = s.start
            } else if (s.title == "Any colour") {
                if (colourFrom == null) return null
            } else if ((op and 0xF0) == 0xF0 || op == 0x44 || op == 0x45) {
                val from = colourFrom ?: return null
                var hold = op and 0x0F
                if (op == 0x44 || op == 0x45) {
                    if (s.length < 2) return null
                    val n = body[s.start + 1].toInt() and 0xFF
                    if (n and 0x80 != 0) return null
                    hold = n * 2
                }
                if (hold < 1) return null
                out.add(Scene(body.copyOfRange(from, s.start), hold))
                colourFrom = null
                if (op == 0x45) done = true
            } else {
                return null
            }
        }
        return if (done && out.isNotEmpty()) out else null
    }

    /**
     * The packet with its program replaced by this sequence (a trailing buzz stays). null when
     * there are no scenes or they do not fit.
     */
    fun setting(hex: String, scenes: List<Scene>): String? {
        if (scenes.isEmpty()) return null
        val r = range(hex) ?: return null
        val b = bytes(scenes)
        if (b.size > maxBytes) return null
        return BandComposer.replacingBody(hex, r.first, r.second, b)
    }

    /** A second look to start from: the same layout with its colours moved on. */
    fun variation(of: ByteArray): ByteArray {
        val out = of.copyOf()
        if (out.size < 2) return byteArrayOf(0x0E, 0xE4.toByte())
        fun u(k: Int): Int = out[k].toInt() and 0xFF
        if (u(0) == 0x0E) {
            out[1] = ((u(1) and 0xE0) or (((u(1) and 0x1F) + 9) % 0x1C)).toByte()
            return out.copyOfRange(0, 2)
        }
        if (u(0) == 0x0F) {
            val n = minOf(u(1) shr 5, out.size - 1)
            if (n >= 2) {
                // Turn the colours one place round the LEDs.
                val cols = (1..n).map { u(it) and 0x1F }
                for (k in 0 until n) out[1 + k] = ((u(1 + k) and 0xE0) or cols[(k + n - 1) % n]).toByte()
            } else if (n == 1) {
                out[1] = ((u(1) and 0xE0) or (((u(1) and 0x1F) + 9) % 0x1C)).toByte()
            }
            return out.copyOfRange(0, minOf(out.size, 1 + maxOf(1, n)))
        }
        return byteArrayOf(0x0E, 0xE4.toByte())
    }

    /** Turn the packet into a two-scene sequence built from its colours (its motion is replaced). */
    fun starting(hex: String): String? {
        val loc = BandComposer.locate(hex) ?: return null
        var first = byteArrayOf(0x0E, 0xFB.toByte())
        val cur = BandComposer.colours(hex)
        if (cur != null) first = loc.body.copyOfRange(cur.step.start, cur.step.start + cur.step.length)
        return setting(hex, listOf(Scene(first, 5), Scene(variation(first), 6)))
    }

    /** The step of scene `index`'s colour (for editing its colours through the step's fields). */
    fun colourStep(hex: String, index: Int): ProgramStep? {
        var n = 0
        for (s in BandComposer.steps(hex)) {
            if (s.start < 2 || !BandComposer.isColourStep(s)) continue
            if (n == index) return s
            n += 1
        }
        return null
    }
}

// MARK: - Stored effects: a program kept on the band for later packets to call

/**
 * Opcode 14 stores 17 program bytes on the band under an id; any later packet runs them with
 * `48 <id>` like a built-in. So an effect can be longer than one packet: store the first part,
 * then send a packet that calls it and adds more. Confirmed on the band's firmware.
 *
 * Mirror of iOS BandStored. Core has no store of its own on Android, so this stays pure: what the
 * app believes the band holds lives in BandEngine, and MagicStore keeps it across launches with
 * [load] (at start) and [snapshot] (after every [remember]) under [defaultsKey].
 */
object BandStored {
    /** All of the app's stored effects share one key (a different key wipes the band's others). */
    const val key: Int = 0x01
    /** The ids on offer: STORED 1…4. */
    val ids: List<Int> = listOf(0x60, 0x61, 0x62, 0x63)
    const val size: Int = 17
    const val defaultsKey: String = "lab.storedEffects.v1"

    fun name(id: Int): String {
        val n = ids.indexOf(id)
        if (n >= 0) return "Stored ${n + 1}"
        return "Stored " + "%02X".format(id)
    }

    /**
     * The packet's program (without a trailing buzz) as the 17 bytes to store, padded with
     * no-ops; null when it is empty or longer than 17 bytes.
     */
    fun program(hex: String): ByteArray? {
        val loc = BandComposer.locate(hex) ?: return null
        if (loc.bodyLength <= 2) return null
        var to = loc.bodyLength
        val last = BandComposer.steps(hex).lastOrNull()
        if (last != null && last.start >= 2 && BandComposer.isBuzz(last)) to = last.start
        val b = loc.body.copyOfRange(2, to)
        if (b.isEmpty() || b.size > size) return null
        return b.copyOf(size)
    }

    /** The packet that stores `program` (17 bytes) on the band as `id`. It plays nothing. */
    fun storePacket(program: ByteArray, id: Int): String? {
        if (program.size != size) return null
        val body = byteArrayOf(0x00, 0x25, 0x14, key.toByte(), (id and 0x7F).toByte()) + program
        return "8301E100E9" + "%02X".format(body.size) + HexUtils.bytesToHex(body).uppercase()
    }

    /**
     * `hex` with its program replaced by a call of stored effect `id` (header, buzz, wake record
     * and guard stay).
     */
    fun callPacket(hex: String, id: Int): String? {
        val loc = BandComposer.locate(hex) ?: return null
        if (loc.bodyLength < 2) return null
        var to = loc.bodyLength
        val last = BandComposer.steps(hex).lastOrNull()
        if (last != null && last.start >= 2 && BandComposer.isBuzz(last)) to = last.start
        return BandComposer.replacingBody(hex, 2, maxOf(2, to), byteArrayOf(0x48, (id and 0x7F).toByte()))
    }

    // MARK: A long effect: the first part stored, the rest in the packet that calls it

    /**
     * True for a program byte that opens a step which waits (44–47, Fx): a stored part does not
     * carry on after a wait the way a packet does, so such programs are not split.
     */
    fun isWait(op: Int): Boolean {
        val o = op and 0xFF
        return o and 0xF0 == 0xF0 || o in 0x44..0x47
    }

    /**
     * True for a step that can end the program early (a test, a band match, a refused call, a
     * store): in a stored part it would only end that part.
     */
    private fun canStop(op: Int): Boolean {
        val o = op and 0xFF
        return o and 0xF0 == 0x80 || o == 0x32 || o == 0x33 || o == 0x14 || o == 0x49 || o == 0x4B
    }

    private val assumeLock = Any()

    /**
     * Run `work` as if `program` (17 bytes) were stored on the band as `id`; what the app really
     * believes is stored is put back afterwards and nothing is saved.
     */
    fun <T> assuming(id: Int, program: ByteArray, work: () -> T): T = synchronized(assumeLock) {
        val before = BandEngine.storedEffects()
        val list = before.filter { it.id != id }.toMutableList()
        if (program.size == size) list.add(BandEngine.StoredEffect(key, id, program))
        BandEngine.setStoredEffects(list)
        try {
            work()
        } finally {
            BandEngine.setStoredEffects(before)
        }
    }

    /** The verdict on `call` once `program` is stored on the band as `id`. */
    fun check(call: String, id: Int, program: ByteArray, wakeAll: Boolean = true): BandCheck =
        assuming(id, program) { BandCheck.check(call, wakeAll) }

    /**
     * The band keeps a received program in a 21-byte slot. It accepts up to 28 bytes, but bytes
     * past the 21st spill into the engine's clock, so such a program does not play as written.
     * (Split in two, each part fits its slot and it does.)
     */
    const val slotBytes: Int = 21

    /** True when the packet's program is longer than the band's program slot. */
    fun overflowsSlot(hex: String): Boolean {
        val loc = BandComposer.locate(hex) ?: return false
        return loc.bodyLength - 2 > slotBytes
    }

    /** Why `split` will not split this packet's program, or null when it can. */
    fun splitRefusal(hex: String, id: Int = 0x60): String? {
        val loc = BandComposer.locate(hex)
        if (loc == null || loc.bodyLength <= 2) return "There is no program to split."
        val body = loc.body
        val all = BandComposer.steps(hex).filter { it.start >= 2 }
        if (all.any { isWait(body[it.start].toInt()) }) {
            return "This program waits (a scene sequence or a wait step). A stored part does not carry on after a wait, so it cannot be split."
        }
        if (body.size - 2 > 28) return "The program is over 28 bytes: the band cannot run it even in two parts. Remove a step."
        if (BandEngine.parameters(body) == null) return "The band does not read this program, so there is nothing to compare the two parts with."
        if (split(hex, id) == null) return "No step boundary gives two parts that play the same as the whole."
        return null
    }

    /** A program split in two: the part to store on the band, and the packet that calls it. */
    class Split(val store: ByteArray, val call: String)

    /**
     * Split the packet's program in two at a step boundary: `store` is the first part (at most 17
     * bytes, padded) to keep on the band as `id`, `call` is the packet that runs it (`48 id`) and
     * then the remaining steps (header, wake record, guard and buzz stay). The boundary is the
     * latest one for which the band engine plays the two parts exactly as it plays the whole
     * program — the same parameter file afterwards and the same frames — preferring one whose
     * call packet fits a broadcast. A program over 21 bytes overflows the band's program slot and
     * has no trustworthy frames of its own: for those the parameter file must match and the call
     * packet must play. null when the program waits (44–47, Fx), is not read by the band, or no
     * boundary works.
     */
    fun split(hex: String, id: Int = 0x60): Split? {
        val loc = BandComposer.locate(hex) ?: return null
        if (loc.bodyLength <= 2) return null
        val body = loc.body
        fun at(k: Int): Int = body[k].toInt() and 0xFF
        val all = BandComposer.steps(hex).filter { it.start >= 2 }.toMutableList()
        var to = body.size
        val last = all.lastOrNull()
        if (last != null && BandComposer.isBuzz(last)) { to = last.start; all.removeAt(all.size - 1) }
        if (all.size < 2) return null
        for (s in all) {
            val op = at(s.start)
            if (isWait(op)) return null
            // A call of the id about to be overwritten would run the new part instead.
            if ((op == 0x48 || op == 0x4A) && s.length >= 2 && at(s.start + 1) == (id and 0x7F)) return null
        }
        val wholeFile = BandEngine.parameters(body) ?: return null
        val overflows = body.size - 2 > slotBytes
        val whole: BandTimeline? = if (overflows) null else BandFrameGenerator.timeline(body)
        if (!overflows && whole == null) return null
        var fallback: Split? = null
        for (n in all.size - 1 downTo 1) {
            val cut = all[n].start
            if (cut - 2 > size) continue
            if (all.subList(0, n).any { canStop(at(it.start)) }) continue
            val store = body.copyOfRange(2, cut).copyOf(size)
            val rest = body.copyOfRange(cut, to)
            val call = BandComposer.replacingBody(hex, 2, to, byteArrayOf(0x48, (id and 0x7F).toByte()) + rest) ?: continue
            val callLoc = BandComposer.locate(call) ?: continue
            if (callLoc.bodyLength - 2 > slotBytes) continue
            val same = assuming(id, store) {
                val played = BandFrameGenerator.timeline(callLoc.body)
                if (played == null) false
                else if (whole != null && played != whole) false
                else BandEngine.parameters(callLoc.body)?.contentEquals(wholeFile) == true
            }
            if (!same) continue
            if (HexUtils.legacyAdvertiseRejectReason(call) == null) return Split(store, call)
            if (fallback == null) fallback = Split(store, call)
        }
        return fallback
    }

    /**
     * The packet that stores a long effect's first part: as `storePacket`, with a repeat guard
     * different from the call packet's so a band that just took the one does not ignore the other.
     */
    fun storePacket(program: ByteArray, id: Int, before: String): String? {
        val plain = storePacket(program, id) ?: return null
        if (BandComposer.channel(before) != 1) return plain
        return BandComposer.settingChannel(plain, 2)
    }

    // What the app believes the band holds (what it has sent), kept across launches by MagicStore.

    /** Take the saved effects (id as decimal text -> 17 bytes as hex), as [snapshot] wrote them. */
    fun load(saved: Map<String, String>) {
        val list = ArrayList<BandEngine.StoredEffect>()
        for (id in ids) {
            val text = saved[id.toString()] ?: continue
            val b = HexUtils.hexToBytes(text)
            if (b.size == size) list.add(BandEngine.StoredEffect(key, id, b))
        }
        BandEngine.setStoredEffects(list)
    }

    /** What to save: id as decimal text -> the 17 bytes as hex. */
    fun snapshot(): Map<String, String> {
        val saved = LinkedHashMap<String, String>()
        for (e in BandEngine.storedEffects()) saved[e.id.toString()] = HexUtils.bytesToHex(e.bytes).uppercase()
        return saved
    }

    /** The bytes the app stored under `id`, or null. */
    fun known(id: Int): ByteArray? = BandEngine.storedEffects().firstOrNull { it.id == id }?.bytes

    /** Record that `program` was sent to the band as `id` (null forgets it). */
    fun remember(id: Int, program: ByteArray?) {
        val list = BandEngine.storedEffects().filter { it.id != id }.toMutableList()
        if (program != null && program.size == size) list.add(BandEngine.StoredEffect(key, id, program))
        list.sortBy { it.id }
        BandEngine.setStoredEffects(list)
    }
}
