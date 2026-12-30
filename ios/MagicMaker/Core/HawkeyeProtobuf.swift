import Foundation

/// Minimal protobuf wire writer for the MagicBand+ AMA / Alexa Gadgets control channel.
///
/// The band ("Hawkeye") is an Amazon Alexa Mobile Accessory (AMA) gadget. The phone drives it with
/// protobuf `ControlEnvelope` messages over a BLE GATT connection (service 0xFE03). This is a tiny,
/// dependency-free encoder for exactly the wire types those messages use: varint, length-delimited
/// (sub-messages, bytes, strings) and fixed32. It is pure Foundation so it unit-tests on any host.
///
/// Field numbers come from the published AMA/AGT protobuf definitions (HawkeyeBand.Command). This
/// file encodes the generic wire format only; message assembly lives in HawkeyeBand.
enum HawkeyeProtobuf {
    enum WireType: UInt64 {
        case varint = 0
        case fixed64 = 1
        case lengthDelimited = 2
        case fixed32 = 5
    }

    /// A base-128 varint (little-endian groups, high bit = continuation).
    static func varint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    /// The tag byte(s): (fieldNumber << 3) | wireType, as a varint.
    static func tag(field: Int, wire: WireType) -> [UInt8] {
        return varint((UInt64(field) << 3) | wire.rawValue)
    }

    /// A buffer that fields are appended to in field order.
    struct Writer {
        private(set) var bytes: [UInt8] = []

        mutating func varintField(_ field: Int, _ value: UInt64) {
            bytes += HawkeyeProtobuf.tag(field: field, wire: .varint)
            bytes += HawkeyeProtobuf.varint(value)
        }

        mutating func boolField(_ field: Int, _ value: Bool) {
            varintField(field, value ? 1 : 0)
        }

        /// A length-delimited field: bytes, a string (UTF-8), or an embedded message.
        mutating func bytesField(_ field: Int, _ value: [UInt8]) {
            bytes += HawkeyeProtobuf.tag(field: field, wire: .lengthDelimited)
            bytes += HawkeyeProtobuf.varint(UInt64(value.count))
            bytes += value
        }

        mutating func stringField(_ field: Int, _ value: String) {
            bytesField(field, Array(value.utf8))
        }

        /// An embedded sub-message written by `build` into its own Writer.
        mutating func messageField(_ field: Int, _ build: (inout Writer) -> Void) {
            var sub = Writer()
            build(&sub)
            bytesField(field, sub.bytes)
        }
    }

    /// Convenience: build a message and return its bytes.
    static func message(_ build: (inout Writer) -> Void) -> [UInt8] {
        var w = Writer()
        build(&w)
        return w.bytes
    }

    static func hex(_ bytes: [UInt8]) -> String {
        return bytes.map { String(format: "%02X", $0) }.joined()
    }
}
