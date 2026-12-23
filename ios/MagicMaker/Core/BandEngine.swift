import Foundation

// BandEngine — the MagicBand+ E9 light engine, modelled from its observed behaviour.
//
// Given the value bytes of an E9 effect record it returns the frames the band plays:
//   main  30 frames of `step` ms,
//   fade  9 or 10 frames ramping the last image to black,
// or nil when the band ignores the body.
//
// The engine is a small virtual machine. It works on one byte-addressed workspace (the band's RAM
// window, kept at the band's own addresses so that pointers stored in it keep working), a read-only
// table area (macros, gradients, palette), a 64-bit newlib PRNG and three float oscillator memories.
// Several opcodes index past the structure they target (8-bit parameter indices, continuations that
// run past their 20-byte copy, …); the workspace layout reproduces that exactly. Reads outside the
// workspace and the table area return 0; writes outside the workspace are dropped.
//
// Numeric rules (needed for bit exactness): float32 wherever the band uses its FPU, one rounding for
// fused multiply-adds (`Float.addingProduct`), Double where the band uses double maths, truncating
// and saturating float→int conversions, and explicitly wrapping 8/32/64-bit integer arithmetic.
//
// Every render builds a fresh machine: there is no shared mutable state, so renders are independent,
// deterministic and safe to run concurrently. Pure Swift + Foundation (iOS, watchOS, Linux).
// Specification: docs/BAND_ENGINE.md. Checked in CI against 8,241 effects run on the band firmware
// under emulation (ios/BandFrameCheck).

enum BandEngine {
    /// The on-screen colour of a 5-bit palette index, exactly as a solid of that index renders
    /// (raw palette through the band's colour correction), or nil for the special indices that have
    /// no fixed colour: 0x1D off, 0x1E the band's own colour, 0x1F random, and anything above 0x1D.
    static func paletteColour(_ index: Int) -> BandRGB? {
        guard index >= 0 && index <= 0x1C, (index + 1) * 3 <= Tables.palette.count else { return nil }
        func clamp(_ v: UInt8) -> Int { v > 0xF9 ? 0xFF : Int(v) }
        let r = clamp(Tables.palette[index * 3])
        var g = clamp(Tables.palette[index * 3 + 1])
        let b = clamp(Tables.palette[index * 3 + 2])
        if g != 0xFF { g = Int(Tables.greenCurve[g >> 3]) }
        return BandRGB(r: UInt8(r), g: UInt8(g), b: UInt8(b))
    }

    /// The colour palette index `index` MEANS (before the LED green correction) — what to show on a
    /// screen and in labels. nil for the special indices, as `paletteColour`.
    static func paletteIntended(_ index: Int) -> BandRGB? {
        guard index >= 0 && index <= 0x1C, (index + 1) * 3 <= Tables.palette.count else { return nil }
        return BandRGB(r: Tables.palette[index * 3], g: Tables.palette[index * 3 + 1], b: Tables.palette[index * 3 + 2])
    }

    /// The engine's parameter file P[0…0x66] (raw bytes) right after the program of an E9 body has
    /// run, or nil when the band ignores the body. Compared with `defaultParameters` it says exactly
    /// what the program set up.
    static func parameters(body: [UInt8]) -> [Int]? {
        guard body.count >= 3, body.count - 2 <= 28 else { return nil }
        let m = BandMachine()
        guard m.load(Array(body[2...])) else { return nil }
        return m.parameterFile()
    }

    /// The parameter file of an engine that has run nothing (a program of one no-op).
    static let defaultParameters: [Int] = {
        let m = BandMachine()
        _ = m.load([0x70])
        return m.parameterFile()
    }()

    /// The bytes of built-in effect `id` (0x80…0xB9), or nil.
    static func builtInProgram(_ id: Int) -> [UInt8]? {
        for m in Tables.macros.split(separator: " ") {
            let b = Tables.hex(String(m))
            if b.count >= 2 && Int(b[0]) == id { return Array(b[2...]) }
        }
        return nil
    }

    /// Built-in gradient `k` (selector 0x80 | k) as palette indices, or nil.
    static func builtInGradient(_ k: Int) -> [Int]? {
        let list = Tables.gradients.split(separator: " ")
        guard k >= 0 && k < list.count else { return nil }
        return Tables.hex(String(list[k])).map { Int($0) }
    }

    static var builtInGradientCount: Int { Tables.gradients.split(separator: " ").count }

    /// Effects assumed to be stored on the band (by an earlier `14` packet): every engine run
    /// starts with them in the band's stored-effect slots.
    private static let storedLock: NSLock = NSLock()
    private static var storedList: [(key: Int, id: Int, bytes: [UInt8])] = []
    static func storedEffects() -> [(key: Int, id: Int, bytes: [UInt8])] {
        storedLock.lock(); defer { storedLock.unlock() }
        return storedList
    }
    static func setStoredEffects(_ list: [(key: Int, id: Int, bytes: [UInt8])]) {
        storedLock.lock(); storedList = list; storedLock.unlock()
    }

    /// The frames the band plays for an E9 body, or nil when the band ignores it.
    static func render(body: [UInt8]) -> (main: [BandFrame], fade: [BandFrame])? {
        guard let r = renderTracked(body: body) else { return nil }
        return (r.main, r.fade)
    }

    /// True when the frames for `body` come out the same on every band and every run: the
    /// program never used a random number from an unseeded generator, the seed byte, the random
    /// byte or distance position it didn't set itself, the band's own colour, its identity word,
    /// tap tempo, or an effect stored on the band. Nil when the band ignores the body.
    static func sameOnEveryBand(body: [UInt8]) -> Bool? {
        guard let r = renderTracked(body: body) else { return nil }
        return !r.varies
    }

    private static func renderTracked(body: [UInt8]) -> (main: [BandFrame], fade: [BandFrame], varies: Bool)? {
        guard body.count >= 2 else { return nil }
        let b0 = Int(body[0]), b1 = Int(body[1])
        let program = Array(body[2...])
        guard !program.isEmpty, program.count <= 28 else { return nil }

        let step = min(max(b1 == 0 ? 100 : stepUnitsMs[b1 >> 6], 20), 1000)
        let fadeMs = b1 == 0 ? 0 : holdUnitsMs[(b1 >> 4) & 3]
        var head = holdUnitsMs[b0 >> 6]

        let m = BandMachine()
        guard m.load(program) else { return nil }

        var main: [BandFrame] = []
        main.reserveCapacity(30)
        for k in 0..<30 {
            m.wr32(Layout.now, UInt32(k * step))
            m.tick()
            main.append(BandFrame(durationMs: step, leds: m.outputLeds(ramp: 1.0)))
        }

        // Fade-out. Without a hold the animation keeps running while it ramps down.
        var t = 30 * step
        let black = fadeMs == 0 && head == 0
        if black { head = 20 }
        let cut = fadeMs == 0                     // no fade time: first frame holds, the rest are dark
        let n = head != 0 ? 9 : 10
        let unit = Int(Num.d2u(Double(fadeMs) / Double(n)))
        var fade: [BandFrame] = []
        fade.reserveCapacity(n)
        for k in 0..<n {
            if head == 0 {
                m.wr32(Layout.now, UInt32(truncatingIfNeeded: t))
                m.tick()
            }
            var ramp = 1.0 - Double(k) / Double(n - 1)
            if cut && k != 0 { ramp = 0.0 }
            let leds = black ? Array(repeating: BandRGB(r: 0, g: 0, b: 0), count: 5) : m.outputLeds(ramp: ramp)
            let dur: Int
            if 1 <= head && head <= 4999 && k == 0 { dur = head } else { dur = k >= n - 1 ? 200 : unit }
            fade.append(BandFrame(durationMs: dur, leds: leds))
            t += dur
        }
        return (main, fade, m.varies)
    }

    private static let stepUnitsMs = [50, 100, 250, 500]
    private static let holdUnitsMs = [0, 500, 1000, 2000]
}

// MARK: - Workspace layout (the band's own addresses)

