// SoftFloat.swift - bit-exact IEEE-754 arithmetic for the VFP unit, following the ARM
// pseudocode (FPProcessNaNs, FPRound with tininess before rounding, FZ flush with UFC/IDC,
// default NaN) for half, single and double precision. Values travel as raw bit patterns.

struct FPFormat {
    let ebits: Int
    let fbits: Int
    var bias: Int { (1 << (ebits - 1)) - 1 }
    var emin: Int { 1 - bias }
    var emax: Int { bias }
    var expMask: UInt64 { (1 << UInt64(ebits)) - 1 }
    var fracMask: UInt64 { (1 << UInt64(fbits)) - 1 }
    var signBit: UInt64 { 1 << UInt64(ebits + fbits) }
    var quietBit: UInt64 { 1 << UInt64(fbits - 1) }
    var defaultNaN: UInt64 { (expMask << UInt64(fbits)) | quietBit }
    var infinity: UInt64 { expMask << UInt64(fbits) }
    var maxNormal: UInt64 { ((expMask - 1) << UInt64(fbits)) | fracMask }
    static let half = FPFormat(ebits: 5, fbits: 10)
    static let single = FPFormat(ebits: 8, fbits: 23)
    static let double = FPFormat(ebits: 11, fbits: 52)
}

/// FPSCR cumulative exception bits.
enum FPExc {
    static let ioc: UInt32 = 1, dzc: UInt32 = 2, ofc: UInt32 = 4, ufc: UInt32 = 8, ixc: UInt32 = 0x10, idc: UInt32 = 0x80
}

enum FPClass { case zero, finite, inf, qnan, snan }

/// Unpacked operand. Finite values: value = sig * 2^(exp - 63), sig has bit 63 set.
struct FPU {
    var cls: FPClass
    var sign: Bool
    var exp: Int
    var sig: UInt64
    var bits: UInt64      // original bits (NaN payloads)
}

/// Minimal 128-bit unsigned helper.
struct U128: Comparable {
    var hi: UInt64, lo: UInt64
    init(_ hi: UInt64, _ lo: UInt64) { self.hi = hi; self.lo = lo }
    static func < (a: U128, b: U128) -> Bool { a.hi != b.hi ? a.hi < b.hi : a.lo < b.lo }
    static func + (a: U128, b: U128) -> U128 {
        let (lo, c) = a.lo.addingReportingOverflow(b.lo)
        return U128(a.hi &+ b.hi &+ (c ? 1 : 0), lo)
    }
    static func - (a: U128, b: U128) -> U128 {
        let (lo, br) = a.lo.subtractingReportingOverflow(b.lo)
        return U128(a.hi &- b.hi &- (br ? 1 : 0), lo)
    }
    var isZero: Bool { hi == 0 && lo == 0 }
    var leadingZeroBitCount: Int { hi != 0 ? hi.leadingZeroBitCount : 64 + lo.leadingZeroBitCount }
    func shl(_ n: Int) -> U128 {
        if n == 0 { return self }
        if n >= 128 { return U128(0, 0) }
        if n >= 64 { return U128(lo << UInt64(n - 64), 0) }
        return U128(hi << UInt64(n) | lo >> UInt64(64 - n), lo << UInt64(n))
    }
    /// Shift right, OR-ing any bits shifted out into bit 0 ("jamming").
    func shrJam(_ n: Int) -> U128 {
        if n == 0 { return self }
        if n >= 128 { return U128(0, isZero ? 0 : 1) }
        var r: U128
        var lost: Bool
        if n >= 64 {
            r = U128(0, n == 64 ? hi : hi >> UInt64(n - 64))
            lost = lo != 0 || (n > 64 && hi << UInt64(128 - n) != 0)
        } else {
            r = U128(hi >> UInt64(n), lo >> UInt64(n) | hi << UInt64(64 - n))
            lost = lo << UInt64(64 - n) != 0
        }
        if lost { r.lo |= 1 }
        return r
    }
}

struct SoftFloat {
    /// Rounding: 0 nearest-even, 1 +inf, 2 -inf, 3 zero, 4 nearest-away (VRINTA/VCVTA).
    var mode: Int
    var fz: Bool
    var dn: Bool
    var ahp: Bool = false
    var flags: UInt32 = 0

    init(fpscr: UInt32) {
        mode = Int((fpscr >> 22) & 3)
        fz = fpscr & (1 << 24) != 0
        dn = fpscr & (1 << 25) != 0
        ahp = fpscr & (1 << 26) != 0
    }

