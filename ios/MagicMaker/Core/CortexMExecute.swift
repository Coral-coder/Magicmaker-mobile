// Execute.swift - integer instruction semantics.

extension CortexM {
    @inline(__always) func R(_ r: UInt8) -> UInt32 { st[Int(r)] }
    @inline(__always) func W(_ r: UInt8, _ v: UInt32) {
        let k = Int(r)
        st[k] = k == 13 ? v & st[S.spMask] : v
    }
    @inline(__always) func setNZ(_ v: UInt32) {
        st[S.n] = v >> 31
        st[S.z] = v == 0 ? 1 : 0
    }
    @inline(__always) func setFlags(_ i: Insn) -> Bool {
        i.flags & F.s != 0 || (i.flags & F.sit != 0 && st[S.it] == 0)
    }

    @inline(__always) func addC(_ a: UInt32, _ b: UInt32, _ cin: UInt32, _ s: Bool) -> UInt32 {
        let r64 = UInt64(a) &+ UInt64(b) &+ UInt64(cin)
        let r = UInt32(truncatingIfNeeded: r64)
        if s {
            st[S.c] = UInt32(truncatingIfNeeded: r64 >> 32)
            st[S.v] = ((a ^ r) & (b ^ r)) >> 31
            setNZ(r)
        }
        return r
    }

    /// Shift with carry out. t: 0 LSL, 1 LSR, 2 ASR, 3 ROR, 4 RRX. amt is the effective amount.
    @inline(__always) func shiftC(_ v: UInt32, _ t: UInt8, _ amt: UInt32) -> (UInt32, UInt32) {
        let cin = st[S.c]
        if amt == 0 && t != 4 { return (v, cin) }
        switch t {
        case 0:
            if amt < 32 { return (v << amt, (v >> (32 - amt)) & 1) }
            return (0, amt == 32 ? v & 1 : 0)
        case 1:
            if amt < 32 { return (v >> amt, (v >> (amt - 1)) & 1) }
            return (0, amt == 32 ? v >> 31 : 0)
        case 2:
            let sv = Int32(bitPattern: v)
            if amt < 32 { return (UInt32(bitPattern: sv >> Int32(amt)), (v >> (amt - 1)) & 1) }
            return (UInt32(bitPattern: sv >> 31), v >> 31)
        case 3:
            let a = amt & 31
            if a == 0 { return (v, v >> 31) }
            let r = (v >> a) | (v << (32 - a))
            return (r, r >> 31)
        default:
            return ((cin << 31) | (v >> 1), v & 1)
        }
    }

    @inline(__always) func shiftVal(_ v: UInt32, _ t: UInt8, _ amt: UInt32) -> UInt32 {
        switch t {
        case 0: return amt < 32 ? v << amt : 0
        case 1: return amt < 32 ? v >> amt : 0
        case 2: return UInt32(bitPattern: Int32(bitPattern: v) >> Int32(min(amt, 31)))
        case 3: let a = amt & 31; return a == 0 ? v : (v >> a) | (v << (32 - a))
        default: return (st[S.c] << 31) | (v >> 1)
        }
    }

    @inline(__always) func logicFlags(_ r: UInt32, _ c: UInt32) {
        setNZ(r); st[S.c] = c
    }

    @inline(__always) func immCarry(_ i: Insn) {
        if i.x != 0 { st[S.c] = UInt32(i.x - 1) }
    }

    @inline(__always) func checkAlign(_ a: UInt32, _ mask: UInt32) throws {
        if a & mask != 0 { throw CPUError.alignment(address: a, pc: 0) }
    }

    @inline(__always) func interwork(_ target: UInt32, _ pc: UInt32) throws -> UInt32 {
        if target & 1 == 0 { throw CPUError.invalidState(pc: pc, target: target) }
        return target & ~1
    }

    static func signedSat(_ v: Int64, _ bits: Int) -> (UInt32, Bool) {
        let mx = (Int64(1) << (bits - 1)) - 1, mn = -(Int64(1) << (bits - 1))
        if v > mx { return (UInt32(truncatingIfNeeded: mx), true) }
        if v < mn { return (UInt32(truncatingIfNeeded: mn), true) }
        return (UInt32(truncatingIfNeeded: v), false)
    }

