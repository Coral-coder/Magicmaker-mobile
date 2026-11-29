import Foundation

// BandFirmwareRunner: runs the MagicBand+ application firmware (61.gbl, linked at 0x6000) on the
// CortexM interpreter and answers, for one BLE advertisement, what the band does.
//
// It reproduces the desktop reference harness (Unicorn-based band_verdict on
// top of emu_led.run_advert and emu_gold.new_uc): the same boot, the same RTOS / HAL shims, the
// same host-side event loop and the same LED-timeline extraction. The machine is booted and
// initialised once in `init`; every `run` restores that snapshot, so each run starts from the
// identical post-init state the oracle builds from scratch.
//
// The CortexM sources, BandFirmwareImage.swift and this file are compiled into one module (the
// snapshot restore uses the module-internal page storage and decode-cache invalidation).

/// What the band does with one advertisement.
struct BandVerdict {
    enum Kind: String { case accepted, ignored, noEffect = "no-effect" }

    /// Disney (0x0183) records the band's parser visited, in order: record type and length.
    var records: [(type: UInt8, length: Int)]
    var verdict: Kind
    /// Human explanation, worded exactly as the reference oracle.
    var reason: String
    /// The E9 gate's minimum RSSI (dBm), when the advertisement reached the gate.
    var rssiThreshold: Int?
    /// LED timeline (changes only, effect frames only): ms since the advertisement, 5 LEDs.
    var leds: [(ms: Int, leds: [BandRGB])]
    /// Messages posted on the band app's component bus (AGT:App): ms, destination, first 16 bytes.
    var bus: [(ms: Int, dest: Int, bytes: [UInt8])]
    /// Haptics: bus messages to the haptics component and calls reaching the haptic HAL.
    var vibration: [(ms: Int, detail: String)]
}

final class BandFirmwareRunner {
    enum RunnerError: Error { case badImage(String) }

    // MARK: - Firmware addresses (MagicBand+ application 61.gbl)

    /// Image link address.
    static let imageBase: UInt32 = 0x6000
    /// Host return address: calls run until the pc reaches it (mapped, never executed).
    static let stop: UInt32 = 0x1100_0000
    /// Band RAM (128 KiB) and the shim heap (bump allocator, 4 MiB).
    static let ram: UInt32 = 0x2000_0000, ramSize: UInt32 = 0x2_0000
    static let heapBase: UInt32 = 0x3000_0000, heapSize: UInt32 = 0x40_0000
    /// .data initialisation done by the reset handler 0x62d0: copy flash 0xcc114 -> RAM.
    static let dataSrc: UInt32 = 0xcc114, dataDst: UInt32 = 0x2000_04c0, dataEnd: UInt32 = 0x2000_1b94
    /// LED engine boot init (called from 0x59860 at startup; 0x5eaec sets the motion period etc).
    static let ledEngineBootInit: UInt32 = 0x5a14c
    /// Band LED init: creates the Ledmgr instance and the band's LED state.
    static let bandLedInit: UInt32 = 0x54930
    /// Ledmgr dispatcher task "started" flag (set by the task body 0x39cf0).
    static let ledmgrDispatcherStarted: UInt32 = 0x2001_1eb4
    /// Receive-handler registration 0x5c538, fed the 12-word literal table at 0x59584 that the app
    /// init (0x5946a..0x5949c) builds on its stack (with a 0 inserted as word 2).
    static let registerReceiveHandlers: UInt32 = 0x5c538
    static let receiveHandlerLiterals: UInt32 = 0x59584
    /// In-park broadcast listening flag (gate in 0x571ac).
    static let listeningFlag: UInt32 = 0x2001_3624
    /// Scan report entry: 0x571ac(report*), report = mac[6], ?, rssi, adv[...], adv length at +0x48.
    static let scanReport: UInt32 = 0x571ac
    /// Effect player: animation-finished delivery for slot N.
    static let effectFinished: UInt32 = 0x5625c
    /// Pre-delay timer callback (re-enters the E9 handler and builds the effect).
    static let preDelayCallback: UInt32 = 0x55f98
    /// Ledmgr message handler (queue receive): 0x39ddc(0, msg).
    static let ledmgrMessage: UInt32 = 0x39ddc
    /// Ledmgr timer callback: 0x39daa(timer).
    static let ledmgrTimer: UInt32 = 0x39daa
    /// AGT:App component table: handler for bus destination d (d <= 10) at +4*d.
    static let componentTable: UInt32 = 0x2001_01d0
    /// E9 effect context; +0x6d holds the signed minimum RSSI.
    static let e9Context: UInt32 = 0x2001_3d88

