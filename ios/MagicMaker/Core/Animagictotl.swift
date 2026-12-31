import Foundation

// A decoder and player for MagicBand+ `animagictotl` light sequences, implementing
// docs/RENDER_SPEC (the Amazon ACE LedMgr format: an "animagic"+"totl" header, then fixed-size
// `fram` chunks, each a per-frame duration in milliseconds and 5 LEDs × RGB). The emulator plays
// the decoded bytes verbatim, at full brightness, stepping frame to frame with no interpolation.

/// One LED colour: linear 8-bit per channel, straight from the sequence (no gamma, no LUT).
struct RGB8: Equatable {
    let r: UInt8
    let g: UInt8
    let b: UInt8

    /// RENDER_SPEC §3: one global brightness scalar (0..100) dims every channel. The emulator
    /// runs at 100 (full brightness), so this is the identity there; kept faithful to the spec.
    func scaled(brightnessPct: Int) -> RGB8 {
        let p: Int = max(0, min(100, brightnessPct))
        if p == 100 { return self }
        func s(_ v: UInt8) -> UInt8 { UInt8((Int(v) * p + 50) / 100) }
        return RGB8(r: s(r), g: s(g), b: s(b))
    }
}

/// One frame: all 5 LEDs' colours, held for `durationMs` before the next frame replaces them.
struct AnimagictotlFrame: Equatable {
    /// How long this frame is shown, in milliseconds (RENDER_SPEC §2).
    let durationMs: Int
    /// Exactly 5 entries, hardware index 0..4 (RENDER_SPEC §4: no remap in the render engine).
    let leds: [RGB8]
}

/// Decoder for the base64 `animagictotl` container (RENDER_SPEC §1). Big-endian throughout.
enum Animagictotl {
    enum DecodeError: Error, Equatable {
        case badBase64
        case tooShort
        case badMagic
        /// Body is not a whole number of 23-byte `fram` chunks.
        case badLength
        /// Header frame_count disagrees with the number of chunks the buffer holds.
        case frameCountMismatch(header: Int, chunks: Int)
        /// A chunk's tag was not "fram".
        case badTag(frame: Int)
    }

    static let headMagic: [UInt8] = Array("animagic".utf8)   // bytes [0..8)
    static let tailMagic: [UInt8] = Array("totl".utf8)       // bytes [8..12)
    static let framTag: [UInt8] = Array("fram".utf8)
    /// 4 (tag) + 4 (duration) + 15 (5 LEDs × RGB).
    static let frameSize: Int = 23
    static let headerSize: Int = 16

    /// Decode a base64 string to frames in play order (RENDER_SPEC §1 parser), validating strictly.
    static func decode(base64: String) throws -> [AnimagictotlFrame] {
        // The firmware's own base64; tolerate surrounding whitespace/newlines from a capture.
        let trimmed: String = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data: Data = Data(base64Encoded: trimmed,
                                    options: [.ignoreUnknownCharacters]) else {
            throw DecodeError.badBase64
        }
        return try decode(data)
    }

    /// Decode already-base64-decoded bytes to frames in play order.
    static func decode(_ data: Data) throws -> [AnimagictotlFrame] {
        let bytes: [UInt8] = [UInt8](data)
        guard bytes.count >= headerSize else { throw DecodeError.tooShort }
        guard Array(bytes[0..<8]) == headMagic, Array(bytes[8..<12]) == tailMagic else {
            throw DecodeError.badMagic
        }
        let frameCount: Int = Int(beU32(bytes, headerSize - 4))
        let body: Int = bytes.count - headerSize
        guard body % frameSize == 0 else { throw DecodeError.badLength }
        let chunks: Int = body / frameSize
        guard chunks == frameCount else {
            throw DecodeError.frameCountMismatch(header: frameCount, chunks: chunks)
        }

        var frames: [AnimagictotlFrame] = []
        frames.reserveCapacity(frameCount)
        var off: Int = headerSize
        for index: Int in 0..<frameCount {
            guard Array(bytes[off..<off + 4]) == framTag else { throw DecodeError.badTag(frame: index) }
            let duration: Int = Int(beU32(bytes, off + 4))
            let payload: Int = off + 8                              // 15 bytes of LED data
            var leds: [RGB8] = []
            leds.reserveCapacity(5)
            for led: Int in 0..<5 {
                let p: Int = payload + led * 3
                leds.append(RGB8(r: bytes[p], g: bytes[p + 1], b: bytes[p + 2]))
            }
            frames.append(AnimagictotlFrame(durationMs: duration, leds: leds))
            off += frameSize
        }
        return frames
    }

    /// Maximum payload size accepted by CustomizeAsset on MagicBand+ firmware (0x2EE = 750 bytes).
    static let maxCustomAssetBytes: Int = 750
    /// Maximum number of 23-byte `fram` chunks that fit inside maxCustomAssetBytes: (750 - 16) / 23 = 31.
    static let maxCustomAssetFrames: Int = (maxCustomAssetBytes - headerSize) / frameSize

    /// Encode frames into the big-endian `animagictotl` container format (inverse of `decode`).
    static func encode(_ frames: [AnimagictotlFrame]) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(headerSize + frames.count * frameSize)
        out.append(contentsOf: headMagic)
        out.append(contentsOf: tailMagic)
        appendBeU32(&out, UInt32(frames.count))
        for frame in frames {
            out.append(contentsOf: framTag)
            let dur: UInt32 = UInt32(max(1, frame.durationMs))
            appendBeU32(&out, dur)
            for led: Int in 0..<5 {
                let c: RGB8 = led < frame.leds.count ? frame.leds[led] : RGB8(r: 0, g: 0, b: 0)
                out.append(c.r)
                out.append(c.g)
                out.append(c.b)
            }
        }
        return Data(out)
    }

    private static func beU32(_ b: [UInt8], _ i: Int) -> UInt32 {
        (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
    }

    private static func appendBeU32(_ out: inout [UInt8], _ v: UInt32) {
        out.append(UInt8((v >> 24) & 0xFF))
        out.append(UInt8((v >> 16) & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
        out.append(UInt8(v & 0xFF))
    }
}