    static func unsignedSat(_ v: Int64, _ bits: Int) -> (UInt32, Bool) {
        let mx = (Int64(1) << bits) - 1
        if v > mx { return (UInt32(truncatingIfNeeded: mx), true) }
        if v < 0 { return (0, true) }
        return (UInt32(truncatingIfNeeded: v), false)
    }

    @inline(__always) func half(_ v: UInt32, _ top: Bool) -> Int64 {
        Int64(Int16(truncatingIfNeeded: top ? v >> 16 : v))
    }

    // MARK: - execute

    /// Execute a decoded instruction at `pc` (st[15] holds pc+4 during execution).
    /// Returns the address of the next instruction.
    @inline(__always)
    func execute(_ i: Insn, _ pc: UInt32) throws -> UInt32 {
        let mem = memory
        let next = pc &+ UInt32(i.len)
        switch i.op {
        // ---------------------------------------------------------------- loads/stores
        case .ldrI: W(i.d, try mem.read32(R(i.n) &+ i.imm))
        case .ldrbI: W(i.d, UInt32(try mem.read8(R(i.n) &+ i.imm)))
        case .ldrhI: W(i.d, UInt32(try mem.read16(R(i.n) &+ i.imm)))
        case .ldrsbI: W(i.d, UInt32(bitPattern: Int32(Int8(bitPattern: try mem.read8(R(i.n) &+ i.imm)))))
        case .ldrshI: W(i.d, UInt32(bitPattern: Int32(Int16(bitPattern: try mem.read16(R(i.n) &+ i.imm)))))
        case .strI: try mem.write32(R(i.n) &+ i.imm, R(i.d))
        case .strbI: try mem.write8(R(i.n) &+ i.imm, UInt8(truncatingIfNeeded: R(i.d)))
        case .strhI: try mem.write16(R(i.n) &+ i.imm, UInt16(truncatingIfNeeded: R(i.d)))
        case .ldrR: W(i.d, try mem.read32(R(i.n) &+ (R(i.m) << UInt32(i.a))))
        case .ldrbR: W(i.d, UInt32(try mem.read8(R(i.n) &+ (R(i.m) << UInt32(i.a)))))
        case .ldrhR: W(i.d, UInt32(try mem.read16(R(i.n) &+ (R(i.m) << UInt32(i.a)))))
        case .ldrsbR: W(i.d, UInt32(bitPattern: Int32(Int8(bitPattern: try mem.read8(R(i.n) &+ (R(i.m) << UInt32(i.a)))))))
        case .ldrshR: W(i.d, UInt32(bitPattern: Int32(Int16(bitPattern: try mem.read16(R(i.n) &+ (R(i.m) << UInt32(i.a)))))))
        case .strR: try mem.write32(R(i.n) &+ (R(i.m) << UInt32(i.a)), R(i.d))
        case .strbR: try mem.write8(R(i.n) &+ (R(i.m) << UInt32(i.a)), UInt8(truncatingIfNeeded: R(i.d)))
        case .strhR: try mem.write16(R(i.n) &+ (R(i.m) << UInt32(i.a)), UInt16(truncatingIfNeeded: R(i.d)))
        case .ldrW, .ldrbW, .ldrhW, .ldrsbW, .ldrshW:
            let base = R(i.n), off = base &+ i.imm
            let addr = i.x == 1 ? off : base
            let v: UInt32
            switch i.op {
            case .ldrW: v = try mem.read32(addr)
            case .ldrbW: v = UInt32(try mem.read8(addr))
            case .ldrhW: v = UInt32(try mem.read16(addr))
            case .ldrsbW: v = UInt32(bitPattern: Int32(Int8(bitPattern: try mem.read8(addr))))
            default: v = UInt32(bitPattern: Int32(Int16(bitPattern: try mem.read16(addr))))
            }
            W(i.n, off); W(i.d, v)
        case .strW, .strbW, .strhW:
            let base = R(i.n), off = base &+ i.imm
            let addr = i.x == 1 ? off : base
            let v = R(i.d)
            switch i.op {
            case .strW: try mem.write32(addr, v)
            case .strbW: try mem.write8(addr, UInt8(truncatingIfNeeded: v))
            default: try mem.write16(addr, UInt16(truncatingIfNeeded: v))
            }
            W(i.n, off)
        case .ldrPC:
            let base = R(i.n)
            let addr: UInt32
            switch i.x {
            case 0: addr = base &+ i.imm
            case 1: addr = base &+ i.imm; W(i.n, addr)
            case 2: addr = base; W(i.n, base &+ i.imm)
            default: addr = base &+ (R(i.m) << UInt32(i.a))
            }
            let v = try mem.read32(addr)
            return try interwork(v, pc)
        case .ldrd where i.x >= 3:
            // LDRD literal with writeback (UNPREDICTABLE): QEMU loads, then branches to the base
            let addr = i.imm
            let v1 = try mem.read32(addr), v2 = try mem.read32(addr &+ 4)
            W(i.d, v1); W(i.a, v2)
            let off = UInt32(i.m) << 2
            switch i.x {
            case 3: return addr & ~1
            case 4: return (addr &+ off) & ~1
            default: return (addr &- off) & ~1
            }
        case .ldrd, .strd:
            let base = R(i.n), off = base &+ i.imm
            let addr = i.x == 2 ? base : off
            if strictAlignment { try checkAlign(addr, 3) }
            if i.op == .ldrd {
                let v1 = try mem.read32(addr), v2 = try mem.read32(addr &+ 4)
                W(i.d, v1); W(i.a, v2)
                if i.x != 0 { W(i.n, off) }      // QEMU order: writeback last
            } else {
                try mem.write32(addr, R(i.d)); try mem.write32(addr &+ 4, R(i.a))
                if i.x != 0 { W(i.n, off) }
            }
        case .ldm:
            var addr = R(i.n)
            if strictAlignment { try checkAlign(addr, 3) }
            let list = i.imm
            var target: UInt32? = nil
            var l = list & 0xFFFF
            while l != 0 {
                let r = l.trailingZeroBitCount
                let v = try mem.read32(addr)
                addr &+= 4
                if r == 15 { target = v } else { W(UInt8(r), v) }
                l &= l - 1
            }
            if i.flags & F.wb != 0 && list & (1 << UInt32(i.n)) == 0 { W(i.n, addr) }
            if let t = target { return try interwork(t, pc) }
        case .ldmdb:
            let start = R(i.n) &- UInt32(i.imm.nonzeroBitCount) * 4
            if strictAlignment { try checkAlign(start, 3) }
            var addr = start
            var target: UInt32? = nil
            var l = i.imm & 0xFFFF
            while l != 0 {
                let r = l.trailingZeroBitCount
                let v = try mem.read32(addr)
                addr &+= 4
                if r == 15 { target = v } else { W(UInt8(r), v) }
                l &= l - 1
            }
            if i.flags & F.wb != 0 && i.imm & (1 << UInt32(i.n)) == 0 { W(i.n, start) }
            if let t = target { return try interwork(t, pc) }
        case .stm:
            var addr = R(i.n)
            if strictAlignment { try checkAlign(addr, 3) }
            var l = i.imm & 0xFFFF
            while l != 0 {
                let r = l.trailingZeroBitCount
                try mem.write32(addr, st[r])
                addr &+= 4
                l &= l - 1
            }
            if i.flags & F.wb != 0 { W(i.n, addr) }
        case .stmdb:
            let start = R(i.n) &- UInt32(i.imm.nonzeroBitCount) * 4
            if strictAlignment { try checkAlign(start, 3) }
            var addr = start
            var l = i.imm & 0xFFFF
            while l != 0 {
                let r = l.trailingZeroBitCount
                try mem.write32(addr, st[r])
                addr &+= 4
                l &= l - 1
            }
            if i.flags & F.wb != 0 { W(i.n, start) }
        case .ldrex, .lda:
            let a = R(i.n) &+ i.imm
            try checkAlign(a, 3)
            W(i.d, try mem.read32(a))
        case .ldrexb, .ldab: W(i.d, UInt32(try mem.read8(R(i.n))))
        case .ldrexh, .ldah:
            let a = R(i.n); try checkAlign(a, 1)
            W(i.d, UInt32(try mem.read16(a)))
        case .strex:
            let a = R(i.n) &+ i.imm
            try checkAlign(a, 3)
            try mem.write32(a, R(i.d)); W(i.a, 0)
        case .strexb: try mem.write8(R(i.n), UInt8(truncatingIfNeeded: R(i.d))); W(i.a, 0)
        case .strexh:
            let a = R(i.n); try checkAlign(a, 1)
            try mem.write16(a, UInt16(truncatingIfNeeded: R(i.d))); W(i.a, 0)
        case .stl:
            let a = R(i.n); try checkAlign(a, 3)
            try mem.write32(a, R(i.d))
        case .stlb: try mem.write8(R(i.n), UInt8(truncatingIfNeeded: R(i.d)))
        case .stlh:
            let a = R(i.n); try checkAlign(a, 1)
            try mem.write16(a, UInt16(truncatingIfNeeded: R(i.d)))

        // ---------------------------------------------------------------- branches
        case .b: return i.imm
        case .bcond: return conditionPassed(UInt32(i.a)) ? i.imm : next
        case .bl: st[14] = next | 1; return i.imm
        case .bx: return try interwork(R(i.m), pc)
        case .blx:
            let t = R(i.m)
            st[14] = next | 1
            return try interwork(t, pc)
        case .cbz: return R(i.n) == 0 ? i.imm : next
        case .cbnz: return R(i.n) != 0 ? i.imm : next
        case .tbb:
            let off = try mem.read8(R(i.n) &+ R(i.m))
            return pc &+ 4 &+ UInt32(off) << 1
        case .tbh:
            let off = try mem.read16(R(i.n) &+ (R(i.m) << 1))
            return pc &+ 4 &+ UInt32(off) << 1
        case .it: st[S.it] = i.imm
        case .addPC: return (pc &+ 4 &+ R(i.m)) & ~1
        case .movPC: return R(i.m) & ~1

        // ---------------------------------------------------------------- data processing (imm)
        case .movI:
            W(i.d, i.imm)
            if setFlags(i) { setNZ(i.imm); immCarry(i) }
        case .mvnI:
            let r = ~i.imm; W(i.d, r)
            if setFlags(i) { setNZ(r); immCarry(i) }
        case .andI, .bicI, .orrI, .ornI, .eorI, .tstI, .teqI:
            let a = R(i.n)
            let r: UInt32
            switch i.op {
            case .andI, .tstI: r = a & i.imm
            case .bicI: r = a & ~i.imm
            case .orrI: r = a | i.imm
            case .ornI: r = a | ~i.imm
            default: r = a ^ i.imm
            }
            if i.op != .tstI && i.op != .teqI { W(i.d, r) }
            if setFlags(i) { setNZ(r); immCarry(i) }
        case .addI: W(i.d, addC(R(i.n), i.imm, 0, setFlags(i)))
        case .subI: W(i.d, addC(R(i.n), ~i.imm, 1, setFlags(i)))
        case .adcI: W(i.d, addC(R(i.n), i.imm, st[S.c], setFlags(i)))
        case .sbcI: W(i.d, addC(R(i.n), ~i.imm, st[S.c], setFlags(i)))
        case .rsbI: W(i.d, addC(~R(i.n), i.imm, 1, setFlags(i)))
        case .cmpI: _ = addC(R(i.n), ~i.imm, 1, true)
        case .cmnI: _ = addC(R(i.n), i.imm, 0, true)

        // ---------------------------------------------------------------- data processing (reg)
        case .movRR: W(i.d, R(i.m))
        case .addRR: W(i.d, addC(R(i.n), R(i.m), 0, setFlags(i)))
        case .subRR: W(i.d, addC(R(i.n), ~R(i.m), 1, setFlags(i)))
        case .cmpRR: _ = addC(R(i.n), ~R(i.m), 1, true)
        case .movR, .mvnR, .andR, .bicR, .orrR, .ornR, .eorR, .tstR, .teqR:
            let s = setFlags(i)
            var b: UInt32, c: UInt32 = 0
            if s { (b, c) = shiftC(R(i.m), i.x, UInt32(i.a)) } else { b = shiftVal(R(i.m), i.x, UInt32(i.a)) }
            let r: UInt32
            switch i.op {
            case .movR: r = b
            case .mvnR: r = ~b
            case .andR, .tstR: r = R(i.n) & b
            case .bicR: r = R(i.n) & ~b
            case .orrR: r = R(i.n) | b
            case .ornR: r = R(i.n) | ~b
            default: r = R(i.n) ^ b
            }
            if i.op != .tstR && i.op != .teqR { W(i.d, r) }
            if s { logicFlags(r, c) }
        case .addR, .subR, .adcR, .sbcR, .rsbR, .cmpR, .cmnR:
            let b = shiftVal(R(i.m), i.x, UInt32(i.a))
            let a = R(i.n)
            switch i.op {
            case .addR: W(i.d, addC(a, b, 0, setFlags(i)))
            case .subR: W(i.d, addC(a, ~b, 1, setFlags(i)))
            case .adcR: W(i.d, addC(a, b, st[S.c], setFlags(i)))
            case .sbcR: W(i.d, addC(a, ~b, st[S.c], setFlags(i)))
            case .rsbR: W(i.d, addC(~a, b, 1, setFlags(i)))
            case .cmpR: _ = addC(a, ~b, 1, true)
            default: _ = addC(a, b, 0, true)
            }
        case .lslRR, .lsrRR, .asrRR, .rorRR:
            let t: UInt8 = i.op == .lslRR ? 0 : (i.op == .lsrRR ? 1 : (i.op == .asrRR ? 2 : 3))
            let amt = R(i.m) & 0xFF
            if setFlags(i) {
                let (r, c) = shiftC(R(i.n), t, amt)
                W(i.d, r); logicFlags(r, c)
            } else {
                W(i.d, shiftVal(R(i.n), t, amt))
            }
        case .movw: W(i.d, i.imm)
        case .movt: W(i.d, (R(i.d) & 0xFFFF) | i.imm << 16)

        // ---------------------------------------------------------------- multiply / divide
        case .mul:
            let r = R(i.n) &* R(i.m)
            W(i.d, r)
            if setFlags(i) { setNZ(r) }
        case .mla: W(i.d, R(i.n) &* R(i.m) &+ R(i.a))
        case .mls: W(i.d, R(i.a) &- R(i.n) &* R(i.m))
        case .umull, .umlal, .umaal:
            var r = UInt64(R(i.n)) &* UInt64(R(i.m))
            if i.op == .umlal { r &+= UInt64(R(i.a)) << 32 | UInt64(R(i.d)) }
            if i.op == .umaal { r &+= UInt64(R(i.a)) &+ UInt64(R(i.d)) }
            W(i.d, UInt32(truncatingIfNeeded: r)); W(i.a, UInt32(truncatingIfNeeded: r >> 32))
        case .smull, .smlal:
            var r = Int64(Int32(bitPattern: R(i.n))) &* Int64(Int32(bitPattern: R(i.m)))
            if i.op == .smlal { r &+= Int64(bitPattern: UInt64(R(i.a)) << 32 | UInt64(R(i.d))) }
            let u = UInt64(bitPattern: r)
            W(i.d, UInt32(truncatingIfNeeded: u)); W(i.a, UInt32(truncatingIfNeeded: u >> 32))
        case .sdiv:
            let n = Int32(bitPattern: R(i.n)), m = Int32(bitPattern: R(i.m))
            let r: Int32 = m == 0 ? 0 : (n == Int32.min && m == -1 ? Int32.min : n / m)
            W(i.d, UInt32(bitPattern: r))
        case .udiv:
            let m = R(i.m)
            W(i.d, m == 0 ? 0 : R(i.n) / m)
        case .smulxy, .smlaxy:
            let p = half(R(i.n), i.x & 2 != 0) * half(R(i.m), i.x & 1 != 0)
            if i.op == .smulxy { W(i.d, UInt32(truncatingIfNeeded: p)) } else {
                let r = p + Int64(Int32(bitPattern: R(i.a)))
                if r != Int64(Int32(truncatingIfNeeded: r)) { st[S.q] = 1 }
                W(i.d, UInt32(truncatingIfNeeded: r))
            }
        case .smulwy, .smlawy:
            let p = (Int64(Int32(bitPattern: R(i.n))) * half(R(i.m), i.x & 1 != 0)) >> 16
            if i.op == .smulwy { W(i.d, UInt32(truncatingIfNeeded: p)) } else {
                let r = p + Int64(Int32(bitPattern: R(i.a)))
                if r != Int64(Int32(truncatingIfNeeded: r)) { st[S.q] = 1 }
                W(i.d, UInt32(truncatingIfNeeded: r))
            }
        case .smuad, .smusd, .smlad, .smlsd:
            let n = R(i.n)
            var m = R(i.m)
            if i.x & 1 != 0 { m = m >> 16 | m << 16 }
            let p1 = half(n, false) * half(m, false), p2 = half(n, true) * half(m, true)
            var r = (i.op == .smuad || i.op == .smlad) ? p1 + p2 : p1 - p2
            if i.op == .smlad || i.op == .smlsd { r += Int64(Int32(bitPattern: R(i.a))) }
            if r != Int64(Int32(truncatingIfNeeded: r)) { st[S.q] = 1 }
            W(i.d, UInt32(truncatingIfNeeded: r))
        case .smlald, .smlsld:
            let n = R(i.n)
            var m = R(i.m)
            if i.x & 1 != 0 { m = m >> 16 | m << 16 }
            let p1 = half(n, false) * half(m, false), p2 = half(n, true) * half(m, true)
            let acc = Int64(bitPattern: UInt64(R(i.a)) << 32 | UInt64(R(i.d)))
            let r = UInt64(bitPattern: acc &+ (i.op == .smlald ? p1 + p2 : p1 - p2))
            W(i.d, UInt32(truncatingIfNeeded: r)); W(i.a, UInt32(truncatingIfNeeded: r >> 32))
        case .smlalxy:
            let p = half(R(i.n), i.x & 2 != 0) * half(R(i.m), i.x & 1 != 0)
            let acc = Int64(bitPattern: UInt64(R(i.a)) << 32 | UInt64(R(i.d)))
            let r = UInt64(bitPattern: acc &+ p)
            W(i.d, UInt32(truncatingIfNeeded: r)); W(i.a, UInt32(truncatingIfNeeded: r >> 32))
        case .smmul, .smmla, .smmls:
            let p = Int64(Int32(bitPattern: R(i.n))) &* Int64(Int32(bitPattern: R(i.m)))
            var r: Int64
            switch i.op {
            case .smmul: r = p
            case .smmla: r = (Int64(Int32(bitPattern: R(i.a))) << 32) &+ p
            default: r = (Int64(Int32(bitPattern: R(i.a))) << 32) &- p
            }
            if i.x & 1 != 0 { r = r &+ 0x8000_0000 }
            W(i.d, UInt32(truncatingIfNeeded: r >> 32))
        case .usad8, .usada8:
            let n = R(i.n), m = R(i.m)
            var sum: UInt32 = 0
            for k in 0..<4 {
                let a = Int((n >> (8 * UInt32(k))) & 0xFF), b = Int((m >> (8 * UInt32(k))) & 0xFF)
                sum &+= UInt32(abs(a - b))
            }
            W(i.d, sum &+ R(i.a))

        // ---------------------------------------------------------------- misc
        case .clz: W(i.d, UInt32(R(i.m).leadingZeroBitCount))
        case .rbit:
            var v = R(i.m), r: UInt32 = 0
            for _ in 0..<32 { r = r << 1 | (v & 1); v >>= 1 }
            W(i.d, r)
        case .rev: W(i.d, R(i.m).byteSwapped)
        case .rev16:
            let v = R(i.m)
            W(i.d, (v & 0xFF00_FF00) >> 8 | (v & 0x00FF_00FF) << 8)
        case .revsh:
            let v = R(i.m)
            W(i.d, UInt32(bitPattern: Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: (v & 0xFF) << 8 | (v >> 8) & 0xFF)))))
        case .sxtab, .sxtah, .uxtab, .uxtah, .sxtab16, .uxtab16:
            let rot = UInt32(i.x)
            let v = rot == 0 ? R(i.m) : (R(i.m) >> rot | R(i.m) << (32 - rot))
            let n = R(i.n)
            switch i.op {
            case .sxtab: W(i.d, n &+ UInt32(bitPattern: Int32(Int8(truncatingIfNeeded: v))))
            case .sxtah: W(i.d, n &+ UInt32(bitPattern: Int32(Int16(truncatingIfNeeded: v))))
            case .uxtab: W(i.d, n &+ (v & 0xFF))
            case .uxtah: W(i.d, n &+ (v & 0xFFFF))
            case .sxtab16:
                let lo = UInt32(n & 0xFFFF) &+ UInt32(bitPattern: Int32(Int8(truncatingIfNeeded: v)))
                let hi = (n >> 16) &+ UInt32(bitPattern: Int32(Int8(truncatingIfNeeded: v >> 16)))
                W(i.d, (lo & 0xFFFF) | hi << 16)
            default:
                let lo = (n & 0xFFFF) &+ (v & 0xFF)
                let hi = (n >> 16) &+ ((v >> 16) & 0xFF)
                W(i.d, (lo & 0xFFFF) | hi << 16)
            }
        case .bfi:
            let w = UInt32(i.x), lsb = UInt32(i.a)
            let mask: UInt32 = (w == 32 ? 0xFFFF_FFFF : ((1 << w) - 1)) << lsb
            W(i.d, (R(i.d) & ~mask) | ((R(i.n) << lsb) & mask))
        case .ubfx:
            let w = UInt32(i.x), lsb = UInt32(i.a)
            let v = R(i.n) >> lsb
            W(i.d, w == 32 ? v : v & ((1 << w) - 1))
        case .sbfx:
            let w = UInt32(i.x), lsb = UInt32(i.a)
            let v = R(i.n) << (32 - lsb - w)
            W(i.d, UInt32(bitPattern: Int32(bitPattern: v) >> Int32(32 - w)))
        case .ssat, .usat:
            let v = Int64(Int32(bitPattern: shiftVal(R(i.n), i.x, UInt32(i.m))))
            let (r, q) = i.op == .ssat ? CortexM.signedSat(v, Int(i.a)) : CortexM.unsignedSat(v, Int(i.a))
            W(i.d, r)
            if q { st[S.q] = 1 }
        case .ssat16, .usat16:
            let n = R(i.n)
            let lo = half(n, false), hi = half(n, true)
            let (r1, q1) = i.op == .ssat16 ? CortexM.signedSat(lo, Int(i.a)) : CortexM.unsignedSat(lo, Int(i.a))
            let (r2, q2) = i.op == .ssat16 ? CortexM.signedSat(hi, Int(i.a)) : CortexM.unsignedSat(hi, Int(i.a))
            W(i.d, (r1 & 0xFFFF) | r2 << 16)
            if q1 || q2 { st[S.q] = 1 }
        case .qadd, .qsub, .qdadd, .qdsub:
            let m = Int64(Int32(bitPattern: R(i.m)))
            var n = Int64(Int32(bitPattern: R(i.n)))
            var sat = false
            if i.op == .qdadd || i.op == .qdsub {
                let (d, q) = CortexM.signedSat(2 * n, 32)
                n = Int64(Int32(bitPattern: d)); sat = q
            }
            let (r, q) = CortexM.signedSat(i.op == .qadd || i.op == .qdadd ? m + n : m - n, 32)
            W(i.d, r)
            if q || sat { st[S.q] = 1 }
        case .parallel: W(i.d, parallelOp(R(i.n), R(i.m), i.x, i.a))
        case .sel:
            let n = R(i.n), m = R(i.m), ge = st[S.ge]
            var r: UInt32 = 0
            for k in 0..<4 {
                let mask: UInt32 = 0xFF << (8 * UInt32(k))
                r |= (ge >> UInt32(k)) & 1 != 0 ? n & mask : m & mask
            }
            W(i.d, r)
        case .pkh:
            let n = R(i.n), m = R(i.m)
            if i.x == 0 {
                W(i.d, (n & 0xFFFF) | (shiftVal(m, 0, UInt32(i.a)) & 0xFFFF_0000))
            } else {
                W(i.d, (n & 0xFFFF_0000) | (shiftVal(m, 2, UInt32(i.a)) & 0xFFFF))
            }

        // ---------------------------------------------------------------- system
        case .nop: break
        case .mrs: W(i.d, readSpecial(i.imm))
        case .msr: writeSpecial(i.imm, R(i.n), i.x)
        case .cps:
            let v: UInt32 = i.x != 0 ? 1 : 0
            if i.imm & 2 != 0 { st[S.primask] = v }
            if i.imm & 1 != 0 { st[S.faultmask] = v }
        case .svc: throw CPUError.svc(pc: pc, imm: i.imm)
        case .bkpt: throw CPUError.bkpt(pc: pc, imm: i.imm)
        case .udf: throw CPUError.udf(pc: pc, opcode: i.raw)
        case .undef, .none: throw CPUError.undefined(pc: pc, opcode: i.raw)

        // ---------------------------------------------------------------- VFP
        case .vldr, .vstr, .vldm, .vstm, .vmovSR, .vmovRS, .vmov2SR, .vmov2RS, .vmovDR, .vmovRD,
             .vmovToScalar, .vmovFromScalar, .vmovImm, .vmovReg, .vmrs, .vmsr, .vfp3, .vfp2, .vcmp, .vcvt, .vsel:
            try executeVFP(i, pc)
        }
        return next
    }

    func readSpecial(_ sysm: UInt32) -> UInt32 {
        switch sysm {
        case 0...7:
            var v: UInt32 = 0
            if sysm & 4 == 0 { v |= apsr }
            return v      // IPSR = 0 (thread mode), EPSR reads as zero
        case 8: return msp
        case 9: return psp
        case 10: return st[S.msplim]
        case 11: return st[S.psplim]
        case 16: return st[S.primask]
        case 17, 18: return st[S.basepri]
        case 19: return st[S.faultmask]
        case 20: return st[S.control]
        default: return 0
        }
    }

    func writeSpecial(_ sysm: UInt32, _ v: UInt32, _ mask: UInt8) {
        switch sysm {
        case 0...3:
            if mask & 2 != 0 {
                st[S.n] = v >> 31; st[S.z] = (v >> 30) & 1; st[S.c] = (v >> 29) & 1
                st[S.v] = (v >> 28) & 1; st[S.q] = (v >> 27) & 1
            }
            if mask & 1 != 0 { st[S.ge] = (v >> 16) & 0xF }
        case 8: msp = v
        case 9: psp = v
        case 10: st[S.msplim] = v & ~7
        case 11: st[S.psplim] = v & ~7
        case 16: st[S.primask] = v & 1
        case 17: st[S.basepri] = v & 0xFF
        case 18:
            let nv = v & 0xFF
            if nv != 0 && (st[S.basepri] == 0 || nv < st[S.basepri]) { st[S.basepri] = nv }
        case 19: st[S.faultmask] = v & 1
        case 20:
            writeControl(v & 0xF)
        default: break
        }
    }

    /// Parallel add/subtract. op: 0 ADD8, 1 ADD16, 2 ASX, 4 SUB8, 5 SUB16, 6 SAX.
    /// prefix: 0 S, 1 Q, 2 SH, 4 U, 5 UQ, 6 UH.
    func parallelOp(_ n: UInt32, _ m: UInt32, _ op: UInt8, _ prefix: UInt8) -> UInt32 {
        let unsigned = prefix & 4 != 0, kind = prefix & 3
        let lanes = (op == 0 || op == 4) ? 4 : 2
        let bits = 32 / lanes
        let lmask: UInt32 = (1 << UInt32(bits)) - 1
        func lane(_ v: UInt32, _ k: Int) -> Int64 {
            let raw = (v >> UInt32(k * bits)) & lmask
            if unsigned { return Int64(raw) }
            return bits == 8 ? Int64(Int8(truncatingIfNeeded: raw)) : Int64(Int16(truncatingIfNeeded: raw))
        }
        var res: UInt32 = 0, ge: UInt32 = 0
        for k in 0..<lanes {
            var a = lane(n, k), isAdd: Bool
            let b: Int64
            switch op {
            case 0, 1: b = lane(m, k); isAdd = true
            case 4, 5: b = lane(m, k); isAdd = false
            case 2: // ASX: lane0 = n0 - m1, lane1 = n1 + m0
                b = lane(m, 1 - k); isAdd = k == 1
            default: // SAX: lane0 = n0 + m1, lane1 = n1 - m0
                b = lane(m, 1 - k); isAdd = k == 0
            }
            a = isAdd ? a + b : a - b
            var r: UInt32
            switch kind {
            case 0:
                r = UInt32(truncatingIfNeeded: a) & lmask
                let g: Bool = unsigned ? (isAdd ? a >= Int64(1) << bits : a >= 0) : a >= 0
                if g { ge |= (lanes == 4 ? 1 : 3) << UInt32(lanes == 4 ? k : 2 * k) }
            case 1:
                r = (unsigned ? CortexM.unsignedSat(a, bits).0 : CortexM.signedSat(a, bits).0) & lmask
            default:
                r = UInt32(truncatingIfNeeded: a >> 1) & lmask
            }
            res |= r << UInt32(k * bits)
        }
        if kind == 0 { st[S.ge] = ge }
        return res
    }
}
