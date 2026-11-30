import SwiftUI

// IMAGINE tab: the random light show and everything it has made. NOW PLAYING (the current show
// effect on an animated band face, what the band does with it, STOP / START SHOW, SKIP, SAVE
// THIS), the show's switches and pace, TUNE THE SHOW, then the HISTORY of every effect the show
// has made (tap a row to send it again, SAVE to keep it in the library). The show itself runs in
// `TxEngine`, so it keeps playing across tab switches while the app is open. Moved here from the
// Lab (Android's `RandomLightShowSection`).

struct ImagineScreen: View {
    @EnvironmentObject var store: MagicStore
    @EnvironmentObject var tx: TxEngine

    @State private var intervalMs: Double = 3000
    @State private var primed: Bool = false
    /// What the last action did (sent, saved, refused); empty shows the list's hint.
    @State private var note: String = ""
    @State private var tuneOpen: Bool = false

    init() {}

    var body: some View {
        List {
            nowPlayingCard
                .mmListRow()
            showControls
                .mmListRow()
            historyHeader
                .mmListRow()
            if tx.showHistory.isEmpty {
                emptyRow
                    .mmListRow()
            } else {
                ForEach(tx.showHistory) { entry in
                    ImagineHistoryRow(
                        entry: entry,
                        onSend: { send(entry) },
                        onSave: { save(label: entry.label, hex: entry.hex) },
                        onRemove: { tx.removeShowHistory(entry.id) }
                    )
                    .mmListRow()
                }
            }
        }
        .mmListStyle()
        .onAppear {
            if !primed {
                intervalMs = Double(tx.randomShowIntervalMs)
                primed = true
            }
        }
        .sheet(isPresented: $tuneOpen) {
            ImagineTuneSheet()
        }
    }

    // MARK: Now playing

    private var currentHex: String {
        return tx.randomShowHex
    }

