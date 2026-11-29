import Foundation

// Rewrites applied to a packet right before it is transmitted (Settings → TRANSMISSION SETTINGS).
//
// STRIP CC03: a `CC 03 …` record ahead of an effect raises the band's minimum signal strength for
// that effect (the band firmware: `CC03 000100` takes it from -90 dBm to -31 dBm, so the effect
// only plays a few centimetres away). Stripping the CC03 records lets the effect play at normal
// range. A packet with nothing but CC03 records (and empty markers) is sent unchanged.
enum PacketFilters {
    /// UserDefaults key of the STRIP CC03 toggle (shared by Settings, TxEngine and the Lab panel).
    static let stripCC03Key: String = "tx.stripCC03"

    static var stripCC03Enabled: Bool { UserDefaults.standard.bool(forKey: stripCC03Key) }

    /// `canonical` with every 0x0183 record of type CC and length 3 removed. Anything that is not a
    /// well-formed `8301` record chain is returned unchanged.
    static func stripCC03(_ canonical: String) -> String {
        let b: [UInt8] = HexUtils.hexToBytes(canonical)
        guard b.count >= 4, b[0] == 0x83, b[1] == 0x01 else { return canonical }
        var out: [UInt8] = [0x83, 0x01]
        var kept: Int = 0
        var removed: Int = 0
        var i: Int = 2
        while i < b.count {
            guard i + 1 < b.count else { out.append(contentsOf: b[i...]); break }
            let len: Int = Int(b[i + 1])
            let end: Int = i + 2 + len
            guard end <= b.count else { out.append(contentsOf: b[i...]); break }
            if b[i] == 0xCC && len == 3 {
                removed += 1
            } else {
                out.append(contentsOf: b[i..<end])
                if len > 0 { kept += 1 }   // a bare marker (E100) alone is not worth sending
            }
            i = end
        }
        if removed == 0 || kept == 0 { return canonical }
        return HexUtils.bytesToHex(out).uppercased()
    }

    /// Every enabled transmit rewrite, applied to a canonical packet.
    static func forTransmit(_ canonical: String) -> String {
        stripCC03Enabled ? stripCC03(canonical) : canonical
    }
}
