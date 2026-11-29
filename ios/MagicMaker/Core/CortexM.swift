// CortexM.swift - ARMv8-M Mainline (Cortex-M33 class) Thumb/Thumb-2 + FPv5 CPU core.
// Generic: contains no firmware. Swift standard library only (Foundation not required).

/// Indices into the CPU state block (`st`). All hot state lives in raw memory so the
/// interpreter loop runs without dynamic exclusivity checks.
@usableFromInline enum S {
    static let zero = 16        // always 0: base register for literal / absolute addressing
    static let n = 17, z = 18, c = 19, v = 20, q = 21
    static let ge = 22          // GE[3:0]
    static let it = 23          // ITSTATE (IT[7:0])
    static let fpscr = 24
    static let primask = 25, basepri = 26, faultmask = 27, control = 28
    static let otherSP = 29     // the banked stack pointer not currently selected by CONTROL.SPSEL
    static let pcWritten = 30   // set by the public pc setter (hooks redirecting execution)
    static let msplim = 31, psplim = 32
    static let fpdscr = 33
    static let spMask = 35      // 0xFFFFFFFC (architectural) or 0xFFFFFFFF (QEMU 5 / Unicorn 2.1)
    static let options = 34     // bit0 strictAlignment, bit1 automaticFPContext, bit2 securityExtension
    static let count = 40
}

public final class CortexM {
    public typealias Hook = (CortexM) -> Void

    public let memory: Memory

    @usableFromInline let st: UnsafeMutablePointer<UInt32>
    @usableFromInline let fp: UnsafeMutablePointer<UInt32>      // s0..s31 (d0..d15 overlay)
    let counter: UnsafeMutablePointer<UInt64>
    let hookBits: UnsafeMutablePointer<UInt64>                   // filter: 65536 bits on pc>>1
    // decode cache: dl1[pc >> 22] -> 1024 page slots -> 2048 decoded halfword slots
    let dl1: UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<Insn>?>?>
    var decodedPages: [UnsafeMutablePointer<Insn>] = []

    /// PC hook table, consulted before each instruction (keys are even addresses).
    /// A hook may change registers, memory and `pc`; if it writes `pc` the instruction at the
    /// hooked address is not executed and execution resumes at the new pc.
    public var pcHooks: [UInt32: Hook] = [:] { didSet { rebuildHookFilter() } }

    /// Optional hook called at the first instruction of every basic block (after any
    /// control-flow instruction, taken or not, after a hook redirect, and at run start).
    /// Same redirect semantics as pc hooks, but a redirect here does not count an instruction.
    public var blockHook: ((CortexM, UInt32) -> Void)?

    /// Optional per-instruction observer (debug / lockstep). Called for every counted
    /// instruction, before pc hooks, with the pre-execution state.
    public var traceHook: ((CortexM, UInt32) -> Void)?

    public init(memory: Memory = Memory()) {
        self.memory = memory
        st = UnsafeMutablePointer<UInt32>.allocate(capacity: S.count)
        st.initialize(repeating: 0, count: S.count)
        st[S.options] = 7
        st[S.spMask] = 0xFFFF_FFFC
        fp = UnsafeMutablePointer<UInt32>.allocate(capacity: 32)
        fp.initialize(repeating: 0, count: 32)
        counter = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
        counter.initialize(to: 0)
        hookBits = UnsafeMutablePointer<UInt64>.allocate(capacity: 1024)
        hookBits.initialize(repeating: 0, count: 1024)
        dl1 = .allocate(capacity: 1024)
        dl1.initialize(repeating: nil, count: 1024)
        memory.codeWriteHandler = { [unowned self] addr in self.invalidateCode(at: addr) }
    }

    deinit {
        for p in decodedPages { p.deallocate() }
        for i in 0..<1024 { dl1[i]?.deallocate() }
        dl1.deallocate()
        st.deallocate(); fp.deallocate(); counter.deallocate(); hookBits.deallocate()
    }

    // MARK: - Registers

    /// Core register r0...r15 by index.
    public func reg(_ i: Int) -> UInt32 { precondition(i >= 0 && i < 16); return st[i] }
    public func setReg(_ i: Int, _ v: UInt32) {
        precondition(i >= 0 && i < 16)
        if i == 15 { pc = v } else if i == 13 { st[13] = v & st[S.spMask] } else { st[i] = v }
    }
    public subscript(r i: Int) -> UInt32 {
        get { reg(i) }
        set { setReg(i, newValue) }
    }

