import Foundation

// Rewrites applied to a packet right before it is transmitted (Settings → TRANSMISSION SETTINGS).
//
// Both deal with a `CC` record's signal-strength gate: on the band, the 4th value byte of a CC
// record sets the minimum signal strength for the effects that follow it. A `CC 03 …` record has
// only 3 value bytes, so the band reads whatever byte comes next as that threshold (E1 -> ~-31 dBm,
// E9 -> ~-23 dBm), and the effect then only plays within a few centimetres.
//
// WAKE ALL BANDS (default on): every `CC 03` record is widened to `CC 04` with a 4th byte 0x80.
// 0x80 is outside the band's accepted range, which it clamps to -90 dBm, its most permissive — so
// every band in Bluetooth range reacts, not only one held against the transmitter. (Checked on the
// band firmware.) This is what makes our wake, and any re-broadcast park effect, reach all bands.
//
// STRIP CC03 (off by default): instead of widening, drop the CC03 records entirely; the effect then
// plays at the band's default -90 dBm range. A packet with nothing but CC03 records (and empty
// markers) is sent unchanged.
enum PacketFilters {
    /// UserDefaults key of the STRIP CC03 toggle (shared by Settings, TxEngine and the Lab panel).
    static let stripCC03Key: String = "tx.stripCC03"
    /// UserDefaults key of the WAKE ALL BANDS toggle. Absent = on (the requested default).
    static let wakeAllKey: String = "tx.wakeAllBands"

    static var stripCC03Enabled: Bool { UserDefaults.standard.bool(forKey: stripCC03Key) }
    static var wakeAllEnabled: Bool {
        UserDefaults.standard.object(forKey: wakeAllKey) == nil ? true : UserDefaults.standard.bool(forKey: wakeAllKey)
    }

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

    /// Every `CC 03` record widened to `CC 04` with a 4th byte 0x80, so the effects it gates play on
    /// every band in range (-90 dBm). Returned unchanged if the widened packet would no longer fit a
    /// legacy advertisement, or if it is not a well-formed `8301` record chain.
    static func widenCC03(_ canonical: String) -> String {
        let b: [UInt8] = HexUtils.hexToBytes(canonical)
        guard b.count >= 4, b[0] == 0x83, b[1] == 0x01 else { return canonical }
        var out: [UInt8] = [0x83, 0x01]
        var changed: Bool = false
        var i: Int = 2
        while i < b.count {
            guard i + 1 < b.count else { out.append(contentsOf: b[i...]); break }
            let len: Int = Int(b[i + 1])
            let end: Int = i + 2 + len
            guard end <= b.count else { out.append(contentsOf: b[i...]); break }
            if b[i] == 0xCC && len == 3 {
                out.append(contentsOf: [0xCC, 0x04])
                out.append(contentsOf: b[(i + 2)..<end])
                out.append(0x80)
                changed = true
            } else {
                out.append(contentsOf: b[i..<end])
            }
            i = end
        }
        guard changed else { return canonical }
        let wide: String = HexUtils.bytesToHex(out).uppercased()
        return HexUtils.legacyAdvertiseRejectReason(wide) == nil ? wide : canonical
    }

    static let refireKey: String = "tx_refire_every_send"
    /// RE-FIRE EVERY SEND (default on): rotate the repeat guard so a packet sent again within 5 s
    /// still plays.
    static var refireEnabled: Bool {
        UserDefaults.standard.object(forKey: refireKey) == nil ? true : UserDefaults.standard.bool(forKey: refireKey)
    }
    private static var sendCount: Int = 0

    /// `canonical` with the repeat guard in front of its effect (a zero-length E0…E3 record)
    /// changed to marker `turn & 3`. Bands ignore a packet whose marker they took in the last 5 s,
    /// so a different marker on each send makes every send play. Packets without a guard or without
    /// an effect are returned unchanged.
    static func rotatingGuard(_ canonical: String, turn: Int) -> String {
        var b: [UInt8] = HexUtils.hexToBytes(canonical)
        guard b.count >= 4, b[0] == 0x83, b[1] == 0x01 else { return canonical }
        var i: Int = 2
        var marker: Int? = nil
        while i + 1 < b.count {
            let n: Int = Int(b[i + 1] & 0x1F)
            if b[i] == 0xE9 {
                guard let at = marker else { return canonical }
                b[at] = UInt8(0xE0 + (turn & 3))
                return HexUtils.bytesToHex(b).uppercased()
            }
            if b[i] >= 0xE0 && b[i] <= 0xE3 && n == 0 && marker == nil { marker = i }
            i += 2 + n
        }
        return canonical
    }

    /// Every enabled transmit rewrite, applied to a canonical packet: strip CC03 (if on), then widen
    /// any remaining CC03 so the band reacts at any range (if WAKE ALL BANDS is on).
    static func forTransmit(_ canonical: String) -> String {
        var hex: String = stripCC03Enabled ? stripCC03(canonical) : canonical
        if wakeAllEnabled { hex = widenCC03(hex) }
        return hex
    }

    /// `forTransmit`, plus the repeat-guard rotation (if on). Call it once per send, not to preview:
    /// every call takes the next marker.
    static func forSending(_ canonical: String) -> String {
        var hex: String = forTransmit(canonical)
        if refireEnabled {
            sendCount &+= 1
            hex = rotatingGuard(hex, turn: sendCount)
        }
        return hex
    }
}
