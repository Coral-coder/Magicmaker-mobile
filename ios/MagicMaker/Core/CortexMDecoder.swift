// CortexMDecoder.swift - Thumb / Thumb-2 / FPv5 decoder into a compact pre-decoded form.

@usableFromInline enum F {
    static let s: UInt8 = 1        // set flags
    static let sit: UInt8 = 2      // set flags unless inside an IT block (16-bit encodings)
    static let branch: UInt8 = 4   // control-flow instruction (ends a basic block)
    static let dbl: UInt8 = 8      // VFP: double precision
    static let wb: UInt8 = 16      // writeback
    static let fp: UInt8 = 32      // VFP / coprocessor-space instruction
}

/// Operations. Register fields d/n/m/a index the core register file (16 = constant zero).
@usableFromInline enum Op: UInt8 {
    case none = 0, undef
    // data processing, immediate operand: imm = value, x = carry (0 keep, 1 clear, 2 set)
    case andI, bicI, orrI, ornI, eorI, addI, adcI, sbcI, subI, rsbI, movI, mvnI, tstI, teqI, cmpI, cmnI
    // data processing, register operand shifted by constant: x = shift type (0-3, 4 = RRX), a = amount
    case andR, bicR, orrR, ornR, eorR, addR, adcR, sbcR, subR, rsbR, movR, mvnR, tstR, teqR, cmpR, cmnR
    // plain register forms (no shift): fast paths
    case addRR, subRR, movRR, cmpRR
    // register-controlled shifts: d = n <shift> (m & 0xff)
    case lslRR, lsrRR, asrRR, rorRR
    case addPC, movPC                 // 16-bit ADD/MOV with Rd = PC (branch, no interworking)
    case movw, movt
    case mul, mla, mls, umull, umlal, smull, smlal, umaal, sdiv, udiv
    case smulxy, smlaxy, smulwy, smlawy, smlalxy, smuad, smusd, smlad, smlsd, smlald, smlsld
    case smmul, smmla, smmls, usad8, usada8
    case clz, rbit, rev, rev16, revsh
    case sxtab, sxtah, uxtab, uxtah, sxtab16, uxtab16 // x = rotation; n = 16 for non-accumulating forms
    case bfi, ubfx, sbfx                              // a = lsb, x = width/msb
    case ssat, usat, ssat16, usat16, qadd, qsub, qdadd, qdsub, parallel, sel, pkh
    // branches: imm = target
    case b, bcond, bl, bx, blx, cbz, cbnz, tbb, tbh, it
    // loads/stores, address = r[n] + imm (imm two's complement)
    case ldrI, ldrbI, ldrhI, ldrsbI, ldrshI, strI, strbI, strhI
    // with writeback: x = 1 pre-indexed, 2 post-indexed
    case ldrW, ldrbW, ldrhW, ldrsbW, ldrshW, strW, strbW, strhW
    // register offset: address = r[n] + (r[m] << a)
    case ldrR, ldrbR, ldrhR, ldrsbR, ldrshR, strR, strbR, strhR
    case ldrPC                        // LDR into PC, any addressing: x = 0 offset, 1 pre, 2 post, 3 register
    case ldrd, strd                   // x: 0 offset, 1 pre, 2 post. d = Rt, a = Rt2
    case ldrex, ldrexb, ldrexh, strex, strexb, strexh // strex: a = status register
    case lda, ldab, ldah, stl, stlb, stlh
    case ldm, ldmdb, stm, stmdb       // imm = register list, F.wb
    case mrs, msr, cps, nop, svc, bkpt, udf
    // VFP
    case vldr, vstr, vldm, vstm       // vldm/vstm: x bit0 = DB, a = count; F.wb, F.dbl
    case vmovSR, vmovRS, vmov2SR, vmov2RS, vmovDR, vmovRD, vmovToScalar, vmovFromScalar
    case vmovImm, vmovReg, vmrs, vmsr
    case vfp3                         // dyadic / multiply-accumulate: x = kind
    case vfp2                         // monadic: x = kind
    case vcmp                         // x bit0 = E (signal on qNaN), bit1 = compare with zero
    case vcvt                         // x = kind, a = fbits / rounding mode
    case vsel                         // x = condition
}

@usableFromInline struct Insn {
    @usableFromInline var op: Op = .none
    @usableFromInline var len: UInt8 = 2
    @usableFromInline var d: UInt8 = 0
    @usableFromInline var n: UInt8 = 0
    @usableFromInline var m: UInt8 = 0
    @usableFromInline var a: UInt8 = 0
    @usableFromInline var flags: UInt8 = 0
    @usableFromInline var x: UInt8 = 0
    @usableFromInline var imm: UInt32 = 0
    @usableFromInline var raw: UInt32 = 0
    init() {}
    init(_ op: Op, len: UInt8, raw: UInt32) { self.op = op; self.len = len; self.raw = raw }
}

// VFP dyadic kinds (Op.vfp3)
enum V3: UInt8 { case add, sub, mul, nmul, div, mla, mls, nmla, nmls, fma, fms, fnma, fnms, maxnm, minnm }
// VFP monadic kinds (Op.vfp2)
enum V2: UInt8 { case abs, neg, sqrt, rintR, rintZ, rintX, rintA, rintN, rintP, rintM }
// VCVT kinds (Op.vcvt)
enum VC: UInt8 {
    case f32f64, f64f32                // precision conversion (dest precision implied)
    case toFloatS, toFloatU            // int (Sm) -> float (Sd/Dd)
    case toIntS, toIntU                // float -> int; a = 1: round toward zero, 0: FPSCR mode
    case toIntSDir, toIntUDir          // VCVTA/N/P/M: a = rounding (0 A, 1 N, 2 P, 3 M)
    case fixToFloatS16, fixToFloatU16, fixToFloatS32, fixToFloatU32   // a = fbits
    case floatToFixS16, floatToFixU16, floatToFixS32, floatToFixU32
    case h2f, f2h                      // VCVTB/VCVTT half <-> single/double; a = 1 top half
}