    // MARK: unpack / pack

    func classify(_ b: UInt64, _ f: FPFormat) -> FPClass {
        let e = (b >> UInt64(f.fbits)) & f.expMask, fr = b & f.fracMask
        if e == f.expMask { return fr == 0 ? .inf : (fr & f.quietBit != 0 ? .qnan : .snan) }
        if e == 0 && fr == 0 { return .zero }
        return .finite
    }

    mutating func unpack(_ b: UInt64, _ f: FPFormat, flush: Bool? = nil) -> FPU {
        let sign = b & f.signBit != 0
        let e = Int((b >> UInt64(f.fbits)) & f.expMask), fr = b & f.fracMask
        if e == Int(f.expMask) {
            return FPU(cls: fr == 0 ? .inf : (fr & f.quietBit != 0 ? .qnan : .snan), sign: sign, exp: 0, sig: 0, bits: b)
        }
        if e == 0 {
            if fr == 0 { return FPU(cls: .zero, sign: sign, exp: 0, sig: 0, bits: b) }
            if flush ?? fz {
                flags |= FPExc.idc
                return FPU(cls: .zero, sign: sign, exp: 0, sig: 0, bits: b & f.signBit)
            }
            let lz = fr.leadingZeroBitCount
            return FPU(cls: .finite, sign: sign, exp: f.emin - (lz - (63 - f.fbits)), sig: fr << UInt64(lz), bits: b)
        }
        let sig = (fr | (1 << UInt64(f.fbits))) << UInt64(63 - f.fbits)
        return FPU(cls: .finite, sign: sign, exp: e - f.bias, sig: sig, bits: b)
    }

    func zero(_ sign: Bool, _ f: FPFormat) -> UInt64 { sign ? f.signBit : 0 }
    func inf(_ sign: Bool, _ f: FPFormat) -> UInt64 { (sign ? f.signBit : 0) | f.infinity }

    /// Round sig * 2^(exp-63) (sig normalized, `sticky` = extra nonzero bits below) and pack.
    mutating func roundPack(_ sign: Bool, _ exp0: Int, _ sig0: UInt64, _ sticky0: Bool, _ f: FPFormat,
                            flushOut: Bool? = nil, rmode: Int? = nil, ahpOut: Bool = false) -> UInt64 {
        var exp = exp0
        let sig = sig0
        var sticky = sticky0
        let sbit = sign ? f.signBit : 0
        if sig == 0 { return sbit }
        let tiny = exp < f.emin
        if tiny && (flushOut ?? fz) {
            flags |= FPExc.ufc
            return sbit
        }
        let p = f.fbits + 1
        let keep = tiny ? p - (f.emin - exp) : p
        let shift = 64 - keep
        var m: UInt64, roundBit: UInt64
        if shift >= 65 {
            m = 0; roundBit = 0; sticky = sticky || sig != 0
        } else if shift == 64 {
            m = 0; roundBit = sig >> 63; sticky = sticky || (sig << 1) != 0
        } else {
            m = sig >> UInt64(shift)
            roundBit = (sig >> UInt64(shift - 1)) & 1
            sticky = sticky || (shift >= 2 && (sig << UInt64(65 - shift)) != 0)
        }
        let inexact = roundBit != 0 || sticky
        var inc = false
        switch rmode ?? mode {
        case 0: inc = roundBit != 0 && (sticky || m & 1 != 0)
        case 1: inc = !sign && inexact
        case 2: inc = sign && inexact
        case 4: inc = roundBit != 0
        default: inc = false
        }
        if inc { m &+= 1 }
        if tiny {
            if inexact { flags |= FPExc.ufc | FPExc.ixc }
            // m may have carried into the implicit bit: the encoding still works out
            return sbit | m
        }
        if m >> UInt64(p) != 0 { m >>= 1; exp += 1 }
        if ahpOut && exp > f.emax + 1 {
            flags |= FPExc.ioc
            return sbit | 0x7FFF
        }
        if !ahpOut && exp > f.emax {
            flags |= FPExc.ofc | FPExc.ixc
            let toInf: Bool
            switch rmode ?? mode {
            case 0, 4: toInf = true
            case 1: toInf = !sign
            case 2: toInf = sign
            default: toInf = false
            }
            return toInf ? inf(sign, f) : (sbit | f.maxNormal)
        }
        if inexact { flags |= FPExc.ixc }
        return sbit | UInt64(exp + f.bias) << UInt64(f.fbits) | (m & f.fracMask)
    }