    /// Observation points (band_verdict.py).
    static let obsRecord: UInt32 = 0x5c608      // per-record parser: r0 = type, r1 = length
    static let obsE9Gate: UInt32 = 0x5c716      // E9 RSSI gate
    static let obsE9Decode: UInt32 = 0x5a4fc    // E9 body decoder
    static let obsPlay: UInt32 = 0x549b8        // band LED play (effect accepted)

    /// emu_gold stubs (return 0): 0x70678 and the pre-delay timer start/stop 0x55370/0x55374;
    /// 0x55378 = FreeRTOS tick read (writes tick 0 to *r0, returns 0).
    static let goldStub: UInt32 = 0x70678
    static let tickRead: UInt32 = 0x55378
    static let preDelayTimerStart: UInt32 = 0x55370
    static let preDelayTimerStop: UInt32 = 0x55374

    /// emu_led RTOS / HAL shims.
    static let shimLog: UInt32 = 0x3dbe8           // log(..., fmt in r3): no-op
    static let shimMalloc: UInt32 = 0x43bf0        // malloc(heap, flags, size r2)
    static let shimPool: UInt32 = 0x430f4          // message-pool block (0x40 bytes)
    static let shimCalloc: UInt32 = 0x43c80        // calloc(heap, flags, 1, bytes r3)
    static let shimHandle: UInt32 = 0x4307c        // RTOS object handle (64 bytes)
    static let shimReturn0: [UInt32] = [0x43cbc, 0x43134, 0x43180, 0x4327a, 0x432a4, 0x4320e, // free, mutex, ...
                                        0x4553c, 0x45670, 0x459b4, 0x4576c]                    // LED HAL no-ops
    static let shimQueueSend: UInt32 = 0x391e8     // queue send(q, type, msg r2 [0x2c bytes])
    static let shimTimerStart: UInt32 = 0x2193c    // timer start(timer r0, ms r1)
    static let shimTimerStop: UInt32 = 0x219d4     // timer stop(timer r0)
    static let shimClock: UInt32 = 0x21858         // clock_gettime(?, out r1) -> {i64 sec, i32 ns}
    static let shimHalFrame: UInt32 = 0x45a70      // LED HAL: set all (array r0, count r1, 5 bytes each)
    static let shimHalCount: UInt32 = 0x45708      // LED HAL: number of LEDs (*r0 = 5)
    static let shimHalSetState: UInt32 = 0x4585c   // LED HAL: set one (led r0, state r1 [5 bytes])
    static let shimFinished: UInt32 = 0x54530      // Ledmgr 'animation finished'(name "pN" r0, reason r1)
    static let shimBusPost: UInt32 = 0x276e8       // AGT:App bus post(msg r0); dest = byte at msg-4
    /// Any other call from Ledmgr code into the LED HAL succeeds (no hardware).
    static let ledmgrCode: Range<UInt32> = 0x39c00..<0x3e000
    static let ledHal: Range<UInt32> = 0x45000..<0x46000

    /// Haptics: ace_haptic and AGT:HapticsManager code; bus destination of the haptics component.
    static let hapticHal: Range<UInt32> = 0x6e000..<0x6f600
    static let hapticsManager: Range<UInt32> = 0x53fc0..<0x54170
    static let hapticsDest = 8