enum ThumbDecoder {
    static func undef(_ raw: UInt32, _ len: UInt8) -> Insn { Insn(.undef, len: len, raw: raw) }

    static func signExtend(_ v: UInt32, _ bits: Int) -> UInt32 {
        let s = UInt32(32 - bits)
        return UInt32(bitPattern: Int32(bitPattern: v << s) >> Int32(s))
    }

    // MARK: Thumb-16

    static func decode16(_ hw: UInt32, _ pc: UInt32) -> Insn {
        var i = Insn(.undef, len: 2, raw: hw)
        let lo3 = UInt8(hw & 7), mid3 = UInt8((hw >> 3) & 7)
        switch hw >> 12 {
        case 0, 1:
            let op = (hw >> 11) & 3
            if op != 3 {
                // LSL/LSR/ASR immediate  (LSL #0 == MOVS)
                var amt = (hw >> 6) & 31
                if op != 0 && amt == 0 { amt = 32 }
                i.op = .movR; i.d = lo3; i.m = mid3; i.x = UInt8(op); i.a = UInt8(amt); i.flags = F.sit
                return i
            }
            let rm = UInt8((hw >> 6) & 7)
            i.d = lo3; i.n = mid3; i.flags = F.sit
            switch (hw >> 9) & 3 {
            case 0: i.op = .addRR; i.m = rm
            case 1: i.op = .subRR; i.m = rm
            case 2: i.op = .addI; i.imm = UInt32(rm)
            default: i.op = .subI; i.imm = UInt32(rm)
            }
            return i
        case 2, 3:
            let rd = UInt8((hw >> 8) & 7), imm = hw & 0xFF
            i.imm = imm; i.flags = F.sit
            switch (hw >> 11) & 3 {
            case 0: i.op = .movI; i.d = rd
            case 1: i.op = .cmpI; i.n = rd; i.flags = F.s
            case 2: i.op = .addI; i.d = rd; i.n = rd
            default: i.op = .subI; i.d = rd; i.n = rd
            }
            return i
        case 4:
            if (hw >> 10) & 3 == 0 {
                // data processing
                i.d = lo3; i.n = lo3; i.m = mid3; i.flags = F.sit
                switch (hw >> 6) & 15 {
                case 0: i.op = .andR
                case 1: i.op = .eorR
                case 2: i.op = .lslRR
                case 3: i.op = .lsrRR
                case 4: i.op = .asrRR
                case 5: i.op = .adcR
                case 6: i.op = .sbcR
                case 7: i.op = .rorRR
                case 8: i.op = .tstR; i.flags = F.s
                case 9: i.op = .rsbI; i.n = mid3; i.imm = 0
                case 10: i.op = .cmpRR; i.flags = F.s
                case 11: i.op = .cmnR; i.flags = F.s
                case 12: i.op = .orrR
                case 13: i.op = .mul; i.n = mid3; i.m = lo3
                case 14: i.op = .bicR
                default: i.op = .mvnR
                }
                return i
            }
            if (hw >> 10) & 3 == 1 {
                // special data processing and branch/exchange
                let rdn = UInt8((hw & 7) | ((hw >> 4) & 8)), rm = UInt8((hw >> 3) & 15)
                switch (hw >> 8) & 3 {
                case 0:
                    if rdn == 15 {
                        if rm == 15 { return i }
                        i.op = .addPC; i.n = 15; i.m = rm; i.flags = F.branch
                    } else { i.op = .addRR; i.d = rdn; i.n = rdn; i.m = rm }
                case 1:
                    if rm == 15 { return i }
                    i.op = .cmpRR; i.n = rdn; i.m = rm; i.flags = F.s
                case 2:
                    if rdn == 15 { i.op = .movPC; i.m = rm; i.flags = F.branch } else { i.op = .movRR; i.d = rdn; i.m = rm }
                default:
                    // bit 2 set: BXNS/BLXNS. Without a Non-secure state they act as BX/BLX for a
                    // Thumb target; a target with bit 0 clear (Non-secure transition) throws.
                    if hw & 3 != 0 { return i }
                    i.m = rm; i.flags = F.branch
                    if hw & 0x80 != 0 { if rm == 15 { return i }; i.op = .blx } else { i.op = .bx }
                }
                return i
            }
            // LDR literal
            i.op = .ldrI; i.d = UInt8((hw >> 8) & 7); i.n = UInt8(S.zero)
            i.imm = ((pc &+ 4) & ~3) &+ (hw & 0xFF) << 2
            return i
        case 5:
            i.d = lo3; i.n = mid3; i.m = UInt8((hw >> 6) & 7)
            let ops: [Op] = [.strR, .strhR, .strbR, .ldrsbR, .ldrR, .ldrhR, .ldrbR, .ldrshR]
            i.op = ops[Int((hw >> 9) & 7)]
            return i
        case 6, 7:
            let b = (hw >> 12) & 1, l = (hw >> 11) & 1
            let imm5 = (hw >> 6) & 31
            i.d = lo3; i.n = mid3
            if b == 0 { i.op = l != 0 ? .ldrI : .strI; i.imm = imm5 << 2 } else { i.op = l != 0 ? .ldrbI : .strbI; i.imm = imm5 }
            return i
        case 8:
            i.d = lo3; i.n = mid3; i.imm = ((hw >> 6) & 31) << 1
            i.op = (hw >> 11) & 1 != 0 ? .ldrhI : .strhI
            return i
        case 9:
            i.d = UInt8((hw >> 8) & 7); i.n = 13; i.imm = (hw & 0xFF) << 2
            i.op = (hw >> 11) & 1 != 0 ? .ldrI : .strI
            return i
        case 10:
            i.d = UInt8((hw >> 8) & 7); i.imm = (hw & 0xFF) << 2
            if (hw >> 11) & 1 == 0 {
                i.op = .movI; i.imm = ((pc &+ 4) & ~3) &+ i.imm   // ADR
            } else {
                i.op = .addI; i.n = 13
            }
            return i
        case 11:
            return decodeMisc16(hw, pc, &i)
        case 12:
            let rn = UInt8((hw >> 8) & 7), list = hw & 0xFF
            if list == 0 { return i }
            i.n = rn; i.imm = list
            if (hw >> 11) & 1 == 0 {
                i.op = .stm; i.flags = F.wb
            } else {
                i.op = .ldm
                if list & (1 << UInt32(rn)) == 0 { i.flags = F.wb }
            }
            return i
        case 13:
            let cond = (hw >> 8) & 15
            if cond == 14 { i.op = .udf; i.imm = hw & 0xFF; return i }
            if cond == 15 { i.op = .svc; i.imm = hw & 0xFF; return i }
            i.op = .bcond; i.a = UInt8(cond); i.flags = F.branch
            i.imm = pc &+ 4 &+ signExtend((hw & 0xFF) << 1, 9)
            return i
        case 14:
            if (hw >> 11) & 1 == 0 {
                i.op = .b; i.flags = F.branch
                i.imm = pc &+ 4 &+ signExtend((hw & 0x7FF) << 1, 12)
            }
            return i
        default:
            return i
        }
    }

