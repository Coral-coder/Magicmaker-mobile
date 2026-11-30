import SwiftUI

/// LAB tab in the VFD theme: tools/vfd/screens/lab.py drawn from the standard LabScreen's real
/// state (LabScreen, LabModeBar, LabBuilderPanel, LabPacketInspector, LabRandomShowSection,
/// LabMbleSection, LabThemesSection).
///
/// The band preview is pinned under the header: the face's five LEDs in their true colours,
/// animated by BandLedAnimation exactly as BandPreviewView does (30 fps while something moves),
/// the BUZZ line blinking, and a legend of true-colour swatches with the colour names. Everything
/// under it scrolls in its own region (the page itself never scrolls): the mode bar, PACKET
/// BUILDER (type chips, summary card, the type's fields, FRAMING, PACKET ANATOMY, USE IN HEX
/// FIELD / LOAD HEX), the HEX OUTPUT and LABEL fields, the PACKET INSPECTOR, SEND / SAVE / TAG,
/// RANDOM LIGHT SHOW, MY PRESETS, MBLE TAP and HAWKEYE THEMES.
///
/// The standard screens keep their working state in @State; here it lives in this tab's
/// VFDUIState (see VFDLabState), synced from the store on first entry and whenever another screen
/// sends a packet to the Lab (vm.labLoadTick), as LabScreen.reloadFromStore and
/// LabBuilderPanel.decodeLoaded do. Pickers open a VFD menu; text entry is a system prompt.
@MainActor
enum VFDLabScreen: VFDScreen {
    static let title: String = "LAB"

    static func headerRight(_ ctx: VFDContext) -> (text: String, action: () -> Void)? {
        return nil
    }

    /// The band preview is pinned and the body scrolls in its own region, so the page never
    /// scrolls: returns nil.
    static func draw(_ ctx: VFDContext) -> Int? {
        let fb: VFDFrameBuffer = ctx.fb
        let L: VFDLayout = ctx.L
        let c: Int = L.left
        let w: Int = L.width
        // Back to origin 0 (the page never scrolls; this keeps the rows below in screen rows).
        let pageScroll: Int = -fb.originY
        fb.pushClip(0, L.contentTop + pageScroll, fb.cols, L.contentH, dy: pageScroll)
        let m: VFDLabModel = VFDLabScreen.makeModel(ctx)
        let div: Int = VFDLabScreen.bandPreview(ctx, fb, c, L.contentTop, w, m.state.preview)
        let top: Int = div + 1
        let view: Int = L.contentBottom - top
        if view > 0 {
            VFDLabScreen.bodyWindow(ctx, fb, L, m, c, top, view, w)
        }
        fb.popClip()
        return nil
    }
}

// MARK: - State

/// Keys of the LAB tab's VFDUIState (in memory) and the standard screen's UserDefaults keys.
private enum VFDLabKeys {
    static let tab: String = "lab"
    static let region: String = "lab.body"
    /// vm.labLoadTick the working state was last synced to (absent: never synced).
    static let sync: String = "sync"
    static let hex: String = "hex"
    static let label: String = "label"
    static let preview: String = "preview"
    static let presetMsg: String = "presetMsg"
    static let packetType: String = "packetType"
    static let colors: String = "colors"
    static let vibOn: String = "vibOn"
    static let vibPattern: String = "vibPattern"
    static let rawHex: String = "rawHex"
    static let channel: String = "channelMarker"
    static let wake: String = "wakePrefix"
    static let timing: String = "timing"
    static let show: String = "showIndex"
    static let mask: String = "ledMask"
    static let loadMsg: String = "loadMsg"
    static let ping: String = "pingHex"
    static let inspector: String = "inspectorOpen"
    static let segment: String = "segment"
    static let segmentHex: String = "segmentHex"
    /// The selected block's box shows its full explanation (ABOUT).
    static let segmentAbout: String = "segmentAbout"
    /// ABOUT THIS FIELD: the field's title and explanation, shown in that box.
    static let segmentFieldTitle: String = "segmentFieldTitle"
    static let segmentFieldAbout: String = "segmentFieldAbout"
    /// The builder's packet before the last block edit, and the packet that edit made (UNDO EDIT).
    static let segmentUndo: String = "segmentUndo"
    static let segmentUndoTo: String = "segmentUndoTo"
    /// The builder's packet before its last change (UNDO), and which "?" explanation is open.
    static let composerUndo: String = "composerUndo"
    static let help: String = "help"
    /// Which gallery covers the body: "" (none), "looks" or "motions".
    static let gallery: String = "gallery"
    static let controlsOpen: String = "controlsOpen"
    static let paramGroup: String = "paramGroup"
    static let controlsFamily: String = "controlsFamily"
    static let interval: String = "intervalMs"
    static let intervalDrag: String = "intervalDrag"
    static let intervalDraft: String = "intervalDraft"
    static let token: String = "mbleToken"
    /// @AppStorage("lab_extended") of LabScreen.
    static let extended: String = "lab_extended"
    /// @AppStorage("lab_themes_collapsed") of LabThemesSection.
    static let themesCollapsed: String = "lab_themes_collapsed"
}

/// The standard Lab's working state: LabScreen's hex, label, preview packet and preset message
/// plus LabBuilderPanel's fields.
private struct VFDLabState {
    var hex: String
    var label: String
    var preview: String
    var presetMsg: String?
    var type: LabPacketBuilder.LabPacketType
    var colors: [Int]
    var vibEnabled: Bool
    var vibPattern: Int
    var rawHex: String
    var framing: LabPacketBuilder.Framing
    var showIndex: Int
    var ledMask: Int
    var loadMsg: String?

    /// LabBuilderPanel.builtHex: what the builder currently describes.
    var built: String {
        let base: String = LabPacketBuilder.build(type: type, colors: colors, vibEnabled: vibEnabled,
                                                  vibPattern: vibPattern, rawHex: rawHex, framing: framing,
                                                  showIndex: showIndex)
        if type == LabPacketBuilder.LabPacketType.preset && ledMask != 7 {
            return PacketBuilder.withZoneMask(base, ledMask)
        }
        return base
    }
}

/// Everything one frame draws from, computed once per draw call (the body is drawn twice).
private struct VFDLabModel {
    let ui: VFDUIState
    let state: VFDLabState
    let built: String
    let extended: Bool
    let summary: LabPacketSummary
    let segments: [DisneyTlv.Segment]
    let selectedSegment: Int?
    /// The selected block's explanation (LabSegmentEditor.about: parse + anatomy only).
    let segmentAbout: LabSegmentEditor.About?
    let aboutOpen: Bool
    /// ABOUT THIS FIELD's field title and text ("" when none was asked for).
    let fieldAboutTitle: String
    let fieldAbout: String
    /// UNDO EDIT applies: the builder still holds the packet the last block edit made.
    let undoAvailable: Bool
    let classified: ClassifiedPacket?
    let bytes: [String]
    let reject: String?
    let presets: [MagicPacket]
    let pingHex: String
    let inspectorOpen: Bool
    let themesCollapsed: Bool
    let intervalMs: Double
    let intervalDragging: Bool
    let intervalDraft: Double
    let token: String
}

/// One legend entry under the preview text: a true-colour swatch (nil = off ring) and the name.
private struct VFDLabLegend {
    let rgb: VFDRGB?
    let name: String
}

/// One line of the preview's text column: text in an ink, or the colour legend.
private struct VFDLabLine {
    let text: String
    let color: UInt8
    let legend: [VFDLabLegend]
    let isLegend: Bool
}

// MARK: - Geometry, wording, option lists

private enum VFDLabGeo {
    /// Band face: face x face cells.
    static let face: Int = 55
    /// One round LED zone: led x led cells.
    static let led: Int = 11
    /// Zone offsets inside the face (left/top, centre, right/bottom).
    static let ledAt: [Int] = [8, 22, 36]
    /// LED0..LED4 as (column, row) in the face's 3 x 3 spots (BandLayout: centre core, then the
    /// corners clockwise from top-right).
    static let zoneSpot: [(c: Int, r: Int)] = BandLayout.spot.map { (c: $0.col, r: $0.row) }
    /// Legend swatch: a 7 x 7 round LED.
    static let swatch: Int = 7
    /// Anatomy block: border, 2 pad, caps, 3, caps, 2 pad, border.
    static let chipH: Int = 23
    static let trashW: Int = 7
    static let adv: Int = 6
    /// The preset row's bin, 7 x 8 cells.
    static let trash: [String] = ["..###..", "#######", ".#...#.", ".#.#.#.", ".#.#.#.", ".#.#.#.", ".#...#.", ".#####."]
}

private enum VFDLabCopy {
    static let standardDetail: String = "Everything here has been seen working."
    static let extendedDetail: String = "Adds RGB sliders, single-LED masks and the Experiments list. Untested on a band."
    static let awakeOnDetail: String = "Relay scanning paused · streaming pings · SEND goes out for the command interval, then pings resume"
    static let awakeOffDetail: String = "The relay pauses scanning and streams wake pings so the band stays listening between sends."
    static let builderIntro: String = "Pick what the band should do, set the colors, and the card below tells you exactly what you're sending."
    static let pingFields: String = "Nothing to set. Send this just before a command if a band isn't reacting."
    static let showNote: String = "Recorded in the park. Change any colour below; everything else is replayed byte-for-byte."
    static let ledNote: String = "Experimental: the top 3 bits of the colour byte pick which LEDs light. Two values are agreed; tell me what the rest do."
    static let channelTitle: String = "Channel marker (E1 00)"
    static let channelDetail: String = "Every effect recorded in the park carries this before the effect record. The esp32 presets never did. Try both — one may work where the other doesn't."
    static let durationNote: String = "How long the band holds the effect — the timing byte. Default keeps the shape's own value (~21 s for the colour presets)."
    static let wakeTitle: String = "Wake ping first (CC03 000100)"
    static let wakeDetail: String = "Tells nearby bands to listen before the effect arrives. The captured show packets all start this way."
    static let byteHint: String = "Color bytes use low 5 bits (00–1F). E0=preset · 80/80=dual · A0×5=rainbow · 40/40=xfade · tail B0|vib."
    static let linkWarning: String = "LINK NOT READY — CONNECT A RELAY ON THE LINK TAB TO SEND"
    static let showText: String = "Shoots a surprise packet — colors, duals, fades, rainbows, effects — on a loop until stopped."
    static let intervalHint: String = "Pause between packets (each packet also plays for the command burst time)."
    static let savedMsg: String = "Saved preset — see TX + Auto tabs"
    static let rgbNames: [String] = ["RED", "GREEN", "BLUE"]
    static let zoneLabels: [String] = ["BOT-L", "TOP-L", "CENTRE", "TOP-R", "BOT-R"]
}

/// The pickers' option lists, as LabBuilderPanel and LabModeBar build them.
private enum VFDLabOptions {
    static let palette: [(Int, String)] = LabPacketBuilder.paletteColors.map {
        (color: LabPacketBuilder.PaletteColor) -> (Int, String) in (color.id, color.label)
    }
    static let vibration: [(Int, String)] = LabPacketBuilder.vibrationPatterns.map {
        (pattern: LabPacketBuilder.VibrationPattern) -> (Int, String) in (pattern.id, pattern.label)
    }
    static let shows: [(Int, String)] = VFDLabOptions.indexed(LabPacketBuilder.showEffects.map {
        (show: (String, String)) -> String in show.0
    })
    static let experiments: [(Int, String)] = VFDLabOptions.indexed(LabPacketBuilder.experiments.map {
        (experiment: LabPacketBuilder.Experiment) -> String in experiment.name
    })
    static let pings: [(Int, String)] = [(0, "Wake ping (CC03 000100)"), (1, "Beacon ping (CC03 000000)")]
    static let beaconPingHex: String = "8301CC03000000"

    static func indexed(_ names: [String]) -> [(Int, String)] {
        var out: [(Int, String)] = []
        var index: Int = 0
        for name in names {
            out.append((index, name))
            index += 1
        }
        return out
    }

    /// The option's name for `id`, "?" when it is not in the list (LabPalettePicker.currentName).
    static func name(_ options: [(Int, String)], _ id: Int) -> String {
        for option in options where option.0 == id {
            return option.1
        }
        return "?"
    }

    /// A palette option ("#15 Red") as its true colour; nil for anything else.
    static func swatch(_ optionLabel: String) -> VFDRGB? {
        guard optionLabel.hasPrefix("#"), optionLabel.count >= 3 else { return nil }
        let digits: String = String(optionLabel.dropFirst().prefix(2))
        guard let index = Int(digits, radix: 16) else { return nil }
        return VFDColors.starlightGlow(index)
    }
}

// MARK: - Text helpers (lab.py)

private enum VFDLabText {
    static let nbsp: String = "\u{00A0}"
    /// Unit words that never start a line when they follow a number ("~21 s", "30 bytes").
    static let units: Set<String> = ["s", "ms", "sec", "min", "b", "byte", "bytes", "bit", "bits", "db", "dbm",
                                     "hz", "khz", "pt", "px", "%"]
    static let digits: String = "0123456789"

    static func isUnit(_ word: String) -> Bool {
        let trailing: String = ",.;:)!?"
        var s: String = word
        while let last = s.last, trailing.contains(last) {
            s.removeLast()
        }
        return units.contains(s.lowercased())
    }

    /// VFDText.wrap, except that the space before a lone "·" and the space between a number and
    /// its unit never break (lab.py wrap).
    static func wrap(_ s: String, _ maxCols: Int, size: VFDSize = .small) -> [String] {
        var words: [String] = []
        for piece in s.components(separatedBy: " ") {
            if piece.isEmpty { continue }
            if let prev = words.last {
                var prevDigit: Bool = false
                if let ch = prev.last {
                    prevDigit = digits.contains(ch)
                }
                if piece == "·" || (prevDigit && isUnit(piece)) {
                    words[words.count - 1] = prev + nbsp + piece
                    continue
                }
            }
            words.append(piece)
        }
        let joined: String = words.joined(separator: " ")
        let lines: [String] = VFDText.wrap(joined, maxCols, size: size)
        return lines.map { (ln: String) -> String in ln.replacingOccurrences(of: nbsp, with: " ") }
    }

    /// Word-wrapped lines; with maxLines the last kept line ends with … when text was cut.
    static func wrapLines(_ s: String, _ maxCols: Int, maxLines: Int = 0, size: VFDSize = .small) -> [String] {
        var lines: [String] = wrap(s, maxCols, size: size)
        if maxLines > 0 && lines.count > maxLines {
            lines = Array(lines[0..<maxLines])
            let padded: String = lines[maxLines - 1] + " " + String(repeating: "W", count: 40)
            lines[maxLines - 1] = VFDText.fit(padded, maxCols, size: size)
        }
        return lines
    }

    /// A title on one line if it fits, else broken before its "(...)" part (or word-wrapped), at
    /// most 2 lines.
    static func titleLines(_ s: String, _ maxCols: Int) -> [String] {
        if VFDText.width(s) <= maxCols { return [s] }
        if let range = s.range(of: " (") {
            let head: String = String(s[s.startIndex..<range.lowerBound])
            let tail: String = String(s[range.upperBound...])
            if VFDText.width(head) <= maxCols {
                return [head, VFDText.fit("(" + tail, maxCols)]
            }
        }
        return wrapLines(s, maxCols, maxLines: 2)
    }

    /// The summary headline in mid size: one line if it fits, else broken after the "Kind:"
    /// prefix (or word-wrapped), at most 2 lines.
    static func midHeadline(_ s: String, _ maxCols: Int) -> [String] {
        if VFDText.width(s, size: .mid) <= maxCols { return [s] }
        if let range = s.range(of: ": ") {
            let head: String = String(s[s.startIndex..<range.lowerBound]) + ":"
            let tail: String = String(s[range.upperBound...])
            return [VFDText.fit(head, maxCols, size: .mid), VFDText.fit(tail, maxCols, size: .mid)]
        }
        return wrapLines(s, maxCols, maxLines: 2, size: .mid)
    }

    /// Parts joined with " · ", wrapping only between parts; a part longer than a line is
    /// word-wrapped on its own.
    static func sepLines(_ parts: [String], _ maxCols: Int) -> [String] {
        let sep: String = " · "
        var lines: [String] = []
        var cur: String = ""
        for part in parts {
            let cand: String = cur.isEmpty ? part : cur + sep + part
            if VFDText.width(cand) <= maxCols {
                cur = cand
                continue
            }
            if !cur.isEmpty {
                lines.append(cur)
            }
            if VFDText.width(part) > maxCols {
                let wrapped: [String] = VFDText.wrap(part, maxCols)
                if wrapped.count > 1 {
                    lines.append(contentsOf: wrapped[0..<(wrapped.count - 1)])
                }
                cur = wrapped.last ?? ""
            } else {
                cur = part
            }
        }
        if !cur.isEmpty {
            lines.append(cur)
        }
        return lines
    }

    /// s, or its head and tail around "…" (SwiftUI .truncationMode(.middle)).
    static func fitMiddle(_ s: String, _ maxCols: Int) -> String {
        let n: Int = VFDText.maxChars(maxCols)
        let a: [Unicode.Scalar] = VFDText.scalars(s)
        if a.count <= n { return s }
        if n <= 1 { return VFDText.fit(s, maxCols) }
        let keep: Int = n - 1
        let head: Int = (keep + 1) / 2
        let tailCount: Int = keep - head
        let headPart: String = VFDText.string(Array(a[0..<head]))
        let tailPart: String = VFDText.string(Array(a[(a.count - tailCount)...]))
        return headPart + VFDText.ellipsis + tailPart
    }

    static func encodeInts(_ values: [Int]) -> String {
        let parts: [String] = values.map { (v: Int) -> String in String(v) }
        return parts.joined(separator: ",")
    }

    static func decodeInts(_ s: String) -> [Int] {
        return s.split(separator: ",").compactMap { (part: Substring) -> Int? in Int(part) }
    }
}

// MARK: - State sync and actions

extension VFDLabScreen {
    fileprivate static func labUI(_ ctx: VFDContext) -> VFDUIState {
        return ctx.uiState(for: VFDLabKeys.tab)
    }

    fileprivate static func extendedOn(_ ui: VFDUIState) -> Bool {
        return ui.storedBool(VFDLabKeys.extended, default: false)
    }

    /// The working state as stored (defaults: a fresh LabBuilderPanel).
    fileprivate static func storedState(_ ui: VFDUIState) -> VFDLabState {
        let preset: LabPacketBuilder.LabPacketType = LabPacketBuilder.LabPacketType.preset
        let raw: String = ui.string(VFDLabKeys.packetType, default: preset.rawValue)
        let type: LabPacketBuilder.LabPacketType = LabPacketBuilder.LabPacketType(rawValue: raw) ?? preset
        var colors: [Int] = LabPacketBuilder.defaultColors(preset)
        if ui.has(VFDLabKeys.colors) {
            colors = VFDLabText.decodeInts(ui.string(VFDLabKeys.colors))
        }
        let fallback: LabPacketBuilder.Framing = LabPacketBuilder.defaultFraming(preset)
        let channel: Bool = ui.bool(VFDLabKeys.channel, default: fallback.channelMarker)
        let wake: Bool = ui.bool(VFDLabKeys.wake, default: fallback.wakePrefix)
        let timing: Int = ui.int(VFDLabKeys.timing, default: PacketBuilder.Timing.default)
        let framing: LabPacketBuilder.Framing = LabPacketBuilder.Framing(channelMarker: channel, wakePrefix: wake,
                                                                          timing: timing)
        return VFDLabState(
            hex: ui.string(VFDLabKeys.hex),
            label: ui.string(VFDLabKeys.label),
            preview: ui.string(VFDLabKeys.preview),
            presetMsg: ui.optionalString(VFDLabKeys.presetMsg),
            type: type,
            colors: colors,
            vibEnabled: ui.bool(VFDLabKeys.vibOn, default: false),
            vibPattern: ui.int(VFDLabKeys.vibPattern, default: PacketBuilder.Vibration.triple),
            rawHex: ui.string(VFDLabKeys.rawHex),
            framing: framing,
            showIndex: ui.int(VFDLabKeys.show, default: 0),
            ledMask: ui.int(VFDLabKeys.mask, default: 7),
            loadMsg: ui.optionalString(VFDLabKeys.loadMsg)
        )
    }

    /// The working state as the standard Lab would show it now (pure): on first entry the store's
    /// packet decoded into the builder (LabScreen.reloadFromStore + LabBuilderPanel.appeared);
    /// after another screen sent a packet here (vm.labLoadTick moved) the store's packet reloaded
    /// and decoded (onChange(of: labLoadTick) + decodeLoaded).
    fileprivate static func resolve(_ ctx: VFDContext) -> VFDLabState {
        let ui: VFDUIState = labUI(ctx)
        let tick: Int = ctx.vm.labLoadTick
        var st: VFDLabState = storedState(ui)
        if !ui.has(VFDLabKeys.sync) {
            let saved: String = ctx.store.getLabHex()
            st.hex = saved
            st.label = ctx.store.getLabLabel()
            st.preview = saved
            adopt(&st, saved)
        } else if ui.int(VFDLabKeys.sync, default: 0) != tick {
            let before: String = st.built
            let saved: String = ctx.store.getLabHex()
            st.hex = saved
            st.label = ctx.store.getLabLabel()
            st.preview = saved
            adopt(&st, saved)
            if tick > 0 && st.built != before {
                st.loadMsg = "Loaded from another screen"
            }
        }
        // Extended switched off elsewhere (the standard theme): the Standard / Extended rule, as
        // the builder applies it when it appears.
        if !extendedOn(ui) && (st.type.experimental || st.ledMask != 7) {
            let before: String = st.built
            applyExtended(&st, false)
            let after: String = st.built
            if after != before && !after.isEmpty {
                st.preview = after
            }
        }
        return st
    }

    fileprivate static func saveState(_ ctx: VFDContext, _ st: VFDLabState) {
        let ui: VFDUIState = labUI(ctx)
        ui.setString(VFDLabKeys.hex, st.hex)
        ui.setString(VFDLabKeys.label, st.label)
        ui.setString(VFDLabKeys.preview, st.preview)
        ui.setOptionalString(VFDLabKeys.presetMsg, st.presetMsg)
        ui.setString(VFDLabKeys.packetType, st.type.rawValue)
        ui.setString(VFDLabKeys.colors, VFDLabText.encodeInts(st.colors))
        ui.setBool(VFDLabKeys.vibOn, st.vibEnabled)
        ui.setInt(VFDLabKeys.vibPattern, st.vibPattern)
        ui.setString(VFDLabKeys.rawHex, st.rawHex)
        ui.setBool(VFDLabKeys.channel, st.framing.channelMarker)
        ui.setBool(VFDLabKeys.wake, st.framing.wakePrefix)
        ui.setInt(VFDLabKeys.timing, st.framing.timing)
        ui.setInt(VFDLabKeys.show, st.showIndex)
        ui.setInt(VFDLabKeys.mask, st.ledMask)
        ui.setOptionalString(VFDLabKeys.loadMsg, st.loadMsg)
        ui.setInt(VFDLabKeys.sync, ctx.vm.labLoadTick)
    }

    /// LabBuilderPanel.decodeLoaded / loadFromHexField: the builder state that rebuilds exactly
    /// this packet (Raw Hex, byte-for-byte, when no builder type makes those bytes), the LED mask
    /// back to all, and the load message. False when there is nothing to decode.
    @discardableResult
    fileprivate static func decodeInto(_ st: inout VFDLabState, _ hex: String, from source: String,
                                       extended: Bool) -> Bool {
        guard let decoded = LabSegmentEditor.builderState(hex, extended: extended) else { return false }
        applyDecoded(&st, decoded)
        st.ledMask = 7
        if decoded.type == LabPacketBuilder.LabPacketType.raw {
            st.loadMsg = "Loaded Raw Hex from " + source + " (kept byte-for-byte)"
        } else {
            st.loadMsg = "Loaded " + decoded.type.label + " from " + source
        }
        return true
    }

    /// LabBuilderPanel.applyDecoded.
    fileprivate static func applyDecoded(_ st: inout VFDLabState, _ decoded: LabPacketBuilder.Decoded) {
        st.type = decoded.type
        st.colors = decoded.colors.isEmpty ? LabPacketBuilder.defaultColors(decoded.type) : decoded.colors
        st.vibEnabled = decoded.vibEnabled
        st.vibPattern = decoded.vibPattern
        st.rawHex = decoded.rawHex
        st.framing = decoded.framing
        st.showIndex = decoded.showIndex
    }

    /// LabBuilderPanel.select.
    fileprivate static func selectType(_ st: inout VFDLabState, _ type: LabPacketBuilder.LabPacketType) {
        if type == st.type { return }
        st.type = type
        st.colors = LabPacketBuilder.defaultColors(type)
        st.framing = LabPacketBuilder.defaultFraming(type)
        let trimmed: String = st.rawHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if type == LabPacketBuilder.LabPacketType.raw && trimmed.isEmpty {
            st.rawHex = st.hex
        }
        st.loadMsg = nil
    }

    /// LabBuilderPanel.applyExtended: leaving Extended drops back to a Standard type.
    fileprivate static func applyExtended(_ st: inout VFDLabState, _ on: Bool) {
        if !on && st.type.experimental {
            selectType(&st, LabPacketBuilder.LabPacketType.preset)
        }
        if !on {
            st.ledMask = 7
        }
    }

    /// A change the user made in the builder: the preview and the hex field follow the new packet
    /// (LabBuilderPanel.builderHexChanged -> LabScreen.useBuiltHex).
    fileprivate static func userEdit(_ ctx: VFDContext, _ change: (inout VFDLabState) -> Void) {
        var st: VFDLabState = resolve(ctx)
        let before: String = st.built
        change(&st)
        let after: String = st.built
        if after != before && !after.isEmpty {
            st.preview = after
            st.hex = after
            ctx.store.saveLabHex(after)
        }
        saveState(ctx, st)
    }

    /// The Standard / Extended switch (LabBuilderPanel onChange(of: extended)): applyExtended, and
    /// only the preview follows the builder; the hex field keeps its packet (holdBuiltHex).
    fileprivate static func toggleExtended(_ ctx: VFDContext) {
        let ui: VFDUIState = labUI(ctx)
        var st: VFDLabState = resolve(ctx)
        let before: String = st.built
        let on: Bool = !extendedOn(ui)
        ui.setStoredBool(VFDLabKeys.extended, on)
        applyExtended(&st, on)
        let after: String = st.built
        if after != before && !after.isEmpty {
            st.preview = after
        }
        saveState(ctx, st)
    }

    fileprivate static func toggleKeepAwake(_ ctx: VFDContext) {
        let ping: String = labUI(ctx).string(VFDLabKeys.ping, default: PacketBuilder.wakeupPing)
        let next: Bool = !ctx.vm.keepAwakeActive
        ctx.vm.setKeepAwake(next, hex: ping)
    }

    fileprivate static func pickPing(_ ctx: VFDContext, _ picked: Int) {
        let next: String = picked == 1 ? VFDLabOptions.beaconPingHex : PacketBuilder.wakeupPing
        labUI(ctx).setString(VFDLabKeys.ping, next)
        if ctx.vm.keepAwakeActive {
            ctx.vm.setKeepAwake(true, hex: next)
        }
    }

    /// USE IN HEX FIELD (LabScreen.useBuiltHex).
    fileprivate static func useBuilt(_ ctx: VFDContext) {
        var st: VFDLabState = resolve(ctx)
        let current: String = st.built
        if current.isEmpty { return }
        st.hex = current
        st.preview = current
        ctx.store.saveLabHex(current)
        saveState(ctx, st)
    }

    /// LOAD HEX (LabBuilderPanel.loadFromHexField).
    fileprivate static func loadFromHexField(_ ctx: VFDContext) {
        var st: VFDLabState = resolve(ctx)
        let before: String = st.built
        if decodeInto(&st, st.hex, from: "hex field", extended: extendedOn(labUI(ctx))) {
            let after: String = st.built
            if after != before && !after.isEmpty {
                st.preview = after
            }
        } else {
            st.loadMsg = "Hex field is empty"
        }
        saveState(ctx, st)
    }