private enum Layout {
    static let ramLo: UInt32      = 0x2001_3C00
    static let ramHi: UInt32      = 0x2001_4040
    static let prog: UInt32       = 0x2001_3CA2   // received program: [len] + bytes (22-byte slot)
    static let loadTime: UInt32   = 0x2001_3CB8
    static let outFrame: UInt32   = 0x2001_3CBC   // corrected 5-LED frame (15 bytes)
    static let now: UInt32        = 0x2001_3CCC   // simulated clock (ms)
    static let curProg: UInt32    = 0x2001_3CD0
    static let twkLevel: UInt32   = 0x2001_3DFC   // 5 × float twinkle/shimmer level
    static let twkState: UInt32   = 0x2001_3E10   // 5 × byte twinkle state
    static let rotPos: UInt32     = 0x2001_3E15
    static let resDepth: UInt32   = 0x2001_3E16   // colour-source recursion depth
    static let waitCount: UInt32  = 0x2001_3E17   // continuation wait (steps) / 0xFE,0xFF = condition
    static let cont: UInt32       = 0x2001_3E18   // 20-byte copy of the waiting program
    static let contPC: UInt32     = 0x2001_3E2C
    static let curHandler: UInt32 = 0x2001_3E30   // identity of the handler being executed
    static let tRot: UInt32       = 0x2001_3E34
    static let tGen: UInt32       = 0x2001_3E38   // oscillator / sequence time base
    static let tStep: UInt32      = 0x2001_3E3C   // time of the last motion step
    static let pre: UInt32        = 0x2001_3E40   // pre-arrangement frame copy (15 bytes)
    static let shuf: UInt32       = 0x2001_3E4F   // 5-entry LED arrangement table
    static let arrange: UInt32    = 0x2001_3E54   // 0 none, 1 rotate, 2 shuffle
    static let flags: UInt32      = 0x2001_3E55   // b0 resume now, b1 param overflow, b2 colour overflow, b3 error frame
    static let args: UInt32       = 0x2001_3E56   // 8 macro argument bytes
    static let subStep: UInt32    = 0x2001_3E5E
    static let p: UInt32          = 0x2001_3E5F   // parameter file P[0…0x66]
    static let userMacros: UInt32 = 0x2001_3EC6   // 15 × 20-byte user macro slots
    static let pDepth: UInt32     = 0x2001_3FF2   // parameter recursion depth
    static let stage: UInt32      = 0x2001_3FF3   // working 5-LED frame (15 bytes)
    static let gradA: UInt32      = 0x2001_4004   // gradient descriptors {count u8, data ptr u32, kind s8}
    static let gradB: UInt32      = 0x2001_4010
    static let gradC: UInt32      = 0x2001_401C
    static let tapTime: UInt32    = 0x2001_4028

    // Read-only table area.
    static let romMacros: UInt32       = 0x000B_E59C
    static let romPalette: UInt32      = 0x000B_E827
    static let romGrads: UInt32        = 0x000B_E884   // 36 descriptors, 12 bytes each
    static let romDefaultGrad: UInt32  = 0x000B_EA34   // the 30-colour palette as a gradient
    static let romEnd: UInt32          = 0x000B_EA40
    static let romMacroCount = 0x3A
}

// MARK: - Constant tables

private enum Tables {
    /// 30-entry base palette (RGB), indices 0x00…0x1D.
    static let palette: [UInt8] = hex(
        "64c8ff4489ff1050fd2800ff0000ffb74dffd799ff6009e3af00fff361f3c336c3c10bc1ff00e8ff00c8ff"
        + "000aff8205ffa020ff8c05ffff00ff6400ff3200ff000000ffff32ffc800c87800ff006eff00e6e6ffffffff000000")

    /// Green-channel correction curve, indexed by g >> 3.
    static let greenCurve: [UInt8] = hex("00010102030507090c1014181d232930373f47505a646f7a8693a0aebdccdced")

    /// Built-in macros: [id][len][bytes…], stored back to back (ids 0x80…0xB9).
    static let macros: String =
        "80092c2d50025988c048a2 8107500259880c48a2 8209d4100a0b0b0b0b5064 8309785038d04cb8d039fa "
        + "840578d1150d0f 850578d1150c0e 8606d10efffe4885 87064896d10effff 8809d04df0d13d060b48a0 "
        + "8909d04df0d13d060b48a1 8a07553d3e41424647 8b07523d3e4bd037f0 8c085042d037f2d04107 "
        + "8d095047d0460758f44883 8e06513d3ed037f0 8f085804488c5801488d 90080f525d48a5516566 "
        + "910b4896d00e8b504758044898 92070d0efc58044898 9308a05b04885500489d 9408533234352ec02ef7 "
        + "9508533234352ec02efd 9609d04df4d146060b48a0 9709d04df4d146060b48a1 98085042d037f2d04108 "
        + "990925a0d13dc680d037f0 9a08a0d13d8680d037f0 9b09489cd04514d1150c0e 9c0e264884d04505d04ff259060f48a3 "
        + "9d05d037e848a4 9e0c53510a2829d138e8fad04ce8 9f075b0210e32a489e a00877d4150c0c0c0c0c "
        + "a10877d4150d0d0d0d0d a208a0520b2a52d037eb a309513d3e514142514647 a40553510a2829 "
        + "a50bd4101010101010d1651704 a6054896514e0e a7054897514e0e a80848a5d1150c01500e "
        + "a90848a5d1150d01500e aa0948a5d1150c0e510e0f ab09d00c04545324252627 ac0b504e4897d00e80224d00ff "
        + "ad0a50105011501250135014 ae07516566581248ad af07516566581348ad b00b4897d00e80d04708d04e14 "
        + "b1020ef5 b2020ef9 b3020ee4 b4020ef6 b5020eed b6020ef2 b7020ee8 b8020ef4 b9020efc"

    /// Built-in gradients (palette indices), selector 0x80|k, and where each list sits.
    static let gradients: String =
        "15141219170408 0a05060e 040214 151d0d1d041d191d141d 0f131011 1514121916040d 151c04 191c15 0c17 "
        + "08070605 140d15 151612 15041d1d 1c161d1d 0d151d1d 14040d 151904 0d1604 0d1215 0d1412 0d0613 0e0314 "
        + "121408 031606 080d04 161904 040106 140d 0e12 0d12 1404 150d 0416 0815 0d03 1708"
    static let gradientAt: [UInt32] = [
        0xbe807, 0xbe7c6, 0xbe81d, 0xbe7ca, 0xbe7b4, 0xbe7f7, 0xbe817, 0xbe7d4, 0xbe7f5, 0xbe803, 0xbe7f0,
        0xbe812, 0xbe80e, 0xbe820, 0xbe7e2, 0xbe7eb, 0xbe81a, 0xbe7d7, 0xbe7e6, 0xbe7df, 0xbe7dc, 0xbe7b8,
        0xbe824, 0xbe7c3, 0xbe7fe, 0xbe7c0, 0xbe7bd, 0xbe7f3, 0xbe7bb, 0xbe7e9, 0xbe7ee, 0xbe815, 0xbe7b2,
        0xbe801, 0xbe7da, 0xbe7b0]