    static let callSP: UInt32 = 0x2001_E000, bootSP: UInt32 = 0x2001_F000
    static let callBudget = 20_000_000, bootBudget = 2_000_000
    static let thumbSelfBranch: UInt16 = 0xE7FE   // `b .`

    // MARK: - State

    private enum Event { case record(UInt32, UInt32), e9gate(Int), e9decode, play }

    /// Host-side model state (emu_led.Sim fields plus band_verdict's event list).
    private struct SimState {
        var nowNs: Int64 = 0
        var heap: UInt64 = UInt64(BandFirmwareRunner.heapBase) + 0x100
        var timers: [(timer: UInt32, deadline: Int64)] = []   // insertion-ordered (Python dict)
        var pre: [Int64] = []
        var sent: [[UInt8]] = []
        var fin: [Int] = []
        var bus: [(dest: Int, msg: UInt32)] = []
        var busLog: [(ns: Int64, dest: Int, bytes: [UInt8])] = []
        var hal: [(ns: Int64, led: Int, data: [UInt8])] = []  // led -1: whole-frame write
        var prevBlock: UInt32 = 0
        var events: [Event] = []
        var vibration: [(ns: Int64, detail: String)] = []
        var hapticPrevBlock: UInt32 = 0
    }

    private struct CPUState {
        var regs: [UInt32]; var fpr: [UInt32]
        var xpsr: UInt32, fpscr: UInt32, fpdscr: UInt32
        var control: UInt32, primask: UInt32, basepri: UInt32, faultmask: UInt32
        var msp: UInt32, psp: UInt32
    }

    private struct Fault: Error { let pc: UInt32 }

    private let cpu: CortexM
    private let mem: Memory
    private let image: [UInt8]
    private var sim = SimState()
    private var hostFault: UInt32?
    private var initSim = SimState()
    private var initCPU: CPUState!
    private var initMemory: [(region: MemoryRegion, bytes: [UInt8])] = []
    private var zeroPage = [UInt8](repeating: 0, count: 0x1000)

    // MARK: - Init: boot + band init, then snapshot

    init(image: BandFirmwareImage) throws {
        guard image.loadAddress == Self.imageBase, !image.bytes.isEmpty,
              Int(Self.dataSrc - Self.imageBase) + Int(Self.dataEnd - Self.dataDst) <= image.bytes.count,
              Int(Self.receiveHandlerLiterals - Self.imageBase) + 48 <= image.bytes.count else {
            throw RunnerError.badImage("unexpected firmware image")
        }
        self.image = image.bytes
        mem = Memory()
        cpu = CortexM(memory: mem)
        cpu.setUnicornCompatibility(true)   // the oracle is Unicorn 2.1 (QEMU 5): no LDRD/LDM alignment traps
        cpu.xpsr = 0x4000_0000              // Unicorn's initial xPSR (Z set)

        // emu_gold.new_uc(): flash 0..FW_SIZE holding the image, RAM, the STOP page, lazy 4 KiB pages.
        let fwSize = (UInt64(Self.imageBase) + UInt64(image.bytes.count) + 0xFFFF) & ~0xFFFF
        try mem.map(base: 0, size: UInt32(fwSize), name: "flash")
        try mem.writeBytes(Self.imageBase, image.bytes)
        try mem.map(base: Self.ram, size: Self.ramSize, name: "ram")
        try mem.map(base: Self.stop, size: 0x1000, name: "stop")
        mem.unmappedHook = { m, _, addr, _ in
            (try? m.map(base: addr & ~0xFFF, size: 0x1000, name: "lazy")) != nil
        }
        let d0 = Int(Self.dataSrc - Self.imageBase)
        try mem.writeBytes(Self.dataDst, image.bytes[d0..<d0 + Int(Self.dataEnd - Self.dataDst)])

        // Boot runs with only emu_gold's hooks (run_advert has already un-stubbed 0x549b8/0x54b18).
        installHooks(boot: true)
        cpu.sp = Self.bootSP; cpu.lr = Self.stop | 1
        do { try cpu.run(from: Self.ledEngineBootInit | 1, until: Self.stop, maxInstructions: Self.bootBudget) }
        catch { throw RunnerError.badImage("boot failed: \(error)") }

        // emu_led.Sim(): heap, then the full shim / observation set.
        try mem.map(base: Self.heapBase, size: Self.heapSize, name: "heap")
        installHooks(boot: false)

        // run_advert: band LED init, dispatcher flag, receive handlers, listening flag.
        do {
            try call(Self.bandLedInit, [0])
            try mem.writeBytes(Self.ledmgrDispatcherStarted, [1])
            var words: [UInt32] = (0..<12).map { imageWord(Self.receiveHandlerLiterals + 4 * UInt32($0)) }
            words.insert(0, at: 2)
            let p = try alloc(0x40)
            try mem.writeBytes(p, words.flatMap { w in (0..<4).map { UInt8(truncatingIfNeeded: w >> (8 * UInt32($0))) } })
            try call(Self.registerReceiveHandlers, [p])
            try mem.writeBytes(Self.listeningFlag, [1])
        } catch { throw RunnerError.badImage("band init failed: \(error)") }

        // Snapshot.
        initSim = sim
        initCPU = saveCPU()
        initMemory = mem.regions.map { ($0, $0.bytes) }
    }

