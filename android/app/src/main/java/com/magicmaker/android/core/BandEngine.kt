package com.magicmaker.android.core

// BandEngine — the MagicBand+ E9 light engine, a bit-exact Kotlin/JVM port of
// ios/MagicMaker/Core/BandEngine.swift. Given the value bytes of an E9 effect record it returns the
// frames the band plays (30 main frames + a fade), or null when the band ignores the body.
//
// The engine is a small virtual machine over one byte-addressed workspace (kept at the band's own
// addresses so stored pointers keep working), a read-only table area, a 64-bit newlib PRNG and three
// float oscillator memories. Specification: docs/BAND_ENGINE.md.
//
// Numeric rules for exactness: float32 where the band uses its FPU, one rounding for fused
// multiply-adds (`Num.fma32`, = a + b*c via Math.fma), Double where the band uses double maths,
// truncating + saturating float→int conversions (negative → 0 for unsigned), and explicitly wrapping
// 8/32/64-bit integer arithmetic. Swift UInt8/UInt32/UInt64 become Kotlin Int/Long with masks:
// addresses are Long in [0, 2^32), bytes are Int in [0, 255], the PRNG state is a Long.

object BandEngine {
    /** main + fade frame lists for one rendered effect. */
    data class Frames(val main: List<BandFrame>, val fade: List<BandFrame>)

    /** The on-screen colour of a 5-bit palette index, or null for the special indices (0x1D off,
     *  0x1E band colour, 0x1F random, anything above 0x1D). */
    fun paletteColour(index: Int): BandRGB? {
        if (index < 0 || index > 0x1C || (index + 1) * 3 > Tables.palette.size) return null
        fun clamp(v: Int): Int = if (v > 0xF9) 0xFF else v
        val r = clamp(Tables.palette[index * 3])
        var g = clamp(Tables.palette[index * 3 + 1])
        val b = clamp(Tables.palette[index * 3 + 2])
        if (g != 0xFF) g = Tables.greenCurve[g shr 3]
        return BandRGB(r, g, b)
    }

    /** The colour palette index MEANS (before the LED green correction). null for special indices. */
    fun paletteIntended(index: Int): BandRGB? {
        if (index < 0 || index > 0x1C || (index + 1) * 3 > Tables.palette.size) return null
        return BandRGB(Tables.palette[index * 3], Tables.palette[index * 3 + 1], Tables.palette[index * 3 + 2])
    }

    /**
     * The engine's parameter file P[0…0x66] (raw bytes) right after the program of an E9 body has
     * run, or null when the band ignores the body. Compared with [defaultParameters] it says exactly
     * what the program set up.
     */
    fun parameters(body: ByteArray): IntArray? {
        if (body.size < 3 || body.size - 2 > 28) return null
        val m = BandMachine()
        if (!m.load(IntArray(body.size - 2) { body[it + 2].toInt() and 0xFF })) return null
        return m.parameterFile()
    }

    /** The parameter file of an engine that has run nothing (a program of one no-op). */
    val defaultParameters: IntArray by lazy {
        val m = BandMachine()
        m.load(intArrayOf(0x70))
        m.parameterFile()
    }

    /** The bytes of built-in effect `id` (0x80…0xB9), or null. */
    fun builtInProgram(id: Int): ByteArray? {
        for (m in Tables.macros.split(" ")) {
            val b = Tables.hex(m)
            if (b.size >= 2 && b[0] == id) return ByteArray(b.size - 2) { b[it + 2].toByte() }
        }
        return null
    }

    /** Built-in gradient `k` (selector 0x80 | k) as palette indices, or null. */
    fun builtInGradient(k: Int): List<Int>? {
        val list = Tables.gradients.split(" ").filter { it.isNotEmpty() }
        if (k < 0 || k >= list.size) return null
        return Tables.hex(list[k]).toList()
    }

    val builtInGradientCount: Int
        get() = Tables.gradients.split(" ").count { it.isNotEmpty() }

    /** One effect assumed to be stored on the band: its key, its id and its 17 program bytes. */
    class StoredEffect(val key: Int, val id: Int, val bytes: ByteArray)

    /**
     * Effects assumed to be stored on the band (by an earlier `14` packet): every engine run
     * starts with them in the band's stored-effect slots.
     */
    private val storedLock = Any()
    private var storedList: List<StoredEffect> = emptyList()
    fun storedEffects(): List<StoredEffect> = synchronized(storedLock) { storedList }
    fun setStoredEffects(list: List<StoredEffect>) {
        synchronized(storedLock) { storedList = list.toList() }
    }

    /** The frames the band plays for an E9 body, or null when the band ignores it. */
    fun render(body: ByteArray): Frames? {
        if (body.size < 2) return null
        val b0 = body[0].toInt() and 0xFF
        val b1 = body[1].toInt() and 0xFF
        val program = IntArray(body.size - 2) { body[it + 2].toInt() and 0xFF }
        if (program.isEmpty() || program.size > 28) return null

        val step = minOf(maxOf(if (b1 == 0) 100 else stepUnitsMs[b1 shr 6], 20), 1000)
        val fadeMs = if (b1 == 0) 0 else holdUnitsMs[(b1 shr 4) and 3]
        var head = holdUnitsMs[b0 shr 6]

        val m = BandMachine()
        if (!m.load(program)) return null

        val main = ArrayList<BandFrame>(30)
        for (k in 0 until 30) {
            m.wr32(Layout.now, (k.toLong() * step) and 0xFFFFFFFFL)
            m.tick()
            main.add(BandFrame(step, m.outputLeds(1.0)))
        }

        // Fade-out. Without a hold the animation keeps running while it ramps down.
        var t = 30 * step
        val black = fadeMs == 0 && head == 0
        if (black) head = 20
        val cut = fadeMs == 0                     // no fade time: first frame holds, the rest are dark
        val n = if (head != 0) 9 else 10
        val unit = Num.d2u(fadeMs.toDouble() / n.toDouble()).toInt()
        val fade = ArrayList<BandFrame>(n)
        for (k in 0 until n) {
            if (head == 0) {
                m.wr32(Layout.now, t.toLong() and 0xFFFFFFFFL)
                m.tick()
            }
            var ramp = 1.0 - k.toDouble() / (n - 1).toDouble()
            if (cut && k != 0) ramp = 0.0
            val leds = if (black) List(5) { BandRGB(0, 0, 0) } else m.outputLeds(ramp)
            val dur = if (head in 1..4999 && k == 0) head else if (k >= n - 1) 200 else unit
            fade.add(BandFrame(dur, leds))
            t += dur
        }
        return Frames(main, fade)
    }

    private val stepUnitsMs = intArrayOf(50, 100, 250, 500)
    private val holdUnitsMs = intArrayOf(0, 500, 1000, 2000)
}

// MARK: - Workspace layout (the band's own addresses, as Long in [0, 2^32))

internal object Layout {
    const val ramLo = 0x20013C00L
    const val ramHi = 0x20014040L
    const val prog = 0x20013CA2L       // received program: [len] + bytes (22-byte slot)
    const val loadTime = 0x20013CB8L
    const val outFrame = 0x20013CBCL   // corrected 5-LED frame (15 bytes)
    const val now = 0x20013CCCL        // simulated clock (ms)
    const val curProg = 0x20013CD0L
    const val twkLevel = 0x20013DFCL   // 5 × float twinkle/shimmer level
    const val twkState = 0x20013E10L   // 5 × byte twinkle state
    const val rotPos = 0x20013E15L
    const val resDepth = 0x20013E16L   // colour-source recursion depth
    const val waitCount = 0x20013E17L  // continuation wait (steps) / 0xFE,0xFF = condition
    const val cont = 0x20013E18L       // 20-byte copy of the waiting program
    const val contPC = 0x20013E2CL
    const val curHandler = 0x20013E30L // identity of the handler being executed
    const val tRot = 0x20013E34L
    const val tGen = 0x20013E38L       // oscillator / sequence time base
    const val tStep = 0x20013E3CL      // time of the last motion step
    const val pre = 0x20013E40L        // pre-arrangement frame copy (15 bytes)
    const val shuf = 0x20013E4FL       // 5-entry LED arrangement table
    const val arrange = 0x20013E54L    // 0 none, 1 rotate, 2 shuffle
    const val flags = 0x20013E55L      // b0 resume now, b1 param overflow, b2 colour overflow, b3 error frame
    const val args = 0x20013E56L       // 8 macro argument bytes
    const val subStep = 0x20013E5EL
    const val p = 0x20013E5FL          // parameter file P[0…0x66]
    const val userMacros = 0x20013EC6L // 15 × 20-byte user macro slots
    const val pDepth = 0x20013FF2L     // parameter recursion depth
    const val stage = 0x20013FF3L      // working 5-LED frame (15 bytes)
    const val gradA = 0x20014004L      // gradient descriptors {count u8, data ptr u32, kind s8}
    const val gradB = 0x20014010L
    const val gradC = 0x2001401CL
    const val tapTime = 0x20014028L