    /// Pack an exactly representable unpacked value (re-rounds; exact so no flags unless flushed).
    mutating func pack(_ a: FPU, _ f: FPFormat) -> UInt64 {
        switch a.cls {
        case .zero: return zero(a.sign, f)
        case .inf: return inf(a.sign, f)
        case .qnan, .snan: return a.bits
        case .finite: return roundPack(a.sign, a.exp, a.sig, false, f)
        }
    }

    // MARK: NaNs

    func quiet(_ b: UInt64, _ f: FPFormat) -> UInt64 { b | f.quietBit }

    mutating func processNaN(_ a: FPU, _ f: FPFormat) -> UInt64 {
        if a.cls == .snan { flags |= FPExc.ioc }
        return dn ? f.defaultNaN : quiet(a.bits, f)
    }

    mutating func processNaNs(_ a: FPU, _ b: FPU, _ f: FPFormat) -> UInt64? {
        if a.cls == .snan { if b.cls == .snan { flags |= FPExc.ioc }; return processNaN(a, f) }
        if b.cls == .snan { return processNaN(b, f) }
        if a.cls == .qnan { return processNaN(a, f) }
        if b.cls == .qnan { return processNaN(b, f) }
        return nil
    }

    mutating func processNaNs3(_ a: FPU, _ b: FPU, _ c: FPU, _ f: FPFormat) -> UInt64? {
        let ops = [a, b, c]
        if ops.contains(where: { $0.cls == .snan }) {
            flags |= FPExc.ioc
            for o in ops where o.cls == .snan { return dn ? f.defaultNaN : quiet(o.bits, f) }
        }
        for o in ops where o.cls == .qnan { return dn ? f.defaultNaN : quiet(o.bits, f) }
        return nil
    }

    mutating func invalid(_ f: FPFormat) -> UInt64 { flags |= FPExc.ioc; return f.defaultNaN }

    // MARK: arithmetic

    mutating func add(_ x: UInt64, _ y: UInt64, _ f: FPFormat, negateY: Bool = false) -> UInt64 {
        let a = unpack(x, f)
        var b = unpack(y, f)
        if let n = processNaNs(a, b, f) { return n }
        if negateY { b.sign.toggle() }
        return addUnpacked(a, b, f)
    }

    mutating func addUnpacked(_ a: FPU, _ b: FPU, _ f: FPFormat) -> UInt64 {
        if a.cls == .inf || b.cls == .inf {
            if a.cls == .inf && b.cls == .inf && a.sign != b.sign { return invalid(f) }
            return inf(a.cls == .inf ? a.sign : b.sign, f)
        }
        if a.cls == .zero && b.cls == .zero {
            return zero(a.sign == b.sign ? a.sign : (mode == 2), f)
        }
        if a.cls == .zero { return pack(b, f) }
        if b.cls == .zero { return pack(a, f) }
        var (big, small) = (a, b)
        if small.exp > big.exp || (small.exp == big.exp && small.sig > big.sig) { swap(&big, &small) }
        let diff = big.exp - small.exp
        let bs = U128(big.sig >> 1, big.sig << 63)
        let ss = U128(small.sig >> 1, small.sig << 63).shrJam(diff)
        var r: U128
        var exp = big.exp
        if big.sign == small.sign {
            r = bs + ss
        } else {
            r = bs - ss
            if r.isZero { return zero(mode == 2, f) }
        }
        // normalize: leading bit to position 127 (value = r * 2^(exp + 1 - 127))
        let lz = r.leadingZeroBitCount
        r = r.shl(lz)
        exp = exp + 1 - lz
        return roundPack(big.sign, exp, r.hi, r.lo != 0, f)
    }

    mutating func mul(_ x: UInt64, _ y: UInt64, _ f: FPFormat) -> UInt64 {
        let a = unpack(x, f), b = unpack(y, f)
        if let n = processNaNs(a, b, f) { return n }
        let sign = a.sign != b.sign
        if a.cls == .inf || b.cls == .inf {
            if a.cls == .zero || b.cls == .zero { return invalid(f) }
            return inf(sign, f)
        }
        if a.cls == .zero || b.cls == .zero { return zero(sign, f) }
        let (hi, lo) = a.sig.multipliedFullWidth(by: b.sig)
        if hi >> 63 != 0 { return roundPack(sign, a.exp + b.exp + 1, hi, lo != 0, f) }
        return roundPack(sign, a.exp + b.exp, hi << 1 | lo >> 63, lo << 1 != 0, f)
    }