    // MARK: - Run one advertisement

    /// `packet` is the manufacturer-specific payload (company id first: 83 01 ...), `rssi` in dBm.
    func run(packet: [UInt8], rssi: Int, untilMs: Int) throws -> BandVerdict {
        restore()
        // adv = one AD structure: length, 0xFF (manufacturer specific), payload
        guard packet.count + 2 <= 255 else {
            return BandVerdict(records: [], verdict: .ignored, reason: "advertisement too long",
                               rssiThreshold: nil, leds: [], bus: [], vibration: [])
        }
        let adv = [UInt8(packet.count + 1), 0xFF] + packet
        do {
            // report: mac[0..6] = 0, [7] = rssi, adv at +8, adv length at +0x48 (Python bytearray
            // slice assignment: a long adv grows the buffer instead of being truncated).
            var rep = [UInt8](repeating: 0, count: 0x50)
            rep[7] = UInt8(truncatingIfNeeded: rssi)
            rep.replaceSubrange(8..<min(8 + adv.count, rep.count), with: adv)
            rep[0x48] = UInt8(adv.count)
            let p = try alloc(0x50)
            try hostWrite(p, rep)
            try call(Self.scanReport, [p])
            try eventLoop(untilMs: untilMs)
        } catch let f as Fault {
            return BandVerdict(records: records(), verdict: .ignored,
                               reason: "band firmware fault at 0x" + String(f.pc, radix: 16),
                               rssiThreshold: nil, leds: [], bus: [], vibration: vibration())
        }
        return verdict(rssi: rssi)
    }

    private func eventLoop(untilMs: Int) throws {
        let tEnd = Int64(untilMs) * 1_000_000
        var steps = 0
        while steps < 100_000 {
            steps += 1
            if !sim.fin.isEmpty { try call(Self.effectFinished, [UInt32(truncatingIfNeeded: sim.fin.removeFirst())]); continue }
            if !sim.bus.isEmpty {
                let (dest, m) = sim.bus.removeFirst()
                let h = dest <= 10 ? try hostWord(Self.componentTable + 4 * UInt32(dest)) : 0
                if h != 0 { try call(h & ~1, [m]) }
                continue
            }
            if !sim.sent.isEmpty {
                let m = sim.sent.removeFirst()
                let q = try alloc(0x40); try hostWrite(q, m)
                try call(Self.ledmgrMessage, [0, q]); continue
            }
            // min over (deadline, kind, key) with kind 'p' < 't'
            var best: (d: Int64, timer: Bool, k: UInt32)? = nil
            for (k, d) in sim.timers {
                if best == nil || d < best!.d || (d == best!.d && best!.timer && k < best!.k) { best = (d, true, k) }
            }
            for d in sim.pre where best == nil || d < best!.d || (d == best!.d && best!.timer) { best = (d, false, 0) }
            guard let b = best, b.d <= tEnd else { break }
            sim.nowNs = max(sim.nowNs, b.d)
            if !b.timer {
                sim.pre.remove(at: sim.pre.firstIndex(of: b.d)!)
                try call(Self.preDelayCallback, [0])
            } else {
                sim.timers.removeAll { $0.timer == b.k }
                try call(Self.ledmgrTimer, [b.k])
            }
        }
    }

