// VFP.swift - FPv5 (single + double precision) decode and execution.

enum VFPDecoder {
    static func decode(_ hw1: UInt32, _ hw2: UInt32, _ pc: UInt32, _ i: inout Insn) -> Insn {
        let cp = (hw2 >> 8) & 15
        guard cp == 10 || cp == 11 else { return i }
        let dbl = cp == 11
        let t = (hw1 >> 12) & 1
        let D = (hw1 >> 6) & 1, N = (hw2 >> 7) & 1, M = (hw2 >> 5) & 1
        let vd = (hw2 >> 12) & 15, vn = hw1 & 15, vm = hw2 & 15
        let sd = UInt8(vd << 1 | D), sn = UInt8(vn << 1 | N), sm = UInt8(vm << 1 | M)
        let dd = D << 4 | vd, dn = N << 4 | vn, dm = M << 4 | vm
        i.flags = F.fp | (dbl ? F.dbl : 0)
        // register index in the instruction's own precision; nil -> D16-D31 (absent)
        func rd() -> UInt8? { dbl ? (dd < 16 ? UInt8(dd) : nil) : sd }
        func rn() -> UInt8? { dbl ? (dn < 16 ? UInt8(dn) : nil) : sn }
        func rm() -> UInt8? { dbl ? (dm < 16 ? UInt8(dm) : nil) : sm }

        if t == 0 && hw1 & 0x0E00 == 0x0C00 {
            // extension register load/store, 64-bit transfers
            let opc = (hw1 >> 4) & 0x1F
            if opc & 0x1E == 0x04 {
                if hw2 & 0xD0 != 0x10 { return i }
                let rt = UInt8(hw2 >> 12), rt2 = UInt8(hw1 & 15), l = (hw1 >> 4) & 1
                if l == 1 && (rt == 15 || rt2 == 15) { return i }
                i.d = rt; i.a = rt2
                if !dbl {
                    if sm == 31 { return i }
                    i.m = sm; i.op = l == 1 ? .vmov2RS : .vmov2SR
                } else {
                    guard let m = rm() else { return i }
                    i.m = m; i.op = l == 1 ? .vmovRD : .vmovDR
                }
                return i
            }
            let p = (hw1 >> 8) & 1, u = (hw1 >> 7) & 1, w = (hw1 >> 5) & 1, l = (hw1 >> 4) & 1
            let rnum = UInt8(hw1 & 15), imm8 = hw2 & 0xFF
            let first: UInt8
            if dbl { guard dd < 16 else { return i }; first = UInt8(dd * 2) } else { first = sd }
            if p == 1 && w == 0 {
                let off = imm8 << 2
                i.op = l == 1 ? .vldr : .vstr
                i.d = first
                if rnum == 15 {
                    if l == 0 { return Insn(.undef, len: 4, raw: i.raw) }
                    i.n = UInt8(S.zero); i.imm = u == 1 ? ((pc &+ 4) & ~3) &+ off : ((pc &+ 4) & ~3) &- off
                } else {
                    i.n = rnum; i.imm = u == 1 ? off : 0 &- off
                }
                return i
            }
            if (p == 0 && u == 1) || (p == 1 && u == 0 && w == 1) {
                if rnum == 15 { return i }
                var words: UInt32
                if dbl {
                    let regs = imm8 / 2
                    if regs == 0 || regs > 16 || dd + regs > 16 { return i }
                    words = regs * 2
                } else {
                    if imm8 == 0 || UInt32(sd) + imm8 > 32 { return i }
                    words = imm8
                }
                i.op = l == 1 ? .vldm : .vstm
                i.d = first; i.n = rnum; i.a = UInt8(words); i.imm = imm8 << 2; i.x = UInt8(p)
                if w == 1 { i.flags |= F.wb }
                return i
            }
            return i
        }

        if t == 0 && hw1 & 0x0F00 == 0x0E00 {
            if hw2 & 0x10 != 0 { return decodeTransfer(hw1, hw2, dbl, &i) }
            let o1 = (hw1 >> 7) & 1, o2 = (hw1 >> 4) & 3, o3 = (hw2 >> 6) & 1
            if !(o1 == 1 && o2 == 3) {
                guard let d = rd(), let n = rn(), let m = rm() else { return i }
                i.d = d; i.n = n; i.m = m; i.op = .vfp3
                let k: V3?
                switch (o1, o2) {
                case (0, 0): k = o3 == 0 ? .mla : .mls
                case (0, 1): k = o3 == 0 ? .nmls : .nmla
                case (0, 2): k = o3 == 0 ? .mul : .nmul
                case (0, 3): k = o3 == 0 ? .add : .sub
                case (1, 0): k = o3 == 0 ? .div : nil
                case (1, 1): k = o3 == 0 ? .fnms : .fnma
                case (1, 2): k = o3 == 0 ? .fma : .fms
                default: k = nil
                }
                guard let kind = k else { return Insn(.undef, len: 4, raw: i.raw) }
                i.x = kind.rawValue
                return i
            }
            if o3 == 0 {
                // VMOV immediate
                if hw2 & 0xA0 != 0 { return i }
                guard let d = rd() else { return i }
                let imm8 = (hw1 & 15) << 4 | (hw2 & 15)
                let a = (imm8 >> 7) & 1, b = (imm8 >> 6) & 1, cdefgh = imm8 & 0x3F
                if dbl {
                    // high word: a : NOT(b) : bbbbbbbb : cdefgh : 0...
                    i.imm = a << 31 | (b ^ 1) << 30 | (b != 0 ? 0xFF : 0) << 22 | cdefgh << 16
                } else {
                    i.imm = a << 31 | (b ^ 1) << 30 | (b != 0 ? 0x1F : 0) << 25 | cdefgh << 19
                }
                i.op = .vmovImm; i.d = d
                return i
            }
            let opc2 = hw1 & 15, op7 = (hw2 >> 7) & 1
            switch opc2 {
            case 0, 1:
                guard let d = rd(), let m = rm() else { return i }
                i.d = d; i.m = m
                if opc2 == 0 && op7 == 0 { i.op = .vmovReg; return i }
                i.op = .vfp2
                i.x = (opc2 == 0 ? V2.abs : (op7 == 0 ? V2.neg : V2.sqrt)).rawValue
                return i
            case 2:
                // VCVTB/VCVTT half -> single/double
                guard let d = rd() else { return i }
                i.op = .vcvt; i.x = VC.h2f.rawValue; i.d = d; i.m = sm; i.a = UInt8(op7)
                return i
            case 3:
                // VCVTB/VCVTT single/double -> half
                guard let m = rm() else { return i }
                i.op = .vcvt; i.x = VC.f2h.rawValue; i.d = sd; i.m = m; i.a = UInt8(op7)
                return i
            case 4, 5:
                guard let d = rd() else { return i }
                i.op = .vcmp; i.d = d; i.x = UInt8(op7)
                if opc2 == 5 {
                    if hw2 & 0x2F != 0 { return Insn(.undef, len: 4, raw: i.raw) }
                    i.x |= 2
                } else {
                    guard let m = rm() else { return i }
                    i.m = m
                }
                return i
            case 6, 7:
                if opc2 == 7 && op7 == 1 {
                    // VCVT between single and double
                    if dbl { guard let m = rm() else { return i }; i.d = sd; i.m = m; i.x = VC.f64f32.rawValue }
                    else { guard dd < 16 else { return i }; i.d = UInt8(dd); i.m = sm; i.x = VC.f32f64.rawValue }
                    i.op = .vcvt
                    return i
                }
                guard let d = rd(), let m = rm() else { return i }
                i.op = .vfp2; i.d = d; i.m = m
                i.x = (opc2 == 6 ? (op7 == 0 ? V2.rintR : V2.rintZ) : V2.rintX).rawValue
                return i
            case 8:
                guard let d = rd() else { return i }
                i.op = .vcvt; i.d = d; i.m = sm
                i.x = (op7 == 1 ? VC.toFloatS : VC.toFloatU).rawValue
                return i
            case 10, 11, 14, 15:
                guard let d = rd() else { return i }
                let toFixed = opc2 & 4 != 0, unsigned = opc2 & 1 != 0, size: UInt32 = op7 == 1 ? 32 : 16
                let imm5 = (hw2 & 15) << 1 | (hw2 >> 5) & 1
                if imm5 > size { return i }
                let fbits = size - imm5
                i.op = .vcvt; i.d = d; i.m = d; i.a = UInt8(fbits)
                let kind: VC
                switch (toFixed, unsigned, size) {
                case (false, false, 16): kind = .fixToFloatS16
                case (false, true, 16): kind = .fixToFloatU16
                case (false, false, _): kind = .fixToFloatS32
                case (false, true, _): kind = .fixToFloatU32
                case (true, false, 16): kind = .floatToFixS16
                case (true, true, 16): kind = .floatToFixU16
                case (true, false, _): kind = .floatToFixS32
                default: kind = .floatToFixU32
                }
                i.x = kind.rawValue
                return i
            case 12, 13:
                guard let m = rm() else { return i }
                i.op = .vcvt; i.d = sd; i.m = m; i.a = UInt8(op7)
                i.x = (opc2 == 13 ? VC.toIntS : VC.toIntU).rawValue
                return i
            default:
                return i
            }
        }

        if t == 1 && hw1 & 0x0F00 == 0x0E00 && hw2 & 0x10 == 0 {
            // ARMv8 floating-point extensions
            if hw1 & 0xFF80 == 0xFE00 && hw2 & 0x40 == 0 {
                guard let d = rd(), let n = rn(), let m = rm() else { return i }
                i.op = .vsel; i.d = d; i.n = n; i.m = m; i.x = UInt8((hw1 >> 4) & 3)
                return i
            }
            if hw1 & 0xFFB0 == 0xFE80 {
                guard let d = rd(), let n = rn(), let m = rm() else { return i }
                i.op = .vfp3; i.d = d; i.n = n; i.m = m
                i.x = (hw2 & 0x40 == 0 ? V3.maxnm : V3.minnm).rawValue
                return i
            }
            if hw1 & 0xFFBC == 0xFEB8 && hw2 & 0xC0 == 0x40 {
                guard let d = rd(), let m = rm() else { return i }
                i.op = .vfp2; i.d = d; i.m = m
                let kinds: [V2] = [.rintA, .rintN, .rintP, .rintM]
                i.x = kinds[Int(hw1 & 3)].rawValue
                return i
            }
            if hw1 & 0xFFBC == 0xFEBC && hw2 & 0x40 == 0x40 {
                guard let m = rm() else { return i }
                i.op = .vcvt; i.d = sd; i.m = m
                i.x = ((hw2 >> 7) & 1 == 1 ? VC.toIntSDir : VC.toIntUDir).rawValue
                let rm: [UInt8] = [4, 0, 1, 2]     // A, N, P, M -> rounding mode codes
                i.a = rm[Int(hw1 & 3)]
                return i
            }
        }
        return i
    }