    // Read-only table area.
    const val romMacros = 0x000BE59CL
    const val romPalette = 0x000BE827L
    const val romGrads = 0x000BE884L       // 36 descriptors, 12 bytes each
    const val romDefaultGrad = 0x000BEA34L // the 30-colour palette as a gradient
    const val romEnd = 0x000BEA40L
    const val romMacroCount = 0x3A
}

// MARK: - Constant tables

internal object Tables {
    // 30-entry base palette (RGB), indices 0x00…0x1D.
    val palette: IntArray = hex(
        "64c8ff4489ff1050fd2800ff0000ffb74dffd799ff6009e3af00fff361f3c336c3c10bc1ff00e8ff00c8ff" +
            "000aff8205ffa020ff8c05ffff00ff6400ff3200ff000000ffff32ffc800c87800ff006eff00e6e6ffffffff000000",
    )

    // Green-channel correction curve, indexed by g >> 3.
    val greenCurve: IntArray = hex("00010102030507090c1014181d232930373f47505a646f7a8693a0aebdccdced")

    // Built-in macros: [id][len][bytes…], stored back to back (ids 0x80…0xB9).
    const val macros: String =
        "80092c2d50025988c048a2 8107500259880c48a2 8209d4100a0b0b0b0b5064 8309785038d04cb8d039fa " +
            "840578d1150d0f 850578d1150c0e 8606d10efffe4885 87064896d10effff 8809d04df0d13d060b48a0 " +
            "8909d04df0d13d060b48a1 8a07553d3e41424647 8b07523d3e4bd037f0 8c085042d037f2d04107 " +
            "8d095047d0460758f44883 8e06513d3ed037f0 8f085804488c5801488d 90080f525d48a5516566 " +
            "910b4896d00e8b504758044898 92070d0efc58044898 9308a05b04885500489d 9408533234352ec02ef7 " +
            "9508533234352ec02efd 9609d04df4d146060b48a0 9709d04df4d146060b48a1 98085042d037f2d04108 " +
            "990925a0d13dc680d037f0 9a08a0d13d8680d037f0 9b09489cd04514d1150c0e 9c0e264884d04505d04ff259060f48a3 " +
            "9d05d037e848a4 9e0c53510a2829d138e8fad04ce8 9f075b0210e32a489e a00877d4150c0c0c0c0c " +
            "a10877d4150d0d0d0d0d a208a0520b2a52d037eb a309513d3e514142514647 a40553510a2829 " +
            "a50bd4101010101010d1651704 a6054896514e0e a7054897514e0e a80848a5d1150c01500e " +
            "a90848a5d1150d01500e aa0948a5d1150c0e510e0f ab09d00c04545324252627 ac0b504e4897d00e80224d00ff " +
            "ad0a50105011501250135014 ae07516566581248ad af07516566581348ad b00b4897d00e80d04708d04e14 " +
            "b1020ef5 b2020ef9 b3020ee4 b4020ef6 b5020eed b6020ef2 b7020ee8 b8020ef4 b9020efc"

    // Built-in gradients (palette indices), selector 0x80|k, and where each list sits.
    const val gradients: String =
        "15141219170408 0a05060e 040214 151d0d1d041d191d141d 0f131011 1514121916040d 151c04 191c15 0c17 " +
            "08070605 140d15 151612 15041d1d 1c161d1d 0d151d1d 14040d 151904 0d1604 0d1215 0d1412 0d0613 0e0314 " +
            "121408 031606 080d04 161904 040106 140d 0e12 0d12 1404 150d 0416 0815 0d03 1708"
    private val gradientAt: LongArray = longArrayOf(
        0xbe807L, 0xbe7c6L, 0xbe81dL, 0xbe7caL, 0xbe7b4L, 0xbe7f7L, 0xbe817L, 0xbe7d4L, 0xbe7f5L, 0xbe803L, 0xbe7f0L,
        0xbe812L, 0xbe80eL, 0xbe820L, 0xbe7e2L, 0xbe7ebL, 0xbe81aL, 0xbe7d7L, 0xbe7e6L, 0xbe7dfL, 0xbe7dcL, 0xbe7b8L,
        0xbe824L, 0xbe7c3L, 0xbe7feL, 0xbe7c0L, 0xbe7bdL, 0xbe7f3L, 0xbe7bbL, 0xbe7e9L, 0xbe7eeL, 0xbe815L, 0xbe7b2L,
        0xbe801L, 0xbe7daL, 0xbe7b0L,
    )

    // The read-only table area, built once (immutable) from the lists above.
    val rom: IntArray = buildRom()

    private fun buildRom(): IntArray {
        val rom = IntArray((Layout.romEnd - Layout.romMacros).toInt())
        fun put(a: Long, bytes: IntArray) {
            for (i in bytes.indices) rom[(a - Layout.romMacros).toInt() + i] = bytes[i]
        }
        fun le32(v: Long): IntArray = IntArray(4) { ((v shr (8 * it)) and 0xFF).toInt() }
        put(Layout.romMacros, hex(macros))
        val grads = gradients.split(" ").map { hex(it) }
        for (idx in gradientAt.indices) put(gradientAt[idx], grads[idx])
        put(Layout.romPalette, palette)
        for (k in gradientAt.indices) {
            put(
                Layout.romGrads + 12L * k,
                le32(grads[k].size.toLong()) + le32(gradientAt[k]) + le32(0x80L + k),
            )
        }
        put(Layout.romDefaultGrad, le32(30) + le32(Layout.romPalette) + le32(0))
        return rom
    }

    // Handler identity of each opcode family.
    private val handlersA: LongArray = longArrayOf(
        0x5ea31L, 0x5d6b9L, 0x5daffL, 0, 0, 0, 0x5db15L, 0, 0, 0x5e311L, 0x5db35L,
        0x5e305L, 0x5e379L, 0x5e395L, 0x5d0f1L, 0x5d129L, 0x5ce19L, 0x5cf1dL,
        0x5e2a1L, 0x5e865L, 0x5cf85L,
    ) // ops 00…14
    private val handlersB: LongArray = longArrayOf(
        0x5cef9L, 0x5d1a5L, 0x5ebb5L, 0x5ebb5L, 0x5e2a1L, 0x5e31dL, 0x5e7d1L,
        0x5dac9L, 0x5ce41L, 0x5cf47L,
    ) + handlersA // ops 20…34, pairs
    private val handlersC: LongArray = longArrayOf(
        0x5ceb5L, 0x5e7a9L, 0x5ea31L, 0x5d625L, 0, 0x5e385L, 0x5cf37L, 0x5ce59L, 0x5ce59L,
    ) // ops 50…DF, rows

    fun handlerTag(op: Int): Long {
        if (op <= 0x14) return handlersA[op]
        if (op in 0x20..0x34) return handlersB[(op - 0x20) shr 1]
        if (op in 0x50..0xDF) return handlersC[(op - 0x50) shr 4]
        return 0
    }

    // Handler identity → representative opcode of the family it implements (null: not a handler).
    fun family(tag: Long): Int? = when (tag) {
        0x5ea31L -> 0x00
        0x5d6b9L -> 0x01
        0x5daffL -> 0x02
        0x5db15L -> 0x06
        0x5e311L -> 0x09
        0x5db35L -> 0x0A
        0x5e305L -> 0x0B
        0x5e379L -> 0x0C
        0x5e395L -> 0x0D
        0x5d0f1L -> 0x0E
        0x5d129L -> 0x0F
        0x5ce19L -> 0x10
        0x5cf1dL -> 0x11
        0x5e2a1L -> 0x12
        0x5e865L -> 0x13
        0x5cf85L -> 0x14
        0x5cef9L -> 0x20
        0x5d1a5L -> 0x22
        0x5ebb5L -> 0x24
        0x5e31dL -> 0x2A
        0x5e7d1L -> 0x2C
        0x5dac9L -> 0x2E
        0x5ce41L -> 0x30
        0x5cf47L -> 0x32
        0x5ceb5L -> 0x50
        0x5e7a9L -> 0x60
        0x5d625L -> 0x80
        0x5e385L -> 0xA0
        0x5cf37L -> 0xB0
        0x5ce59L -> 0xC0
        else -> null
    }