    public var r0: UInt32 { get { st[0] } set { st[0] = newValue } }
    public var r1: UInt32 { get { st[1] } set { st[1] = newValue } }
    public var r2: UInt32 { get { st[2] } set { st[2] = newValue } }
    public var r3: UInt32 { get { st[3] } set { st[3] = newValue } }
    public var r4: UInt32 { get { st[4] } set { st[4] = newValue } }
    public var r5: UInt32 { get { st[5] } set { st[5] = newValue } }
    public var r6: UInt32 { get { st[6] } set { st[6] = newValue } }
    public var r7: UInt32 { get { st[7] } set { st[7] = newValue } }
    public var r8: UInt32 { get { st[8] } set { st[8] = newValue } }
    public var r9: UInt32 { get { st[9] } set { st[9] = newValue } }
    public var r10: UInt32 { get { st[10] } set { st[10] = newValue } }
    public var r11: UInt32 { get { st[11] } set { st[11] = newValue } }
    public var r12: UInt32 { get { st[12] } set { st[12] = newValue } }
    public var r13: UInt32 { get { st[13] } set { st[13] = newValue & st[S.spMask] } }
    public var r14: UInt32 { get { st[14] } set { st[14] = newValue } }
    public var r15: UInt32 { get { pc } set { pc = newValue } }
    public var sp: UInt32 { get { st[13] } set { st[13] = newValue & st[S.spMask] } }
    public var lr: UInt32 { get { st[14] } set { st[14] = newValue } }
    /// Address of the next instruction. Setting it (bit 0 is ignored) redirects execution.
    public var pc: UInt32 {
        get { st[15] }
        set { st[15] = newValue & ~1; st[S.pcWritten] = 1 }
    }

    public var flagN: Bool { get { st[S.n] != 0 } set { st[S.n] = newValue ? 1 : 0 } }
    public var flagZ: Bool { get { st[S.z] != 0 } set { st[S.z] = newValue ? 1 : 0 } }
    public var flagC: Bool { get { st[S.c] != 0 } set { st[S.c] = newValue ? 1 : 0 } }
    public var flagV: Bool { get { st[S.v] != 0 } set { st[S.v] = newValue ? 1 : 0 } }
    public var flagQ: Bool { get { st[S.q] != 0 } set { st[S.q] = newValue ? 1 : 0 } }
    public var ge: UInt32 { get { st[S.ge] } set { st[S.ge] = newValue & 0xF } }
    /// ITSTATE: IT[7:4] = condition of the current instruction, IT[3:0] = mask.
    public var itState: UInt8 { get { UInt8(st[S.it] & 0xFF) } set { st[S.it] = UInt32(newValue) } }

    /// xPSR: N Z C V Q (31..27), IT[1:0] (26:25), T (24), GE (19:16), IT[7:2] (15:10). IPSR is 0.
    public var xpsr: UInt32 {
        get {
            var v = st[S.n] << 31 | st[S.z] << 30 | st[S.c] << 29 | st[S.v] << 28 | st[S.q] << 27
            let it = st[S.it]
            v |= (it & 3) << 25 | 1 << 24 | (st[S.ge] & 0xF) << 16 | ((it >> 2) & 0x3F) << 10
            return v
        }
        set {
            st[S.n] = newValue >> 31; st[S.z] = (newValue >> 30) & 1
            st[S.c] = (newValue >> 29) & 1; st[S.v] = (newValue >> 28) & 1
            st[S.q] = (newValue >> 27) & 1; st[S.ge] = (newValue >> 16) & 0xF
            st[S.it] = (newValue >> 25) & 3 | ((newValue >> 10) & 0x3F) << 2
        }
    }
    /// APSR view: NZCVQ and GE only.
    public var apsr: UInt32 { xpsr & 0xF80F_0000 }

