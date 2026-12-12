import Foundation

/// WAND LAB: guided experiments on wand-only codes. A wand code is one `CF` record
/// (`8301 CF 0B 00 <8.5 fixed bytes> <3-digit code>`); bands skip that record, so these packets
/// reach wands only. Each experiment is a list of steps to send one at a time while watching the
/// wand; what was seen is logged per wand and can be copied out as text.
enum WandLab {
    /// The 17 hex digits between the leading `00` and the 3-digit code in every New Wand capture.
    static let body: String = "C020224EAC7807866"
    static let legacySerial: String = "C42922EFD819F22A62"
    /// A short band effect the band engine plays (used by the combined-packet experiment).
    static let bandEffect: String = "E100E90500090E00B0"

    struct Step: Equatable {
        let label: String
        /// What to look for.
        let expect: String
        /// One packet, or several sent back to back.
        let hexes: [String]
    }

    struct Experiment: Equatable {
        let id: String
        let title: String
        let question: String
        let steps: [Step]
        /// What bands do with these packets, when it is not simply "ignore" or "play".
        var bandNote: String? = nil
    }

    static let wands: [String] = ["STARLIGHT", "NEW WAND"]
    static let results: [String] = ["NOTHING", "AS EXPECTED", "OTHER COLOUR", "BLINKS", "FADES", "DIMMER", "BRIGHTER"]

    // MARK: Codes

    /// A New Wand packet for a 12-bit code (`digit` 0–F, then a byte).
    static func hex(code: Int) -> String {
        return "8301CF0B00" + body + String(format: "%03X", code & 0xFFF)
    }

    /// The 12-bit code from its parts: first digit, the 3 bits above the colour, the 5-bit colour.
    static func code(digit: Int, upper: Int, colour: Int) -> Int {
        return ((digit & 0xF) << 8) | ((upper & 0x7) << 5) | (colour & 0x1F)
    }

    /// "F15 · DIGIT F · UPPER 0 · RED".
    static func describe(code: Int) -> String {
        let digit: Int = (code >> 8) & 0xF
        let upper: Int = (code >> 5) & 0x7
        let colour: Int = code & 0x1F
        return String(format: "%03X", code & 0xFFF) + " · DIGIT " + String(format: "%X", digit) + " · UPPER "
            + String(upper) + " · " + StarlightColors.nameFor(colour).uppercased()
    }