    // MARK: - Verdict (band_verdict.verdict)

    private func records() -> [(type: UInt8, length: Int)] {
        sim.events.compactMap { if case let .record(t, l) = $0 { return (UInt8(truncatingIfNeeded: t), Int(l)) } else { return nil } }
    }

    private func vibration() -> [(ms: Int, detail: String)] {
        sim.vibration.map { (Int($0.ns / 1_000_000), $0.detail) }
    }

    private func verdict(rssi: Int) -> BandVerdict {
        let recs = records()
        // LED timeline: changes only; frames containing the idle/listening colour 01 20 b1 are skipped
        var cur = [String](repeating: "000000", count: 5)
        var leds: [(ms: Int, cur: [String])] = []
        func hex(_ b: ArraySlice<UInt8>) -> String { b.map { String(format: "%02x", $0) }.joined() }
        for h in sim.hal {
            if h.led >= 0 {
                if h.led < 5 { cur[h.led] = h.data[0] != 0 ? hex(h.data[2..<5]) : "000000" }
            } else {
                for i in 0..<5 {
                    let o = i * 5
                    let on: Bool = o + 5 <= h.data.count && h.data[o] != 0
                    cur[i] = on ? hex(h.data[(o + 2)..<(o + 5)]) : "000000"
                }
            }
            if cur.joined().contains("0120b1") { continue }
            let ms = Int(h.ns / 1_000_000)
            if let last = leds.last, last.ms == ms { leds[leds.count - 1] = (ms, cur) }
            else if leds.last.map({ $0.cur != cur }) ?? true { leds.append((ms, cur)) }
        }
        var played = false, decoded = false, gate: Int? = nil
        for e in sim.events {
            switch e {
            case .play: played = true
            case .e9decode: decoded = true
            case let .e9gate(t): if gate == nil { gate = t }
            case .record: break
            }
        }
        let v: BandVerdict.Kind, why: String
        if recs.isEmpty { v = .ignored; why = "no Disney (0x0183) records parsed" }
        else if played { v = .accepted; why = "effect played" }
        else if let g = gate, rssi < g { v = .ignored; why = "signal \(rssi) dBm below the band's \(g) dBm minimum" }
        else if decoded { v = .ignored; why = "effect body rejected by the band" }
        else if recs.contains(where: { $0.type == 0xE9 }) { v = .ignored; why = "E9 record not processed" }
        else { v = .noEffect; why = "records processed, nothing to show" }
        return BandVerdict(
            records: recs, verdict: v, reason: why, rssiThreshold: gate,
            leds: leds.map { e in (e.ms, e.cur.map { s in
                let x = UInt32(s, radix: 16) ?? 0
                return BandRGB(r: UInt8(x >> 16), g: UInt8((x >> 8) & 0xFF), b: UInt8(x & 0xFF))
            }) },
            bus: sim.busLog.map { (Int($0.ns / 1_000_000), $0.dest, $0.bytes) },
            vibration: vibration())
    }

    // MARK: - Host helpers

    private func imageWord(_ a: UInt32) -> UInt32 {
        let o = Int(a - Self.imageBase)
        return UInt32(image[o]) | UInt32(image[o + 1]) << 8 | UInt32(image[o + 2]) << 16 | UInt32(image[o + 3]) << 24
    }

