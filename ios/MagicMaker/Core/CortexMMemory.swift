// Memory.swift - mapped regions with a two-level 4 KiB page table.
// Pure Swift standard library; no platform APIs. Little-endian guest accesses.

public enum MemoryAccess: Sendable {
    case read, write, fetch
}

/// Errors raised by guest memory accesses and by the CPU.
public enum CPUError: Error, CustomStringConvertible, Equatable, Sendable {
    /// Guest access to an address with no mapped page (and the unmapped hook declined to map one).
    case unmapped(access: MemoryAccess, address: UInt32, size: Int, pc: UInt32)
    /// Misaligned access where the architecture requires alignment (LDRD/STRD/LDM/STM/LDREX/VLDR...).
    case alignment(address: UInt32, pc: UInt32)
    /// Undefined / unimplemented / UNPREDICTABLE encoding. `opcode` is hw1<<16|hw2 (or hw1 for 16-bit).
    case undefined(pc: UInt32, opcode: UInt32)
    case svc(pc: UInt32, imm: UInt32)
    case bkpt(pc: UInt32, imm: UInt32)
    case udf(pc: UInt32, opcode: UInt32)
    /// Branch to an address with bit 0 clear (INVSTATE UsageFault on M-profile).
    case invalidState(pc: UInt32, target: UInt32)
    /// Host-side map request that overlaps an existing region or is not page aligned.
    case badMapping(base: UInt32, size: UInt32)
    /// Host access (from Swift, not the guest) to unmapped memory.
    case hostUnmapped(address: UInt32)

    public var description: String {
        func h(_ v: UInt32) -> String { "0x" + String(v, radix: 16) }
        switch self {
        case let .unmapped(a, addr, size, pc): return "unmapped \(a) of \(size) bytes at \(h(addr)) (pc \(h(pc)))"
        case let .alignment(addr, pc): return "alignment fault at \(h(addr)) (pc \(h(pc)))"
        case let .undefined(pc, op): return "undefined/unimplemented instruction \(h(op)) at pc \(h(pc))"
        case let .svc(pc, imm): return "SVC #\(imm) at pc \(h(pc))"
        case let .bkpt(pc, imm): return "BKPT #\(imm) at pc \(h(pc))"
        case let .udf(pc, op): return "UDF \(h(op)) at pc \(h(pc))"
        case let .invalidState(pc, t): return "branch to ARM state target \(h(t)) at pc \(h(pc))"
        case let .badMapping(b, s): return "bad mapping \(h(b)) size \(h(s))"
        case let .hostUnmapped(a): return "host access to unmapped \(h(a))"
        }
    }
}

/// A contiguous mapped region backed by its own byte buffer.
public final class MemoryRegion {
    public let base: UInt32
    public let size: UInt32
    public let name: String
    let storage: UnsafeMutablePointer<UInt8>

    init(base: UInt32, size: UInt32, name: String) {
        self.base = base
        self.size = size
        self.name = name
        storage = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(size))
        storage.initialize(repeating: 0, count: Int(size))
    }
    deinit { storage.deallocate() }

    /// Copy of the region's bytes.
    public var bytes: [UInt8] { Array(UnsafeBufferPointer(start: storage, count: Int(size))) }
}

public final class Memory {
    public static let pageSize: UInt32 = 0x1000
    typealias PagePtr = UnsafeMutablePointer<UInt8>
    typealias L2 = UnsafeMutablePointer<PagePtr?>

    /// All mapped regions, in mapping order.
    public private(set) var regions: [MemoryRegion] = []

    /// Called on a guest access to an unmapped page. Return true after mapping the page to retry.
    public var unmappedHook: ((Memory, MemoryAccess, UInt32, Int) -> Bool)?

    // l1[addr >> 22] -> l2 table (1024 entries) -> page pointer for (addr >> 12) & 0x3FF
    let l1: UnsafeMutablePointer<L2?>
    // One bit per 4 KiB page: the decode cache holds instructions from this page.
    let codeBits: UnsafeMutablePointer<UInt32>
    /// Set by the CPU: invoked when a write hits a page that holds decoded instructions.
    var codeWriteHandler: ((UInt32) -> Void)?
    /// pc reported in access errors (kept current by the CPU)
    var faultPC: UInt32 = 0