    // Parameter defaults written by loadDefaults (index, value).
    val defaults: Array<IntArray> = arrayOf(
        intArrayOf(0x0e, 0x80), intArrayOf(0x0f, 0x80), intArrayOf(0x3d, 6), intArrayOf(0x4f, 0xf0),
        intArrayOf(0x4d, 0xf0), intArrayOf(0x39, 0x7f), intArrayOf(0x38, 0x7f), intArrayOf(0x37, 0x7f),
        intArrayOf(0x3e, 10), intArrayOf(0x40, 0x7f), intArrayOf(0x44, 0x7f), intArrayOf(0x47, 10),
        intArrayOf(0x49, 0x7f), intArrayOf(0x51, 10), intArrayOf(0x53, 10), intArrayOf(0x41, 5),
        intArrayOf(0x45, 0x20), intArrayOf(0x06, 0x28), intArrayOf(0x07, 0x2a), intArrayOf(0x09, 0x28),
        intArrayOf(0x0a, 0x10), intArrayOf(0x64, 0), intArrayOf(0x4b, 0x40), intArrayOf(0x3f, 0),
        intArrayOf(0x42, 0x14), intArrayOf(0x43, 0), intArrayOf(0x46, 2), intArrayOf(0x48, 0),
        intArrayOf(0x4a, 0x40), intArrayOf(0x52, 0x14), intArrayOf(0x54, 0x14), intArrayOf(0x08, 0x24),
        intArrayOf(0x0b, 0x10), intArrayOf(0x0c, 4), intArrayOf(0x35, 0x0f),
    )

    // LED source layouts of ops 77/78/79.
    val layouts: Map<Int, IntArray> = mapOf(
        0x77 to intArrayOf(5, 6, 7, 8, 9),
        0x78 to intArrayOf(5, 6, 6, 6, 6),
        0x79 to intArrayOf(0x11, 6, 5, 5, 6),
    )

    // Sine approximation constants (float32 bit patterns).
    val sineA: Float = Float.fromBits(0x37eec494.toInt())
    val sineB: Float = Float.fromBits(0x4358d502.toInt())
    val sineC: Float = Float.fromBits(0x318a8958.toInt())
    val sineD: Float = Float.fromBits(0xbb49af4b.toInt())

    fun hex(s: String): IntArray {
        val out = ArrayList<Int>()
        var hi: Int? = null
        for (ch in s) {
            val v: Int = when (ch) {
                in '0'..'9' -> ch - '0'
                in 'a'..'f' -> ch - 'a' + 10
                in 'A'..'F' -> ch - 'A' + 10
                else -> continue
            }
            val h = hi
            if (h != null) {
                out.add((h shl 4) or v); hi = null
            } else {
                hi = v
            }
        }
        return out.toIntArray()
    }
}

// MARK: - Numeric helpers

internal object Num {
    /** float → uint32, toward zero, saturating (NaN and negatives → 0). Result in [0, 2^32). */
    fun f2u(x: Double): Long {
        if (x.isNaN() || x <= 0.0) return 0
        if (x >= 4_294_967_296.0) return 0xFFFFFFFFL
        return x.toLong()
    }
    fun f2u(x: Float): Long = f2u(x.toDouble())

    /** float → int32, toward zero, saturating (NaN → 0). */
    fun f2s(x: Double): Int {
        if (x.isNaN()) return 0
        if (x >= 2_147_483_648.0) return Int.MAX_VALUE
        if (x <= -2_147_483_648.0) return Int.MIN_VALUE
        return x.toLong().toInt()
    }
    fun f2s(x: Float): Int = f2s(x.toDouble())

    /** double → uint32 (the library conversion). Result in [0, 2^32). */
    fun d2u(x: Double): Long {
        if (x.isNaN() || x < 0.0) return 0
        if (x >= 4_294_967_296.0) return 0xFFFFFFFFL
        return x.toLong()
    }

    /** a + b·c with a single float32 rounding (Swift `addingProduct`). An exact zero comes out as +0. */
    fun fma32(a: Float, b: Float, c: Float): Float {
        if (a == 0f && ((b == 0f && c.isFinite()) || (c == 0f && b.isFinite()))) return 0f
        return Math.fma(b, c, a)   // b*c + a == a + b*c
    }

    fun sx16(v: Int): Int = v.toShort().toInt()
    fun sx8(v: Int): Int = v.toByte().toInt()

    /** Clamp to [0, 1]; NaN passes through. */
    fun clamp01(t: Float): Float = if (t > 1.0f) 1.0f else if (t < 0.0f) 0.0f else t
}

/** An RGB triple as the engine computes it (plain integers, not yet byte-clamped). */
internal data class RGB(val r: Int, val g: Int, val b: Int) {
    fun scaled(s: Int): RGB = RGB((r * s) shr 8, (g * s) shr 8, (b * s) shr 8)

    companion object {
        val black = RGB(0, 0, 0)
        val red = RGB(0xFF, 0, 0)
    }
}

// MARK: - The machine

internal class BandMachine {
    private val L = Layout

    private val ram = IntArray((Layout.ramHi - Layout.ramLo).toInt())
    private val osc = floatArrayOf(0f, 0f, 0f)   // last oscillator outputs (random-walk memory)
    private var rng: Long = 1                     // newlib rand() state

    // Guards against pathological programs (self-recursive macros, tail-call cycles).
    private var runDepth = 0
    private var opsLeft = 0

    init {
        engineInit()
        // Effects the app has stored on the band (opcode 14) are there for a call to find.
        BandEngine.storedEffects().take(15).forEachIndexed { n, e ->
            val slot = u32(L.userMacros + 20L * n)
            wr(slot, e.key and 0x3F); wr(u32(slot + 1), e.id and 0x7F); wr(u32(slot + 2), 0x11)
            for (i in 0 until 17) wr(u32(slot + 3 + i), if (i < e.bytes.size) e.bytes[i].toInt() and 0xFF else 0)
        }
    }

    // Band-specific 32-bit identity word; zero in the reference environment.
    private val deviceWord: Long = 0L

    // MARK: Memory

    private fun u32(v: Long): Long = v and 0xFFFFFFFFL

    private fun addr(base: Long, off: Int): Long = u32(base + (off.toLong() and 0xFFFFFFFFL))

    fun rd(a: Long): Int {
        if (a >= L.ramLo && a < L.ramHi) return ram[(a - L.ramLo).toInt()]
        if (a >= L.romMacros && a < L.romEnd) return Tables.rom[(a - L.romMacros).toInt()]
        return 0
    }
    fun wr(a: Long, v: Int) {
        if (a >= L.ramLo && a < L.ramHi) ram[(a - L.ramLo).toInt()] = v and 0xFF
    }
    fun rd32(a: Long): Long =
        rd(a).toLong() or (rd(u32(a + 1)).toLong() shl 8) or (rd(u32(a + 2)).toLong() shl 16) or (rd(u32(a + 3)).toLong() shl 24)
    fun wr32(a: Long, v: Long) {
        for (i in 0 until 4) wr(u32(a + i), ((v shr (8 * i)) and 0xFF).toInt())
    }
    private fun rdf(a: Long): Float = Float.fromBits(rd32(a).toInt())
    private fun wrf(a: Long, v: Float) { wr32(a, v.toRawBits().toLong() and 0xFFFFFFFFL) }

    private fun p(i: Int): Int = rd(addr(L.p, i))
    private fun setp(i: Int, v: Int) { wr(addr(L.p, i), v) }
    private val now: Long get() = rd32(L.now)
    private var flags: Int
        get() = rd(L.flags)
        set(v) { wr(L.flags, v) }

    // MARK: PRNG (newlib rand: 64-bit LCG, 31-bit output)

    private fun rand(): Long {
        rng = rng * 0x5851F42D4C957F2DL + 1L
        return (rng ushr 32) and 0x7FFFFFFFL
    }
    private fun srand(s: Long) { rng = s and 0xFFFFFFFFL }
    private fun srand(s: Int) { rng = s.toLong() and 0xFFFFFFFFL }

