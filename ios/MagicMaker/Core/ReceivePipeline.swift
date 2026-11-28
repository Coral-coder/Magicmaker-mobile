import Foundation

/// The MagicBand+ BLE receive path, as a packet actually travels it on the band — the model behind
/// the Lab's "HOW THE BAND READS THIS" section in both themes. Reconstructed from the application
/// firmware (analysis/receive.md): the band runs no hardware scan filter, it parses every advert in
/// software, verifies Disney's company id, walks the TLV chain, latches an E1/E2/E3 channel, and
/// dispatches each record to the handler the firmware's record-type jump table selects.
///
/// Each stage says whether THIS packet triggers it and how sure we are: `Proven` facts come from
/// the firmware disassembly itself (the absolute addresses in receive.md); `Inferred` is the
/// broadcast-side reading of a field's payload from docs/PROTOCOL.md, which the firmware does not
/// confirm byte-for-byte. The copy never states an inferred payload meaning as firmware fact.
enum ReceivePipeline {
    typealias Confidence = LabSegmentEditor.Confidence

    struct Stage: Equatable {
        /// Short stage name, e.g. "Company id 0x0183".
        let title: String
        /// What the firmware does here, in a sentence or two.
        let detail: String
        /// True when this packet reaches / triggers this stage.
        let active: Bool
        let confidence: Confidence
        /// Firmware anchor (an address or symbol from receive.md), or "" for a payload-only note.
        let source: String
    }

    /// The whole pipeline for a Lab packet (its raw or canonical hex), in travel order.
    static func stages(_ hexRaw: String) -> [Stage] {
        let parsed: DisneyTlv.Parsed? = DisneyTlv.parse(hexRaw)
        var out: [Stage] = []

        // 1. Scanner — no hardware filter; everything is parsed in software.
        out.append(Stage(
            title: "Scan — no hardware filter",
            detail: "The Gecko stack filter ops are stubs (\"Function %s is not supported\"), so the band scans every advertisement and filters in software. Your packet is seen like any other.",
            active: true, confidence: .proven, source: "scanResultCb 0x280c0 → agtBLEManager_scanReportCallback 0x52d34"
        ))

        let isDisney: Bool = parsed != nil
        // 2. Company id 0x0183 envelope.
        out.append(Stage(
            title: "Company id 0x0183",
            detail: isDisney
                ? "Manufacturer-data company id reads as 0x0183 (on air 83 01), checked with movw r2,#0x183; cmp. Matches, so the band keeps parsing."
                : "The band reads the manufacturer-data company id and compares it to 0x0183 (movw r2,#0x183). This packet is not 8301…, so the parser returns and the band ignores it.",
            active: isDisney, confidence: .proven, source: "parse_adv 0x5c344 @0x5c39c"
        ))
        guard let p = parsed else { return out }

        // 3. TLV walk.
        let recCount: Int = p.records.count
        let walkDetail: String
        if p.exact {
            walkDetail = "The payload after 8301 is a type-length-value chain; the band walks \(recCount) record\(recCount == 1 ? "" : "s"), each <type><len><value>, to the end with no leftover bytes."
        } else {
            walkDetail = "The TLV walk breaks before the end (\(p.malformed ?? "malformed")); the band dispatches the records it parsed first, then stops."
        }
        out.append(Stage(
            title: "Walk the TLV records",
            detail: walkDetail, active: true, confidence: .proven, source: "parse_adv TLVLOOP 0x5c3b4"
        ))

        // 4. Channel latch (E1/E2/E3).
        if let ch = p.channel {
            let n: Int = ch.type - DisneyTlv.typeChannel1 + 1
            out.append(Stage(
                title: "Latch channel \(n) (E\(n) 00)",
                detail: "(type & 0xFC)==0xE0, so the band latches this channel into the experience context and arms a 5 s timeout timer. A repeat of the same channel inside 5 s is de-duplicated and ignored.",
                active: true, confidence: .proven, source: "parse_adv channel-marker @0x5c3b4 (exp_ctx[0], 0x1388 ms timer 0x55370)"
            ))
        } else {
            out.append(Stage(
                title: "No channel latched",
                detail: "No E1/E2/E3 marker, so the band latches no channel and arms no 5 s timeout. Every effect in the park capture carried one; the esp32 presets do not — a field test is the only way to tell if it matters.",
                active: false, confidence: .proven, source: "parse_adv channel-marker check @0x5c3b4"
            ))
        }

        // 5. Per-record dispatch.
        for r in p.records where !r.isChannelMarker() {
            out.append(dispatchStage(r))
        }
        return out
    }