    public init() {
        l1 = UnsafeMutablePointer<L2?>.allocate(capacity: 1024)
        l1.initialize(repeating: nil, count: 1024)
        codeBits = UnsafeMutablePointer<UInt32>.allocate(capacity: 32768)
        codeBits.initialize(repeating: 0, count: 32768)
    }

    deinit {
        for i in 0..<1024 { l1[i]?.deallocate() }
        l1.deallocate()
        codeBits.deallocate()
    }

    // MARK: mapping

    /// Map `size` bytes at `base` (both 4 KiB aligned), zero filled.
    @discardableResult
    public func map(base: UInt32, size: UInt32, name: String = "") throws -> MemoryRegion {
        let end = UInt64(base) + UInt64(size)
        guard size > 0, base & 0xFFF == 0, size & 0xFFF == 0, end <= 0x1_0000_0000,
              UInt64(size) <= UInt64(Int.max) else {        // 32-bit Int hosts (watchOS arm64_32)
            throw CPUError.badMapping(base: base, size: size)
        }
        var a = UInt64(base)
        while a < end {
            if pagePointer(UInt32(a)) != nil { throw CPUError.badMapping(base: base, size: size) }
            a += 0x1000
        }
        let r = MemoryRegion(base: base, size: size, name: name)
        regions.append(r)
        a = UInt64(base)
        while a < end {
            let addr = UInt32(a)
            let i1 = Int(addr >> 22)
            if l1[i1] == nil {
                let t = L2.allocate(capacity: 1024)
                t.initialize(repeating: nil, count: 1024)
                l1[i1] = t
            }
            l1[i1]![Int((addr >> 12) & 0x3FF)] = r.storage + Int(addr - base)
            a += 0x1000
        }
        return r
    }

    public func isMapped(_ addr: UInt32) -> Bool { pagePointer(addr) != nil }

    @inline(__always)
    func pagePointer(_ addr: UInt32) -> PagePtr? {
        guard let t = l1[Int(addr >> 22)] else { return nil }
        return t[Int((addr >> 12) & 0x3FF)]
    }

    /// Resolve a guest address, invoking the unmapped hook if needed.
    @inline(never)
    func resolveSlow(_ addr: UInt32, _ access: MemoryAccess, _ size: Int) throws -> PagePtr {
        if let p = pagePointer(addr) { return p }
        if let hook = unmappedHook, hook(self, access, addr, size), let p = pagePointer(addr) { return p }
        throw CPUError.unmapped(access: access, address: addr, size: size, pc: faultPC)
    }

    // MARK: guest accesses (may call the unmapped hook)

    @inline(__always)
    public func read8(_ a: UInt32) throws -> UInt8 {
        if let p = pagePointer(a) { return p[Int(a & 0xFFF)] }
        return try resolveSlow(a, .read, 1)[Int(a & 0xFFF)]
    }

    @inline(__always)
    public func read16(_ a: UInt32) throws -> UInt16 {
        if a & 0xFFF <= 0xFFE, let p = pagePointer(a) {
            return UInt16(littleEndian: UnsafeRawPointer(p + Int(a & 0xFFF)).loadUnaligned(as: UInt16.self))
        }
        return UInt16(try readSlow(a, 2, .read))
    }

    @inline(__always)
    public func read32(_ a: UInt32) throws -> UInt32 {
        if a & 0xFFF <= 0xFFC, let p = pagePointer(a) {
            return UInt32(littleEndian: UnsafeRawPointer(p + Int(a & 0xFFF)).loadUnaligned(as: UInt32.self))
        }
        return UInt32(try readSlow(a, 4, .read))
    }

    public func read64(_ a: UInt32) throws -> UInt64 {
        let lo = try read32(a)
        let hi = try read32(a &+ 4)
        return UInt64(hi) << 32 | UInt64(lo)
    }

    @inline(__always)
    func fetch16(_ a: UInt32) throws -> UInt16 {
        if a & 0xFFF <= 0xFFE, let p = pagePointer(a) {
            return UInt16(littleEndian: UnsafeRawPointer(p + Int(a & 0xFFF)).loadUnaligned(as: UInt16.self))
        }
        return UInt16(try readSlow(a, 2, .fetch))
    }