    mutating func div(_ x: UInt64, _ y: UInt64, _ f: FPFormat) -> UInt64 {
        let a = unpack(x, f), b = unpack(y, f)
        if let n = processNaNs(a, b, f) { return n }
        let sign = a.sign != b.sign
        if a.cls == .inf {
            if b.cls == .inf { return invalid(f) }
            return inf(sign, f)
        }
        if b.cls == .inf { return zero(sign, f) }
        if b.cls == .zero {
            if a.cls == .zero { return invalid(f) }
            flags |= FPExc.dzc
            return inf(sign, f)
        }
        if a.cls == .zero { return zero(sign, f) }
        let q: UInt64, r: UInt64, exp: Int
        if a.sig < b.sig {
            (q, r) = b.sig.dividingFullWidth((a.sig, 0))
            exp = a.exp - b.exp - 1
        } else {
            (q, r) = b.sig.dividingFullWidth((a.sig >> 1, a.sig << 63))
            exp = a.exp - b.exp
        }
        return roundPack(sign, exp, q, r != 0, f)
    }

    mutating func sqrt(_ x: UInt64, _ f: FPFormat) -> UInt64 {
        let a = unpack(x, f)
        if a.cls == .qnan || a.cls == .snan { return processNaN(a, f) }
        if a.cls == .zero { return zero(a.sign, f) }
        if a.sign { return invalid(f) }
        if a.cls == .inf { return inf(false, f) }
        // value = sig * 2^(exp-63). Build N with an even binary exponent.
        var n: U128
        var e2: Int
        if (a.exp - 127) & 1 == 0 { n = U128(a.sig, 0); e2 = a.exp - 127 } else { n = U128(a.sig >> 1, a.sig << 63); e2 = a.exp - 126 }
        var rem = U128(0, 0)
        var root: UInt64 = 0
        for _ in 0..<64 {
            rem = rem.shl(2) + U128(0, n.hi >> 62)
            n = n.shl(2)
            root <<= 1
            let test = U128(root >> 63, root << 1 | 1)
            if !(rem < test) { rem = rem - test; root |= 1 }
        }
        return roundPack(false, e2 / 2 + 63, root, !rem.isZero, f)
    }

    /// Fused multiply-add: a*b + c with a single rounding (ARM FPMulAdd(addend c, a, b)).
    mutating func fma(_ xa: UInt64, _ xb: UInt64, _ xc: UInt64, _ f: FPFormat) -> UInt64 {
        let a = unpack(xa, f), b = unpack(xb, f), c = unpack(xc, f)
        let infZero = (a.cls == .inf && b.cls == .zero) || (a.cls == .zero && b.cls == .inf)
        if let n = processNaNs3(c, a, b, f) {
            if c.cls == .qnan && infZero { return invalid(f) }
            return n
        }
        if infZero { return invalid(f) }
        let psign = a.sign != b.sign
        if a.cls == .inf || b.cls == .inf {
            if c.cls == .inf && c.sign != psign { return invalid(f) }
            return inf(psign, f)
        }
        if c.cls == .inf { return inf(c.sign, f) }
        if a.cls == .zero || b.cls == .zero {
            if c.cls == .zero { return zero(psign == c.sign ? c.sign : (mode == 2), f) }
            return pack(c, f)
        }
        // product, leading bit at 126: value = p * 2^(pexp - 126)
        let (hi, lo) = a.sig.multipliedFullWidth(by: b.sig)
        var p = U128(hi, lo)
        var pexp = a.exp + b.exp
        if hi >> 63 != 0 { p = p.shrJam(1); pexp += 1 }
        if c.cls == .zero {
            let lz = p.leadingZeroBitCount
            p = p.shl(lz)
            return roundPack(psign, pexp + 1 - lz + 0, p.hi, p.lo != 0, f)
        }
        var cc = U128(c.sig >> 1, c.sig << 63)    // leading bit at 126
        var exp: Int
        if pexp >= c.exp { cc = cc.shrJam(pexp - c.exp); exp = pexp } else { p = p.shrJam(c.exp - pexp); exp = c.exp }
        var r: U128
        var sign: Bool
        if psign == c.sign {
            r = p + cc; sign = psign
        } else if cc < p {
            r = p - cc; sign = psign
        } else {
            r = cc - p; sign = c.sign
            if r.isZero { return zero(mode == 2, f) }
        }
        // value = r * 2^(exp - 126); normalize leading bit to 127
        let lz = r.leadingZeroBitCount
        r = r.shl(lz)
        return roundPack(sign, exp + 1 - lz, r.hi, r.lo != 0, f)
    }