    /// Typing in the hex field also drives the preview (LabScreen.hexBinding).
    fileprivate static func setHexField(_ ctx: VFDContext, _ typed: String) {
        var st: VFDLabState = resolve(ctx)
        let upper: String = typed.uppercased()
        st.hex = upper
        st.preview = upper
        saveState(ctx, st)
        // The builder works on the same packet as the hex field.
        let digits: String = upper.filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }
        if digits.count >= 4 && digits.count % 2 == 0 && HexUtils.canonicalHex(digits) == digits {
            setPacket(ctx, digits, "Loaded from the hex field")
        }
    }

    fileprivate static func setLabelField(_ ctx: VFDContext, _ typed: String) {
        var st: VFDLabState = resolve(ctx)
        st.label = typed
        saveState(ctx, st)
    }

    /// LabScreen.inspectorEdited: the hex field and the store, not the preview.
    fileprivate static func inspectorEdited(_ ctx: VFDContext, _ edited: String) {
        var st: VFDLabState = resolve(ctx)
        st.hex = edited
        ctx.store.saveLabHex(edited)
        saveState(ctx, st)
        // A whole number of bytes: the builder and the preview follow the edited packet.
        let canonical: String = HexUtils.canonicalHex(edited)
        if !canonical.isEmpty && canonical.count % 2 == 0 && canonical.count == edited.count {
            setPacket(ctx, canonical)
        }
    }

    fileprivate static func stepVibration(_ ctx: VFDContext, _ delta: Int) {
        let st: VFDLabState = resolve(ctx)
        guard let vib = LabPacketTools.tailVibration(st.hex) else { return }
        let next: Int = min(max(vib + delta, 0), 15)
        inspectorEdited(ctx, LabPacketTools.withVibration(st.hex, next))
    }

    /// One byte typed over (LabByteCell): two hex digits, uppercased, anything else dropped; the
    /// whole hex is rebuilt from the grid.
    fileprivate static func editByte(_ ctx: VFDContext, _ index: Int, _ typed: String) {
        let st: VFDLabState = resolve(ctx)
        var bytes: [String] = LabPacketTools.toBytes(st.hex)
        if index < 0 || index >= bytes.count { return }
        let allowed: String = "0123456789ABCDEF"
        let digits: String = typed.uppercased().filter { (ch: Character) -> Bool in allowed.contains(ch) }
        let cleaned: String = String(digits.prefix(2))
        if cleaned == bytes[index] { return }
        bytes[index] = cleaned
        inspectorEdited(ctx, LabPacketTools.fromBytes(bytes))
    }

    fileprivate static func promptByte(_ ctx: VFDContext, _ index: Int, _ value: String, _ count: Int) {
        let title: String = "BYTE \(index + 1) OF \(count)"
        ctx.prompt(title: title, text: value, keyboard: .hex) { (typed: String) -> Void in
            VFDLabScreen.editByte(ctx, index, typed)
        }
    }

    /// The tapped anatomy block, while the packet it belongs to is still the builder's.
    fileprivate static func selectedSegment(_ ui: VFDUIState, _ built: String) -> Int? {
        if ui.string(VFDLabKeys.segmentHex) != built { return nil }
        let v: Int = ui.int(VFDLabKeys.segment, default: -1)
        return v >= 0 ? v : nil
    }

    // MARK: SEND / SAVE / TAG, presets

    fileprivate static func sendPacket(_ ctx: VFDContext) {
        let st: VFDLabState = resolve(ctx)
        ctx.store.saveLabHex(st.hex)
        ctx.store.saveLabLabel(st.label)
        let trimmed: String = st.label.trimmingCharacters(in: .whitespacesAndNewlines)
        ctx.tx.transmit(hex: st.hex, label: trimmed.isEmpty ? "Lab" : trimmed)
    }

    fileprivate static func savePreset(_ ctx: VFDContext) {
        var st: VFDLabState = resolve(ctx)
        ctx.store.saveLabHex(st.hex)
        ctx.store.saveLabLabel(st.label)
        let refusal: String? = ctx.store.saveCustomPreset(label: st.label, hex: st.hex)
        st.presetMsg = refusal ?? VFDLabCopy.savedMsg
        saveState(ctx, st)
    }

    fileprivate static func tagRaw(_ ctx: VFDContext) {
        var st: VFDLabState = resolve(ctx)
        ctx.store.saveLabHex(st.hex)
        ctx.store.saveLabLabel(st.label)
        ctx.store.applyLabLabelToMatchingRaw()
        st.presetMsg = "Raw tag updated"
        saveState(ctx, st)
    }

    fileprivate static func loadPreset(_ ctx: VFDContext, _ preset: MagicPacket) {
        var st: VFDLabState = resolve(ctx)
        st.hex = preset.hex
        st.label = preset.label
        adopt(&st, preset.hex)
        st.loadMsg = "Loaded " + preset.label
        ctx.store.saveLabHex(preset.hex)
        ctx.store.saveLabLabel(preset.label)
        saveState(ctx, st)
    }

    /// The trash button: "Delete preset?" with the label and hex, DELETE / CANCEL.
    fileprivate static func askDelete(_ ctx: VFDContext, _ preset: MagicPacket) {
        let id: Int64 = preset.id
        let label: String = preset.label.uppercased()
        var message: String = label
        if !preset.hex.isEmpty {
            message = label.isEmpty ? preset.hex : label + "\n" + preset.hex
        }
        ctx.confirm(title: "Delete preset?", message: message, confirmLabel: "DELETE", destructive: true) {
            ctx.store.deleteCustomPreset(id: id)
            var st: VFDLabState = VFDLabScreen.resolve(ctx)
            st.presetMsg = "Preset deleted"
            VFDLabScreen.saveState(ctx, st)
        }
    }

    /// HOLD on a preset: its two actions.
    fileprivate static func presetMenu(_ ctx: VFDContext, _ preset: MagicPacket) {
        let item: MagicPacket = preset
        let items: [VFDMenuItem] = [
            VFDMenuItem("LOAD IN LAB", action: { VFDLabScreen.loadPreset(ctx, item) }),
            VFDMenuItem("DELETE", destructive: true, action: { VFDLabScreen.askDelete(ctx, item) }),
        ]
        ctx.menu(title: preset.label, items: items)
    }

    // MARK: random show

    fileprivate static func intervalValue(_ ctx: VFDContext) -> Double {
        let ui: VFDUIState = labUI(ctx)
        if ui.has(VFDLabKeys.interval) {
            return ui.double(VFDLabKeys.interval, default: 3000)
        }
        return Double(ctx.tx.randomShowIntervalMs)
    }

    /// LabRandomShowSection.intervalCommitted: a new pace applies to a running show at once.
    fileprivate static func commitInterval(_ ctx: VFDContext, _ ms: Double) {
        labUI(ctx).setDouble(VFDLabKeys.interval, ms)
        if ctx.tx.randomShowEnabled {
            ctx.tx.setRandomShow(enabled: true, intervalMs: showMilliseconds(ms))
        }
    }

    fileprivate static func toggleShow(_ ctx: VFDContext) {
        let next: Bool = !ctx.tx.randomShowEnabled
        ctx.tx.setRandomShow(enabled: next, intervalMs: showMilliseconds(intervalValue(ctx)))
    }

    fileprivate static func showMilliseconds(_ value: Double) -> Int {
        if !value.isFinite { return 3000 }
        let bounded: Double = min(max(value, 0), 3_600_000)
        return Int(bounded)
    }

    /// SettingSlider.snap: the nearest multiple of step (halves up), kept inside the range.
    fileprivate static func snap(_ v: Double, _ low: Double, _ high: Double, _ step: Double) -> Double {
        if !v.isFinite { return low }
        if step <= 0 { return min(max(v, low), high) }
        let steps: Double = (v / step + 0.5).rounded(.down)
        return min(max(steps * step, low), high)
    }

    // MARK: pickers

    /// LabPalettePicker's sheet as a VFD menu: one row per option, the current one ticked and
    /// drawn as the selected row, the list opened at it; a palette option ("#15 Red") starts with
    /// a swatch of its true colour, as the sheet's rows do.
    fileprivate static func openPicker(_ ctx: VFDContext, _ title: String, _ options: [(Int, String)],
                                       _ selected: Int, _ pick: @escaping (Int) -> Void) {
        if options.isEmpty { return }
        var items: [VFDMenuItem] = []
        var current: Int? = nil
        var row: Int = 0
        for option in options {
            let id: Int = option.0
            let isCurrent: Bool = id == selected
            if isCurrent && current == nil {
                current = row
            }
            let shown: String = isCurrent ? option.1 + " ✓" : option.1
            let swatch: VFDRGB? = VFDLabOptions.swatch(option.1)
            items.append(VFDMenuItem(shown, rgb: swatch, action: { pick(id) }))
            row += 1
        }
        ctx.menu(title: title, items: items, selected: current)
    }

    // MARK: colour names with their swatches

    /// The true colours behind a classifier's colour names: each distinct palette colour that
    /// BandEffectModel reads from `hex` (a wand code's own colour when it reads none) and whose
    /// name is in `names`, in the order the names first appear there; at most five, OFF left out.
    fileprivate static func namedSwatches(_ hex: String, _ names: String) -> [VFDRGB] {
        let text: String = names.lowercased()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        let model: BandEffectModel = BandEffectModel.from(hex)
        var indices: [Int] = model.colors
        for zone in model.perLed {
            if let index = zone {
                indices.append(index)
            }
        }
        if indices.isEmpty {
            let upperHex: String = hex.uppercased()
            if upperHex.contains("CF9B") || upperHex.contains("CF0B") {
                indices.append(MagicClassifier.starlightColorIndex(hex))
            }
        }
        var found: [VFDLabNamedSwatch] = []
        var seen = Set<Int>()
        for raw in indices {
            let index: Int = raw & 0x1F
            if !seen.insert(index).inserted { continue }
            let name: String = StarlightColors.nameFor(index).lowercased()
            if name == "off" { continue }
            guard let range = text.range(of: name) else { continue }
            let pos: Int = text.distance(from: text.startIndex, to: range.lowerBound)
            found.append(VFDLabNamedSwatch(pos: pos, order: found.count, rgb: VFDColors.starlightGlow(index)))
        }
        found.sort(by: { (a: VFDLabNamedSwatch, b: VFDLabNamedSwatch) -> Bool in
            if a.pos != b.pos { return a.pos < b.pos }
            return a.order < b.order
        })
        var out: [VFDRGB] = []
        for item in found.prefix(5) {
            out.append(item.rgb)
        }
        return out
    }

    /// `swatches` as 5 x 5 true-colour squares 7 cells apart from column x0 on text row r, then
    /// `names` 4 cells after the last one, cut to end before `limit` (exclusive); without
    /// swatches (or room for them) just the names at x0. Returns the end column (as fb.text).
    @discardableResult
    fileprivate static func swatchNames(_ fb: VFDFrameBuffer, _ x0: Int, _ r: Int, _ swatches: [VFDRGB],
                                        _ names: String, _ limit: Int, _ color: UInt8) -> Int {
        var n: Int = swatches.count
        // Keep room for at least two characters of the names.
        while n > 0 && x0 + 7 * n + 2 + VFDText.width(count: 2) > limit {
            n -= 1
        }
        var x: Int = x0
        if n > 0 {
            for i in 0..<n {
                fb.fill(x0 + 7 * i, r + 1, 5, 5, fb.rgb(swatches[i]))
            }
            x = x0 + 7 * n + 2
        }
        return fb.textFit(x, r, names, limit - x, .small, color)
    }
}

/// One swatch of `namedSwatches`: where its colour's name first appears, and the colour.
private struct VFDLabNamedSwatch {
    let pos: Int
    let order: Int
    let rgb: VFDRGB
}

// MARK: - Segment editor (tap an anatomy block)

/// Rows of a field's menu and which of them is the current value (an index into `items`).
private struct VFDLabMenuRows {
    let items: [VFDMenuItem]
    let current: Int?
}

extension VFDLabScreen {
    /// A tapped anatomy block: select it, then open its editor menu on the packet as it is now;
    /// a block nothing can change (located nowhere, or the company ID with no framing to add)
    /// opens its explanation instead. LabSegmentEditor.segment scans the catalogues, so it runs
    /// here, never while drawing.
    fileprivate static func openSegment(_ ctx: VFDContext, _ index: Int, _ built: String) {
        let ui: VFDUIState = labUI(ctx)
        ui.setString(VFDLabKeys.segmentHex, built)
        ui.setInt(VFDLabKeys.segment, index)
        ui.setBool(VFDLabKeys.segmentAbout, false)
        clearFieldAbout(ui)
        let base: String = HexUtils.canonicalHex(built)
        guard let seg = editable(ctx, base, index) else { return }
        if seg.fields.isEmpty && seg.actions.isEmpty && !seg.manual.allowed {
            ui.setBool(VFDLabKeys.segmentAbout, true)
            return
        }
        segmentMenu(ctx, seg, base)
    }

    fileprivate static func editable(_ ctx: VFDContext, _ base: String,
                                     _ index: Int) -> LabSegmentEditor.EditableSegment? {
        let extended: Bool = extendedOn(labUI(ctx))
        let serial: String = ctx.store.getStarlightSerial()
        return LabSegmentEditor.segment(base, index: index, extended: extended, savedSerial: serial)
    }

    /// × on the block's box: nothing selected, the explanation folded.
    fileprivate static func closeSegment(_ ui: VFDUIState) {
        ui.setInt(VFDLabKeys.segment, -1)
        ui.setBool(VFDLabKeys.segmentAbout, false)
        clearFieldAbout(ui)
    }

    fileprivate static func clearFieldAbout(_ ui: VFDUIState) {
        if ui.has(VFDLabKeys.segmentFieldTitle) {
            ui.remove(VFDLabKeys.segmentFieldTitle)
        }
        if ui.has(VFDLabKeys.segmentFieldAbout) {
            ui.remove(VFDLabKeys.segmentFieldAbout)
        }
    }

    /// ABOUT THIS BLOCK / ABOUT THIS FIELD: unfold the box under the chips (with the field's own
    /// explanation when one is given).
    fileprivate static func showAbout(_ ctx: VFDContext, _ field: LabSegmentEditor.Field?) {
        let ui: VFDUIState = labUI(ctx)
        if let f = field {
            ui.setString(VFDLabKeys.segmentFieldTitle, f.title)
            ui.setString(VFDLabKeys.segmentFieldAbout, f.about)
        } else {
            clearFieldAbout(ui)
        }
        ui.setBool(VFDLabKeys.segmentAbout, true)
    }

    /// The block's menu: what it holds now; its values (one field) or one row per field (several);
    /// the packet-level actions; MANUAL HEX; ABOUT THIS BLOCK. Opened at the current value.
    fileprivate static func segmentMenu(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                        _ base: String) {
        let title: String = seg.segment.title
        let index: Int = seg.index
        var items: [VFDMenuItem] = []
        var selected: Int? = nil
        let only: LabSegmentEditor.Field? = seg.fields.count == 1 ? seg.fields.first : nil
        let nowCaption: String = only?.caption ?? ""
        items.append(nowItem(ctx, seg.segment.hex, nowCaption))
        if let field = only {
            let rows: VFDLabMenuRows = fieldRows(ctx, seg, field, base)
            if let cur = rows.current {
                selected = items.count + cur
            }
            items.append(contentsOf: rows.items)
        } else {
            for field in seg.fields {
                items.append(fieldItem(ctx, seg, field, base))
            }
        }
        for step in seg.actions {
            let after: String = step.hex
            let label: String = menuLabel(ctx, step.label, "")
            items.append(VFDMenuItem(label, destructive: step.destructive, action: {
                VFDLabScreen.applySegmentEdit(ctx, after, title, index, base)
            }))
        }
        if seg.manual.allowed {
            let rule: LabSegmentEditor.ManualRule = seg.manual
            let words: String = sizeWords(rule.minBytes, rule.maxBytes)
            items.append(VFDMenuItem(menuLabel(ctx, "MANUAL HEX… (" + words + ")", ""), action: {
                let now: String = VFDLabScreen.manualCurrent(base, rule)
                VFDLabScreen.promptManual(ctx, seg, nil, base, now)
            }))
        }
        items.append(VFDMenuItem("ABOUT THIS BLOCK", action: {
            VFDLabScreen.showAbout(ctx, only)
        }))
        ctx.menu(title: VFDW.upper(title), items: items, selected: selected)
    }

    /// One field's menu: what it holds now, its values (the timing byte's bit controls first),
    /// MANUAL HEX sized to the field, ABOUT THIS FIELD, ← BACK to the block's menu.
    fileprivate static func fieldMenu(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                      _ field: LabSegmentEditor.Field, _ base: String) {
        let index: Int = seg.index
        var items: [VFDMenuItem] = []
        var selected: Int? = nil
        items.append(nowItem(ctx, HexUtils.bytesToHex(field.current), field.caption))
        let rows: VFDLabMenuRows = fieldRows(ctx, seg, field, base)
        if let cur = rows.current {
            selected = items.count + cur
        }
        items.append(contentsOf: rows.items)
        let words: String = field.lengthByteOffset == nil ? sizeWords(field.count, field.count) : sizeWords(0, 255)
        items.append(VFDMenuItem(menuLabel(ctx, "MANUAL HEX… (" + words + ")", ""), action: {
            let now: String = HexUtils.bytesToHex(field.current)
            VFDLabScreen.promptManual(ctx, seg, field, base, now)
        }))
        items.append(VFDMenuItem("ABOUT THIS FIELD", action: {
            VFDLabScreen.showAbout(ctx, field)
        }))
        items.append(VFDMenuItem("← BACK", action: {
            VFDLabScreen.reopenSegment(ctx, index)
        }))
        let title: String = seg.segment.title + " · " + field.title
        ctx.menu(title: VFDW.upper(title), items: items, selected: selected)
    }

    /// A field's value rows: the timing byte's bit controls, then its options (a colour with its
    /// true-colour swatch, the current one ticked); a 6-bit RGB channel gets level rows instead.
    fileprivate static func fieldRows(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                      _ field: LabSegmentEditor.Field, _ base: String) -> VFDLabMenuRows {
        if field.kind == LabSegmentEditor.FieldKind.rgbChannel {
            return rgbRows(ctx, seg, field, base)
        }
        let title: String = seg.segment.title
        let index: Int = seg.index
        var items: [VFDMenuItem] = []
        var current: Int? = nil
        if field.kind == LabSegmentEditor.FieldKind.timing {
            items.append(contentsOf: timingRows(ctx, seg, field, base))
        }
        for option in field.options {
            let isCurrent: Bool = LabSegmentEditor.isCurrent(base, field: field, option: option)
            if isCurrent && current == nil {
                current = items.count
            }
            var swatch: VFDRGB? = nil
            if let p = option.palette {
                swatch = VFDColors.starlightGlow(p)
            }
            let tick: String = isCurrent ? " ✓" : ""
            let label: String = menuLabel(ctx, compactCaption(option.label), tick, swatch: swatch != nil)
            let picked: LabSegmentEditor.Option = option
            items.append(VFDMenuItem(label, rgb: swatch, action: {
                let edited: String? = LabSegmentEditor.applying(base, field: field, option: picked)
                VFDLabScreen.applySegmentEdit(ctx, edited, title, index, base)
            }))
        }
        return VFDLabMenuRows(items: items, current: current)
    }

    /// A block's menu row for one of its fields: "TITLE: HEX · CAPTION →" (a colour with its
    /// swatch), opening the field's menu.
    fileprivate static func fieldItem(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                      _ field: LabSegmentEditor.Field, _ base: String) -> VFDMenuItem {
        let hex: String = HexUtils.bytesToHex(field.current)
        let caption: String = compactCaption(field.caption)
        var head: String = field.title + ": " + hex + " · " + caption
        if field.count > 3 || hex.isEmpty {
            head = field.title + ": " + caption
        } else if caption.isEmpty || caption == hex {
            head = field.title + ": " + hex
        }
        var swatch: VFDRGB? = nil
        let isPalette: Bool = field.kind == LabSegmentEditor.FieldKind.color
        let isWand: Bool = field.kind == LabSegmentEditor.FieldKind.wandColor
        let colour: Bool = isPalette || isWand
        if colour, let b = field.current.first {
            swatch = VFDColors.starlightGlow(Int(b) & 0x1F)
        }
        let label: String = menuLabel(ctx, head, " →", swatch: swatch != nil)
        return VFDMenuItem(label, rgb: swatch, action: {
            VFDLabScreen.fieldMenu(ctx, seg, field, base)
        })
    }

    /// The disabled first row: "NOW <hex> · <caption>".
    fileprivate static func nowItem(_ ctx: VFDContext, _ hex: String, _ caption: String) -> VFDMenuItem {
        let shown: String = hex.isEmpty ? "—" : hex
        let words: String = compactCaption(caption)
        var head: String = "NOW " + shown
        if !words.isEmpty && words != hex {
            head += " · " + words
        }
        return VFDMenuItem(menuLabel(ctx, head, ""), enabled: false, action: {})
    }

    /// The timing byte's bit controls: ALWAYS ON and UNIT flip one bit; FADE (0–3 s) and COUNT
    /// (0–15) open a list. Each change applies at once and reopens the field's menu.
    fileprivate static func timingRows(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                       _ field: LabSegmentEditor.Field, _ base: String) -> [VFDMenuItem] {
        let b: Int = firstByte(field)
        let p: (alwaysOn: Bool, longUnit: Bool, fadeSeconds: Int, count: Int) = LabSegmentEditor.timingParts(b)
        let flipAlways: Int = LabSegmentEditor.timingByte(alwaysOn: !p.alwaysOn, longUnit: p.longUnit,
                                                         fadeSeconds: p.fadeSeconds, count: p.count)
        let flipUnit: Int = LabSegmentEditor.timingByte(alwaysOn: p.alwaysOn, longUnit: !p.longUnit,
                                                       fadeSeconds: p.fadeSeconds, count: p.count)
        let alwaysText: String = p.alwaysOn ? "ALWAYS ON: ON → OFF" : "ALWAYS ON: OFF → ON"
        let unitText: String = p.longUnit ? "UNIT: ×3.1 S → ×1.5 S" : "UNIT: ×1.5 S → ×3.1 S"
        var items: [VFDMenuItem] = []
        items.append(VFDMenuItem(alwaysText, action: {
            VFDLabScreen.composeTiming(ctx, seg, field, base, flipAlways)
        }))
        items.append(VFDMenuItem(unitText, action: {
            VFDLabScreen.composeTiming(ctx, seg, field, base, flipUnit)
        }))
        items.append(VFDMenuItem("FADE: \(p.fadeSeconds) S →", action: {
            VFDLabScreen.timingPartMenu(ctx, seg, field, base, fade: true)
        }))
        items.append(VFDMenuItem("COUNT: \(p.count) →", action: {
            VFDLabScreen.timingPartMenu(ctx, seg, field, base, fade: false)
        }))
        return items
    }

    /// FADE (0–3 s) or COUNT (0–15) of the timing byte, the other bits kept.
    fileprivate static func timingPartMenu(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                           _ field: LabSegmentEditor.Field, _ base: String, fade: Bool) {
        let p: (alwaysOn: Bool, longUnit: Bool, fadeSeconds: Int, count: Int) = LabSegmentEditor.timingParts(firstByte(field))
        let top: Int = fade ? 3 : 15
        var items: [VFDMenuItem] = []
        var selected: Int? = nil
        for v in 0...top {
            let byte: Int
            let isCurrent: Bool
            let name: String
            if fade {
                byte = LabSegmentEditor.timingByte(alwaysOn: p.alwaysOn, longUnit: p.longUnit,
                                                   fadeSeconds: v, count: p.count)
                isCurrent = v == p.fadeSeconds
                name = "FADE \(v) S"
            } else {
                byte = LabSegmentEditor.timingByte(alwaysOn: p.alwaysOn, longUnit: p.longUnit,
                                                   fadeSeconds: p.fadeSeconds, count: v)
                isCurrent = v == p.count
                name = "COUNT \(v)"
            }
            if isCurrent {
                selected = items.count
            }
            let caption: String = compactCaption(DisneyTlv.timingCaption(byte))
            let head: String = name + " · " + DisneyTlv.hex2(byte) + " · " + caption
            let label: String = menuLabel(ctx, head, isCurrent ? " ✓" : "")
            items.append(VFDMenuItem(label, action: {
                VFDLabScreen.composeTiming(ctx, seg, field, base, byte)
            }))
        }
        items.append(VFDMenuItem("← BACK", action: {
            VFDLabScreen.fieldMenu(ctx, seg, field, base)
        }))
        let title: String = seg.segment.title + " · " + (fade ? "Fade-out" : "Count")
        ctx.menu(title: VFDW.upper(title), items: items, selected: selected)
    }

    /// One composed timing byte: applied, then the timing menu again on the new packet so the
    /// next bit can be set.
    fileprivate static func composeTiming(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                          _ field: LabSegmentEditor.Field, _ base: String, _ byte: Int) {
        let bytes: [UInt8] = [UInt8(byte & 0xFF)]
        let edited: String? = LabSegmentEditor.replacing(base, offset: field.offset, count: 1, with: bytes,
                                                         lengthByteOffset: nil)
        applySegmentEdit(ctx, edited, seg.segment.title, seg.index, base)
        reopenField(ctx, seg.index, field)
    }

    /// A 6-bit RGB channel (byte = level × 2): levels 0, 8 … 56, 63, each with a swatch of the
    /// colour it makes with the other two channels; then MANUAL VALUE.
    fileprivate static func rgbRows(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                    _ field: LabSegmentEditor.Field, _ base: String) -> VFDLabMenuRows {
        let title: String = seg.segment.title
        let index: Int = seg.index
        let level: Int = channelLevel(field)
        var levels: [Int] = []
        var position: Int = -1
        for f in seg.fields where f.kind == LabSegmentEditor.FieldKind.rgbChannel {
            if f.offset == field.offset {
                position = levels.count
            }
            levels.append(channelLevel(f))
        }
        let steps: [Int] = [0, 8, 16, 24, 32, 40, 48, 56, 63]
        var items: [VFDMenuItem] = []
        var current: Int? = nil
        for v in steps {
            let byte: UInt8 = UInt8((v << 1) & 0xFE)
            let isCurrent: Bool = v == level
            if isCurrent && current == nil {
                current = items.count
            }
            var swatch: VFDRGB? = nil
            if levels.count == 3 && position >= 0 && position < 3 {
                var mix: [Int] = levels
                mix[position] = v
                swatch = VFDRGB(mix[0] * 255 / 63, mix[1] * 255 / 63, mix[2] * 255 / 63)
            }
            let head: String = "\(v) of 63 · " + DisneyTlv.hex2(Int(byte))
            let label: String = menuLabel(ctx, head, isCurrent ? " ✓" : "", swatch: swatch != nil)
            items.append(VFDMenuItem(label, rgb: swatch, action: {
                let edited: String? = LabSegmentEditor.replacing(base, offset: field.offset, count: 1, with: [byte],
                                                                 lengthByteOffset: nil)
                VFDLabScreen.applySegmentEdit(ctx, edited, title, index, base)
            }))
        }
        items.append(VFDMenuItem("MANUAL VALUE (0–63)…", action: {
            VFDLabScreen.promptLevel(ctx, seg, field, base, String(level))
        }))
        return VFDLabMenuRows(items: items, current: current)
    }

    /// MANUAL VALUE: a channel level typed as a number 0–63.
    fileprivate static func promptLevel(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                        _ field: LabSegmentEditor.Field, _ base: String, _ text: String) {
        let title: String = seg.segment.title
        let index: Int = seg.index
        let message: String = "0–63. The byte sent is the value × 2. Now \(channelLevel(field))."
        ctx.prompt(title: "MANUAL VALUE · " + VFDW.upper(field.title), message: message, text: text,
                   keyboard: .number) { (typed: String) -> Void in
            let trimmed: String = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let v = Int(trimmed), v >= 0, v <= 63 else {
                ctx.confirm(title: "NOT APPLIED", message: "Type a whole number from 0 to 63.",
                            confirmLabel: "TRY AGAIN") {
                    VFDLabScreen.promptLevel(ctx, seg, field, base, typed)
                }
                return
            }
            let bytes: [UInt8] = [UInt8((v << 1) & 0xFE)]
            let edited: String? = LabSegmentEditor.replacing(base, offset: field.offset, count: 1, with: bytes,
                                                             lengthByteOffset: nil)
            VFDLabScreen.applySegmentEdit(ctx, edited, title, index, base)
        }
    }

    /// MANUAL HEX for the whole block (field nil) or one field, checked by LabSegmentEditor: the
    /// right size, the chain still whole. A refusal says why and offers the prompt again with
    /// what was typed.
    fileprivate static func promptManual(_ ctx: VFDContext, _ seg: LabSegmentEditor.EditableSegment,
                                         _ field: LabSegmentEditor.Field?, _ base: String, _ text: String) {
        let title: String = seg.segment.title
        let index: Int = seg.index
        var name: String = title
        var hint: String = seg.manual.hint
        var now: String = manualCurrent(base, seg.manual)
        if let f = field {
            name = title + " · " + f.title
            hint = fieldHint(f)
            now = HexUtils.bytesToHex(f.current)
        }
        let message: String = hint + ". Now " + (now.isEmpty ? "empty" : now) + "."
        ctx.prompt(title: "MANUAL HEX · " + VFDW.upper(name), message: message, text: text,
                   keyboard: .hex) { (typed: String) -> Void in
            let result: LabSegmentEditor.ManualResult
            if let f = field {
                result = LabSegmentEditor.applyingManual(base, field: f, typed: typed)
            } else {
                result = LabSegmentEditor.applyingManual(base, segment: seg, typed: typed)
            }
            switch result {
            case .applied(let edited):
                VFDLabScreen.applySegmentEdit(ctx, edited, title, index, base)
            case .invalid(let why):
                ctx.confirm(title: "NOT APPLIED", message: why, confirmLabel: "TRY AGAIN") {
                    VFDLabScreen.promptManual(ctx, seg, field, base, typed)
                }
            }
        }
    }

    /// The bytes a block's MANUAL HEX replaces, as they are in `base` (a record value as long as
    /// its length byte says).
    fileprivate static func manualCurrent(_ base: String, _ rule: LabSegmentEditor.ManualRule) -> String {
        let b: [UInt8] = HexUtils.hexToBytes(base)
        var n: Int = rule.maxBytes
        if let lo = rule.lengthByteOffset {
            if lo < 0 || lo >= b.count { return "" }
            n = Int(b[lo])
        }
        let start: Int = rule.offset
        if start < 0 || start > b.count || n <= 0 { return "" }
        let end: Int = min(b.count, start + n)
        return HexUtils.bytesToHex(Array(b[start..<end]))
    }

    fileprivate static func fieldHint(_ field: LabSegmentEditor.Field) -> String {
        if field.lengthByteOffset != nil { return "0–255 bytes; the length byte follows" }
        if field.count == 1 { return "1 byte (2 hex digits)" }
        return "\(field.count) bytes (\(field.count * 2) hex digits)"
    }

    /// "1 BYTE", "3 BYTES", "0–255 BYTES".
    fileprivate static func sizeWords(_ minBytes: Int, _ maxBytes: Int) -> String {
        if minBytes != maxBytes { return "\(minBytes)–\(maxBytes) BYTES" }
        return minBytes == 1 ? "1 BYTE" : "\(minBytes) BYTES"
    }

    fileprivate static func firstByte(_ field: LabSegmentEditor.Field) -> Int {
        guard let b = field.current.first else { return 0 }
        return Int(b)
    }

    /// A 6-bit RGB channel's level (the byte is the level shifted left one bit).
    fileprivate static func channelLevel(_ field: LabSegmentEditor.Field) -> Int {
        return (firstByte(field) >> 1) & 0x3F
    }

    /// Timing captions in menu rows: "on for ~21 s, 2 s fade-out" -> "~21 s, 2 s fade".
    fileprivate static func compactCaption(_ s: String) -> String {
        let shorter: String = s.replacingOccurrences(of: "on for ~", with: "~")
        return shorter.replacingOccurrences(of: " fade-out", with: " fade")
    }

    /// A menu label in capitals that keeps `tail` (" →", " ✓") when the row is too narrow for all
    /// of it: the head is cut with "…" instead. `swatch`: the row starts with a colour swatch.
    /// Widths follow the menu's rows (VFDW.panelInner, VFDW.button, the swatch row's label).
    fileprivate static func menuLabel(_ ctx: VFDContext, _ head: String, _ tail: String,
                                      swatch: Bool = false) -> String {
        let inner: Int = ctx.L.width - 8
        let room: Int = swatch ? inner - 5 - 2 * VFDW.adv : inner - 4
        let upperHead: String = VFDW.upper(head)
        let whole: String = upperHead + tail
        if VFDText.width(whole) <= room { return whole }
        let headRoom: Int = room - VFDText.width(tail) - 1
        return VFDText.fit(upperHead, max(0, headRoom)) + tail
    }

    /// ← BACK: the block's menu again, on the builder's packet as it is now.
    fileprivate static func reopenSegment(_ ctx: VFDContext, _ index: Int) {
        let base: String = HexUtils.canonicalHex(resolve(ctx).built)
        if base.isEmpty { return }
        guard let seg = editable(ctx, base, index) else { return }
        segmentMenu(ctx, seg, base)
    }

    /// The field's menu again after an edit, found by kind and position in the new packet.
    fileprivate static func reopenField(_ ctx: VFDContext, _ index: Int, _ field: LabSegmentEditor.Field) {
        let base: String = HexUtils.canonicalHex(resolve(ctx).built)
        if base.isEmpty { return }
        guard let seg = editable(ctx, base, index) else { return }
        for f in seg.fields where f.kind == field.kind && f.offset == field.offset {
            fieldMenu(ctx, seg, f, base)
            return
        }
    }

    /// A block edit (LabBuilderPanel.applySegmentEdit): the builder takes the edited packet as its
    /// own state (Raw Hex, byte-for-byte, when no builder type makes it), and the usual change
    /// path puts it in the preview, the hex field and the store. Ignored when the builder's packet
    /// is no longer the one the menu was opened on. The block stays selected while the anatomy
    /// keeps its shape; UNDO EDIT remembers the packet before.
    fileprivate static func applySegmentEdit(_ ctx: VFDContext, _ edited: String?, _ title: String, _ index: Int,
                                             _ base: String) {
        guard let next = edited else { return }
        let target: String = HexUtils.canonicalHex(next)
        if target == base || target.isEmpty { return }
        let ui: VFDUIState = labUI(ctx)
        let current: String = HexUtils.canonicalHex(resolve(ctx).built)
        if current != base { return }
        guard let decoded = LabSegmentEditor.builderState(target, extended: extendedOn(ui)) else { return }
        let oldSegments: [DisneyTlv.Segment] = DisneyTlv.anatomy(base)
        let oldCount: Int = oldSegments.count
        // The block's title in the edited packet ("Tail · buzz 3" after picking B3 on "Tail · no
        // buzz"), or the old one when the edit changed the block layout.
        var shown: String = title
        let newSegments: [DisneyTlv.Segment] = DisneyTlv.anatomy(target)
        if newSegments.count == oldCount && index >= 0 && index < oldCount
            && newSegments[index].kind == oldSegments[index].kind {
            shown = newSegments[index].title
        }
        let named: String = shown
        userEdit(ctx) { (s: inout VFDLabState) -> Void in
            let before: LabPacketBuilder.LabPacketType = s.type
            VFDLabScreen.applyDecoded(&s, decoded)
            s.ledMask = 7
            if decoded.type == before {
                s.loadMsg = "Edited " + named
            } else {
                s.loadMsg = "Edited " + named + " — builder now " + decoded.type.label + " (keeps every byte)"
            }
        }
        let after: String = resolve(ctx).built
        ui.setString(VFDLabKeys.segmentUndo, base)
        ui.setString(VFDLabKeys.segmentUndoTo, after)
        reselect(ui, index, after, oldCount)
    }