    public var fpscr: UInt32 { get { st[S.fpscr] } set { st[S.fpscr] = newValue & 0xF7C0_009F } }
    /// FPDSCR: default FPSCR (AHP, DN, FZ, RMode) loaded when a new FP context is created.
    public var fpdscr: UInt32 { get { st[S.fpdscr] } set { st[S.fpdscr] = newValue & 0x07C0_0000 } }
    /// FPCCR.ASPEN: when true (reset default), executing an FP instruction while CONTROL.SFPA
    /// is clear creates a new FP context (FPSCR = FPDSCR, CONTROL.FPCA = CONTROL.SFPA = 1).
    public var automaticFPContext: Bool { get { st[S.options] & 2 != 0 } set { setOption(2, newValue) } }
    /// Security Extension present (Cortex-M33 runs in Secure state): the FP-context test uses
    /// CONTROL.SFPA and sets SFPA together with FPCA. Set false for ARMv7-M-like behaviour.
    public var securityExtension: Bool { get { st[S.options] & 4 != 0 } set { setOption(4, newValue) } }
    /// Architectural alignment checks (UsageFault -> throw) for LDRD/STRD, LDM/STM and
    /// VLDR/VSTR/VLDM/VSTM. Unicorn 2.1.x (QEMU 5.0) does not check these; set false to mimic it.
    /// Exclusive and acquire/release accesses are always checked.
    public var strictAlignment: Bool { get { st[S.options] & 1 != 0 } set { setOption(1, newValue) } }
    /// Architectural: writes to SP ignore bits [1:0] (true, default). Unicorn 2.1.x (QEMU 5.0)
    /// stores them; set false to mimic it.
    public var maskSPLowBits: Bool {
        get { st[S.spMask] == 0xFFFF_FFFC }
        set { st[S.spMask] = newValue ? 0xFFFF_FFFC : 0xFFFF_FFFF }
    }
    /// Convenience: match Unicorn 2.1.x on architecturally-checked corner cases
    /// (no alignment faults for LDRD/LDM/VLDR, SP low bits kept).
    public func setUnicornCompatibility(_ on: Bool) { strictAlignment = !on; maskSPLowBits = !on }
    func setOption(_ bit: UInt32, _ on: Bool) { if on { st[S.options] |= bit } else { st[S.options] &= ~bit } }
    public var primask: UInt32 { get { st[S.primask] } set { st[S.primask] = newValue & 1 } }
    public var basepri: UInt32 { get { st[S.basepri] } set { st[S.basepri] = newValue & 0xFF } }
    public var faultmask: UInt32 { get { st[S.faultmask] } set { st[S.faultmask] = newValue & 1 } }
    /// CONTROL (nPRIV, SPSEL, FPCA, SFPA). Writing SPSEL swaps the banked stack pointers.
    public var control: UInt32 {
        get { st[S.control] }
        set { writeControl(newValue & 0xF) }
    }
    public var msp: UInt32 {
        get { st[S.control] & 2 == 0 ? st[13] : st[S.otherSP] }
        set { if st[S.control] & 2 == 0 { st[13] = newValue & ~3 } else { st[S.otherSP] = newValue & ~3 } }
    }
    public var psp: UInt32 {
        get { st[S.control] & 2 != 0 ? st[13] : st[S.otherSP] }
        set { if st[S.control] & 2 != 0 { st[13] = newValue & ~3 } else { st[S.otherSP] = newValue & ~3 } }
    }

    func writeControl(_ v: UInt32) {
        let old = st[S.control]
        if (old ^ v) & 2 != 0 {
            let t = st[13]; st[13] = st[S.otherSP]; st[S.otherSP] = t
        }
        st[S.control] = v & 0xF
    }

    /// Single-precision register bits s0...s31.
    public func s(_ i: Int) -> UInt32 { precondition(i >= 0 && i < 32); return fp[i] }
    public func setS(_ i: Int, _ v: UInt32) { precondition(i >= 0 && i < 32); fp[i] = v }
    /// Double-precision register bits d0...d15 (overlaying s[2i], s[2i+1]).
    public func d(_ i: Int) -> UInt64 {
        precondition(i >= 0 && i < 16)
        return UInt64(fp[2 * i + 1]) << 32 | UInt64(fp[2 * i])
    }
    public func setD(_ i: Int, _ v: UInt64) {
        precondition(i >= 0 && i < 16)
        fp[2 * i] = UInt32(truncatingIfNeeded: v); fp[2 * i + 1] = UInt32(truncatingIfNeeded: v >> 32)
    }
    public func sFloat(_ i: Int) -> Float { Float(bitPattern: s(i)) }
    public func dDouble(_ i: Int) -> Double { Double(bitPattern: d(i)) }

