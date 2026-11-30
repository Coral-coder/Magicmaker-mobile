import SwiftUI

// ALL BAND CONTROLS — the complete instruction set (BandControls), at the bottom of the Lab above
// the stored presets. Every control the band understands, grouped by what it is for, each with its
// plain-language description, its byte format and ADD TO PACKET (appends it to the effect you are
// building). This is the reference and the way in for the advanced instructions the simple builder
// above does not surface.
struct LabControlsSection: View {
    /// The Lab's current packet; ADD appends a control to its effect.
    let hex: String
    let onAdd: (String) -> Void

    @State private var open: Bool = false
    @State private var openFamily: BandControl.Family? = nil
    @State private var detail: BandControl? = nil

    private var canAdd: Bool { BandComposer.locate(HexUtils.canonicalHex(hex)) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(MMTheme.cyanDim)
                    Text("ALL BAND CONTROLS").font(MMTheme.techHeader()).foregroundStyle(MMTheme.cyan)
                    Spacer(minLength: 0)
                    Text("\(BandControls.all.count)").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text("Every instruction the band's light engine understands. Tap one to read what it does; ADD TO PACKET drops it into the effect you are building, where you can edit it like any other step.")
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(MMTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                if !canAdd {
                    Text("Load or build an effect above to add controls to it.")
                        .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.amber)
                }
                ForEach(BandControl.Family.allCases, id: \.self) { family in
                    familyBlock(family)
                }
            }
        }
        .sheet(item: $detail) { control in
            LabControlDetailSheet(control: control, canAdd: canAdd, onAdd: {
                detail = nil
                if let next = BandComposer.appendingStep(HexUtils.canonicalHex(hex), control.bytes) {
                    onAdd(next)
                }
            }, onClose: { detail = nil })
        }
    }

    private func familyBlock(_ family: BandControl.Family) -> some View {
        let controls: [BandControl] = BandControls.inFamily(family)
        let expanded: Bool = openFamily == family
        return VStack(alignment: .leading, spacing: 3) {
            Button {
                withAnimation(.easeInOut(duration: 0.12)) { openFamily = expanded ? nil : family }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "minus" : "plus")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(MMTheme.cyanDim).frame(width: 14)
                    Text(family.rawValue.uppercased()).font(MMTheme.techLabel(10)).foregroundStyle(MMTheme.textPrimary)
                    Spacer(minLength: 0)
                    Text("\(controls.count)").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                Text(family.blurb).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
                ForEach(controls.indices, id: \.self) { i in
                    controlRow(controls[i])
                }
            }
        }
    }

    private func controlRow(_ control: BandControl) -> some View {
        Button { detail = control } label: {
            HStack(spacing: 8) {
                Text(control.hex)
                    .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyan)
                    .frame(width: 70, alignment: .leading).lineLimit(1).truncationMode(.middle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(control.name.uppercased()).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textPrimary)
                    Text(control.doc).font(MMTheme.techLabel(8)).foregroundStyle(MMTheme.textDim)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: control.caution.isEmpty ? "chevron.right" : "exclamationmark.triangle")
                    .font(.system(size: 9)).foregroundStyle(control.caution.isEmpty ? MMTheme.cyanDim : MMTheme.amber)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MMTheme.panel.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct LabControlDetailSheet: View {
    let control: BandControl
    let canAdd: Bool
    let onAdd: () -> Void
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(control.family.rawValue.uppercased())
                        .font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyanDim)
                    Text(control.doc).font(MMTheme.techLabel(11)).foregroundStyle(MMTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    row("FORMAT", control.format)
                    row("EXAMPLE BYTES", control.hex)
                    if !control.lightsOnItsOwn {
                        label("This control ends or gates the program; it does not light the LEDs by itself. Combine it with colour and motion steps.", MMTheme.textDim)
                    }
                    if !control.caution.isEmpty {
                        label("⚠︎ " + control.caution, MMTheme.amber)
                    }
                    // A live preview of a minimal effect that uses this control.
                    if control.lightsOnItsOwn {
                        Text("PREVIEW (THIS CONTROL AFTER A SOLID COLOUR)").font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyanDim)
                        LabBandTile(hex: LabControlDetailSheet.demo(control)).frame(width: 90, height: 90)
                    }
                    Button {
                        onAdd()
                    } label: {
                        Text(canAdd ? "ADD TO PACKET" : "BUILD AN EFFECT FIRST")
                            .font(MMTheme.techHeader()).frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.borderedProminent).tint(MMTheme.cyan).disabled(!canAdd)
                }
                .padding(16)
            }
            .background(MMTheme.navy)
            .navigationTitle(control.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("CLOSE") { onClose() } } }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.cyanDim)
            Text(value).font(MMTheme.techLabel(11)).foregroundStyle(MMTheme.textPrimary).textSelection(.enabled)
        }
    }

    private func label(_ text: String, _ colour: Color) -> some View {
        Text(text).font(MMTheme.techLabel(9)).foregroundStyle(colour).fixedSize(horizontal: false, vertical: true)
    }

    /// A minimal effect that shows the control doing something: a solid colour then the control.
    static func demo(_ control: BandControl) -> String {
        let body: [UInt8] = [0x00, 0x25, 0x0E, 0xFB] + control.bytes + [0xB0]
        return "8301E9" + String(format: "%02X", body.count) + HexUtils.bytesToHex(body).uppercased()
    }
}
