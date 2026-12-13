import Foundation

/// CUSTOM WAND: the New Wand (CF0B) codes you already have, in one curated list.
///
/// It gathers two things, both from your own data (never generated or guessed):
///   1. Every New Wand code sitting in your library (a captured or imported CF0B code).
///   2. Every New Wand code you have VERIFIED in the Wand Lab — any logged step whose packet is
///      a single New Wand code and whose result was something other than NOTHING. That includes
///      the "Wand codes vs band animations" experiment, so a band animation you confirmed the
///      wand plays shows up here as the wand code that plays it (the translation you proved).
///
/// Each entry is labelled with what you saw (the Lab result, or the band animation it matched),
/// so the list says what each code does rather than just its number. The list grows on its own
/// as you verify more codes in the Lab. Codes you logged as NOTHING are left out.
enum CustomWandCatalog {
    /// Synthetic id base, well above both real learned-packet ids and the New Wand catalog's
    /// (`NewWandCatalog.idBase` = 1_000_000) so the three never collide.
    static let idBase: Int64 = 2_000_000

    /// A pure New Wand code is the fixed catalog prefix and body, then the 3-digit code.
    private static var codeLength: Int { NewWandCatalog.prefix.count + 3 }

    static func isCustomWandId(_ id: Int64) -> Bool {
        id >= idBase && id < idBase + 0x1000
    }

    /// The 12-bit code of a pure New Wand hex (prefix + body + 3 digits), or nil.
    private static func codeValue(_ hex: String) -> Int? {
        let h = hex.uppercased().filter { "0123456789ABCDEF".contains($0) }
        guard h.hasPrefix(NewWandCatalog.prefix), h.count == codeLength else { return nil }
        return Int(h.suffix(3), radix: 16)
    }

    private static func hexFor(code: Int) -> String {
        NewWandCatalog.prefix + String(format: "%03X", code & 0xFFF)
    }

    private static func packet(code: Int, label: String) -> MagicPacket {
        let hex = hexFor(code: code)
        let colourName = StarlightColors.nameFor(code & 0x1F)
        return MagicPacket(
            id: idBase + Int64(code),
            hex: hex,
            label: "New Wand " + String(format: "%03X", code & 0xFFF),
            category: .color,
            // The New Wand send path: bare CF0B, no CC03 wake (the form the wand answers to).
            typeInfo: "newwand",
            colors: label.isEmpty ? colourName : label,
            simKey: "CUSTOMWAND:" + hex
        )
    }

    static func byId(_ id: Int64, labLog: [String: String], library: [MagicPacket], serial: String) -> MagicPacket? {
        entries(labLog: labLog, library: library, serial: serial).first(where: { $0.id == id })
    }

    /// The curated list, low code to high. `labLog` is `WandLab.loadLog()`, `library` is every
    /// learned packet, `serial` is the stored wand serial (for the Lab's Starlight experiments).
    static func entries(labLog: [String: String], library: [MagicPacket], serial: String) -> [MagicPacket] {
        // code value -> display label. Later writes win, so richer sources overlay plainer ones.
        var labelByCode: [Int: String] = [:]

        // 1. New Wand codes already in the library (captured / imported).
        for item in library {
            guard StarlightColors.isNewWandHex(item.hex), let code = codeValue(item.hex) else { continue }
            let trimmed = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            labelByCode[code] = trimmed.isEmpty ? StarlightColors.nameFor(code & 0x1F) : trimmed
        }

        // 2. Codes verified in the Wand Lab (overlay: the observed effect is the better label).
        for wand in 0..<WandLab.wands.count {
            for experiment in WandLab.experiments(wand: wand, serial: serial, learned: nil) {
                for step in experiment.steps.indices {
                    let key = WandLab.entryKey(wand: wand, experiment: experiment.id, step: step)
                    guard let result = labLog[key] else { continue }
                    let effect = result.trimmingCharacters(in: .whitespacesAndNewlines)
                    if effect.isEmpty || effect.uppercased() == "NOTHING" { continue }
                    let hexes = experiment.steps[step].hexes
                    guard hexes.count == 1, let code = codeValue(hexes[0]) else { continue }
                    labelByCode[code] = labelFor(experiment: experiment.id, code: code, effect: effect)
                }
            }
        }

        return labelByCode.keys.sorted().map { code in
            packet(code: code, label: labelByCode[code] ?? "")
        }
    }

    /// The row label: the effect you saw, and for a band-animation match the band call it plays,
    /// so the row reads as the translation you proved (e.g. "RAINBOW · BAND B0").
    private static func labelFor(experiment: String, code: Int, effect: String) -> String {
        let shown = effect.uppercased()
        if experiment == "match" {
            // In the match experiment the code's low byte is the band animation number.
            let id = code & 0xFF
            return shown + " · BAND " + String(format: "%02X", id)
        }
        return shown
    }
}