    /// The 12-bit code of a typed 1–3 digit hex string, or nil.
    static func parseCode(_ text: String) -> Int? {
        let digits: String = text.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }
        if digits.isEmpty || digits.count > 3 { return nil }
        return Int(digits, radix: 16)
    }

    /// True when the band engine plays nothing for this packet (a wand-only packet).
    static func bandIgnores(_ hex: String) -> Bool {
        return BandFrameGenerator.timeline(fromHex: hex) == nil
    }

    private static func withBody(_ body17: String, lead: String = "00", code: Int = 0xF15) -> String {
        return "8301CF0B" + lead + body17 + String(format: "%03X", code)
    }

    /// `body` with the byte at `index` (0–7) inverted.
    static func flippedBody(_ index: Int) -> String {
        var chars: [Character] = Array(body)
        let at: Int = index * 2
        if at + 1 >= chars.count { return body }
        let value: Int = Int(String(chars[at...at + 1]), radix: 16) ?? 0
        let flipped: [Character] = Array(String(format: "%02X", value ^ 0xFF))
        chars[at] = flipped[0]
        chars[at + 1] = flipped[1]
        return String(chars)
    }

    // MARK: Experiments

    static let experiments: [Experiment] = [match, gated, colours, upperBits, firstDigit, serial_, oldForm, shortForms, combined, speed]

    static let colours: Experiment = {
        var steps: [Step] = []
        for colour in 0..<32 {
            let value: Int = code(digit: 0xF, upper: 0, colour: colour)
            steps.append(Step(label: String(format: "F%02X", colour),
                              expect: StarlightColors.nameFor(colour).uppercased(), hexes: [hex(code: value)]))
        }
        return Experiment(id: "colours", title: "The 32 colours", question: "Is each colour what the list says?", steps: steps)
    }()

    static let upperBits: Experiment = {
        var steps: [Step] = []
        for digit in [0xE, 0xF] {
            for upper in 0..<8 {
                let value: Int = code(digit: digit, upper: upper, colour: 0x15)
                steps.append(Step(label: String(format: "%03X", value),
                                  expect: "RED. DIGIT " + String(format: "%X", digit) + ", UPPER " + String(upper)
                                      + ": ANY DIFFERENCE?", hexes: [hex(code: value)]))
            }
        }
        return Experiment(id: "upper", title: "The bits above the colour",
                          question: "Same red each time: what do the unexplained bits change?", steps: steps)
    }()

    static let firstDigit: Experiment = {
        var steps: [Step] = []
        for digit in 0..<16 {
            let value: Int = code(digit: digit, upper: 0, colour: 0x15)
            steps.append(Step(label: String(format: "%03X", value),
                              expect: "RED WITH FIRST DIGIT " + String(format: "%X", digit) + "?", hexes: [hex(code: value)]))
        }
        return Experiment(id: "digit", title: "The first digit, 0 to F",
                          question: "Only E and F were ever captured. Do the others do anything?", steps: steps)
    }()

    static let serial_: Experiment = {
        var steps: [Step] = [
            Step(label: "CONTROL", expect: "RED (THE NORMAL CODE)", hexes: [hex(code: 0xF15)]),
            Step(label: "ALL ZERO", expect: "RED IF THE FIXED BYTES DO NOT MATTER",
                 hexes: [withBody("00000000000000000")]),
            Step(label: "ALL F", expect: "RED IF THE FIXED BYTES DO NOT MATTER", hexes: [withBody("FFFFFFFFFFFFFFFFF")]),
        ]
        for index in 0..<8 {
            steps.append(Step(label: "BYTE " + String(index + 1) + " INVERTED", expect: "RED IF THAT BYTE DOES NOT MATTER",
                              hexes: [withBody(flippedBody(index))]))
        }
        steps.append(Step(label: "LEAD 01", expect: "RED IF THE LEADING 00 DOES NOT MATTER",
                          hexes: [withBody(body, lead: "01")]))
        steps.append(Step(label: "LEAD FF", expect: "RED IF THE LEADING 00 DOES NOT MATTER",
                          hexes: [withBody(body, lead: "FF")]))
        return Experiment(id: "serial", title: "Do the fixed bytes matter?",
                          question: "Nine bytes never change in captures. Does the wand check them?", steps: steps)
    }()

    static let oldForm: Experiment = Experiment(
        id: "old", title: "Old Starlight form (CF9B)",
        question: "Is CF9B real, or a typo for CF0B?",
        steps: [
            Step(label: "CF9B + OLD SERIAL", expect: "RED IF CF9B IS REAL", hexes: ["8301CF9B00" + legacySerial + "15"]),
            Step(label: "CF0B + OLD SERIAL", expect: "RED IF IT WAS A TYPO", hexes: ["8301CF0B00" + legacySerial + "15"]),
            Step(label: "CF9B + NEW BODY", expect: "RED IF THE LENGTH BYTE IS IGNORED", hexes: ["8301CF9B00" + body + "F15"]),
        ])

    static let shortForms: Experiment = Experiment(
        id: "short", title: "Shorter codes",
        question: "Does the wand need all 11 bytes?",
        steps: [
            Step(label: "1 BYTE", expect: "RED IF ONLY THE COLOUR BYTE IS READ", hexes: ["8301CF0115"]),
            Step(label: "2 BYTES", expect: "RED IF ONLY THE LAST TWO ARE READ", hexes: ["8301CF026F15"]),
            Step(label: "3 BYTES", expect: "RED IF ONLY THE LAST THREE ARE READ", hexes: ["8301CF03866F15"]),
        ])

    static let combined: Experiment = Experiment(
        id: "combined", title: "Wand + band in one packet",
        question: "Can one send light the wand and the band?",
        steps: [
            Step(label: "WAND THEN BAND", expect: "WAND RED AND THE BAND LIGHTS", hexes: [hex(code: 0xF15) + bandEffect]),
            Step(label: "BAND THEN WAND", expect: "WAND RED AND THE BAND LIGHTS",
                 hexes: ["8301" + bandEffect + String(hex(code: 0xF15).dropFirst(4))]),
            Step(label: "BAND EFFECT ALONE", expect: "DOES THE WAND REACT TO A BAND EFFECT?", hexes: ["8301" + bandEffect]),
        ])

    static let speed: Experiment = Experiment(
        id: "speed", title: "How fast it follows",
        question: "Does the wand show every colour of a quick run?",
        steps: [
            Step(label: "3 IN A ROW", expect: "RED, GREEN, BLUE ONE AFTER THE OTHER",
                 hexes: [hex(code: 0xF15), hex(code: 0xF19), hex(code: 0xF02)]),
            Step(label: "6 IN A ROW", expect: "RED GREEN BLUE YELLOW PURPLE WHITE",
                 hexes: [hex(code: 0xF15), hex(code: 0xF19), hex(code: 0xF02), hex(code: 0xF11), hex(code: 0xF01),
                         hex(code: 0xF1B)]),
            Step(label: "ON THEN OFF", expect: "RED, THEN DARK", hexes: [hex(code: 0xF15), hex(code: 0xF1D)]),
        ])

    /// A colourful band effect (20 bytes) the experiments below wrap in gates that stop bands.
    static let showBody: String = "008F4897D00E99D146060F30D04E1FB1"

    private static func effectRecord(_ body: String) -> String {
        return "E100E9" + String(format: "%02X", body.count / 2) + body
    }

    /// `showBody` with program bytes put in front of its program (after the two timing bytes).
    private static func gatedBody(_ gate: String) -> String {
        return String(showBody.prefix(4)) + gate + String(showBody.dropFirst(4))
    }

    /// For a wand that reacts to band codes: the same effect behind gates that stop every band
    /// (checked on the band firmware). If the wand still plays it, that packet is wand-only.
    static let gated: Experiment = Experiment(
        id: "gated", title: "Band codes that bands refuse",
        question: "The wand plays band codes. Does it also obey the gates that stop bands?",
        steps: [
            Step(label: "CONTROL", expect: "WAND AND BAND BOTH PLAY THE EFFECT", hexes: ["8301" + effectRecord(showBody)]),
            Step(label: "TOUCHING ONLY", expect: "WAND PLAYS FROM A DISTANCE? BANDS ONLY PLAY WHEN TOUCHING THE SENDER",
                 hexes: ["8301CC04000100F5" + effectRecord(showBody)]),
            Step(label: "ARM'S LENGTH", expect: "WAND PLAYS FROM ACROSS THE ROOM? BANDS ONLY WITHIN ARM'S LENGTH",
                 hexes: ["8301CC04000100CE" + effectRecord(showBody)]),
            Step(label: "PARTY GATE 2", expect: "WAND PLAYS? BANDS STAY DARK (WRONG PARTY ID)",
                 hexes: ["8301" + effectRecord(gatedBody("331234"))]),
            Step(label: "PARTY GATE 4", expect: "WAND PLAYS? BANDS STAY DARK (WRONG PARTY ID)",
                 hexes: ["8301" + effectRecord(gatedBody("3212345678"))]),
        ],
        bandNote: "BANDS: ONLY THE CONTROL PLAYS")

    // MARK: Starlight wand (its own frame: marker, 00, the wand's serial, one colour byte)

    /// The serial digits of a Starlight frame: what follows the marker and its `00` up to the
    /// last byte of `hex`, or nil when `hex` has no Starlight marker.
    static func starlightSerial(of hex: String) -> String? {
        let h: String = hex.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }
        guard let found = h.range(of: "CF9B") ?? h.range(of: "CF0B") else { return nil }
        var rest: Substring = h[found.upperBound...]
        if rest.hasPrefix("00") { rest = rest.dropFirst(2) }
        if rest.count < 4 || rest.count % 2 != 0 { return nil }
        return String(rest.dropLast(2))
    }

    /// A Starlight packet: `8301 <marker> [00] <serial> <last byte>`.
    static func starlightHex(serial: String, last: Int, marker: String = "CF9B", lead: Bool = true) -> String {
        return "8301" + marker + (lead ? "00" : "") + serial + String(format: "%02X", last & 0xFF)
    }

    /// The Starlight experiments for a wand with this serial (from a learned code when there is
    /// one, else the app's template). `learned` is a code heard from the wand, sent as it was.
    static func starlightExperiments(serial: String, learned: String?) -> [Experiment] {
        let red: Int = 0x15
        let bytes: Int = serial.count / 2
        // The record length the marker would carry if CF is an ordinary record: 00 + serial + colour.
        let tlv: String = "CF" + String(format: "%02X", bytes + 2)
        let tlvNoLead: String = "CF" + String(format: "%02X", bytes + 1)
        var frames: [Step] = []
        if let heard = learned {
            frames.append(Step(label: "AS HEARD", expect: "THE CODE HEARD FROM A WAND, UNCHANGED", hexes: [heard]))
        }
        frames.append(Step(label: "CF9B 00 SERIAL", expect: "RED (THE APP'S STARLIGHT FORM)",
                           hexes: [starlightHex(serial: serial, last: red)]))
        frames.append(Step(label: tlv + " 00 SERIAL", expect: "RED IF THE SECOND BYTE IS A LENGTH",
                           hexes: [starlightHex(serial: serial, last: red, marker: tlv)]))
        frames.append(Step(label: tlvNoLead + " SERIAL", expect: "RED IF THERE IS NO 00 AFTER THE MARKER",
                           hexes: [starlightHex(serial: serial, last: red, marker: tlvNoLead, lead: false)]))
        frames.append(Step(label: "CF9B SERIAL", expect: "RED IF THERE IS NO 00 AFTER THE MARKER",
                           hexes: [starlightHex(serial: serial, last: red, lead: false)]))
        frames.append(Step(label: "WAKE + CF9B", expect: "RED IF THE WAND NEEDS THE WAKE RECORD FIRST",
                           hexes: ["8301CC03000100" + String(starlightHex(serial: serial, last: red).dropFirst(4))]))
        frames.append(Step(label: "WAKE + " + tlv, expect: "RED IF IT NEEDS THE WAKE RECORD AND A LENGTH",
                           hexes: ["8301CC03000100" + String(starlightHex(serial: serial, last: red, marker: tlv).dropFirst(4))]))
        frames.append(Step(label: "CF9B + B0", expect: "RED IF THE CODE ENDS IN B0",
                           hexes: [starlightHex(serial: serial, last: red) + "B0"]))
        frames.append(Step(label: "NEW WAND FORM", expect: "RED IF IT TAKES NEW WAND CODES", hexes: [hex(code: 0xF15)]))

        var colourSteps: [Step] = []
        for colour in 0..<32 {
            colourSteps.append(Step(label: String(format: "%02X", colour), expect: StarlightColors.nameFor(colour).uppercased(),
                                    hexes: [starlightHex(serial: serial, last: colour)]))
        }
        var upperSteps: [Step] = []
        for upper in 0..<8 {
            let last: Int = (upper << 5) | red
            upperSteps.append(Step(label: String(format: "%02X", last), expect: "RED. UPPER " + String(upper) + ": ANY DIFFERENCE?",
                                   hexes: [starlightHex(serial: serial, last: last)]))
        }
        let zeros: String = String(repeating: "0", count: serial.count)
        let effs: String = String(repeating: "F", count: serial.count)
        let serialSteps: [Step] = [
            Step(label: "CONTROL", expect: "RED (THIS WAND'S SERIAL)", hexes: [starlightHex(serial: serial, last: red)]),
            Step(label: "TEMPLATE SERIAL", expect: "RED IF ANY SERIAL WORKS", hexes: [starlightHex(serial: legacySerial, last: red)]),
            Step(label: "ALL ZERO", expect: "RED IF THE SERIAL DOES NOT MATTER", hexes: [starlightHex(serial: zeros, last: red)]),
            Step(label: "ALL F", expect: "RED IF THE SERIAL DOES NOT MATTER", hexes: [starlightHex(serial: effs, last: red)]),
        ]
        return [
            Experiment(id: "sl-frames", title: "Starlight: which framing works",
                       question: "One red code framed every plausible way. Which ones does the wand take?", steps: frames),
            Experiment(id: "sl-colours", title: "Starlight: the 32 colours",
                       question: "Is each colour what the list says?", steps: colourSteps),
            Experiment(id: "sl-upper", title: "Starlight: bits above the colour",
                       question: "Same red each time: what do the top three bits change?", steps: upperSteps),
            Experiment(id: "sl-serial", title: "Starlight: does the serial matter",
                       question: "Does the wand only take codes with its own serial?", steps: serialSteps),
        ]
    }

    /// The experiments offered for a wand (0 Starlight, 1 New Wand).
    static func experiments(wand: Int, serial: String, learned: String?) -> [Experiment] {
        if wand == 0 {
            return [match] + starlightExperiments(serial: serial, learned: learned) + [gated]
        }
        return [match, colours, upperBits, firstDigit, WandCodeExplorer.unexploredExperiment(),
                serial_, oldForm, shortForms, combined, speed, gated]
    }

    /// Band built-in animations to compare with the wand codes of the same number.
    static let matchIds: [Int] = [0x80, 0x81, 0x84, 0x85, 0x8C, 0x97, 0xA2, 0xA6, 0xB0]

    /// A band packet that sets every light red and calls built-in animation `id` (`0E F5 48 id`).
    static func bandCall(_ id: Int) -> String {
        return "8301E100E906008F0EF548" + String(format: "%02X", id & 0xFF)
    }

    /// Is a wand code's last byte an animation number, as in the band's built-in calls? Each
    /// number three ways: the band call, then the wand codes E.. and F.. with the same number.
    static let match: Experiment = {
        var steps: [Step] = []
        for id in matchIds {
            let number: String = String(format: "%02X", id)
            let name: String = (BandBlocks.builtIn(id)?.name ?? "animation " + number).uppercased()
            steps.append(Step(label: "BAND CALL " + number, expect: "BANDS SHOW: " + name + ". WHAT DOES THE WAND SHOW?",
                              hexes: [bandCall(id)]))
            steps.append(Step(label: "WAND CODE E" + number, expect: "THE SAME ANIMATION AS BAND CALL " + number + "?",
                              hexes: [hex(code: 0xE00 | id)]))
            steps.append(Step(label: "WAND CODE F" + number, expect: "THE SAME ANIMATION AS BAND CALL " + number + "?",
                              hexes: [hex(code: 0xF00 | id)]))
        }
        return Experiment(id: "match", title: "Wand codes vs band animations",
                          question: "Is the wand code's number the band's built-in animation number?", steps: steps,
                          bandNote: "BANDS PLAY THE BAND CALLS ONLY")
    }()

    static func experiment(_ id: String, in list: [Experiment]) -> Experiment {
        for item in list where item.id == id { return item }
        return list[0]
    }

    // MARK: Log

    static let logKey: String = "wand_lab_log"

    static func entryKey(wand: Int, experiment: String, step: Int) -> String {
        return String(wand) + "|" + experiment + "|" + String(step)
    }

    static func loadLog() -> [String: String] {
        return (UserDefaults.standard.dictionary(forKey: logKey) as? [String: String]) ?? [:]
    }

    static func record(_ log: [String: String], wand: Int, experiment: String, step: Int, result: String) -> [String: String] {
        var next: [String: String] = log
        let trimmed: String = result.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String = entryKey(wand: wand, experiment: experiment, step: step)
        if trimmed.isEmpty {
            next[key] = nil
        } else {
            next[key] = trimmed
        }
        return next
    }

    static func saveLog(_ log: [String: String]) {
        UserDefaults.standard.set(log, forKey: logKey)
    }

    /// The log as text, one line per recorded step, in experiment order.
    static func export(_ log: [String: String], serial: String, learned: String?) -> String {
        var lines: [String] = ["WAND LAB RESULTS"]
        for wand in 0..<wands.count {
            for item in experiments(wand: wand, serial: serial, learned: learned) {
                for index in 0..<item.steps.count {
                    guard let result = log[entryKey(wand: wand, experiment: item.id, step: index)] else { continue }
                    let step: Step = item.steps[index]
                    lines.append(wands[wand] + " | " + item.title + " | " + step.label + " | "
                                 + step.hexes.joined(separator: " ") + " | " + result)
                }
            }
        }
        for key in log.keys.sorted() where key.hasPrefix("custom|") {
            lines.append("CUSTOM | " + String(key.dropFirst(7)) + " | " + (log[key] ?? ""))
        }
        return lines.joined(separator: "\n")
    }
}
