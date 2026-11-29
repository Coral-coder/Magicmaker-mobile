import Foundation

// Loads the MagicBand+ application image from a Silicon Labs Gecko Bootloader file (.gbl):
// walks the GBL tag list, finds the LZMA program-data tag (0xFD0707FD: flash address, then an
// LZMA "alone" stream) and decompresses it. Pure Swift + Foundation; the LZMA decoder below is a
// straightforward implementation of the published LZMA algorithm (range coder + literal/match
// models), enough for the "alone" format with an explicit or unknown size.

struct BandFirmwareImage {
    /// The decompressed application image.
    let bytes: [UInt8]
    /// Flash address the image is linked at (0x6000 on the MagicBand+).
    let loadAddress: UInt32

    enum LoadError: Error { case notGBL, noProgramData, badLZMA(String) }

    static func load(gbl data: [UInt8]) throws -> BandFirmwareImage {
        var i = 0
        func u32(_ o: Int) -> UInt32 {
            UInt32(data[o]) | UInt32(data[o + 1]) << 8 | UInt32(data[o + 2]) << 16 | UInt32(data[o + 3]) << 24
        }
        guard data.count >= 8, u32(0) == 0x03A6_17EB else { throw LoadError.notGBL }
        while i + 8 <= data.count {
            let tag = u32(i)
            let len = Int(u32(i + 4))
            let body = i + 8
            guard body + len <= data.count else { break }
            if tag == 0xFD07_07FD, len > 4 {
                let addr = u32(body)
                let out = try LZMADecoder.decodeAlone(Array(data[(body + 4)..<(body + len)]))
                return BandFirmwareImage(bytes: out, loadAddress: addr)
            }
            if tag == 0xFC04_04FC { break }   // end tag
            i = body + len
        }
        throw LoadError.noProgramData
    }

    /// The image bundled with the app (Resources/61.gbl), or nil if absent.
    static func bundled() -> BandFirmwareImage? {
        guard let url = Bundle.main.url(forResource: "61", withExtension: "gbl"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? load(gbl: [UInt8](data))
    }
}

// MARK: - LZMA ("alone" format: props, dict size, 64-bit size, range-coded stream)

enum LZMADecoder {
    static func decodeAlone(_ src: [UInt8]) throws -> [UInt8] {
        guard src.count >= 13 else { throw BandFirmwareImage.LoadError.badLZMA("short header") }
        var props = Int(src[0])
        guard props < 225 else { throw BandFirmwareImage.LoadError.badLZMA("props") }
        let lc = props % 9; props /= 9
        let lp = props % 5
        let pb = props / 5
        var size: UInt64 = 0
        for k in 0..<8 { size |= UInt64(src[5 + k]) << (8 * UInt64(k)) }
        let limit: Int = size == UInt64.max ? Int.max : Int(size)
        var d = RangeDecoder(src: src, pos: 13, probCount: Layout.literal + (0x300 << (lc + lp)))
        try d.start()
        var out: [UInt8] = []
        if limit != Int.max { out.reserveCapacity(limit) }

        var state = 0
        var rep0 = 0, rep1 = 0, rep2 = 0, rep3 = 0
        let pbMask = (1 << pb) - 1, lpMask = (1 << lp) - 1
        while out.count < limit {
            let posState = out.count & pbMask
            if try d.bit(Layout.isMatch + (state << 4) + posState) == 0 {
                let prev = out.last.map { Int($0) } ?? 0
                let base = Layout.literal + 0x300 * (((out.count & lpMask) << lc) + (prev >> (8 - lc)))
                var sym = 1
                if state >= 7 {
                    var matchByte = Int(out[out.count - rep0 - 1])
                    while sym < 0x100 {
                        let mb = (matchByte >> 7) & 1
                        matchByte <<= 1
                        let b = try d.bit(base + ((1 + mb) << 8) + sym)
                        sym = (sym << 1) | b
                        if mb != b { break }
                    }
                }
                while sym < 0x100 { sym = (sym << 1) | (try d.bit(base + sym)) }
                out.append(UInt8(sym & 0xFF))
                state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
                continue
            }
            var len: Int
            if try d.bit(Layout.isRep + state) != 0 {
                guard !out.isEmpty else { throw BandFirmwareImage.LoadError.badLZMA("rep at start") }
                if try d.bit(Layout.isRepG0 + state) == 0 {
                    if try d.bit(Layout.isRep0Long + (state << 4) + posState) == 0 {
                        state = state < 7 ? 9 : 11
                        out.append(out[out.count - rep0 - 1])
                        continue
                    }
                } else {
                    let dist: Int
                    if try d.bit(Layout.isRepG1 + state) == 0 {
                        dist = rep1
                    } else {
                        if try d.bit(Layout.isRepG2 + state) == 0 { dist = rep2 } else { dist = rep3; rep3 = rep2 }
                        rep2 = rep1
                    }
                    rep1 = rep0; rep0 = dist
                }
                len = try d.length(Layout.repLen, posState)
                state = state < 7 ? 8 : 11
            } else {
                rep3 = rep2; rep2 = rep1; rep1 = rep0
                len = try d.length(Layout.len, posState)
                state = state < 7 ? 7 : 10
                let slot = try d.tree(Layout.posSlot + (min(len, 3) << 6), bits: 6)
                if slot < 4 {
                    rep0 = slot
                } else {
                    let nDirect = (slot >> 1) - 1
                    var dist = (2 | (slot & 1)) << nDirect
                    if slot < 14 {
                        dist += try d.reverseTree(Layout.posDecoders + dist - slot - 1, bits: nDirect)
                    } else {
                        dist += Int(try d.direct(nDirect - 4)) << 4
                        dist += try d.reverseTree(Layout.align, bits: 4)
                    }
                    if dist == 0xFFFF_FFFF { break }   // end marker
                    rep0 = dist
                }
            }
            len += 2
            guard rep0 < out.count else { throw BandFirmwareImage.LoadError.badLZMA("distance") }
            for _ in 0..<len where out.count < limit { out.append(out[out.count - rep0 - 1]) }
        }
        return out
    }