    /// The read-only table area, built once (immutable) from the lists above.
    static let rom: [UInt8] = {
        var rom = [UInt8](repeating: 0, count: Int(Layout.romEnd - Layout.romMacros))
        func put(_ a: UInt32, _ bytes: [UInt8]) {
            for (i, b) in bytes.enumerated() { rom[Int(a - Layout.romMacros) + i] = b }
        }
        func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } }
        put(Layout.romMacros, hex(macros))
        let grads = gradients.split(separator: " ").map { hex(String($0)) }
        for (loc, g) in zip(gradientAt, grads) { put(loc, g) }
        put(Layout.romPalette, palette)
        for (k, (loc, g)) in zip(gradientAt, grads).enumerated() {
            put(Layout.romGrads + 12 * UInt32(k), le32(UInt32(g.count)) + le32(loc) + le32(0x80 + UInt32(k)))
        }
        put(Layout.romDefaultGrad, le32(30) + le32(Layout.romPalette) + le32(0))
        return rom
    }()

    /// Handler identity of each opcode family. The engine keeps "the handler of the opcode being
    /// executed" in a workspace word; a continuation that runs past its 20-byte buffer reads that
    /// word as program bytes, so the identities are kept.
    static let handlersA: [UInt32] = [0x5ea31, 0x5d6b9, 0x5daff, 0, 0, 0, 0x5db15, 0, 0, 0x5e311, 0x5db35,
                                      0x5e305, 0x5e379, 0x5e395, 0x5d0f1, 0x5d129, 0x5ce19, 0x5cf1d,
                                      0x5e2a1, 0x5e865, 0x5cf85]                                // ops 00…14
    static let handlersB: [UInt32] = [0x5cef9, 0x5d1a5, 0x5ebb5, 0x5ebb5, 0x5e2a1, 0x5e31d, 0x5e7d1,
                                      0x5dac9, 0x5ce41, 0x5cf47] + handlersA                    // ops 20…34, pairs
    static let handlersC: [UInt32] = [0x5ceb5, 0x5e7a9, 0x5ea31, 0x5d625, 0, 0x5e385, 0x5cf37, 0x5ce59,
                                      0x5ce59]                                                  // ops 50…DF, rows

    static func handlerTag(_ op: Int) -> UInt32 {
        if op <= 0x14 { return handlersA[op] }
        if op >= 0x20 && op <= 0x34 { return handlersB[(op - 0x20) >> 1] }
        if op >= 0x50 && op <= 0xDF { return handlersC[(op - 0x50) >> 4] }
        return 0
    }

    /// Handler identity → representative opcode of the family it implements (nil: not a handler).
    static func family(_ tag: UInt32) -> Int? {
        switch tag {
        case 0x5ea31: return 0x00
        case 0x5d6b9: return 0x01
        case 0x5daff: return 0x02
        case 0x5db15: return 0x06
        case 0x5e311: return 0x09
        case 0x5db35: return 0x0A
        case 0x5e305: return 0x0B
        case 0x5e379: return 0x0C
        case 0x5e395: return 0x0D
        case 0x5d0f1: return 0x0E
        case 0x5d129: return 0x0F
        case 0x5ce19: return 0x10
        case 0x5cf1d: return 0x11
        case 0x5e2a1: return 0x12
        case 0x5e865: return 0x13
        case 0x5cf85: return 0x14
        case 0x5cef9: return 0x20
        case 0x5d1a5: return 0x22
        case 0x5ebb5: return 0x24
        case 0x5e31d: return 0x2A
        case 0x5e7d1: return 0x2C
        case 0x5dac9: return 0x2E
        case 0x5ce41: return 0x30
        case 0x5cf47: return 0x32
        case 0x5ceb5: return 0x50
        case 0x5e7a9: return 0x60
        case 0x5d625: return 0x80
        case 0x5e385: return 0xA0
        case 0x5cf37: return 0xB0
        case 0x5ce59: return 0xC0
        default: return nil
        }
    }

    /// Parameter defaults written by `loadDefaults` (index, value).
    static let defaults: [(Int, Int)] = [
        (0x0e, 0x80), (0x0f, 0x80), (0x3d, 6), (0x4f, 0xf0), (0x4d, 0xf0), (0x39, 0x7f), (0x38, 0x7f),
        (0x37, 0x7f), (0x3e, 10), (0x40, 0x7f), (0x44, 0x7f), (0x47, 10), (0x49, 0x7f), (0x51, 10),
        (0x53, 10), (0x41, 5), (0x45, 0x20), (0x06, 0x28), (0x07, 0x2a), (0x09, 0x28), (0x0a, 0x10),
        (0x64, 0), (0x4b, 0x40), (0x3f, 0), (0x42, 0x14), (0x43, 0), (0x46, 2), (0x48, 0), (0x4a, 0x40),
        (0x52, 0x14), (0x54, 0x14), (0x08, 0x24), (0x0b, 0x10), (0x0c, 4), (0x35, 0x0f)]

    /// LED source layouts of ops 77/78/79.
    static let layouts: [Int: [Int]] = [0x77: [5, 6, 7, 8, 9], 0x78: [5, 6, 6, 6, 6], 0x79: [0x11, 6, 5, 5, 6]]

    /// Sine approximation constants (float32 bit patterns).
    static let sineA = Float(bitPattern: 0x37ee_c494)
    static let sineB = Float(bitPattern: 0x4358_d502)
    static let sineC = Float(bitPattern: 0x318a_8958)
    static let sineD = Float(bitPattern: 0xbb49_af4b)

    static func hex(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        var hi: UInt8? = nil
        for ch in s.utf8 {
            let v: UInt8
            switch ch {
            case 0x30...0x39: v = ch - 0x30
            case 0x61...0x66: v = ch - 0x61 + 10
            case 0x41...0x46: v = ch - 0x41 + 10
            default: continue
            }
            if let h = hi { out.append(h << 4 | v); hi = nil } else { hi = v }
        }
        return out
    }
}

// MARK: - Numeric helpers

private enum Num {
    /// float → uint32, toward zero, saturating (NaN and negatives → 0).
    static func f2u(_ x: Double) -> UInt32 {
        if x.isNaN || x <= 0 { return 0 }
        if x >= 4_294_967_296.0 { return 0xFFFF_FFFF }
        return UInt32(x)
    }
    static func f2u(_ x: Float) -> UInt32 { f2u(Double(x)) }

    /// float → int32, toward zero, saturating (NaN → 0).
    static func f2s(_ x: Double) -> Int {
        if x.isNaN { return 0 }
        if x >= 2_147_483_648.0 { return Int(Int32.max) }
        if x <= -2_147_483_648.0 { return Int(Int32.min) }
        return Int(Int32(x))
    }
    static func f2s(_ x: Float) -> Int { f2s(Double(x)) }

    /// double → uint32 (the library conversion).
    static func d2u(_ x: Double) -> UInt32 {
        if x.isNaN || x < 0 { return 0 }
        if x >= 4_294_967_296.0 { return 0xFFFF_FFFF }
        return UInt32(x)
    }

    /// a + b·c with a single float32 rounding. An exact zero comes out as +0 (as exact rational
    /// arithmetic would give), also for (−0) + (−0)·c.
    static func fma32(_ a: Float, _ b: Float, _ c: Float) -> Float {
        if a == 0 && ((b == 0 && c.isFinite) || (c == 0 && b.isFinite)) { return 0 }
        return a.addingProduct(b, c)
    }

    static func sx16(_ v: Int) -> Int { Int(Int16(truncatingIfNeeded: v)) }
    static func sx8(_ v: Int) -> Int { Int(Int8(truncatingIfNeeded: v)) }

    /// Clamp to [0, 1]; NaN passes through.
    static func clamp01(_ t: Float) -> Float { t > 1.0 ? 1.0 : (t < 0.0 ? 0.0 : t) }
}

/// An RGB triple as the engine computes it (plain integers, not yet byte-clamped).
private struct RGB {
    var r: Int, g: Int, b: Int
    static let black = RGB(r: 0, g: 0, b: 0)
    static let red = RGB(r: 0xFF, g: 0, b: 0)
    subscript(k: Int) -> Int { k == 0 ? r : (k == 1 ? g : b) }
    func scaled(_ s: Int) -> RGB { RGB(r: (r * s) >> 8, g: (g * s) >> 8, b: (b * s) >> 8) }
}

// MARK: - The machine

private final class BandMachine {
    private typealias L = Layout

    private var ram = [UInt8](repeating: 0, count: Int(Layout.ramHi - Layout.ramLo))
    private var osc: [Float] = [0, 0, 0]      // last oscillator outputs (random-walk memory)
    private var rng: UInt64 = 1               // newlib rand() state

    /// Set once the frames depend on something that differs between bands or runs (see
    /// BandEngine.sameOnEveryBand). Tracking only; it never changes what the machine does.
    private(set) var varies = false
    private var rngKnown = true               // generator state follows from the program alone
    private var seedKnown = true              // P3 (seed byte)
    private var randKnown = true              // P4 (random byte, redrawn every step)
    private var distKnown = true              // P32 (distance position)
    private var quietRand = false

    /// Guards that keep pathological programs (self-recursive user macros, tail-call cycles) from
    /// exhausting the stack or looping forever; the reference model never terminates on those.
    private var runDepth = 0
    private var opsLeft = 0
    private static let maxRunDepth = 64
    private static let opBudget = 200_000

    init() {
        engineInit()
        rngKnown = false; seedKnown = false; randKnown = false; distKnown = false
        // Effects the app has stored on the band (opcode 14) are there for a call to find.
        for (n, e) in BandEngine.storedEffects().prefix(15).enumerated() {
            let slot: UInt32 = L.userMacros &+ UInt32(20 * n)
            wr(slot, e.key & 0x3F); wr(slot &+ 1, e.id & 0x7F); wr(slot &+ 2, 0x11)
            for i in 0..<17 { wr(slot &+ UInt32(3 + i), i < e.bytes.count ? Int(e.bytes[i]) : 0) }
        }
    }

    // MARK: Memory

    @inline(__always) private func addr(_ base: UInt32, _ off: Int) -> UInt32 {
        base &+ UInt32(truncatingIfNeeded: off)
    }

    @inline(__always) func rd(_ a: UInt32) -> Int {
        if a >= L.ramLo && a < L.ramHi { return Int(ram[Int(a &- L.ramLo)]) }
        if a >= L.romMacros && a < L.romEnd { return Int(Tables.rom[Int(a &- L.romMacros)]) }
        return 0
    }
    @inline(__always) func wr(_ a: UInt32, _ v: Int) {
        if a >= L.ramLo && a < L.ramHi { ram[Int(a &- L.ramLo)] = UInt8(truncatingIfNeeded: v) }
    }
    func rd32(_ a: UInt32) -> UInt32 {
        UInt32(rd(a)) | UInt32(rd(a &+ 1)) << 8 | UInt32(rd(a &+ 2)) << 16 | UInt32(rd(a &+ 3)) << 24
    }
    func wr32(_ a: UInt32, _ v: UInt32) {
        for i in 0..<4 { wr(a &+ UInt32(i), Int((v >> (8 * UInt32(i))) & 0xFF)) }
    }
    private func rdf(_ a: UInt32) -> Float { Float(bitPattern: rd32(a)) }
    private func wrf(_ a: UInt32, _ v: Float) { wr32(a, v.bitPattern) }