    /// Host memory access failures end the run as a fault at the current pc (the Python oracle
    /// raises out of the hook, which stops emulation there).
    private func hostRead(_ a: UInt64, _ n: Int) throws -> [UInt8] {
        guard a + UInt64(n) <= 0x1_0000_0000, n <= 0x10_0000, let b = try? mem.readBytes(UInt32(a), count: n)
        else { throw Fault(pc: cpu.pc) }
        return b
    }
    private func hostWrite(_ a: UInt64, _ b: [UInt8]) throws {
        guard a + UInt64(b.count) <= 0x1_0000_0000, (try? mem.writeBytes(UInt32(a), b)) != nil else { throw Fault(pc: cpu.pc) }
    }
    private func hostWrite(_ a: UInt32, _ b: [UInt8]) throws { try hostWrite(UInt64(a), b) }
    private func hostWord(_ a: UInt32) throws -> UInt32 {
        let b = try hostRead(UInt64(a), 4)
        return UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }

    /// Sim.alloc: 8-byte aligned bump allocation, zero filled (at least 4 bytes).
    private func alloc(_ n: UInt32) throws -> UInt32 {
        let a = (sim.heap + 7) & ~7
        let size = max(UInt64(n), 4)
        sim.heap = a + size
        guard size <= UInt64(Self.heapSize) else { throw Fault(pc: cpu.pc) }
        try hostWrite(a, [UInt8](repeating: 0, count: Int(size)))
        return UInt32(a)
    }

    /// Sim.call: args in r0.., sp = 0x2001E000, lr = STOP, up to 20M instructions.
    private func call(_ fn: UInt32, _ args: [UInt32]) throws {
        for (k, v) in args.enumerated() { cpu.setReg(k, v) }
        cpu.sp = Self.callSP; cpu.lr = Self.stop | 1
        hostFault = nil
        do { try cpu.run(from: fn | 1, until: Self.stop, maxInstructions: Self.callBudget) }
        catch let e as CPUError { throw Fault(pc: Self.faultPC(e, cpu.pc)) }
        if let pc = hostFault { throw Fault(pc: pc) }
    }

    private static func faultPC(_ e: CPUError, _ fallback: UInt32) -> UInt32 {
        switch e {
        case let .unmapped(_, _, _, pc), let .alignment(_, pc), let .undefined(pc, _), let .svc(pc, _),
             let .bkpt(pc, _), let .udf(pc, _), let .invalidState(pc, _): return pc
        default: return fallback
        }
    }

    // MARK: - Hooks

