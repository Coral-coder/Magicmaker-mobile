import SwiftUI

// Direct MagicBand+ pairing UI (for Settings / Setup) and the separate Lab Palette & Sequence
// Studio (for generating any unlocked color palette / animagictotl sequence and writing it to a
// paired MagicBand+ without impacting existing Lab functions).
// Mirrors Android `ui/MagicBandDirectUi.kt`.

// MARK: - Settings / Setup Pairing Section & Sheet

struct SettingsMagicBandSection: View {
    @ObservedObject private var band: MagicBandDirectClient = MagicBandDirectClient.shared
    @State private var sheetOpen: Bool = false

    init() {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("MAGICBAND+ DIRECT PAIR")
                .font(MMTheme.techHeader())
                .foregroundStyle(MMTheme.cyan)
            Text("Pair directly with your MagicBand+ over Bluetooth (0xFE03) to unlock and set any color palette or custom LED sequence as its default.")
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            statusCard
            Button {
                sheetOpen = true
            } label: {
                Text(band.isReady ? "MANAGE PAIRED BAND" : "PAIR / SETUP MAGICBAND+")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(MMTheme.cyan, lineWidth: 0.75))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $sheetOpen) {
            MagicBandPairingSheet()
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("STATUS")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
                Spacer(minLength: 4)
                Text(band.phase.label)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(band.isReady ? MMTheme.cyan : (band.isError ? MMTheme.error : MMTheme.textPrimary))
            }
            if !band.connectedName.isEmpty || !band.pairedName.isEmpty {
                HStack(spacing: 6) {
                    Text("BAND")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.textDim)
                    Spacer(minLength: 4)
                    Text(band.connectedName.isEmpty ? band.pairedName : band.connectedName)
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.textPrimary)
                        .lineLimit(1)
                }
            }
            if let colors = band.bandColors {
                HStack(spacing: 6) {
                    Text("BAND COLORS")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.textDim)
                    Spacer(minLength: 4)
                    ForEach(0..<colors.count, id: \.self) { idx in
                        Circle()
                            .fill(rgb8Color(colors[idx]))
                            .frame(width: 12, height: 12)
                            .overlay(Circle().stroke(MMTheme.panelLine, lineWidth: 0.5))
                    }
                }
            }
        }
        .padding(8)
        .background(MMTheme.panel)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(band.isReady ? MMTheme.cyan : MMTheme.panelLine, lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct MagicBandPairingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var band: MagicBandDirectClient = MagicBandDirectClient.shared
    @ObservedObject private var vfd: VFDSettings = VFDSettings.shared

    init() {}

    private var isVfd: Bool { vfd.theme == .vfd }
    private var bgColor: Color { isVfd ? Color.black : MMTheme.navy }
    private var panelColor: Color { isVfd ? Color(red: 0.03, green: 0.03, blue: 0.03) : MMTheme.panel }
    private var accentColor: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.highlight)]) : MMTheme.cyan }
    private var accentDim: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.dim)]) : MMTheme.cyanDim }
    private var primaryText: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.text)]) : MMTheme.textPrimary }
    private var dimText: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.dim)]) : MMTheme.textDim }
    private var lineColor: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.dim)]) : MMTheme.panelLine }
    private var errorColor: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.alarm)]) : MMTheme.error }
    private var radius: CGFloat { isVfd ? 0 : 6 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    statusPanel
                    actionControls
                    discoveredList
                    traceLog
                    Text("Tip: Hold the button on the back of your MagicBand+ until it pulses blue before pairing for the first time. Accept the iOS Bluetooth pairing prompt when it appears.")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(dimText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
            }
            .background(bgColor)
            .mmFullWidth()
            .navigationTitle("MagicBand+ Pairing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(bgColor, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(accentColor)
                }
            }
        }
        .tint(accentColor)
        .preferredColorScheme(.dark)
    }

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("STATUS")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(dimText)
                Spacer()
                Text(band.phase.label)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(band.isReady ? accentColor : (band.isError ? errorColor : primaryText))
            }
            if !band.connectedName.isEmpty || !band.pairedName.isEmpty {
                HStack {
                    Text("PAIRED BAND")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(dimText)
                    Spacer()
                    Text(band.connectedName.isEmpty ? band.pairedName : band.connectedName)
                        .font(MMTheme.techLabel())
                        .foregroundStyle(primaryText)
                }
            }
            if let colors = band.bandColors {
                HStack(spacing: 6) {
                    Text("BAND COLORS")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(dimText)
                    Spacer()
                    ForEach(0..<colors.count, id: \.self) { idx in
                        Circle()
                            .fill(rgb8Color(colors[idx]))
                            .frame(width: 14, height: 14)
                            .overlay(Circle().stroke(lineColor, lineWidth: 0.5))
                    }
                }
            }
            if !band.statusText.isEmpty {
                Text(band.statusText)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(band.isError ? errorColor : accentDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(panelColor)
        .overlay(RoundedRectangle(cornerRadius: radius).stroke(band.isReady ? accentColor : lineColor, lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }

    private var actionControls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if band.phase == .scanning {
                        band.stopScan()
                    } else {
                        band.startScan()
                    }
                } label: {
                    Text(band.phase == .scanning ? "STOP SCAN" : "SCAN & PAIR")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(bgColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: radius))
                }
                .buttonStyle(.plain)

                if band.isReady {
                    Button { band.disconnect() } label: {
                        outlineButtonLabel("DISCONNECT")
                    }
                    .buttonStyle(.plain)
                } else if band.hasSavedBand {
                    Button { band.reconnectSaved() } label: {
                        outlineButtonLabel("RECONNECT")
                    }
                    .buttonStyle(.plain)
                }
            }

            if band.isReady {
                HStack(spacing: 8) {
                    Button {
                        if let first = MagicBandDirectProtocol.palettes.first {
                            let frames = MagicBandDirectProtocol.generateSequence(palette: first, style: .swirl)
                            band.previewSequence(frames, loopCount: 1, label: "Test Blink")
                        }
                    } label: {
                        outlineButtonLabel("TEST BLINK")
                    }
                    .buttonStyle(.plain)
                    .disabled(band.busy)

                    Button { band.readPersonalizedColor() } label: {
                        outlineButtonLabel("READ COLORS")
                    }
                    .buttonStyle(.plain)
                    .disabled(band.busy)
                }
            }

            if band.hasSavedBand {
                Button { band.forgetPaired() } label: {
                    outlineButtonLabel("FORGET PAIRED BAND", color: dimText)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var discoveredList: some View {
        if !band.discovered.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("NEARBY / KNOWN BANDS (TAP TO PAIR)")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(accentDim)
                ForEach(band.discovered) { item in
                    let active: Bool = (item.id == band.connectedId && band.isReady)
                    Button {
                        band.connect(id: item.id, name: item.name)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(MMTheme.techLabel())
                                    .foregroundStyle(primaryText)
                                Text("\(item.rssi) dBm")
                                    .font(MMTheme.techLabel(9))
                                    .foregroundStyle(dimText)
                            }
                            Spacer()
                            Text(active ? "LINKED" : "PAIR")
                                .font(MMTheme.techLabel())
                                .foregroundStyle(accentColor)
                        }
                        .padding(8)
                        .background(active ? accentColor.opacity(0.14) : panelColor)
                        .overlay(RoundedRectangle(cornerRadius: radius).stroke(active ? accentColor : lineColor, lineWidth: 0.75))
                        .clipShape(RoundedRectangle(cornerRadius: radius))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// The exact packets of the last attempt, so a failed pairing can be copied and diagnosed.
    @ViewBuilder
    private var traceLog: some View {
        if !band.trace.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("PAIRING LOG")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(accentDim)
                Text(band.trace.joined(separator: "\n"))
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(panelColor)
                    .overlay(RoundedRectangle(cornerRadius: radius).stroke(lineColor, lineWidth: 0.75))
                Button { UIPasteboard.general.string = band.trace.joined(separator: "\n") } label: {
                    outlineButtonLabel("COPY PAIRING LOG")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func outlineButtonLabel(_ title: String, color: Color? = nil) -> some View {
        let fg: Color = color ?? accentColor
        return Text(title)
            .font(MMTheme.techLabel())
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(fg.opacity(0.75), lineWidth: 0.75))
            .contentShape(Rectangle())
    }
}

// MARK: - Separate Lab Buttons & Palette/Sequence Studio

/// Separate action block in the Lab tab — does not touch SEND / SAVE / TAG or any existing Lab
/// function. Provides direct Palette Studio + Play on Band actions for a paired MagicBand+.
struct LabBandPaletteSection: View {
    let labHex: String
    @ObservedObject private var band: MagicBandDirectClient = MagicBandDirectClient.shared
    @State private var studioOpen: Bool = false
    @State private var note: String = ""

    init(labHex: String) {
        self.labHex = labHex
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("PAIRED MAGICBAND+ PALETTES")
                    .font(MMTheme.techHeader())
                    .foregroundStyle(MMTheme.cyan)
                Spacer(minLength: 4)
                Text(band.isReady ? (band.connectedName.isEmpty ? "CONNECTED" : band.connectedName) : "NOT PAIRED")
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(band.isReady ? MMTheme.cyan : MMTheme.textDim)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                Button {
                    studioOpen = true
                } label: {
                    Text("PALETTE STUDIO")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.navy)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(MMTheme.cyan)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Button {
                    playLabOnBand()
                } label: {
                    Text("PLAY ON BAND")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.cyan)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MMTheme.cyan, lineWidth: 0.75))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(band.busy)
            }
            let feedback: String = note.isEmpty ? band.statusText : note
            if !feedback.isEmpty {
                Text(feedback)
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(band.isError ? MMTheme.error : MMTheme.cyanDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(MMTheme.panel.opacity(0.75))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(band.isReady ? MMTheme.cyan : MMTheme.panelLine, lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .sheet(isPresented: $studioOpen) {
            BandPaletteStudioView(labHex: labHex)
        }
    }

    private func playLabOnBand() {
        if !band.isReady {
            note = "Pair a MagicBand+ in Settings first"
            return
        }
        guard let frames = MagicBandDirectProtocol.framesFromLabHex(labHex), !frames.isEmpty else {
            note = "Current Lab packet has no E9 frames — open Palette Studio"
            return
        }
        note = "Playing Lab sequence on paired band..."
        band.previewSequence(frames, loopCount: 2, label: "Lab Effect")
    }
}

struct BandPaletteStudioView: View {
    let labHex: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var band: MagicBandDirectClient = MagicBandDirectClient.shared
    @ObservedObject private var vfd: VFDSettings = VFDSettings.shared

    @State private var selectedPaletteId: String = MagicBandDirectProtocol.palettes.first?.id ?? "classic_cyan"
    @State private var useCustom: Bool = false
    @State private var customC1: RGB8 = RGB8(r: 0, g: 220, b: 255)
    @State private var customC2: RGB8 = RGB8(r: 160, g: 40, b: 255)
    @State private var customC3: RGB8 = RGB8(r: 255, g: 200, b: 40)
    @State private var editingSlot: Int = 0
    @State private var style: MagicBandDirectProtocol.SequenceStyle = .swirl
    @State private var speedMs: Double = 130
    @State private var target: MagicBandDirectProtocol.AssetTarget = .defaultTheme
    @State private var localNote: String = ""

    init(labHex: String) {
        self.labHex = labHex
    }

    private var isVfd: Bool { vfd.theme == .vfd }
    private var bgColor: Color { isVfd ? Color.black : MMTheme.navy }
    private var panelColor: Color { isVfd ? Color(red: 0.03, green: 0.03, blue: 0.03) : MMTheme.panel }
    private var accentColor: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.highlight)]) : MMTheme.cyan }
    private var accentDim: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.dim)]) : MMTheme.cyanDim }
    private var primaryText: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.text)]) : MMTheme.textPrimary }
    private var dimText: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.dim)]) : MMTheme.textDim }
    private var lineColor: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.dim)]) : MMTheme.panelLine }
    private var errorColor: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.alarm)]) : MMTheme.error }
    private var radius: CGFloat { isVfd ? 0 : 6 }

    private var activePalette: MagicBandDirectProtocol.ColorPalette {
        if useCustom {
            return MagicBandDirectProtocol.ColorPalette(
                id: "custom", name: "Custom Palette", category: "CUSTOM",
                primary: customC1, secondary: customC2, accent: customC3
            )
        }
        return MagicBandDirectProtocol.palettes.first(where: { $0.id == selectedPaletteId })
            ?? MagicBandDirectProtocol.palettes[0]
    }

    private var frames: [AnimagictotlFrame] {
        MagicBandDirectProtocol.generateSequence(
            palette: activePalette,
            style: style,
            speedMs: Int(speedMs),
            labHex: labHex
        )
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                previewCard
                bandActionRow
                if !band.isReady && band.hasSavedBand {
                    Button { band.reconnectSaved() } label: {
                        Text("RECONNECT TO \(band.pairedName.uppercased())")
                            .font(MMTheme.techLabel())
                            .foregroundStyle(accentColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .overlay(RoundedRectangle(cornerRadius: radius).stroke(accentColor, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
                let feedback: String = band.statusText.isEmpty ? localNote : band.statusText
                if !feedback.isEmpty {
                    Text(feedback)
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(band.isError ? errorColor : accentColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        palettePickerSection
                        stylePickerSection
                        speedSection
                        targetSlotSection
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(10)
            .background(bgColor)
            .mmFullWidth()
            .navigationTitle("Band Palette Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(bgColor, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(accentColor)
                }
            }
        }
        .tint(accentColor)
        .preferredColorScheme(.dark)
    }

    private var previewCard: some View {
        let currentFrames: [AnimagictotlFrame] = frames
        let byteCount: Int = Animagictotl.encode(currentFrames).count
        return HStack(spacing: 12) {
            AnimagictotlPreviewFaceView(frames: currentFrames)
                .frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 3) {
                Text(activePalette.name.uppercased())
                    .font(MMTheme.techHeader())
                    .foregroundStyle(accentColor)
                Text("\(style.label) · \(currentFrames.count) FRAMES · \(byteCount) / \(Animagictotl.maxCustomAssetBytes) B")
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(accentDim)
                Text(style.note)
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(dimText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(panelColor)
        .overlay(RoundedRectangle(cornerRadius: radius).stroke(lineColor, lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }

    private var bandActionRow: some View {
        HStack(spacing: 6) {
            Button {
                if !band.isReady {
                    localNote = "Pair and connect your MagicBand+ in Settings first"
                } else {
                    localNote = "Previewing \(activePalette.name)..."
                    band.previewSequence(frames, loopCount: 2, label: activePalette.name)
                }
            } label: {
                Text("PREVIEW")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(accentColor)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .overlay(RoundedRectangle(cornerRadius: radius).stroke(accentColor, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .disabled(band.busy)

            Button {
                if !band.isReady {
                    localNote = "Pair and connect your MagicBand+ in Settings first"
                } else {
                    localNote = "Setting personalized RGB palette..."
                    band.setPersonalizedColor(activePalette)
                }
            } label: {
                Text("SET PALETTE")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(accentColor)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .overlay(RoundedRectangle(cornerRadius: radius).stroke(accentColor, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .disabled(band.busy)

            Button {
                if !band.isReady {
                    localNote = "Pair and connect your MagicBand+ in Settings first"
                } else {
                    localNote = "Writing \(activePalette.name) to \(target.label)..."
                    band.setDefaultTheme(palette: activePalette, frames: frames, target: target)
                }
            } label: {
                Text("SET DEFAULT")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(bgColor)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: radius))
            }
            .buttonStyle(.plain)
            .disabled(band.busy)
        }
    }

    private var palettePickerSection: some View {
        let cols: [GridItem] = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("COLOR PALETTES (ALL UNLOCKED)")
                    .font(MMTheme.techHeader())
                    .foregroundStyle(accentColor)
                Spacer()
                Button {
                    useCustom.toggle()
                } label: {
                    Text(useCustom ? "PRESETS" : "CUSTOM RGB")
                        .font(MMTheme.techLabel(9))
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .overlay(RoundedRectangle(cornerRadius: isVfd ? 0 : 5).stroke(accentColor, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }

            if useCustom {
                CustomPaletteEditorView(
                    c1: $customC1,
                    c2: $customC2,
                    c3: $customC3,
                    selectedSlot: $editingSlot
                )
            } else {
                LazyVGrid(columns: cols, spacing: 6) {
                    ForEach(MagicBandDirectProtocol.palettes) { pal in
                        let picked: Bool = !useCustom && pal.id == selectedPaletteId
                        Button {
                            useCustom = false
                            selectedPaletteId = pal.id
                            customC1 = pal.primary
                            customC2 = pal.secondary
                            customC3 = pal.accent
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(rgb8Color(pal.primary)).frame(width: 9, height: 9)
                                Circle().fill(rgb8Color(pal.secondary)).frame(width: 9, height: 9)
                                Circle().fill(rgb8Color(pal.accent)).frame(width: 9, height: 9)
                                Text(pal.name)
                                    .font(MMTheme.techLabel(9))
                                    .foregroundStyle(picked ? accentColor : primaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 7)
                            .background(picked ? accentColor.opacity(0.16) : panelColor)
                            .overlay(RoundedRectangle(cornerRadius: radius).stroke(picked ? accentColor : lineColor, lineWidth: 0.75))
                            .clipShape(RoundedRectangle(cornerRadius: radius))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var stylePickerSection: some View {
        let cols: [GridItem] = [
            GridItem(.flexible(), spacing: 4),
            GridItem(.flexible(), spacing: 4),
            GridItem(.flexible(), spacing: 4),
        ]
        return VStack(alignment: .leading, spacing: 6) {
            Text("SEQUENCE GENERATOR")
                .font(MMTheme.techHeader())
                .foregroundStyle(accentColor)
            LazyVGrid(columns: cols, spacing: 4) {
                ForEach(MagicBandDirectProtocol.SequenceStyle.allCases) { opt in
                    let on: Bool = (style == opt)
                    Button { style = opt } label: {
                        Text(opt.label)
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(on ? accentColor : dimText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(on ? accentColor.opacity(0.16) : panelColor)
                            .overlay(RoundedRectangle(cornerRadius: radius).stroke(on ? accentColor : lineColor, lineWidth: 0.5))
                            .clipShape(RoundedRectangle(cornerRadius: radius))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var speedSection: some View {
        if style != .fromLab {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("FRAME SPEED")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(dimText)
                    Spacer()
                    Text("\(Int(speedMs)) ms/frame")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(accentColor)
                }
                Slider(value: $speedMs, in: 60...350, step: 10)
                    .tint(accentColor)
            }
        }
    }

    private var targetSlotSection: some View {
        let cols: [GridItem] = [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)]
        return VStack(alignment: .leading, spacing: 6) {
            Text("DEFAULT BAND SLOT")
                .font(MMTheme.techHeader())
                .foregroundStyle(accentColor)
            LazyVGrid(columns: cols, spacing: 4) {
                ForEach(MagicBandDirectProtocol.AssetTarget.allCases) { opt in
                    let on: Bool = (target == opt)
                    Button { target = opt } label: {
                        Text(opt.label)
                            .font(MMTheme.techLabel(9))
                            .foregroundStyle(on ? accentColor : dimText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(on ? accentColor.opacity(0.16) : panelColor)
                            .overlay(RoundedRectangle(cornerRadius: radius).stroke(on ? accentColor : lineColor, lineWidth: 0.5))
                            .clipShape(RoundedRectangle(cornerRadius: radius))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(target.note)
                .font(MMTheme.techLabel(9))
                .foregroundStyle(dimText)
        }
    }
}

private struct CustomPaletteEditorView: View {
    @Binding var c1: RGB8
    @Binding var c2: RGB8
    @Binding var c3: RGB8
    @Binding var selectedSlot: Int
    @ObservedObject private var vfd: VFDSettings = VFDSettings.shared

    private var isVfd: Bool { vfd.theme == .vfd }
    private var bgColor: Color { isVfd ? Color.black : MMTheme.navy }
    private var panelColor: Color { isVfd ? Color(red: 0.03, green: 0.03, blue: 0.03) : MMTheme.panel }
    private var accentColor: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.highlight)]) : MMTheme.cyan }
    private var dimText: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.dim)]) : MMTheme.textDim }
    private var lineColor: Color { isVfd ? VFDSettings.color(vfd.palette[Int(VFDInk.dim)]) : MMTheme.panelLine }
    private var radius: CGFloat { isVfd ? 0 : 6 }

    private var current: RGB8 {
        if selectedSlot == 0 { return c1 }
        if selectedSlot == 1 { return c2 }
        return c3
    }

    private func update(_ next: RGB8) {
        if selectedSlot == 0 { c1 = next }
        else if selectedSlot == 1 { c2 = next }
        else { c3 = next }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                slotChip(0, "PRIMARY", c1)
                slotChip(1, "SECONDARY", c2)
                slotChip(2, "ACCENT", c3)
            }
            channelRow("R", value: Int(current.r), tint: Color.red) { v in
                update(RGB8(r: UInt8(v), g: current.g, b: current.b))
            }
            channelRow("G", value: Int(current.g), tint: Color.green) { v in
                update(RGB8(r: current.r, g: UInt8(v), b: current.b))
            }
            channelRow("B", value: Int(current.b), tint: Color.blue) { v in
                update(RGB8(r: current.r, g: current.g, b: UInt8(v)))
            }
        }
        .padding(8)
        .background(panelColor)
        .overlay(RoundedRectangle(cornerRadius: radius).stroke(lineColor, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }

    private func slotChip(_ idx: Int, _ title: String, _ rgb: RGB8) -> some View {
        let on: Bool = (selectedSlot == idx)
        return Button { selectedSlot = idx } label: {
            HStack(spacing: 4) {
                Circle().fill(rgb8Color(rgb)).frame(width: 11, height: 11)
                Text(title)
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(on ? accentColor : dimText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(on ? accentColor.opacity(0.16) : bgColor)
            .overlay(RoundedRectangle(cornerRadius: isVfd ? 0 : 5).stroke(on ? accentColor : lineColor, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: isVfd ? 0 : 5))
        }
        .buttonStyle(.plain)
    }

    private func channelRow(_ ch: String, value: Int, tint: Color, onChange: @escaping (Int) -> Void) -> some View {
        let binding = Binding<Double>(
            get: { Double(value) },
            set: { onChange(max(0, min(255, Int($0.rounded())))) }
        )
        return HStack(spacing: 6) {
            Text("\(ch) \(value)")
                .font(MMTheme.techLabel(9))
                .foregroundStyle(tint)
                .frame(width: 42, alignment: .leading)
            Slider(value: binding, in: 0...255, step: 1)
                .tint(tint)
        }
    }
}

private struct AnimagictotlPreviewFaceView: View {
    let frames: [AnimagictotlFrame]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.05)) { ctx in
            let leds: [RGB8] = currentLeds(at: ctx.date.timeIntervalSinceReferenceDate)
            Canvas { g, size in
                let cx: CGFloat = size.width / 2
                let cy: CGFloat = size.height / 2
                let r: CGFloat = min(size.width, size.height) * 0.44
                let ringRect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                g.fill(Path(ellipseIn: ringRect), with: .color(Color(red: 0.04, green: 0.06, blue: 0.10)))
                g.stroke(Path(ellipseIn: ringRect), with: .color(Color(red: 0.16, green: 0.25, blue: 0.38)), lineWidth: 1.5)
                let d: CGFloat = r * 0.52
                let pts: [CGPoint] = [
                    CGPoint(x: cx, y: cy),
                    CGPoint(x: cx + d, y: cy - d),
                    CGPoint(x: cx + d, y: cy + d),
                    CGPoint(x: cx - d, y: cy + d),
                    CGPoint(x: cx - d, y: cy - d),
                ]
                let dotR: CGFloat = min(size.width, size.height) * 0.11
                for i: Int in 0..<5 {
                    let c: RGB8 = i < leds.count ? leds[i] : RGB8(r: 0, g: 0, b: 0)
                    let lit: Bool = c.r != 0 || c.g != 0 || c.b != 0
                    let pt: CGPoint = pts[i]
                    if lit {
                        let col: Color = rgb8Color(c)
                        let glowR: CGFloat = dotR * 1.7
                        g.fill(Path(ellipseIn: CGRect(x: pt.x - glowR, y: pt.y - glowR, width: glowR * 2, height: glowR * 2)),
                               with: .color(col.opacity(0.28)))
                        g.fill(Path(ellipseIn: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)),
                               with: .color(col))
                    } else {
                        let offR: CGFloat = dotR * 0.85
                        g.fill(Path(ellipseIn: CGRect(x: pt.x - offR, y: pt.y - offR, width: offR * 2, height: offR * 2)),
                               with: .color(Color(red: 0.10, green: 0.14, blue: 0.20)))
                    }
                }
            }
        }
    }

    private func currentLeds(at nowSec: Double) -> [RGB8] {
        guard !frames.isEmpty else { return Array(repeating: RGB8(r: 0, g: 0, b: 0), count: 5) }
        if frames.count == 1 { return frames[0].leds }
        var totalMs: Int = 0
        for f in frames { totalMs += max(40, f.durationMs) }
        if totalMs <= 0 { return frames[0].leds }
        let ms: Int = Int((nowSec * 1000.0).truncatingRemainder(dividingBy: Double(totalMs)))
        var acc: Int = 0
        for f in frames {
            acc += max(40, f.durationMs)
            if ms < acc { return f.leds }
        }
        return frames[0].leds
    }
}

private func rgb8Color(_ c: RGB8) -> Color {
    Color(red: Double(c.r) / 255.0, green: Double(c.g) / 255.0, blue: Double(c.b) / 255.0)
}
