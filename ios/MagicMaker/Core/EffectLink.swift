import Foundation

/// An effect as a line of text another phone can take in (a QR code, a message):
/// `magicmaker://effect?hex=<HEX>&name=<percent-encoded label>`.
enum EffectLink {
    static let scheme: String = "magicmaker"
    static let prefix: String = "magicmaker://effect"
    /// The longest label a link carries or gives back (characters).
    static let maxLabel: Int = 60

    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    /// RFC 3986 unreserved characters stay; every other UTF-8 byte becomes %XX.
    static func percentEncode(_ text: String) -> String {
        var out: [UInt8] = []
        for byte in text.utf8 {
            let alpha: Bool = (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            let digit: Bool = byte >= 0x30 && byte <= 0x39
            if alpha || digit || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E {
                out.append(byte)
            } else {
                out.append(0x25)
                out.append(hexDigits[Int(byte >> 4)])
                out.append(hexDigits[Int(byte & 0x0F)])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        if byte >= 0x30 && byte <= 0x39 { return byte - 0x30 }
        if byte >= 0x41 && byte <= 0x46 { return byte - 0x41 + 10 }
        if byte >= 0x61 && byte <= 0x66 { return byte - 0x61 + 10 }
        return nil
    }

    /// %XX back to bytes and "+" to a space; a stray "%" stays as it is. Bytes that are not
    /// UTF-8 come back as the replacement character.
    static func percentDecode(_ text: String) -> String {
        let bytes: [UInt8] = Array(text.utf8)
        var out: [UInt8] = []
        var i: Int = 0
        while i < bytes.count {
            let byte: UInt8 = bytes[i]
            if byte == 0x25, i + 2 < bytes.count,
               let high = nibble(bytes[i + 1]), let low = nibble(bytes[i + 2]) {
                out.append((high << 4) | low)
                i += 3
            } else if byte == 0x2B {
                out.append(0x20)
                i += 1
            } else {
                out.append(byte)
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// A label as a link carries it: one line, trimmed, at most `maxLabel` characters.
    static func cleanLabel(_ label: String) -> String {
        var line: String = ""
        for ch in label {
            if ch.isNewline || ch == "\t" {
                line.append(" ")
            } else {
                line.append(ch)
            }
        }
        let trimmed: String = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(maxLabel))
    }

    /// The link for an effect. The hex goes in canonical form (83 01 first, upper case).
    static func encode(label: String, hex: String) -> String {
        let canonical: String = HexUtils.canonicalHex(hex)
        let name: String = cleanLabel(label)
        if name.isEmpty { return prefix + "?hex=" + canonical }
        return prefix + "?hex=" + canonical + "&name=" + percentEncode(name)
    }

    /// Only hex digits and the separators people put between bytes.
    private static func plainHex(_ text: String) -> String? {
        var digits: String = ""
        for ch in text {
            if ch.isHexDigit && ch.isASCII {
                digits.append(ch)
            } else if ch == " " || ch == ":" || ch == "-" || ch == "," || ch.isNewline || ch == "\t" {
                continue
            } else {
                return nil
            }
        }
        if digits.count < 4 || digits.count % 2 != 0 { return nil }
        return digits.uppercased()
    }

    /// The effect in a pasted or scanned text: a `magicmaker://effect?...` link anywhere in it,
    /// or bare hex (spaces, colons and dashes between bytes allowed). The hex comes back
    /// canonical; the label is "" when the text names none. nil when the text holds neither.
    /// Whether the band plays the packet is the caller's check (BandCheck).
    static func decode(_ text: String) -> (label: String, hex: String)? {
        let trimmed: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let start = trimmed.range(of: prefix, options: .caseInsensitive) {
            var rest: Substring = trimmed[start.upperBound...]
            // The link ends at the first white space.
            if let end = rest.firstIndex(where: { (ch: Character) -> Bool in ch.isWhitespace }) {
                rest = rest[..<end]
            }
            if rest.hasPrefix("/") { rest = rest.dropFirst() }
            guard rest.hasPrefix("?") else { return nil }
            rest = rest.dropFirst()
            if let hash = rest.firstIndex(of: "#") { rest = rest[..<hash] }
            var hexValue: String? = nil
            var nameValue: String = ""
            for pair in rest.split(separator: "&", omittingEmptySubsequences: true) {
                guard let eq = pair.firstIndex(of: "=") else { continue }
                let key: String = pair[..<eq].lowercased()
                let value: String = String(pair[pair.index(after: eq)...])
                if key == "hex" && hexValue == nil {
                    hexValue = percentDecode(value)
                } else if key == "name" && nameValue.isEmpty {
                    nameValue = percentDecode(value)
                }
            }
            guard let raw = hexValue, let digits = plainHex(raw) else { return nil }
            return (label: cleanLabel(nameValue), hex: HexUtils.canonicalHex(digits))
        }
        guard let digits = plainHex(trimmed) else { return nil }
        return (label: "", hex: HexUtils.canonicalHex(digits))
    }
}
