import SwiftUI

// BAND FIRMWARE: the Lab's packet run through the MagicBand+'s own firmware (the bundled 61.gbl on
// the CortexM interpreter, BandFirmwareRunner): whether the band reads it and why, which records
// its parser visits, its signal-strength gate, the exact LEDs it then plays and any vibration.

/// Loads the bundled firmware once and runs packets on a serial queue (the runner is not reentrant).
final class BandFirmwareService: ObservableObject {
    static let shared = BandFirmwareService()

    enum State { case idle, loading, ready, failed(String) }
    @Published private(set) var state: State = .idle

    private let queue = DispatchQueue(label: "band.firmware", qos: .userInitiated)
    private var runner: BandFirmwareRunner?

    private func loadIfNeeded() throws -> BandFirmwareRunner {
        if let r = runner { return r }
        guard let image = BandFirmwareImage.bundled() else { throw BandFirmwareRunner.RunnerError.badImage("61.gbl not in the app") }
        let r = try BandFirmwareRunner(image: image)
        runner = r
        return r
    }

    /// The band's verdict for a whole packet (hex, any separators) at `rssi` dBm.
    func verdict(hex: String, rssi: Int, untilMs: Int = 60000) async -> Result<BandVerdict, Error> {
        await MainActor.run { if case .idle = self.state { self.state = .loading } }
        let bytes: [UInt8] = HexUtils.hexToBytes(HexUtils.canonicalHex(hex))
        let result: Result<BandVerdict, Error> = await withCheckedContinuation { cont in
            queue.async {
                do {
                    let r = try self.loadIfNeeded()
                    cont.resume(returning: .success(try r.run(packet: bytes, rssi: rssi, untilMs: untilMs)))
                } catch {
                    cont.resume(returning: .failure(error))
                }
            }
        }
        await MainActor.run {
            switch result {
            case .success: self.state = .ready
            case .failure(let e): self.state = .failed(String(describing: e))
            }
        }
        return result
    }
}

struct BandFirmwareCheckView: View {
    let hex: String
    @ObservedObject private var service = BandFirmwareService.shared
    @AppStorage("bandFirmwareRssi") private var rssi: Int = -50
    @State private var verdict: BandVerdict? = nil
    @State private var error: String? = nil
    @State private var start: Date = Date()

    private static let rssiChoices: [(label: String, dbm: Int)] = [("NEAR −20", -20), ("ROOM −50", -50), ("FAR −90", -90)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MMSectionTitle("BAND FIRMWARE")
            Text("This packet run through the MagicBand+'s own firmware: what a band listening in park mode does with it.")
                .font(MMTheme.techLabel(9))
                .foregroundStyle(MMTheme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Signal", selection: $rssi) {
                ForEach(Self.rssiChoices, id: \.dbm) { Text($0.label).tag($0.dbm) }
            }
            .pickerStyle(.segmented)
            HStack(alignment: .top, spacing: 10) {
                face
                    .frame(width: 84, height: 84)
                details
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .background(MMTheme.panel)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MMTheme.panelLine, lineWidth: 1))
        .task(id: "\(hex)|\(rssi)") { await refresh() }
    }

    private func refresh() async {
        guard !hex.isEmpty else { verdict = nil; return }
        switch await service.verdict(hex: hex, rssi: rssi) {
        case .success(let v): verdict = v; error = nil; start = Date()
        case .failure(let e): verdict = nil; error = String(describing: e)
        }
    }

    // MARK: - Verdict text

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let v = verdict {
                Text(title(v))
                    .font(MMTheme.techLabel(13))
                    .foregroundStyle(v.verdict == .accepted ? MMTheme.cyan : Color(red: 1, green: 0.55, blue: 0.4))
                Text(v.reason.uppercased())
                    .font(MMTheme.techLabel(9))
                    .foregroundStyle(MMTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                line("RECORDS", v.records.isEmpty ? "NONE" : v.records.map { String(format: "%02X·%d", $0.type, $0.length) }.joined(separator: "  "))
                if let t = v.rssiThreshold { line("MIN SIGNAL", "\(t) dBm (this packet \(rssi) dBm)") }
                line("LEDS", v.leds.isEmpty ? "DARK" : "\(v.leds.count) CHANGES · \(String(format: "%.1f", Double(v.leds.last?.ms ?? 0) / 1000)) S")
                line("VIBRATION", v.vibration.isEmpty ? "NONE" : v.vibration.map { "\($0.ms) ms \($0.detail)" }.joined(separator: ", "))
            } else if let e = error {
                Text("FIRMWARE UNAVAILABLE").font(MMTheme.techLabel(12)).foregroundStyle(Color(red: 1, green: 0.55, blue: 0.4))
                Text(e).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textDim)
            } else {
                Text(hex.isEmpty ? "NO PACKET" : "RUNNING THE BAND…").font(MMTheme.techLabel(12)).foregroundStyle(MMTheme.textDim)
            }
        }
    }

    private func title(_ v: BandVerdict) -> String {
        switch v.verdict {
        case .accepted: return "READ · ACCEPTED"
        case .ignored: return "IGNORED"
        case .noEffect: return "READ · NO LIGHTS"
        }
    }

    private func line(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(k).font(MMTheme.techLabel(8)).foregroundStyle(MMTheme.textDim)
            Text(v).font(MMTheme.techLabel(9)).foregroundStyle(MMTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Face: the firmware's LED timeline, looped with an 800 ms dark gap

    private var face: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { (ctx: TimelineViewDefaultContext) in
            let leds: [BandRGB] = ledsNow(ctx.date)
            Canvas { g, size in
                let s: CGFloat = min(size.width, size.height)
                let body = Path(roundedRect: CGRect(x: 0, y: 0, width: s, height: s), cornerRadius: s * 0.18)
                g.fill(body, with: .color(Color(red: 0.03, green: 0.05, blue: 0.09)))
                g.stroke(body, with: .color(MMTheme.panelLine), lineWidth: 1)
                let pos: [CGFloat] = [s * 0.22, s * 0.5, s * 0.78]
                let r: CGFloat = s * 0.09
                for (i, spot) in BandLayout.spot.enumerated() {
                    let c: BandRGB = i < leds.count ? leds[i] : BandRGB.off
                    let p = CGPoint(x: pos[spot.col], y: pos[spot.row])
                    let color: Color = c.isOff ? Color(red: 0.08, green: 0.14, blue: 0.23) : Color(bandRGB: c)
                    if !c.isOff {
                        g.fill(Path(ellipseIn: CGRect(x: p.x - r * 2.2, y: p.y - r * 2.2, width: r * 4.4, height: r * 4.4)), with: .color(color.opacity(0.3)))
                    }
                    g.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(color))
                }
            }
        }
    }

    private func ledsNow(_ date: Date) -> [BandRGB] {
        guard let v = verdict, let last = v.leds.last else { return Array(repeating: BandRGB.off, count: 5) }
        let loop: Int = max(1, last.ms + 800)
        let t: Int = Int(max(0, date.timeIntervalSince(start)) * 1000) % loop
        var cur: [BandRGB] = Array(repeating: BandRGB.off, count: 5)
        for e in v.leds {
            if e.ms > t { break }
            cur = e.leds
        }
        return cur
    }
}