    static func decodeMisc16(_ hw: UInt32, _ pc: UInt32, _ i: inout Insn) -> Insn {
        let lo3 = UInt8(hw & 7), mid3 = UInt8((hw >> 3) & 7)
        switch (hw >> 8) & 15 {
        case 0:
            i.d = 13; i.n = 13; i.imm = (hw & 0x7F) << 2
            i.op = hw & 0x80 != 0 ? .subI : .addI
        case 1, 3, 9, 11:
            i.op = hw & 0x800 != 0 ? .cbnz : .cbz
            i.n = lo3; i.flags = F.branch
            i.imm = pc &+ 4 &+ (((hw >> 9) & 1) << 6 | ((hw >> 3) & 31) << 1)
        case 2:
            i.d = lo3; i.n = UInt8(S.zero); i.m = mid3
            switch (hw >> 6) & 3 {
            case 0: i.op = .sxtah
            case 1: i.op = .sxtab
            case 2: i.op = .uxtah
            default: i.op = .uxtab
            }
        case 4, 5:
            var list = hw & 0xFF
            if hw & 0x100 != 0 { list |= 1 << 14 }
            if list == 0 { return i }
            i.op = .stmdb; i.n = 13; i.imm = list; i.flags = F.wb
        case 6:
            if hw & 0xFFEC == 0xB660 {  // CPS
                i.op = .cps; i.x = UInt8((hw >> 4) & 1); i.imm = hw & 3
            }
        case 10:
            i.d = lo3; i.m = mid3
            switch (hw >> 6) & 3 {
            case 0: i.op = .rev
            case 1: i.op = .rev16
            case 3: i.op = .revsh
            default: break     // HLT: not in ARMv8-M
            }
        case 12, 13:
            var list = hw & 0xFF
            if hw & 0x100 != 0 { list |= 1 << 15 }
            if list == 0 { return i }
            i.op = .ldm; i.n = 13; i.imm = list; i.flags = F.wb
            if list & 0x8000 != 0 { i.flags |= F.branch }
        case 14:
            i.op = .bkpt; i.imm = hw & 0xFF
        case 15:
            if hw & 0xF != 0 {
                let first = (hw >> 4) & 15
                if first == 15 { return i }
                if first == 14 && (hw & 0xF).nonzeroBitCount != 1 { return i }
                i.op = .it; i.imm = hw & 0xFF
            } else {
                i.op = .nop      // NOP, YIELD, WFE, WFI, SEV and other hints
            }
        default:
            break
        }
        return i
    }

    // MARK: Thumb-32

    static func thumbExpandImm(_ imm12: UInt32) -> (UInt32, UInt8)? {
        if imm12 >> 10 == 0 {
            let b = imm12 & 0xFF
            switch (imm12 >> 8) & 3 {
            case 0: return (b, 0)
            // imm8 == 0 here is UNPREDICTABLE; QEMU (and this core) yields 0
            case 1: return (b << 16 | b, 0)
            case 2: return (b << 24 | b << 8, 0)
            default: return (b << 24 | b << 16 | b << 8 | b, 0)
            }
        }
        let unrot = 0x80 | (imm12 & 0x7F)
        let rot = imm12 >> 7
        let v = (unrot >> rot) | (unrot << (32 - rot))
        return (v, v >> 31 != 0 ? 2 : 1)
    }