    static func decodeTransfer(_ hw1: UInt32, _ hw2: UInt32, _ dbl: Bool, _ i: inout Insn) -> Insn {
        let rt = UInt8(hw2 >> 12)
        let l = (hw1 >> 4) & 1
        if !dbl {
            if hw1 & 0x00E0 == 0 && hw2 & 0x7F == 0x10 {
                if rt == 15 && l == 1 { return i }
                let sn = UInt8((hw1 & 15) << 1 | (hw2 >> 7) & 1)
                if l == 1 { i.op = .vmovRS; i.d = rt; i.n = sn } else { i.op = .vmovSR; i.d = sn; i.n = rt }
                return i
            }
            if hw1 & 0x00E0 == 0x00E0 && hw2 & 0xFF == 0x10 {
                if hw1 & 15 != 1 { return i }   // only FPSCR
                if l == 1 { i.op = .vmrs; i.d = rt } else { if rt == 15 { return i }; i.op = .vmsr; i.n = rt }
                return i
            }
            return i
        }
        // 32-bit scalar <-> core register
        if hw2 & 0x7F == 0x10 && hw1 & 0x80 == 0 && hw1 & 0x40 == 0 {
            if rt == 15 && l == 1 { return i }
            let dreg = ((hw2 >> 7) & 1) << 4 | (hw1 & 15)
            if dreg >= 16 { return i }
            let s = UInt8(dreg * 2 + ((hw1 >> 5) & 1))
            if l == 1 { i.op = .vmovRS; i.d = rt; i.n = s } else { i.op = .vmovSR; i.d = s; i.n = rt }
            i.flags &= ~F.dbl
            return i
        }
        return i
    }
}

