import Foundation

/// WAND CODE EXPLORER: what a New Wand code actually says, read field by field, and which codes
/// we have sent and which we have not. The Lab can already transmit every code in the catalogue;
/// this is the part that explains the bytes and maps the rest of the code space, so a sweep aims
/// at what is still unknown instead of poking in the dark.
///
/// A New Wand packet is one `CF` record:
///
///   8301 CF 0B 00 C020224EAC7807866 <3 hex nibbles>
///
/// The trailing 3 nibbles are a 12-bit code. It splits into a first digit (bits 8–11), three bits
/// above the colour (bits 5–7), and the 5-bit palette colour (bits 0–4) — the same split
/// `WandLab.code(digit:upper:colour:)` builds. Everything here is pure arithmetic on that code, so
/// it compiles on Linux in CI (Foundation only) alongside the rest of the Core.
enum WandCodeExplorer {
    /// The New Wand catalogue sweeps the trailing nibbles across this range …
    static let catalogStart: Int = 0xE80
    static let catalogEnd: Int = 0xFFF
    /// … minus this band, which does not exist on the wand (Android `NewWandCatalog.EXCLUDED`).
    static let deadStart: Int = 0xF20
    static let deadEnd: Int = 0xF7F
    /// The only first digits ever heard from a wand.
    static let capturedDigits: [Int] = [0xE, 0xF]
    /// The colour the sweeps hold steady, so only the thing under test changes.
    static let probeColour: Int = 0x15

    // MARK: - Where a code sits in the space

    /// What we know about a 12-bit code before sending it.
    enum Space: String {
        /// In the catalogue range and not excluded: a code the Lab already lists and sends.
        case inCatalogue = "IN CATALOGUE"
        /// In the excluded band: known not to exist on the wand.
        case dead = "DEAD"
        /// Outside the catalogue: never sent, meaning unknown.
        case unexplored = "UNEXPLORED"
    }

    static func isDead(_ code: Int) -> Bool {
        let v: Int = code & 0xFFF
        return v >= deadStart && v <= deadEnd
    }

    static func inCatalogue(_ code: Int) -> Bool {
        let v: Int = code & 0xFFF
        return v >= catalogStart && v <= catalogEnd && !isDead(v)
    }

    static func classify(_ code: Int) -> Space {
        if isDead(code) { return .dead }
        if inCatalogue(code) { return .inCatalogue }
        return .unexplored
    }