    @inline(__always) private func p(_ i: Int) -> Int {
        if (i == 3 && !seedKnown) || (i == 4 && !randKnown) || (i == 0x32 && !distKnown) { varies = true }
        return rd(addr(L.p, i))
    }
    @inline(__always) private func setp(_ i: Int, _ v: Int) { wr(addr(L.p, i), v) }
    private var now: UInt32 { rd32(L.now) }
    private var flags: Int {
        get { rd(L.flags) }
        set { wr(L.flags, newValue) }
    }

    // MARK: PRNG (newlib rand: 64-bit LCG, 31-bit output)

    private func rand() -> UInt32 {
        if !rngKnown && !quietRand { varies = true }
        rng = rng &* 0x5851_F42D_4C95_7F2D &+ 1
        return UInt32(truncatingIfNeeded: rng >> 32) & 0x7FFF_FFFF
    }
    private func srand(_ s: UInt32) { rng = UInt64(s) }
    private func srand(_ s: Int) { srand(UInt32(truncatingIfNeeded: s)) }
    /// rand() % m (m == 0 → rand()). The result is < 2^31.
    private func rmod(_ m: UInt32) -> Int {
        let r = rand()
        return Int(m == 0 ? r : r % m)
    }
    private func rmod(_ m: Int) -> Int { rmod(UInt32(truncatingIfNeeded: m)) }

    // MARK: Boot / reset

    private func engineInit() {
        let wasQuiet = quietRand
        quietRand = true
        defer { quietRand = wasQuiet; seedKnown = rngKnown }   // P3 is drawn from the generator below
        for i in 0..<300 { wr(L.userMacros &+ UInt32(i), 0xFF) }
        for i in 0..<0x67 { setp(i, 0) }
        setp(1, 100)
        srand(rand())
        wr(L.subStep, 0); flags = flags & ~0x0E; wr(L.pDepth, 0); wr(L.resDepth, 0)
        setp(3, rmod(256))
        for i in 0x1A..<0x31 { setp(i, 0) }
        // gradient descriptors: C = 3 RGB triples (user), A/B = 5 palette indices each
        wr(L.gradC, 3); wr32(L.gradC &+ 4, L.p &+ 0x1F); wr(L.gradC &+ 8, 0x7F)
        wr(L.gradA, 5); wr32(L.gradA &+ 4, L.p &+ 0x1A); wr(L.gradA &+ 8, 0xFF)
        wr(L.gradB, 5); wr32(L.gradB &+ 4, L.p &+ 0x1F); wr(L.gradB &+ 8, 0xFE)
        for i in 0..<5 { setp(0x1A + i, 0x1D); setp(0x1F + i, 0x1D) }
        resetEngine()
    }

    /// Set the step counter and align the step/oscillator clocks so that `steps` steps have elapsed.
    private func restartClock(_ steps: Int) {
        setp(0, steps)
        let now = self.now
        let back = p(1) * steps
        let t = UInt32(back) < now ? now &- UInt32(back) : now
        wr32(L.tStep, t); wr32(L.tGen, t); wr32(L.tRot, now)
        wr(L.rotPos, 0)
    }

    private func resetEngine() {
        osc = [0.5, 0.5, 0.5]
        for i in 0..<5 { wrf(L.twkLevel &+ UInt32(4 * i), 0.0); wr(L.twkState &+ UInt32(i), 0) }
        wr(L.waitCount, 0)
        flags = flags & ~5
        wr(L.resDepth, 0); wr(L.pDepth, 0)
        restartClock(0)
        for i in 0..<8 { wr(L.args &+ UInt32(i), 0x0C) }
        setp(0x36, 0x20); setp(0x4E, 0); setp(0x50, 0); setp(0x66, 3)
        setp(0x65, 0); setp(0x32, 0); setp(0x4C, 0)
        distKnown = false
        loadDefaults()
    }

    private func resetColours() {
        wr(L.arrange, 0)
        for i in 0..<5 { wr(L.shuf &+ UInt32(i), i) }
        setp(0x31, 0xFC)                                   // mask → constant 0xFF (all LEDs)
        for i in 0..<5 { setp(0x10 + i, 5); setp(0x15 + i, i) }
        for i in 0..<15 { setp(0x55 + i, 0) }
    }

    private func loadDefaults() {
        resetColours()
        for (k, v) in Tables.defaults { setp(k, v) }
    }

    // MARK: Colour slots

    /// Store a colour (already halved) in slot idx and point LED idx at it.
    private func setSlot(_ idx: Int, _ r: Int, _ g: Int, _ b: Int) {
        if idx > 4 { return }
        setp(0x10 + idx, idx + 5)
        setp((3 * idx + 0x55) & 0xFF, r); setp((3 * idx + 0x56) & 0xFF, g); setp((3 * idx + 0x57) & 0xFF, b)
    }
    private func setSlotFull(_ idx: Int, _ r: Int, _ g: Int, _ b: Int) { setSlot(idx, r >> 1, g >> 1, b >> 1) }
    private func setSlotPalette(_ idx: Int, _ colour: Int) {
        var c = colour
        if c == 0x1E { varies = true; return }              // per-device colour: unavailable → unchanged
        if c == 0x1F { c = rmod(0x1C) & 0xFF }
        if c > 0x1D { return }
        let pal = Tables.palette
        setSlotFull(idx, Int(pal[3 * c]), Int(pal[3 * c + 1]), Int(pal[3 * c + 2]))
    }

    // MARK: Parameters

    /// Operand byte: bit 7 → parameter (x & 0x7F), else the literal x·2.
    private func operand(_ x: Int) -> Int {
        if x & 0x80 != 0 { return param(x & 0x7F) }
        return (x << 1) & 0xFE
    }

    /// Operand of P[i], evaluated again when non-zero, 1 when zero.
    private func operandNZ(_ i: Int) -> Int {
        if operand(p(i)) == 0 { return 1 }
        return operand(p(i))
    }

    private func setParam(_ i: Int, _ value: Int) {
        let v = value & 0xFF
        if i == 3 { seedKnown = true } else if i == 4 { randKnown = true } else if i == 0x32 { distKnown = true }
        if i <= 0x30 { setp(i, v) } else if i <= 0x66 { setp(i, v == 1 ? 0xFB : (v == 0xFF ? 0xFC : v >> 1)) }
    }

    private func param(_ i: Int) -> Int {
        var fl = flags
        if fl & 2 != 0 { return 0 }
        var d = rd(L.pDepth)
        if d > 8 { flags = fl | 0x0A }
        wr(L.pDepth, d + 1)
        var v = 0
        switch i {
        case 0x68...0x6F: v = sequenceValue(i)
        case 0x70...0x75: v = oscillatorValue(i)
        case 0x76: v = rmod(256) & 0xFF; setp(4, v)
        case 0x77, 0x7D: v = distanceValue(i)
        case 0x78: v = arithmeticValue()
        case 0x79: v = operand(p(0x4C)) == 0 ? 0xFF : 0
        case 0x7A: v = ~operand(p(0x4C))
        case 0x7B: v = 1
        case 0x7C: v = 0xFF
        case ...0x30: v = p(i)
        case ...0x66: v = operand(p(i))
        default: v = 0
        }
        d = (rd(L.pDepth) - 1) & 0xFF
        wr(L.pDepth, d)
        fl = flags
        if fl & 2 != 0 && d == 0 { flags = fl & ~2 }
        return v & 0xFF
    }

    private func bit(_ base: UInt32, _ idx: Int) -> Bool {
        rd(addr(base, idx >> 3)) & (0x80 >> (idx & 7)) != 0
    }

    /// 0x68…0x6F: time-indexed bit (0x68–6B) / byte (0x6C–6F) sequences; odd ids interpolate.
    private func sequenceValue(_ i: Int) -> Int {
        let k = (i - 0x68) >> 1
        let now = self.now
        let per = p(1) * operand(p(0x51 + k))
        if per == 0 { return 0 }
        let ctl = p(0x0A + k), n = ctl & 0x7F
        if n == 0 { return 0 }
        let dt = now &- rd32(L.tGen)
        let per32 = UInt32(per)
        let ph: UInt32 = (ctl & 0x80 != 0 && dt > per32 - 1) ? per32 - 1 : dt % per32
        let f = (Float(ph) / Float(per)) * Float(n)
        let pos = Num.f2s(f)
        let base = addr(L.p, p(6 + k))
        let cur = i <= 0x6B ? (bit(base, pos & 0xFFFF) ? 0xFF : 0) : rd(addr(base, pos))
        if i & 1 == 0 { return cur }
        if ctl & 0x80 != 0 && pos == n - 1 { return cur }
        let frac = f - Float(pos)
        let nx = (pos &+ 1) % n
        let nv = i <= 0x6B ? (bit(base, nx & 0xFF) ? 0xFF : 0) : rd(addr(base, nx & 0xFF))
        return Int(Num.f2u(Num.fma32(Float(cur), Float(nv - cur), frac)) & 0xFF)
    }