    static func decode32(_ hw1: UInt32, _ hw2: UInt32, _ pc: UInt32) -> Insn {
        let raw = hw1 << 16 | hw2
        var i = Insn(.undef, len: 4, raw: raw)
        let op1 = (hw1 >> 11) & 3
        if op1 == 1 {
            if hw1 & 0x0600 == 0 {
                if hw1 & 0x0040 == 0 { return decodeLdmStm(hw1, hw2, &i) }
                return decodeDualExcl(hw1, hw2, pc, &i)
            }
            if hw1 & 0x0600 == 0x0200 { return decodeDPShiftedReg(hw1, hw2, &i) }
            return VFPDecoder.decode(hw1, hw2, pc, &i)
        }
        if op1 == 2 {
            if hw2 & 0x8000 == 0 {
                if hw1 & 0x0200 == 0 { return decodeDPModImm(hw1, hw2, &i) }
                return decodeDPPlainImm(hw1, hw2, pc, &i)
            }
            return decodeBranchMisc(hw1, hw2, pc, &i)
        }
        // op1 == 3
        if hw1 & 0x0400 != 0 { return VFPDecoder.decode(hw1, hw2, pc, &i) }  // coprocessor space
        if hw1 & 0xFE00 == 0xF800 { return decodeLoadStore(hw1, hw2, pc, &i) }
        if hw1 & 0xFF00 == 0xFA00 { return decodeDPReg(hw1, hw2, &i) }
        if hw1 & 0xFF80 == 0xFB00 { return decodeMul(hw1, hw2, &i) }
        if hw1 & 0xFF80 == 0xFB80 { return decodeLongMul(hw1, hw2, &i) }
        return i
    }

    static func decodeLdmStm(_ hw1: UInt32, _ hw2: UInt32, _ i: inout Insn) -> Insn {
        let op = (hw1 >> 7) & 3, l = (hw1 >> 4) & 1, w = (hw1 >> 5) & 1
        let rn = hw1 & 15
        if op == 0 || op == 3 { return i }
        if rn == 15 { return i }
        let list = hw2
        if list == 0 { return i }
        // UNPREDICTABLE register lists (SP/PC in STM, SP in LDM, single register) are executed
        // the way QEMU does (STM stores the current values; PC reads as pc+4).
        // Writeback with the base register in the list is UNDEFINED (as in QEMU).
        if w != 0 && list & (1 << rn) != 0 { return i }
        if l == 0 {
            i.op = op == 1 ? .stm : .stmdb
        } else {
            i.op = op == 1 ? .ldm : .ldmdb
            if list & 0x8000 != 0 { i.flags |= F.branch }
        }
        i.n = UInt8(rn); i.imm = list
        if w != 0 { i.flags |= F.wb }
        return i
    }

    static func decodeDualExcl(_ hw1: UInt32, _ hw2: UInt32, _ pc: UInt32, _ i: inout Insn) -> Insn {
        let p = (hw1 >> 8) & 1, u = (hw1 >> 7) & 1, w = (hw1 >> 5) & 1, l = (hw1 >> 4) & 1
        let rn = UInt8(hw1 & 15), rt = UInt8(hw2 >> 12), rt2 = UInt8((hw2 >> 8) & 15)
        if p == 1 || w == 1 {
            // LDRD / STRD immediate (and literal)
            let off = (hw2 & 0xFF) << 2
            let imm = u != 0 ? off : 0 &- off
            i.d = rt; i.a = rt2
            if l == 1 {
                if rt == 15 || rt2 == 15 { return i }
                i.op = .ldrd
                if rn == 15 {
                    // literal. With writeback (UNPREDICTABLE) QEMU writes the new base to PC,
                    // i.e. branches there after the load: x = 3, a = target low byte in m/x...
                    let base = (pc &+ 4) & ~3
                    i.n = UInt8(S.zero); i.imm = p == 1 ? base &+ imm : base; i.x = 0
                    if w == 1 {
                        i.x = 3; i.flags |= F.branch
                        i.m = UInt8(hw2 & 0xFF); i.a = rt2
                        if p == 0 { i.x = u == 1 ? 4 : 5 }   // post-indexed: target = base +/- off
                    }
                    return i
                }
            } else {
                if rt == 15 || rt2 == 15 || rn == 15 { return i }
                i.op = .strd
            }
            i.n = rn; i.imm = imm
            i.x = w == 0 ? 0 : (p == 1 ? 1 : 2)
            return i
        }
        let opA = (hw1 >> 7) & 3, opB = (hw1 >> 4) & 3, op3 = (hw2 >> 4) & 15
        if rn == 15 && !(opA == 1 && opB == 1 && op3 < 2) { return i }
        if opA == 0 && opB == 0 {
            // STREX (TT when Rt == 15: not supported)
            if rt == 15 || rt == 13 || rt2 == 15 || rt2 == 13 || rt2 == rn || rt2 == rt { return i }
            i.op = .strex; i.a = rt2; i.d = rt; i.n = rn; i.imm = (hw2 & 0xFF) << 2
            return i
        }
        if opA == 0 && opB == 1 {
            if rt == 15 || rt == 13 || rt2 != 15 { return i }
            i.op = .ldrex; i.d = rt; i.n = rn; i.imm = (hw2 & 0xFF) << 2
            return i
        }
        if opA == 1 && opB == 0 {
            let rd = UInt8(hw2 & 15)
            i.d = rt; i.n = rn
            switch op3 {
            case 4, 5, 12, 13, 14:
                if rd == 15 || rd == 13 || rt == 15 || rt == 13 || rd == rn || rd == rt { return i }
                if rt2 != 15 { return i }
                i.a = rd
                i.op = op3 == 4 || op3 == 12 ? .strexb : (op3 == 5 || op3 == 13 ? .strexh : .strex)
            case 8, 9, 10:
                if rt == 15 || rt == 13 || hw2 & 0x0F0F != 0x0F0F { return i }
                i.op = op3 == 8 ? .stlb : (op3 == 9 ? .stlh : .stl)
            default:
                return i
            }
            return i
        }
        if opA == 1 && opB == 1 {
            switch op3 {
            case 0, 1:
                if hw2 & 0xFF00 != 0xF000 { return i }
                let rm = UInt8(hw2 & 15)
                if rm == 15 || rm == 13 || rn == 13 { return i }
                i.op = op3 == 0 ? .tbb : .tbh; i.n = rn; i.m = rm; i.flags = F.branch
            case 4, 5, 12, 13, 14:
                if rt == 15 || rt == 13 || hw2 & 0x0F0F != 0x0F0F { return i }
                i.op = op3 == 4 || op3 == 12 ? .ldrexb : (op3 == 5 || op3 == 13 ? .ldrexh : .ldrex)
                i.d = rt; i.n = rn; i.imm = 0
            case 8, 9, 10:
                if rt == 15 || rt == 13 || hw2 & 0x0F0F != 0x0F0F { return i }
                i.op = op3 == 8 ? .ldab : (op3 == 9 ? .ldah : .lda)
                i.d = rt; i.n = rn
            default:
                return i
            }
            return i
        }
        return i
    }