    /// The 12-bit code of a New Wand packet (`8301CF0B00<body><3 nibbles>`), or nil when `hex` is
    /// not one — a Starlight frame, a band packet or a multi-packet step reads as nil.
    static func newWandCode(of hex: String) -> Int? {
        let h: String = hex.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }
        if !StarlightColors.isNewWandHex(h) { return nil }
        if h.count < 3 { return nil }
        return Int(h.suffix(3), radix: 16)
    }

    /// A count of the whole 12-bit space by class, for the map readout.
    struct Census: Equatable {
        let total: Int
        let inCatalogue: Int
        let dead: Int
        let unexplored: Int
    }

    static func census() -> Census {
        var cat: Int = 0
        var dead: Int = 0
        var unexp: Int = 0
        for code in 0...0xFFF {
            switch classify(code) {
            case .inCatalogue: cat += 1
            case .dead: dead += 1
            case .unexplored: unexp += 1
            }
        }
        return Census(total: 0x1000, inCatalogue: cat, dead: dead, unexplored: unexp)
    }

    /// One line for the map: "4096 codes · 288 in the catalogue · 96 dead · 3712 unexplored".
    static func censusLine() -> String {
        let c: Census = census()
        return String(c.total) + " CODES · " + String(c.inCatalogue) + " IN CATALOGUE · "
            + String(c.dead) + " DEAD · " + String(c.unexplored) + " UNEXPLORED"
    }

    // MARK: - What a code says, field by field

    /// How sure we are what a field means.
    enum Confidence: String {
        case known = "KNOWN"
        case partial = "PARTIAL"
        case unknown = "UNKNOWN"
    }

    /// One readable row of the structure readout.
    struct Field: Equatable {
        let name: String
        /// The bits or bytes this field covers, e.g. "bits 11-8" or "bytes 1-9".
        let span: String
        /// The field's value as hex.
        let hex: String
        /// What that value means, in words.
        let meaning: String
        let confidence: Confidence
    }

    /// The fixed framing every New Wand packet carries, before the 3-digit code.
    static func framingFields() -> [Field] {
        return [
            Field(name: "COMPANY", span: "bytes 0-1", hex: "8301",
                  meaning: "Disney, company ID 0x0183. Every receiver checks this first.", confidence: .known),
            Field(name: "RECORD", span: "byte 2", hex: "CF",
                  meaning: "Wand record. Bands skip it, so this packet reaches wands only.", confidence: .known),
            Field(name: "LENGTH", span: "byte 3", hex: "0B",
                  meaning: "11-byte body: the lead byte, the fixed body, and the code.", confidence: .known),
            Field(name: "LEAD", span: "byte 4", hex: "00",
                  meaning: "Always 00 in every capture. Purpose not pinned down.", confidence: .partial),
            Field(name: "BODY", span: "bytes 5-12", hex: WandLab.body,
                  meaning: "The 8.5 fixed bytes, the same in every New Wand capture. Whether the wand "
                      + "checks them is what the \"fixed bytes\" experiment tests.", confidence: .partial),
        ]
    }

    /// The 3-digit code split into its three fields, with what each one is known to do.
    static func codeFields(_ code: Int) -> [Field] {
        let digit: Int = (code >> 8) & 0xF
        let upper: Int = (code >> 5) & 0x7
        let colour: Int = code & 0x1F
        let digitKnown: Bool = capturedDigits.contains(digit)
        let digitMeaning: String = digitKnown
            ? "First digit " + String(format: "%X", digit) + ". Both E and F have been heard; what tells them apart is not settled."
            : "First digit " + String(format: "%X", digit) + ". Never heard from a wand — this is unexplored."
        return [
            Field(name: "DIGIT", span: "bits 11-8", hex: String(format: "%X", digit),
                  meaning: digitMeaning, confidence: digitKnown ? .partial : .unknown),
            Field(name: "UPPER", span: "bits 7-5", hex: String(upper),
                  meaning: "The three bits above the colour. No effect has been tied to them yet.",
                  confidence: .unknown),
            Field(name: "COLOUR", span: "bits 4-0", hex: String(format: "%02X", colour),
                  meaning: "Palette #" + String(format: "%02X", colour) + " " + StarlightColors.nameFor(colour) + ".",
                  confidence: .known),
        ]
    }

    /// The whole packet for a code, framing then code, each field with its confidence.
    static func fields(code: Int) -> [Field] {
        return framingFields() + codeFields(code)
    }

    /// A one-line verdict for a code: where it sits, and how much of it we understand.
    static func summary(code: Int) -> String {
        let space: Space = classify(code)
        let unknowns: Int = codeFields(code).filter { (f: Field) -> Bool in f.confidence == .unknown }.count
        let tail: String = unknowns == 0 ? "every field known" : String(unknowns) + " field(s) still unknown"
        return space.rawValue + " · " + tail
    }

    // MARK: - A sweep aimed at the unknown

    /// Representative unexplored codes to try, most interesting first and never one the Lab already
    /// lists (`known` holds the 12-bit codes already in the library). Bounded on purpose: the point
    /// is to cover the shape of the unknown space, not to send thousands of packets.
    static func frontier(known: Set<Int> = []) -> [Int] {
        var out: [Int] = []
        var seen: Set<Int> = []
        func add(_ code: Int) {
            let v: Int = code & 0xFFF
            if classify(v) != .unexplored { return }
            if known.contains(v) { return }
            if seen.contains(v) { return }
            seen.insert(v)
            out.append(v)
        }
        // Every first digit that was never captured, at the steady probe colour.
        for digit in 0...0xE {
            add(WandLab.code(digit: digit, upper: 0, colour: probeColour))
        }
        // The low half of digit E, which the catalogue starts above (0xE80).
        for low in stride(from: 0x00, through: 0x7F, by: 0x20) {
            add(0xE00 | low)
        }
        add(0xE7F)
        // A couple of other colours on the lowest digit, in case colour behaves differently there.
        add(WandLab.code(digit: 0x0, upper: 0, colour: 0x19))
        add(WandLab.code(digit: 0x0, upper: 0, colour: 0x02))
        return out
    }

    /// The frontier as transmit-ready steps for a WandLab experiment: send each, watch the wand.
    static func frontierSteps(known: Set<Int> = []) -> [WandLab.Step] {
        var steps: [WandLab.Step] = []
        for code in frontier(known: known) {
            steps.append(WandLab.Step(
                label: WandLab.describe(code: code),
                expect: "ANYTHING AT ALL? THIS CODE HAS NEVER BEEN SENT.",
                hexes: [WandLab.hex(code: code)]))
        }
        return steps
    }

    /// The "unexplored codes" experiment, built from the frontier.
    static func unexploredExperiment(known: Set<Int> = []) -> WandLab.Experiment {
        return WandLab.Experiment(
            id: "unexplored",
            title: "Codes we have never sent",
            question: censusLine() + ". Does any unexplored code do something?",
            steps: frontierSteps(known: known),
            bandNote: "BANDS: IGNORE ALL (WAND-ONLY RECORD)")
    }
}