    /** rand() % m (m == 0 → rand()). The result is < 2^31. m here is the unsigned 32-bit value. */
    private fun rmod(m: Long): Int {
        val r = rand()
        return (if (m == 0L) r else r % m).toInt()
    }
    private fun rmod(m: Int): Int = rmod(m.toLong() and 0xFFFFFFFFL)

    // MARK: Boot / reset

    private fun engineInit() {
        for (i in 0 until 300) wr(u32(L.userMacros + i), 0xFF)
        for (i in 0 until 0x67) setp(i, 0)
        setp(1, 100)
        srand(rand())
        wr(L.subStep, 0); flags = flags and 0x0E.inv(); wr(L.pDepth, 0); wr(L.resDepth, 0)
        setp(3, rmod(256))
        for (i in 0x1A until 0x31) setp(i, 0)
        // gradient descriptors: C = 3 RGB triples (user), A/B = 5 palette indices each
        wr(L.gradC, 3); wr32(L.gradC + 4, L.p + 0x1F); wr(L.gradC + 8, 0x7F)
        wr(L.gradA, 5); wr32(L.gradA + 4, L.p + 0x1A); wr(L.gradA + 8, 0xFF)
        wr(L.gradB, 5); wr32(L.gradB + 4, L.p + 0x1F); wr(L.gradB + 8, 0xFE)
        for (i in 0 until 5) { setp(0x1A + i, 0x1D); setp(0x1F + i, 0x1D) }
        resetEngine()
    }

    /** Set the step counter and align the step/oscillator clocks so that `steps` steps have elapsed. */
    private fun restartClock(steps: Int) {
        setp(0, steps)
        val nowV = now
        val back = (p(1).toLong() * steps)
        val t = if (back < nowV) u32(nowV - back) else nowV
        wr32(L.tStep, t); wr32(L.tGen, t); wr32(L.tRot, nowV)
        wr(L.rotPos, 0)
    }

    private fun resetEngine() {
        osc[0] = 0.5f; osc[1] = 0.5f; osc[2] = 0.5f
        for (i in 0 until 5) { wrf(u32(L.twkLevel + 4 * i), 0.0f); wr(u32(L.twkState + i), 0) }
        wr(L.waitCount, 0)
        flags = flags and 5.inv()
        wr(L.resDepth, 0); wr(L.pDepth, 0)
        restartClock(0)
        for (i in 0 until 8) wr(u32(L.args + i), 0x0C)
        setp(0x36, 0x20); setp(0x4E, 0); setp(0x50, 0); setp(0x66, 3)
        setp(0x65, 0); setp(0x32, 0); setp(0x4C, 0)
        loadDefaults()
    }

    private fun resetColours() {
        wr(L.arrange, 0)
        for (i in 0 until 5) wr(u32(L.shuf + i), i)
        setp(0x31, 0xFC)                                   // mask → constant 0xFF (all LEDs)
        for (i in 0 until 5) { setp(0x10 + i, 5); setp(0x15 + i, i) }
        for (i in 0 until 15) setp(0x55 + i, 0)
    }

    private fun loadDefaults() {
        resetColours()
        for (d in Tables.defaults) setp(d[0], d[1])
    }

    // MARK: Colour slots

    private fun setSlot(idx: Int, r: Int, g: Int, b: Int) {
        if (idx > 4) return
        setp(0x10 + idx, idx + 5)
        setp((3 * idx + 0x55) and 0xFF, r); setp((3 * idx + 0x56) and 0xFF, g); setp((3 * idx + 0x57) and 0xFF, b)
    }
    private fun setSlotFull(idx: Int, r: Int, g: Int, b: Int) = setSlot(idx, r shr 1, g shr 1, b shr 1)
    private fun setSlotPalette(idx: Int, colour: Int) {
        var c = colour
        if (c == 0x1E) return                               // per-device colour: unavailable → unchanged
        if (c == 0x1F) c = rmod(0x1C) and 0xFF
        if (c > 0x1D) return
        val pal = Tables.palette
        setSlotFull(idx, pal[3 * c], pal[3 * c + 1], pal[3 * c + 2])
    }

    // MARK: Parameters

    /** Operand byte: bit 7 → parameter (x & 0x7F), else the literal x·2. */
    private fun operand(x: Int): Int {
        if (x and 0x80 != 0) return param(x and 0x7F)
        return (x shl 1) and 0xFE
    }

    /** Operand of P[i], evaluated again when non-zero, 1 when zero. */
    private fun operandNZ(i: Int): Int {
        if (operand(p(i)) == 0) return 1
        return operand(p(i))
    }

    private fun setParam(i: Int, value: Int) {
        val v = value and 0xFF
        if (i <= 0x30) setp(i, v) else if (i <= 0x66) setp(i, if (v == 1) 0xFB else if (v == 0xFF) 0xFC else v shr 1)
    }

    private fun param(i: Int): Int {
        var fl = flags
        if (fl and 2 != 0) return 0
        var d = rd(L.pDepth)
        if (d > 8) flags = fl or 0x0A
        wr(L.pDepth, d + 1)
        var v = 0
        when (i) {
            in 0x68..0x6F -> v = sequenceValue(i)
            in 0x70..0x75 -> v = oscillatorValue(i)
            0x76 -> { v = rmod(256) and 0xFF; setp(4, v) }
            0x77, 0x7D -> v = distanceValue(i)
            0x78 -> v = arithmeticValue()
            0x79 -> v = if (operand(p(0x4C)) == 0) 0xFF else 0
            0x7A -> v = operand(p(0x4C)).inv()
            0x7B -> v = 1
            0x7C -> v = 0xFF
            else -> v = if (i <= 0x30) p(i) else if (i <= 0x66) operand(p(i)) else 0
        }
        d = (rd(L.pDepth) - 1) and 0xFF
        wr(L.pDepth, d)
        fl = flags
        if (fl and 2 != 0 && d == 0) flags = fl and 2.inv()
        return v and 0xFF
    }

    private fun bit(base: Long, idx: Int): Boolean =
        rd(addr(base, idx shr 3)) and (0x80 shr (idx and 7)) != 0

    /** 0x68…0x6F: time-indexed bit/byte sequences; odd ids interpolate. */
    private fun sequenceValue(i: Int): Int {
        val k = (i - 0x68) shr 1
        val nowV = now
        val per = p(1) * operand(p(0x51 + k))
        if (per == 0) return 0
        val ctl = p(0x0A + k); val n = ctl and 0x7F
        if (n == 0) return 0
        val dt = u32(nowV - rd32(L.tGen))
        val per32 = per.toLong()
        val ph: Long = if (ctl and 0x80 != 0 && dt > per32 - 1) per32 - 1 else dt % per32
        val f = (ph.toFloat() / per.toFloat()) * n.toFloat()
        val pos = Num.f2s(f)
        val base = addr(L.p, p(6 + k))
        val cur = if (i <= 0x6B) (if (bit(base, pos and 0xFFFF)) 0xFF else 0) else rd(addr(base, pos))
        if (i and 1 == 0) return cur
        if (ctl and 0x80 != 0 && pos == n - 1) return cur
        val frac = f - pos.toFloat()
        val nx = (pos + 1) % n
        val nv = if (i <= 0x6B) (if (bit(base, nx and 0xFF)) 0xFF else 0) else rd(addr(base, nx and 0xFF))
        return (Num.f2u(Num.fma32(cur.toFloat(), (nv - cur).toFloat(), frac)) and 0xFF).toInt()
    }

    /** The band's sine: a rational approximation over a 4096-step circle. */
    private fun sine(arg: Int): Float {
        var x = Num.sx16(arg); var neg = false
        if (x > 0x800) { x = Num.sx16(x - 0x800); neg = true }
        if (x > 0x400) { x = Num.sx16(0x800 - x) }
        val s = x.toFloat()
        val den = Num.fma32(Tables.sineB, s, s * Tables.sineA)
        val r = Num.fma32((s - Tables.sineC) / den, s, Tables.sineD)
        return if (neg) -r else r
    }