    static func decodeImmShift(_ type: UInt32, _ imm5: UInt32) -> (UInt8, UInt8) {
        switch type {
        case 0: return (0, UInt8(imm5))
        case 1: return (1, UInt8(imm5 == 0 ? 32 : imm5))
        case 2: return (2, UInt8(imm5 == 0 ? 32 : imm5))
        default: return imm5 == 0 ? (4, 1) : (3, UInt8(imm5))
        }
    }

    static func decodeDPShiftedReg(_ hw1: UInt32, _ hw2: UInt32, _ i: inout Insn) -> Insn {
        let op = (hw1 >> 5) & 15, s = (hw1 >> 4) & 1
        let rn = UInt8(hw1 & 15), rd = UInt8((hw2 >> 8) & 15), rm = UInt8(hw2 & 15)
        if hw2 & 0x8000 != 0 { return i }
        let imm5 = ((hw2 >> 12) & 7) << 2 | (hw2 >> 6) & 3
        let (t, amt) = decodeImmShift((hw2 >> 4) & 3, imm5)
        i.n = rn; i.d = rd; i.m = rm; i.x = t; i.a = amt
        if s != 0 { i.flags = F.s }
        let plain = t == 0 && amt == 0
        // SP operands (UNPREDICTABLE in several forms) are executed like ordinary registers, as
        // QEMU does; PC operands are UNDEFINED here except where they select another instruction.
        if rm == 15 { return i }
        switch op {
        case 0:
            if rd == 15 && s != 0 { i.op = .tstR; if rn == 15 { i.op = .undef }; return i }
            i.op = .andR
        case 1: i.op = .bicR
        case 2:
            if rn == 15 {
                i.op = plain && s == 0 ? .movRR : .movR
                if rd == 15 { i.op = .undef }
                return i
            }
            i.op = .orrR
        case 3:
            if rn == 15 { i.op = .mvnR; if rd == 15 { i.op = .undef }; return i }
            i.op = .ornR
        case 4:
            if rd == 15 && s != 0 { i.op = .teqR; if rn == 15 { i.op = .undef }; return i }
            i.op = .eorR
        case 6:
            if s != 0 || (hw2 >> 4) & 1 != 0 || rd == 15 || rn == 15 { return i }
            // PKHBT (tb=0, LSL) / PKHTB (tb=1, ASR)
            let tb = (hw2 >> 5) & 1
            i.op = .pkh; i.x = UInt8(tb)
            i.a = tb == 0 ? UInt8(imm5) : UInt8(imm5 == 0 ? 32 : imm5)
            return i
        case 8:
            if rd == 15 && s != 0 { i.op = .cmnR; if rn == 15 { i.op = .undef }; return i }
            i.op = plain ? .addRR : .addR
        case 10: i.op = .adcR
        case 11: i.op = .sbcR
        case 13:
            if rd == 15 && s != 0 { i.op = plain ? .cmpRR : .cmpR; if rn == 15 { i.op = .undef }; return i }
            i.op = plain ? .subRR : .subR
        case 14: i.op = .rsbR
        default:
            return i
        }
        if rd == 15 || rn == 15 { i.op = .undef }
        return i
    }