    /// Total instructions executed (counted) since creation or the last reset of the counter.
    public var instructionCount: UInt64 {
        get { counter.pointee }
        set { counter.pointee = newValue }
    }

    /// Reset all registers to zero (memory is unchanged).
    public func resetRegisters() {
        let opts = st[S.options], sm = st[S.spMask]
        for i in 0..<S.count { st[i] = 0 }
        st[S.options] = opts
        st[S.spMask] = sm
        for i in 0..<32 { fp[i] = 0 }
    }

    // MARK: - Hooks

    func rebuildHookFilter() {
        for i in 0..<1024 { hookBits[i] = 0 }
        for k in pcHooks.keys {
            let b = Int((k >> 1) & 0xFFFF)
            hookBits[b >> 6] |= 1 << UInt64(b & 63)
        }
    }

    @inline(__always)
    func hookFilter(_ pc: UInt32) -> Bool {
        let b = Int((pc >> 1) & 0xFFFF)
        return hookBits[b >> 6] & (1 << UInt64(b & 63)) != 0
    }

    // MARK: - Decode cache

    @inline(__always)
    func cachePage(_ pc: UInt32) -> UnsafeMutablePointer<Insn> {
        let i1 = Int(pc >> 22)
        if dl1[i1] == nil {
            let t = UnsafeMutablePointer<UnsafeMutablePointer<Insn>?>.allocate(capacity: 1024)
            t.initialize(repeating: nil, count: 1024)
            dl1[i1] = t
        }
        let t = dl1[i1]!
        let i2 = Int((pc >> 12) & 0x3FF)
        if let p = t[i2] { return p }
        let p = UnsafeMutablePointer<Insn>.allocate(capacity: 2048)
        p.initialize(repeating: Insn(), count: 2048)
        decodedPages.append(p)
        t[i2] = p
        memory.markCode(pc)
        return p
    }

    func invalidateCode(at addr: UInt32) {
        // Invalidate the whole page (and the last slot of the previous page, which may hold a
        // 32-bit instruction straddling into this page).
        if let t = dl1[Int(addr >> 22)], let p = t[Int((addr >> 12) & 0x3FF)] {
            for i in 0..<2048 { p[i].op = .none }
        }
        let prev = (addr & ~0xFFF) &- 2
        if let t = dl1[Int(prev >> 22)], let p = t[Int((prev >> 12) & 0x3FF)] { p[2047].op = .none }
        memory.clearCode(addr)
    }

    /// Drop all cached decodes (e.g. after the host rewrote code).
    public func flushDecodeCache() {
        for p in decodedPages { for i in 0..<2048 { p[i].op = .none } }
    }

    @inline(never)
    func decodeAt(_ pc: UInt32, _ slot: UnsafeMutablePointer<Insn>) throws -> Insn {
        let hw1 = try memory.fetch16(pc)
        var insn: Insn
        if hw1 >> 11 >= 0x1D {
            let hw2 = try memory.fetch16(pc &+ 2)
            insn = ThumbDecoder.decode32(UInt32(hw1), UInt32(hw2), pc)
            if (pc &+ 2) & 0xFFF == 0 { _ = cachePage(pc &+ 2); memory.markCode(pc &+ 2) } // straddling: watch next page
        } else {
            insn = ThumbDecoder.decode16(UInt32(hw1), pc)
        }
        memory.markCode(pc)
        slot.pointee = insn
        return insn
    }

    // MARK: - Run

    /// Execute from `pc` (bit 0 ignored) until the pc equals `stop` (checked before each
    /// instruction) or `maxInstructions` instructions have been counted (<= 0: no limit).
    public func run(from pc: UInt32, until stop: UInt32, maxInstructions: Int) throws {
        st[15] = pc & ~1
        let limit: UInt64 = maxInstructions > 0 ? UInt64(maxInstructions) : UInt64.max
        let stopPC = stop & ~1
        if blockHook != nil || traceHook != nil {
            try runLoop(ObservedLoop.self, stopPC, limit)
        } else {
            try runLoop(FastLoop.self, stopPC, limit)
        }
    }

    /// Execute exactly one instruction (hooks included). Returns false if a hook redirected.
    public func step() throws {
        if blockHook != nil || traceHook != nil { try runLoop(ObservedLoop.self, 0xFFFF_FFFF, 1) }
        else { try runLoop(FastLoop.self, 0xFFFF_FFFF, 1) }
    }