    /// UNDO EDIT: the packet before the last block edit, back in the builder the same way.
    fileprivate static func undoSegmentEdit(_ ctx: VFDContext) {
        let ui: VFDUIState = labUI(ctx)
        let previous: String = ui.string(VFDLabKeys.segmentUndo)
        let edited: String = ui.string(VFDLabKeys.segmentUndoTo)
        ui.remove(VFDLabKeys.segmentUndo)
        ui.remove(VFDLabKeys.segmentUndoTo)
        let current: String = resolve(ctx).built
        if previous.isEmpty || current.isEmpty || current != edited { return }
        guard let decoded = LabSegmentEditor.builderState(previous, extended: extendedOn(ui)) else { return }
        let selected: Int? = selectedSegment(ui, current)
        let oldCount: Int = DisneyTlv.anatomy(current).count
        userEdit(ctx) { (s: inout VFDLabState) -> Void in
            VFDLabScreen.applyDecoded(&s, decoded)
            s.ledMask = 7
            s.loadMsg = "Undid the last block edit"
        }
        let after: String = resolve(ctx).built
        if let index = selected {
            reselect(ui, index, after, oldCount)
        }
    }

    /// Keep block `index` selected on the new packet when its anatomy has as many blocks as
    /// before; otherwise nothing is selected.
    fileprivate static func reselect(_ ui: VFDUIState, _ index: Int, _ after: String, _ oldCount: Int) {
        clearFieldAbout(ui)
        ui.setString(VFDLabKeys.segmentHex, after)
        if !after.isEmpty && DisneyTlv.anatomy(after).count == oldCount {
            ui.setInt(VFDLabKeys.segment, index)
        } else {
            ui.setInt(VFDLabKeys.segment, -1)
            ui.setBool(VFDLabKeys.segmentAbout, false)
        }
    }
}

// MARK: - Model

extension VFDLabScreen {
    fileprivate static func makeModel(_ ctx: VFDContext) -> VFDLabModel {
        let ui: VFDUIState = labUI(ctx)
        let st: VFDLabState = resolve(ctx)
        let built: String = st.built
        let segments: [DisneyTlv.Segment] = built.isEmpty ? [] : DisneyTlv.anatomy(built)
        let selected: Int? = selectedSegment(ui, built)
        var about: LabSegmentEditor.About? = nil
        if let sel = selected, sel < segments.count {
            about = LabSegmentEditor.about(built, index: sel)
        }
        let undoTo: String = ui.string(VFDLabKeys.segmentUndoTo)
        let undoAvailable: Bool = ui.has(VFDLabKeys.segmentUndo) && !undoTo.isEmpty && undoTo == built
        let classified: ClassifiedPacket? = MagicClassifier.classify(HexUtils.canonicalHex(st.hex))
        let intervalDragging: Bool = ui.bool(VFDLabKeys.intervalDrag)
        let interval: Double = intervalValue(ctx)
        return VFDLabModel(
            ui: ui,
            state: st,
            built: built,
            extended: extendedOn(ui),
            summary: LabPacketSummary(built),
            segments: segments,
            selectedSegment: selected,
            segmentAbout: about,
            aboutOpen: ui.bool(VFDLabKeys.segmentAbout),
            fieldAboutTitle: ui.string(VFDLabKeys.segmentFieldTitle),
            fieldAbout: ui.string(VFDLabKeys.segmentFieldAbout),
            undoAvailable: undoAvailable,
            classified: classified,
            bytes: LabPacketTools.toBytes(st.hex),
            reject: HexUtils.legacyAdvertiseRejectReason(st.hex),
            presets: sortedPresets(ctx.store),
            pingHex: ui.string(VFDLabKeys.ping, default: PacketBuilder.wakeupPing),
            inspectorOpen: ui.bool(VFDLabKeys.inspector),
            themesCollapsed: ui.storedBool(VFDLabKeys.themesCollapsed, default: true),
            intervalMs: interval,
            intervalDragging: intervalDragging,
            intervalDraft: ui.double(VFDLabKeys.intervalDraft, default: interval),
            token: ui.string(VFDLabKeys.token)
        )
    }

    /// The user presets by label, ignoring case; equal labels keep the library's order. The Lab
    /// draws twice per frame at 30 fps while its preview animates, so the order is sorted again
    /// only when the presets differ from the last ones sorted (a memo; nothing is redrawn).
    fileprivate static func sortedPresets(_ store: MagicStore) -> [MagicPacket] {
        let list: [MagicPacket] = store.customPresets
        let memo: VFDLabPresetOrder = VFDLabPresetOrder.shared
        if memo.valid && memo.source == list {
            return memo.sorted
        }
        let lowered: [String] = list.map { (packet: MagicPacket) -> String in packet.label.lowercased() }
        let order: [Int] = Array(list.indices).sorted { (a: Int, b: Int) -> Bool in
            let left: String = lowered[a]
            let right: String = lowered[b]
            if left != right {
                return left.utf16.lexicographicallyPrecedes(right.utf16)
            }
            return a < b
        }
        let sorted: [MagicPacket] = order.map { (index: Int) -> MagicPacket in list[index] }
        memo.source = list
        memo.sorted = sorted
        memo.valid = true
        return sorted
    }
}

/// The last `sortedPresets` result and the presets it was sorted from.
@MainActor
private final class VFDLabPresetOrder {
    static let shared: VFDLabPresetOrder = VFDLabPresetOrder()

    var source: [MagicPacket] = []
    var sorted: [MagicPacket] = []
    var valid: Bool = false

    init() {}
}

// MARK: - Pinned band preview

extension VFDLabScreen {
    /// BandPreviewView: the face on the left with its LEDs in true colour at ctx.time, the text
    /// column beside it (the shorter of the two centred on the other), then the divider. Returns
    /// the divider row.
    fileprivate static func bandPreview(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ c: Int, _ y: Int, _ w: Int,
                                        _ hex: String) -> Int {
        let model: BandEffectModel = BandEffectModel.from(hex)
        let face: Int = VFDLabGeo.face
        let tx: Int = c + face + 8
        let tw: Int = c + w - tx
        let canonical: String = HexUtils.canonicalHex(hex).uppercased()
        let hasEffect: Bool = BandComposer.locate(canonical) != nil
        let lines: [VFDLabLine] = hasEffect ? composerPreviewLines(canonical, tw, ctx.time)
                                            : previewLines(model, tw, ctx.time)
        let textH: Int = (lines.count - 1) * VFDW.line + 7
        let top: Int = y + 1
        let faceTop: Int = top + max(0, VFDMath.floorDiv(textH - face, 2))
        let textTop: Int = top + max(0, VFDMath.floorDiv(face - textH, 2))
        bandFace(fb, c, faceTop, hex, ctx.time)
        // Tapping the band display sends the Lab's packet.
        VFDW.tap(fb, c, faceTop, face, face, "preview:send", action: {
            VFDLabScreen.sendPacket(ctx)
        }, long: {
            // Press and hold the band: start the packet over.
            ctx.confirm(title: "RESET THE PACKET?", message: "Back to the first starting look. UNDO brings this one back.",
                        confirmLabel: "RESET", destructive: true) {
                if let first = BandBlocks.looks.first {
                    VFDLabScreen.setPacket(ctx, first.hex, "Packet reset — UNDO brings the old one back")
                }
            }
        })
        // The band's frames play, fade and loop, so any packet with an effect keeps redrawing.
        if (!hasEffect && animates(model)) || BandFrameGenerator.timeline(fromHex: hex) != nil
            || (hasEffect && BandComposer.buzz(canonical) > 0) {
            fb.wantsAnimation = true
        }
        var r: Int = textTop
        for line in lines {
            if line.isLegend {
                drawLegend(fb, line.legend, tx, r, tw)
            } else {
                fb.textFit(tx, r, line.text, tw, .small, line.color)
            }
            r += VFDW.line
        }
        let bottom: Int = top + max(textH, face)
        let div: Int = bottom + 3
        fb.hline(c, div, w, VFDInk.dim)
        return div
    }

    /// BandPreviewView's text column (non-compact) plus the colour legend.
    fileprivate static func previewLines(_ model: BandEffectModel, _ tw: Int, _ time: Double) -> [VFDLabLine] {
        var out: [VFDLabLine] = []
        out.append(VFDLabLine(text: "BAND PREVIEW", color: VFDInk.dim, legend: [], isLegend: false))
        let none: Bool = model.kind == BandEffectModel.Kind.none
        if none {
            out.append(VFDLabLine(text: "NO EFFECT", color: VFDInk.dim, legend: [], isLegend: false))
        } else {
            let kind: String = BandLedAnimation.kindName(model.kind)
            out.append(VFDLabLine(text: kind, color: VFDInk.highlight, legend: [], isLegend: false))
        }
        let suffix: String = model.approximate ? " · APPROX." : ""
        let noteText: String = VFDW.upper(model.note) + suffix
        let noteColor: UInt8 = model.approximate ? VFDInk.text : VFDInk.dim
        for ln in VFDLabText.wrapLines(noteText, tw, maxLines: 2) {
            out.append(VFDLabLine(text: ln, color: noteColor, legend: [], isLegend: false))
        }
        if model.durationMs > 0 || model.alwaysOn {
            var dur: String = "ALWAYS ON"
            if !model.alwaysOn {
                dur = "~" + String(model.durationMs / 1000) + "S"
                if model.fadeMs > 0 {
                    dur += " · " + String(model.fadeMs / 1000) + "S FADE"
                }
            }
            out.append(VFDLabLine(text: dur, color: VFDInk.dim, legend: [], isLegend: false))
        }
        if model.buzz > 0 {
            var name: String = "#" + String(model.buzz)
            for pattern in LabPacketBuilder.vibrationPatterns where pattern.id == model.buzz {
                name = pattern.label
                break
            }
            let on: Bool = VFDColors.buzzOn(time)
            let text: String = "BUZZ · " + VFDW.upper(name)
            out.append(VFDLabLine(text: text, color: on ? VFDInk.highlight : VFDInk.dim, legend: [], isLegend: false))
        }
        if !none && model.kind != BandEffectModel.Kind.ping {
            let items: [VFDLabLegend] = legend(model)
            if !items.isEmpty {
                out.append(VFDLabLine(text: "", color: VFDInk.text, legend: items, isLegend: true))
            }
        }
        return out
    }

    /// Whether the preview changes over time (BandLedAnimation moves the LEDs, or BUZZ blinks).
    fileprivate static func animates(_ model: BandEffectModel) -> Bool {
        if model.buzz > 0 { return true }
        switch model.kind {
        case .none, .ping, .dual:
            return false
        case .rainbow:
            let full: Bool = model.perLed.allSatisfy({ (v: Int?) -> Bool in v != nil })
            return model.note.contains("cycle") && full
        default:
            return true
        }
    }

    /// The band's square face (dim, rounded corners) with its five round LED zones in their true
    /// colour at `time`; an off zone is a dotted dim ring.
    fileprivate static func bandFace(_ fb: VFDFrameBuffer, _ x: Int, _ y: Int, _ hex: String,
                                     _ time: Double) {
        let face: Int = VFDLabGeo.face
        let e: Int = face - 1
        fb.hline(x + 4, y, face - 8, VFDInk.dim)
        fb.hline(x + 4, y + e, face - 8, VFDInk.dim)
        fb.vline(x, y + 4, face - 8, VFDInk.dim)
        fb.vline(x + e, y + 4, face - 8, VFDInk.dim)
        let corners: [(Int, Int)] = [(2, 1), (3, 1), (1, 2), (1, 3)]
        for corner in corners {
            let dx: Int = corner.0
            let dy: Int = corner.1
            fb.set(x + dx, y + dy, VFDInk.dim)
            fb.set(x + e - dx, y + dy, VFDInk.dim)
            fb.set(x + dx, y + e - dy, VFDInk.dim)
            fb.set(x + e - dx, y + e - dy, VFDInk.dim)
        }
        let size: Int = VFDLabGeo.led
        let leds: [VFDRGB?] = VFDColors.bandLEDs(hex: hex, time: time)
        // A diffused style (SETTINGS → BAND PREVIEW) paints the whole face; dots are drawn below.
        if VFDBandFace.draw(fb, x, y, leds, VFDBandFace.style) { return }
        var z: Int = 0
        for spot in VFDLabGeo.zoneSpot {
            let lx: Int = x + VFDLabGeo.ledAt[spot.c]
            let ly: Int = y + VFDLabGeo.ledAt[spot.r]
            if z < leds.count, let rgb = leds[z] {
                VFDW.led(fb, lx, ly, 0, size: size, fill: rgb)
            } else {
                VFDW.led(fb, lx, ly, nil, size: size)
            }
            z += 1
        }
    }

    /// The colour names of Z1..Z5 (palette names, first-appearance order) with their true colour,
    /// then OFF when a zone is unlit. A custom RGB effect names its #RRGGBB.
    fileprivate static func legend(_ model: BandEffectModel) -> [VFDLabLegend] {
        if model.kind == BandEffectModel.Kind.rgb {
            let v: Int = model.rgb ?? 0x9E9E9E
            let rgb: VFDRGB = VFDColors.rgb(packed: v)
            return [VFDLabLegend(rgb: rgb, name: rgb.hex)]
        }
        var out: [VFDLabLegend] = []
        var seen: Set<String> = []
        var anyOff: Bool = false
        for z in 0..<5 {
            let index: Int? = z < model.perLed.count ? model.perLed[z] : nil
            guard let idx = index else {
                anyOff = true
                continue
            }
            let name: String = StarlightColors.nameFor(idx)
            if name.lowercased() == "off" {
                anyOff = true
                continue
            }
            let key: String = VFDW.upper(name)
            if seen.contains(key) { continue }
            seen.insert(key)
            out.append(VFDLabLegend(rgb: VFDColors.starlightGlow(idx), name: key))
        }
        if anyOff {
            out.append(VFDLabLegend(rgb: nil, name: "OFF"))
        }
        return out
    }

    fileprivate static func swatchLED(_ fb: VFDFrameBuffer, _ x: Int, _ y: Int, _ rgb: VFDRGB?) {
        if let colour = rgb {
            VFDW.led(fb, x, y, 0, size: VFDLabGeo.swatch, fill: colour)
        } else {
            VFDW.led(fb, x, y, nil, size: VFDLabGeo.swatch)
        }
    }

    /// Swatch + colour name, as many as fit in [tx, tx + tw).
    fileprivate static func drawLegend(_ fb: VFDFrameBuffer, _ items: [VFDLabLegend], _ tx: Int, _ r: Int,
                                       _ tw: Int) {
        let sw: Int = VFDLabGeo.swatch
        let limit: Int = tx + tw
        var x: Int = tx
        for item in items {
            let need: Int = sw + 3 + VFDText.width(item.name)
            if x + need > limit {
                let short: String = String(item.name.prefix(1)) + VFDText.ellipsis
                if x + sw + 3 + VFDText.width(short) <= limit {
                    swatchLED(fb, x, r, item.rgb)
                    fb.textFit(x + sw + 3, r, item.name, limit - x - sw - 3, .small, VFDInk.text)
                }
                break
            }
            swatchLED(fb, x, r, item.rgb)
            let color: UInt8 = item.rgb == nil ? VFDInk.dim : VFDInk.text
            x = fb.text(x + sw + 3, r, item.name, .small, color) + 6
        }
    }
}

// MARK: - Scrolling body

extension VFDLabScreen {
    /// The body in screen rows [top, top + view), scrolled by its own region, a line cut by either
    /// edge hidden (lab.py snapped_window), the taps the edges cut dropped, its scroll indicator.
    fileprivate static func bodyWindow(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                       _ c: Int, _ top: Int, _ view: Int, _ w: Int) {
        let y0: Int = top + 4
        var off: Int = max(0, ctx.scroll(VFDLabKeys.region))
        var probe: (buf: VFDFrameBuffer, end: Int) = probeBody(ctx, fb, L, m, c, y0, w, off)
        let total: Int = probe.end - top
        let limit: Int = max(0, total - view)
        if off > limit {
            off = limit
            probe = probeBody(ctx, fb, L, m, c, y0, w, off)
        }
        let win: (top: Int, bottom: Int) = snapWindow(probe.buf, top: top, bottom: top + view)
        fb.pushClip(0, top, fb.cols, view, dy: -off)
        fb.pushClip(0, win.top - fb.originY, fb.cols, max(0, win.bottom - win.top))
        let firstTap: Int = fb.taps.count
        _ = body(ctx, fb, L, m, c, y0, w)
        fb.popClip()
        fb.popClip()
        dropShortTaps(fb, from: firstTap)
        registerRegion(fb, VFDLabKeys.region, top: top, h: view, limit: limit)
        VFDW.listScrollbar(fb, top, view, total, off)
    }

    /// The body drawn unclipped on a scratch buffer scrolled by `off`. Returns it and the end row.
    fileprivate static func probeBody(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                      _ c: Int, _ y0: Int, _ w: Int, _ off: Int) -> (buf: VFDFrameBuffer, end: Int) {
        let buf: VFDFrameBuffer = VFDFrameBuffer(cols: fb.cols, rows: fb.rows, alarmInverted: fb.alarmInverted)
        buf.base = fb.base
        buf.pushClip(0, 0, fb.cols, fb.rows, dy: fb.originY - off)
        let end: Int = body(ctx, buf, L, m, c, y0, w)
        while buf.clipDepth > 0 {
            buf.popClip()
        }
        return (buf: buf, end: end)
    }

    /// Rows (top, bottom) the body may use: while some column is lit on both sides of an edge (a
    /// glyph stroke, a control's side; runs of 40 rows or more excepted) the edge moves inward.
    fileprivate static func snapWindow(_ probe: VFDFrameBuffer, top: Int, bottom: Int) -> (top: Int, bottom: Int) {
        let cols: Int = probe.cols
        let rows: Int = probe.rows
        let cells: [UInt8] = probe.cells
        func lit(_ x: Int, _ r: Int) -> Bool {
            if r < 0 || r >= rows { return false }
            return cells[r * cols + x] != 0
        }
        func run(_ x: Int, _ r: Int) -> Int {
            var a: Int = r
            while lit(x, a - 1) {
                a -= 1
            }
            var b: Int = r
            while lit(x, b + 1) {
                b += 1
            }
            return b - a + 1
        }
        func crossed(_ k: Int) -> Bool {
            var x: Int = 0
            while x < cols {
                if lit(x, k - 1) && lit(x, k) && run(x, k) < 40 {
                    return true
                }
                x += 1
            }
            return false
        }
        var t: Int = top
        var b: Int = bottom
        while t < b && crossed(t) {
            t += 1
        }
        while b > t && crossed(b) {
            b -= 1
        }
        return (top: t, bottom: b)
    }

    fileprivate static func dropShortTaps(_ fb: VFDFrameBuffer, from start: Int) {
        if start < 0 || start >= fb.taps.count { return }
        var kept: [VFDHit] = Array(fb.taps[0..<start])
        for tp in fb.taps[start...] where tp.h >= VFDW.tapRows {
            kept.append(tp)
        }
        fb.taps = kept
    }

    /// A scroll region over screen rows [top, top + h) whose drag limit is `limit` rows, even when
    /// the page window cuts the region shorter. Nothing when it cannot scroll.
    fileprivate static func registerRegion(_ fb: VFDFrameBuffer, _ id: String, top: Int, h: Int, limit: Int) {
        let clip: (c: Int, r: Int, w: Int, h: Int) = fb.clipRect
        let oy: Int = fb.originY
        let r0: Int = max(top + oy, clip.r)
        let r1: Int = min(top + h + oy, clip.r + clip.h)
        let shown: Int = max(0, r1 - r0)
        if shown <= 0 || limit <= 0 { return }
        fb.scrollRegion(id: id, 0, top, fb.cols, h, contentRows: limit + shown)
    }

    /// Everything in the Lab's ScrollView. Returns the next free row.
    fileprivate static func body(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                 _ c: Int, _ y: Int, _ w: Int) -> Int {
        let gallery: String = m.ui.string(VFDLabKeys.gallery)
        if !gallery.isEmpty {
            return galleryPage(ctx, fb, L, m, gallery, c, y, w)
        }
        var r: Int = composerGroup(ctx, fb, L, m, c, y, w)
        r = editGroup(ctx, fb, L, m, c, r, w)
        return extrasGroup(ctx, fb, L, m, c, r, w)
    }
}

// MARK: - Pieces

extension VFDLabScreen {
    /// LabScreenDivider: a solid dim rule with 3 empty rows each side. Returns the next row.
    fileprivate static func hairline(_ fb: VFDFrameBuffer, _ c: Int, _ y: Int, _ w: Int) -> Int {
        fb.hline(c, y + 3, w, VFDInk.dim)
        return y + 7
    }

    /// Text lines `line` rows apart. Returns the row after the last line (+ gap).
    fileprivate static func linesBlock(_ fb: VFDFrameBuffer, _ c: Int, _ y: Int, _ lines: [String],
                                       _ color: UInt8) -> Int {
        var r: Int = y
        for ln in lines {
            fb.text(c, r, ln, .small, color)
            r += VFDW.line
        }
        return lines.isEmpty ? r : r + VFDW.gap
    }

    /// techLabel(9) text wrapped full width, as given. Returns the next free row.
    fileprivate static func note(_ fb: VFDFrameBuffer, _ c: Int, _ y: Int, _ w: Int, _ s: String,
                                 _ color: UInt8 = VFDInk.dim) -> Int {
        return linesBlock(fb, c, y, VFDLabText.wrap(s, w), color)
    }

    /// chevron.up.chevron.down beside small caps at row r: 5 x 7 cells.
    fileprivate static func updown(_ fb: VFDFrameBuffer, _ c: Int, _ r: Int, _ color: UInt8) {
        for i in 0..<3 {
            fb.hline(c + 2 - i, r + i, 1 + 2 * i, color)
            fb.hline(c + 2 - i, r + 6 - i, 1 + 2 * i, color)
        }
    }

    fileprivate static func trash(_ fb: VFDFrameBuffer, _ c: Int, _ r: Int, _ color: UInt8) {
        var j: Int = 0
        for row in VFDLabGeo.trash {
            var i: Int = 0
            for ch in row {
                if ch == "#" {
                    fb.set(c + i, r + j, color)
                }
                i += 1
            }
            j += 1
        }
    }

    /// LabPalettePicker at (x, y): a dim-bordered button "LABEL: VALUE" in highlight (a palette
    /// value with its true-colour swatch first) and a dim up/down chevron, hugging its text; a tap
    /// opens the options. Returns the end column.
    @discardableResult
    fileprivate static func pickerAt(_ fb: VFDFrameBuffer, _ x: Int, _ y: Int, _ maxW: Int, _ label: String,
                                     _ value: String, enabled: Bool = true, action: @escaping () -> Void) -> Int {
        let swatch: VFDRGB? = VFDLabOptions.swatch(value)
        let sw: Int = swatch != nil ? 9 : 0
        var s: String = VFDW.upper(label) + ": " + VFDW.upper(value)
        s = VFDText.fit(s, maxW - 21 - sw)
        let bw: Int = 6 + sw + VFDText.width(s) + 4 + 5 + 6
        fb.box(x, y, bw, VFDW.ctrlH, VFDInk.dim)
        if let rgb = swatch {
            fb.fill(x + 6, y + VFDW.ctrlText + 1, 5, 5, fb.rgb(rgb))
        }
        let ink: UInt8 = enabled ? VFDInk.highlight : VFDInk.dim
        let end: Int = fb.text(x + 6 + sw, y + VFDW.ctrlText, s, .small, ink)
        updown(fb, end + 3, y + VFDW.ctrlText, VFDInk.dim)
        if enabled {
            VFDW.tap(fb, x, y, bw, VFDW.ctrlH, "picker:" + VFDW.upper(label), action: action)
        }
        return x + bw
    }

    /// A picker on its own row. Returns the next free row.
    fileprivate static func pickerRow(_ fb: VFDFrameBuffer, _ c: Int, _ y: Int, _ w: Int, _ label: String,
                                      _ value: String, action: @escaping () -> Void) -> Int {
        pickerAt(fb, c, y, w, label, value, action: action)
        return y + VFDW.ctrlH + VFDW.gap
    }

    /// A Lab switch row: the title with the ON/OFF switch on the right, the description wrapped
    /// full width under it in dim. Returns the next free row.
    fileprivate static func toggleBlock(_ fb: VFDFrameBuffer, _ L: VFDLayout, _ c: Int, _ y: Int, _ w: Int,
                                        _ title: String, _ on: Bool, _ detail: String, titleColor: UInt8,
                                        enabled: Bool, action: @escaping () -> Void) -> Int {
        var r: Int = VFDW.toggle(fb, L, c, y, w, title, on, enabled: enabled, name: "toggle:" + VFDW.upper(title),
                                 labelColor: titleColor, action: action)
        r -= VFDW.gap - 1
        return linesBlock(fb, c, r, VFDLabText.wrap(detail, w), VFDInk.dim)
    }

    /// framingToggle: the switch first (left), the title beside it, the detail wrapped full width
    /// under them in dim. Returns the next free row.
    fileprivate static func framingToggle(_ fb: VFDFrameBuffer, _ L: VFDLayout, _ c: Int, _ y: Int, _ w: Int,
                                          _ title: String, _ on: Bool, _ detail: String,
                                          action: @escaping () -> Void) -> Int {
        let name: String = "toggle:" + VFDW.upper(title)
        VFDW.toggle(fb, L, c, y, VFDW.switchW, "", on, name: name, action: action)
        let tx: Int = c + VFDW.switchW + 6
        let tlines: [String] = VFDLabText.titleLines(VFDW.upper(title), c + w - tx)
        var i: Int = 0
        for ln in tlines {
            fb.text(tx, y + VFDW.ctrlText + i * VFDW.line, ln, .small, VFDInk.text)
            i += 1
        }
        VFDW.tap(fb, c, y, w, VFDW.ctrlH, name, action: action)
        let textRows: Int = VFDW.ctrlText + tlines.count * VFDW.line
        let r: Int = y + max(VFDW.ctrlH + 1, textRows)
        return linesBlock(fb, c, r, VFDLabText.wrap(detail, w), VFDInk.dim)
    }

    /// A cyanDim bordered button: dim border, text label. Returns its end column.
    @discardableResult
    fileprivate static func ghostButton(_ fb: VFDFrameBuffer, _ c: Int, _ y: Int, _ label: String,
                                        action: @escaping () -> Void) -> Int {
        let s: String = VFDW.upper(label)
        let bw: Int = VFDText.width(s) + 12
        fb.box(c, y, bw, VFDW.ctrlH, VFDInk.dim)
        fb.text(c + 6, y + VFDW.ctrlText, s, .small, VFDInk.text)
        VFDW.tap(fb, c, y, bw, VFDW.ctrlH, "button:" + s, action: action)
        return c + bw
    }

    /// Anatomy block tone (labSegmentColor): cyan -> highlight, amber -> text, others dim, red alarm.
    fileprivate static func segmentInk(_ kind: DisneyTlv.SegmentKind) -> UInt8 {
        switch kind {
        case .company: return VFDInk.dim
        case .channel: return VFDInk.text
        case .ping: return VFDInk.text
        case .effectHead: return VFDInk.highlight
        case .header: return VFDInk.dim
        case .color: return VFDInk.highlight
        case .data: return VFDInk.dim
        case .tail: return VFDInk.dim
        case .wand: return VFDInk.highlight
        case .beacon: return VFDInk.dim
        case .other: return VFDInk.dim
        case .error: return VFDInk.alarm
        }
    }

    fileprivate static func paletteIndex(_ segmentHex: String) -> Int {
        return (Int(segmentHex, radix: 16) ?? 0) & 0x1F
    }
}

// MARK: - Builder group

extension VFDLabScreen {
    fileprivate static func builderGroup(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                         _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = modeBar(ctx, fb, L, m, c, top, w)
        y = hairline(fb, c, y - 1, w)
        y = VFDW.section(fb, L, c, y - (VFDW.sectionGap - VFDW.gap) + 3, w, "PACKET BUILDER")
        y = note(fb, c, y, w, VFDLabCopy.builderIntro)
        y = typeSection(ctx, fb, L, m, c, y, w)
        y = summaryCard(fb, m.summary, c, y + 2, w, hex: m.built)
        y = typeFields(ctx, fb, L, m, c, y, w)
        if LabPacketBuilder.framingApplies(m.state.type) {
            y = framingSection(ctx, fb, L, m, c, y, w)
        }
        if !m.built.isEmpty {
            y = anatomy(ctx, fb, L, m, c, y, w)
        }
        return builderActions(ctx, fb, L, m, c, y + 2, w)
    }

    /// LabModeBar: Standard / Extended, keep-awake, the PING picker.
    fileprivate static func modeBar(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                    _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = top
        let toggleMode: () -> Void = { VFDLabScreen.toggleExtended(ctx) }
        if m.extended {
            y = toggleBlock(fb, L, c, y, w, "EXTENDED · EXPERIMENTAL", true, VFDLabCopy.extendedDetail,
                            titleColor: VFDInk.text, enabled: true, action: toggleMode)
        } else {
            y = toggleBlock(fb, L, c, y, w, "STANDARD · KNOWN & TESTED", false, VFDLabCopy.standardDetail,
                            titleColor: VFDInk.highlight, enabled: true, action: toggleMode)
        }
        let awake: Bool = ctx.vm.keepAwakeActive
        let detail: String = awake ? VFDLabCopy.awakeOnDetail : VFDLabCopy.awakeOffDetail
        let canToggle: Bool = ctx.vm.remoteLinkReady || awake
        y = toggleBlock(fb, L, c, y, w, "KEEP BAND AWAKE", awake, detail,
                        titleColor: awake ? VFDInk.highlight : VFDInk.text, enabled: canToggle,
                        action: { VFDLabScreen.toggleKeepAwake(ctx) })
        if awake || m.extended {
            let selected: Int = m.pingHex == VFDLabOptions.beaconPingHex ? 1 : 0
            let value: String = VFDLabOptions.name(VFDLabOptions.pings, selected)
            y = pickerRow(fb, c, y + 1, w, "PING", value, action: {
                VFDLabScreen.openPicker(ctx, "PING", VFDLabOptions.pings, selected, { (picked: Int) -> Void in
                    VFDLabScreen.pickPing(ctx, picked)
                })
            })
        }
        return y
    }