    static func decodeDPModImm(_ hw1: UInt32, _ hw2: UInt32, _ i: inout Insn) -> Insn {
        let op = (hw1 >> 5) & 15, s = (hw1 >> 4) & 1
        let rn = UInt8(hw1 & 15), rd = UInt8((hw2 >> 8) & 15)
        let imm12 = ((hw1 >> 10) & 1) << 11 | ((hw2 >> 12) & 7) << 8 | (hw2 & 0xFF)
        guard let (imm, carry) = thumbExpandImm(imm12) else { return i }
        i.n = rn; i.d = rd; i.imm = imm; i.x = carry
        if s != 0 { i.flags = F.s }
        switch op {
        case 0:
            if rd == 15 && s != 0 { i.op = .tstI; if rn == 15 { i.op = .undef }; return i }
            i.op = .andI
        case 1: i.op = .bicI
        case 2:
            if rn == 15 { i.op = .movI; if rd == 15 { i.op = .undef }; return i }
            i.op = .orrI
        case 3:
            if rn == 15 { i.op = .mvnI; if rd == 15 { i.op = .undef }; return i }
            i.op = .ornI
        case 4:
            if rd == 15 && s != 0 { i.op = .teqI; if rn == 15 { i.op = .undef }; return i }
            i.op = .eorI
        case 8:
            if rd == 15 && s != 0 { i.op = .cmnI; if rn == 15 { i.op = .undef }; return i }
            i.op = .addI
        case 10: i.op = .adcI
        case 11: i.op = .sbcI
        case 13:
            if rd == 15 && s != 0 { i.op = .cmpI; if rn == 15 { i.op = .undef }; return i }
            i.op = .subI
        case 14: i.op = .rsbI
        default: return i
        }
        if rd == 15 || rn == 15 { i.op = .undef }
        return i
    }

    static func decodeDPPlainImm(_ hw1: UInt32, _ hw2: UInt32, _ pc: UInt32, _ i: inout Insn) -> Insn {
        let op = (hw1 >> 4) & 31
        let rn = UInt8(hw1 & 15), rd = UInt8((hw2 >> 8) & 15)
        let imm12 = ((hw1 >> 10) & 1) << 11 | ((hw2 >> 12) & 7) << 8 | (hw2 & 0xFF)
        let bad: (UInt8) -> Bool = { $0 == 15 }
        if hw2 & 0x8000 != 0 { return i }
        if op >= 16 && (hw1 & 0x0400 != 0 || hw2 & 0x20 != 0) { return i }   // (0) bits in saturate / bitfield encodings
        i.d = rd; i.n = rn
        switch op {
        case 0, 10:   // ADDW / SUBW / ADR
            if rn == 15 {
                if bad(rd) { return i }
                let base = (pc &+ 4) & ~3
                i.op = .movI; i.imm = op == 0 ? base &+ imm12 : base &- imm12
                return i
            }
            if rd == 15 { return i }
            i.op = op == 0 ? .addI : .subI; i.imm = imm12
        case 4, 12:   // MOVW / MOVT
            if bad(rd) { return i }
            i.imm = (hw1 & 15) << 12 | imm12
            i.op = op == 4 ? .movw : .movt
        case 16, 18, 24, 26:  // SSAT / SSAT16 / USAT / USAT16
            if bad(rd) || bad(rn) { return i }
            let sh = (hw1 >> 5) & 1
            let imm5 = ((hw2 >> 12) & 7) << 2 | (hw2 >> 6) & 3
            let sat = hw2 & 31
            let signed = op < 24
            if sh == 1 && imm5 == 0 {
                // 16-bit saturate
                if hw2 & 0x30 != 0 { return i }
                i.op = signed ? .ssat16 : .usat16
                i.a = UInt8(signed ? (sat & 15) + 1 : sat & 15)
                return i
            }
            i.op = signed ? .ssat : .usat
            i.a = UInt8(signed ? sat + 1 : sat)
            let (t, amt) = decodeImmShift(sh << 1, imm5)
            i.x = t; i.m = amt   // shift type, amount
        case 20, 28:  // SBFX / UBFX
            if bad(rd) || bad(rn) { return i }
            let lsb = ((hw2 >> 12) & 7) << 2 | (hw2 >> 6) & 3
            let w = (hw2 & 31) + 1
            if lsb + w > 32 { return i }
            i.op = op == 20 ? .sbfx : .ubfx; i.a = UInt8(lsb); i.x = UInt8(w)
        case 22:      // BFI / BFC
            if bad(rd) { return i }
            let lsb = ((hw2 >> 12) & 7) << 2 | (hw2 >> 6) & 3
            let msb = hw2 & 31
            if msb < lsb { return i }
            i.op = .bfi; i.a = UInt8(lsb); i.x = UInt8(msb - lsb + 1)
            if rn == 15 { i.n = UInt8(S.zero) }
        default:
            return i
        }
        return i
    }