    /// The interpreter loop, specialized per mode so the fast path carries no observer checks.
    func runLoop<M: LoopMode>(_ mode: M.Type, _ stop: UInt32, _ limit: UInt64) throws {
        let observed = M.observed
        let st = self.st
        let counter = self.counter
        var executed: UInt64 = 0
        let count0 = counter.pointee
        defer { counter.pointee = count0 &+ executed }
        var pageBase: UInt32 = 1          // impossible page base -> forces lookup
        var page = UnsafeMutablePointer<Insn>(bitPattern: 0x10)!
        var blockStart = true
        while true {
            let pc = st[15]
            if pc == stop || executed >= limit { return }
            if observed, blockStart, let bh = blockHook {
                st[S.pcWritten] = 0
                bh(self, pc)
                if st[S.pcWritten] != 0 { blockStart = true; continue }
            }
            blockStart = false
            let it = st[S.it]
            var insn = Insn()
            if it != 0 {
                // Inside an IT block: an instruction whose condition fails is skipped without
                // being counted, traced or hooked (Unicorn/QEMU behaviour).
                if pc & ~0xFFF != pageBase { pageBase = pc & ~0xFFF; page = cachePage(pc) }
                let slot = page + Int((pc & 0xFFF) >> 1)
                insn = slot.pointee
                if insn.op == .none {
                    do { insn = try decodeAt(pc, slot) } catch { throw fixPC(error, pc) }
                }
                if !conditionPassed(it >> 4) && insn.op != .bkpt {
                    st[S.it] = it & 7 == 0 ? 0 : (it & 0xE0) | ((it << 1) & 0x1F)
                    st[15] = pc &+ UInt32(insn.len)
                    if observed && insn.flags & F.branch != 0 { blockStart = true }
                    continue
                }
            }
            executed &+= 1
            if observed, let th = traceHook { counter.pointee = count0 &+ executed; th(self, pc) }
            if hookFilter(pc), let h = pcHooks[pc] {
                counter.pointee = count0 &+ executed
                st[S.pcWritten] = 0
                h(self)
                if st[S.pcWritten] != 0 { blockStart = true; continue }
            }
            if it == 0 {
                if pc & ~0xFFF != pageBase { pageBase = pc & ~0xFFF; page = cachePage(pc) }
                let slot = page + Int((pc & 0xFFF) >> 1)
                insn = slot.pointee
                if insn.op == .none {
                    do { insn = try decodeAt(pc, slot) } catch { throw fixPC(error, pc) }
                }
            }
            st[15] = pc &+ 4
            do {
                // Hot operations inline (identical semantics to execute(), which is too large to
                // be inlined); everything else goes through execute().
                let mem = memory
                let next: UInt32
                switch insn.op {
                case .ldrI: W(insn.d, try mem.read32(R(insn.n) &+ insn.imm)); next = pc &+ UInt32(insn.len)
                case .ldrbI: W(insn.d, UInt32(try mem.read8(R(insn.n) &+ insn.imm))); next = pc &+ UInt32(insn.len)
                case .ldrhI: W(insn.d, UInt32(try mem.read16(R(insn.n) &+ insn.imm))); next = pc &+ UInt32(insn.len)
                case .strI: try mem.write32(R(insn.n) &+ insn.imm, R(insn.d)); next = pc &+ UInt32(insn.len)
                case .strbI: try mem.write8(R(insn.n) &+ insn.imm, UInt8(truncatingIfNeeded: R(insn.d))); next = pc &+ UInt32(insn.len)
                case .ldrbR: W(insn.d, UInt32(try mem.read8(R(insn.n) &+ (R(insn.m) << UInt32(insn.a))))); next = pc &+ UInt32(insn.len)
                case .ldrR: W(insn.d, try mem.read32(R(insn.n) &+ (R(insn.m) << UInt32(insn.a)))); next = pc &+ UInt32(insn.len)
                case .movRR: W(insn.d, R(insn.m)); next = pc &+ UInt32(insn.len)
                case .movI:
                    W(insn.d, insn.imm)
                    if setFlags(insn) { setNZ(insn.imm); immCarry(insn) }
                    next = pc &+ UInt32(insn.len)
                case .addI: W(insn.d, addC(R(insn.n), insn.imm, 0, setFlags(insn))); next = pc &+ UInt32(insn.len)
                case .subI: W(insn.d, addC(R(insn.n), ~insn.imm, 1, setFlags(insn))); next = pc &+ UInt32(insn.len)
                case .addRR: W(insn.d, addC(R(insn.n), R(insn.m), 0, setFlags(insn))); next = pc &+ UInt32(insn.len)
                case .subRR: W(insn.d, addC(R(insn.n), ~R(insn.m), 1, setFlags(insn))); next = pc &+ UInt32(insn.len)
                case .cmpI: _ = addC(R(insn.n), ~insn.imm, 1, true); next = pc &+ UInt32(insn.len)
                case .cmpRR: _ = addC(R(insn.n), ~R(insn.m), 1, true); next = pc &+ UInt32(insn.len)
                case .b: next = insn.imm
                case .bcond: next = conditionPassed(UInt32(insn.a)) ? insn.imm : pc &+ UInt32(insn.len)
                case .bl: st[14] = (pc &+ 4) | 1; next = insn.imm
                case .cbz: next = R(insn.n) == 0 ? insn.imm : pc &+ 2
                case .cbnz: next = R(insn.n) != 0 ? insn.imm : pc &+ 2
                case .it: st[S.it] = insn.imm; next = pc &+ 2
                case .uxtab where insn.x == 0: W(insn.d, R(insn.n) &+ (R(insn.m) & 0xFF)); next = pc &+ UInt32(insn.len)
                case .movR:
                    if setFlags(insn) {
                        let (r, c) = shiftC(R(insn.m), insn.x, UInt32(insn.a))
                        W(insn.d, r); logicFlags(r, c)
                    } else { W(insn.d, shiftVal(R(insn.m), insn.x, UInt32(insn.a))) }
                    next = pc &+ UInt32(insn.len)
                case .ldrbW:
                    let base = R(insn.n), off = base &+ insn.imm
                    let v = UInt32(try mem.read8(insn.x == 1 ? off : base))
                    W(insn.n, off); W(insn.d, v)
                    next = pc &+ 4
                case .strbW:
                    let base = R(insn.n), off = base &+ insn.imm
                    try mem.write8(insn.x == 1 ? off : base, UInt8(truncatingIfNeeded: R(insn.d)))
                    W(insn.n, off)
                    next = pc &+ 4
                case .bx: next = try interwork(R(insn.m), pc)
                default: next = try execute(insn, pc)
                }
                st[15] = next
            } catch {
                st[15] = pc
                throw fixPC(error, pc)
            }
            if it != 0 { st[S.it] = it & 7 == 0 ? 0 : (it & 0xE0) | ((it << 1) & 0x1F) }
            if observed && insn.flags & F.branch != 0 { blockStart = true }
        }
    }