extension CortexM {
    @inline(__always) func fpGet(_ r: UInt8, _ dbl: Bool) -> UInt64 {
        if dbl { let k = Int(r) * 2; return UInt64(fp[k + 1]) << 32 | UInt64(fp[k]) }
        return UInt64(fp[Int(r)])
    }
    @inline(__always) func fpSet(_ r: UInt8, _ dbl: Bool, _ v: UInt64) {
        if dbl {
            let k = Int(r) * 2
            fp[k] = UInt32(truncatingIfNeeded: v); fp[k + 1] = UInt32(truncatingIfNeeded: v >> 32)
        } else {
            fp[Int(r)] = UInt32(truncatingIfNeeded: v)
        }
    }

    /// Single-precision fused multiply-add on the host FPU (Float.addingProduct) when the
    /// operands and result are all normal in round-to-nearest; otherwise nil (soft path).
    func fastFMA32(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ sf: inout SoftFloat) -> UInt32? {
        guard sf.mode == 0 else { return nil }
        func normal(_ x: UInt32) -> Bool { let e = (x >> 23) & 0xFF; return e != 0 && e != 0xFF }
        guard normal(a), normal(b), normal(c) else { return nil }
        let fa = Float(bitPattern: a), fb = Float(bitPattern: b), fc = Float(bitPattern: c)
        let r = fc.addingProduct(fa, fb)
        guard r.isFinite, r.magnitude > Float.leastNormalMagnitude else { return nil }
        // exactness: a*b is exact in Double; TwoSum gives the exact error of the addition
        let p = Double(fa) * Double(fb), cd = Double(fc)
        let s = p + cd
        let bb = s - p
        let err = (p - (s - bb)) + (cd - bb)
        if err != 0 || Double(r) != s { sf.flags |= FPExc.ixc }
        return r.bitPattern
    }