    /** 0x70…0x75: three oscillators; 0x71/0x73 give the raw phase. */
    private fun oscillatorValue(i: Int): Int {
        val g: Int; val b: Int
        when {
            (i and 0xFE) == 0x72 -> { g = 1; b = 4 }
            (i and 0xFE) == 0x74 -> { g = 2; b = 9 }
            else -> { g = 0; b = 0 }
        }
        val mode = p(0x3D + b)
        val m = operand(p(0x3E + b))
        val mul = if (mode and 0x20 != 0) 1 else p(1)
        val per = (m * mul) and 0xFFFF
        val dt = u32(now - rd32(L.tGen))
        var ph = dt.toFloat() / per.toFloat()
        if (b != 0) {
            ph = (operand(p(0x41 + b)).toDouble() / 255.0 + ph.toDouble()).toFloat()
        }
        val cycles = Num.f2s(ph)
        if (mode and 0x80 != 0) {
            if (!(ph < 1.0f)) ph = 1.0f                     // one-shot: clamp
        } else {
            ph -= Num.f2s(ph).toFloat()                     // repeating: fractional part
        }
        if (mode and 0x10 != 0) {                           // duty cycle
            val duty = ((operand(p(0x4B)) + 1).toDouble() / 257.0).toFloat()
            ph = if (ph > duty) {
                (((ph - duty).toDouble() / (1.0 - duty.toDouble())) * 0.5 + 0.5).toFloat()
            } else {
                ph / (duty + duty)
            }
        }
        if (mode and 0x40 != 0) ph = 1.0f - ph              // invert
        if ((i and 0xFD) == 0x71) {
            return (Num.d2u(ph.toDouble() * 255.0) and 0xFF).toInt()
        }
        when ((mode and 0xF) - 2) {
            0, 3 -> {                                       // sine / cosine
                if ((mode and 0xF) - 2 == 3) {
                    ph += 0.25f
                    if (ph > 1.0f) ph -= 1.0f
                }
                val s = sine(Num.f2s(ph.toDouble() * 4096.0))
                ph = (s.toDouble() * 0.5 + 0.5).toFloat()
            }
            2 -> ph = sine(Num.f2s(ph.toDouble() * 2048.0)) // half-scale sine
            4 -> {}                                         // saw
            5 -> ph = if (ph < 0.5f) 1.0f else 0.0f         // square
            6 -> {                                          // random-slot pulse
                val mm = operandNZ(0x3E + b)
                val p3 = param(3)
                val v = (Num.f2u(mm.toFloat() * ph) and 0xFF).toInt()
                val want = if (mm == 0) (p3 shr 4) else (p3 shr 4) % mm
                ph = if (v == want) 1.0f else 0.0f
            }
            7 -> {                                          // triangle
                val d = if (ph < 0.5f) ph.toDouble() else 1.0 - ph.toDouble()
                ph = (d + d).toFloat()
            }
            8 -> {                                          // smooth noise (reseeds the PRNG)
                val lo = cycles and 0xFF
                srand(p(3) + lo)
                val a = Num.sx16(rmod(1000))
                srand(p(3) + ((lo + 1) and 0xFF))
                val c = Num.sx16(rmod(1000))
                ph = Num.fma32(a.toFloat(), (c - a).toFloat(), ph) / 1000.0f
            }
            9 -> {                                          // random walk
                val stepw = ((0xFF - p(0x3E + b)).toDouble() / 255.0 * 0.05).toFloat()
                val dirn: Float = if (rmod(100) <= 0x45) -1.0f else 1.0f
                ph = Num.fma32(osc[g], dirn, stepw)
                if (ph > 1.0f) ph = 1.0f else if (ph < 0.0f) ph = 0.0f
            }
            else -> ph = 0.0f
        }
        val lo = operand(p(0x3F + b)); val hi = operand(p(0x40 + b))
        val out = (Num.f2u(Num.fma32(lo.toFloat(), (hi - lo).toFloat(), ph)) and 0xFF).toInt()
        osc[g] = ph
        return out
    }

    /** 0x77 / 0x7D: distance falloff of P32 against P34 over width P35 (linear / sine shaped). */
    private fun distanceValue(i: Int): Int {
        var w = Num.sx16(operand(p(0x35)))
        val a = operand(p(0x32)); val c = operand(p(0x34))
        if (w == 0) w = 1
        val d = kotlin.math.abs(a - c)
        val r = if (d <= w) w - d else 0
        val q = r.toFloat() / w.toFloat()
        if (i == 0x77) return (Num.f2u(q * 255.0f) and 0xFF).toInt()
        return (Num.f2u(sine(Num.f2s(q.toDouble() * 1024.0)) * 255.0f) and 0xFF).toInt()
    }

    /** 0x78: arithmetic on P3B, P3C selected by P3A. */
    private fun arithmeticValue(): Int {
        val a = operand(p(0x3B)); val c = operand(p(0x3C))
        var r: Int = when (p(0x3A) and 0xF) {
            0 -> Num.sx16(a * c)
            2 -> Num.sx16(a / maxOf(c, 1))
            4 -> Num.sx16(a + c)
            6 -> maxOf(Num.sx16(a - c), 0)
            8 -> Num.sx16(a % maxOf(c, 1))
            10 -> Num.sx16((a * c) shr 8)
            12 -> maxOf(a, c)
            14 -> minOf(a, c)
            else -> 0
        }
        if (r >= 0xFF) r = 0xFF
        return r and 0xFF
    }

    // MARK: Colour sources (per LED)

    private fun lerp(a: RGB, b: RGB, tIn: Float): RGB {
        val t = Num.clamp01(tIn)
        fun ch(x: Int, y: Int): Int = (Num.f2u(Num.fma32(x.toFloat(), (y - x).toFloat(), t)) and 0xFF).toInt()
        return RGB(ch(a.r, b.r), ch(a.g, b.g), ch(a.b, b.b))
    }

    private fun rgbAt(a: Long): RGB = RGB(rd(a), rd(u32(a + 1)), rd(u32(a + 2)))

    /** Address of gradient entry i (index wrapped by the count, as the step lookup does). */
    private fun gradEntry(desc: Long, index: Int): Long {
        val n = rd(desc); val data = rd32(desc + 4); val kind = Num.sx8(rd(desc + 8))
        var i = index
        if (n != 0) i %= n
        i = i and 0xFF
        if (kind < 0) return addr(L.romPalette, 3 * rd(addr(data, i)))
        return addr(data, 3 * i)
    }

    /** Address of gradient entry i, no wrapping (smooth lookup). */
    private fun gradEntryRaw(desc: Long, i: Int): Long {
        val data = rd32(desc + 4); val kind = Num.sx8(rd(desc + 8))
        if (kind < 0) return addr(L.romPalette, 3 * rd(addr(data, i)))
        return addr(data, 3 * i)
    }

    private fun gradient(desc: Long, x: Int, smooth: Boolean): RGB {
        val n = rd(desc)
        if (!smooth) return rgbAt(gradEntry(desc, (n * x) shr 8))
        val s = (n.toFloat() * x.toFloat()) * 0.00390625f
        var i = Num.f2s(s)
        val frac = s - i.toFloat()
        if (n != 0) i %= n
        val j = if (n != 0) (i + 1) % n else 0
        val a = gradEntryRaw(desc, i); val b = gradEntryRaw(desc, j)
        fun ch(k: Long): Int {
            val xx = rd(a + k); val yy = rd(b + k)
            return (Num.f2u(Num.fma32(xx.toFloat(), (yy - xx).toFloat(), frac)) and 0xFF).toInt()
        }
        return RGB(ch(0), ch(1), ch(2))
    }

    private fun gradDescriptor(sel: Int): Long {
        if (sel == 0x7F) return L.gradC
        if (sel == 0xFF) return L.gradA
        if (sel == 0xFE) return L.gradB
        if (sel and 0x80 != 0) {
            val k = sel and 0x7F
            return L.romGrads + 12L * (if (k < 0x24) k else 0)
        }
        return L.romDefaultGrad
    }

    /** Colour of source s for the LED at mask position pos, with the recursion guard. */
    private fun resolve(s: Int, pos: Int): RGB {
        var fl = flags
        if (fl and 4 != 0) return RGB.red
        var d = rd(L.resDepth)
        if (d > 9) flags = fl or 0x0C
        wr(L.resDepth, d + 1)
        val c = source(s, pos)
        d = (rd(L.resDepth) - 1) and 0xFF
        wr(L.resDepth, d)
        fl = flags
        if (fl and 4 != 0 && d == 0) flags = fl and 4.inv()
        return c
    }