    private var currentLabel: String {
        let label: String = ImagineScreen.plainLabel(tx.randomShowLabel)
        if label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return tx.randomShowEnabled ? "ROLLING THE DICE…" : "NOTHING YET — START THE SHOW OR SKIP"
        }
        return label.uppercased()
    }

    /// Length, MOVES and BUZZ of the current effect, as the band engine reads it.
    private var currentFacts: String {
        if currentHex.isEmpty { return "" }
        let verdict: BandCheck = BandCheck.check(currentHex)
        if !verdict.plays { return verdict.headline.uppercased() }
        var parts: [String] = []
        let tenths: Int = (verdict.durationMs + 50) / 100
        parts.append("\(tenths / 10).\(tenths % 10) S")
        parts.append(verdict.moves ? "MOVES" : "STEADY")
        parts.append(verdict.buzzes ? "BUZZ" : "NO BUZZ")
        return parts.joined(separator: " · ")
    }

    private var nowPlayingCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            MMSectionTitle("NOW PLAYING")
            HStack(alignment: .center, spacing: 10) {
                if currentHex.isEmpty {
                    BandFaceView(leds: Array(repeating: BandRGB.off, count: 5), spill: false)
                        .frame(width: 72, height: 72)
                } else {
                    LabBandTile(hex: currentHex)
                        .id(currentHex)
                        .frame(width: 72, height: 72)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(currentLabel)
                        .font(MMTheme.techHeader())
                        .foregroundStyle(MMTheme.cyan)
                        .lineLimit(2)
                    if !currentFacts.isEmpty {
                        Text(currentFacts)
                            .font(MMTheme.techLabel())
                            .foregroundStyle(MMTheme.textDim)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button {
                    tx.setRandomShow(enabled: !tx.randomShowEnabled, intervalMs: ImagineScreen.milliseconds(intervalMs))
                } label: {
                    Text(tx.randomShowEnabled ? "STOP SHOW" : "START SHOW")
                        .font(MMTheme.techLabel())
                }
                .buttonStyle(.borderedProminent)
                .tint(MMTheme.cyan)
                Button {
                    tx.skipShow()
                    note = ""
                } label: {
                    Text("SKIP")
                        .font(MMTheme.techLabel())
                }
                .buttonStyle(.bordered)
                .tint(MMTheme.cyan)
                Button {
                    save(label: tx.randomShowLabel, hex: currentHex)
                } label: {
                    Text("SAVE THIS")
                        .font(MMTheme.techLabel())
                }
                .buttonStyle(.bordered)
                .tint(MMTheme.cyan)
                .disabled(currentHex.isEmpty)
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: Switches, pace, tune

    private var showControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            switchRow("NEXT WHEN EFFECT ENDS",
                      isOn: Binding(get: { tx.showWhenEffectEnds }, set: { on in tx.setShowWhenEffectEnds(on) }))
            switchRow("SHOW BUZZES",
                      isOn: Binding(get: { tx.showBuzzEnabled }, set: { on in tx.setShowBuzz(on) }))
            if !tx.showWhenEffectEnds {
                SettingSlider(
                    title: "INTERVAL",
                    value: $intervalMs,
                    range: 500...30000,
                    step: 250,
                    unit: "ms",
                    hint: "Pause between packets (each packet also plays for the command burst time).",
                    onCommit: { ms in intervalCommitted(ms) }
                )
            }
            Button {
                tuneOpen = true
            } label: {
                Text("TUNE THE SHOW · " + BandShowOptions.load().summary.uppercased())
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderless)
        }
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(MMTheme.techLabel())
                .foregroundStyle(isOn.wrappedValue ? MMTheme.cyan : MMTheme.textDim)
            Spacer(minLength: 4)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(MMTheme.cyan)
                .accessibilityLabel(title)
        }
    }

    // MARK: History

    private var historyHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                MMSectionTitle("HISTORY · \(tx.showHistory.count)")
                Spacer(minLength: 4)
                Button {
                    tx.clearShowHistory()
                    note = ""
                } label: {
                    Text("CLEAR")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(tx.showHistory.isEmpty ? MMTheme.textDim : MMTheme.amber)
                }
                .buttonStyle(.borderless)
                .disabled(tx.showHistory.isEmpty)
            }
            Text(note.isEmpty ? "TAP A ROW TO SEND IT AGAIN · SAVE KEEPS IT IN THE LIBRARY" : note.uppercased())
                .font(MMTheme.techLabel())
                .foregroundStyle(note.isEmpty ? MMTheme.textDim : MMTheme.cyan)
                .lineLimit(2)
        }
        .padding(.top, 6)
    }

    private var emptyRow: some View {
        Text("NOTHING YET — START THE SHOW. EVERY EFFECT IT MAKES LANDS HERE.")
            .font(MMTheme.techLabel())
            .foregroundStyle(MMTheme.textDim)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 32)
    }

    // MARK: Actions

    private func send(_ entry: ShowHistoryEntry) {
        tx.transmit(hex: entry.hex, label: entry.label)
        note = "Sent: " + ImagineScreen.plainLabel(entry.label)
    }

    /// Saves an effect as a preset of the library; the note line says how it went.
    private func save(label: String, hex: String) {
        if hex.isEmpty { return }
        let name: String = ImagineScreen.plainLabel(label)
        let refusal: String? = store.saveCustomPreset(label: name, hex: hex)
        note = refusal ?? ("Saved to the library: " + name)
    }

    /// A new pace applies to a running show at once; otherwise it is kept for START.
    private func intervalCommitted(_ ms: Double) {
        intervalMs = ms
        if tx.randomShowEnabled {
            tx.setRandomShow(enabled: true, intervalMs: ImagineScreen.milliseconds(ms))
        }
    }

    private static func milliseconds(_ value: Double) -> Int {
        if !value.isFinite { return 3000 }
        let bounded: Double = min(max(value, 0), 3_600_000)
        return Int(bounded)
    }

    /// A show effect's label without the show's "Show: " in front.
    static func plainLabel(_ label: String) -> String {
        if label.hasPrefix("Show: ") { return String(label.dropFirst(6)) }
        return label
    }
}