    /// Compare: returns NZCV nibble. signalAll: VCMPE (any NaN is invalid).
    mutating func compare(_ x: UInt64, _ y: UInt64, _ f: FPFormat, signalAll: Bool) -> UInt32 {
        let a = unpack(x, f), b = unpack(y, f)
        let an = a.cls == .qnan || a.cls == .snan, bn = b.cls == .qnan || b.cls == .snan
        if an || bn {
            if signalAll || a.cls == .snan || b.cls == .snan { flags |= FPExc.ioc }
            return 0x3
        }
        let c = cmpValues(a, b)
        return c == 0 ? 0x6 : (c < 0 ? 0x8 : 0x2)
    }

    /// -1, 0, 1 for non-NaN operands
    func cmpValues(_ a: FPU, _ b: FPU) -> Int {
        func key(_ u: FPU) -> (Int, Int, UInt64) {   // magnitude ordering
            switch u.cls {
            case .zero: return (0, 0, 0)
            case .inf: return (2, 0, 0)
            default: return (1, u.exp, u.sig)
            }
        }
        if a.cls == .zero && b.cls == .zero { return 0 }
        let ka = key(a), kb = key(b)
        let aNeg = a.cls != .zero && a.sign, bNeg = b.cls != .zero && b.sign
        if aNeg != bNeg { return aNeg ? -1 : 1 }
        var c: Int
        if ka == kb { c = 0 } else if ka < kb { c = -1 } else { c = 1 }
        if aNeg { c = -c }
        return c
    }

    // MARK: conversions

    /// float -> integer (32-bit), optionally scaled by 2^fbits, saturating to `bits` (16 or 32).
    mutating func toInt(_ x: UInt64, _ f: FPFormat, signed: Bool, rmode: Int, fbits: Int = 0, bits: Int = 32) -> UInt32 {
        let a = unpack(x, f)
        let maxV: Int64 = signed ? (Int64(1) << (bits - 1)) - 1 : (Int64(1) << bits) - 1
        let minV: Int64 = signed ? -(Int64(1) << (bits - 1)) : 0
        func out(_ v: Int64) -> UInt32 { UInt32(truncatingIfNeeded: v) }
        switch a.cls {
        case .qnan, .snan: flags |= FPExc.ioc; return 0
        case .inf: flags |= FPExc.ioc; return out(a.sign ? minV : maxV)
        case .zero: return 0
        case .finite: break
        }
        let e = a.exp + fbits
        if e >= 62 {
            flags |= FPExc.ioc; return out(a.sign ? minV : maxV)
        }
        // integer part and rounding
        var m: UInt64, roundBit: UInt64, sticky: Bool
        let shift = 63 - e
        if shift >= 65 { m = 0; roundBit = 0; sticky = true }
        else if shift == 64 { m = 0; roundBit = a.sig >> 63; sticky = a.sig << 1 != 0 }
        else {
            m = a.sig >> UInt64(shift)
            roundBit = (a.sig >> UInt64(shift - 1)) & 1
            sticky = shift >= 2 && a.sig << UInt64(65 - shift) != 0
        }
        let inexact = roundBit != 0 || sticky
        var inc = false
        switch rmode {
        case 0: inc = roundBit != 0 && (sticky || m & 1 != 0)
        case 1: inc = !a.sign && inexact
        case 2: inc = a.sign && inexact
        case 4: inc = roundBit != 0
        default: inc = false
        }
        if inc { m += 1 }
        let v: Int64 = a.sign ? -Int64(m) : Int64(m)
        if v > maxV { flags |= FPExc.ioc; return out(maxV) }
        if v < minV { flags |= FPExc.ioc; return out(minV) }
        if inexact { flags |= FPExc.ixc }
        return out(v)
    }

    /// integer (already extended to Int64) * 2^-fbits -> float
    mutating func fromInt(_ v: Int64, _ f: FPFormat, fbits: Int = 0) -> UInt64 {
        if v == 0 { return 0 }
        let sign = v < 0
        let mag = sign ? UInt64(bitPattern: 0 &- v) : UInt64(v)
        let lz = mag.leadingZeroBitCount
        return roundPack(sign, 63 - lz - fbits, mag << UInt64(lz), false, f)
    }

