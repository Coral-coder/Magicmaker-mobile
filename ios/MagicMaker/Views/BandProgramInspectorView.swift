import SwiftUI

// "WHAT IT DOES": the effect's program decoded into plain-language steps (BandProgramDecoder), so the
// long hex run the Lab used to show as an opaque DATA block reads as the instructions it really is —
// set a colour, rotate, write a motion parameter, buzz. Each row shows the exact bytes, a short
// label and one line of explanation. Pinned under the Packet Anatomy.
struct BandProgramInspectorView: View {
    let hex: String
    @State private var open: Bool = true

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
                        Text("WHAT IT DOES — EVERY BYTE EXPLAINED")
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
        }
    }

    private func row(_ step: ProgramStep) -> some View {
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
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MMTheme.panel, in: RoundedRectangle(cornerRadius: 4))
    }
}