    /// The band's sine: a rational approximation over a 4096-step circle.
    private func sine(_ arg: Int) -> Float {
        var x = Num.sx16(arg), neg = false
        if x > 0x800 { x = Num.sx16(x - 0x800); neg = true }
        if x > 0x400 { x = Num.sx16(0x800 - x) }
        let s = Float(x)
        let den = Num.fma32(Tables.sineB, s, s * Tables.sineA)
        let r = Num.fma32((s - Tables.sineC) / den, s, Tables.sineD)
        return neg ? -r : r
    }

    /// 0x70…0x75: three oscillators (0x70/71, 0x72/73, 0x74/75); 0x71/0x73 give the raw phase.
    private func oscillatorValue(_ i: Int) -> Int {
        let (g, b): (Int, Int) = (i & 0xFE) == 0x72 ? (1, 4) : ((i & 0xFE) == 0x74 ? (2, 9) : (0, 0))
        let mode = p(0x3D + b)
        let m = operand(p(0x3E + b))
        let mul = mode & 0x20 != 0 ? 1 : p(1)
        let per = (m * mul) & 0xFFFF
        let dt = now &- rd32(L.tGen)
        var ph = Float(dt) / Float(per)
        if b != 0 {
            ph = Float(Double(operand(p(0x41 + b))) / 255.0 + Double(ph))
        }
        let cycles = Num.f2s(ph)
        if mode & 0x80 != 0 {
            if !(ph < 1.0) { ph = 1.0 }                     // one-shot: clamp
        } else {
            ph = ph - Float(Num.f2s(ph))                    // repeating: fractional part
        }
        if mode & 0x10 != 0 {                               // duty cycle
            let duty = Float(Double(operand(p(0x4B)) + 1) / 257.0)
            if ph > duty {
                ph = Float((Double(ph - duty) / (1.0 - Double(duty))) * 0.5 + 0.5)
            } else {
                ph = ph / (duty + duty)
            }
        }
        if mode & 0x40 != 0 { ph = 1.0 - ph }               // invert
        if (i & 0xFD) == 0x71 {
            return Int(Num.d2u(Double(ph) * 255.0) & 0xFF)
        }
        switch (mode & 0xF) - 2 {
        case 0, 3:                                          // sine / cosine
            if (mode & 0xF) - 2 == 3 {
                ph = ph + 0.25
                if ph > 1.0 { ph = ph - 1.0 }
            }
            let s = sine(Num.f2s(Double(ph) * 4096.0))
            ph = Float(Double(s) * 0.5 + 0.5)
        case 2:                                             // half-scale sine
            ph = sine(Num.f2s(Double(ph) * 2048.0))
        case 4:                                             // saw
            break
        case 5:                                             // square
            ph = ph < 0.5 ? 1.0 : 0.0
        case 6:                                             // random-slot pulse
            let mm = operandNZ(0x3E + b)
            let p3 = param(3)
            let v = Int(Num.f2u(Float(mm) * ph) & 0xFF)
            let want = mm == 0 ? (p3 >> 4) : (p3 >> 4) % mm
            ph = v == want ? 1.0 : 0.0
        case 7:                                             // triangle
            let d = ph < 0.5 ? Double(ph) : 1.0 - Double(ph)
            ph = Float(d + d)
        case 8:                                             // smooth noise (reseeds the PRNG)
            let lo = cycles & 0xFF
            srand(p(3) + lo)
            rngKnown = seedKnown
            let a = Num.sx16(rmod(1000))
            srand(p(3) + ((lo + 1) & 0xFF))
            let c = Num.sx16(rmod(1000))
            ph = Num.fma32(Float(a), Float(c - a), ph) / 1000.0
        case 9:                                             // random walk
            let stepw = Float(Double(0xFF - p(0x3E + b)) / 255.0 * 0.05)
            let dirn: Float = rmod(100) <= 0x45 ? -1.0 : 1.0
            ph = Num.fma32(osc[g], dirn, stepw)
            if ph > 1.0 { ph = 1.0 } else if ph < 0.0 { ph = 0.0 }
        default:
            ph = 0.0
        }
        let lo = operand(p(0x3F + b)), hi = operand(p(0x40 + b))
        let out = Int(Num.f2u(Num.fma32(Float(lo), Float(hi - lo), ph)) & 0xFF)
        osc[g] = ph
        return out
    }

    /// 0x77 / 0x7D: distance falloff of P32 against P34 over width P35 (linear / sine shaped).
    private func distanceValue(_ i: Int) -> Int {
        var w = Num.sx16(operand(p(0x35)))
        let a = operand(p(0x32)), c = operand(p(0x34))
        if w == 0 { w = 1 }
        let d = abs(a - c)
        let r = d <= w ? w - d : 0
        let q = Float(r) / Float(w)
        if i == 0x77 { return Int(Num.f2u(q * 255.0) & 0xFF) }
        return Int(Num.f2u(sine(Num.f2s(Double(q) * 1024.0)) * 255.0) & 0xFF)
    }

    /// 0x78: arithmetic on P3B, P3C selected by P3A.
    private func arithmeticValue() -> Int {
        let a = operand(p(0x3B)), c = operand(p(0x3C))
        var r: Int
        switch p(0x3A) & 0xF {
        case 0: r = Num.sx16(a * c)
        case 2: r = Num.sx16(a / max(c, 1))
        case 4: r = Num.sx16(a + c)
        case 6: r = max(Num.sx16(a - c), 0)
        case 8: r = Num.sx16(a % max(c, 1))
        case 10: r = Num.sx16((a * c) >> 8)
        case 12: r = max(a, c)
        case 14: r = min(a, c)
        default: r = 0
        }
        if r >= 0xFF { r = 0xFF }
        return r & 0xFF
    }

    // MARK: Colour sources (per LED)

    /// a → b by t (clamped to [0, 1], NaN kept), one fused multiply-add per channel.
    private func lerp(_ a: RGB, _ b: RGB, _ tIn: Float) -> RGB {
        let t = Num.clamp01(tIn)
        func ch(_ x: Int, _ y: Int) -> Int { Int(Num.f2u(Num.fma32(Float(x), Float(y - x), t)) & 0xFF) }
        return RGB(r: ch(a.r, b.r), g: ch(a.g, b.g), b: ch(a.b, b.b))
    }

    private func rgb(at a: UInt32) -> RGB { RGB(r: rd(a), g: rd(a &+ 1), b: rd(a &+ 2)) }

    /// Address of gradient entry i (index wrapped by the count, as the step lookup does).
    private func gradEntry(_ desc: UInt32, _ index: Int) -> UInt32 {
        let n = rd(desc), data = rd32(desc &+ 4), kind = Num.sx8(rd(desc &+ 8))
        var i = index
        if n != 0 { i %= n }
        i &= 0xFF
        if kind < 0 { return addr(L.romPalette, 3 * rd(addr(data, i))) }
        return addr(data, 3 * i)
    }

    /// Address of gradient entry i, no wrapping (smooth lookup).
    private func gradEntryRaw(_ desc: UInt32, _ i: Int) -> UInt32 {
        let data = rd32(desc &+ 4), kind = Num.sx8(rd(desc &+ 8))
        if kind < 0 { return addr(L.romPalette, 3 * rd(addr(data, i))) }
        return addr(data, 3 * i)
    }

    private func gradient(_ desc: UInt32, _ x: Int, smooth: Bool) -> RGB {
        let n = rd(desc)
        if !smooth { return rgb(at: gradEntry(desc, (n * x) >> 8)) }
        let s = (Float(n) * Float(x)) * 0.00390625
        var i = Num.f2s(s)
        let frac = s - Float(i)
        if n != 0 { i = i % n }
        let j = n != 0 ? (i &+ 1) % n : 0
        let a = gradEntryRaw(desc, i), b = gradEntryRaw(desc, j)
        func ch(_ k: UInt32) -> Int {
            let x = rd(a &+ k), y = rd(b &+ k)
            return Int(Num.f2u(Num.fma32(Float(x), Float(y - x), frac)) & 0xFF)
        }
        return RGB(r: ch(0), g: ch(1), b: ch(2))
    }

    private func gradDescriptor(_ sel: Int) -> UInt32 {
        if sel == 0x7F { return L.gradC }
        if sel == 0xFF { return L.gradA }
        if sel == 0xFE { return L.gradB }
        if sel & 0x80 != 0 {
            let k = sel & 0x7F
            return L.romGrads &+ UInt32(12 * (k < 0x24 ? k : 0))
        }
        return L.romDefaultGrad
    }