    static func decodeBranchMisc(_ hw1: UInt32, _ hw2: UInt32, _ pc: UInt32, _ i: inout Insn) -> Insn {
        let op1 = (hw2 >> 12) & 7
        let s = (hw1 >> 10) & 1, j1 = (hw2 >> 13) & 1, j2 = (hw2 >> 11) & 1
        if op1 & 5 == 0 {
            // B<cond> T3 or misc control
            if (hw1 >> 7) & 7 != 7 {
                let imm = s << 20 | j2 << 19 | j1 << 18 | (hw1 & 0x3F) << 12 | (hw2 & 0x7FF) << 1
                i.op = .bcond; i.a = UInt8((hw1 >> 6) & 15); i.flags = F.branch
                i.imm = pc &+ 4 &+ signExtend(imm, 21)
                return i
            }
            let op = (hw1 >> 4) & 0x7F
            switch op {
            case 0x38:         // MSR
                let rn = UInt8(hw1 & 15)
                if rn == 15 { return i }
                i.op = .msr; i.n = rn; i.imm = hw2 & 0xFF; i.x = UInt8((hw2 >> 10) & 3)
                if hw2 & 0xF300 != 0x8000 { return Insn(.undef, len: 4, raw: i.raw) }
                return i
            case 0x3A:         // hints (NOP, YIELD, WFE, WFI, SEV, DBG)
                if hw1 == 0xF3AF && hw2 & 0xFF00 == 0x8000 { i.op = .nop }
                return i
            case 0x3B:         // misc control: CLREX, DSB, DMB, ISB
                if hw1 != 0xF3BF || hw2 & 0xFF00 != 0x8F00 { return i }
                switch (hw2 >> 4) & 15 {
                case 2, 4, 5, 6: i.op = .nop
                default: break
                }
                return i
            case 0x3E:         // MRS
                let rd = UInt8((hw2 >> 8) & 15)
                if rd == 15 || hw1 & 15 != 15 { return i }
                if hw2 & 0xF000 != 0x8000 { return i }
                i.op = .mrs; i.d = rd; i.imm = hw2 & 0xFF
                return i
            case 0x7F:
                if op1 == 2 { i.op = .udf; i.imm = (hw1 & 15) << 12 | (hw2 & 0xFFF); return i }
                return i
            default:
                return i
            }
        }
        let i1 = ~(j1 ^ s) & 1, i2 = ~(j2 ^ s) & 1
        let imm = s << 24 | i1 << 23 | i2 << 22 | (hw1 & 0x3FF) << 12 | (hw2 & 0x7FF) << 1
        let target = pc &+ 4 &+ signExtend(imm, 25)
        if op1 & 5 == 1 { i.op = .b; i.imm = target; i.flags = F.branch; return i }
        if op1 & 5 == 5 { i.op = .bl; i.imm = target; i.flags = F.branch; return i }
        return i   // BLX immediate: ARM state, UNDEFINED on M-profile
    }

    static func decodeLoadStore(_ hw1: UInt32, _ hw2: UInt32, _ pc: UInt32, _ i: inout Insn) -> Insn {
        let sgn = (hw1 >> 8) & 1, up = (hw1 >> 7) & 1, size = (hw1 >> 5) & 3, l = (hw1 >> 4) & 1
        let rn = UInt8(hw1 & 15), rt = UInt8(hw2 >> 12)
        if size == 3 { return i }
        if sgn == 1 && (l == 0 || size == 2) { return i }
        // op tables indexed [store/load][size][signed]
        let kind: Int = l == 0 ? Int(size) + 5 : (size == 2 ? 0 : (size == 0 ? (sgn == 0 ? 1 : 3) : (sgn == 0 ? 2 : 4)))
        // kind: 0 ldr, 1 ldrb, 2 ldrh, 3 ldrsb, 4 ldrsh, 5 strb, 6 strh, 7 str
        let opsI: [Op] = [.ldrI, .ldrbI, .ldrhI, .ldrsbI, .ldrshI, .strbI, .strhI, .strI]
        let opsW: [Op] = [.ldrW, .ldrbW, .ldrhW, .ldrsbW, .ldrshW, .strbW, .strhW, .strW]
        let opsR: [Op] = [.ldrR, .ldrbR, .ldrhR, .ldrsbR, .ldrshR, .strbR, .strhR, .strR]
        let isLoad = l == 1
        let hint = isLoad && rt == 15 && kind != 0     // PLD / PLI / memory hints
        i.d = rt; i.n = rn
        if rn == 15 {
            if !isLoad { return i }
            let off = hw2 & 0xFFF
            let base = (pc &+ 4) & ~3
            i.n = UInt8(S.zero); i.imm = up != 0 ? base &+ off : base &- off
            if hint { i.op = .nop; return i }
            i.op = opsI[kind]
            if rt == 15 { i.op = .ldrPC; i.x = 0; i.flags = F.branch }
            return i
        }
        if up == 1 {
            i.imm = hw2 & 0xFFF
            if hint { i.op = .nop; return i }
            if rt == 15 {
                if !isLoad { return i }
                i.op = .ldrPC; i.x = 0; i.flags = F.branch; return i
            }
            i.op = opsI[kind]
            if !isLoad && rt == 15 { i.op = .undef }
            return i
        }
        if hw2 & 0x0FC0 == 0 {
            // register offset
            let rm = UInt8(hw2 & 15)
            if rm == 13 || rm == 15 { return i }
            i.m = rm; i.a = UInt8((hw2 >> 4) & 3)
            if hint { i.op = .nop; return i }
            if rt == 15 {
                if !isLoad { return i }
                i.op = .ldrPC; i.x = 3; i.flags = F.branch; return i
            }
            i.op = opsR[kind]
            return i
        }
        if hw2 & 0x0800 == 0 { return i }
        let p = (hw2 >> 10) & 1, u = (hw2 >> 9) & 1, w = (hw2 >> 8) & 1
        let off = hw2 & 0xFF
        let imm = u != 0 ? off : 0 &- off
        if p == 0 && w == 0 { return i }
        i.imm = imm
        if p == 1 && w == 0 {
            // negative offset, or unprivileged (LDRT etc: same as normal accesses when privileged)
            if hint { i.op = .nop; return i }
            if rt == 15 {
                if !isLoad || u == 1 { return i }
                i.op = .ldrPC; i.x = 0; i.flags = F.branch; return i
            }
            i.op = opsI[kind]
            return i
        }
        if rt == 15 {
            if !isLoad || kind != 0 { return i }
            i.op = .ldrPC; i.x = p == 1 ? 1 : 2; i.flags = F.branch; return i
        }
        i.op = opsW[kind]; i.x = p == 1 ? 1 : 2
        return i
    }