    /// Offsets of each probability model in one flat table.
    private enum Layout {
        static let isMatch = 0
        static let isRep = isMatch + (12 << 4)
        static let isRepG0 = isRep + 12
        static let isRepG1 = isRepG0 + 12
        static let isRepG2 = isRepG1 + 12
        static let isRep0Long = isRepG2 + 12
        static let posSlot = isRep0Long + (12 << 4)
        static let posDecoders = posSlot + (4 << 6)
        static let align = posDecoders + 115
        static let len = align + 16                 // choice(2) low(16*8) mid(16*8) high(256)
        static let repLen = len + 2 + 128 + 128 + 256
        static let literal = repLen + 2 + 128 + 128 + 256
    }

    private struct RangeDecoder {
        let src: [UInt8]
        var pos: Int
        var range: UInt32 = 0xFFFF_FFFF
        var code: UInt32 = 0
        var probs: [UInt16]

        init(src: [UInt8], pos: Int, probCount: Int) {
            self.src = src; self.pos = pos
            probs = [UInt16](repeating: 1024, count: probCount)
        }

        mutating func next() throws -> UInt8 {
            guard pos < src.count else { throw BandFirmwareImage.LoadError.badLZMA("truncated") }
            defer { pos += 1 }
            return src[pos]
        }

        mutating func start() throws {
            guard try next() == 0 else { throw BandFirmwareImage.LoadError.badLZMA("range init") }
            for _ in 0..<4 { code = code << 8 | UInt32(try next()) }
        }

        mutating func normalize() throws {
            if range < (1 << 24) { range <<= 8; code = code << 8 | UInt32(try next()) }
        }

        mutating func bit(_ i: Int) throws -> Int {
            let p = UInt32(probs[i])
            let bound = (range >> 11) &* p
            let b: Int
            if code < bound {
                range = bound
                probs[i] = UInt16(p + ((2048 - p) >> 5))
                b = 0
            } else {
                range &-= bound; code &-= bound
                probs[i] = UInt16(p - (p >> 5))
                b = 1
            }
            try normalize()
            return b
        }

        mutating func direct(_ n: Int) throws -> UInt32 {
            var res: UInt32 = 0
            for _ in 0..<n {
                range >>= 1
                var t: UInt32 = 0
                if code >= range { code &-= range; t = 1 }
                res = res << 1 | t
                try normalize()
            }
            return res
        }

        mutating func tree(_ base: Int, bits: Int) throws -> Int {
            var m = 1
            for _ in 0..<bits { m = (m << 1) | (try bit(base + m)) }
            return m - (1 << bits)
        }

        mutating func reverseTree(_ base: Int, bits: Int) throws -> Int {
            var m = 1, sym = 0
            for k in 0..<bits {
                let b = try bit(base + m)
                m = (m << 1) | b
                sym |= b << k
            }
            return sym
        }

        /// Match length 0...271 (before the +2): choice bits, then low/mid trees by posState, or high.
        mutating func length(_ base: Int, _ posState: Int) throws -> Int {
            if try bit(base) == 0 { return try tree(base + 2 + (posState << 3), bits: 3) }
            if try bit(base + 1) == 0 { return 8 + (try tree(base + 2 + 128 + (posState << 3), bits: 3)) }
            return 16 + (try tree(base + 2 + 256, bits: 8))
        }
    }
}