    /// WHAT DO YOU WANT THE BAND TO DO?, the type chips (wrapping), the blurb, the load message.
    fileprivate static func typeSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                        _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = VFDW.label(fb, L, c, top, w, "WHAT DO YOU WANT THE BAND TO DO?")
        let extended: Bool = m.extended
        let visible: [LabPacketBuilder.LabPacketType] = LabPacketBuilder.LabPacketType.allCases.filter {
            (type: LabPacketBuilder.LabPacketType) -> Bool in extended || !type.experimental
        }
        let labels: [String] = visible.map { (type: LabPacketBuilder.LabPacketType) -> String in type.label }
        let selected: Int? = visible.firstIndex(of: m.state.type)
        y = VFDW.options(fb, L, c, y, w, labels, selected: selected, name: "type", onSelect: { (index: Int) -> Void in
            if index < 0 || index >= visible.count { return }
            let picked: LabPacketBuilder.LabPacketType = visible[index]
            VFDLabScreen.userEdit(ctx) { (st: inout VFDLabState) -> Void in
                VFDLabScreen.selectType(&st, picked)
            }
        })
        y = note(fb, c, y + 1, w, m.state.type.blurb)
        if let msg = m.state.loadMsg {
            y = note(fb, c, y - VFDW.gap, w, msg, VFDInk.highlight)
        }
        return y
    }

    /// LabPacketSummaryCard: a 1-cell box in the tone colour around YOU ARE BUILDING, the headline
    /// (mid, tone), the colours (after true-colour swatches of the colours of `hex`, the packet
    /// the summary describes), the details (wrapped at " · ") and the reject reason (alarm).
    fileprivate static func summaryCard(_ fb: VFDFrameBuffer, _ s: LabPacketSummary, _ c: Int, _ top: Int,
                                        _ w: Int, hex: String) -> Int {
        var tone: UInt8 = VFDInk.highlight
        switch s.tone {
        case .known:
            tone = VFDInk.highlight
        case .unknown:
            tone = VFDInk.text
        case .invalid:
            tone = VFDInk.alarm
        }
        let ic: Int = c + 5
        let iw: Int = w - 10
        let y: Int = top + 1
        var r: Int = y + 4
        fb.text(ic, r, "YOU ARE BUILDING", .small, VFDInk.dim)
        r += VFDW.line + 1
        for ln in VFDLabText.midHeadline(VFDW.upper(s.headline), iw - 2) {
            if tone == VFDInk.alarm && fb.alarmInverted {
                let bw: Int = VFDText.width(ln, size: .mid) + 4
                fb.fill(ic - 2, r - 2, bw, 18, VFDInk.highlight)
                fb.text(ic, r, ln, .mid, VFDInk.unlit)
            } else {
                fb.text(ic, r, ln, .mid, tone)
            }
            r += 20
        }
        r -= 1
        if !s.colors.isEmpty {
            let swatches: [VFDRGB] = namedSwatches(hex, s.colors)
            swatchNames(fb, ic, r, swatches, VFDW.upper(s.colors), ic + iw, VFDInk.dim)
            r += VFDW.line
        }
        let parts: [String] = s.details.map { (d: String) -> String in VFDW.upper(d) }
        for ln in VFDLabText.sepLines(parts, iw) {
            fb.text(ic, r, ln, .small, VFDInk.dim)
            r += VFDW.line
        }
        if let reject = s.reject {
            for ln in VFDLabText.wrapLines(reject, iw - 4, maxLines: 2) {
                VFDW.alarmText(fb, ic, r, ln)
                r += VFDW.line
            }
        }
        let bottom: Int = r - VFDW.line + 7 + 4
        var border: UInt8 = VFDInk.highlight
        if tone == VFDInk.text {
            border = VFDInk.dim
        } else if tone == VFDInk.alarm {
            border = fb.alarmInverted ? VFDInk.highlight : VFDInk.alarm
        }
        fb.box(c, y, w, bottom - y + 1, border)
        return bottom + 1 + VFDW.gap
    }

    /// The fields of the chosen type (LabBuilderPanel.typeFields).
    fileprivate static func typeFields(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                       _ c: Int, _ top: Int, _ w: Int) -> Int {
        switch m.state.type {
        case .raw:
            return rawFields(ctx, fb, L, m, c, top, w)
        case .ping:
            return note(fb, c, VFDW.groupTop(L, top), w, VFDLabCopy.pingFields)
        case .rgb:
            let y: Int = rgbFields(ctx, fb, L, m, c, top, w)
            return buzzRow(ctx, fb, L, m, c, y + 1, w)
        case .experiment:
            return experimentFields(ctx, fb, L, m, c, top, w)
        case .show:
            return showFields(ctx, fb, L, m, c, top, w)
        default:
            return standardFields(ctx, fb, L, m, c, top, w)
        }
    }

    /// LEDS (Extended single colour), the colour slots, the BUZZ row.
    fileprivate static func standardFields(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout,
                                           _ m: VFDLabModel, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let st: VFDLabState = m.state
        var y: Int = top
        if m.extended && st.type == LabPacketBuilder.LabPacketType.preset {
            let mask: Int = st.ledMask
            let value: String = VFDLabOptions.name(LabPacketBuilder.ledMasks, mask)
            y = pickerRow(fb, c, VFDW.groupTop(L, y), w, "LEDS", value, action: {
                VFDLabScreen.openPicker(ctx, "LEDS", LabPacketBuilder.ledMasks, mask, { (picked: Int) -> Void in
                    VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                        s.ledMask = picked
                    }
                })
            })
            y = note(fb, c, y + 1, w, VFDLabCopy.ledNote, VFDInk.text)
        }
        let slots: Int = st.type.colorSlots
        if slots > 0 {
            y = VFDW.label(fb, L, c, y, w, slots == 1 ? "COLOR" : "COLORS")
            for index in 0..<slots {
                let current: Int = index < st.colors.count ? st.colors[index] : 0
                let value: String = VFDLabOptions.name(VFDLabOptions.palette, current)
                let slotName: String = slotLabel(st.type, index)
                y = pickerRow(fb, c, y, w, slotName, value, action: {
                    VFDLabScreen.openPicker(ctx, slotName, VFDLabOptions.palette, current, { (picked: Int) -> Void in
                        VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                            var next: [Int] = s.colors
                            while next.count <= index {
                                next.append(0)
                            }
                            next[index] = picked
                            s.colors = next
                        }
                    })
                })
            }
        }
        if st.type.supportsVib {
            y = buzzRow(ctx, fb, L, m, c, y + 1, w)
        }
        return y
    }

    /// LabBuilderPanel.slotLabel.
    fileprivate static func slotLabel(_ type: LabPacketBuilder.LabPacketType, _ index: Int) -> String {
        switch type {
        case .dual:
            return index == 0 ? "INNER" : "OUTER"
        case .crossfade:
            return index == 0 ? "FROM" : "TO"
        case .circle:
            return "P\(index + 1)"
        case .rainbow, .rotate:
            let zones: [String] = VFDLabCopy.zoneLabels
            return (index >= 0 && index < zones.count) ? zones[index] : "\(index + 1)"
        default:
            return "\(index + 1)"
        }
    }

    /// BUZZ (dim) + switch, then the PATTERN picker while it is on, on one row.
    fileprivate static func buzzRow(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                    _ c: Int, _ y: Int, _ w: Int) -> Int {
        let st: VFDLabState = m.state
        fb.text(c, y + VFDW.ctrlText, "BUZZ", .small, VFDInk.dim)
        let sx: Int = c + VFDText.width("BUZZ") + 6
        VFDW.toggle(fb, L, sx, y, VFDW.switchW, "", st.vibEnabled, name: "toggle:BUZZ", action: {
            VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                s.vibEnabled = !s.vibEnabled
            }
        })
        if st.vibEnabled {
            let px: Int = sx + VFDW.switchW + 6
            let pattern: Int = st.vibPattern
            let value: String = VFDLabOptions.name(VFDLabOptions.vibration, pattern)
            pickerAt(fb, px, y, c + w - px, "PATTERN", value, action: {
                VFDLabScreen.openPicker(ctx, "PATTERN", VFDLabOptions.vibration, pattern, { (picked: Int) -> Void in
                    VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                        s.vibPattern = picked
                    }
                })
            })
        }
        return y + VFDW.ctrlH + VFDW.gap
    }

    /// RAW HEX field and the colour pickers of whatever recolourable bytes it carries.
    fileprivate static func rawFields(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                      _ c: Int, _ top: Int, _ w: Int) -> Int {
        let raw: String = m.state.rawHex
        var y: Int = VFDW.field(fb, L, c, top, w, "RAW HEX (8301…)", raw, placeholder: "RAW HEX (8301…)",
                                name: "field:RAW HEX", valueColor: VFDInk.dim, action: {
                                    ctx.prompt(title: "RAW HEX (8301…)", text: raw, keyboard: .hex) { (typed: String) -> Void in
                                        VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                                            s.rawHex = typed.uppercased()
                                        }
                                    }
                                })
        y = slotPickers(ctx, fb, L, m.built, c, y, w, apply: { (s: inout VFDLabState, next: [Int]) -> Void in
            s.rawHex = LabPacketBuilder.withColors(s.rawHex, next)
        })
        return y
    }

    /// TEST picker, WATCH FOR, the experiment's colours.
    fileprivate static func experimentFields(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout,
                                             _ m: VFDLabModel, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let index: Int = m.state.showIndex
        let list: [LabPacketBuilder.Experiment] = LabPacketBuilder.experiments
        var watch: String = ""
        if index >= 0 && index < list.count {
            watch = list[index].watch
        } else if let first = list.first {
            watch = first.watch
        }
        let value: String = VFDLabOptions.name(VFDLabOptions.experiments, index)
        var y: Int = pickerRow(fb, c, VFDW.groupTop(L, top), w, "TEST", value, action: {
            VFDLabScreen.openPicker(ctx, "TEST", VFDLabOptions.experiments, index, { (picked: Int) -> Void in
                VFDLabScreen.pickShow(ctx, picked)
            })
        })
        y = note(fb, c, y + 1, w, "WATCH FOR: " + watch, VFDInk.text)
        y = slotPickers(ctx, fb, L, m.built, c, y, w, apply: { (s: inout VFDLabState, next: [Int]) -> Void in
            s.colors = next
        })
        return y
    }

    /// SHOW picker, its note, the show's colours.
    fileprivate static func showFields(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                       _ c: Int, _ top: Int, _ w: Int) -> Int {
        let index: Int = m.state.showIndex
        let value: String = VFDLabOptions.name(VFDLabOptions.shows, index)
        var y: Int = pickerRow(fb, c, VFDW.groupTop(L, top), w, "SHOW", value, action: {
            VFDLabScreen.openPicker(ctx, "SHOW", VFDLabOptions.shows, index, { (picked: Int) -> Void in
                VFDLabScreen.pickShow(ctx, picked)
            })
        })
        y = note(fb, c, y + 1, w, VFDLabCopy.showNote)
        y = slotPickers(ctx, fb, L, m.built, c, y, w, apply: { (s: inout VFDLabState, next: [Int]) -> Void in
            s.colors = next
        })
        return y
    }

    /// Picking a show or an experiment starts from its captured colours.
    fileprivate static func pickShow(_ ctx: VFDContext, _ picked: Int) {
        userEdit(ctx) { (s: inout VFDLabState) -> Void in
            s.showIndex = picked
            s.colors = []
        }
    }

    /// COLORS and one palette picker per recolourable byte of `hex`, labelled by where it lands.
    fileprivate static func slotPickers(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ hex: String,
                                        _ c: Int, _ top: Int, _ w: Int,
                                        apply: @escaping (inout VFDLabState, [Int]) -> Void) -> Int {
        let slots: [LabPacketBuilder.ColorSlot] = LabPacketBuilder.editableSlots(hex)
        let values: [Int] = LabPacketBuilder.slotColors(hex)
        if slots.isEmpty || values.count != slots.count { return top }
        var y: Int = VFDW.label(fb, L, c, top, w, "COLORS")
        for index in 0..<slots.count {
            let current: Int = values[index]
            let slotName: String = slots[index].label
            let value: String = VFDLabOptions.name(VFDLabOptions.palette, current)
            y = pickerRow(fb, c, y, w, slotName, value, action: {
                VFDLabScreen.openPicker(ctx, slotName, VFDLabOptions.palette, current, { (picked: Int) -> Void in
                    var next: [Int] = values
                    next[index] = picked
                    VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                        apply(&s, next)
                    }
                })
            })
        }
        return y
    }

    /// Custom RGB: a true-colour swatch with its R · G · B (#RRGGBB) caption, then RED / GREEN /
    /// BLUE sliders 0-63 (E908 is six bits per channel).
    fileprivate static func rgbFields(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                      _ c: Int, _ top: Int, _ w: Int) -> Int {
        let rgb: [Int] = rgbChannels(m.state.colors)
        let r8: Int = rgb[0] * 255 / 63
        let g8: Int = rgb[1] * 255 / 63
        let b8: Int = rgb[2] * 255 / 63
        let colour: VFDRGB = VFDRGB(r8, g8, b8)
        let hexText: String = "#" + DisneyTlv.hex2(r8) + DisneyTlv.hex2(g8) + DisneyTlv.hex2(b8)
        let caption: String = "R \(rgb[0]) · G \(rgb[1]) · B \(rgb[2])  (" + hexText + ")"
        var y: Int = VFDW.groupTop(L, top)
        fb.fill(c, y, 11, 11, fb.rgb(colour))
        fb.textFit(c + 11 + 6, y + 2, caption, w - 17, .small, VFDInk.dim)
        y += 11 + VFDW.gap
        for index in 0..<3 {
            let v: Int = rgb[index]
            let name: String = VFDLabCopy.rgbNames[index]
            let frac: Double = Double(v) / 63.0
            y = VFDW.slider(fb, L, c, y, w, name, String(v), frac, name: "slider:" + name, canDec: v > 0, canInc: v < 63,
                            onDec: { VFDLabScreen.setChannel(ctx, index, v - 1) },
                            onInc: { VFDLabScreen.setChannel(ctx, index, v + 1) },
                            onSet: { (f: Double) -> Void in
                                let picked: Int = Int((f * 63.0).rounded())
                                VFDLabScreen.setChannel(ctx, index, picked)
                            })
        }
        return y
    }

    /// Always three channels, each clamped to 0...63.
    fileprivate static func rgbChannels(_ values: [Int]) -> [Int] {
        var out: [Int] = []
        for index in 0..<3 {
            let value: Int = index < values.count ? values[index] : 0
            out.append(min(max(value, 0), 63))
        }
        return out
    }

    fileprivate static func setChannel(_ ctx: VFDContext, _ index: Int, _ value: Int) {
        if index < 0 || index > 2 { return }
        userEdit(ctx) { (s: inout VFDLabState) -> Void in
            var next: [Int] = VFDLabScreen.rgbChannels(s.colors)
            next[index] = min(max(value, 0), 63)
            s.colors = next
        }
    }

    /// FRAMING: channel marker switch, DURATION picker + its note, wake ping switch.
    fileprivate static func framingSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout,
                                           _ m: VFDLabModel, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let framing: LabPacketBuilder.Framing = m.state.framing
        var y: Int = VFDW.label(fb, L, c, top, w, "FRAMING")
        y = framingToggle(fb, L, c, y, w, VFDLabCopy.channelTitle, framing.channelMarker, VFDLabCopy.channelDetail,
                          action: {
                              VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                                  s.framing.channelMarker = !s.framing.channelMarker
                              }
                          })
        let timing: Int = framing.timing
        let value: String = VFDLabOptions.name(PacketBuilder.Timing.options, timing)
        y = pickerRow(fb, c, y + 1, w, "DURATION", value, action: {
            VFDLabScreen.openPicker(ctx, "DURATION", PacketBuilder.Timing.options, timing, { (picked: Int) -> Void in
                VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                    s.framing.timing = picked
                }
            })
        })
        y = note(fb, c, y + 1, w, VFDLabCopy.durationNote)
        y = framingToggle(fb, L, c, y + 1, w, VFDLabCopy.wakeTitle, framing.wakePrefix, VFDLabCopy.wakeDetail,
                          action: {
                              VFDLabScreen.userEdit(ctx) { (s: inout VFDLabState) -> Void in
                                  s.framing.wakePrefix = !s.framing.wakePrefix
                              }
                          })
        return y
    }

    /// PACKET ANATOMY — TAP A BLOCK TO EDIT: the blocks flowing left to right (a colour block with
    /// its true-colour swatch and colour name), then the selected block's box. A tap on a block
    /// selects it and opens its editor (`openSegment`).
    fileprivate static func anatomy(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                    _ c: Int, _ top: Int, _ w: Int) -> Int {
        let segments: [DisneyTlv.Segment] = m.segments
        let built: String = m.built
        let adv: Int = VFDLabGeo.adv
        let chipH: Int = VFDLabGeo.chipH
        let longCaption: String = "PACKET ANATOMY — TAP A BLOCK TO EDIT"
        let caption: String = VFDText.width(longCaption) <= w ? longCaption : "PACKET ANATOMY — TAP TO EDIT"
        var y: Int = VFDW.label(fb, L, c, top, w, caption)
        var x: Int = c
        var row: Int = y
        for i in 0..<segments.count {
            let seg: DisneyTlv.Segment = segments[i]
            let first: String = seg.hex.isEmpty ? "!" : seg.hex
            var extra: String = ""
            var swatch: VFDRGB? = nil
            if seg.kind == DisneyTlv.SegmentKind.color {
                let idx: Int = paletteIndex(seg.hex)
                extra = VFDW.upper(StarlightColors.nameFor(idx))
                swatch = VFDColors.starlightGlow(idx)
            }
            let sw: Int = swatch != nil ? 8 : 0
            let line1: String = extra.isEmpty ? first : first + " " + extra
            let title: String = VFDW.upper(seg.title)
            let wide: Int = max(sw + VFDText.width(line1), VFDText.width(title))
            let inner: Int = min(wide, w - 8)
            let bw: Int = inner + 8
            if x > c && x + bw > c + w {
                x = c
                row += chipH + 4
            }
            let tone: UInt8 = segmentInk(seg.kind)
            let selected: Bool = m.selectedSegment == i
            let t1: Int = row + 3
            let t2: Int = row + 13
            let tx: Int = x + 4 + sw
            let tInner: Int = inner - sw
            if selected {
                fb.fill(x, row, bw, chipH, VFDInk.highlight)
                if let rgb = swatch {
                    fb.fill(x + 3, t1, 7, 7, VFDInk.unlit)
                    fb.fill(x + 4, t1 + 1, 5, 5, fb.rgb(rgb))
                }
                fb.textFit(tx, t1, line1, tInner, .small, VFDInk.unlit)
                fb.textFit(x + 4, t2, title, inner, .small, VFDInk.unlit)
            } else {
                fb.box(x, row, bw, chipH, VFDInk.dim)
                if let rgb = swatch {
                    fb.fill(x + 4, t1 + 1, 5, 5, fb.rgb(rgb))
                }
                if tone == VFDInk.alarm {
                    VFDW.alarmText(fb, tx, t1, VFDText.fit(line1, tInner))
                } else {
                    let end: Int = fb.textFit(tx, t1, first, tInner, .small, tone)
                    if !extra.isEmpty {
                        fb.textFit(end + adv, t1, extra, tx + tInner - end - adv, .small, VFDInk.text)
                    }
                }
                fb.textFit(x + 4, t2, title, inner, .small, VFDInk.dim)
            }
            let index: Int = i
            VFDW.tap(fb, x, row, bw, chipH, "anatomy:\(i)", action: {
                VFDLabScreen.openSegment(ctx, index, built)
            })
            x += bw + 4
        }
        y = row + chipH + VFDW.gap
        if let sel = m.selectedSegment, sel >= 0, sel < segments.count {
            y = segmentBox(fb, m, segments[sel], c, y, w)
        }
        return y
    }

    /// The selected block's box under the chips: where its bytes sit, its anatomy detail and,
    /// while ABOUT is open, what it is and does, a field's explanation (ABOUT THIS FIELD), its
    /// valid values, its bits and how sure that is; then the footer. A tap on the box toggles
    /// ABOUT; × in its top-right corner deselects the block. Returns the next free row.
    fileprivate static func segmentBox(_ fb: VFDFrameBuffer, _ m: VFDLabModel, _ seg: DisneyTlv.Segment,
                                       _ c: Int, _ top: Int, _ w: Int) -> Int {
        let tone: UInt8 = segmentInk(seg.kind)
        let tw: Int = w - 8
        let close: String = "×"
        let closeW: Int = VFDText.width(close) + 8
        var lines: [VFDLabLine] = []
        for ln in VFDLabText.sepLines(segmentPlace(m, seg), tw - closeW) {
            lines.append(boxLine(ln, VFDInk.dim))
        }
        for ln in VFDLabText.wrap(seg.detail, tw) {
            lines.append(boxLine(ln, tone))
        }
        if m.aboutOpen, let about = m.segmentAbout {
            lines.append(contentsOf: aboutLines(m, about, tw))
        }
        let more: String = m.aboutOpen ? "TAP HERE: LESS" : "TAP HERE: ABOUT"
        for ln in VFDLabText.sepLines(["TAP BLOCK: EDIT", more], tw) {
            lines.append(boxLine(ln, VFDInk.dim))
        }
        let h: Int = 4 + (lines.count - 1) * VFDW.line + 7 + 4
        let y: Int = top + 2
        fb.box(c, y, w, h, VFDInk.dim)
        var r: Int = y + 4
        for line in lines {
            if line.color == VFDInk.alarm {
                VFDW.alarmText(fb, c + 4, r, line.text)
            } else {
                fb.text(c + 4, r, line.text, .small, line.color)
            }
            r += VFDW.line
        }
        fb.text(c + w - 4 - VFDText.width(close), y + 4, close, .small, VFDInk.text)
        let ui: VFDUIState = m.ui
        VFDW.tap(fb, c, y, w, h, "anatomy:about", action: {
            ui.toggleBool(VFDLabKeys.segmentAbout)
        })
        VFDW.tap(fb, c + w - closeW - 4, y, closeW + 4, VFDW.ctrlH, "anatomy:close", action: {
            VFDLabScreen.closeSegment(ui)
        })
        return y + h + VFDW.gap
    }

    /// The box's first line, as parts: "BYTES a–b OF n" (1-based, like the inspector's BYTE i OF
    /// n) and the block's hex; a block that could not be located in the packet is read-only.
    fileprivate static func segmentPlace(_ m: VFDLabModel, _ seg: DisneyTlv.Segment) -> [String] {
        let total: Int = HexUtils.canonicalHex(m.built).count / 2
        guard let about = m.segmentAbout, let off = about.offset, about.count > 0 else {
            if seg.hex.isEmpty || seg.kind == DisneyTlv.SegmentKind.error {
                return ["WHERE THE RECORD CHAIN BREAKS"]
            }
            return ["NOT LOCATED · READ-ONLY", seg.hex]
        }
        let first: Int = off + 1
        let last: Int = off + about.count
        var place: String = "BYTES \(first)–\(last) OF \(total)"
        if about.count == 1 {
            place = "BYTE \(first) OF \(total)"
        }
        return [place, seg.hex]
    }

    /// ABOUT: what the block is and does, the field asked about, valid values, bits, confidence.
    fileprivate static func aboutLines(_ m: VFDLabModel, _ about: LabSegmentEditor.About, _ tw: Int) -> [VFDLabLine] {
        var out: [VFDLabLine] = []
        appendWrapped(&out, "WHAT IT IS: " + about.what, tw, VFDInk.text)
        appendWrapped(&out, "WHAT IT DOES: " + about.does, tw, VFDInk.text)
        if !m.fieldAbout.isEmpty && m.fieldAbout != about.does {
            let fieldTitle: String = VFDW.upper(m.fieldAboutTitle)
            appendWrapped(&out, fieldTitle + ": " + m.fieldAbout, tw, VFDInk.text)
        }
        appendWrapped(&out, "VALID: " + about.valid, tw, VFDInk.dim)
        if !about.bits.isEmpty {
            appendWrapped(&out, "BITS: " + about.bits, tw, VFDInk.dim)
        }
        let proven: Bool = about.confidence == LabSegmentEditor.Confidence.proven
        let confidence: String = "CONFIDENCE: " + VFDW.upper(about.confidence.rawValue)
        appendWrapped(&out, confidence, tw, proven ? VFDInk.highlight : VFDInk.text)
        return out
    }

    fileprivate static func appendWrapped(_ out: inout [VFDLabLine], _ text: String, _ tw: Int, _ color: UInt8) {
        for ln in VFDLabText.wrap(text, tw) {
            out.append(boxLine(ln, color))
        }
    }

    fileprivate static func boxLine(_ text: String, _ color: UInt8) -> VFDLabLine {
        return VFDLabLine(text: text, color: color, legend: [], isLegend: false)
    }

    /// USE IN HEX FIELD (bordered, cyan) and LOAD HEX (bordered, cyanDim), sized to their labels;
    /// after a block edit, UNDO EDIT beside them (or under them when the row is full).
    fileprivate static func builderActions(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout,
                                           _ m: VFDLabModel, _ c: Int, _ y: Int, _ w: Int) -> Int {
        let lab: String = "USE IN HEX FIELD"
        let bw: Int = VFDText.width(lab) + 12
        VFDW.button(fb, L, c, y, bw, lab, enabled: !m.built.isEmpty, action: {
            VFDLabScreen.useBuilt(ctx)
        })
        let loadEnd: Int = ghostButton(fb, c + bw + 4, y, "LOAD HEX", action: {
            VFDLabScreen.loadFromHexField(ctx)
        })
        var next: Int = y + VFDW.ctrlH + VFDW.gap
        if m.undoAvailable {
            let undo: String = "UNDO EDIT"
            let undoW: Int = VFDText.width(undo) + 12
            let undoAction: () -> Void = { VFDLabScreen.undoSegmentEdit(ctx) }
            if loadEnd + 4 + undoW <= c + w {
                ghostButton(fb, loadEnd + 4, y, undo, action: undoAction)
            } else {
                ghostButton(fb, c, next, undo, action: undoAction)
                next += VFDW.ctrlH + VFDW.gap
            }
        }
        return next
    }
}

// MARK: - Composer (the packet builder: one packet, edited the way the band reads it)

/// What the Lab draws about the packet on every frame, worked out once per packet.
@MainActor
private final class VFDLabFacts {
    static let shared: VFDLabFacts = VFDLabFacts()

    var hex: String = "-"
    var wakeAll: Bool = true
    var check: BandCheck = BandCheck.check("")
    var steps: [ProgramStep] = []
    var hasEffect: Bool = false

    init() {}

    static func of(_ hex: String) -> VFDLabFacts {
        let f: VFDLabFacts = VFDLabFacts.shared
        let wake: Bool = PacketFilters.wakeAllEnabled
        if f.hex != hex || f.wakeAll != wake {
            f.hex = hex
            f.wakeAll = wake
            f.check = BandCheck.check(hex, wakeAll: wake)
            f.steps = BandComposer.steps(hex)
            f.hasEffect = BandComposer.locate(hex) != nil
        }
        return f
    }
}

/// One thing to start from: a name and its packet.
private struct VFDLabStart {
    let name: String
    let hex: String
}

private enum VFDLabHelp {
    static let start: String = "Pick a whole effect to begin with. Every one here plays on the band. Then change anything below."
    static let colours: String = "Which LEDs light and in what colour. The centre is LED 0; the corners go clockwise from top-right. Some effects bring their own colours and ignore these."
    static let motion: String = "What the colours do over time. Rotate and Shuffle move your colours; the built-ins are effects stored in the band. (Own colours) ignores the colours above."
    static let timing: String = "The band draws 30 frames a pass. Speed is how long each frame lasts, Plays is how many passes, Fade is the fade-out at the end."
    static let buzz: String = "The vibration pattern at the end of the program. The band has eleven; the times are the firmware's own. A band can have vibration switched off from the park app."
    static let reach: String = "RANGE is how strong the signal must be for a band to react: every band, or only ones close to the transmitter. STAYS ENGAGED is how long the band keeps listening afterwards. REPEAT GUARD: bands ignore a packet whose marker they took in the last 5 s, so one broadcast plays once instead of restarting; RE-FIRE EVERY SEND (Settings) changes the marker on each send so sending again always plays."
    static let steps: String = "The program exactly as the band reads it, one row per instruction. Tap a row to change it, type its bytes, or remove it. The first two rows are the timing bytes."
}

extension VFDLabScreen {
    fileprivate static let composerPalette: [(Int, String)] = (0...0x1F).map { (i: Int) -> (Int, String) in
        (i, BandBlocks.colourLabel(i))
    }