    /// Colour of source s for the LED at mask position pos, with the recursion guard.
    private func resolve(_ s: Int, _ pos: Int) -> RGB {
        var fl = flags
        if fl & 4 != 0 { return .red }
        var d = rd(L.resDepth)
        if d > 9 { flags = fl | 0x0C }
        wr(L.resDepth, d + 1)
        let c = source(s, pos)
        d = (rd(L.resDepth) - 1) & 0xFF
        wr(L.resDepth, d)
        fl = flags
        if fl & 4 != 0 && d == 0 { flags = fl & ~4 }
        return c
    }

    private func source(_ s: Int, _ pos: Int) -> RGB {
        switch s {
        case ...4:                                          // colour slot
            let o = (3 * s + 0x55) & 0xFF
            let r = operand(p(o)), g = operand(p(o + 1)), b = operand(p(o + 2))
            return RGB(r: r, g: g, b: b)
        case ...9:                                          // indirect, scaled by P38 / P39
            let c = resolve(p((s + 0x10) & 0xFF), pos)
            return c.scaled(operand(p(s == 5 ? 0x38 : 0x39)))
        case ...0x0B:                                       // blend of sources 5 and 6 along the strip
            let a = resolve(5, pos), b = resolve(6, pos)
            var t = (operand(p(0x64)) + operand(p(0x65)) * pos) & 0xFF
            if s == 0x0B { t = ~t & 0xFF }
            return lerp(a, b, Float(t) / 255.0)
        case ...0x0F:                                       // gradients
            let hi = s > 0x0D
            let base = operand(p(hi ? 0x4F : 0x4D))
            let step = operand(p(hi ? 0x50 : 0x4E))
            let x = (step * pos + base) & 0xFF
            return gradient(gradDescriptor(p(hi ? 0x0F : 0x0E)), x, smooth: s & 1 != 0)
        case 0x10:                                          // chase: one lit slot out of g
            let a = resolve(5, pos), b = resolve(6, pos)
            let g = operandNZ(0x66)
            let per = (p(1) * g) & 0xFFFF
            let x = Float(now &- rd32(L.tGen)) / Float(per)
            let frac = x - Float(Num.f2s(x))
            let off = operand(p(0x65))
            let p3 = param(3)
            let cur = Int(Num.f2u(Float(g) * frac) & 0xFF)
            let want = g == 0 ? (((off >> 4) * pos + p3) & 0xFF) : (((off >> 4) * pos + p3) & 0xFF) % g
            let t: Float = cur == want ? 255.0 : 0.0
            return lerp(b, a, t / 255.0)
        case 0x11: return .black
        case 0x12: return twinkle(pos)
        case 0x13: return shimmer(pos)
        default: return .red
        }
    }

    private func twinkle(_ pos: Int) -> RGB {
        let g = operandNZ(0x66)
        let d = (Double(g) / 255.0 + 1.0) * 0.5
        let decay: Float = d > 1.0 ? 1.0 : Float(d)
        let chance = operandNZ(0x65)
        let stAddr = addr(L.twkState, pos), lvlAddr = addr(L.twkLevel, 4 * pos)
        let st = rd(stAddr)
        if Double(rdf(lvlAddr)) < 0.05 && st == 0 {
            if rmod(0x80) < chance { wr(stAddr, 0xFF); wrf(lvlAddr, 1.0) }
        } else {
            let c = (st - 1) & 0xFF
            if c <= 0xFD { wr(stAddr, c) }
        }
        let col = resolve((pos + 5) & 0xFF, pos)
        let lvl = rdf(lvlAddr)
        var t: Float = 0.0
        if Double(lvl) > 0.05 {
            let nl = lvl * decay
            wrf(lvlAddr, nl)
            if Double(nl) < 0.05 { wr(stAddr, 5) }
            t = lvl
        }
        return lerp(.black, col, t)
    }

    private func shimmer(_ pos: Int) -> RGB {
        let a = resolve(5, pos), b = resolve(6, pos)
        let g = operandNZ(0x66)
        let amp = Float(Double(0xFF - g) / 255.0 * 0.1)
        let r = rmod(0xFF)
        let th = operandNZ(0x65)
        let dirn: Float = r < th ? -1.0 : 1.0
        let stAddr = addr(L.twkState, pos), lvlAddr = addr(L.twkLevel, 4 * pos)
        if rd(stAddr) == 0 {
            let fb = operand(p(0x65))
            let v = rmod(50) - 25 + fb
            wrf(lvlAddr, Float(Double(UInt32(truncatingIfNeeded: v)) / 255.0))   // unsigned on purpose
            wr(stAddr, 1)
        }
        let t = Num.clamp01(Num.fma32(1.0, dirn, amp) * rdf(lvlAddr))
        wrf(lvlAddr, t)
        return lerp(b, a, t)
    }

    // MARK: Frame output

    private func stageGet(_ i: Int) -> RGB { rgb(at: L.stage &+ UInt32(3 * i)) }
    private func stageSet(_ i: Int, _ c: RGB) {
        let a = L.stage &+ UInt32(3 * i)
        wr(a, c.r); wr(a &+ 1, c.g); wr(a &+ 2, c.b)
    }

    /// Copy STAGE to PRE and write the corrected output frame (bright bytes saturate, green curve).
    private func commit() {
        for i in 0..<15 { wr(L.pre &+ UInt32(i), rd(L.stage &+ UInt32(i))) }
        for i in 0..<15 {
            var v = rd(L.pre &+ UInt32(i))
            if v > 0xF9 { v = 0xFF }
            if i % 3 == 1 && v != 0xFF { v = Int(Tables.greenCurve[v >> 3]) }
            wr(L.outFrame &+ UInt32(i), v)
        }
    }

    private func arrange(_ mode: Int) {
        let h = param(0x36)
        let hold = h > 0x40 ? (param(0x36) * 2) & 0xFFFF : 0x80
        commit()
        let now = self.now
        var off = 0
        if mode == 1 {                                      // rotate
            if (now &- rd32(L.tRot)) > UInt32(hold) {
                wr32(L.tRot, now)
                wr(L.rotPos, (rd(L.rotPos) + 1) % 5)
            }
            off = rd(L.rotPos)
        } else if mode == 2 {                               // shuffle
            if now == 0 || (now &- rd32(L.tRot)) > UInt32(hold) {
                wr32(L.tRot, now)
                for i in 0..<5 { wr(L.shuf &+ UInt32(i), rmod(5)) }
            }
        }
        for i in 0..<5 {
            let src = rd(L.shuf &+ UInt32((i + off) % 5)) % 5
            stageSet(i, rgb(at: L.pre &+ UInt32(3 * src)))
        }
    }

    private func motionStep() {
        let c = (rd(L.subStep) + 1) & 0xFF
        if c > 9 { wr(L.subStep, 0); setp(2, p(2) + 1) } else { wr(L.subStep, c) }
        setp(0, p(0) + 1)
        quietRand = true
        setp(4, rmod(256))
        quietRand = false
        randKnown = rngKnown
        serviceWait()
    }

    /// Advance a pending continuation by one motion step, resuming it when it is due.
    private func serviceWait() {
        let c = rd(L.waitCount)
        if c == 0 { return }
        if flags & 1 == 0 {
            if c > 0xFD {
                if opCondition(addr(L.cont &+ 1, rd(L.contPC))) == -1 { return }
            } else {
                let n = (c - 1) & 0xFF
                wr(L.waitCount, n)
                if n != 0 { return }
                resume(); return
            }
        }
        if rd(L.waitCount) == 0xFF { wr(L.contPC, 0) }
        resume()
    }

    private func resume() {
        flags = flags & ~1
        wr(L.waitCount, 0)
        _ = run(L.cont, rd(L.contPC))
    }

    /// One output frame at the current clock.
    func tick() {
        flags = flags & ~8
        let per = p(1)
        let steps = per != 0 ? Int(((now &- rd32(L.tStep)) / UInt32(per)) & 0xFF) : 1
        for _ in 0..<min(steps, 10) {
            wr32(L.tStep, now)
            motionStep()
        }
        let mask = param(0x31)
        let bright = operand(p(0x37))
        var pos = 0
        for i in 0..<5 {
            stageSet(i, resolve(p(0x10 + i), pos))
            if (mask >> (i + 1)) & 1 != 0 { pos = (pos + 1) & 0xFF }
        }
        if flags & 8 != 0 {
            stageSet(0, .red)
            commit(); return
        }
        arrange(rd(L.arrange))
        var m = param(0x31) >> 1
        for i in 0..<5 {
            stageSet(i, stageGet(i).scaled(m & 1 != 0 ? bright : 0))
            m >>= 1
        }
        commit()
    }

    /// The output frame as five LEDs, each byte scaled by `ramp` (1.0 = as is).
    func outputLeds(ramp: Double) -> [BandRGB] {
        func byte(_ i: Int) -> UInt8 {
            let v = rd(L.outFrame &+ UInt32(i))
            if ramp == 1.0 { return UInt8(v) }
            return UInt8(Num.d2u(Double(v) * ramp) & 0xFF)
        }
        return (0..<5).map { BandRGB(r: byte(3 * $0), g: byte(3 * $0 + 1), b: byte(3 * $0 + 2)) }
    }