    @inline(never)
    func fixPC(_ e: Error, _ pc: UInt32) -> Error {
        if case let CPUError.unmapped(a, addr, size, _) = e { return CPUError.unmapped(access: a, address: addr, size: size, pc: pc) }
        if case let CPUError.alignment(addr, _) = e { return CPUError.alignment(address: addr, pc: pc) }
        return e
    }

    @inline(__always)
    func conditionPassed(_ cond: UInt32) -> Bool {
        let st = self.st
        switch cond & 0xF {
        case 0: return st[S.z] != 0
        case 1: return st[S.z] == 0
        case 2: return st[S.c] != 0
        case 3: return st[S.c] == 0
        case 4: return st[S.n] != 0
        case 5: return st[S.n] == 0
        case 6: return st[S.v] != 0
        case 7: return st[S.v] == 0
        case 8: return st[S.c] != 0 && st[S.z] == 0
        case 9: return st[S.c] == 0 || st[S.z] != 0
        case 10: return st[S.n] == st[S.v]
        case 11: return st[S.n] != st[S.v]
        case 12: return st[S.z] == 0 && st[S.n] == st[S.v]
        case 13: return st[S.z] != 0 || st[S.n] != st[S.v]
        default: return true
        }
    }
}

protocol LoopMode { static var observed: Bool { get } }
enum FastLoop: LoopMode { static var observed: Bool { false } }
enum ObservedLoop: LoopMode { static var observed: Bool { true } }