    /// The builder takes `hex` as its packet (kept byte-for-byte) whenever something is loaded into
    /// the Lab: a preset, a packet sent from another screen, the saved packet on first entry.
    fileprivate static func adopt(_ st: inout VFDLabState, _ hex: String) {
        let digits: String = hex.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }
        if digits.count < 4 || digits.count % 2 != 0 { return }
        let canonical: String = HexUtils.canonicalHex(digits)
        st.type = LabPacketBuilder.LabPacketType.raw
        st.rawHex = canonical
        st.ledMask = 7
        st.preview = canonical
    }

    /// The single way the builder changes its packet: the builder, the hex field, the preview and
    /// the store all take `edited` (kept byte-for-byte); the packet before is kept for UNDO.
    fileprivate static func setPacket(_ ctx: VFDContext, _ edited: String?, _ msg: String? = nil) {
        guard let next = edited else { return }
        let hex: String = HexUtils.canonicalHex(next).uppercased()
        if hex.isEmpty { return }
        var st: VFDLabState = resolve(ctx)
        let before: String = HexUtils.canonicalHex(st.built).uppercased()
        if before == hex { return }
        labUI(ctx).setString(VFDLabKeys.composerUndo, before)
        st.type = LabPacketBuilder.LabPacketType.raw
        st.rawHex = hex
        st.ledMask = 7
        st.hex = hex
        st.preview = hex
        st.loadMsg = msg
        ctx.store.saveLabHex(hex)
        saveState(ctx, st)
    }

    fileprivate static func undoPacket(_ ctx: VFDContext) {
        let before: String = labUI(ctx).string(VFDLabKeys.composerUndo)
        if before.isEmpty { return }
        setPacket(ctx, before, "Undid the last change")
    }

    fileprivate static func starts(_ extended: Bool) -> [VFDLabStart] {
        var out: [VFDLabStart] = []
        for look in BandBlocks.looks {
            out.append(VFDLabStart(name: look.name, hex: HexUtils.canonicalHex(look.hex).uppercased()))
        }
        out.append(VFDLabStart(name: "Wake ping only", hex: HexUtils.canonicalHex(PacketBuilder.wakeupPing).uppercased()))
        if extended {
            for e in LabPacketBuilder.experiments {
                out.append(VFDLabStart(name: "Experiment: " + e.name, hex: HexUtils.canonicalHex(e.hex).uppercased()))
            }
        }
        return out
    }

    /// PACKET BUILDER, rebuilt on the band's own reading of the packet.
    fileprivate static func composerGroup(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                          _ c: Int, _ top: Int, _ w: Int) -> Int {
        let hex: String = HexUtils.canonicalHex(m.built).uppercased()
        let facts: VFDLabFacts = VFDLabFacts.of(hex)
        var y: Int = checkCard(fb, facts, hex, c, top, w)
        if let msg = m.state.loadMsg {
            y = note(fb, c, y, w, msg, VFDInk.highlight)
        }
        y = startSection(ctx, fb, L, m, hex, c, y, w)
        if facts.hasEffect {
            y = coloursSection(ctx, fb, L, m, hex, c, y, w)
            y = motionSection(ctx, fb, L, m, hex, c, y, w)
            y = timingSection(ctx, fb, L, m, hex, c, y, w)
            y = buzzSection(ctx, fb, L, m, hex, c, y, w)
            y = reachSection(ctx, fb, L, m, hex, c, y, w)
            y = stepsSection(ctx, fb, L, m, facts, hex, c, y, w)
            y = parametersSection(ctx, fb, L, m, hex, c, y, w)
        } else if !m.built.isEmpty {
            y = anatomy(ctx, fb, L, m, c, y, w)
        }
        return composerActions(ctx, fb, L, m, hex, c, y + 2, w)
    }

    /// A small section label with a "?" at the right; tapping it folds the explanation in or out.
    fileprivate static func helpLabel(_ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel, _ c: Int, _ top: Int,
                                      _ w: Int, _ title: String, _ id: String, _ text: String) -> Int {
        let mark: String = "?"
        let bw: Int = VFDText.width(mark) + 8
        var y: Int = VFDW.label(fb, L, c, top, w - bw - 6, title, color: VFDInk.highlight)
        let row: Int = y - VFDW.labelH
        let open: Bool = m.ui.string(VFDLabKeys.help) == id
        let x: Int = c + w - bw
        if open {
            fb.fill(x, row - 2, bw, 11, VFDInk.highlight)
            fb.text(x + 4, row, mark, .small, VFDInk.unlit)
        } else {
            fb.box(x, row - 2, bw, 11, VFDInk.dim)
            fb.text(x + 4, row, mark, .small, VFDInk.text)
        }
        let ui: VFDUIState = m.ui
        VFDW.tap(fb, x - 6, row - 3, bw + 6, 13, "help:" + id, action: {
            ui.setString(VFDLabKeys.help, open ? "" : id)
        })
        if open {
            y = note(fb, c, y, w, text, VFDInk.text)
        }
        return y
    }

    /// WHAT THE BAND WILL DO: the verdict from the band's own engine, its cautions, the size.
    fileprivate static func checkCard(_ fb: VFDFrameBuffer, _ facts: VFDLabFacts, _ hex: String, _ c: Int,
                                      _ top: Int, _ w: Int) -> Int {
        let check: BandCheck = facts.check
        let bad: Bool = check.level == BandCheck.Level.bad
        let ic: Int = c + 5
        let iw: Int = w - 10
        let y: Int = top + 1
        var r: Int = y + 4
        fb.text(ic, r, "WHAT THE BAND WILL DO", .small, VFDInk.dim)
        r += VFDW.line + 1
        for ln in VFDLabText.wrapLines(VFDW.upper(check.headline), iw - 4, maxLines: 3) {
            if bad {
                VFDW.alarmText(fb, ic, r, ln)
            } else {
                fb.text(ic, r, ln, .small, VFDInk.highlight)
            }
            r += VFDW.line
        }
        for line in check.notes {
            for ln in VFDLabText.wrap(line, iw) {
                fb.text(ic, r, ln, .small, VFDInk.text)
                r += VFDW.line
            }
        }
        fb.text(ic, r, "\(hex.count / 2) BYTES", .small, VFDInk.dim)
        r += VFDW.line
        let bottom: Int = r - VFDW.line + 7 + 4
        var border: UInt8 = check.level == BandCheck.Level.ok ? VFDInk.highlight : VFDInk.dim
        if bad {
            border = fb.alarmInverted ? VFDInk.highlight : VFDInk.alarm
        }
        fb.box(c, y, w, bottom - y + 1, border)
        return bottom + 1 + VFDW.gap
    }

    fileprivate static func startSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                         _ hex: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let list: [VFDLabStart] = starts(true)
        var selected: Int = -1
        var index: Int = 0
        for s in list {
            if s.hex == hex && selected < 0 { selected = index }
            index += 1
        }
        let value: String = selected >= 0 ? list[selected].name : "Your own packet"
        var y: Int = helpLabel(fb, L, m, c, top, w, "1 · START FROM", "start", VFDLabHelp.start)
        ghostButton(fb, c, y, "SEE THEM ALL PLAY", action: {
            VFDLabScreen.openGallery(ctx, "looks")
        })
        y += VFDW.ctrlH + VFDW.gap
        return pickerRow(fb, c, y, w, "LOOK", value, action: {
            let options: [(Int, String)] = VFDLabOptions.indexed(list.map { (s: VFDLabStart) -> String in s.name })
            VFDLabScreen.openPicker(ctx, "START FROM", options, selected, { (picked: Int) -> Void in
                if picked < 0 || picked >= list.count { return }
                VFDLabScreen.setPacket(ctx, list[picked].hex, "Started from " + list[picked].name)
            })
        })
    }

    fileprivate static func coloursSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                           _ hex: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = helpLabel(fb, L, m, c, top, w, "2 · COLOURS", "colours", VFDLabHelp.colours)
        let layouts: [BandComposer.Layout] = BandComposer.Layout.allCases
        let cur = BandComposer.colours(hex)
        var layoutName: String = BandComposer.Layout.none.label
        var selected: Int = layouts.firstIndex(of: BandComposer.Layout.none) ?? -1
        var have: [Int] = []
        if let now = cur {
            have = now.colours
            if let layout = now.layout {
                layoutName = layout.label
                selected = layouts.firstIndex(of: layout) ?? -1
            } else {
                layoutName = "Custom · \(now.colours.count) colour" + (now.colours.count == 1 ? "" : "s")
                selected = -1
            }
        }
        y = pickerRow(fb, c, y, w, "LAYOUT", layoutName, action: {
            let options: [(Int, String)] = VFDLabOptions.indexed(layouts.map { (l: BandComposer.Layout) -> String in l.label })
            let seed: [Int] = have.isEmpty ? [0x1B, 0x15, 0x19, 0x16, 0x04] : have
            VFDLabScreen.openOptionGallery(ctx, "Layout", hex, options, { (picked: Int) -> String? in
                if picked < 0 || picked >= layouts.count { return nil }
                return BandComposer.settingColours(hex, layouts[picked], seed)
            })
        })
        guard let now = cur else { return y }
        let custom: [Int: BandComposer.SlotRGB] = BandComposer.customColours(hex)
        var k: Int = 0
        for field in now.step.fields where field.kind == StepField.Kind.palette {
            if k >= now.colours.count { break }
            let current: Int = now.colours[k]
            let slot: String = now.layout?.slotLabel(k) ?? field.label
            var value: String = "#" + String(format: "%02X", current)
            if let s = BandComposer.slotOfColour(hex, k), let rgb = custom[s] {
                value = "RGB #" + BandComposer.displayHex(rgb)
            }
            let step: ProgramStep = now.step
            let which: StepField = field
            let stepStart: Int = step.start
            let fieldOffset: Int = which.offset
            y = pickerRow(fb, c, y, w, slot, value, action: {
                VFDLabScreen.openGallery(ctx, "colour:\(stepStart):\(fieldOffset)")
            })
            k += 1
        }
        return y
    }

    fileprivate static func motionSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                          _ hex: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = helpLabel(fb, L, m, c, top, w, "3 · MOTION", "motion", VFDLabHelp.motion)
        ghostButton(fb, c, y, "SEE EVERY MOTION PLAY", action: {
            VFDLabScreen.openGallery(ctx, "motions")
        })
        y += VFDW.ctrlH + VFDW.gap
        let motion: BandComposer.Motion = BandComposer.motion(hex)
        let choices: [BandBlocks.MotionChoice] = BandBlocks.motions
        let selected: Int = choices.firstIndex(where: { (ch: BandBlocks.MotionChoice) -> Bool in ch.motion == motion }) ?? -1
        y = pickerRow(fb, c, y, w, "MOTION", BandBlocks.motionName(motion), action: {
            VFDLabScreen.openGallery(ctx, "motions")
        })
        _ = selected
        y = scenesRows(ctx, fb, hex, c, y, w)
        y = storedRow(ctx, fb, hex, c, y, w)
        y = longEffectRow(ctx, fb, hex, c, y, w)
        return motionFacts(ctx, fb, hex, c, y, w)
    }

    /// STORED ON BAND: send this program to the band to keep (opcode 14), and call a kept one
    /// from any packet - an effect longer than one packet.
    fileprivate static func storedRow(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ hex: String, _ c: Int, _ top: Int,
                                      _ w: Int) -> Int {
        var known: Int = 0
        for id in BandStored.ids where BandStored.known(id) != nil { known += 1 }
        return pickerRow(fb, c, top, w, "STORED ON BAND", known == 0 ? "NONE YET" : "\(known) KEPT", action: {
            var items: [VFDMenuItem] = []
            for ln in VFDLabText.wrap("The band can keep 17 program bytes and run them later like a built-in. Store this effect, then build a new packet that USES it and adds more.", ctx.L.width - 8) {
                items.append(VFDMenuItem(ln, enabled: false, action: {}))
            }
            for id in BandStored.ids {
                let slot: Int = id
                let name: String = VFDW.upper(BandStored.name(slot))
                items.append(VFDMenuItem(menuLabel(ctx, "SEND THIS TO THE BAND AS " + name, ""), action: {
                    guard let program = BandStored.program(hex), let store = BandStored.storePacket(program, id: slot) else {
                        VFDLabScreen.setPacketMessage(ctx, "Too long to store: the band keeps 17 program bytes (colours + motion, without the buzz)")
                        return
                    }
                    ctx.tx.transmit(hex: store, label: "Store " + BandStored.name(slot))
                    BandStored.remember(slot, program)
                    VFDLabScreen.setPacketMessage(ctx, BandStored.name(slot) + " sent to the band — now USE it in any packet")
                }))
                if BandStored.known(slot) != nil {
                    items.append(VFDMenuItem(menuLabel(ctx, "USE " + name + " IN THIS PACKET", ""), action: {
                        VFDLabScreen.setPacket(ctx, BandStored.callPacket(hex, id: slot), "This packet now runs " + BandStored.name(slot) + " — add steps after it")
                    }))
                    items.append(VFDMenuItem(menuLabel(ctx, "FORGET " + name, ""), action: {
                        BandStored.remember(slot, nil)
                        VFDLabScreen.setPacketMessage(ctx, BandStored.name(slot) + " forgotten by the app (the band keeps it until it is overwritten)")
                    }))
                }
            }
            items.append(VFDMenuItem(menuLabel(ctx, "BUILD A LONG EFFECT (TWO PARTS)", ""), action: {
                VFDLabScreen.openSubPage(ctx, "longeffect")
            }))
            ctx.menu(title: "STORED ON BAND", items: items, selected: nil)
        })
    }

    /// SCENES: a looping sequence of looks, each held for a while. One row per scene (its hold),
    /// its colours under it, and + ADD SCENE.
    fileprivate static func scenesRows(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ hex: String, _ c: Int, _ top: Int,
                                       _ w: Int) -> Int {
        var y: Int = top
        guard let scenes = BandScenes.scenes(hex) else {
            ghostButton(fb, c, y, "MAKE A SCENE SEQUENCE", action: {
                if let next = BandScenes.starting(hex) {
                    VFDLabScreen.setPacket(ctx, next, "Two scenes that take turns — set each one's colours and time below")
                } else {
                    VFDLabScreen.setPacketMessage(ctx, "These colours are too long for a sequence — pick a simpler layout first")
                }
            })
            return y + VFDW.ctrlH + VFDW.gap
        }
        for (n, scene) in scenes.enumerated() {
            let index: Int = n
            let last: Bool = n == scenes.count - 1
            y = pickerRow(fb, c, y, w, "SCENE \(n + 1) OF \(scenes.count)", "HOLD " + BandScenes.holdText(scene.hold), action: {
                var options: [(Int, String)] = []
                for h in BandScenes.holdOptions {
                    let real: Int = BandScenes.roundedHold(h, last: last)
                    if !options.contains(where: { (o: (Int, String)) -> Bool in o.0 == real }) {
                        options.append((real, "Hold " + BandScenes.holdText(real)))
                    }
                }
                if scenes.count > 1 { options.append((-1, "Remove this scene")) }
                VFDLabScreen.openOptionGallery(ctx, "Scene \(index + 1)", hex, options, { (picked: Int) -> String? in
                    var edit: [BandScenes.Scene] = scenes
                    if picked == -1 { edit.remove(at: index) } else { edit[index].hold = picked }
                    return BandScenes.setting(hex, edit)
                })
            })
            if let step = BandScenes.colourStep(hex, n) {
                let stepStart: Int = step.start
                let body: [UInt8] = BandComposer.locate(hex)?.body ?? []
                for field in step.fields where field.kind == StepField.Kind.palette {
                    let offset: Int = field.offset
                    let at: Int = stepStart + offset
                    let code: String = at < body.count ? "#" + String(format: "%02X", Int(body[at]) & 0x1F) : ""
                    y = pickerRow(fb, c + 6, y, w - 6, field.label, code, action: {
                        VFDLabScreen.openGallery(ctx, "colour:\(stepStart):\(offset)")
                    })
                }
            }
        }
        ghostButton(fb, c, y, "+ ADD SCENE", action: {
            var edit: [BandScenes.Scene] = scenes
            if let tail = scenes.last {
                edit.append(BandScenes.Scene(colour: BandScenes.variation(of: tail.colour), hold: tail.hold))
            }
            if let next = BandScenes.setting(hex, edit) {
                VFDLabScreen.setPacket(ctx, next, "Scene \(edit.count) added")
            } else {
                VFDLabScreen.setPacketMessage(ctx, "No room: a sequence is 19 bytes at most — use one-colour scenes for up to six")
            }
        })
        return y + VFDW.ctrlH + VFDW.gap
    }

    /// One timing picker: `kind`'s options, the current one named, applied through `change`.
    fileprivate static func timingPicker(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ c: Int, _ y: Int, _ w: Int,
                                         _ label: String, _ kind: StepField.Kind, _ current: Int, _ hex: String,
                                         _ timing: BandComposer.Timing,
                                         _ change: @escaping (inout BandComposer.Timing, Int) -> Void) -> Int {
        var options: [(Int, String)] = []
        var value: String = ""
        for o in BandComposer.options(StepField(offset: 0, kind: kind, label: label)) {
            options.append((o.value, o.label))
            if o.value == current { value = o.label }
        }
        if value.isEmpty {
            value = kind == StepField.Kind.startDelay ? "After " + BandComposer.seconds(current * 20) : "\(current)"
        }
        return pickerRow(fb, c, y, w, label, value, action: {
            VFDLabScreen.openOptionGallery(ctx, label, hex, options, { (picked: Int) -> String? in
                var t: BandComposer.Timing = timing
                change(&t, picked)
                return BandComposer.settingTiming(hex, t)
            })
        })
    }

    fileprivate static func timingSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                          _ hex: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = helpLabel(fb, L, m, c, top, w, "4 · TIMING", "timing", VFDLabHelp.timing)
        guard let t = BandComposer.timing(hex) else { return y }
        y = timingPicker(ctx, fb, c, y, w, "SPEED", StepField.Kind.speed, t.speed, hex, t,
                         { (x: inout BandComposer.Timing, v: Int) -> Void in x.speed = v })
        y = timingPicker(ctx, fb, c, y, w, "PLAYS", StepField.Kind.repeats, t.repeats, hex, t,
                         { (x: inout BandComposer.Timing, v: Int) -> Void in x.repeats = v })
        y = timingPicker(ctx, fb, c, y, w, "FADE", StepField.Kind.fade, t.fade, hex, t,
                         { (x: inout BandComposer.Timing, v: Int) -> Void in x.fade = v })
        y = timingPicker(ctx, fb, c, y, w, "START", StepField.Kind.startDelay, t.startDelay, hex, t,
                         { (x: inout BandComposer.Timing, v: Int) -> Void in x.startDelay = v })
        y = timingPicker(ctx, fb, c, y, w, "HOLD", StepField.Kind.hold, t.hold, hex, t,
                         { (x: inout BandComposer.Timing, v: Int) -> Void in x.hold = v })
        return note(fb, c, y + 1, w, VFDW.upper(t.summary), VFDInk.dim)
    }

    fileprivate static func buzzSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                        _ hex: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = helpLabel(fb, L, m, c, top, w, "5 · BUZZ", "buzz", VFDLabHelp.buzz)
        let current: Int = BandComposer.buzz(hex)
        y = pickerRow(fb, c, y, w, "BUZZ", BandBlocks.buzzLabel(current), action: {
            let options: [(Int, String)] = BandBlocks.buzzOptions.map { (o: (value: Int, label: String)) -> (Int, String) in (o.value, o.label) }
            VFDLabScreen.openPicker(ctx, "BUZZ", options, current, { (picked: Int) -> Void in
                // The phone plays the pattern as it is picked, pulse for pulse.
                BandBuzzPlayer.play(picked)
                VFDLabScreen.setPacket(ctx, BandComposer.settingBuzz(hex, picked))
            })
        })
        if current >= 1 && current <= 11 {
            ghostButton(fb, c, y, "FEEL THIS BUZZ ON THE PHONE", action: {
                BandBuzzPlayer.play(current)
            })
            y += VFDW.ctrlH + VFDW.gap
        }
        return y
    }

    fileprivate static func reachSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                         _ hex: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = helpLabel(fb, L, m, c, top, w, "6 · WHO GETS IT", "reach", VFDLabHelp.reach)
        // RANGE: how strong the signal must be (the wake record's strength byte).
        let dbm: Int? = BandComposer.rangeDbm(hex)
        var ranges: [(Int, String)] = [(0, "No wake record")]
        for o in BandComposer.rangeOptions { ranges.append((o.dbm, o.label)) }
        var rangeName: String = "No wake record"
        if let now = dbm {
            rangeName = "\(now) dBm"
            for o in BandComposer.rangeOptions where o.dbm == now { rangeName = o.label }
        }
        y = pickerRow(fb, c, y, w, "RANGE", rangeName, action: {
            VFDLabScreen.openPicker(ctx, "RANGE", ranges, dbm ?? 0, { (picked: Int) -> Void in
                VFDLabScreen.setPacket(ctx, BandComposer.settingRange(hex, picked == 0 ? nil : picked))
            })
        })
        if dbm != nil {
            for field in BandComposer.WakeField.allCases {
                let f: BandComposer.WakeField = field
                let now: Int = BandComposer.wakeValue(hex, f) ?? 0
                let options: [(Int, String)] = f.options.map { (o: (value: Int, label: String)) -> (Int, String) in (o.value, o.label) }
                y = pickerRow(fb, c, y, w, f.label, VFDLabOptions.name(options, now), action: {
                    VFDLabScreen.openPicker(ctx, f.label, options, now, { (picked: Int) -> Void in
                        VFDLabScreen.setPacket(ctx, BandComposer.settingWake(hex, f, picked))
                    })
                })
            }
        }
        // REPEAT GUARD: the zero-length E0…E3 marker.
        let channel: Int = BandComposer.channel(hex)
        let channels: [(Int, String)] = [(0, "None"), (1, "Marker E1"), (2, "Marker E2"), (3, "Marker E3"), (4, "Marker E0")]
        y = pickerRow(fb, c, y, w, "REPEAT GUARD", VFDLabOptions.name(channels, channel), action: {
            VFDLabScreen.openPicker(ctx, "REPEAT GUARD", channels, channel, { (picked: Int) -> Void in
                VFDLabScreen.setPacket(ctx, BandComposer.settingChannel(hex, picked))
            })
        })
        return y
    }

    /// The program as the band reads it: one boxed row per step (its bytes, what it is, what it
    /// does). A tap opens the step's menu.
    fileprivate static func stepsSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                         _ facts: VFDLabFacts, _ hex: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = helpLabel(fb, L, m, c, top, w, "7 · EVERY STEP — TAP TO CHANGE", "steps", VFDLabHelp.steps)
        let hexW: Int = VFDText.width("00000000") + 2
        let tx: Int = c + 4 + hexW + 6
        let tw: Int = c + w - tx - 4
        var index: Int = 0
        for step in facts.steps {
            let shown: String = step.hex.isEmpty ? "—" : VFDLabText.fitMiddle(step.hex, hexW)
            var lines: [String] = VFDLabText.wrapLines(step.detail, tw, maxLines: 3)
            if lines.isEmpty { lines = [""] }
            let h: Int = 3 + VFDW.line + (lines.count - 1) * VFDW.line + 7 + 3
            fb.box(c, y, w, h, VFDInk.dim)
            fb.text(c + 4, y + 3, shown, .small, VFDInk.text)
            fb.textFit(tx, y + 3, VFDW.upper(step.title), tw, .small, VFDInk.highlight)
            var r: Int = y + 3 + VFDW.line
            for ln in lines {
                fb.text(tx, r, ln, .small, VFDInk.dim)
                r += VFDW.line
            }
            let at: Int = index
            VFDW.tap(fb, c, y, w, h, "step:\(index)", action: {
                VFDLabScreen.stepMenu(ctx, hex, at)
            })
            y += h + 2
            index += 1
        }
        return y + VFDW.gap
    }

    /// ADD A STEP and, after a change, UNDO.
    fileprivate static func composerActions(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                            _ hex: String, _ c: Int, _ y: Int, _ w: Int) -> Int {
        var x: Int = c
        if BandComposer.locate(hex) != nil {
            let lab: String = "ADD A STEP"
            let bw: Int = VFDText.width(lab) + 12
            VFDW.button(fb, L, c, y, bw, lab, action: {
                VFDLabScreen.addStepMenu(ctx, hex)
            })
            x = c + bw + 4
        }
        let before: String = m.ui.string(VFDLabKeys.composerUndo)
        if !before.isEmpty && before != hex {
            ghostButton(fb, x, y, "UNDO", action: {
                VFDLabScreen.undoPacket(ctx)
            })
        }
        return y + VFDW.ctrlH + VFDW.gap
    }

    fileprivate static func addStepMenu(_ ctx: VFDContext, _ hex: String) {
        var items: [VFDMenuItem] = []
        for choice in BandBlocks.addableSteps {
            let bytes: [UInt8] = choice.bytes
            let name: String = choice.name
            items.append(VFDMenuItem(menuLabel(ctx, name, ""), action: {
                if let next = BandComposer.appendingStep(hex, bytes) {
                    VFDLabScreen.setPacket(ctx, next, "Added " + name)
                } else {
                    VFDLabScreen.setPacketMessage(ctx, "No room for another step (31 bytes at most)")
                }
            }))
        }
        ctx.menu(title: "ADD A STEP", items: items, selected: nil)
    }

    fileprivate static func setPacketMessage(_ ctx: VFDContext, _ msg: String) {
        var st: VFDLabState = resolve(ctx)
        st.loadMsg = msg
        saveState(ctx, st)
    }

    /// The step's current form in `hex` (steps are found again by position after every edit).
    fileprivate static func stepAt(_ hex: String, _ index: Int) -> ProgramStep? {
        let steps: [ProgramStep] = BandComposer.steps(hex)
        return index >= 0 && index < steps.count ? steps[index] : nil
    }

    /// A step's menu: what it is now, then each part it has (one part: its choices directly),
    /// TYPE ITS BYTES, REMOVE.
    fileprivate static func stepMenu(_ ctx: VFDContext, _ hex: String, _ index: Int) {
        guard let step = stepAt(hex, index) else { return }
        var items: [VFDMenuItem] = []
        var selected: Int? = nil
        items.append(VFDMenuItem(menuLabel(ctx, "NOW " + (step.hex.isEmpty ? "—" : step.hex) + " · " + step.detail, ""),
                                 enabled: false, action: {}))
        if step.fields.count == 1, let only = step.fields.first, only.kind != StepField.Kind.value,
           only.kind != StepField.Kind.palette {
            let rows: VFDLabMenuRows = stepFieldRows(ctx, hex, index, step, only)
            if let cur = rows.current { selected = items.count + cur }
            items.append(contentsOf: rows.items)
        } else {
            for field in step.fields {
                let f: StepField = field
                let v: Int = BandComposer.value(hex, step, f) ?? 0
                var caption: String = String(format: "%02X", v)
                var swatch: VFDRGB? = nil
                for o in BandComposer.options(f) where o.value == v { caption = o.label }
                if let pid = f.param { caption = BandParams.valueText(pid, v) }
                if f.kind == StepField.Kind.palette { swatch = VFDColors.starlightGlow(v) }
                let label: String = menuLabel(ctx, f.label + ": " + caption, " →", swatch: swatch != nil)
                items.append(VFDMenuItem(label, rgb: swatch, action: {
                    VFDLabScreen.stepFieldMenu(ctx, hex, index, f)
                }))
            }
        }
        if step.length > 0 {
            items.append(VFDMenuItem(menuLabel(ctx, "TYPE ITS BYTES…", ""), action: {
                ctx.prompt(title: VFDW.upper(step.title), message: "Hex bytes for this step. The band's verdict updates at once.",
                           text: step.hex, keyboard: .hex) { (typed: String) -> Void in
                    let digits: String = typed.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }
                    if digits.isEmpty || digits.count % 2 != 0 { return }
                    let bytes: [UInt8] = HexUtils.hexToBytes(digits)
                    if bytes.isEmpty { return }
                    if let next = BandComposer.replacingStep(hex, step, with: bytes) {
                        VFDLabScreen.setPacket(ctx, next)
                    } else {
                        VFDLabScreen.setPacketMessage(ctx, "That does not fit (31 bytes at most)")
                    }
                }
            }))
        }
        if step.start >= 2 && step.length > 0 {
            items.append(VFDMenuItem("REMOVE THIS STEP", destructive: true, action: {
                VFDLabScreen.setPacket(ctx, BandComposer.removingStep(hex, step), "Removed " + step.title)
            }))
        }
        ctx.menu(title: VFDW.upper(step.title), items: items, selected: selected)
    }

    /// One part of a step: its choices (a colour with its swatch, the current one ticked), or a
    /// prompt for a plain value.
    fileprivate static func stepFieldMenu(_ ctx: VFDContext, _ hex: String, _ index: Int, _ field: StepField) {
        guard let step = stepAt(hex, index) else { return }
        if field.kind == StepField.Kind.palette {
            openGallery(ctx, "colour:\(step.start):\(field.offset)")
            return
        }
        if field.kind == StepField.Kind.value, field.param != nil, !BandComposer.options(field).isEmpty {
            var options: [(Int, String)] = []
            for o in BandComposer.options(field) { options.append((o.value, o.label)) }
            let typeByte: () -> Void = {
                let v: Int = BandComposer.value(hex, step, field) ?? 0
                ctx.prompt(title: VFDW.upper(field.label), message: "One byte, two hex digits (00–FF).",
                           text: String(format: "%02X", v), keyboard: .hex) { (typed: String) -> Void in
                    let digits: String = String(typed.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }.prefix(2))
                    guard digits.count == 2, let value = Int(digits, radix: 16) else { return }
                    VFDLabScreen.setPacket(ctx, BandComposer.setting(hex, step, field, to: value))
                }
            }
            openOptionGallery(ctx, field.label, hex, options, extras: [(label: "TYPE A BYTE…", action: typeByte)], { (value: Int) -> String? in
                return BandComposer.setting(hex, step, field, to: value)
            })
            return
        }
        if field.kind == StepField.Kind.value {
            let v: Int = BandComposer.value(hex, step, field) ?? 0
            ctx.prompt(title: VFDW.upper(field.label), message: "One byte, two hex digits (00–FF).",
                       text: String(format: "%02X", v), keyboard: .hex) { (typed: String) -> Void in
                let digits: String = String(typed.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }.prefix(2))
                guard digits.count == 2, let value = Int(digits, radix: 16) else { return }
                VFDLabScreen.setPacket(ctx, BandComposer.setting(hex, step, field, to: value))
            }
            return
        }
        var options: [(Int, String)] = []
        for o in BandComposer.options(field) { options.append((o.value, o.label)) }
        if options.isEmpty || field.kind == StepField.Kind.buzz {
            // A buzz cannot be shown as lights: it stays a list.
            let rows: VFDLabMenuRows = stepFieldRows(ctx, hex, index, step, field)
            var items: [VFDMenuItem] = rows.items
            items.append(VFDMenuItem("← BACK", action: {
                VFDLabScreen.stepMenu(ctx, hex, index)
            }))
            ctx.menu(title: VFDW.upper(step.title + " · " + field.label), items: items, selected: rows.current)
            return
        }
        openOptionGallery(ctx, step.title + " · " + field.label, hex, options, { (value: Int) -> String? in
            return BandComposer.setting(hex, step, field, to: value)
        })
    }

    fileprivate static func stepFieldRows(_ ctx: VFDContext, _ hex: String, _ index: Int, _ step: ProgramStep,
                                          _ field: StepField) -> VFDLabMenuRows {
        let now: Int = BandComposer.value(hex, step, field) ?? -1
        var items: [VFDMenuItem] = []
        var current: Int? = nil
        for o in BandComposer.options(field) {
            let isCurrent: Bool = o.value == now
            if isCurrent && current == nil { current = items.count }
            var swatch: VFDRGB? = nil
            if field.kind == StepField.Kind.palette { swatch = VFDColors.starlightGlow(o.value) }
            let label: String = menuLabel(ctx, o.label, isCurrent ? " ✓" : "", swatch: swatch != nil)
            let value: Int = o.value
            items.append(VFDMenuItem(label, rgb: swatch, action: {
                VFDLabScreen.setPacket(ctx, BandComposer.setting(hex, step, field, to: value))
            }))
        }
        return VFDLabMenuRows(items: items, current: current)
    }

    /// The preview's text column for a packet with an effect: the band's verdict, what it is made
    /// of, the buzz, the colours.
    fileprivate static func composerPreviewLines(_ hex: String, _ tw: Int, _ time: Double) -> [VFDLabLine] {
        let facts: VFDLabFacts = VFDLabFacts.of(hex)
        var out: [VFDLabLine] = []
        out.append(VFDLabLine(text: "TAP BAND TO SEND", color: VFDInk.dim, legend: [], isLegend: false))
        let bad: Bool = facts.check.level == BandCheck.Level.bad
        for ln in VFDLabText.wrapLines(VFDW.upper(facts.check.headline), tw, maxLines: 2) {
            out.append(VFDLabLine(text: ln, color: bad ? VFDInk.alarm : VFDInk.highlight, legend: [], isLegend: false))
        }
        let cur = BandComposer.colours(hex)
        var parts: String = cur?.layout?.label ?? (cur == nil ? "Own colours" : "Custom colours")
        parts += " · " + BandBlocks.motionName(BandComposer.motion(hex))
        for ln in VFDLabText.wrapLines(VFDW.upper(parts), tw, maxLines: 2) {
            out.append(VFDLabLine(text: ln, color: VFDInk.dim, legend: [], isLegend: false))
        }
        let buzz: Int = BandComposer.buzz(hex)
        if buzz > 0 {
            let on: Bool = VFDColors.buzzOn(time)
            out.append(VFDLabLine(text: VFDW.upper(BandBlocks.buzzLabel(buzz)), color: on ? VFDInk.highlight : VFDInk.dim,
                                  legend: [], isLegend: false))
        }
        if let now = cur {
            var items: [VFDLabLegend] = []
            var seen: Set<Int> = []
            for idx in now.colours where !seen.contains(idx) {
                seen.insert(idx)
                let name: String = VFDW.upper(StarlightColors.nameFor(idx))
                items.append(VFDLabLegend(rgb: idx == 0x1D ? nil : VFDColors.starlightGlow(idx), name: name))
            }
            if !items.isEmpty {
                out.append(VFDLabLine(text: "", color: VFDInk.text, legend: items, isLegend: true))
            }
        }
        return out
    }
}

