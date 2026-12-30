import Foundation

/// MagicBand+ ("Hawkeye") AMA control channel: GATT addressing, command field numbers, and the
/// `ControlEnvelope` builders for the commands MagicMaker sends.
///
/// Facts recovered from the My Disney Experience app's `com.disney.wdpro.hawkeye` module. The band
/// is an Amazon Alexa Mobile Accessory (AMA) gadget; everything here is the open AMA/AGT protocol
/// plus Disney's custom directives. No firmware is ever written to the band from this code.
enum HawkeyeBand {
    // MARK: GATT addressing (AMA / Alexa Gadgets, service 0xFE03)
    static let serviceUUID = "0000FE03-0000-1000-8000-00805F9B34FB"
    static let txCharacteristicUUID = "F04EB177-3005-43A7-AC61-A390DDF83076"   // phone → band, write
    static let rxCharacteristicUUID = "2BEEA05B-1879-4BB4-8A2F-72641F82420B"   // band → phone, notify
    static let cccdUUID = "00002902-0000-1000-8000-00805F9B34FB"               // enable notifications

    /// `ControlEnvelope` top-level fields (Accessories.ControlEnvelope).
    static let envelopeCommandField = 1     // the Command enum (DIRECTIVE vs RESPONSE); set on sends
    static let envelopeResponseField = 9    // Response, present on replies from the band

    /// The directive/command payload oneof inside `ControlEnvelope` — field number per command.
    /// Values are the published AMA/AGT field numbers; the ones past 1000 are Disney custom
    /// directives (namespace "Custom") carried via state. Reads are the safe starting set.
    enum Command: Int {
        // Reads (safe — no state change on the band)
        case getDeviceInformation = 20
        case getDeviceConfiguration = 21
        case getDeviceFeatures = 28
        case getFirmwareInformation = 90          // read-only; we never send ApplyFirmware
        case getState = 100
        case keepAlive = 55
        // Writes (added in later stages: personalized colour, animations, party id, brightness…)
        case setState = 101

        var field: Int { rawValue }
        var isRead: Bool {
            switch self {
            case .getDeviceInformation, .getDeviceConfiguration, .getDeviceFeatures,
                 .getFirmwareInformation, .getState, .keepAlive:
                return true
            case .setState:
                return false
            }
        }
    }

    /// Command enum value for an outbound directive envelope (field 1). The app marks a sent
    /// envelope as a DIRECTIVE. Confirmed value to be validated on-device; 1 = DIRECTIVE.
    static let commandDirective: UInt64 = 1

    /// A `ControlEnvelope` carrying a parameterless read command (e.g. GetDeviceInformation):
    /// `command = DIRECTIVE`, plus an empty sub-message at the command's field number.
    /// This is the generic shape the reads use; command-specific payloads are added per stage.
    static func readEnvelope(_ command: Command) -> [UInt8] {
        return HawkeyeProtobuf.message { w in
            w.varintField(envelopeCommandField, commandDirective)
            w.messageField(command.field) { _ in }   // empty payload message
        }
    }

    /// The RX-side error field, so a reply can be checked before trusting its payload.
    static let responseErrorCodeField = 1
    static let responseDeviceInformationField = 3
    static let responseFirmwareInformationField = 5
}