    @inline(never)
    func readSlow(_ a: UInt32, _ n: Int, _ access: MemoryAccess) throws -> UInt64 {
        var v: UInt64 = 0
        // Resolve the first page first so the hook sees the access address.
        _ = try resolveSlow(a, access, n)
        for i in 0..<n {
            let addr = a &+ UInt32(i)
            let p = try resolveSlow(addr, access, n)
            v |= UInt64(p[Int(addr & 0xFFF)]) << (8 * UInt64(i))
        }
        return v
    }

    @inline(__always)
    func noteWrite(_ a: UInt32) {
        let pg = a >> 12
        if codeBits[Int(pg >> 5)] & (1 << (pg & 31)) != 0 { codeWriteHandler?(a) }
    }

    @inline(__always)
    public func write8(_ a: UInt32, _ v: UInt8) throws {
        let p: PagePtr
        if let q = pagePointer(a) { p = q } else { p = try resolveSlow(a, .write, 1) }
        p[Int(a & 0xFFF)] = v
        noteWrite(a)
    }

    @inline(__always)
    public func write16(_ a: UInt32, _ v: UInt16) throws {
        if a & 0xFFF <= 0xFFE, let p = pagePointer(a) {
            UnsafeMutableRawPointer(p + Int(a & 0xFFF)).storeBytes(of: v.littleEndian, as: UInt16.self)
            noteWrite(a)
            return
        }
        try writeSlow(a, UInt64(v), 2)
    }

    @inline(__always)
    public func write32(_ a: UInt32, _ v: UInt32) throws {
        if a & 0xFFF <= 0xFFC, let p = pagePointer(a) {
            UnsafeMutableRawPointer(p + Int(a & 0xFFF)).storeBytes(of: v.littleEndian, as: UInt32.self)
            noteWrite(a)
            return
        }
        try writeSlow(a, UInt64(v), 4)
    }

    public func write64(_ a: UInt32, _ v: UInt64) throws {
        try write32(a, UInt32(truncatingIfNeeded: v))
        try write32(a &+ 4, UInt32(truncatingIfNeeded: v >> 32))
    }

    @inline(never)
    func writeSlow(_ a: UInt32, _ v: UInt64, _ n: Int) throws {
        // Resolve every page before writing anything so a fault leaves memory unchanged.
        var ptrs: [PagePtr] = []
        for i in 0..<n { ptrs.append(try resolveSlow(a &+ UInt32(i), .write, n)) }
        for i in 0..<n {
            let addr = a &+ UInt32(i)
            ptrs[i][Int(addr & 0xFFF)] = UInt8(truncatingIfNeeded: v >> (8 * UInt64(i)))
            noteWrite(addr)
        }
    }

    // MARK: host accesses (never call the hook; throw hostUnmapped)

    public func readBytes(_ a: UInt32, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            let addr = a &+ UInt32(truncatingIfNeeded: i)
            guard let p = pagePointer(addr) else { throw CPUError.hostUnmapped(address: addr) }
            out[i] = p[Int(addr & 0xFFF)]
        }
        return out
    }

    public func writeBytes<C: Collection>(_ a: UInt32, _ bytes: C) throws where C.Element == UInt8 {
        var addr = a
        for _ in 0..<bytes.count {
            guard pagePointer(addr) != nil else { throw CPUError.hostUnmapped(address: addr) }
            addr = addr &+ 1
        }
        addr = a
        for b in bytes {
            pagePointer(addr)![Int(addr & 0xFFF)] = b
            noteWrite(addr)
            addr = addr &+ 1
        }
    }

    public func readWord(_ a: UInt32) throws -> UInt32 {
        let b = try readBytes(a, count: 4)
        return UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }

    public func writeWord(_ a: UInt32, _ v: UInt32) throws {
        try writeBytes(a, [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)])
    }

    // MARK: code-page tracking for the decode cache

    func markCode(_ addr: UInt32) {
        let pg = addr >> 12
        codeBits[Int(pg >> 5)] |= 1 << (pg & 31)
    }

    func clearCode(_ addr: UInt32) {
        let pg = addr >> 12
        codeBits[Int(pg >> 5)] &= ~(1 << (pg & 31))
    }
}