// MARK: - Gallery (live band faces to pick from)

/// A picker shown as live band faces: one tile per choice, each playing the packet with that
/// choice made. Built once when it opens.
@MainActor
private final class VFDLabOptionGallery {
    static let shared: VFDLabOptionGallery = VFDLabOptionGallery()
    var title: String = ""
    var note: String = ""
    var tiles: [VFDLabStart] = []
    var messages: [String] = []
    var selectedHex: String = ""
    var extras: [(label: String, action: () -> Void)] = []
    /// A 00...7F value to drag: its reading at any position and what to do on release.
    var sliderText: ((Int) -> String)? = nil
    var sliderValue: Int = 0
    var sliderCommit: ((Int) -> Void)? = nil
    init() {}
}

extension VFDLabScreen {
    /// Open a picker as a gallery: every option is a tile that plays `hex` with the option applied.
    /// Options that do not fit in the packet are left out.
    fileprivate static func openOptionGallery(_ ctx: VFDContext, _ title: String, _ hex: String,
                                              _ options: [(Int, String)], note: String = "",
                                              extras: [(label: String, action: () -> Void)] = [],
                                              _ apply: (Int) -> String?) {
        let g: VFDLabOptionGallery = VFDLabOptionGallery.shared
        g.title = VFDW.upper(title)
        g.note = note
        g.tiles = []
        g.messages = []
        g.selectedHex = HexUtils.canonicalHex(hex).uppercased()
        g.extras = extras
        g.sliderText = nil
        g.sliderCommit = nil
        for o in options {
            guard let made = apply(o.0) else { continue }
            g.tiles.append(VFDLabStart(name: o.1, hex: HexUtils.canonicalHex(made).uppercased()))
            g.messages.append(title + ": " + o.1)
        }
        openGallery(ctx, "options")
    }
}

/// Timelines and tile lists for the gallery, kept between frames (the body is drawn 60 times a second).
@MainActor
private final class VFDLabGalleryCache {
    static let shared: VFDLabGalleryCache = VFDLabGalleryCache()

    var timelines: [String: BandTimeline] = [:]
    var dark: Set<String> = []
    var tilesKey: String = ""
    var tiles: [VFDLabStart] = []

    init() {}

    /// The five LEDs of `hex` at `time`, looping with a short dark gap; nil = off.
    func leds(_ hex: String, _ time: Double) -> [VFDRGB?] {
        if dark.contains(hex) { return Array(repeating: nil, count: 5) }
        var tl: BandTimeline? = timelines[hex]
        if tl == nil {
            if timelines.count > 300 { timelines.removeAll() }
            tl = BandFrameGenerator.timeline(fromHex: hex)
            if let made = tl {
                timelines[hex] = made
            } else {
                dark.insert(hex)
                return Array(repeating: nil, count: 5)
            }
        }
        guard let t = tl else { return Array(repeating: nil, count: 5) }
        let loop: Double = Double(max(1, t.totalMs + 600))
        let ms: Int = time.isFinite ? Int((time * 1000).truncatingRemainder(dividingBy: loop).magnitude) : 0
        return t.leds(atMs: ms).map { (c: BandRGB) -> VFDRGB? in
            if c.isOff { return nil }
            let d = c.display
            return VFDRGB(unitRed: d.r, green: d.g, blue: d.b)
        }
    }
}

extension VFDLabScreen {
    fileprivate static func openGallery(_ ctx: VFDContext, _ kind: String) {
        labUI(ctx).setString(VFDLabKeys.gallery, kind)
    }

    /// The gallery's tiles: the starting looks, or this packet with each motion applied.
    fileprivate static func galleryTiles(_ kind: String, _ hex: String, _ extended: Bool) -> [VFDLabStart] {
        let cache: VFDLabGalleryCache = VFDLabGalleryCache.shared
        let key: String = kind + "|" + hex + "|" + (extended ? "x" : "s")
        if cache.tilesKey == key { return cache.tiles }
        var out: [VFDLabStart] = []
        if kind == "motions" {
            for ch in BandBlocks.motions {
                guard let h = BandComposer.settingMotion(hex, ch.motion) else { continue }
                var own: Bool = false
                if case BandComposer.Motion.builtIn(let id) = ch.motion {
                    own = !(BandBlocks.builtIn(id)?.usesColours ?? true)
                }
                out.append(VFDLabStart(name: own ? ch.name + " (own colours)" : ch.name, hex: h))
            }
        } else {
            out = starts(true)
        }
        cache.tilesKey = key
        cache.tiles = out
        return out
    }

    /// The colour grid: the band's 32 palette entries as blocks in their true colour with their
    /// hex code, 8 to a row. A tap sets the colour byte the grid was opened for.
    fileprivate static func colourPage(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                       _ kind: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let hex: String = HexUtils.canonicalHex(m.built).uppercased()
        let ui: VFDUIState = m.ui
        let parts: [String] = kind.components(separatedBy: ":")
        let stepStart: Int = parts.count > 1 ? (Int(parts[1]) ?? -1) : -1
        let fieldOffset: Int = parts.count > 2 ? (Int(parts[2]) ?? -1) : -1
        var y: Int = top
        let backEnd: Int = ghostButton(fb, c, y, "← BACK", action: {
            ui.setString(VFDLabKeys.gallery, "")
        })
        fb.textFit(backEnd + 6, y + VFDW.ctrlText, "PICK A COLOUR", c + w - backEnd - 6, .small, VFDInk.highlight)
        y += VFDW.ctrlH + VFDW.gap + 2
        var target: ProgramStep? = nil
        var field: StepField? = nil
        for s in VFDLabFacts.of(hex).steps where s.start == stepStart {
            target = s
            for f in s.fields where f.offset == fieldOffset && f.kind == StepField.Kind.palette { field = f }
        }
        guard let step = target, let which = field else {
            return note(fb, c, y, w, "That colour is no longer in the packet.")
        }
        // The colour slot this byte fills, when it is the leading colour step: ANY COLOUR goes there.
        var slot: Int? = nil
        if let lead = BandComposer.colours(hex), lead.step.start == step.start {
            var k: Int = 0
            for f in step.fields where f.kind == StepField.Kind.palette {
                if f.offset == which.offset { slot = BandComposer.slotOfColour(hex, k) }
                k += 1
            }
        }
        let customNow: BandComposer.SlotRGB? = slot.flatMap { (s: Int) -> BandComposer.SlotRGB? in BandComposer.customColours(hex)[s] }
        let current: Int = customNow == nil ? (BandComposer.value(hex, step, which) ?? -1) : -1
        let cols: Int = 8
        let gap: Int = 3
        let bw: Int = (w - (cols - 1) * gap) / cols
        let bh: Int = bw + 10
        for i in 0..<32 {
            let x: Int = c + (i % cols) * (bw + gap)
            let ty: Int = y + (i / cols) * (bh + gap)
            let code: String = String(format: "%02X", i)
            if i == 0x1D {
                fb.box(x, ty, bw, bw, VFDInk.dim)
            } else if i == 0x1E || i == 0x1F {
                fb.box(x, ty, bw, bw, VFDInk.text)
                let mark: String = i == 0x1E ? "OWN" : "RND"
                fb.textFit(x + 2, ty + (bw - 7) / 2, mark, bw - 4, .small, VFDInk.text)
            } else {
                fb.fill(x, ty, bw, bw, fb.rgb(VFDColors.starlightGlow(i)))
            }
            if i == current {
                fb.box(x - 1, ty - 1, bw + 2, bh + 1, VFDInk.highlight)
            }
            fb.text(VFDW.cx(x, bw, code), ty + bw + 2, code, .small, i == current ? VFDInk.highlight : VFDInk.text)
            let picked: Int = i
            VFDW.tap(fb, x, ty, bw, bh, "colour:\(i)", action: {
                ui.setString(VFDLabKeys.gallery, "")
                // A palette colour replaces an any-colour value on the same slot.
                var base: String = hex
                if let s = slot, customNow != nil { base = BandComposer.settingCustomColour(hex, s, nil) ?? hex }
                VFDLabScreen.setPacket(ctx, BandComposer.setting(base, step, which, to: picked))
            })
        }
        y += 4 * (bh + gap) + VFDW.gap
        guard let target = slot else { return y }
        // ANY COLOUR: an RGB outside the palette, written straight into the colour slot.
        let nowHex: String = customNow.map { (c: BandComposer.SlotRGB) -> String in BandComposer.displayHex(c) } ?? ""
        y = pickerRow(fb, c, y, w, "ANY COLOUR", nowHex.isEmpty ? "TYPE RRGGBB" : "#" + nowHex, action: {
            ctx.prompt(title: "ANY COLOUR", message: "Six hex digits, RRGGBB — like FF8800. The band shows the nearest it can.",
                       text: nowHex, keyboard: .hex) { (typed: String) -> Void in
                guard let rgb = BandComposer.slotRGB(displayHex: typed) else {
                    VFDLabScreen.setPacketMessage(ctx, "A colour is six hex digits, like FF8800")
                    return
                }
                ui.setString(VFDLabKeys.gallery, "")
                if let next = BandComposer.settingCustomColour(hex, target, rgb) {
                    VFDLabScreen.setPacket(ctx, next, "Any colour #" + BandComposer.displayHex(rgb))
                } else {
                    VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for an RGB colour — remove a step first")
                }
            }
        })
        let quick: [String] = ["FF0000", "FF4000", "FF8800", "FFD000", "80FF00", "00FF60", "00FFD0", "0090FF", "4020FF", "A000FF", "FF00C0", "FF6090", "FFB0A0", "FFFFFF", "606060", "200800"]
        let qh: Int = bw
        for (i, q) in quick.enumerated() {
            let x: Int = c + (i % cols) * (bw + gap)
            let ty: Int = y + (i / cols) * (qh + gap)
            guard let rgb = BandComposer.slotRGB(displayHex: q) else { continue }
            let d = BandComposer.led(rgb).display
            fb.fill(x, ty, bw, qh, fb.rgb(VFDColors.rgb(d.r, d.g, d.b)))
            if customNow == rgb { fb.box(x - 1, ty - 1, bw + 2, qh + 2, VFDInk.highlight) }
            VFDW.tap(fb, x, ty, bw, qh, "anycolour:\(i)", action: {
                ui.setString(VFDLabKeys.gallery, "")
                if let next = BandComposer.settingCustomColour(hex, target, rgb) {
                    VFDLabScreen.setPacket(ctx, next, "Any colour #" + q)
                } else {
                    VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for an RGB colour — remove a step first")
                }
            })
        }
        return y + ((quick.count + cols - 1) / cols) * (qh + gap) + VFDW.gap
    }

    /// The whole body while a gallery is open: ← BACK, then a grid of tiles, each a small band face
    /// playing its packet and its name. A tap takes the tile.
    fileprivate static func galleryPage(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                        _ kind: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        if kind.hasPrefix("colour:") {
            return colourPage(ctx, fb, L, m, kind, c, top, w)
        }
        if kind == "showtune" {
            return showTunePage(ctx, fb, L, m, c, top, w)
        }
        if kind == "longeffect" {
            return longEffectPage(ctx, fb, L, m, c, top, w)
        }
        if kind.hasPrefix("gradcolour:") {
            return gradientColourPage(ctx, fb, L, m, kind, c, top, w)
        }
        if kind.hasPrefix("gradstrips:") {
            return gradientStripsPage(ctx, fb, L, m, kind, c, top, w)
        }
        let hex: String = HexUtils.canonicalHex(m.built).uppercased()
        let ui: VFDUIState = m.ui
        var y: Int = top
        let backEnd: Int = ghostButton(fb, c, y, "← BACK", action: {
            ui.setString(VFDLabKeys.gallery, "")
        })
        let og: VFDLabOptionGallery = VFDLabOptionGallery.shared
        let isOptions: Bool = kind == "options"
        let title: String = isOptions ? og.title + " — TAP ONE" : (kind == "motions" ? "MOTION — TAP ONE" : "START FROM — TAP ONE")
        fb.textFit(backEnd + 6, y + VFDW.ctrlText, title, c + w - backEnd - 6, .small, VFDInk.highlight)
        y += VFDW.ctrlH + VFDW.gap + 2
        if isOptions {
            if !og.note.isEmpty { y = note(fb, c, y, w, og.note) }
            if let reading = og.sliderText, let commit = og.sliderCommit {
                // Drag the bar; the value is applied when the finger lifts.
                let dragging: Bool = ui.bool("optSliderDrag")
                let shown: Int = dragging ? ui.int("optSliderValue") : og.sliderValue
                fb.textFit(c, y, VFDW.upper("SLIDE: " + reading(shown)), w, .small, VFDInk.highlight)
                y += VFDW.labelH
                let frac: Double = Double(max(0, min(0x7F, shown))) / 127.0
                _ = fb.ledBar(c, y, w, frac, marker: true, zone: (0.0, frac))
                fb.tap(c, y - 6, w, VFDW.tapRows, name: "slider:OPTION:bar", drag: { (fraction: Double, ended: Bool) in
                    let v: Int = max(0, min(0x7F, Int((min(max(fraction, 0.0), 1.0) * 127.0).rounded())))
                    if ended {
                        ui.setBool("optSliderDrag", false)
                        commit(v)
                    } else {
                        ui.setInt("optSliderValue", v)
                        ui.setBool("optSliderDrag", true)
                    }
                })
                y += VFDFrameBuffer.ledBarH + 3 + VFDW.gap
            }
            var n: Int = 0
            for extra in og.extras {
                let run: () -> Void = extra.action
                ghostButton(fb, c, y, extra.label, action: {
                    ui.setString(VFDLabKeys.gallery, "")
                    run()
                })
                y += VFDW.ctrlH + VFDW.gap
                n += 1
            }
        }
        let tiles: [VFDLabStart] = isOptions ? og.tiles : galleryTiles(kind, hex, m.extended)
        let face: Int = 29
        let cols: Int = max(2, min(4, w / 62))
        let gap: Int = 4
        let tileW: Int = (w - (cols - 1) * gap) / cols
        let tileH: Int = 4 + face + 3 + 2 * VFDW.line + 2
        let cache: VFDLabGalleryCache = VFDLabGalleryCache.shared
        var index: Int = 0
        for tile in tiles {
            let col: Int = index % cols
            let row: Int = index / cols
            let x: Int = c + col * (tileW + gap)
            let ty: Int = y + row * (tileH + gap)
            if rowVisible(fb, ty, tileH) {
                let selected: Bool = tile.hex == hex
                fb.box(x, ty, tileW, tileH, selected ? VFDInk.highlight : VFDInk.dim)
                let fx: Int = x + (tileW - face) / 2
                let fy: Int = ty + 4
                let leds: [VFDRGB?] = cache.leds(tile.hex, ctx.time)
                // The same face as the big one at the top, at tile size.
                if !VFDBandFace.draw(fb, fx, fy, leds, VFDBandFace.style, size: face) {
                    var z: Int = 0
                    for spot in VFDLabGeo.zoneSpot {
                        let lx: Int = fx + 2 + spot.c * 9
                        let ly: Int = fy + 2 + spot.r * 9
                        if z < leds.count, let rgb = leds[z] {
                            VFDW.led(fb, lx, ly, 0, size: 7, fill: rgb)
                        } else {
                            VFDW.led(fb, lx, ly, nil, size: 7)
                        }
                        z += 1
                    }
                }
                // The name on one line; a name wider than the tile runs past as a ticker.
                let label: String = VFDW.upper(tile.name)
                let ink: UInt8 = selected ? VFDInk.highlight : VFDInk.text
                let room: Int = tileW - 6
                let r: Int = fy + face + 3 + VFDW.line / 2
                let lw: Int = VFDText.width(label)
                if lw <= room {
                    fb.text(x + 3 + (room - lw) / 2, r, label, .small, ink)
                } else {
                    let period: Int = lw + 14
                    let shift: Int = Int(ctx.time * 18.0) % period
                    fb.pushClip(x + 3, r - 1, room, VFDW.line + 1)
                    fb.text(x + 3 - shift, r, label, .small, ink)
                    fb.text(x + 3 - shift + period, r, label, .small, ink)
                    fb.popClip()
                }
                let picked: VFDLabStart = tile
                let said: String = isOptions && index < og.messages.count ? og.messages[index]
                    : (kind == "motions" ? "Motion: " + picked.name : "Started from " + picked.name)
                VFDW.tap(fb, x, ty, tileW, tileH, "tile:\(index)", action: {
                    ui.setString(VFDLabKeys.gallery, "")
                    VFDLabScreen.setPacket(ctx, picked.hex, said)
                })
            }
            index += 1
        }
        fb.wantsAnimation = true
        let rows: Int = (tiles.count + cols - 1) / cols
        return y + rows * (tileH + gap) + VFDW.gap
    }
}

// MARK: - Edit group

extension VFDLabScreen {
    fileprivate static func editGroup(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                      _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = hairline(fb, c, top, w)
        y = packetFields(ctx, fb, L, m, c, y, w)
        y = inspector(ctx, fb, L, m, c, y, w)
        return actionSection(ctx, fb, L, m, c, y + 2, w)
    }

    /// HEX OUTPUT (value in dim), LABEL and, under them, the hex's BLE advertising reject reason.
    fileprivate static func packetFields(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                         _ c: Int, _ top: Int, _ w: Int) -> Int {
        let hex: String = m.state.hex
        let label: String = m.state.label
        var y: Int = VFDW.field(fb, L, c, top, w, "HEX OUTPUT", hex, placeholder: "HEX (8301…)",
                                name: "field:HEX OUTPUT", valueColor: VFDInk.dim, action: {
                                    ctx.prompt(title: "HEX OUTPUT", text: hex, keyboard: .hex) { (typed: String) -> Void in
                                        VFDLabScreen.setHexField(ctx, typed)
                                    }
                                })
        y = VFDW.field(fb, L, c, y, w, "LABEL", label, placeholder: "LABEL", name: "field:LABEL", action: {
            ctx.prompt(title: "LABEL", text: label, keyboard: .text) { (typed: String) -> Void in
                VFDLabScreen.setLabelField(ctx, typed)
            }
        })
        if let reason = m.reject {
            y += 2
            for ln in VFDLabText.wrapLines(reason, w - 4, maxLines: 2) {
                VFDW.alarmText(fb, c, y, ln)
                y += VFDW.line
            }
        }
        return y
    }

    /// LabPacketInspector: the header line, classification and colours; open: the VIBRATION
    /// stepper, RAW BYTES — tap to edit, the byte grid, the hint.
    fileprivate static func inspector(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                      _ c: Int, _ top: Int, _ w: Int) -> Int {
        let data: [String] = m.bytes
        let isOpen: Bool = m.inspectorOpen
        let ui: VFDUIState = m.ui
        var y: Int = top + 3
        let r: Int = y + VFDW.ctrlText
        if isOpen {
            VFDW.chevronUp(fb, c, r, VFDInk.dim)
        } else {
            VFDW.chevron(fb, c, r, false, VFDInk.dim)
        }
        let cnt: String = "\(data.count) B"
        fb.textRight(c + w - 1, r, cnt, .small, VFDInk.dim)
        fb.textFit(c + 11, r, "PACKET INSPECTOR", w - 11 - VFDText.width(cnt) - 6, .small, VFDInk.highlight)
        VFDW.tap(fb, c, y, w, VFDW.ctrlH, "inspector", action: {
            ui.toggleBool(VFDLabKeys.inspector)
        })
        y += VFDW.ctrlH
        if let classified = m.classified {
            let text: String = classified.label + " · " + classified.category.rawValue
            y = linesBlock(fb, c, y, VFDLabText.wrapLines(text, w, maxLines: 2), VFDInk.highlight) - VFDW.gap
            let colours: String = classified.colors.trimmingCharacters(in: .whitespacesAndNewlines)
            if !colours.isEmpty {
                let swatches: [VFDRGB] = namedSwatches(m.state.hex, classified.colors)
                if swatches.isEmpty {
                    let line: String = VFDText.fit("COLORS: " + VFDW.upper(classified.colors), w)
                    y = linesBlock(fb, c, y, [line], VFDInk.dim) - VFDW.gap
                } else {
                    // "COLORS:", the colours' true-colour swatches, then their names.
                    let x0: Int = fb.text(c, y, "COLORS: ", .small, VFDInk.dim)
                    swatchNames(fb, x0, y, swatches, VFDW.upper(classified.colors), c + w, VFDInk.dim)
                    y += VFDW.line
                }
            }
        } else {
            y = linesBlock(fb, c, y, ["Unclassified / raw payload"], VFDInk.dim) - VFDW.gap
        }
        y += VFDW.gap
        if !isOpen { return y }
        if let vib = LabPacketTools.tailVibration(m.state.hex) {
            y += 1
            fb.text(c, y + VFDW.ctrlText, "VIBRATION", .small, VFDInk.dim)
            var x: Int = c + VFDText.width("VIBRATION") + 8
            VFDW.stepButton(fb, x, y, false, vib > 0, "vibration:-", action: {
                VFDLabScreen.stepVibration(ctx, -1)
            })
            x += VFDW.stepW
            let val: String = vib < 10 ? "0" + String(vib) : String(vib)
            let vw: Int = VFDText.width(val) + 8
            fb.text(x + 4, y + VFDW.ctrlText, val, .small, VFDInk.highlight)
            x += vw
            VFDW.stepButton(fb, x, y, true, vib < 15, "vibration:+", action: {
                VFDLabScreen.stepVibration(ctx, 1)
            })
            x += VFDW.stepW + 8
            fb.textFit(x, y + VFDW.ctrlText, "0xB0 | vib", c + w - x, .small, VFDInk.dim)
            y += VFDW.ctrlH + VFDW.gap
        }
        y = VFDW.label(fb, L, c, y, w, "RAW BYTES — tap to edit")
        let cells: [(c: Int, w: Int)] = L.split(8, gap: 4, c: c, w: w)
        let count: Int = data.count
        for i in 0..<count {
            let col: Int = i % 8
            if col == 0 && i > 0 {
                y += VFDW.ctrlH + VFDW.gap
            }
            let cell: (c: Int, w: Int) = cells[col]
            let b: String = data[i]
            fb.box(cell.c, y, cell.w, VFDW.ctrlH, VFDInk.dim)
            fb.text(VFDW.cx(cell.c, cell.w, b), y + VFDW.ctrlText, b, .small, VFDInk.dim)
            let index: Int = i
            VFDW.tap(fb, cell.c, y, cell.w, VFDW.ctrlH, "byte:\(i)", action: {
                VFDLabScreen.promptByte(ctx, index, b, count)
            })
        }
        if count > 0 {
            y += VFDW.ctrlH + VFDW.gap
        }
        return y + 1
    }

    /// SEND (primary, fills the row) + SAVE + TAG, the preset message, the link warning, the TX
    /// status line.
    fileprivate static func actionSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout,
                                          _ m: VFDLabModel, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let saveW: Int = VFDText.width("SAVE") + 12
        let tagW: Int = VFDText.width("TAG") + 12
        let sendW: Int = w - saveW - tagW - 8
        VFDW.button(fb, L, c, top, sendW, "SEND", primary: true, action: {
            VFDLabScreen.sendPacket(ctx)
        })
        VFDW.button(fb, L, c + sendW + 4, top, saveW, "SAVE", action: {
            VFDLabScreen.savePreset(ctx)
        })
        VFDW.button(fb, L, c + sendW + 4 + saveW + 4, top, tagW, "TAG", action: {
            VFDLabScreen.tagRaw(ctx)
        })
        var y: Int = top + VFDW.ctrlH + VFDW.gap + 2
        if let msg = m.state.presetMsg {
            let color: UInt8 = msg.hasPrefix("Saved") ? VFDInk.highlight : VFDInk.dim
            y = linesBlock(fb, c, y, [VFDText.fit(msg, w)], color) - VFDW.gap
        }
        if !ctx.vm.remoteLinkReady {
            for ln in VFDText.wrap(VFDLabCopy.linkWarning, w - 4) {
                VFDW.alarmText(fb, c, y, ln)
                y += VFDW.line
            }
        }
        return VFDW.statusLine(fb, L, c, y, w, ctx.tx.status) + VFDW.gap
    }
}


extension VFDLabScreen {
    // MARK: - All band controls (reference + insert), above the presets

    /// ALL BAND CONTROLS: a collapsible section listing every instruction the band understands,
    /// grouped by family; tap a family to open it, tap a control to read it and ADD IT to the
    /// effect being built. Placed above MY PRESETS.
    fileprivate static func controlsSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                            _ c: Int, _ top: Int, _ w: Int) -> Int {
        let ui: VFDUIState = m.ui
        let open: Bool = ui.bool(VFDLabKeys.controlsOpen)
        var y: Int = VFDW.section(fb, L, c, top, w, "ALL BAND CONTROLS", count: BandControls.all.count,
                                  collapsed: !open, name: "section:CONTROLS", action: {
                                      ui.toggleBool(VFDLabKeys.controlsOpen)
                                  })
        if !open { return y }
        let canAdd: Bool = BandComposer.locate(HexUtils.canonicalHex(m.built)) != nil
        if !canAdd {
            y = note(fb, c, y, w, "Build or load an effect above to add controls to it.", VFDInk.highlight)
        }
        let openFamily: String = ui.string(VFDLabKeys.controlsFamily)
        for family in BandControl.Family.allCases {
            let expanded: Bool = openFamily == family.rawValue
            let controls: [BandControl] = BandControls.inFamily(family)
            let famName: String = family.rawValue
            y = pickerRow(fb, c, y, w, (expanded ? "▾ " : "▸ ") + famName, "\(controls.count)", action: {
                ui.setString(VFDLabKeys.controlsFamily, expanded ? "" : famName)
            })
            if expanded {
                for control in controls {
                    let ctl: BandControl = control
                    let mark: String = control.caution.isEmpty ? "" : " ⚠"
                    let label: String = menuLabel(ctx, control.hex + "  " + control.name + mark, "")
                    fb.box(c + 6, y, w - 6, VFDW.ctrlH, VFDInk.dim)
                    fb.textFit(c + 12, y + VFDW.ctrlText, VFDW.upper(label), w - 18, .small, VFDInk.text)
                    VFDW.tap(fb, c + 6, y, w - 6, VFDW.ctrlH, "control:" + control.id, action: {
                        VFDLabScreen.controlMenu(ctx, ctl)
                    })
                    y += VFDW.ctrlH + VFDW.gap
                }
            }
        }
        return y + VFDW.gap
    }

    /// One control's menu: what it is, its format and bytes, then ADD TO PACKET.
    fileprivate static func controlMenu(_ ctx: VFDContext, _ control: BandControl) {
        var items: [VFDMenuItem] = []
        items.append(VFDMenuItem(menuLabel(ctx, control.family.rawValue + " · " + control.hex, ""), enabled: false, action: {}))
        for ln in VFDLabText.wrap(control.doc, ctx.L.width - 8) {
            items.append(VFDMenuItem(ln, enabled: false, action: {}))
        }
        items.append(VFDMenuItem(menuLabel(ctx, "FORMAT: " + control.format, ""), enabled: false, action: {}))
        if !control.caution.isEmpty {
            for ln in VFDLabText.wrap("⚠ " + control.caution, ctx.L.width - 8) {
                items.append(VFDMenuItem(ln, enabled: false, action: {}))
            }
        }
        let hex: String = HexUtils.canonicalHex(VFDLabScreen.resolve(ctx).built)
        let canAdd: Bool = BandComposer.locate(hex) != nil
        let bytes: [UInt8] = control.bytes
        let name: String = control.name
        items.append(VFDMenuItem(canAdd ? "ADD TO PACKET" : "BUILD AN EFFECT FIRST", enabled: canAdd, action: {
            if let next = BandComposer.appendingStep(hex, bytes) {
                VFDLabScreen.setPacket(ctx, next, "Added " + name)
            } else {
                VFDLabScreen.setPacketMessage(ctx, "No room for another step (31 bytes at most)")
            }
        }))
        ctx.menu(title: VFDW.upper(control.name), items: items, selected: nil)
    }
}

extension VFDLabScreen {
    // MARK: - Motion in words, and every engine parameter

    /// What the motion sets up, one tappable row per engine parameter it changed.
    fileprivate static func motionFacts(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ hex: String, _ c: Int, _ top: Int,
                                        _ w: Int) -> Int {
        let facts: [BandMotionFact] = VFDLabParamCache.facts(hex)
        if facts.isEmpty { return top }
        var y: Int = top
        for fact in facts {
            let id: Int = fact.param
            let slot: Int? = fact.arg
            let lines: [String] = VFDLabText.wrapLines(VFDW.upper((slot == nil ? "" : "KNOB · ") + fact.name + ": " + fact.text), w - 8, maxLines: 2)
            let h: Int = 2 + lines.count * VFDW.line + 1
            var r: Int = y + 2
            for ln in lines {
                fb.text(c + 4, r, ln, .small, slot == nil ? VFDInk.text : VFDInk.highlight)
                r += VFDW.line
            }
            fb.vline(c, y + 1, h - 2, VFDInk.dim)
            VFDW.tap(fb, c, y, w, h, "fact:\(id):\(slot ?? -1)", action: {
                VFDLabScreen.paramMenu(ctx, hex, id, slot, fact.name)
            }, long: {
                VFDLabScreen.confirmReset(ctx, hex, id, slot, fact.name)
            })
            y += h
        }
        return y + VFDW.gap
    }