    func executeVFP(_ i: Insn, _ pc: UInt32) throws {
        let mem = memory
        // ARMv8-M lazy FP context (FPCCR.ASPEN = 1, Secure state): the first FP instruction
        // without an active context creates one: FPSCR <- FPDSCR, CONTROL.FPCA = SFPA = 1.
        if automaticFPContext && st[S.control] & (securityExtension ? 8 : 4) == 0 {
            st[S.fpscr] = st[S.fpdscr] & 0x07C0_0000
            st[S.control] |= securityExtension ? 0xC : 0x4
        }
        let dbl = i.flags & F.dbl != 0
        let fmt = dbl ? FPFormat.double : FPFormat.single
        switch i.op {
        case .vldr:
            let a = R(i.n) &+ i.imm
            if strictAlignment { try checkAlign(a, 3) }
            if dbl {
                let lo = try mem.read32(a), hi = try mem.read32(a &+ 4)
                fp[Int(i.d)] = lo; fp[Int(i.d) + 1] = hi
            } else { fp[Int(i.d)] = try mem.read32(a) }
        case .vstr:
            let a = R(i.n) &+ i.imm
            if strictAlignment { try checkAlign(a, 3) }
            try mem.write32(a, fp[Int(i.d)])
            if dbl { try mem.write32(a &+ 4, fp[Int(i.d) + 1]) }
        case .vldm, .vstm:
            let base = R(i.n)
            let start = i.x == 1 ? base &- i.imm : base
            if strictAlignment { try checkAlign(start, 3) }
            var addr = start
            for k in 0..<Int(i.a) {
                if i.op == .vldm { fp[Int(i.d) + k] = try mem.read32(addr) } else { try mem.write32(addr, fp[Int(i.d) + k]) }
                addr &+= 4
            }
            if i.flags & F.wb != 0 { W(i.n, i.x == 1 ? base &- i.imm : base &+ i.imm) }
        case .vmovSR: fp[Int(i.d)] = R(i.n)
        case .vmovRS: W(i.d, fp[Int(i.n)])
        case .vmov2SR: fp[Int(i.m)] = R(i.d); fp[Int(i.m) + 1] = R(i.a)
        case .vmov2RS: W(i.d, fp[Int(i.m)]); W(i.a, fp[Int(i.m) + 1])
        case .vmovDR: fp[Int(i.m) * 2] = R(i.d); fp[Int(i.m) * 2 + 1] = R(i.a)
        case .vmovRD: W(i.d, fp[Int(i.m) * 2]); W(i.a, fp[Int(i.m) * 2 + 1])
        case .vmovToScalar, .vmovFromScalar: throw CPUError.undefined(pc: pc, opcode: i.raw)
        case .vmovImm: fpSet(i.d, dbl, dbl ? UInt64(i.imm) << 32 : UInt64(i.imm))
        case .vmovReg: fpSet(i.d, dbl, fpGet(i.m, dbl))
        case .vmrs:
            let v = st[S.fpscr]
            if i.d == 15 {
                st[S.n] = v >> 31; st[S.z] = (v >> 30) & 1; st[S.c] = (v >> 29) & 1; st[S.v] = (v >> 28) & 1
            } else { W(i.d, v) }
        case .vmsr: st[S.fpscr] = R(i.n) & 0xF7C0_009F
        case .vsel:
            let pass: Bool
            switch i.x {
            case 0: pass = st[S.z] != 0
            case 1: pass = st[S.v] != 0
            case 2: pass = st[S.n] == st[S.v]
            default: pass = st[S.z] == 0 && st[S.n] == st[S.v]
            }
            fpSet(i.d, dbl, fpGet(pass ? i.n : i.m, dbl))
        case .vfp3:
            var sf = SoftFloat(fpscr: st[S.fpscr])
            let n = fpGet(i.n, dbl), m = fpGet(i.m, dbl), d = fpGet(i.d, dbl)
            let sb = fmt.signBit
            let r: UInt64
            switch V3(rawValue: i.x)! {
            case .add: r = sf.add(n, m, fmt)
            case .sub: r = sf.add(n, m, fmt, negateY: true)
            case .mul: r = sf.mul(n, m, fmt)
            case .nmul: r = sf.mul(n, m, fmt) ^ sb
            case .div: r = sf.div(n, m, fmt)
            case .mla: let p = sf.mul(n, m, fmt); r = sf.add(d, p, fmt)
            case .mls: let p = sf.mul(n, m, fmt) ^ sb; r = sf.add(d, p, fmt)
            case .nmla: let p = sf.mul(n, m, fmt) ^ sb; r = sf.add(d ^ sb, p, fmt)
            case .nmls: let p = sf.mul(n, m, fmt); r = sf.add(d ^ sb, p, fmt)
            case .fma, .fms, .fnma, .fnms:
                let k = V3(rawValue: i.x)!
                let nn = (k == .fms || k == .fnma) ? n ^ sb : n
                let dd = (k == .fnma || k == .fnms) ? d ^ sb : d
                if !dbl, let fast = fastFMA32(UInt32(nn), UInt32(m), UInt32(dd), &sf) { r = UInt64(fast) }
                else { r = sf.fma(nn, m, dd, fmt) }
            case .maxnm: r = sf.maxMinNum(n, m, fmt, isMax: true)
            case .minnm: r = sf.maxMinNum(n, m, fmt, isMax: false)
            }
            fpSet(i.d, dbl, r)
            st[S.fpscr] |= sf.flags
        case .vfp2:
            var sf = SoftFloat(fpscr: st[S.fpscr])
            let m = fpGet(i.m, dbl)
            let r: UInt64
            switch V2(rawValue: i.x)! {
            case .abs: r = m & ~fmt.signBit
            case .neg: r = m ^ fmt.signBit
            case .sqrt: r = sf.sqrt(m, fmt)
            case .rintR: r = sf.roundInt(m, fmt, rmode: sf.mode, exact: false)
            case .rintZ: r = sf.roundInt(m, fmt, rmode: 3, exact: false)
            case .rintX: r = sf.roundInt(m, fmt, rmode: sf.mode, exact: true)
            case .rintA: r = sf.roundInt(m, fmt, rmode: 4, exact: false)
            case .rintN: r = sf.roundInt(m, fmt, rmode: 0, exact: false)
            case .rintP: r = sf.roundInt(m, fmt, rmode: 1, exact: false)
            case .rintM: r = sf.roundInt(m, fmt, rmode: 2, exact: false)
            }
            fpSet(i.d, dbl, r)
            st[S.fpscr] |= sf.flags
        case .vcmp:
            var sf = SoftFloat(fpscr: st[S.fpscr])
            let d = fpGet(i.d, dbl), m: UInt64 = i.x & 2 != 0 ? 0 : fpGet(i.m, dbl)
            let nzcv = sf.compare(d, m, fmt, signalAll: i.x & 1 != 0)
            st[S.fpscr] = (st[S.fpscr] & 0x0FFF_FFFF) | nzcv << 28 | sf.flags
        case .vcvt:
            var sf = SoftFloat(fpscr: st[S.fpscr])
            switch VC(rawValue: i.x)! {
            case .f32f64: fpSet(i.d, true, sf.convert(fpGet(i.m, false), from: .single, to: .double))
            case .f64f32: fpSet(i.d, false, sf.convert(fpGet(i.m, true), from: .double, to: .single))
            case .toFloatS: fpSet(i.d, dbl, sf.fromInt(Int64(Int32(bitPattern: fp[Int(i.m)])), fmt))
            case .toFloatU: fpSet(i.d, dbl, sf.fromInt(Int64(fp[Int(i.m)]), fmt))
            case .toIntS, .toIntU:
                let signed = VC(rawValue: i.x)! == .toIntS
                fp[Int(i.d)] = sf.toInt(fpGet(i.m, dbl), fmt, signed: signed, rmode: i.a == 1 ? 3 : sf.mode)
            case .toIntSDir, .toIntUDir:
                let signed = VC(rawValue: i.x)! == .toIntSDir
                fp[Int(i.d)] = sf.toInt(fpGet(i.m, dbl), fmt, signed: signed, rmode: Int(i.a))
            case .fixToFloatS16, .fixToFloatU16, .fixToFloatS32, .fixToFloatU32:
                let raw = UInt32(truncatingIfNeeded: fpGet(i.d, dbl))
                let v: Int64
                switch VC(rawValue: i.x)! {
                case .fixToFloatS16: v = Int64(Int16(truncatingIfNeeded: raw))
                case .fixToFloatU16: v = Int64(raw & 0xFFFF)
                case .fixToFloatS32: v = Int64(Int32(bitPattern: raw))
                default: v = Int64(raw)
                }
                fpSet(i.d, dbl, sf.fromInt(v, fmt, fbits: Int(i.a)))
            case .floatToFixS16, .floatToFixU16, .floatToFixS32, .floatToFixU32:
                let k = VC(rawValue: i.x)!
                let signed = k == .floatToFixS16 || k == .floatToFixS32
                let bits = (k == .floatToFixS16 || k == .floatToFixU16) ? 16 : 32
                let r = sf.toInt(fpGet(i.d, dbl), fmt, signed: signed, rmode: 3, fbits: Int(i.a), bits: bits)
                var ext: UInt64
                if signed {
                    ext = bits == 16 ? UInt64(bitPattern: Int64(Int16(truncatingIfNeeded: r))) : UInt64(bitPattern: Int64(Int32(bitPattern: r)))
                } else {
                    ext = bits == 16 ? UInt64(r & 0xFFFF) : UInt64(r)
                }
                if !dbl { ext &= 0xFFFF_FFFF }
                fpSet(i.d, dbl, ext)
            case .h2f:
                let src = fp[Int(i.m)]
                let h = UInt64(i.a == 1 ? src >> 16 : src & 0xFFFF)
                fpSet(i.d, dbl, sf.convert(h, from: .half, to: fmt))
            case .f2h:
                let h = UInt32(truncatingIfNeeded: sf.convert(fpGet(i.m, dbl), from: fmt, to: .half)) & 0xFFFF
                let old = fp[Int(i.d)]
                fp[Int(i.d)] = i.a == 1 ? (old & 0xFFFF) | h << 16 : (old & 0xFFFF_0000) | h
            }
            st[S.fpscr] |= sf.flags
        default:
            throw CPUError.undefined(pc: pc, opcode: i.raw)
        }
    }
}