    // MARK: Interpreter

    /// Run the program at `prog` ([len] + bytes) from pc. Returns 0 (finished/stopped),
    /// −2 (aborted through a null program) or −3 (run aborted).
    private func run(_ prog: UInt32, _ pc: Int) -> Int {
        if runDepth == 0 { opsLeft = Self.opBudget }
        if runDepth >= Self.maxRunDepth { return -3 }
        runDepth += 1
        defer { runDepth -= 1 }
        var cur = prog
        return interpret(&cur, pc)
    }

    /// The dispatch loop. `cur` is the current program pointer; a macro tail call replaces it.
    private func interpret(_ cur: inout UInt32, _ startPC: Int) -> Int {
        var pc = startPC
        while true {
            if cur == 0 { return -2 }
            let n = rd(cur) & 0x1F
            if pc >= n { return 0 }
            opsLeft -= 1
            if opsLeft < 0 { return -3 }
            let at = addr(cur &+ 1, pc)
            let op = rd(at)
            let h = Tables.handlerTag(op)
            wr32(L.curHandler, h)
            var r: Int? = nil
            if let fam = Tables.family(h) {
                r = execute(fam, at)
                if rd32(L.curHandler) == 0 { r = nil }
            }
            var res: Int
            if let r = r {
                res = r
            } else if (op & 0xF0) == 0xF0 || (op & 0xFE) == 0x44 || (op & 0xFE) == 0x46 {
                res = opWait(cur, pc)
            } else if (op & 0xF8) == 0x48 {
                res = opMacro(at, &cur)
            } else {
                res = 0
            }
            if res == 0 { res = -1 }
            if res == -3 { return -3 }
            let b = res & 0xFF
            if b == 0 || b == 0xFF {
                pc = cur != 0 ? rd(cur) & 0x1F : 0          // stop
            } else if res == -2 {
                pc = 0                                       // restart (tail call)
            } else {
                pc = (pc + b) & 0xFF
            }
        }
    }

    /// 44/45 wait n steps, 46/47 wait for a condition, Fx wait x steps: arm the continuation, stop.
    private func opWait(_ prog: UInt32, _ pc: Int) -> Int {
        let at = addr(prog &+ 1, pc)
        let op = rd(at)
        let npc: Int
        if (op & 0xFE) == 0x44 {
            wr(L.waitCount, operand(rd(at &+ 1)))
            npc = op & 1 != 0 ? 0 : pc + 2
        } else if (op & 0xFE) == 0x46 {
            if (rd(at &+ 1) & 0xF0) != 0x80 { return -1 }
            wr(L.waitCount, op | 0xFE)
            npc = pc + 1
        } else {
            wr(L.waitCount, op & 0xF)
            npc = pc + 1
        }
        let snap = (0..<20).map { rd(prog &+ UInt32($0)) }
        for (i, v) in snap.enumerated() { wr(L.cont &+ UInt32(i), v) }
        wr(L.contPC, npc)
        flags = flags & ~1
        return -1
    }

    /// Address of macro `mid` (user slots first, then the built-in table), 0 when unknown.
    private func findMacro(_ mid: Int) -> UInt32 {
        if mid == 0xFF { return 0 }
        for k in 0..<15 {
            let a = L.userMacros &+ UInt32(20 * k + 1)
            if rd(a) == mid { varies = true; return a }     // stored on the band: differs per band
        }
        var a = L.romMacros
        for _ in 0..<L.romMacroCount {
            if rd(a) == mid { return a }
            a = addr(a, (rd(a &+ 1) & 0x1F) + 2)
        }
        return 0
    }

    /// 48/4A call macro: tail position jumps into it, otherwise it runs nested.
    private func opMacro(_ at: UInt32, _ cur: inout UInt32) -> Int {
        let op = rd(at), mid = rd(at &+ 1)
        let size = op & 2 != 0 ? 3 : 2
        let m = findMacro(mid)
        if op & 1 != 0 { return -1 }
        if mid == 0xFD { cur = 0; return -2 }
        if m == 0 { return -3 }
        let end = Int64(cur) + Int64(rd(cur) & 0x1F) + 1
        if end - Int64(at) == Int64(size) {
            cur = m &+ 1; return -2
        }
        if run(m &+ 1, 0) == -2 { cur = 0; return -2 }
        return Num.sx8(size)
    }

    /// 8x compare: bit 3 set = continue when true, clear = continue when false; otherwise stop.
    private func opCondition(_ at: UInt32) -> Int {
        let op = rd(at), kind = op & 7
        let third = kind == 4 ? operand(rd(at &+ 3)) : 0
        let x = operand(rd(at &+ 1)), y = operand(rd(at &+ 2))
        var size = 3
        let c: Bool
        switch kind {
        case 0: c = x == y
        case 1: c = x < y
        case 2: c = (x & y) != 0
        case 3: c = (x | y) != 0
        case 4: c = x <= y && y <= third; size = 4
        default: c = false
        }
        if op & 8 != 0 { return c ? size : -1 }
        return c ? -1 : size
    }

    /// Run handler family `fam` on the instruction at `at`. The handler decodes the opcode byte as
    /// it is in memory now (it differs from the dispatch byte only for an instruction that lives in
    /// the current-handler word).
    private func execute(_ fam: Int, _ at: UInt32) -> Int {
        func A(_ k: Int) -> Int { rd(addr(at, k)) }
        let op = A(0)
        switch fam {
        case 0x00:
            return opMisc(op, at)
        case 0x01:                                          // seed the PRNG, P3 = rand() % 255
            let x = A(1)
            if x == 0 { srand(rand()) } else if x == 0xFF { varies = true; srand(deviceWord) } else { srand(operand(x)); rngKnown = true }
            setp(3, rmod(0xFF)); seedKnown = rngKnown; return 2
        case 0x02:
            setParam(A(1), param(A(2))); return 3
        case 0x06:
            if A(1) <= 0x67 { setParam(A(1), ((param(A(1)) + A(2)) >> 1) & 0xFF) }
            return 3
        case 0x09:
            restartClock(0); return 1
        case 0x0A:                                          // pick one of n values
            let ctl = A(2), n = min(ctl & 0xF, 8)
            if A(1) <= 0x66 && ctl & 0xF != 0 {
                let k: Int
                if ctl & 0x80 != 0 { k = p(3) % n } else if ctl & 0x40 != 0 { k = param(0x32) % n } else { k = rmod(n) }
                setParam(A(1), A(3 + (k & 0xFF)))
            }
            return n + 3
        case 0x0B:
            restartClock(A(1)); return 2
        case 0x0C:
            setp(1, 100); restartClock(A(1)); return 2
        case 0xA0:
            setp(1, 100); restartClock(op & 0xF); return 1
        case 0x0D:
            randomClock(); return 1
        case 0x0E:                                          // one palette colour
            let x = A(1), f = x >> 5
            if f == 7 {
                setp(0x17, 5); setSlotPalette(0, x & 0x1F)
            } else {
                let idx = f % 5
                setp(0x10 + idx, idx + 5); setSlotPalette(idx, x & 0x1F)
            }
            return 2
        case 0x0F:                                          // per-LED palette colours
            let f = A(1) >> 5
            for i in 0..<5 {
                setp(0x10 + i, f == 2 ? (i == 0 ? 5 : 6) : i + 5)
                if f > i { setSlotPalette(i, A(1 + i) & 0x1F) }
            }
            return f + 1
        case 0x10:
            for i in 0..<5 { wr(L.shuf &+ UInt32(i), A(1 + i) % 5) }
            return 6
        case 0x11:
            return 2                                        // haptics only
        case 0xB0:
            return 1                                        // haptics only
        case 0x14:
            storeUserMacro(at); return -3
        case 0x12:
            return opGradient(op, at)
        case 0x13:                                          // five 2-bit-per-channel colours
            resetColours()
            for i in 0..<5 {
                let x = A(1 + i)
                setSlotFull(i, ((x >> 4) & 3) * 85, ((x >> 2) & 3) * 85, (x & 3) * 85)
            }
            return 6
        case 0x20:
            if op == 0x20 { flags = flags | 1 } else { wr(L.waitCount, 0) }
            return 1
        case 0x22:                                          // random parameter value in [lo, hi]
            let tgt = A(1)
            if tgt <= 0x66 {
                let lo = A(2)
                let span = UInt32(truncatingIfNeeded: A(3) + 1 - lo)
                var v = (lo &+ rmod(span)) & 0xFF
                if op == 0x23 && A(4) != 0 { v = ((v / A(4)) * A(4)) & 0xFF }
                setParam(tgt, v)
            }
            return op == 0x23 ? 5 : 4
        case 0x24:
            return opSnapshot(op, at)
        case 0x2A:                                          // tap tempo
            varies = true
            let x = A(1), cnt = (p(0x2E) + 1) & 0xFF
            setp(0x2E, cnt)
            if x == cnt {
                let dt = now &- rd32(L.tapTime)
                if dt <= 0xFF {
                    setp(1, Int(dt))
                    if op == 0x2A { restartClock(x) }
                }
            }
            setp(0x2E, x); wr32(L.tapTime, now)
            return 2
        case 0x2C:
            if op != 0x2D {                                 // save STAGE into P23…31
                for i in 0..<15 { wr(addr(L.p, 0x23 + i), rd(L.stage &+ UInt32(i))) }
                return 1
            }
            resetColours()                                  // restore slots + STAGE from it
            for i in 0..<5 {
                let c = rgb(at: addr(L.p, 0x23 + 3 * i))
                stageSet(i, c); setSlot(i, c.r >> 1, c.g >> 1, c.b >> 1)
            }
            return 1
        case 0x2E:                                          // add signed delta (2F saturates)
            let d = Num.sx8(A(2))
            var v = Num.sx16(param(A(1)) + d)
            if op == 0x2F {
                if d < 0 && v < 0 { v = 0 } else if v >= 0xFF { v = 0xFF }
            }
            setParam(A(1), v & 0xFF); return 3
        case 0x30:
            wr(L.arrange, op == 0x30 ? 1 : 2); return 1
        case 0x32:                                          // continue only on a matching device word
            varies = true
            var dev = deviceWord
            let want: UInt32
            if op == 0x33 {
                want = UInt32(A(1) << 8 | A(2)); dev &= 0xFFFF
            } else {
                want = UInt32(A(1)) << 24 | UInt32(A(2)) << 16 | UInt32(A(3)) << 8 | UInt32(A(4))
            }
            if dev != want { return -1 }
            return op == 0x33 ? 3 : 5
        case 0x50:                                          // macro arguments in / out
            let n = op & 7
            var i = 0
            while true {
                let x = A(1 + i)
                if A(0) & 8 != 0 { wr(L.args &+ UInt32(i), x) } else { setp(x, rd(L.args &+ UInt32(i))) }
                i += 1
                if n == i - 1 || i == 8 { break }
            }
            return Num.sx8(i + 1)
        case 0x60:                                          // one primary colour in slot 0 or 1
            resetColours()
            setSlot((op >> 3) & 1, op & 4 != 0 ? 0x7F : 0, op & 2 != 0 ? 0x7F : 0, op & 1 != 0 ? 0x7F : 0)
            return 1
        case 0x80:
            return opCondition(at)
        case 0xC0:                                          // Dx: P[i+j] = v_j; Cx: P[P[i+j]] = v_j
            let n = op & 0xF
            var dst = A(1)
            if dst + n + 1 <= 0x67 {
                var src = 2
                for _ in 0..<(n + 1) {
                    if A(0) & 0x10 != 0 {
                        setp(dst, A(src)); dst += 1; src += 1
                    } else {
                        let ptr = p(dst)
                        if ptr > 0x66 { continue }
                        setp(ptr, A(src)); dst += 1; src += 1
                    }
                }
            }
            return n + 3
        default:
            return 0
        }
    }

