import Foundation

/// Galaxy's Edge droid beacons and droid personalities, ported from ruthsarian's Droid Toolbox
/// (Droid-Toolbox.ino, v0.83). These are the Disney (company id 0x0183) manufacturer-data payloads
/// a droid reacts to, plus the data for decoding a droid's own advertisement when the app hears it.
///
/// A beacon payload is always 8 bytes and starts with the Disney company id, little-endian on air
/// (0x83, 0x01), so a payload hex is a complete "83 01 ..." Disney packet, the same shape the app
/// already sends to the band. That is why a beacon can ride the app's existing relay transmit path.
///
/// Two beacon kinds (byte 2 is the type):
///   0x0A  location beacon:  83 01 0A 04 <location> <interval> <minRSSI> 01
///   0x03  droid beacon:     83 01 03 04 44 <paired> <affiliation> <personality>
enum DroidBeacons {

    // MARK: - Tables (from Droid-Toolbox.ino)

    struct Location: Identifiable, Hashable {
        let id: UInt8
        let name: String
    }

    struct Personality: Identifiable, Hashable {
        /// Personality chip id (unique per personality).
        let id: UInt8
        let name: String
        /// Default affiliation when this personality is emulated as a droid beacon.
        let affiliation: UInt8
    }

    struct Affiliation: Identifiable, Hashable {
        let id: UInt8
        let name: String
    }

    /// Location beacons. Location 0 is a no-op (a droid sees it but never reacts), so it is left out,
    /// exactly as the .ino leaves it out.
    static let locations: [Location] = [
        Location(id: 0x01, name: "Marketplace"),
        Location(id: 0x02, name: "Droid Depot"),
        Location(id: 0x03, name: "Resistance"),
        Location(id: 0x04, name: "Unknown"),
        Location(id: 0x05, name: "Alert"),
        Location(id: 0x06, name: "Dok Ondar's"),
        Location(id: 0x07, name: "First Order"),
    ]

    /// Droid personality chips. Every chip in the .ino, in chip-id order.
    static let personalities: [Personality] = [
        Personality(id: 0x01, name: "R-Series",  affiliation: 0x01),
        Personality(id: 0x02, name: "BB-Series", affiliation: 0x01),
        Personality(id: 0x03, name: "Blue",      affiliation: 0x05),
        Personality(id: 0x04, name: "Gray",      affiliation: 0x01),
        Personality(id: 0x05, name: "Red",       affiliation: 0x09),
        Personality(id: 0x06, name: "Orange",    affiliation: 0x05),
        Personality(id: 0x07, name: "Purple",    affiliation: 0x01),
        Personality(id: 0x08, name: "Black",     affiliation: 0x09),
        Personality(id: 0x09, name: "CB-23",     affiliation: 0x01),
        Personality(id: 0x0A, name: "Yellow",    affiliation: 0x05),
        Personality(id: 0x0B, name: "C1-Series", affiliation: 0x05),
        Personality(id: 0x0C, name: "D-O",       affiliation: 0x05),
        Personality(id: 0x0D, name: "Blue 2",    affiliation: 0x01),
        Personality(id: 0x0E, name: "BD Unit",   affiliation: 0x05),
        Personality(id: 0x0F, name: "A-LT Unit", affiliation: 0x01),
        Personality(id: 0x10, name: "Drum Kit",  affiliation: 0x01),
    ]

    /// The three base affiliations droids recognise.
    static let affiliations: [Affiliation] = [
        Affiliation(id: 0x01, name: "Scoundrel"),
        Affiliation(id: 0x05, name: "Resistance"),
        Affiliation(id: 0x09, name: "First Order"),
    ]

    /// Default reaction interval (minutes) and minimum RSSI magnitude (dBm, positive) for a location
    /// beacon, as the .ino sets them.
    static let defaultReactionMinutes: Int = 2
    static let defaultRssiMagnitude: Int = 38

    // MARK: - Lookups

    static func location(id: UInt8) -> Location? {
        return locations.first(where: { $0.id == id })
    }

    static func personality(id: UInt8) -> Personality? {
        return personalities.first(where: { $0.id == id })
    }

    static func affiliation(id: UInt8) -> Affiliation? {
        return affiliations.first(where: { $0.id == id })
    }

    // MARK: - Payload builders (each returns a full "83 01 ..." hex string)

    /// A location beacon. `reactionMinutes` is the gap a droid waits between reactions (the .ino
    /// stores it as minutes and writes `(minutes % 20) * 12`); `rssiMagnitude` is the minimum signal
    /// strength as a positive dBm value (the .ino writes `0x80 + magnitude`).
    static func locationHex(id: UInt8,
                            reactionMinutes: Int = defaultReactionMinutes,
                            rssiMagnitude: Int = defaultRssiMagnitude) -> String {
        let interval = UInt8((max(0, reactionMinutes) % 20) * 12)
        let rssiByte = UInt8(0x80 + min(max(rssiMagnitude, 0), 0x7F))
        let bytes: [UInt8] = [0x83, 0x01, 0x0A, 0x04, id, interval, rssiByte, 0x01]
        return hex(bytes)
    }

    /// A droid beacon that emulates a droid with the given personality chip and affiliation.
    /// `paired` sets the "paired with a remote" bit (0x80 in byte 5), as the .ino does.
    static func droidHex(personalityId: UInt8, affiliation: UInt8, paired: Bool) -> String {
        let pairedByte = UInt8(0x01 + (paired ? 0x80 : 0x00))
        let afflByte = UInt8((0x80 + Int(affiliation) * 2) & 0xFF)
        let bytes: [UInt8] = [0x83, 0x01, 0x03, 0x04, 0x44, pairedByte, afflByte, personalityId]
        return hex(bytes)
    }

    // MARK: - Decoding a heard droid

    /// What a heard droid's advertisement says about it.
    struct DecodedDroid {
        let personalityId: UInt8
        let personalityName: String
        let affiliationId: UInt8
        let affiliationName: String
        let paired: Bool
    }

    /// Decode an 8-byte droid-beacon manufacturer-data payload (company id first). Returns nil for
    /// anything that is not a Disney droid beacon.
    static func decodeDroid(manufacturerData d: [UInt8]) -> DecodedDroid? {
        guard d.count == 8, d[0] == 0x83, d[1] == 0x01, d[2] == 0x03, d[3] == 0x04 else {
            return nil
        }
        let paired = (d[5] & 0x80) != 0
        // Reverse of the emulator's 0x80 + affiliation * 2; a raw value under 0x80 is used as-is.
        let afflRaw = Int(d[6])
        let afflId = UInt8(afflRaw >= 0x80 ? (afflRaw - 0x80) / 2 : afflRaw)
        let personalityId = d[7]
        let personalityName = personality(id: personalityId)?.name
            ?? String(format: "Chip 0x%02X", personalityId)
        let affiliationName = affiliation(id: afflId)?.name
            ?? String(format: "Affiliation 0x%02X", afflId)
        return DecodedDroid(
            personalityId: personalityId,
            personalityName: personalityName,
            affiliationId: afflId,
            affiliationName: affiliationName,
            paired: paired
        )
    }

    // MARK: - Hex

    static func hex(_ bytes: [UInt8]) -> String {
        return bytes.map { String(format: "%02X", $0) }.joined()
    }
}