    private fun source(s: Int, pos: Int): RGB {
        return when {
            s <= 4 -> {                                     // colour slot
                val o = (3 * s + 0x55) and 0xFF
                RGB(operand(p(o)), operand(p(o + 1)), operand(p(o + 2)))
            }
            s <= 9 -> {                                     // indirect, scaled by P38 / P39
                val c = resolve(p((s + 0x10) and 0xFF), pos)
                c.scaled(operand(p(if (s == 5) 0x38 else 0x39)))
            }
            s <= 0x0B -> {                                  // blend of sources 5 and 6 along the strip
                val a = resolve(5, pos); val b = resolve(6, pos)
                var t = (operand(p(0x64)) + operand(p(0x65)) * pos) and 0xFF
                if (s == 0x0B) t = t.inv() and 0xFF
                lerp(a, b, t.toFloat() / 255.0f)
            }
            s <= 0x0F -> {                                  // gradients
                val hi = s > 0x0D
                val base = operand(p(if (hi) 0x4F else 0x4D))
                val step = operand(p(if (hi) 0x50 else 0x4E))
                val x = (step * pos + base) and 0xFF
                gradient(gradDescriptor(p(if (hi) 0x0F else 0x0E)), x, smooth = s and 1 != 0)
            }
            s == 0x10 -> {                                  // chase: one lit slot out of g
                val a = resolve(5, pos); val b = resolve(6, pos)
                val gg = operandNZ(0x66)
                val per = (p(1) * gg) and 0xFFFF
                val x = u32(now - rd32(L.tGen)).toFloat() / per.toFloat()
                val frac = x - Num.f2s(x).toFloat()
                val off = operand(p(0x65))
                val p3 = param(3)
                val cur = (Num.f2u(gg.toFloat() * frac) and 0xFF).toInt()
                val want = if (gg == 0) (((off shr 4) * pos + p3) and 0xFF) else (((off shr 4) * pos + p3) and 0xFF) % gg
                val t: Float = if (cur == want) 255.0f else 0.0f
                lerp(b, a, t / 255.0f)
            }
            s == 0x11 -> RGB.black
            s == 0x12 -> twinkle(pos)
            s == 0x13 -> shimmer(pos)
            else -> RGB.red
        }
    }

    private fun twinkle(pos: Int): RGB {
        val g = operandNZ(0x66)
        val d = (g.toDouble() / 255.0 + 1.0) * 0.5
        val decay: Float = if (d > 1.0) 1.0f else d.toFloat()
        val chance = operandNZ(0x65)
        val stAddr = addr(L.twkState, pos); val lvlAddr = addr(L.twkLevel, 4 * pos)
        val st = rd(stAddr)
        if (rdf(lvlAddr).toDouble() < 0.05 && st == 0) {
            if (rmod(0x80) < chance) { wr(stAddr, 0xFF); wrf(lvlAddr, 1.0f) }
        } else {
            val c = (st - 1) and 0xFF
            if (c <= 0xFD) wr(stAddr, c)
        }
        val col = resolve((pos + 5) and 0xFF, pos)
        val lvl = rdf(lvlAddr)
        var t = 0.0f
        if (lvl.toDouble() > 0.05) {
            val nl = lvl * decay
            wrf(lvlAddr, nl)
            if (nl.toDouble() < 0.05) wr(stAddr, 5)
            t = lvl
        }
        return lerp(RGB.black, col, t)
    }

    private fun shimmer(pos: Int): RGB {
        val a = resolve(5, pos); val b = resolve(6, pos)
        val g = operandNZ(0x66)
        val amp = (((0xFF - g).toDouble() / 255.0) * 0.1).toFloat()
        val r = rmod(0xFF)
        val th = operandNZ(0x65)
        val dirn: Float = if (r < th) -1.0f else 1.0f
        val stAddr = addr(L.twkState, pos); val lvlAddr = addr(L.twkLevel, 4 * pos)
        if (rd(stAddr) == 0) {
            val fb = operand(p(0x65))
            val v = rmod(50) - 25 + fb
            wrf(lvlAddr, ((v.toLong() and 0xFFFFFFFFL).toDouble() / 255.0).toFloat())   // unsigned on purpose
            wr(stAddr, 1)
        }
        val t = Num.clamp01(Num.fma32(1.0f, dirn, amp) * rdf(lvlAddr))
        wrf(lvlAddr, t)
        return lerp(b, a, t)
    }

    // MARK: Frame output

    private fun stageGet(i: Int): RGB = rgbAt(L.stage + 3L * i)
    private fun stageSet(i: Int, c: RGB) {
        val a = L.stage + 3L * i
        wr(a, c.r); wr(u32(a + 1), c.g); wr(u32(a + 2), c.b)
    }

    /** Copy STAGE to PRE and write the corrected output frame (bright bytes saturate, green curve). */
    private fun commit() {
        for (i in 0 until 15) wr(u32(L.pre + i), rd(u32(L.stage + i)))
        for (i in 0 until 15) {
            var v = rd(u32(L.pre + i))
            if (v > 0xF9) v = 0xFF
            if (i % 3 == 1 && v != 0xFF) v = Tables.greenCurve[v shr 3]
            wr(u32(L.outFrame + i), v)
        }
    }

    private fun arrange(mode: Int) {
        val h = param(0x36)
        val hold = if (h > 0x40) (param(0x36) * 2) and 0xFFFF else 0x80
        commit()
        val nowV = now
        var off = 0
        if (mode == 1) {                                    // rotate
            if (u32(nowV - rd32(L.tRot)) > hold.toLong()) {
                wr32(L.tRot, nowV)
                wr(L.rotPos, (rd(L.rotPos) + 1) % 5)
            }
            off = rd(L.rotPos)
        } else if (mode == 2) {                             // shuffle
            if (nowV == 0L || u32(nowV - rd32(L.tRot)) > hold.toLong()) {
                wr32(L.tRot, nowV)
                for (i in 0 until 5) wr(u32(L.shuf + i), rmod(5))
            }
        }
        for (i in 0 until 5) {
            val src = rd(u32(L.shuf + ((i + off) % 5))) % 5
            stageSet(i, rgbAt(L.pre + 3L * src))
        }
    }

    private fun motionStep() {
        val c = (rd(L.subStep) + 1) and 0xFF
        if (c > 9) { wr(L.subStep, 0); setp(2, p(2) + 1) } else wr(L.subStep, c)
        setp(0, p(0) + 1)
        setp(4, rmod(256))
        serviceWait()
    }

    /** Advance a pending continuation by one motion step, resuming it when it is due. */
    private fun serviceWait() {
        val c = rd(L.waitCount)
        if (c == 0) return
        if (flags and 1 == 0) {
            if (c > 0xFD) {
                if (opCondition(addr(L.cont + 1, rd(L.contPC))) == -1) return
            } else {
                val nn = (c - 1) and 0xFF
                wr(L.waitCount, nn)
                if (nn != 0) return
                resume(); return
            }
        }
        if (rd(L.waitCount) == 0xFF) wr(L.contPC, 0)
        resume()
    }

    private fun resume() {
        flags = flags and 1.inv()
        wr(L.waitCount, 0)
        run(L.cont, rd(L.contPC))
    }

    /** One output frame at the current clock. */
    fun tick() {
        flags = flags and 8.inv()
        val per = p(1)
        val steps = if (per != 0) ((u32(now - rd32(L.tStep)) / per.toLong()) and 0xFF).toInt() else 1
        for (x in 0 until minOf(steps, 10)) {
            wr32(L.tStep, now)
            motionStep()
        }
        val mask = param(0x31)
        val bright = operand(p(0x37))
        var pos = 0
        for (i in 0 until 5) {
            stageSet(i, resolve(p(0x10 + i), pos))
            if ((mask shr (i + 1)) and 1 != 0) pos = (pos + 1) and 0xFF
        }
        if (flags and 8 != 0) {
            stageSet(0, RGB.red)
            commit(); return
        }
        arrange(rd(L.arrange))
        var m = param(0x31) shr 1
        for (i in 0 until 5) {
            stageSet(i, stageGet(i).scaled(if (m and 1 != 0) bright else 0))
            m = m shr 1
        }
        commit()
    }

    /** The output frame as five LEDs, each byte scaled by `ramp` (1.0 = as is). */
    fun outputLeds(ramp: Double): List<BandRGB> {
        fun byte(i: Int): Int {
            val v = rd(u32(L.outFrame + i))
            if (ramp == 1.0) return v
            return (Num.d2u(v.toDouble() * ramp) and 0xFF).toInt()
        }
        return (0 until 5).map { BandRGB(byte(3 * it), byte(3 * it + 1), byte(3 * it + 2)) }
    }

    // MARK: Interpreter