    /// Band-specific 32-bit identity word; zero in the reference environment.
    private var deviceWord: UInt32 { 0 }

    private func opMisc(_ op: Int, _ at: UInt32) -> Int {
        switch op {
        case 0x7A: setp(0x31, rd(at &+ 1)); return 2
        case 0x7B: setp(0x36, rd(at &+ 1)); return 2
        case 0x71: setp(0x37, 0x7F)
        case 0x72: setp(0x37, 0)
        case 0x73: setp(0x38, 0x7F)
        case 0x74: setp(0x38, 0)
        case 0x75: setp(0x39, 0x7F)
        case 0x76: setp(0x39, 0)
        case 0x77, 0x78, 0x79:
            for (i, v) in (Tables.layouts[op] ?? []).enumerated() { setp(0x10 + i, v) }
            setp(0x38, 0x7F); setp(0x39, 0x7F)
        case 0x7C: resetEngine(); randomClock()
        default: break
        }
        return 1
    }

    private func randomClock() {
        let v = rmod(0xFF) & 0xFF
        setp(1, 100); restartClock(v)
        let j = rmod(5000)
        let t = rd32(L.tStep) &- UInt32(j)
        wr32(L.tStep, t); wr32(L.tGen, t)
    }

    /// 14: store a user macro (key, id, 17 program bytes) in a free or matching slot.
    private func storeUserMacro(_ at: UInt32) {
        let b2 = rd(at &+ 2)
        if b2 & 0x60 == 0 { return }
        let key = rd(at &+ 1) & 0x3F, mid = b2 & 0x7F
        var slot: UInt32 = 0
        for k in 0..<15 {
            let s = L.userMacros &+ UInt32(20 * k)
            if rd(s) != 0xFF && rd(s) != key {
                for i in 0..<20 { wr(s &+ UInt32(i), 0xFF) }
            }
            if slot == 0 && rd(s) == 0xFF { slot = s }
            if rd(s &+ 1) == mid { slot = s }
        }
        if slot == 0 { return }
        wr(slot, key); wr(slot &+ 1, mid); wr(slot &+ 2, 0x11)
        let src = (0..<17).map { rd(at &+ UInt32(3 + $0)) }
        for (i, v) in src.enumerated() { wr(slot &+ UInt32(3 + i), v) }
    }

    /// 12 / 28 / 29: load gradient data.
    private func opGradient(_ op: Int, _ at: UInt32) -> Int {
        let n = rd(at &+ 1) & 0xF
        func copy(_ count: Int, to ptr: UInt32) {
            let src = (0..<count).map { rd(at &+ UInt32(2 + $0)) }
            for (i, v) in src.enumerated() { wr(ptr &+ UInt32(i), v) }
        }
        if op == 0x29 {                                     // A or B: palette indices
            if 1 <= n && n <= 5 {
                let d = rd(at &+ 1) & 0x10 != 0 ? L.gradB : L.gradA
                wr(d, n); copy(n, to: rd32(d &+ 4))
            }
            return n + 2
        }
        if op == 0x28 {                                     // C: RGB triples
            if 3 <= n && n <= 9 {
                wr(L.gradC, n / 3); copy(n, to: rd32(L.gradC &+ 4))
            }
            return n + 2
        }
        if op != 0x12 { return -1 }
        if 1 <= n && n <= 3 {                               // C from up to 3 palette colours
            let ptr = rd32(L.gradC &+ 4)
            for i in 0..<n {
                let c = rd(at &+ UInt32(2 + i))
                if c <= 0x1D {
                    for k in 0..<3 { wr(ptr &+ UInt32(3 * i + k), Int(Tables.palette[3 * c + k])) }
                }
            }
            wr(L.gradC, n)
        }
        return Num.sx8(n + 2)
    }

    /// 24 / 25 / 26 / 27: reset variants.
    private func opSnapshot(_ op: Int, _ at: UInt32) -> Int {
        switch op {
        case 0x25:                                          // freeze the current frame into the slots
            let mask = param(0x31)
            resetEngine()
            for i in 0..<5 {
                let c = stageGet(i)
                setSlot(i, c.r >> 1, c.g >> 1, c.b >> 1)
                setp(0x10 + i, (mask >> (i + 1)) & 1 != 0 ? i : 0x11)
            }
        case 0x24:
            resetEngine()
            setp(0x10, 5); setp(0x55, 0); setp(0x56, 0); setp(0x57, 0)
        case 0x26:
            loadDefaults()
            setp(0x10, 5); setp(0x55, 0); setp(0x56, 0); setp(0x57, 0)
        case 0x27:
            if rd(at &+ 1) == 6 && rd(at &+ 2) == 4 && rd(at &+ 3) == 0x86 { engineInit() }
        default:
            break
        }
        return 1
    }

    // MARK: Program load

    /// Write the program into its slot and run it once; false when the band ignores it.
    /// P[0…0x66] as stored.
    func parameterFile() -> [Int] {
        return (0...0x66).map { rd(L.p &+ UInt32($0)) }
    }

    func load(_ prog: [UInt8]) -> Bool {
        let n = prog.count
        wr32(L.loadTime, 0)
        wr(L.prog, (rd(L.prog) & 0xE0) | (n & 0x1F))
        for (i, b) in prog.enumerated() { wr(L.prog &+ UInt32(1 + i), Int(b)) }   // may overrun the slot
        wr32(L.curProg, L.prog)
        wr32(L.now, rd32(L.loadTime))
        if rd(L.prog) & 0x1F == 0 { return false }
        resetEngine()
        let r = run(L.prog, 0)
        wr32(L.curProg, 0)
        return (UInt32(truncatingIfNeeded: r) >> 7) & 1 == 0
    }
}