    private func installHooks(boot: Bool) {
        var hooks: [UInt32: [CortexM.Hook]] = [:]
        func add(_ a: UInt32, _ h: @escaping CortexM.Hook) { hooks[a, default: []].append(h) }
        let ret0: CortexM.Hook = { c in c.r0 = 0; c.pc = c.lr }

        // emu_gold hooks (first)
        add(Self.tickRead) { c in _ = try? c.memory.writeWord(c.r0, 0); c.r0 = 0; c.pc = c.lr }
        for a in [Self.goldStub, Self.preDelayTimerStart, Self.preDelayTimerStop] { add(a, ret0) }
        if boot { cpu.pcHooks = hooks.mapValues { Self.compose($0) }; cpu.blockHook = nil; return }

        // emu_led.Sim shims (second)
        // A guarded host access: on failure record a fault at the hooked pc and end the call.
        func guarded(_ body: @escaping (CortexM) throws -> UInt32) -> CortexM.Hook {
            return { [unowned self] c in
                let at = c.pc
                do { c.r0 = try body(c); c.pc = c.lr } catch { self.hostFault = at; c.pc = Self.stop }
            }
        }
        add(Self.shimLog, ret0)
        add(Self.shimMalloc, guarded { [unowned self] c in try self.alloc(c.r2) })
        add(Self.shimPool, guarded { [unowned self] _ in try self.alloc(0x40) })
        add(Self.shimReturn0[0], ret0)
        for a in Self.shimReturn0.dropFirst() { add(a, ret0) }
        add(Self.shimHandle, guarded { [unowned self] _ in try self.alloc(64) })
        add(Self.shimQueueSend, guarded { [unowned self] c in
            self.sim.sent.append(try self.hostRead(UInt64(c.r2), 0x2c)); return 0 })
        add(Self.shimTimerStart, guarded { [unowned self] c in
            let t = c.r0, d = self.sim.nowNs + Int64(c.r1) * 1_000_000
            if let k = self.sim.timers.firstIndex(where: { $0.timer == t }) { self.sim.timers[k].deadline = d }
            else { self.sim.timers.append((t, d)) }
            return 0 })
        add(Self.shimTimerStop, guarded { [unowned self] c in self.sim.timers.removeAll { $0.timer == c.r0 }; return 0 })
        add(Self.shimClock, guarded { [unowned self] c in
            let out = c.r1
            if out != 0 {
                let sec = UInt64(bitPattern: self.sim.nowNs / 1_000_000_000), ns = UInt32(self.sim.nowNs % 1_000_000_000)
                var b: [UInt8] = (0..<8).map { UInt8(truncatingIfNeeded: sec >> (8 * UInt64($0))) }
                b += (0..<4).map { UInt8(truncatingIfNeeded: ns >> (8 * UInt32($0))) }
                try self.hostWrite(out, b)
            }
            return 0 })
        add(Self.shimHalFrame, guarded { [unowned self] c in
            let n = UInt64(c.r1) * 5
            guard n <= 0x10_0000 else { throw Fault(pc: c.pc) }
            self.sim.hal.append((self.sim.nowNs, -1, try self.hostRead(UInt64(c.r0), Int(n)))); return 0 })
        add(Self.shimHalCount, guarded { [unowned self] c in try self.hostWrite(c.r0, [5]); return 0 })
        add(Self.shimHalSetState, guarded { [unowned self] c in
            let st = try self.hostRead(UInt64(c.r1), 5)
            self.sim.hal.append((self.sim.nowNs, Int(c.r0), st)); return 0 })
        // run_advert's replacements
        add(Self.preDelayTimerStart, guarded { [unowned self] c in self.sim.pre.append(self.sim.nowNs + Int64(c.r1) * 1_000_000); return 0 })
        add(Self.shimFinished, guarded { [unowned self] c in
            if c.r1 == 1 {
                let nm = try self.hostRead(UInt64(c.r0), 4).prefix { $0 != 0 }
                if nm.count == 2 && nm.first == UInt8(ascii: "p") { self.sim.fin.append(Int(nm.last!) - 0x30) }
            }
            return 0 })
        add(Self.shimBusPost, guarded { [unowned self] c in
            let m = c.r0
            if m != 0 {
                guard m >= 4 else { throw Fault(pc: c.pc) }
                let dest = Int(try self.hostRead(UInt64(m - 4), 1)[0])
                let bytes = try self.hostRead(UInt64(m), 16)
                self.sim.bus.append((dest, m)); self.sim.busLog.append((self.sim.nowNs, dest, bytes))
                if dest == Self.hapticsDest {
                    self.sim.vibration.append((self.sim.nowNs, "app-bus message to haptics: " + bytes.map { String(format: "%02x", $0) }.joined()))
                }
            }
            return 0 })

        // band_verdict observation hooks (last; they never redirect)
        add(Self.obsRecord) { [unowned self] c in self.sim.events.append(.record(c.r0, c.r1)) }
        add(Self.obsE9Gate) { [unowned self] c in
            let t = (try? c.memory.readBytes(Self.e9Context + 0x6d, count: 1)[0]) ?? 0
            self.sim.events.append(.e9gate(Int(Int8(bitPattern: t))))
        }
        add(Self.obsE9Decode) { [unowned self] _ in self.sim.events.append(.e9decode) }
        add(Self.obsPlay) { [unowned self] _ in self.sim.events.append(.play) }

        let shimAddrs = Set(hooks.keys.filter { $0 != Self.obsRecord && $0 != Self.obsE9Gate && $0 != Self.obsE9Decode && $0 != Self.obsPlay && $0 != Self.tickRead && $0 != Self.goldStub })
        cpu.pcHooks = hooks.mapValues { Self.compose($0) }
        cpu.blockHook = { [unowned self] c, a in
            // haptics: entry into the haptic HAL / HapticsManager code from outside it
            let inHaptic = Self.hapticHal.contains(a) || Self.hapticsManager.contains(a)
            if inHaptic {
                let p = self.sim.hapticPrevBlock
                if !(Self.hapticHal.contains(p) || Self.hapticsManager.contains(p)) {
                    self.sim.vibration.append((self.sim.nowNs, "haptic call 0x" + String(a, radix: 16)))
                }
            }
            self.sim.hapticPrevBlock = a
            // Sim.blk: Ledmgr -> LED HAL calls without a shim succeed
            let prev = self.sim.prevBlock
            if Self.ledmgrCode.contains(prev) && Self.ledHal.contains(a) && !shimAddrs.contains(a) {
                self.sim.prevBlock = a; c.r0 = 0; c.pc = c.lr; return
            }
            self.sim.prevBlock = a
            // `b .` re-entered: the firmware halts here for good (no interrupts in this model).
            // Unicorn would spin out the call's instruction budget with no other effect; end it now.
            if a == prev, let hw = try? c.memory.readBytes(a, count: 2), UInt16(hw[0]) | UInt16(hw[1]) << 8 == Self.thumbSelfBranch {
                c.pc = Self.stop
            }
        }
    }