    /** Run the program at `prog` ([len] + bytes) from pc. Returns 0 (finished/stopped),
     *  −2 (aborted through a null program) or −3 (run aborted). */
    private fun run(prog: Long, pc: Int): Int {
        if (runDepth == 0) opsLeft = opBudget
        if (runDepth >= maxRunDepth) return -3
        runDepth += 1
        try {
            val cur = longArrayOf(prog)
            return interpret(cur, pc)
        } finally {
            runDepth -= 1
        }
    }

    /** The dispatch loop. `cur[0]` is the current program pointer; a macro tail call replaces it. */
    private fun interpret(cur: LongArray, startPC: Int): Int {
        var pc = startPC
        while (true) {
            if (cur[0] == 0L) return -2
            val n = rd(cur[0]) and 0x1F
            if (pc >= n) return 0
            opsLeft -= 1
            if (opsLeft < 0) return -3
            val at = addr(cur[0] + 1, pc)
            val op = rd(at)
            val h = Tables.handlerTag(op)
            wr32(L.curHandler, h)
            var r: Int? = null
            val fam = Tables.family(h)
            if (fam != null) {
                r = execute(fam, at)
                if (rd32(L.curHandler) == 0L) r = null
            }
            var res: Int
            res = if (r != null) {
                r
            } else if ((op and 0xF0) == 0xF0 || (op and 0xFE) == 0x44 || (op and 0xFE) == 0x46) {
                opWait(cur[0], pc)
            } else if ((op and 0xF8) == 0x48) {
                opMacro(at, cur)
            } else {
                0
            }
            if (res == 0) res = -1
            if (res == -3) return -3
            val bb = res and 0xFF
            pc = if (bb == 0 || bb == 0xFF) {
                if (cur[0] != 0L) rd(cur[0]) and 0x1F else 0     // stop
            } else if (res == -2) {
                0                                                // restart (tail call)
            } else {
                (pc + bb) and 0xFF
            }
        }
    }

    /** 44/45 wait n steps, 46/47 wait for a condition, Fx wait x steps: arm the continuation, stop. */
    private fun opWait(prog: Long, pc: Int): Int {
        val at = addr(prog + 1, pc)
        val op = rd(at)
        val npc: Int
        if ((op and 0xFE) == 0x44) {
            wr(L.waitCount, operand(rd(at + 1)))
            npc = if (op and 1 != 0) 0 else pc + 2
        } else if ((op and 0xFE) == 0x46) {
            if ((rd(at + 1) and 0xF0) != 0x80) return -1
            wr(L.waitCount, op or 0xFE)
            npc = pc + 1
        } else {
            wr(L.waitCount, op and 0xF)
            npc = pc + 1
        }
        for (i in 0 until 20) wr(u32(L.cont + i), rd(u32(prog + i)))
        wr(L.contPC, npc)
        flags = flags and 1.inv()
        return -1
    }

    /** Address of macro `mid` (user slots first, then the built-in table), 0 when unknown. */
    private fun findMacro(mid: Int): Long {
        if (mid == 0xFF) return 0
        for (k in 0 until 15) {
            val a = L.userMacros + (20L * k + 1)
            if (rd(a) == mid) return a
        }
        var a = L.romMacros
        for (x in 0 until L.romMacroCount) {
            if (rd(a) == mid) return a
            a = addr(a, (rd(a + 1) and 0x1F) + 2)
        }
        return 0
    }

    /** 48/4A call macro: tail position jumps into it, otherwise it runs nested. */
    private fun opMacro(at: Long, cur: LongArray): Int {
        val op = rd(at); val mid = rd(at + 1)
        val size = if (op and 2 != 0) 3 else 2
        val m = findMacro(mid)
        if (op and 1 != 0) return -1
        if (mid == 0xFD) { cur[0] = 0; return -2 }
        if (m == 0L) return -3
        val end = cur[0] + (rd(cur[0]) and 0x1F) + 1
        if (end - at == size.toLong()) {
            cur[0] = m + 1; return -2
        }
        if (run(m + 1, 0) == -2) { cur[0] = 0; return -2 }
        return Num.sx8(size)
    }

    /** 8x compare: bit 3 set = continue when true, clear = continue when false; otherwise stop. */
    private fun opCondition(at: Long): Int {
        val op = rd(at); val kind = op and 7
        val third = if (kind == 4) operand(rd(at + 3)) else 0
        val x = operand(rd(at + 1)); val y = operand(rd(at + 2))
        var size = 3
        val c: Boolean = when (kind) {
            0 -> x == y
            1 -> x < y
            2 -> (x and y) != 0
            3 -> (x or y) != 0
            4 -> { size = 4; x <= y && y <= third }
            else -> false
        }
        if (op and 8 != 0) return if (c) size else -1
        return if (c) -1 else size
    }

    /** Run handler family `fam` on the instruction at `at`. The handler re-reads the opcode byte. */
    private fun execute(fam: Int, at: Long): Int {
        fun A(k: Int): Int = rd(addr(at, k))
        val op = A(0)
        when (fam) {
            0x00 -> return opMisc(op, at)
            0x01 -> {                                       // seed the PRNG, P3 = rand() % 255
                val x = A(1)
                if (x == 0) srand(rand()) else if (x == 0xFF) srand(deviceWord) else srand(operand(x))
                setp(3, rmod(0xFF)); return 2
            }
            0x02 -> { setParam(A(1), param(A(2))); return 3 }
            0x06 -> {
                if (A(1) <= 0x67) setParam(A(1), ((param(A(1)) + A(2)) shr 1) and 0xFF)
                return 3
            }
            0x09 -> { restartClock(0); return 1 }
            0x0A -> {                                       // pick one of n values
                val ctl = A(2); val n = minOf(ctl and 0xF, 8)
                if (A(1) <= 0x66 && ctl and 0xF != 0) {
                    val k = if (ctl and 0x80 != 0) p(3) % n else if (ctl and 0x40 != 0) param(0x32) % n else rmod(n)
                    setParam(A(1), A(3 + (k and 0xFF)))
                }
                return n + 3
            }
            0x0B -> { restartClock(A(1)); return 2 }
            0x0C -> { setp(1, 100); restartClock(A(1)); return 2 }
            0xA0 -> { setp(1, 100); restartClock(op and 0xF); return 1 }
            0x0D -> { randomClock(); return 1 }
            0x0E -> {                                       // one palette colour
                val x = A(1); val f = x shr 5
                if (f == 7) {
                    setp(0x17, 5); setSlotPalette(0, x and 0x1F)
                } else {
                    val idx = f % 5
                    setp(0x10 + idx, idx + 5); setSlotPalette(idx, x and 0x1F)
                }
                return 2
            }
            0x0F -> {                                       // per-LED palette colours
                val f = A(1) shr 5
                for (i in 0 until 5) {
                    setp(0x10 + i, if (f == 2) (if (i == 0) 5 else 6) else i + 5)
                    if (f > i) setSlotPalette(i, A(1 + i) and 0x1F)
                }
                return f + 1
            }
            0x10 -> {
                for (i in 0 until 5) wr(u32(L.shuf + i), A(1 + i) % 5)
                return 6
            }
            0x11 -> return 2                                // haptics only
            0xB0 -> return 1                                // haptics only
            0x14 -> { storeUserMacro(at); return -3 }
            0x12 -> return opGradient(op, at)
            0x13 -> {                                       // five 2-bit-per-channel colours
                resetColours()
                for (i in 0 until 5) {
                    val x = A(1 + i)
                    setSlotFull(i, ((x shr 4) and 3) * 85, ((x shr 2) and 3) * 85, (x and 3) * 85)
                }
                return 6
            }
            0x20 -> {
                if (op == 0x20) flags = flags or 1 else wr(L.waitCount, 0)
                return 1
            }
            0x22 -> {                                       // random parameter value in [lo, hi]
                val tgt = A(1)
                if (tgt <= 0x66) {
                    val lo = A(2)
                    val span = (A(3) + 1 - lo).toLong() and 0xFFFFFFFFL
                    var v = (lo + rmod(span)) and 0xFF
                    if (op == 0x23 && A(4) != 0) v = ((v / A(4)) * A(4)) and 0xFF
                    setParam(tgt, v)
                }
                return if (op == 0x23) 5 else 4
            }
            0x24 -> return opSnapshot(op, at)
            0x2A -> {                                       // tap tempo
                val x = A(1); val cnt = (p(0x2E) + 1) and 0xFF
                setp(0x2E, cnt)
                if (x == cnt) {
                    val dt = u32(now - rd32(L.tapTime))
                    if (dt <= 0xFF) {
                        setp(1, dt.toInt())
                        if (op == 0x2A) restartClock(x)
                    }
                }
                setp(0x2E, x); wr32(L.tapTime, now)
                return 2
            }
            0x2C -> {
                if (op != 0x2D) {                           // save STAGE into P23…31
                    for (i in 0 until 15) wr(addr(L.p, 0x23 + i), rd(u32(L.stage + i)))
                    return 1
                }
                resetColours()                              // restore slots + STAGE from it
                for (i in 0 until 5) {
                    val c = rgbAt(addr(L.p, 0x23 + 3 * i))
                    stageSet(i, c); setSlot(i, c.r shr 1, c.g shr 1, c.b shr 1)
                }
                return 1
            }
            0x2E -> {                                       // add signed delta (2F saturates)
                val d = Num.sx8(A(2))
                var v = Num.sx16(param(A(1)) + d)
                if (op == 0x2F) {
                    if (d < 0 && v < 0) v = 0 else if (v >= 0xFF) v = 0xFF
                }
                setParam(A(1), v and 0xFF); return 3
            }
            0x30 -> { wr(L.arrange, if (op == 0x30) 1 else 2); return 1 }
            0x32 -> {                                       // continue only on a matching device word
                var dev = deviceWord
                val want: Long
                if (op == 0x33) {
                    want = (A(1).toLong() shl 8 or A(2).toLong()); dev = dev and 0xFFFF
                } else {
                    want = (A(1).toLong() shl 24) or (A(2).toLong() shl 16) or (A(3).toLong() shl 8) or A(4).toLong()
                }
                if (dev != want) return -1
                return if (op == 0x33) 3 else 5
            }
            0x50 -> {                                       // macro arguments in / out
                val n = op and 7
                var i = 0
                while (true) {
                    val x = A(1 + i)
                    if (A(0) and 8 != 0) wr(u32(L.args + i), x) else setp(x, rd(u32(L.args + i)))
                    i += 1
                    if (n == i - 1 || i == 8) break
                }
                return Num.sx8(i + 1)
            }
            0x60 -> {                                       // one primary colour in slot 0 or 1
                resetColours()
                setSlot((op shr 3) and 1, if (op and 4 != 0) 0x7F else 0, if (op and 2 != 0) 0x7F else 0, if (op and 1 != 0) 0x7F else 0)
                return 1
            }
            0x80 -> return opCondition(at)
            0xC0 -> {                                       // Dx: P[i+j] = v_j; Cx: P[P[i+j]] = v_j
                val n = op and 0xF
                var dst = A(1)
                if (dst + n + 1 <= 0x67) {
                    var src = 2
                    for (j in 0..n) {
                        if (A(0) and 0x10 != 0) {
                            setp(dst, A(src)); dst += 1; src += 1
                        } else {
                            val ptr = p(dst)
                            if (ptr > 0x66) continue
                            setp(ptr, A(src)); dst += 1; src += 1
                        }
                    }
                }
                return n + 3
            }
            else -> return 0
        }
    }

