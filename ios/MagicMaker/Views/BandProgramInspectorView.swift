import SwiftUI

// "WHAT IT DOES": the effect's program decoded into plain-language steps (BandProgramDecoder), each
// an EDITABLE block — tap one to change it with the right control (colour, buzz, rotate, or its raw
// bytes with the label shown), and the packet is rebuilt. The long hex run the Lab used to show as
// one opaque "DATA" block is now the real, editable instructions. Pinned under the Packet Anatomy.
struct BandProgramInspectorView: View {
    let hex: String
    /// Hand a rewritten whole-packet hex (and a short title) back to the builder.
    var onEdit: ((String, String) -> Void)? = nil

    @State private var open: Bool = true
    @State private var editing: ProgramEditTarget? = nil

    private var steps: [ProgramStep] {
        guard let effect = DisneyTlv.parse(HexUtils.canonicalHex(hex))?.effect else { return [] }
        return BandProgramDecoder.explain(body: effect.value)
    }

    var body: some View {
        let list = steps
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(MMTheme.cyanDim)
                        Text("WHAT IT DOES — TAP A STEP TO CHANGE IT")
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(MMTheme.cyanDim)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    VStack(spacing: 3) {
                        ForEach(Array(list.enumerated()), id: \.offset) { _, step in
                            row(step)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sheet(item: $editing) { target in
                ProgramStepEditorSheet(packetHex: HexUtils.canonicalHex(hex), step: target.step,
                                       onApply: { newHex in
                                           editing = nil
                                           onEdit?(newHex, target.step.title)
                                       },
                                       onCancel: { editing = nil })
            }
        }
    }

    private func row(_ step: ProgramStep) -> some View {
        let editable = onEdit != nil && step.length > 0
        return Button {
            if editable { editing = ProgramEditTarget(id: "\(step.start)", step: step) }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Text(step.hex.isEmpty ? "—" : step.hex)
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(MMTheme.cyan)
                    .frame(width: 74, alignment: .leading)
                    .lineLimit(1)
                    .truncationMode(.middle)
                VStack(alignment: .leading, spacing: 0) {
                    Text(step.title.uppercased())
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(MMTheme.textPrimary)
                    Text(step.detail)
                        .font(MMTheme.techLabel(8))
                        .foregroundStyle(MMTheme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if editable {
                    Image(systemName: "pencil")
                        .font(.system(size: 9))
                        .foregroundStyle(MMTheme.cyanDim)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editable)
    }
}

private struct ProgramEditTarget: Identifiable {
    let id: String
    let step: ProgramStep
}

// MARK: - Editor sheet

/// Edits one decoded instruction. The byte(s) at `step.start` in the E9 body are replaced in place
/// (same length) and the whole packet is rebuilt, so the step list and preview update immediately.
private struct ProgramStepEditorSheet: View {
    let packetHex: String
    let step: ProgramStep
    let onApply: (String) -> Void
    let onCancel: () -> Void

    /// The raw bytes of this step, as the editable fallback.
    @State private var rawHex: String = ""
    /// For colour steps: the palette index of each colour byte.
    @State private var colours: [Int] = []
    /// For buzz steps: the buzz pattern 0...15.
    @State private var buzz: Int = 0
    /// For rotate/shuffle: 0 rotate, 1 shuffle.
    @State private var arrange: Int = 0

    private var body0: [UInt8] { HexUtils.hexToBytes(packetHex) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(step.title.uppercased())
                        .font(MMTheme.techHeader())
                        .foregroundStyle(MMTheme.cyan)
                    Text(step.detail)
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(MMTheme.textDim)
                    Text("BYTES \(step.hex)")
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(MMTheme.cyanDim)
                }
                editor
            }
            .mmFullWidth()
            .navigationTitle("EDIT STEP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("CANCEL") { onCancel() } }
                ToolbarItem(placement: .confirmationAction) { Button("APPLY") { apply() } }
            }
            .onAppear(perform: load)
        }
    }

    @ViewBuilder private var editor: some View {
        switch kind {
        case .colour:
            Section("COLOURS") {
                ForEach(colours.indices, id: \.self) { i in
                    PalettePickerRow(label: colours.count == 1 ? "Colour" : "LED \(i)", index: Binding(
                        get: { colours[i] }, set: { colours[i] = $0 }))
                }
            }
        case .buzz:
            Section("VIBRATION") {
                Picker("Pattern", selection: $buzz) {
                    Text("Off").tag(0)
                    ForEach(1..<16, id: \.self) { Text("Pattern \($0)").tag($0) }
                }
            }
        case .arrange:
            Section("MOTION") {
                Picker("Movement", selection: $arrange) {
                    Text("Rotate").tag(0)
                    Text("Shuffle").tag(1)
                }
                .pickerStyle(.segmented)
            }
        case .raw:
            Section("BYTES (HEX)") {
                TextField("hex", text: $rawHex)
                    .font(MMTheme.techLabel())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                Text("Advanced: the raw bytes of this instruction. Keep the same length (\(step.length) byte\(step.length == 1 ? "" : "s")).")
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(MMTheme.textDim)
            }
        }
    }

    private enum Kind { case colour, buzz, arrange, raw }
    private var kind: Kind {
        switch step.title {
        case "Solid colour", "Per-LED colours": return .colour
        case "Vibration", "No buzz": return .buzz
        case "Rotate", "Shuffle": return .arrange
        default: return .raw
        }
    }

    private func load() {
        let b = body0
        rawHex = step.hex
        let r = stepRange(in: b)
        guard let range = r else { return }
        let bytes = Array(b[range])
        switch kind {
        case .colour:
            // op at bytes[0]; colour bytes follow (operand is first colour for 0F, or the single
            // operand for 0E).
            if bytes.first == 0x0E {
                colours = [Int(bytes.count > 1 ? bytes[1] : 0) & 0x1F]
            } else {
                colours = bytes.dropFirst().map { Int($0) & 0x1F }
                if colours.isEmpty { colours = [0] }
            }
        case .buzz:
            buzz = Int((bytes.first ?? 0xB0)) & 0x0F
        case .arrange:
            arrange = bytes.first == 0x31 ? 1 : 0
        case .raw:
            break
        }
    }

    private func apply() {
        var b = body0
        guard let range = stepRange(in: b) else { onCancel(); return }
        var repl: [UInt8]
        switch kind {
        case .colour:
            let op = b[range.lowerBound]
            if op == 0x0E {
                // keep the LED-field (top 3 bits of the operand), swap the colour.
                let field = (range.count > 1 ? Int(b[range.lowerBound + 1]) : 0) & 0xE0
                repl = [0x0E, UInt8(field | (colours.first ?? 0) & 0x1F)]
            } else {
                // 0F: operand (first byte after op) carries the field in its top bits + colour 0.
                let operand = range.count > 1 ? Int(b[range.lowerBound + 1]) : 0
                var bytes: [UInt8] = [op]
                for (i, c) in colours.enumerated() {
                    if i == 0 { bytes.append(UInt8((operand & 0xE0) | (c & 0x1F))) }
                    else { bytes.append(UInt8(c & 0x1F)) }
                }
                repl = bytes
            }
        case .buzz:
            repl = [UInt8(0xB0 | (buzz & 0x0F))]
        case .arrange:
            repl = [UInt8(arrange == 1 ? 0x31 : 0x30)]
        case .raw:
            let bytes = HexUtils.hexToBytes(rawHex.filter { $0.isHexDigit })
            repl = bytes.isEmpty ? Array(b[range]) : bytes
        }
        // Replace in place.
        b.replaceSubrange(range, with: repl)
        onApply(HexUtils.bytesToHex(b).uppercased())
    }

    /// The absolute byte range of this step inside the whole packet (E9 body offset + step.start).
    private func stepRange(in b: [UInt8]) -> Range<Int>? {
        guard let bodyStart = e9BodyStart(b) else { return nil }
        let lo = bodyStart + step.start
        let hi = min(lo + step.length, b.count)
        guard lo >= 0 && lo < hi && hi <= b.count else { return nil }
        return lo..<hi
    }

    private func e9BodyStart(_ b: [UInt8]) -> Int? {
        guard b.count >= 4, b[0] == 0x83, b[1] == 0x01 else { return nil }
        var i = 2
        while i + 1 < b.count {
            let len = Int(b[i + 1] & 0x1F)
            if b[i] == 0xE9 { return i + 2 }
            i += 2 + len
        }
        return nil
    }
}

/// One palette colour picker: a scrolling row of swatches 0...0x1F with the current one ringed.
private struct PalettePickerRow: View {
    let label: String
    @Binding var index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(0..<32, id: \.self) { i in
                        swatch(i)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func swatch(_ i: Int) -> some View {
        let colour: Color = BandEngine.paletteColour(i).map { Color(bandRGB: $0) }
            ?? (i == 0x1F ? MMTheme.cyan : Color(red: 0.08, green: 0.14, blue: 0.23))
        let special = i == 0x1D || i == 0x1E || i == 0x1F
        return Button { index = i } label: {
            ZStack {
                Circle().fill(colour).frame(width: 22, height: 22)
                if special {
                    Text(i == 0x1D ? "×" : i == 0x1F ? "?" : "•")
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                }
            }
            .overlay(Circle().stroke(index == i ? MMTheme.cyan : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }
}
