import SwiftUI
import UIKit

// SETTINGS > LED STRIP: the settings of a MagicBand LED strip (XIAO ESP32-S3 running
// firmware/magicband-esp32s3) over Bluetooth. Every control sends one of the strip's console
// commands (StripSettingsClient); the strip saves it to flash and answers.

/// The row in SETTINGS that opens the strip page.
struct SettingsStripSection: View {
    @State private var open: Bool = false

    init() {}

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("LED STRIP")
                .font(MMTheme.techHeader())
                .foregroundStyle(MMTheme.cyan)
            Text("A XIAO ESP32-S3 playing band effects on an LED strip: LEDs, pins, brightness, sleep.")
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                open = true
            } label: {
                HStack(spacing: 4) {
                    Text("STRIP SETTINGS")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.cyan)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MMTheme.textDim)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(MMTheme.panelLine, lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            .accessibilityLabel("Open LED strip settings")
        }
        .sheet(isPresented: $open) {
            StripSettingsView()
        }
    }
}

struct StripSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var client = StripSettingsClient.shared
    @EnvironmentObject private var store: MagicStore
    @State private var heardResult: String = ""
    @State private var confirmHeardClear: Bool = false

    @State private var nameText: String = ""
    @State private var ledsText: String = ""
    @State private var maText: String = ""
    @State private var orderText: String = ""
    @State private var idleText: String = ""
    @State private var everyText: String = ""
    @State private var listenText: String = ""
    @State private var brightness: Double = 128
    @State private var editingBrightness: Bool = false
    @State private var confirmSleep: Bool = false
    @State private var holdText: String = ""
    @State private var splitText: String = ""

    private static let colourOrders: [String] = ["grb", "rgb", "brg", "bgr", "rbg", "gbr", "grbw", "rgbw"]
    private static let sleepModes: [(key: String, label: String)] = [
        ("off", "OFF"), ("listen", "LISTEN"), ("button", "BUTTON"), ("timed", "TIMED"), ("nrf", "nRF BOARD"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                header
                statusBlock
                if client.found.count > 1 || (client.linkedID == nil && !client.found.isEmpty) {
                    foundList
                }
                directBlock
                if client.phase == .ready {
                    if hasButtonFirmware { buttonBlock }
                    stripBlock
                    colourBlock
                    sleepBlock
                    if hasListenFirmware { heardBlock }
                    pinsBlock
                    actionsBlock
                }
            }
            .padding(10)
        }
        .background(MMTheme.navy.ignoresSafeArea())
        .onAppear { client.start(); loadFields() }
        .onDisappear { client.stop() }
        .onChange(of: client.values) { _, _ in loadFields() }
        .onChange(of: client.heardReading) { _, reading in
            if !reading { importHeard() }
        }
        .alert("CLEAR HEARD PATTERNS?", isPresented: $confirmHeardClear) {
            Button("CLEAR", role: .destructive) { client.send("heard clear") }
            Button("CANCEL", role: .cancel) { }
        } message: {
            Text("The strip forgets the patterns it kept. Ones already added to the library stay there.")
        }
        .alert("SLEEP NOW?", isPresented: $confirmSleep) {
            Button("SLEEP") { client.send("sleep-now") }
            Button("CANCEL", role: .cancel) { }
        } message: {
            Text(sleepNowMessage)
        }
    }

    // MARK: Header and status

    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text("LED STRIP")
                    .font(MMTheme.techHeader(13))
                    .foregroundStyle(MMTheme.cyan)
                Text(client.linkedName.isEmpty ? "MagicBand strip settings" : client.linkedName)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
            }
            Spacer(minLength: 4)
            Button("DONE") { dismiss() }
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.cyan)
        }
    }

    private var statusBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(statusText)
                .font(MMTheme.techLabel())
                .foregroundStyle(statusIsWarning ? MMTheme.amber : MMTheme.cyan)
                .fixedSize(horizontal: false, vertical: true)
            if client.callingAwake {
                Text("Calling the strip awake. A sleeping strip only hears this with the nRF wake board fitted.")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !client.replyText.isEmpty {
                Text(client.replyText)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(client.replyIsError ? MMTheme.error : MMTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if client.phase == .ready {
                let woke = client.string("woke").uppercased()
                valueRow("FIRMWARE", client.string("v") + (woke.isEmpty ? "" : "  ·  WOKE: " + woke))
            }
        }
    }

    private var statusText: String {
        switch client.phase {
        case .idle: return "STARTING"
        case .bluetoothOff: return "BLUETOOTH IS OFF"
        case .notAllowed: return "BLUETOOTH NOT ALLOWED FOR MAGICMAKER"
        case .searching: return "LOOKING FOR A STRIP"
        case .connecting: return "LINKING TO " + (client.linkedName.isEmpty ? "THE STRIP" : client.linkedName)
        case .reading: return "READING SETTINGS"
        case .ready: return client.busy ? "SAVING" : "LINKED"
        case .restarting: return "STRIP RESTARTING, LINKING AGAIN WHEN IT IS BACK"
        }
    }

    private var statusIsWarning: Bool {
        client.phase == .bluetoothOff || client.phase == .notAllowed
    }

    private var foundList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("STRIPS IN RANGE")
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
            ForEach(client.found) { strip in
                Button {
                    client.choose(strip.id)
                } label: {
                    HStack {
                        Text(strip.name)
                            .font(MMTheme.techLabel())
                            .foregroundStyle(strip.id == client.linkedID ? MMTheme.cyan : MMTheme.textPrimary)
                        Spacer(minLength: 4)
                        Text("\(strip.rssi) dBm")
                            .font(MMTheme.techLabel())
                            .foregroundStyle(MMTheme.textDim)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .stroke(strip.id == client.linkedID ? MMTheme.cyan : MMTheme.panelLine, lineWidth: 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Direct and button (firmware 1.2+)

    /// Firmware 1.2 and later report the button; earlier strips can't take patterns from the app.
    private var hasButtonFirmware: Bool { client.values["button"] != nil }

    private var directBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            toggleRow("SEND MY PATTERNS HERE", isOn: client.direct,
                      note: "On: everything you send from the app also plays on this strip, with or without a transmitter. The phone stays linked after this page closes.") { on in
                client.setDirect(on)
            }
            if client.direct && client.phase == .ready && !hasButtonFirmware {
                Text("This strip's firmware is too old for this. Flash strip firmware 1.2 or later.")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var buttonBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("LOOK AND BUTTON")
            valueRow("SHOWING", Self.lookName(client.string("showing")))
            valueRow("DEFAULT", Self.lookName(client.string("default")))
            Text("The default shows whenever nothing is received. A received effect plays over it.")
                .font(MMTheme.techLabel(9))
                .foregroundStyle(MMTheme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                actionChip("PREV LOOK") { client.send("prev") }
                actionChip("NEXT LOOK") { client.send("next") }
                actionChip("TRANSMIT NOW") { client.send("transmit") }
            }
            HStack(spacing: 4) {
                actionChip("KEEP AS DEFAULT") { client.send("keep") }
                actionChip("CLEAR DEFAULT") { client.send("default none") }
            }
            caption("TRANSMIT BUTTON PIN, TO GND (restarts)")
            pinGrid(pins: StripPin.all, selected: client.int("button") ?? -1, allowNone: true) { gpio in
                client.send(gpio < 0 ? "button none" : "button \(gpio)")
            }
            fieldRow("HOLD TO TRANSMIT (ms)", text: $holdText, keyboard: .numberPad,
                     note: "Short press: next look. Held this long: transmits what is showing. 300 to 3000.") {
                client.send("hold " + holdText)
            }
        }
    }

    /// A packet the strip reports, in words.
    static func lookName(_ hex: String) -> String {
        let h = hex.uppercased()
        guard !h.isEmpty, h != "NONE", h.count >= 4,
              let last = UInt8(h.suffix(2), radix: 16) else { return "NONE" }
        let colour = PresetCatalog.starlightColorNames[Int(last & 0x1F)] ?? "COLOUR \(last & 0x1F)"
        if h.hasPrefix("8301CF9B") { return "WAND " + colour.uppercased() }
        if h.hasPrefix("8301CF0B") { return "NEW WAND " + String(h.suffix(3)) + " (" + colour.uppercased() + ")" }
        if h == "8301CC03000100E100E90C000F0F5D465BF005323748B0" { return "RAINBOW" }
        return "BAND EFFECT"
    }

    // MARK: Strip

    private var stripBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("STRIP")
            fieldRow("NAME", text: $nameText, keyboard: .default, note: "Up to 12 characters. Restarts the strip.") {
                client.send("name " + nameText)
            }
            fieldRow("LED COUNT", text: $ledsText, keyboard: .numberPad, note: "Restarts the strip.") {
                client.send("leds " + ledsText)
            }
            if !client.string("split").isEmpty {
                fieldRow("FIRST SECTION LEDs", text: $splitText, keyboard: .numberPad,
                         note: "Split the strip in two: the first this many LEDs, the rest the second. Each shows the whole pattern. 0 = one section.") {
                    client.send("split " + splitText)
                }
                toggleRow("SECOND SECTION RUNS BACK", isOn: client.flag("flip", on: "on"),
                          note: "On: for a strip folded over at the split, so both halves line up.") { on in
                    client.send(on ? "flip on" : "flip off")
                }
            }
            caption("DATA PIN (restarts)")
            pinGrid(pins: StripPin.all, selected: client.int("pin") ?? -1, allowNone: false) { gpio in
                client.send("pin \(gpio)")
            }
            caption("COLOUR ORDER (restarts)")
            chipGrid(Self.colourOrders.map { ($0, $0.uppercased()) }, selected: client.string("colour"), columns: 4) { key in
                client.send("colour " + key)
            }
            fieldRow("SEGMENT ORDER", text: $orderText, keyboard: .numbersAndPunctuation,
                     note: "Band LED for each equal part of the strip: 0 centre, 1-4 corners, up to 16.") {
                client.send("order " + orderText.replacingOccurrences(of: ",", with: " "))
            }
        }
    }

    private var colourBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("LIGHT")
            HStack(spacing: 6) {
                Text("BRIGHTNESS \(Int(brightness))")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                    .frame(width: 120, alignment: .leading)
                Slider(value: $brightness, in: 0...255, step: 1, onEditingChanged: { editing in
                    editingBrightness = editing
                    if !editing { client.send("bright \(Int(brightness))") }
                })
                .tint(MMTheme.cyan)
            }
            fieldRow("CURRENT LIMIT mA", text: $maText, keyboard: .numberPad,
                     note: "The strip dims to stay under this. 0 means no limit.") {
                client.send("ma " + maText)
            }
            toggleRow("TRUE GREEN", isOn: client.flag("green", on: "true"),
                      note: "On: colours as meant. Off: the band's own drive values.") { on in
                client.send(on ? "green true" : "green band")
            }
            toggleRow("RANGE GATE", isOn: client.flag("gate", on: "on"),
                      note: "On: ignore effects meant for bands closer to the sender, as a band does.") { on in
                client.send(on ? "gate on" : "gate off")
            }
            HStack(spacing: 6) {
                Text("SIGNAL OFFSET \(client.int("rssi") ?? 0) dB")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                Spacer(minLength: 4)
                Stepper("", onIncrement: {
                    client.send("rssi-offset \(min((client.int("rssi") ?? 0) + 1, 40))")
                }, onDecrement: {
                    client.send("rssi-offset \(max((client.int("rssi") ?? 0) - 1, -40))")
                })
                .labelsHidden()
            }
        }
    }

    // MARK: Sleep and pins

    private var sleepBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("SLEEP")
            chipGrid(sleepModesShown.map { ($0.key, $0.label) }, selected: client.string("sleep"),
                     columns: hasListenFirmware ? 5 : 4) { key in
                client.send("sleep " + key)
            }
            Text(sleepNote)
                .font(MMTheme.techLabel())
                .foregroundStyle(sleepNoteIsWarning ? MMTheme.amber : MMTheme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            if client.string("sleep") == "listen" {
                valueRow("32 kHz CRYSTAL", listenClockText)
            }
            if client.string("sleep") != "off" && client.string("sleep") != "listen" {
                fieldRow("AWAKE AFTER LAST EFFECT (s)", text: $idleText, keyboard: .numberPad, note: "10 to 3600.") {
                    client.send("idle " + idleText)
                }
            }
            if client.string("sleep") == "timed" {
                fieldRow("WAKE EVERY (s)", text: $everyText, keyboard: .numberPad, note: "5 to 3600.") {
                    client.send("every " + everyText)
                }
                fieldRow("LISTEN FOR (s)", text: $listenText, keyboard: .numberPad, note: "1 to 60, after each timed wake.") {
                    client.send("listen " + listenText)
                }
            }
        }
    }

    /// Firmware 2.1 and later report the learn switch and can light sleep while listening.
    private var hasListenFirmware: Bool { client.values["learn"] != nil }

    private var sleepModesShown: [(key: String, label: String)] {
        hasListenFirmware ? Self.sleepModes : Self.sleepModes.filter { $0.key != "listen" }
    }

    private var listenClockText: String {
        let xtal = client.string("xtal")
        let sleeping = client.string("lsleep") == "on"
        var text = xtal == "yes" ? "FOUND" : (xtal == "no" ? "NOT FOUND, USING THE MAIN CRYSTAL" : "UNKNOWN")
        if !sleeping { text += "  ·  LIGHT SLEEP OFF" }
        return text
    }

    private var sleepNote: String {
        switch client.string("sleep") {
        case "listen":
            return "Keeps hearing and playing park patterns, light sleeping between them. Switching to or from this mode restarts the strip. A default look or USB power keeps it awake."
        case "button":
            return "Deep sleep when quiet. A button from the wake pin to GND wakes it. Effects sent while it sleeps are missed."
        case "timed":
            return "Deep sleep when quiet, waking on the timer to listen briefly. Effects that end before it wakes are missed."
        case "nrf":
            return "Deep sleep when quiet. The nRF52840 wake board listens and wakes it on a park packet or this page."
        default:
            return "Always listening. Uses the most power."
        }
    }

    private var sleepNoteIsWarning: Bool {
        let mode = client.string("sleep")
        return (mode == "button" || mode == "nrf") && (client.int("wake") ?? -1) < 0
    }

    private var heardBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("HEARD PATTERNS")
            toggleRow("LEARN NEW PATTERNS", isOn: client.flag("learn", on: "on"),
                      note: "Keeps MagicBand patterns the strip hears that it hasn't kept yet, up to 32, oldest dropped first.") { on in
                client.send(on ? "learn on" : "learn off")
            }
            let count = client.int("heard") ?? 0
            valueRow("KEPT ON THE STRIP", "\(count)")
            HStack(spacing: 4) {
                actionChip(client.heardReading ? "READING \(client.heardRead.count)/\(count)" : "ADD TO LIBRARY") {
                    heardResult = ""
                    client.readHeard(count: count)
                }
                .disabled(count == 0 || client.heardReading)
                .opacity(count == 0 || client.heardReading ? 0.5 : 1)
                actionChip("CLEAR") { confirmHeardClear = true }
                    .disabled(count == 0 || client.heardReading)
                    .opacity(count == 0 || client.heardReading ? 0.5 : 1)
            }
            if !heardResult.isEmpty {
                Text(heardResult)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func importHeard() {
        let read = client.heardRead
        guard !read.isEmpty else { return }
        var added = 0
        var known = 0
        for entry in read {
            if let event = store.processHeardPacket(hex: entry.hex, rssi: entry.rssi, persistToSession: false) {
                if event.added { added += 1 } else { known += 1 }
            }
        }
        let skipped = read.count - added - known
        var text = "\(added) NEW IN THE LIBRARY, \(known) ALREADY THERE"
        if skipped > 0 { text += ", \(skipped) NOT KEPT" }
        heardResult = text
    }

    private var pinsBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("POWER AND WAKE PINS")
            caption("WAKE PIN" + (sleepNoteIsWarning ? " (needed for this sleep mode)" : ""))
            pinGrid(pins: StripPin.wakeCapable, selected: client.int("wake") ?? -1, allowNone: true) { gpio in
                client.send(gpio < 0 ? "wake none" : "wake \(gpio)")
            }
            caption("WAKE WHEN THE PIN GOES")
            chipGrid([("high", "HIGH (nRF BOARD)"), ("low", "LOW (BUTTON)")], selected: client.string("wakelevel"), columns: 2) { key in
                client.send("wake-level " + key)
            }
            caption("STRIP POWER SWITCH PIN")
            pinGrid(pins: StripPin.all, selected: client.int("power") ?? -1, allowNone: true) { gpio in
                client.send(gpio < 0 ? "power none" : "power \(gpio)")
            }
            caption("STRIP ON WHEN THE PIN IS")
            chipGrid([("high", "HIGH"), ("low", "LOW")], selected: client.string("poweron"), columns: 2) { key in
                client.send("power-on " + key)
            }
            caption("LINE FROM THE nRF BOARD (restarts)")
            pinGrid(pins: StripPin.all, selected: client.int("uart") ?? -1, allowNone: true) { gpio in
                client.send(gpio < 0 ? "uart none" : "uart \(gpio)")
            }
        }
    }

    private var actionsBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("ACTIONS")
            HStack(spacing: 4) {
                actionChip("BLINK") { client.send("blink") }
                actionChip("SLEEP NOW") { confirmSleep = true }
                    .disabled(client.string("sleep") == "off" || client.string("sleep") == "listen")
                    .opacity(client.string("sleep") == "off" || client.string("sleep") == "listen" ? 0.5 : 1)
                actionChip("RESTART") { client.send("reboot") }
            }
        }
    }

    private var sleepNowMessage: String {
        if client.string("sleep") == "timed" {
            return "The strip sleeps and wakes on its timer."
        }
        return "The strip sleeps until its wake pin wakes it."
    }

    // MARK: Fields

    private func loadFields() {
        nameText = client.string("name")
        ledsText = client.string("leds")
        maText = client.string("ma")
        orderText = client.string("order").replacingOccurrences(of: ",", with: " ")
        idleText = client.string("idle")
        everyText = client.string("every")
        listenText = client.string("listen")
        holdText = client.string("hold")
        splitText = client.string("split")
        if !editingBrightness, let b = client.int("bright") { brightness = Double(b) }
    }

    // MARK: Building blocks

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(MMTheme.techHeader())
            .foregroundStyle(MMTheme.cyan)
            .padding(.top, 6)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(MMTheme.techLabel())
            .foregroundStyle(MMTheme.textDim)
            .padding(.top, 2)
    }

    private func valueRow(_ key: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
            Spacer(minLength: 4)
            Text(value)
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.cyan)
        }
    }

    private func fieldRow(_ title: String, text: Binding<String>, keyboard: UIKeyboardType, note: String,
                          apply: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                Spacer(minLength: 4)
                TextField("", text: text)
                    .font(MMTheme.techLabel(12))
                    .foregroundStyle(MMTheme.textPrimary)
                    .keyboardType(keyboard)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 110)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(MMTheme.panelLine, lineWidth: 0.5))
                    .submitLabel(.done)
                    .onSubmit(apply)
                Button("SET", action: apply)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                    .frame(width: 40, height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(MMTheme.cyan, lineWidth: 0.5))
                    .buttonStyle(.plain)
                    .accessibilityLabel("Set " + title.lowercased())
            }
            Text(note)
                .font(MMTheme.techLabel(9))
                .foregroundStyle(MMTheme.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toggleRow(_ title: String, isOn: Bool, note: String, set: @escaping (Bool) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(isOn ? MMTheme.cyan : MMTheme.textDim)
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(get: { isOn }, set: { set($0) }))
                    .labelsHidden()
                    .tint(MMTheme.cyan)
                    .accessibilityLabel(title.lowercased())
            }
            Text(note)
                .font(MMTheme.techLabel(9))
                .foregroundStyle(MMTheme.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(MMTheme.techLabel())
                .foregroundStyle(selected ? MMTheme.cyan : MMTheme.textDim)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .overlay(RoundedRectangle(cornerRadius: 14)
                    .stroke(selected ? MMTheme.cyan : MMTheme.panelLine, lineWidth: 0.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chipGrid(_ items: [(String, String)], selected: String, columns: Int,
                          pick: @escaping (String) -> Void) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i]
                chip(item.1, selected: item.0 == selected) {
                    if item.0 != selected { pick(item.0) }
                }
            }
        }
    }

    private func pinGrid(pins: [StripPin], selected: Int, allowNone: Bool,
                         pick: @escaping (Int) -> Void) -> some View {
        var items: [(Int, String)] = pins.map { ($0.gpio, $0.label) }
        if allowNone { items.insert((-1, "NONE"), at: 0) }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i]
                chip(item.1, selected: item.0 == selected) {
                    if item.0 != selected { pick(item.0) }
                }
            }
        }
    }

    private func actionChip(_ label: String, action: @escaping () -> Void) -> some View {
        chip(label, selected: false, action: action)
    }
}