    private fun opMisc(op: Int, at: Long): Int {
        when (op) {
            0x7A -> { setp(0x31, rd(at + 1)); return 2 }
            0x7B -> { setp(0x36, rd(at + 1)); return 2 }
            0x71 -> setp(0x37, 0x7F)
            0x72 -> setp(0x37, 0)
            0x73 -> setp(0x38, 0x7F)
            0x74 -> setp(0x38, 0)
            0x75 -> setp(0x39, 0x7F)
            0x76 -> setp(0x39, 0)
            0x77, 0x78, 0x79 -> {
                val lay = Tables.layouts[op] ?: IntArray(0)
                for (i in lay.indices) setp(0x10 + i, lay[i])
                setp(0x38, 0x7F); setp(0x39, 0x7F)
            }
            0x7C -> { resetEngine(); randomClock() }
            else -> {}
        }
        return 1
    }

    private fun randomClock() {
        val v = rmod(0xFF) and 0xFF
        setp(1, 100); restartClock(v)
        val j = rmod(5000)
        val t = u32(rd32(L.tStep) - j)
        wr32(L.tStep, t); wr32(L.tGen, t)
    }

    /** 14: store a user macro (key, id, 17 program bytes) in a free or matching slot. */
    private fun storeUserMacro(at: Long) {
        val b2 = rd(at + 2)
        if (b2 and 0x60 == 0) return
        val key = rd(at + 1) and 0x3F; val mid = b2 and 0x7F
        var slot: Long = 0
        for (k in 0 until 15) {
            val s = L.userMacros + 20L * k
            if (rd(s) != 0xFF && rd(s) != key) {
                for (i in 0 until 20) wr(u32(s + i), 0xFF)
            }
            if (slot == 0L && rd(s) == 0xFF) slot = s
            if (rd(s + 1) == mid) slot = s
        }
        if (slot == 0L) return
        wr(slot, key); wr(slot + 1, mid); wr(slot + 2, 0x11)
        for (i in 0 until 17) wr(u32(slot + (3 + i)), rd(u32(at + (3 + i))))
    }

    /** 12 / 28 / 29: load gradient data. */
    private fun opGradient(op: Int, at: Long): Int {
        val n = rd(at + 1) and 0xF
        fun copy(count: Int, ptr: Long) {
            for (i in 0 until count) wr(u32(ptr + i), rd(u32(at + (2 + i))))
        }
        if (op == 0x29) {                                   // A or B: palette indices
            if (n in 1..5) {
                val d = if (rd(at + 1) and 0x10 != 0) L.gradB else L.gradA
                wr(d, n); copy(n, rd32(d + 4))
            }
            return n + 2
        }
        if (op == 0x28) {                                   // C: RGB triples
            if (n in 3..9) {
                wr(L.gradC, n / 3); copy(n, rd32(L.gradC + 4))
            }
            return n + 2
        }
        if (op != 0x12) return -1
        if (n in 1..3) {                                    // C from up to 3 palette colours
            val ptr = rd32(L.gradC + 4)
            for (i in 0 until n) {
                val c = rd(at + (2 + i))
                if (c <= 0x1D) {
                    for (k in 0 until 3) wr(u32(ptr + (3 * i + k)), Tables.palette[3 * c + k])
                }
            }
            wr(L.gradC, n)
        }
        return Num.sx8(n + 2)
    }

    /** 24 / 25 / 26 / 27: reset variants. */
    private fun opSnapshot(op: Int, at: Long): Int {
        when (op) {
            0x25 -> {                                       // freeze the current frame into the slots
                val mask = param(0x31)
                resetEngine()
                for (i in 0 until 5) {
                    val c = stageGet(i)
                    setSlot(i, c.r shr 1, c.g shr 1, c.b shr 1)
                    setp(0x10 + i, if ((mask shr (i + 1)) and 1 != 0) i else 0x11)
                }
            }
            0x24 -> {
                resetEngine()
                setp(0x10, 5); setp(0x55, 0); setp(0x56, 0); setp(0x57, 0)
            }
            0x26 -> {
                loadDefaults()
                setp(0x10, 5); setp(0x55, 0); setp(0x56, 0); setp(0x57, 0)
            }
            0x27 -> {
                if (rd(at + 1) == 6 && rd(at + 2) == 4 && rd(at + 3) == 0x86) engineInit()
            }
            else -> {}
        }
        return 1
    }

    // MARK: Program load

    /** P[0…0x66] as stored. */
    fun parameterFile(): IntArray = IntArray(0x67) { rd(addr(L.p, it)) }

    /** Write the program into its slot and run it once; false when the band ignores it. */
    fun load(prog: IntArray): Boolean {
        val n = prog.size
        wr32(L.loadTime, 0)
        wr(L.prog, (rd(L.prog) and 0xE0) or (n and 0x1F))
        for (i in prog.indices) wr(u32(L.prog + (1 + i)), prog[i])   // may overrun the slot
        wr32(L.curProg, L.prog)
        wr32(L.now, rd32(L.loadTime))
        if (rd(L.prog) and 0x1F == 0) return false
        resetEngine()
        val r = run(L.prog, 0)
        wr32(L.curProg, 0)
        return (r ushr 7) and 1 == 0
    }

    companion object {
        private const val maxRunDepth = 64
        private const val opBudget = 200_000
    }
}