    /// EVERY PARAMETER: the engine's whole parameter file by group; a row per parameter with its
    /// value in words. A tap opens its choices.
    fileprivate static func parametersSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                              _ hex: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let ui: VFDUIState = m.ui
        var y: Int = helpLabel(fb, L, m, c, top, w, "8 · EVERY PARAMETER", "params",
                               "The engine's own settings. Every effect works by setting these: what each LED shows, brightness, three oscillators, gradients, patterns. Set any of them here; a value can be fixed or FOLLOW an oscillator, a pattern or random.")
        guard let now = VFDLabParamCache.values(hex) else { return y }
        let idle: [Int] = BandEngine.defaultParameters
        let openGroup: String = ui.string(VFDLabKeys.paramGroup)
        for group in BandParam.Group.allCases where group != BandParam.Group.internalState {
            let params: [BandParam] = BandParams.inGroup(group)
            var changed: Int = 0
            for p in params where p.id < now.count && now[p.id] != idle[p.id] { changed += 1 }
            let expanded: Bool = openGroup == group.rawValue
            let name: String = group.rawValue
            let tail: String = changed > 0 ? "\(changed) SET" : "\(params.count)"
            y = pickerRow(fb, c, y, w, (expanded ? "▾ " : "▸ ") + name, tail, action: {
                ui.setString(VFDLabKeys.paramGroup, expanded ? "" : name)
            })
            if !expanded { continue }
            if group == BandParam.Group.slots {
                // Each slot is ONE colour: a block per slot, then all five side by side, and which
                // LEDs show it.
                let slotColours: [BandComposer.SlotRGB] = BandComposer.slots(hex)
                let ledNames: [String] = ["CENTRE", "TOP-R", "BOT-R", "BOT-L", "TOP-L"]
                var k: Int = 0
                for sc in slotColours {
                    let index: Int = k
                    var users: [String] = []
                    for led in 0..<5 where 0x10 + led < now.count {
                        let src: Int = now[0x10 + led]
                        // A source of 00-04 is the slot itself; 05-09 reads it through its pointer.
                        var shows: Int = -1
                        if src <= 4 { shows = src } else if src <= 9, 0x15 + (src - 5) < now.count { shows = now[0x15 + (src - 5)] }
                        if shows == index { users.append(ledNames[led]) }
                    }
                    let d = BandComposer.led(sc).display
                    fb.box(c + 6, y, w - 6, VFDW.ctrlH, VFDInk.dim)
                    fb.fill(c + 8, y + 2, 14, VFDW.ctrlH - 4, fb.rgb(VFDColors.rgb(d.r, d.g, d.b)))
                    let who: String = users.isEmpty ? "NOT SHOWN" : users.joined(separator: " ")
                    let line: String = VFDText.fit("SLOT \(index + 1) #" + BandComposer.displayHex(sc) + " · " + who, w - 34)
                    fb.text(c + 26, y + VFDW.ctrlText, line, .small, users.isEmpty ? VFDInk.dim : VFDInk.highlight)
                    VFDW.tap(fb, c + 6, y, w - 6, VFDW.ctrlH, "slot:\(index)", action: {
                        VFDLabScreen.slotMenu(ctx, hex, index)
                    })
                    y += VFDW.ctrlH + VFDW.gap
                    k += 1
                }
                if !slotColours.isEmpty {
                    fb.text(c + 6, y + 1, "TOGETHER", .small, VFDInk.dim)
                    let x0: Int = c + 6 + VFDText.width("TOGETHER") + 6
                    let bw: Int = max(6, (c + w - x0) / 5)
                    var n: Int = 0
                    for sc in slotColours {
                        let d = BandComposer.led(sc).display
                        fb.fill(x0 + n * bw, y, bw, 9, fb.rgb(VFDColors.rgb(d.r, d.g, d.b)))
                        n += 1
                    }
                    y += 9 + VFDW.gap + 2
                }
                continue
            }
            if group == BandParam.Group.gradients {
                // The gradients as strips of colour; their position and spread stay rows below.
                y = gradientRows(ctx, fb, hex, now, c, y, w)
            }
            if group == BandParam.Group.sequences {
                // The patterns as cells and bars; speed, length and data rows stay below.
                y = patternRows(ctx, fb, hex, now, c, y, w)
            }
            for p in params where p.id < now.count {
                let id: Int = p.id
                // Drawn as pictures above: the two selectors and your gradients' ten colours.
                if group == BandParam.Group.gradients && (id == 0x0E || id == 0x0F || (id >= 0x1A && id <= 0x23)) { continue }
                let set: Bool = now[id] != idle[id]
                let label: String = VFDText.fit(VFDW.upper(p.name + ": " + BandParams.valueText(id, now[id])), w - 18)
                fb.box(c + 6, y, w - 6, VFDW.ctrlH, VFDInk.dim)
                fb.text(c + 12, y + VFDW.ctrlText, label, .small, set ? VFDInk.highlight : VFDInk.text)
                let paramName: String = p.name
                VFDW.tap(fb, c + 6, y, w - 6, VFDW.ctrlH, "param:\(id)", action: {
                    VFDLabScreen.paramMenu(ctx, hex, id)
                }, long: {
                    VFDLabScreen.confirmReset(ctx, hex, id, nil, paramName)
                })
                y += VFDW.ctrlH + VFDW.gap
            }
        }
        return y + VFDW.gap
    }

    /// One parameter's menu: what it is, its value now, the choices, TYPE A BYTE.
    fileprivate static func paramMenu(_ ctx: VFDContext, _ hex: String, _ id: Int, _ slot: Int? = nil, _ knob: String = "") {
        guard let p = BandParams.param(id) else { return }
        let title: String = slot == nil ? p.name : knob
        let now: Int = BandMotion.value(hex, id) ?? -1
        let doc: String = slot == nil ? p.doc : "A knob of the built-in effect this packet calls (argument \((slot ?? 0) + 1)). " + p.doc
        var options: [(Int, String)] = []
        for o in BandParams.options(id) { options.append((o.value, o.label)) }
        let typeByte: () -> Void = {
            ctx.prompt(title: VFDW.upper(title), message: "One byte, two hex digits. 00–7F fixed, 80+ follows a driver.",
                       text: String(format: "%02X", max(0, now)), keyboard: .hex) { (typed: String) -> Void in
                let digits: String = String(typed.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }.prefix(2))
                guard digits.count == 2, let value = Int(digits, radix: 16) else { return }
                VFDLabScreen.setParam(ctx, hex, id, value, slot, title)
            }
        }
        var extras: [(label: String, action: () -> Void)] = []
        let isLevel: Bool = p.kind == BandParam.Kind.level
        let isPeriod: Bool = id == 0x3E || id == 0x42 || id == 0x47 || (id >= 0x51 && id <= 0x54)
        // After a slide or a typed number the picker opens again on the new packet.
        let applyAndStay: (Int) -> Void = { (value: Int) -> Void in
            guard let next = BandMotion.setting(hex, id, arg: slot, to: value) else {
                VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for that — remove a step first")
                return
            }
            VFDLabScreen.setPacket(ctx, next, title + " = " + BandParams.valueText(id, value))
            VFDLabScreen.paramMenu(ctx, HexUtils.canonicalHex(next).uppercased(), id, slot, knob)
        }
        if isLevel && isPeriod {
            extras.append((label: "TYPE SECONDS…", action: {
                ctx.prompt(title: VFDW.upper(title), message: "Seconds for one cycle, 0.2 to 25.4.",
                           text: String(format: "%.1f", Double(max(1, now & 0x7F)) * 0.2), keyboard: .decimal) { (typed: String) -> Void in
                    guard let sec = Double(typed.replacingOccurrences(of: ",", with: ".")) else { return }
                    applyAndStay(max(1, min(0x7F, Int((sec / 0.2).rounded()))))
                }
            }))
        } else if isLevel {
            extras.append((label: "TYPE A PERCENT…", action: {
                ctx.prompt(title: VFDW.upper(title), message: "0 to 100.",
                           text: "\(max(0, now & 0x7F) * 100 / 0x7F)", keyboard: .number) { (typed: String) -> Void in
                    guard let pct = Int(typed.filter { (ch: Character) -> Bool in ch.isNumber }) else { return }
                    applyAndStay(max(0, min(0x7F, (min(100, pct) * 0x7F + 50) / 100)))
                }
            }))
        }
        if p.kind == BandParam.Kind.selector && slot == nil {
            // The same choices as strips of their colours, one under the other.
            extras.append((label: "COMPARE AS COLOUR STRIPS", action: {
                VFDLabScreen.openSubPage(ctx, "gradstrips:\(id)")
            }))
        }
        extras.append((label: "TYPE A BYTE…", action: typeByte))
        openOptionGallery(ctx, title, hex, options,
                          note: "NOW " + String(format: "%02X", max(0, now)) + " · " + BandParams.valueText(id, max(0, now)) + ". " + doc,
                          extras: extras, { (value: Int) -> String? in
            return BandMotion.setting(hex, id, arg: slot, to: value)
        })
        if isLevel {
            let g: VFDLabOptionGallery = VFDLabOptionGallery.shared
            g.sliderValue = now >= 0 && now < 0x80 ? now : 0x40
            g.sliderText = { (v: Int) -> String in BandParams.valueText(id, v) }
            g.sliderCommit = applyAndStay
        }
    }

    /// One colour slot's picker: quick colours and the palette as live tiles, or TYPE RRGGBB.
    fileprivate static func slotMenu(_ ctx: VFDContext, _ hex: String, _ slot: Int) {
        var choices: [BandComposer.SlotRGB] = []
        var options: [(Int, String)] = []
        let quick: [String] = ["FF0000", "FF4000", "FF8800", "FFD000", "80FF00", "00FF60", "00FFD0", "0090FF",
                               "4020FF", "A000FF", "FF00C0", "FF6090", "FFB0A0", "FFFFFF", "606060", "000000"]
        for q in quick {
            if let rgb = BandComposer.slotRGB(displayHex: q) {
                options.append((choices.count, "#" + q))
                choices.append(q == "000000" ? BandComposer.SlotRGB(r: 0, g: 0, b: 0) : rgb)
            }
        }
        for i in 0..<0x1D {
            if let rgb = BandComposer.paletteSlot(i), !choices.contains(rgb) {
                options.append((choices.count, "PALETTE " + String(format: "%02X", i)))
                choices.append(rgb)
            }
        }
        let now: [BandComposer.SlotRGB] = BandComposer.slots(hex)
        let nowHex: String = slot < now.count ? BandComposer.displayHex(now[slot]) : ""
        let typeIt: () -> Void = {
            ctx.prompt(title: "COLOUR SLOT \(slot + 1)", message: "Six hex digits, RRGGBB — like FF8800.",
                       text: nowHex, keyboard: .hex) { (typed: String) -> Void in
                guard let rgb = BandComposer.slotRGB(displayHex: typed) else {
                    VFDLabScreen.setPacketMessage(ctx, "A colour is six hex digits, like FF8800")
                    return
                }
                if let next = BandComposer.settingSlot(hex, slot, rgb) {
                    VFDLabScreen.setPacket(ctx, next, "Colour slot \(slot + 1) = #" + BandComposer.displayHex(rgb))
                } else {
                    VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for that — remove a step first")
                }
            }
        }
        openOptionGallery(ctx, "Colour slot \(slot + 1)", hex, options,
                          note: "NOW #" + nowHex + ". One colour: red, green and blue together.",
                          extras: [(label: "TYPE RRGGBB…", action: typeIt)], { (k: Int) -> String? in
            if k < 0 || k >= choices.count { return nil }
            return BandComposer.settingSlot(hex, slot, choices[k])
        })
    }

    /// Press and hold a setting: a popup offers to put it back to its idle value.
    fileprivate static func confirmReset(_ ctx: VFDContext, _ hex: String, _ id: Int, _ slot: Int?, _ name: String) {
        let idle: Int = slot == nil ? (id < BandEngine.defaultParameters.count ? BandEngine.defaultParameters[id] : 0) : BandCall.idleArgument
        ctx.confirm(title: "RESET " + VFDW.upper(name) + "?", message: "Back to " + BandParams.valueText(id, idle) + ".",
                    confirmLabel: "RESET", destructive: true) {
            if let next = BandMotion.resetting(hex, id, arg: slot) {
                VFDLabScreen.setPacket(ctx, next, name + " reset")
            } else {
                VFDLabScreen.setPacketMessage(ctx, "Could not reset " + name + " in this packet")
            }
        }
    }

    fileprivate static func setParam(_ ctx: VFDContext, _ hex: String, _ id: Int, _ value: Int, _ slot: Int? = nil,
                                     _ knob: String = "") {
        if let next = BandMotion.setting(hex, id, arg: slot, to: value) {
            setPacket(ctx, next, (slot == nil ? BandParams.name(id) : knob) + " = " + BandParams.valueText(id, value))
        } else {
            setPacketMessage(ctx, "No room left in the packet for that (31 bytes at most) — remove a step first")
        }
    }
}

/// The parameter file and motion facts of the Lab's packet, worked out once per packet.
@MainActor
private final class VFDLabParamCache {
    static let shared: VFDLabParamCache = VFDLabParamCache()
    var hex: String = "-"
    var now: [Int]? = nil
    var list: [BandMotionFact] = []

    init() {}

    private static func load(_ hex: String) -> VFDLabParamCache {
        let c: VFDLabParamCache = VFDLabParamCache.shared
        if c.hex != hex {
            c.hex = hex
            c.now = BandComposer.locate(hex).flatMap { BandEngine.parameters(body: $0.body) }
            c.list = BandMotion.facts(hex)
        }
        return c
    }

    static func values(_ hex: String) -> [Int]? { return load(hex).now }
    static func facts(_ hex: String) -> [BandMotionFact] { return load(hex).list }
}

// MARK: - Tune the show, gradients and patterns as pictures, a long effect in two parts

/// The Lab packet's gradients and its two-part split, worked out once per packet.
@MainActor
private final class VFDLabPictureCache {
    static let shared: VFDLabPictureCache = VFDLabPictureCache()
    var hex: String = "-"
    var gradientA: [Int] = []
    var gradientB: [Int] = []
    var rgbGradient: [[Int]] = []
    var splitHex: String = "-"
    var split: (store: [UInt8], call: String)? = nil
    var splitRefusal: String = ""
    var splitCheck: BandCheck = BandCheck.check("")

    init() {}

    static func gradients(_ hex: String) -> VFDLabPictureCache {
        let c: VFDLabPictureCache = VFDLabPictureCache.shared
        if c.hex != hex {
            c.hex = hex
            c.gradientA = BandComposer.gradient(hex, 0)
            c.gradientB = BandComposer.gradient(hex, 1)
            c.rgbGradient = BandComposer.rgbGradient(hex)
        }
        return c
    }

    static func splitting(_ hex: String) -> VFDLabPictureCache {
        let c: VFDLabPictureCache = VFDLabPictureCache.shared
        if c.splitHex != hex {
            c.splitHex = hex
            c.split = BandStored.split(hex, id: VFDLabScreen.longEffectId)
            c.splitRefusal = ""
            c.splitCheck = BandCheck.check("")
            if let parts = c.split {
                c.splitCheck = BandStored.check(parts.call, assuming: VFDLabScreen.longEffectId, parts.store,
                                                wakeAll: PacketFilters.wakeAllEnabled)
            } else {
                c.splitRefusal = BandStored.splitRefusal(hex, id: VFDLabScreen.longEffectId) ?? "This program cannot be split."
            }
        }
        return c
    }
}

extension VFDLabScreen {
    /// A long effect's first part is kept on the band as Stored 1.
    fileprivate static let longEffectId: Int = 0x60
    /// Where the body was scrolled to when a page opened over it (it goes back there on BACK).
    fileprivate static let pageReturnKey: String = "pageReturnScroll"

    /// Open a page over the body from the top, remembering where the body was.
    fileprivate static func openSubPage(_ ctx: VFDContext, _ kind: String) {
        let ui: VFDUIState = labUI(ctx)
        if ui.string(VFDLabKeys.gallery).isEmpty {
            ui.setInt(pageReturnKey, max(0, ctx.scroll(VFDLabKeys.region)))
        }
        ui.setString(VFDLabKeys.gallery, kind)
        ctx.setScroll(VFDLabKeys.region, 0)
    }

    /// Close the page and put the body back where it was.
    fileprivate static func closeSubPage(_ ctx: VFDContext) {
        let ui: VFDUIState = labUI(ctx)
        ui.setString(VFDLabKeys.gallery, "")
        ctx.setScroll(VFDLabKeys.region, max(0, ui.int(pageReturnKey)))
    }

    /// ← BACK and the page's title. Returns the next free row.
    fileprivate static func subPageHeader(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ c: Int, _ top: Int, _ w: Int,
                                          _ title: String) -> Int {
        let backEnd: Int = ghostButton(fb, c, top, "← BACK", action: {
            VFDLabScreen.closeSubPage(ctx)
        })
        fb.textFit(backEnd + 6, top + VFDW.ctrlText, VFDW.upper(title), c + w - backEnd - 6, .small, VFDInk.highlight)
        return top + VFDW.ctrlH + VFDW.gap + 2
    }

    // MARK: Tune the show

    fileprivate static func saveShowOptions(_ ctx: VFDContext, _ options: BandShowOptions) {
        BandShowOptions.save(options)
        ctx.redraw()
    }

    /// TUNE THE SHOW: which kinds of effect the random show may make, no flashing, how fast, and
    /// "only these colours" as a grid of the 29 palette colours to tap in and out.
    fileprivate static func showTunePage(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                         _ c: Int, _ top: Int, _ w: Int) -> Int {
        let options: BandShowOptions = BandShowOptions.load()
        var y: Int = subPageHeader(ctx, fb, c, top, w, "TUNE THE SHOW")
        y = note(fb, c, y, w, "What the random light show may make. Now: " + options.summary + ".", VFDInk.text)
        if !options.isEverything {
            ghostButton(fb, c, y, "ALLOW EVERYTHING", action: {
                VFDLabScreen.saveShowOptions(ctx, BandShowOptions.all)
            })
            y += VFDW.ctrlH + VFDW.gap
        }
        y = VFDW.label(fb, L, c, y, w, "KINDS OF EFFECT", color: VFDInk.highlight)
        for kind in BandShowOptions.Kind.allCases {
            let which: BandShowOptions.Kind = kind
            let on: Bool = options.allows(which)
            y = VFDW.toggle(fb, L, c, y, w, which.label, on, name: "toggle:SHOW KIND " + which.rawValue,
                            labelColor: on ? VFDInk.highlight : VFDInk.dim, action: {
                                VFDLabScreen.saveShowOptions(ctx, options.setting(which, !on))
                            })
        }
        if options.allowedBases.isEmpty {
            y = note(fb, c, y, w, "Every kind is off: the show plays steady colours.")
        }
        y = VFDW.label(fb, L, c, y, w, "FLASHING", color: VFDInk.highlight)
        let calm: Bool = options.noFlashing
        y = VFDW.toggle(fb, L, c, y, w, "NO FLASHING", calm, name: "toggle:SHOW NO FLASHING",
                        labelColor: calm ? VFDInk.highlight : VFDInk.dim, action: {
                            var next: BandShowOptions = options
                            next.noFlashing = !calm
                            VFDLabScreen.saveShowOptions(ctx, next)
                        })
        var left: [String] = []
        for id in BandShowOptions.flashingBuiltIns {
            if let b = BandBlocks.builtIn(id) { left.append(b.name) }
        }
        for name in BandShowOptions.flashingRecipes { left.append(name) }
        let leftOut: String = "Leaves out: " + left.joined(separator: ", ")
        y = note(fb, c, y, w, leftOut + " — and anything else the band's engine shows going on and off twice a second or faster.")
        y = VFDW.label(fb, L, c, y, w, "HOW FAST", color: VFDInk.highlight)
        let speeds: [Int] = options.allowedSpeeds
        for speed in 0..<4 {
            let step: Int = speed
            let on: Bool = speeds.contains(step)
            let only: Bool = on && speeds.count == 1
            let title: String = step < BandShowOptions.speedLabels.count ? BandShowOptions.speedLabels[step] : "Speed \(step)"
            y = VFDW.toggle(fb, L, c, y, w, title, on, enabled: !only, name: "toggle:SHOW SPEED \(step)",
                            labelColor: on ? VFDInk.highlight : VFDInk.dim, action: {
                                VFDLabScreen.saveShowOptions(ctx, options.togglingSpeed(step))
                            })
        }
        y = note(fb, c, y, w, "The time one frame lasts; a pass is 30 frames. At least one stays on.")
        y = VFDW.label(fb, L, c, y, w, "ONLY THESE COLOURS", color: VFDInk.highlight)
        let picked: [Int] = options.restrictsColours ? options.allowedColours : []
        var words: String = "None picked: the show uses every colour. Tap colours to keep it to them."
        if !picked.isEmpty {
            words = "\(picked.count) picked. Effects that bring their own colours, and RGB, are left out."
        }
        y = note(fb, c, y, w, words, picked.isEmpty ? VFDInk.dim : VFDInk.text)
        let cols: Int = 8
        let gap: Int = 3
        let bw: Int = (w - (cols - 1) * gap) / cols
        let bh: Int = bw + 10
        for i in 0..<BandShowOptions.colourCount {
            let index: Int = i
            let x: Int = c + (i % cols) * (bw + gap)
            let ty: Int = y + (i / cols) * (bh + gap)
            let code: String = String(format: "%02X", i)
            let on: Bool = picked.contains(index)
            fb.fill(x, ty, bw, bw, fb.rgb(VFDColors.starlightGlow(i)))
            if on {
                fb.box(x - 1, ty - 1, bw + 2, bh + 1, VFDInk.highlight)
            }
            fb.text(VFDW.cx(x, bw, code), ty + bw + 2, code, .small, on ? VFDInk.highlight : VFDInk.dim)
            VFDW.tap(fb, x, ty, bw, bh, "showcolour:\(i)", action: {
                VFDLabScreen.saveShowOptions(ctx, options.togglingColour(index))
            })
        }
        let rows: Int = (BandShowOptions.colourCount + cols - 1) / cols
        y += rows * (bh + gap) + VFDW.gap
        if !picked.isEmpty {
            ghostButton(fb, c, y, "EVERY COLOUR", action: {
                var next: BandShowOptions = options
                next.palette = []
                VFDLabScreen.saveShowOptions(ctx, next)
            })
            y += VFDW.ctrlH + VFDW.gap
        }
        return y + VFDW.gap
    }

    // MARK: Gradients as strips of colour

    /// A palette entry as a screen colour; nil for "off" (1D) and the entries that are not a colour.
    fileprivate static func paletteSwatch(_ index: Int) -> VFDRGB? {
        if index < 0 || index > 0x1C { return nil }
        return VFDColors.starlightGlow(index)
    }

    /// The colours a gradient selector value shows for this packet, in order.
    fileprivate static func gradientSwatches(_ hex: String, _ selector: Int) -> [VFDRGB?] {
        let cache: VFDLabPictureCache = VFDLabPictureCache.gradients(hex)
        var out: [VFDRGB?] = []
        let value: Int = selector & 0xFF
        if value == 0x7F {
            for triple in cache.rgbGradient where triple.count == 3 {
                let dark: Bool = triple[0] == 0 && triple[1] == 0 && triple[2] == 0
                out.append(dark ? nil : VFDRGB(triple[0], triple[1], triple[2]))
            }
            return out
        }
        var entries: [Int] = []
        if value == 0xFF {
            entries = cache.gradientA
        } else if value == 0xFE {
            entries = cache.gradientB
        } else {
            entries = BandComposer.gradientColours(hex, selector: value) ?? []
        }
        for entry in entries {
            out.append(paletteSwatch(entry))
        }
        return out
    }

    /// Colours side by side across `w` cells; an "off" entry is an empty box.
    fileprivate static func colourStrip(_ fb: VFDFrameBuffer, _ x: Int, _ y: Int, _ w: Int, _ h: Int,
                                        _ colours: [VFDRGB?]) {
        let n: Int = colours.count
        if n <= 0 || w <= 0 {
            fb.box(x, y, max(1, w), h, VFDInk.dim)
            return
        }
        let spacing: Int = n <= 12 ? 1 : 0
        var k: Int = 0
        for colour in colours {
            let x0: Int = x + k * w / n
            let x1: Int = x + (k + 1) * w / n
            let bw: Int = max(1, x1 - x0 - spacing)
            if let rgb = colour {
                fb.fill(x0, y, bw, h, fb.rgb(rgb))
            } else {
                fb.box(x0, y, bw, h, VFDInk.dim)
            }
            k += 1
        }
    }

    /// EVERY PARAMETER → Gradients, as pictures: gradient 1 and 2 each with the strip of colours
    /// its selector picks (tap: choose another), then YOUR GRADIENT A and B as colour blocks (tap
    /// a block: the colour grid).
    fileprivate static func gradientRows(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ hex: String, _ now: [Int],
                                         _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = top
        let idle: [Int] = BandEngine.defaultParameters
        let x: Int = c + 6
        let iw: Int = w - 6
        let selectors: [Int] = [0x0E, 0x0F]
        var n: Int = 0
        for id in selectors where id < now.count {
            let param: Int = id
            let value: Int = now[param]
            let set: Bool = param < idle.count && value != idle[param]
            let rowH: Int = VFDW.ctrlH + 9
            let label: String = VFDText.fit(VFDW.upper("Gradient \(n + 1): " + BandParams.selectorText(value)), iw - 12)
            fb.box(x, y, iw, rowH, VFDInk.dim)
            fb.text(x + 6, y + VFDW.ctrlText, label, .small, set ? VFDInk.highlight : VFDInk.text)
            colourStrip(fb, x + 4, y + VFDW.ctrlH - 1, iw - 8, 7, gradientSwatches(hex, value))
            let name: String = BandParams.name(param)
            VFDW.tap(fb, x, y, iw, rowH, "gradient:\(param)", action: {
                VFDLabScreen.paramMenu(ctx, hex, param)
            }, long: {
                VFDLabScreen.confirmReset(ctx, hex, param, nil, name)
            })
            y += rowH + VFDW.gap
            n += 1
        }
        let cache: VFDLabPictureCache = VFDLabPictureCache.gradients(hex)
        for which in 0..<2 {
            let index: Int = which
            let entries: [Int] = index == 0 ? cache.gradientA : cache.gradientB
            if entries.isEmpty { continue }
            let letter: String = index == 0 ? "A" : "B"
            let selector: Int = index == 0 ? 0xFF : 0xFE
            var users: [String] = []
            if 0x0E < now.count && now[0x0E] == selector { users.append("GRADIENT 1") }
            if 0x0F < now.count && now[0x0F] == selector { users.append("GRADIENT 2") }
            let count: Int = entries.count
            var head: String = "YOUR GRADIENT " + letter + " · \(count) COLOUR"
            if count != 1 { head += "S" }
            if users.isEmpty {
                head += " · NOT USED"
            } else {
                head += " · USED BY " + users.joined(separator: " + ")
            }
            fb.textFit(x, y + 1, head, iw, .small, users.isEmpty ? VFDInk.text : VFDInk.highlight)
            y += VFDW.labelH + 1
            let gap: Int = 3
            let bw: Int = (iw - 4 * gap) / 5
            let bh: Int = 13
            var k: Int = 0
            for entry in entries {
                let position: Int = k
                let bx: Int = x + position * (bw + gap)
                if let rgb = paletteSwatch(entry) {
                    fb.fill(bx, y, bw, bh, fb.rgb(rgb))
                } else {
                    fb.box(bx, y, bw, bh, VFDInk.dim)
                }
                let code: String = entry == 0x1D ? "OFF" : String(format: "%02X", entry & 0xFF)
                fb.text(VFDW.cx(bx, bw, code), y + bh + 2, code, .small, VFDInk.text)
                VFDW.tap(fb, bx, y, bw, bh + 10, "gradient\(letter):\(position)", action: {
                    VFDLabScreen.openSubPage(ctx, "gradcolour:\(index):\(position)")
                })
                k += 1
            }
            y += bh + 10 + VFDW.gap
            var bx: Int = x
            if count < 5 {
                bx = ghostButton(fb, bx, y, "ADD COLOUR", action: {
                    var next: [Int] = entries
                    next.append(entries.last ?? 0x1B)
                    VFDLabScreen.applyGradient(ctx, hex, index, next, "Your gradient " + letter + ": \(next.count) colours")
                }) + 4
            }
            if count > 1 {
                bx = ghostButton(fb, bx, y, "REMOVE LAST", action: {
                    var next: [Int] = entries
                    next.removeLast()
                    let plural: String = next.count == 1 ? "" : "s"
                    VFDLabScreen.applyGradient(ctx, hex, index, next, "Your gradient " + letter + ": \(next.count) colour" + plural)
                }) + 4
            }
            y += VFDW.ctrlH + VFDW.gap
            if users.isEmpty {
                ghostButton(fb, x, y, "USE " + letter + " AS GRADIENT 1", action: {
                    VFDLabScreen.setParam(ctx, hex, 0x0E, selector)
                })
                y += VFDW.ctrlH + VFDW.gap
            }
        }
        return y
    }

    fileprivate static func applyGradient(_ ctx: VFDContext, _ hex: String, _ which: Int, _ colours: [Int], _ msg: String) {
        if let next = BandComposer.settingGradient(hex, which, colours) {
            setPacket(ctx, next, msg)
        } else {
            setPacketMessage(ctx, "No room left in the packet for that gradient — remove a step first")
        }
    }

    /// The colour grid for one block of YOUR GRADIENT A / B: the 29 palette colours and OFF.
    fileprivate static func gradientColourPage(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                               _ kind: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let hex: String = HexUtils.canonicalHex(m.built).uppercased()
        let parts: [String] = kind.components(separatedBy: ":")
        let which: Int = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
        let position: Int = parts.count > 2 ? (Int(parts[2]) ?? 0) : 0
        let letter: String = which == 0 ? "A" : "B"
        var y: Int = subPageHeader(ctx, fb, c, top, w, "GRADIENT " + letter + " · COLOUR \(position + 1)")
        let cache: VFDLabPictureCache = VFDLabPictureCache.gradients(hex)
        let entries: [Int] = which == 0 ? cache.gradientA : cache.gradientB
        if position < 0 || position >= entries.count {
            return note(fb, c, y, w, "That colour is no longer in the gradient.")
        }
        colourStrip(fb, c, y, w, 9, entries.map { (entry: Int) -> VFDRGB? in VFDLabScreen.paletteSwatch(entry) })
        y += 9 + VFDW.gap + 2
        let current: Int = entries[position]
        let cols: Int = 8
        let gap: Int = 3
        let bw: Int = (w - (cols - 1) * gap) / cols
        let bh: Int = bw + 10
        for i in 0..<0x1E {
            let picked: Int = i
            let x: Int = c + (i % cols) * (bw + gap)
            let ty: Int = y + (i / cols) * (bh + gap)
            let code: String = i == 0x1D ? "OFF" : String(format: "%02X", i)
            if let rgb = paletteSwatch(i) {
                fb.fill(x, ty, bw, bw, fb.rgb(rgb))
            } else {
                fb.box(x, ty, bw, bw, VFDInk.dim)
            }
            if i == current {
                fb.box(x - 1, ty - 1, bw + 2, bh + 1, VFDInk.highlight)
            }
            fb.text(VFDW.cx(x, bw, code), ty + bw + 2, code, .small, i == current ? VFDInk.highlight : VFDInk.text)
            VFDW.tap(fb, x, ty, bw, bh, "gradcolour:\(i)", action: {
                var next: [Int] = entries
                next[position] = picked
                VFDLabScreen.closeSubPage(ctx)
                VFDLabScreen.applyGradient(ctx, hex, which, next, "Your gradient " + letter + " colour \(position + 1) = " + code)
            })
        }
        let rows: Int = (0x1E + cols - 1) / cols
        return y + rows * (bh + gap) + VFDW.gap
    }

    /// Every choice of a gradient selector as a strip of its colours, one under the other, so the
    /// 36 built-in gradients can be compared. A tap takes it.
    fileprivate static func gradientStripsPage(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                               _ kind: String, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let hex: String = HexUtils.canonicalHex(m.built).uppercased()
        let parts: [String] = kind.components(separatedBy: ":")
        let id: Int = parts.count > 1 ? (Int(parts[1]) ?? 0x0E) : 0x0E
        var y: Int = subPageHeader(ctx, fb, c, top, w, BandParams.name(id) + " — TAP ONE")
        let now: Int = VFDLabParamCache.values(hex).flatMap { (p: [Int]) -> Int? in id < p.count ? p[id] : nil } ?? -1
        let labelW: Int = 44
        let rowH: Int = VFDW.ctrlH
        for option in BandParams.options(id) {
            let value: Int = option.value
            if rowVisible(fb, y, rowH) {
                var short: String = option.label
                if value == 0xFF {
                    short = "YOURS A"
                } else if value == 0xFE {
                    short = "YOURS B"
                } else if value == 0x7F {
                    short = "RGB"
                } else if value & 0x80 != 0 {
                    short = "\((value & 0x7F) + 1)"
                } else {
                    short = "PALETTE"
                }
                let selected: Bool = value == now
                fb.box(c, y, w, rowH, selected ? VFDInk.highlight : VFDInk.dim)
                fb.textFit(c + 4, y + VFDW.ctrlText, short, labelW - 6, .small, selected ? VFDInk.highlight : VFDInk.text)
                colourStrip(fb, c + labelW, y + 2, w - labelW - 3, rowH - 4, gradientSwatches(hex, value))
                let said: String = option.label
                VFDW.tap(fb, c, y, w, rowH, "gradstrip:\(value)", action: {
                    VFDLabScreen.closeSubPage(ctx)
                    if let next = BandMotion.setting(hex, id, to: value) {
                        VFDLabScreen.setPacket(ctx, next, BandParams.name(id) + " = " + said)
                    } else {
                        VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for that — remove a step first")
                    }
                })
            }
            y += rowH + VFDW.gap
        }
        return y + VFDW.gap
    }