    private static func compose(_ hs: [CortexM.Hook]) -> CortexM.Hook {
        if hs.count == 1 { return hs[0] }
        return { c in for h in hs { h(c) } }
    }

    // MARK: - Snapshot / restore

    private func saveCPU() -> CPUState {
        CPUState(regs: (0..<16).map { cpu.reg($0) }, fpr: (0..<32).map { cpu.s($0) },
                 xpsr: cpu.xpsr, fpscr: cpu.fpscr, fpdscr: cpu.fpdscr, control: cpu.control,
                 primask: cpu.primask, basepri: cpu.basepri, faultmask: cpu.faultmask, msp: cpu.msp, psp: cpu.psp)
    }

    private func restore() {
        // memory: copy back every 4 KiB page that differs; zero pages mapped after the snapshot
        var known = Set<ObjectIdentifier>()
        for (r, bytes) in initMemory {
            known.insert(ObjectIdentifier(r))
            bytes.withUnsafeBufferPointer { src in
                restoreRegion(r) { off in src.baseAddress! + off }
            }
        }
        for r in mem.regions where !known.contains(ObjectIdentifier(r)) {
            zeroPage.withUnsafeBufferPointer { z in restoreRegion(r) { _ in z.baseAddress! } }
        }
        let s = initCPU!
        cpu.control = s.control
        cpu.msp = s.msp; cpu.psp = s.psp
        for i in 0..<15 { cpu.setReg(i, s.regs[i]) }
        cpu.pc = s.regs[15]
        for i in 0..<32 { cpu.setS(i, s.fpr[i]) }
        cpu.xpsr = s.xpsr; cpu.fpscr = s.fpscr; cpu.fpdscr = s.fpdscr
        cpu.primask = s.primask; cpu.basepri = s.basepri; cpu.faultmask = s.faultmask
        sim = initSim
        hostFault = nil
    }

    private func restoreRegion(_ r: MemoryRegion, _ src: (Int) -> UnsafePointer<UInt8>) {
        var off = 0
        let size = Int(r.size)
        while off < size {
            let s = src(off)
            if memcmp(r.storage + off, s, 0x1000) != 0 {
                (r.storage + off).update(from: s, count: 0x1000)
                let a = r.base + UInt32(off)
                if mem.codeBits[Int(a >> 17)] & (1 << ((a >> 12) & 31)) != 0 { cpu.invalidateCode(at: a) }
            }
            off += 0x1000
        }
    }
}