    /// How the firmware's record-type dispatcher (0x5c608, tbh on type−0xC1) handles one record.
    private static func dispatchStage(_ r: DisneyTlv.Record) -> Stage {
        switch r.type {
        case DisneyTlv.typePing:   // 0xCC
            return Stage(
                title: "CC → colour/timing handler",
                detail: "Type CC is decoded against fixed duration/hold/channel/repeat tables (0xbe390/0xbe3b8/0xbe3ac/0xbe414) and handed to the effect output handler, which arms the InPark experience timers. In the band's restricted mode CC is the only record dispatched. The three value bytes carry the interaction/ping code.",
                active: true, confidence: .proven, source: "dispatch_record 0x5c608 → CC decode 0x5c750 → handler 0x57c5c"
            )
        case DisneyTlv.typeEffect:   // 0xE9
            let gated: String = "Type E9 passes an RSSI/priority gate (threshold exp2_ctx+0x6d, default 0xA6) first; if it wins, the 16-byte payload is stored and the InPark experience state machine is run and reported upstream."
            let body: String = " The band chooses its own stored light sequence for the resulting experience — the E9 body's colour/shape fields are our broadcast-side reading, not confirmed in this firmware."
            return Stage(
                title: "E9 → RSSI-gated effect",
                detail: gated + body, active: true, confidence: .inferred,
                source: "dispatch_record → E9 gate 0x5c716 → handler 0x55e98"
            )
        case 0xE4, 0xE5:
            return Stage(
                title: "E\(r.type - 0xE0) → proximity beacon",
                detail: "The dispatcher builds two 24-bit IDs from the value and tail-calls the beacon handlers (calibration-RSSI / SendDBeacon) — proximity / infrastructure, not an LED effect.",
                active: true, confidence: .proven, source: "dispatch_record 0x5c67e → 0x553f8 / 0x55418"
            )
        case DisneyTlv.typeBandTelemetry, DisneyTlv.typeBandId:   // C0 / 0F
            return Stage(
                title: "\(r.typeHex()) telemetry — ignored",
                detail: "Guest-band telemetry (91% of park traffic). The dispatcher has no case for it, so it returns 0 and the record lights nothing.",
                active: false, confidence: .inferred, source: "dispatch_record default 0x5c7e8"
            )
        case DisneyTlv.typeWand:   // CF
            return Stage(
                title: "CF wand record",
                detail: "A wand broadcast (serial + colour). It is not in the band's effect jump table (C1..E9); the band ignores it — wand receivers, not bands, act on it.",
                active: false, confidence: .inferred, source: "dispatch_record jump table 0x5c62c"
            )
        default:
            // Jump-table cases that reach a real sub-handler: C1..CA except C4 (0xC4 is in the
            // table but routed to the ignore stub 0x5c7e8, and the normal-mode selector admits only
            // C1..C3 and C5..CA), plus E6. receive.md §5 / FIRMWARE_ANALYSIS.
            let known: Bool = (r.type >= 0xC1 && r.type <= 0xCA && r.type != 0xC4) || r.type == 0xE6
            if known {
                return Stage(
                    title: "\(r.typeHex()) → sub-handler",
                    detail: "Type \(r.typeHex()) has a case in the record-type jump table and is handled on-band; we have not decoded what its sub-handler does.",
                    active: true, confidence: .unknown, source: "dispatch_record jump table 0x5c62c"
                )
            }
            return Stage(
                title: "\(r.typeHex()) — not dispatched",
                detail: "Type \(r.typeHex()) is outside the band's effect jump table (C1..E9 with gaps), so the dispatcher returns 0 and nothing happens.",
                active: false, confidence: .unknown, source: "dispatch_record default 0x5c7e8"
            )
        }
    }
}