    // MARK: Patterns as cells

    /// True when some level in the parameter file follows sequence `which` (hard or smooth).
    fileprivate static func patternFollowed(_ now: [Int], _ which: Int) -> Bool {
        let hard: Int = 0x80 | BandPattern.driver(which)
        let smooth: Int = hard + 1
        for p in BandParams.all where p.kind == BandParam.Kind.level && p.id < now.count {
            if now[p.id] == hard || now[p.id] == smooth { return true }
        }
        return false
    }

    /// EVERY PARAMETER → Sequences, as pictures: each bit pattern is a row of on/off cells (tap a
    /// cell to flip it), each value list a row of level bars (tap one for its level).
    fileprivate static func patternRows(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ hex: String, _ now: [Int],
                                        _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = top
        let x: Int = c + 6
        let iw: Int = w - 6
        let perRow: Int = 8
        let gap: Int = 2
        let cw: Int = max(4, (iw - (perRow - 1) * gap) / perRow)
        let ch: Int = 13
        let pitch: Int = ch + 2
        let maxCells: Int = 48
        for which in 0..<4 {
            let seq: Int = which
            let name: String = seq < BandPattern.names.count ? BandPattern.names[seq] : "Sequence"
            let length: Int = BandPattern.length(now, seq)
            let followed: Bool = patternFollowed(now, seq)
            var head: String = VFDW.upper(name) + " · \(length) STEP"
            if length != 1 { head += "S" }
            if !followed { head += " · NOTHING FOLLOWS IT" }
            fb.textFit(x, y + 1, head, iw, .small, followed ? VFDInk.highlight : VFDInk.text)
            y += VFDW.labelH + 1
            if length == 0 {
                y = note(fb, x, y, iw, "Length 0: set its length below to give it steps.")
                continue
            }
            let shown: Int = min(length, maxCells)
            let isBits: Bool = BandPattern.isBits(seq)
            let bits: [Bool] = isBits ? BandPattern.bits(now, seq) : []
            let levels: [Int] = isBits ? [] : BandPattern.values(now, seq)
            for i in 0..<shown {
                let step: Int = i
                let bx: Int = x + (i % perRow) * (cw + gap)
                let by: Int = y + (i / perRow) * pitch
                let editable: Bool = BandPattern.editable(now, seq, step)
                if isBits {
                    let on: Bool = step < bits.count && bits[step]
                    if on {
                        fb.fill(bx, by, cw, ch, editable ? VFDInk.highlight : VFDInk.dim)
                    } else {
                        fb.box(bx, by, cw, ch, VFDInk.dim)
                    }
                    if editable {
                        VFDW.tap(fb, bx, by, cw, ch, "bit:\(seq):\(step)", action: {
                            if let next = BandPattern.togglingBit(hex, seq, step) {
                                VFDLabScreen.setPacket(ctx, next, name + ": step \(step + 1) " + (on ? "off" : "on"))
                            } else {
                                VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for that — remove a step first")
                            }
                        })
                    }
                } else {
                    let level: Int = step < levels.count ? levels[step] : 0
                    let bar: Int = (level * (ch - 2) + 254) / 255
                    fb.box(bx, by, cw, ch, VFDInk.dim)
                    if bar > 0 {
                        fb.fill(bx + 1, by + ch - 1 - bar, cw - 2, bar, editable ? VFDInk.highlight : VFDInk.dim)
                    }
                    if editable {
                        VFDW.tap(fb, bx, by, cw, ch, "level:\(seq):\(step)", action: {
                            VFDLabScreen.patternLevelMenu(ctx, hex, seq, step, level)
                        })
                    }
                }
            }
            y += ((shown + perRow - 1) / perRow) * pitch + VFDW.gap
            if length > shown {
                y = note(fb, x, y, iw, "+ \(length - shown) more steps (shown: the first \(shown)).")
            }
            if !followed {
                let driver: Int = BandPattern.driver(seq)
                ghostButton(fb, x, y, "BRIGHTNESS FOLLOWS IT", action: {
                    VFDLabScreen.setParam(ctx, hex, 0x37, 0x80 | driver)
                })
                y += VFDW.ctrlH + VFDW.gap
            }
        }
        return note(fb, x, y, iw, "Tap a cell to change it. A bright cell is on; a bar is a level. Speed, length and where the data sits are the rows below.")
    }

    /// One step of a value list: levels as live tiles, or TYPE A BYTE.
    fileprivate static func patternLevelMenu(_ ctx: VFDContext, _ hex: String, _ which: Int, _ step: Int, _ now: Int) {
        let name: String = which < BandPattern.names.count ? BandPattern.names[which] : "Value list"
        let title: String = name + " step \(step + 1)"
        var options: [(Int, String)] = []
        for v in [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0, 0xFF] {
            options.append((v, "\(v * 100 / 255) % (" + String(format: "%02X", v) + ")"))
        }
        let shownNow: Int = max(0, now)
        let nowText: String = "NOW " + String(format: "%02X", shownNow) + " · \(shownNow * 100 / 255) %."
        let typeByte: () -> Void = {
            ctx.prompt(title: VFDW.upper(title), message: "One byte, two hex digits: 00 is dark, FF is full.",
                       text: String(format: "%02X", max(0, now)), keyboard: .hex) { (typed: String) -> Void in
                let digits: String = String(typed.uppercased().filter { (ch: Character) -> Bool in "0123456789ABCDEF".contains(ch) }.prefix(2))
                guard digits.count == 2, let value = Int(digits, radix: 16) else { return }
                if let next = BandPattern.settingValue(hex, which, step, to: value) {
                    VFDLabScreen.setPacket(ctx, next, title + " = " + digits)
                } else {
                    VFDLabScreen.setPacketMessage(ctx, "No room left in the packet for that — remove a step first")
                }
            }
        }
        openOptionGallery(ctx, title, hex, options,
                          note: nowText + " The level this step gives whatever follows the list.",
                          extras: [(label: "TYPE A BYTE…", action: typeByte)], { (value: Int) -> String? in
            return BandPattern.settingValue(hex, which, step, to: value)
        })
    }

    // MARK: A long effect in two parts

    /// Under STORED ON BAND: BUILD A LONG EFFECT, called out when this packet is too long to send.
    fileprivate static func longEffectRow(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ hex: String, _ c: Int, _ top: Int,
                                          _ w: Int) -> Int {
        var y: Int = top
        let tooLong: Bool = HexUtils.legacyAdvertiseRejectReason(hex) != nil
        ghostButton(fb, c, y, "BUILD A LONG EFFECT", action: {
            VFDLabScreen.openSubPage(ctx, "longeffect")
        })
        y += VFDW.ctrlH + VFDW.gap
        if tooLong {
            y = note(fb, c, y, w, "TOO LONG FOR ONE PACKET — BUILD A LONG EFFECT SENDS IT IN TWO PARTS.", VFDInk.highlight)
        }
        return y
    }

    /// The steps of body bytes [from, to) of `hex`, one line each: "TITLE · BYTES".
    fileprivate static func stepLines(_ hex: String, from: Int, to: Int) -> [String] {
        var out: [String] = []
        for s in BandComposer.steps(hex) where s.start >= from && s.start < to {
            out.append(VFDW.upper(s.title) + " · " + s.hex.uppercased())
        }
        return out
    }

    /// BUILD A LONG EFFECT: the program cut in two at a step boundary. Part 1 is stored on the band
    /// as Stored 1, part 2 is the packet that runs it and then the rest. Both halves, the band
    /// engine's verdict, SEND PART 1 (STORE) and SEND PART 2.
    fileprivate static func longEffectPage(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                           _ c: Int, _ top: Int, _ w: Int) -> Int {
        let hex: String = HexUtils.canonicalHex(m.built).uppercased()
        let id: Int = longEffectId
        let slotName: String = BandStored.name(id)
        var y: Int = subPageHeader(ctx, fb, c, top, w, "BUILD A LONG EFFECT")
        if let msg = m.state.loadMsg {
            y = note(fb, c, y, w, msg, VFDInk.highlight)
        }
        var intro: String = "One packet carries only so much. The band can keep 17 program bytes as " + slotName
        intro += ": part 1 goes there, part 2 is a packet that runs " + slotName
        intro += " and then the rest. Send part 1, let it finish, then send part 2."
        y = note(fb, c, y, w, intro, VFDInk.text)
        let cache: VFDLabPictureCache = VFDLabPictureCache.splitting(hex)
        guard let parts = cache.split, let loc = BandComposer.locate(hex), let callLoc = BandComposer.locate(parts.call) else {
            y = note(fb, c, y, w, VFDW.upper("Cannot split this one"), VFDInk.highlight)
            y = note(fb, c, y, w, cache.splitRefusal, VFDInk.text)
            return note(fb, c, y, w, "Programs that wait — scene sequences, wait steps (44–47, F1–FF) — are never split: a stored part does not carry on after a wait the way a packet does.")
        }
        // Part 2 is "48 id" and then the steps from the cut on: the cut is that far from the end.
        let restBytes: Int = max(0, callLoc.bodyLength - 4)
        let cut: Int = max(2, loc.bodyLength - restBytes)
        let firstBytes: Int = cut - 2
        let storeHex: String = BandStored.storePacket(parts.store, id: id, before: parts.call) ?? ""
        let callHex: String = parts.call
        let sent: Bool = BandStored.known(id) == parts.store
        let ic: Int = c + 5
        let iw: Int = w - 10

        // Part 1.
        var r: Int = y + 4
        fb.text(ic, r, VFDText.fit("PART 1 · KEPT ON THE BAND AS " + VFDW.upper(slotName), iw), .small, VFDInk.dim)
        r += VFDW.line + 1
        for ln in stepLines(hex, from: 2, to: cut) {
            fb.text(ic, r, VFDText.fit(ln, iw), .small, VFDInk.text)
            r += VFDW.line
        }
        let storeFits: Bool = !storeHex.isEmpty && HexUtils.legacyAdvertiseRejectReason(storeHex) == nil
        var storeLine: String = "\(firstBytes) OF \(BandStored.size) BYTES · PACKET \(storeHex.count / 2) BYTES · "
        storeLine += storeFits ? "PLAYS NOTHING BY ITSELF" : "TOO LONG TO SEND"
        for ln in VFDLabText.wrap(storeLine, iw) {
            fb.text(ic, r, ln, .small, storeFits ? VFDInk.highlight : VFDInk.text)
            r += VFDW.line
        }
        fb.box(c, y, w, r - y + 3, sent ? VFDInk.highlight : VFDInk.dim)
        y = r + 3 + VFDW.gap

        // Part 2, with the engine's verdict once part 1 is on the band.
        let check: BandCheck = cache.splitCheck
        r = y + 4
        fb.text(ic, r, VFDText.fit("PART 2 · THE PACKET THAT RUNS IT", iw), .small, VFDInk.dim)
        r += VFDW.line + 1
        for ln in stepLines(callHex, from: 2, to: callLoc.bodyLength) {
            fb.text(ic, r, VFDText.fit(ln, iw), .small, VFDInk.text)
            r += VFDW.line
        }
        for ln in VFDLabText.wrapLines(VFDW.upper(check.headline), iw - 4, maxLines: 3) {
            fb.text(ic, r, ln, .small, VFDInk.highlight)
            r += VFDW.line
        }
        for line in check.notes {
            for ln in VFDLabText.wrap(line, iw) {
                fb.text(ic, r, ln, .small, VFDInk.text)
                r += VFDW.line
            }
        }
        fb.text(ic, r, "\(callHex.count / 2) BYTES · WITH PART 1 STORED", .small, VFDInk.dim)
        r += VFDW.line
        fb.box(c, y, w, r - y + 3, check.plays ? VFDInk.highlight : VFDInk.dim)
        y = r + 3 + VFDW.gap

        // The two parts playing together, as the band will show them.
        if check.plays {
            let face: Int = 29
            let leds: [VFDRGB?] = VFDLabScreen.longEffectLeds(callHex, id, parts.store, ctx.time)
            if !VFDBandFace.draw(fb, c, y, leds, VFDBandFace.style, size: face) {
                var z: Int = 0
                for spot in VFDLabGeo.zoneSpot {
                    let lx: Int = c + 2 + spot.c * 9
                    let ly: Int = y + 2 + spot.r * 9
                    if z < leds.count, let rgb = leds[z] {
                        VFDW.led(fb, lx, ly, 0, size: 7, fill: rgb)
                    } else {
                        VFDW.led(fb, lx, ly, nil, size: 7)
                    }
                    z += 1
                }
            }
            var tr: Int = y + 4
            for ln in VFDLabText.wrap("BOTH PARTS TOGETHER, AS THE BAND PLAYS THEM", w - face - 8) {
                fb.text(c + face + 8, tr, ln, .small, VFDInk.text)
                tr += VFDW.line
            }
            fb.wantsAnimation = true
            y += face + VFDW.gap + 2
        }

        if BandStored.overflowsSlot(hex) {
            y = note(fb, c, y, w, "This program is over \(BandStored.slotBytes) bytes: sent whole it would overflow the band's program slot and not play as written. In two parts each fits.")
        }
        let status: String = sent ? "PART 1 IS ON THE BAND (AS FAR AS THE APP KNOWS). NOW SEND PART 2." : "SEND PART 1 FIRST. THE BAND SHOWS NOTHING FOR IT."
        y = note(fb, c, y, w, status, VFDInk.highlight)
        let lab1: String = "SEND PART 1 (STORE)"
        let bw1: Int = VFDText.width(lab1) + 12
        VFDW.button(fb, L, c, y, bw1, lab1, primary: !sent, enabled: storeFits, action: {
            ctx.tx.transmit(hex: storeHex, label: "Long effect part 1 · store " + slotName)
            BandStored.remember(id, parts.store)
            VFDLabScreen.setPacketMessage(ctx, "Part 1 sent to the band as " + slotName + " — wait for the send to finish, then SEND PART 2")
        })
        y += VFDW.ctrlH + VFDW.gap + 1
        let lab2: String = "SEND PART 2"
        let bw2: Int = VFDText.width(lab2) + 12
        VFDW.button(fb, L, c, y, bw2, lab2, primary: sent, enabled: check.plays, action: {
            ctx.tx.transmit(hex: callHex, label: "Long effect part 2")
            let said: String = sent ? "Part 2 sent — the band runs " + slotName + " and then the rest"
                : "Part 2 sent — it only plays on a band that already holds part 1"
            VFDLabScreen.setPacketMessage(ctx, said)
        })
        y += VFDW.ctrlH + VFDW.gap + 1
        if sent {
            ghostButton(fb, c, y, "KEEP PART 2 AS THE LAB'S PACKET", action: {
                VFDLabScreen.closeSubPage(ctx)
                VFDLabScreen.setPacket(ctx, callHex, "This packet now runs " + slotName + " and then the rest — SAVE it to send it again (send part 1 again if the band lost it)")
            })
            y += VFDW.ctrlH + VFDW.gap
        }
        y = note(fb, c, y, w, "The two packets carry different repeat guards, so the band takes part 2 right after part 1. The band keeps " + slotName + " until another effect is stored over it.")
        return note(fb, c, y, w, "Programs that wait — scene sequences, wait steps (44–47, F1–FF) — are never split: a stored part does not carry on after a wait the way a packet does.")
    }

    /// The five LEDs of the call packet at `time` with part 1 taken as stored (nil = off). The
    /// timeline is worked out once per packet.
    fileprivate static func longEffectLeds(_ callHex: String, _ id: Int, _ store: [UInt8], _ time: Double) -> [VFDRGB?] {
        let cache: VFDLabLongEffectPreview = VFDLabLongEffectPreview.shared
        if cache.hex != callHex || cache.store != store {
            cache.hex = callHex
            cache.store = store
            cache.timeline = BandStored.assuming(id, store) { () -> BandTimeline? in
                BandFrameGenerator.timeline(fromHex: callHex)
            }
        }
        guard let t = cache.timeline else { return Array(repeating: nil, count: 5) }
        let loop: Double = Double(max(1, t.totalMs + 600))
        let ms: Int = time.isFinite ? Int((time * 1000).truncatingRemainder(dividingBy: loop).magnitude) : 0
        return t.leds(atMs: ms).map { (led: BandRGB) -> VFDRGB? in
            if led.isOff { return nil }
            let d = led.display
            return VFDRGB(unitRed: d.r, green: d.g, blue: d.b)
        }
    }
}

/// The long effect's two parts as one timeline, kept between frames.
@MainActor
private final class VFDLabLongEffectPreview {
    static let shared: VFDLabLongEffectPreview = VFDLabLongEffectPreview()
    var hex: String = "-"
    var store: [UInt8] = []
    var timeline: BandTimeline? = nil
    init() {}
}

// MARK: - Extras group

extension VFDLabScreen {
    fileprivate static func extrasGroup(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                        _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = hairline(fb, c, top, w)
        y = randomShow(ctx, fb, L, m, c, y - (VFDW.sectionGap - VFDW.gap) + 3, w)
        y = controlsSection(ctx, fb, L, m, c, y, w)
        y = presetsSection(ctx, fb, L, m, c, y, w)
        y = mbleSection(ctx, fb, L, m, c, y, w)
        return themesSection(ctx, fb, L, m, c, y, w)
    }

    /// RANDOM LIGHT SHOW: the text, INTERVAL MS (SettingSlider 500...30000 step 250, committed on
    /// release), START / STOP SHOW and the current packet's label while it runs.
    fileprivate static func randomShow(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                       _ c: Int, _ top: Int, _ w: Int) -> Int {
        var y: Int = VFDW.section(fb, L, c, top, w, "RANDOM LIGHT SHOW")
        y = note(fb, c, y, w, VFDLabCopy.showText)
        y = pickerRow(fb, c, y, w, "TUNE THE SHOW", BandShowOptions.load().summary, action: {
            VFDLabScreen.openSubPage(ctx, "showtune")
        })
        y = intervalSlider(ctx, fb, L, m, c, y, w)
        let running: Bool = ctx.tx.randomShowEnabled
        let lab: String = running ? "STOP SHOW" : "START SHOW"
        let bw: Int = VFDText.width(lab) + 12
        VFDW.button(fb, L, c, y + 1, bw, lab, primary: true, action: {
            VFDLabScreen.toggleShow(ctx)
        })
        if running {
            let current: String = ctx.tx.randomShowLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let shown: String = current.isEmpty ? "Rolling the dice…" : ctx.tx.randomShowLabel
            fb.textFit(c + bw + 8, y + 1 + VFDW.ctrlText, VFDW.upper(shown), w - bw - 8, .small, VFDInk.highlight)
        }
        y += 1 + VFDW.ctrlH + VFDW.gap
        let whenEnds: Bool = ctx.tx.showWhenEffectEnds
        y = VFDW.toggle(fb, L, c, y, w, "NEXT WHEN EFFECT ENDS", whenEnds, name: "toggle:SHOW WHEN ENDS",
                        labelColor: whenEnds ? VFDInk.highlight : VFDInk.dim, action: {
                            ctx.tx.setShowWhenEffectEnds(!ctx.tx.showWhenEffectEnds)
                        })
        let buzzes: Bool = ctx.tx.showBuzzEnabled
        return VFDW.toggle(fb, L, c, y, w, "SHOW BUZZES", buzzes, name: "toggle:SHOW BUZZES",
                           labelColor: buzzes ? VFDInk.highlight : VFDInk.dim, action: {
                               ctx.tx.setShowBuzz(!ctx.tx.showBuzzEnabled)
                           })
    }

    fileprivate static func intervalSlider(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout,
                                           _ m: VFDLabModel, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let ui: VFDUIState = m.ui
        let low: Double = 500
        let high: Double = 30000
        let step: Double = 250
        let value: Double = m.intervalMs
        let raw: Double = m.intervalDragging ? m.intervalDraft : value
        let shown: Double = snap(raw, low, high, step)
        let frac: Double = (shown - low) / (high - low)
        let valueText: String = String(Int(shown.rounded()))
        let end: Int = VFDW.slider(fb, L, c, top, w, "INTERVAL MS", valueText, frac, hint: VFDLabCopy.intervalHint,
                                   name: "slider:INTERVAL", canDec: value > low, canInc: value < high,
                                   onDec: {
                                       ui.setBool(VFDLabKeys.intervalDrag, false)
                                       let next: Double = VFDLabScreen.snap(value - step, low, high, step)
                                       VFDLabScreen.commitInterval(ctx, next)
                                   },
                                   onInc: {
                                       ui.setBool(VFDLabKeys.intervalDrag, false)
                                       let next: Double = VFDLabScreen.snap(value + step, low, high, step)
                                       VFDLabScreen.commitInterval(ctx, next)
                                   })
        // The bar's drag: the value follows the finger and is committed on release.
        let barRow: Int = VFDW.groupTop(L, top) + VFDW.labelH
        let bx: Int = c + VFDW.stepW + 4
        let bw: Int = w - 2 * (VFDW.stepW + 4)
        VFDW.tap(fb, bx - 2, barRow, bw + 4, VFDW.ctrlH, "slider:INTERVAL:bar",
                 drag: { (fraction: Double, ended: Bool) -> Void in
                     let span: Double = Double(bw + 4)
                     let barW: Double = Double(max(1, bw))
                     let pos: Double = (fraction * span - 2.0) / barW
                     let f: Double = min(max(pos, 0.0), 1.0)
                     let ms: Double = low + f * (high - low)
                     if ended {
                         ui.setBool(VFDLabKeys.intervalDrag, false)
                         VFDLabScreen.commitInterval(ctx, VFDLabScreen.snap(ms, low, high, step))
                     } else {
                         ui.setDouble(VFDLabKeys.intervalDraft, ms)
                         ui.setBool(VFDLabKeys.intervalDrag, true)
                     }
                 })
        return end
    }

    /// MY PRESETS (n): one row per user preset (tap loads it, the bin deletes it after a confirm,
    /// HOLD offers both). Nothing when there are none.
    fileprivate static func presetsSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout,
                                           _ m: VFDLabModel, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let presets: [MagicPacket] = m.presets
        if presets.isEmpty { return top }
        var y: Int = hairline(fb, c, top, w)
        y = VFDW.section(fb, L, c, y - (VFDW.sectionGap - VFDW.gap) + 3, w, "MY PRESETS (\(presets.count))")
        y -= VFDW.gap + 2
        for preset in presets {
            y = presetRow(ctx, fb, preset, c, y, w)
        }
        return y + VFDW.gap
    }

    /// LabPresetRow: label (text, uppercased) and hex, the Apple Watch star and the bin on the
    /// right (each its own tap), a dotted divider. Returns the next row's r.
    fileprivate static func presetRow(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ preset: MagicPacket,
                                      _ c: Int, _ r: Int, _ w: Int) -> Int {
        let binX: Int = c + w - VFDLabGeo.trashW - 4
        let starX: Int = binX - 4 - VFDStar.size - 8
        let y: Int = r + 3
        let end: Int = y + VFDW.line + 7 + 3
        if !rowVisible(fb, r, end + 1 - r) {
            return end + 1
        }
        let limit: Int = starX - 6 - c - 2
        let upperLabel: String = VFDW.upper(preset.label)
        fb.textFit(c + 2, y, upperLabel, limit, .small, VFDInk.text)
        fb.textFit(c + 2, y + VFDW.line, preset.hex, limit, .small, VFDInk.highlight)
        VFDStar.draw(fb, starX, y + 5, on: WatchFavoritesStore.shared.isStarred(hex: preset.hex))
        trash(fb, binX, y + 5, VFDInk.dim)
        fb.hline(c, end, w, VFDInk.dim, step: 2)
        let item: MagicPacket = preset
        VFDW.tap(fb, c, r, starX - 4 - c, end - r, "preset:" + upperLabel,
                 action: { VFDLabScreen.loadPreset(ctx, item) },
                 long: { VFDLabScreen.presetMenu(ctx, item) })
        VFDW.tap(fb, starX - 4, r, binX - starX, end - r, "preset:star:" + upperLabel,
                 action: {
                     VFDWatchSection.toggleStar(ctx, hex: item.hex, label: item.label,
                                                source: WatchFavorite.Source.labPreset)
                 })
        VFDW.tap(fb, binX - 4, r, c + w - binX + 4, end - r, "preset:delete:" + upperLabel,
                 action: { VFDLabScreen.askDelete(ctx, item) })
        return end + 1
    }

    /// MBLE TAP (LIGHTNING LANE): the token field, its payload (or why it is refused), MBLE ADV.
    fileprivate static func mbleSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout, _ m: VFDLabModel,
                                        _ c: Int, _ top: Int, _ w: Int) -> Int {
        let ui: VFDUIState = m.ui
        let token: String = m.token
        var y: Int = VFDW.section(fb, L, c, top, w, "MBLE TAP (LIGHTNING LANE)")
        y = VFDW.field(fb, L, c, y, w, nil, token, placeholder: "VMMS token hex", name: "field:MBLE TOKEN", action: {
            ctx.prompt(title: "VMMS TOKEN HEX", text: token, keyboard: .hex) { (typed: String) -> Void in
                ui.setString(VFDLabKeys.token, typed)
            }
        })
        let payload: [UInt8]? = MbleBeaconBuilder.manufacturerPayload(token)
        let trimmed: String = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if let bytes = payload {
                let text: String = "PAYLOAD " + HexUtils.bytesToHex(bytes)
                y = linesBlock(fb, c, y, VFDLabText.wrapLines(text, w, maxLines: 2), VFDInk.dim)
            } else {
                VFDW.alarmText(fb, c, y, "MBLE token too short")
                y += VFDW.line + VFDW.gap
            }
        }
        let canSend: Bool = ctx.vm.remoteLinkReady && payload != nil
        VFDW.button(fb, L, c, y + 1, nil, "MBLE ADV", enabled: canSend, action: {
            ctx.vm.mbleTapAndroid(tokenHex: ui.string(VFDLabKeys.token))
        })
        return y + 1 + VFDW.ctrlH + VFDW.gap
    }

    /// HAWKEYE THEMES (folded by default): the hint, then each category's theme rows.
    fileprivate static func themesSection(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ L: VFDLayout,
                                          _ m: VFDLabModel, _ c: Int, _ top: Int, _ w: Int) -> Int {
        let ui: VFDUIState = m.ui
        let collapsed: Bool = m.themesCollapsed
        var y: Int = VFDW.section(fb, L, c, top, w, "HAWKEYE THEMES", collapsed: collapsed, action: {
            let folded: Bool = ui.storedBool(VFDLabKeys.themesCollapsed, default: true)
            ui.setStoredBool(VFDLabKeys.themesCollapsed, !folded)
        })
        if collapsed { return y }
        y = linesBlock(fb, c, y, ["TAP SENDS · HOLD LOADS IN LAB"], VFDInk.dim)
        for category in MdeThemeCatalog.categories {
            y = linesBlock(fb, c, y + 2, [category.title], VFDInk.dim) - VFDW.gap + 1
            for theme in category.themes {
                y = themeRow(ctx, fb, theme, c, y, w)
            }
        }
        return y + VFDW.gap
    }

    /// LabThemeRow: a dim box; the title (text, uppercased) with the theme's colours as their
    /// #RRGGBB codes (dim), each after a 5 x 5 true-colour swatch, right-aligned beside it, or on a
    /// line of their own under the hex when both do not fit; the transmit hex (highlight,
    /// middle-cut). Tap sends it, HOLD loads it in the Lab. A row outside the clip is only measured.
    fileprivate static func themeRow(_ ctx: VFDContext, _ fb: VFDFrameBuffer, _ theme: MdeHawkeyeTheme,
                                     _ c: Int, _ r: Int, _ w: Int) -> Int {
        let ic: Int = c + 4
        let iw: Int = w - 8
        let codes: [String] = Array(theme.colors.prefix(5))
        let codesW: Int = swatchCodesWidth(codes)
        let themeTitle: String = theme.title
        let t: String = VFDW.upper(themeTitle)
        let beside: Bool = VFDText.width(t) + 8 + codesW <= iw
        let rows: Int = beside ? 1 : 2
        let h: Int = 4 + rows * VFDW.line + 7 + 4
        if !rowVisible(fb, r, h) {
            return r + h + 2
        }
        var y: Int = r + 4
        if beside {
            drawSwatchCodes(fb, codes, ic + iw - codesW, y, ic + iw)
        }
        fb.textFit(ic, y, t, iw, .small, VFDInk.text)
        y += VFDW.line
        let hex: String = theme.transmitHex
        fb.text(ic, y, VFDLabText.fitMiddle(hex, iw), .small, VFDInk.highlight)
        if !beside {
            y += VFDW.line
            drawSwatchCodes(fb, codes, ic, y, ic + iw)
        }
        fb.box(c, r, w, h, VFDInk.dim)
        VFDW.tap(fb, c, r, w, h, "theme:" + t,
                 action: { ctx.tx.transmit(hex: hex, label: themeTitle) },
                 long: { ctx.vm.loadInLab(hex: hex, label: themeTitle) })
        return r + h + 2
    }

    /// Width of the swatch codes: per colour a 5 x 5 swatch, 2 cells, "#RRGGBB"; 7 cells apart
    /// (the spacing of the codes joined by a space).
    fileprivate static func swatchCodesWidth(_ codes: [String]) -> Int {
        var total: Int = 0
        var i: Int = 0
        for code in codes {
            if i > 0 {
                total += 7
            }
            total += 7 + VFDText.width(code)
            i += 1
        }
        return total
    }

    /// The swatch codes from column x0 while they fit before `limit`; the first one that does not
    /// is cut with "…" (when its swatch and a character still fit), then the rest are dropped.
    fileprivate static func drawSwatchCodes(_ fb: VFDFrameBuffer, _ codes: [String], _ x0: Int, _ y: Int,
                                            _ limit: Int) {
        var x: Int = x0
        var i: Int = 0
        for code in codes {
            if i > 0 {
                x += 7
            }
            let textW: Int = VFDText.width(code)
            let room: Int = limit - x - 7
            if textW <= room {
                fb.fill(x, y + 1, 5, 5, fb.rgb(themeRGB(code)))
                fb.text(x + 7, y, code, .small, VFDInk.dim)
                x += 7 + textW
                i += 1
                continue
            }
            let short: String = String(code.prefix(1)) + VFDText.ellipsis
            if VFDText.width(short) <= room {
                fb.fill(x, y + 1, 5, 5, fb.rgb(themeRGB(code)))
                fb.textFit(x + 7, y, code, room, .small, VFDInk.dim)
            }
            break
        }
    }

    /// Whether rows [r, r + h) (drawing rows) reach the current clip; rows outside it are skipped
    /// cheaply (they would draw nothing).
    fileprivate static func rowVisible(_ fb: VFDFrameBuffer, _ r: Int, _ h: Int) -> Bool {
        let clip: (c: Int, r: Int, w: Int, h: Int) = fb.clipRect
        let top: Int = r + fb.originY
        let bottom: Int = top + h
        return bottom > clip.r && top < clip.r + clip.h
    }

    /// "#RRGGBB" as a true colour; black when the text is not a colour (labThemeSwatch).
    fileprivate static func themeRGB(_ text: String) -> VFDRGB {
        let clean: String = text.replacingOccurrences(of: "#", with: "")
        let value: Int = Int(clean, radix: 16) ?? 0
        return VFDColors.rgb(packed: value)
    }
}