// MARK: - History row

/// One effect the show made: its face playing, its name; a tap sends it, SAVE keeps it, the bin
/// takes it out of the history.
private struct ImagineHistoryRow: View {
    let entry: ShowHistoryEntry
    let onSend: () -> Void
    let onSave: () -> Void
    let onRemove: () -> Void

    init(entry: ShowHistoryEntry, onSend: @escaping () -> Void, onSave: @escaping () -> Void,
         onRemove: @escaping () -> Void) {
        self.entry = entry
        self.onSend = onSend
        self.onSave = onSave
        self.onRemove = onRemove
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSend) {
                HStack(spacing: 8) {
                    LabBandTile(hex: entry.hex)
                        .frame(width: 34, height: 34)
                    Text(ImagineScreen.plainLabel(entry.label).uppercased())
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onSave) {
                Text("SAVE")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderless)
            Button(action: onRemove) {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundStyle(MMTheme.textDim)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove from history")
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Tune the show

/// TUNE THE SHOW: which kinds of effect the random show may make, no flashing and how fast. (The
/// VFD theme's page also picks the colours the show keeps to.)
private struct ImagineTuneSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var options: BandShowOptions = BandShowOptions.load()

    init() {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    MMSectionTitle("TUNE THE SHOW")
                    Spacer(minLength: 4)
                    Button {
                        dismiss()
                    } label: {
                        Text("DONE")
                            .font(MMTheme.techHeader())
                            .foregroundStyle(MMTheme.cyan)
                    }
                    .buttonStyle(.plain)
                }
                Text("What the random light show may make. Now: " + options.summary + ".")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if !options.isEverything {
                    Button {
                        apply(BandShowOptions.all)
                    } label: {
                        Text("ALLOW EVERYTHING")
                            .font(MMTheme.techLabel())
                    }
                    .buttonStyle(.bordered)
                    .tint(MMTheme.cyan)
                }
                groupTitle("KINDS OF EFFECT")
                ForEach(BandShowOptions.Kind.allCases, id: \.rawValue) { kind in
                    tuneRow(kind.label.uppercased(), on: options.allows(kind), enabled: true) {
                        apply(options.setting(kind, !options.allows(kind)))
                    }
                }
                groupTitle("FLASHING")
                tuneRow("NO FLASHING", on: options.noFlashing, enabled: true) {
                    var next: BandShowOptions = options
                    next.noFlashing = !options.noFlashing
                    apply(next)
                }
                groupTitle("HOW FAST")
                ForEach(0..<4, id: \.self) { speed in
                    speedRow(speed)
                }
                Text("The time one frame lasts; a pass is 30 frames. At least one stays on.")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .background(MMTheme.navy)
        .preferredColorScheme(.dark)
    }

    private func speedRow(_ speed: Int) -> some View {
        let on: Bool = options.allowsSpeed(speed)
        let only: Bool = on && options.allowedSpeeds.count == 1
        let labels: [String] = BandShowOptions.speedLabels
        let title: String = speed < labels.count ? labels[speed] : "Speed \(speed)"
        return tuneRow(title.uppercased(), on: on, enabled: !only) {
            apply(options.togglingSpeed(speed))
        }
    }

    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(MMTheme.techHeader())
            .foregroundStyle(MMTheme.cyan)
            .padding(.top, 6)
    }

    private func tuneRow(_ title: String, on: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(on ? MMTheme.cyan : MMTheme.textDim)
                Spacer(minLength: 4)
                Text(on ? "ON" : "OFF")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(on ? MMTheme.cyan : MMTheme.textDim)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func apply(_ next: BandShowOptions) {
        BandShowOptions.save(next)
        options = next
    }
}