    /// Precision conversion (single <-> double, and half with AHP / no-flush rules).
    mutating func convert(_ x: UInt64, from: FPFormat, to: FPFormat) -> UInt64 {
        let fromHalf = from.ebits == 5, toHalf = to.ebits == 5
        let a = unpack(x, from, flush: fromHalf ? false : fz)
        let ahpIn = fromHalf && ahp, ahpOut = toHalf && ahp
        if ahpIn {
            // alternative half precision: exponent 31 is an ordinary exponent
            let e = Int((x >> 10) & 31), fr = x & 0x3FF, sign = x & 0x8000 != 0
            if e == 31 {
                let sig = (fr | 0x400) << 53
                return roundPack(sign, 31 - 15, sig, false, to, flushOut: false)
            }
        }
        switch a.cls {
        case .qnan, .snan:
            if ahpOut { flags |= FPExc.ioc; return a.sign ? 0x8000 : 0 }
            if a.cls == .snan { flags |= FPExc.ioc }
            if dn { return to.defaultNaN }
            let frac = x & from.fracMask
            let nf: UInt64 = to.fbits >= from.fbits ? frac << UInt64(to.fbits - from.fbits) : frac >> UInt64(from.fbits - to.fbits)
            return (a.sign ? to.signBit : 0) | to.infinity | nf | to.quietBit
        case .inf:
            if ahpOut { flags |= FPExc.ioc; return (a.sign ? 0x8000 : 0) | 0x7FFF }
            return inf(a.sign, to)
        case .zero:
            return zero(a.sign, to)
        case .finite:
            return roundPack(a.sign, a.exp, a.sig, false, to, flushOut: toHalf ? false : fz, ahpOut: ahpOut)
        }
    }

    /// Round to integral value in floating-point format. exact: raise IXC (VRINTX).
    mutating func roundInt(_ x: UInt64, _ f: FPFormat, rmode: Int, exact: Bool) -> UInt64 {
        let a = unpack(x, f)
        switch a.cls {
        case .qnan, .snan: return processNaN(a, f)
        case .inf: return inf(a.sign, f)
        case .zero: return zero(a.sign, f)
        case .finite: break
        }
        if a.exp >= f.fbits { return pack(a, f) }
        var m: UInt64, roundBit: UInt64, sticky: Bool
        let shift = 63 - a.exp
        if shift >= 65 { m = 0; roundBit = 0; sticky = true }
        else if shift == 64 { m = 0; roundBit = a.sig >> 63; sticky = a.sig << 1 != 0 }
        else {
            m = a.sig >> UInt64(shift)
            roundBit = (a.sig >> UInt64(shift - 1)) & 1
            sticky = shift >= 2 && a.sig << UInt64(65 - shift) != 0
        }
        let inexact = roundBit != 0 || sticky
        var inc = false
        switch rmode {
        case 0: inc = roundBit != 0 && (sticky || m & 1 != 0)
        case 1: inc = !a.sign && inexact
        case 2: inc = a.sign && inexact
        case 4: inc = roundBit != 0
        default: inc = false
        }
        if inc { m += 1 }
        if inexact && exact { flags |= FPExc.ixc }
        if m == 0 { return zero(a.sign, f) }
        let lz = m.leadingZeroBitCount
        var t = self
        let r = t.roundPack(a.sign, 63 - lz, m << UInt64(lz), false, f)
        return r
    }

    /// VMAXNM / VMINNM (IEEE 754-2008 maxNum/minNum with ARM NaN rules).
    mutating func maxMinNum(_ x: UInt64, _ y: UInt64, _ f: FPFormat, isMax: Bool) -> UInt64 {
        var a = unpack(x, f), b = unpack(y, f)
        let an = a.cls == .qnan, bn = b.cls == .qnan
        if an && b.cls != .qnan { a = FPU(cls: .inf, sign: isMax, exp: 0, sig: 0, bits: inf(isMax, f)) }
        if bn && a.cls != .qnan { b = FPU(cls: .inf, sign: isMax, exp: 0, sig: 0, bits: inf(isMax, f)) }
        if let n = processNaNs(a, b, f) { return n }
        if a.cls == .zero && b.cls == .zero {
            return zero(isMax ? (a.sign && b.sign) : (a.sign || b.sign), f)
        }
        let c = cmpValues(a, b)
        let pick = isMax ? (c >= 0 ? a : b) : (c <= 0 ? a : b)
        return pack(pick, f)
    }
}