    static func decodeDPReg(_ hw1: UInt32, _ hw2: UInt32, _ i: inout Insn) -> Insn {
        if hw2 & 0xF000 != 0xF000 { return i }
        let op1 = (hw1 >> 4) & 15, op2 = (hw2 >> 4) & 15
        let rn = UInt8(hw1 & 15), rd = UInt8((hw2 >> 8) & 15), rm = UInt8(hw2 & 15)
        let bad: (UInt8) -> Bool = { $0 == 15 }
        i.d = rd; i.n = rn; i.m = rm
        if op1 < 8 && op2 == 0 {
            // LSL/LSR/ASR/ROR register
            if bad(rd) || bad(rn) || bad(rm) { return i }
            let ops: [Op] = [.lslRR, .lsrRR, .asrRR, .rorRR]
            i.op = ops[Int(op1 >> 1)]
            if op1 & 1 != 0 { i.flags = F.s }
            return i
        }
        if op1 < 6 && op2 >= 8 && op2 & 4 == 0 {
            // extend (and add)
            if bad(rd) || bad(rm) { return i }
            let ops: [Op] = [.sxtah, .uxtah, .sxtab16, .uxtab16, .sxtab, .uxtab]
            i.op = ops[Int(op1)]
            i.x = UInt8(((hw2 >> 4) & 3) * 8)
            if rn == 15 { i.n = UInt8(S.zero) }
            return i
        }
        if op1 >= 8 && op2 < 8 {
            // parallel add/subtract
            if bad(rd) || bad(rn) || bad(rm) { return i }
            let pre = op2 & 7
            if pre == 3 || pre == 7 || (op1 & 7) == 3 || (op1 & 7) == 7 { return i }
            i.op = .parallel; i.x = UInt8(op1 & 7); i.a = UInt8(pre)
            return i
        }
        if op1 >= 8 && op1 < 12 && op2 >= 8 && op2 < 12 {
            if bad(rd) || bad(rn) || bad(rm) { return i }
            switch (op1 & 3, op2 & 3) {
            case (0, 0): i.op = .qadd
            case (0, 1): i.op = .qdadd
            case (0, 2): i.op = .qsub
            case (0, 3): i.op = .qdsub
            case (1, 0): i.op = .rev; i.m = rm
            case (1, 1): i.op = .rev16
            case (1, 2): i.op = .rbit
            case (1, 3): i.op = .revsh
            case (2, 0): i.op = .sel
            case (3, 0): i.op = .clz
            default: return i
            }
            return i
        }
        return i
    }

    static func decodeMul(_ hw1: UInt32, _ hw2: UInt32, _ i: inout Insn) -> Insn {
        let op1 = (hw1 >> 4) & 7, op2 = (hw2 >> 4) & 3
        let rn = UInt8(hw1 & 15), ra = UInt8(hw2 >> 12), rd = UInt8((hw2 >> 8) & 15), rm = UInt8(hw2 & 15)
        let bad: (UInt8) -> Bool = { $0 == 15 }
        if hw2 & 0xC0 != 0 { return i }
        if bad(rd) || bad(rn) || bad(rm) { return i }
        i.d = rd; i.n = rn; i.m = rm; i.a = ra
        let acc = ra != 15
        switch op1 {
        case 0:
            if op2 == 0 { i.op = acc ? .mla : .mul }
            else if op2 == 1 { if !acc { return i }; i.op = .mls }
        case 1: i.op = acc ? .smlaxy : .smulxy; i.x = UInt8(op2)        // x bit1 = N top, bit0 = M top
        case 2: if op2 > 1 { return i }; i.op = acc ? .smlad : .smuad; i.x = UInt8(op2)
        case 3: if op2 > 1 { return i }; i.op = acc ? .smlawy : .smulwy; i.x = UInt8(op2)
        case 4: if op2 > 1 { return i }; i.op = acc ? .smlsd : .smusd; i.x = UInt8(op2)
        case 5: if op2 > 1 { return i }; i.op = acc ? .smmla : .smmul; i.x = UInt8(op2)
        case 6: if op2 > 1 || !acc { return i }; i.op = .smmls; i.x = UInt8(op2)
        default: if op2 != 0 { return i }; i.op = acc ? .usada8 : .usad8
        }
        if !acc { i.a = UInt8(S.zero) }
        return i
    }

    static func decodeLongMul(_ hw1: UInt32, _ hw2: UInt32, _ i: inout Insn) -> Insn {
        let op1 = (hw1 >> 4) & 7, op2 = (hw2 >> 4) & 15
        let rn = UInt8(hw1 & 15), rlo = UInt8(hw2 >> 12), rhi = UInt8((hw2 >> 8) & 15), rm = UInt8(hw2 & 15)
        let bad: (UInt8) -> Bool = { $0 == 15 }
        i.n = rn; i.m = rm; i.d = rlo; i.a = rhi
        switch (op1, op2) {
        case (1, 15), (3, 15):
            if rlo != 15 || bad(rhi) || bad(rn) || bad(rm) { return i }
            i.op = op1 == 1 ? .sdiv : .udiv; i.d = rhi
            return i
        case (0, 0): i.op = .smull
        case (2, 0): i.op = .umull
        case (4, 0): i.op = .smlal
        case (6, 0): i.op = .umlal
        case (6, 6): i.op = .umaal
        case (4, 8...11): i.op = .smlalxy; i.x = UInt8(op2 & 3)
        case (4, 12...13): i.op = .smlald; i.x = UInt8(op2 & 1)
        case (5, 12...13): i.op = .smlsld; i.x = UInt8(op2 & 1)
        default: return i
        }
        if bad(rlo) || bad(rhi) || bad(rn) || bad(rm) { i.op = .undef }
        return i
    }
}
