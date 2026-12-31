import SwiftUI

/// The DROIDS tab: hear nearby Galaxy's Edge droids, connect and play their sounds, and broadcast
/// location and droid beacons. Ported from ruthsarian's Droid Toolbox (Droid-Toolbox.ino, v0.83).
///
/// Hearing droids and controlling them run natively here through DroidController (its own BLE
/// central). Broadcasting a beacon goes out through the app's relay (ESP32 or Android), the same
/// path band packets take, because iOS cannot put manufacturer data on air itself. Location beacons
/// work through the relay as they are; a droid beacon also needs the relay to advertise under the
/// name "DROID", which the relay firmware does not do yet.
struct DroidsScreen: View {
    @EnvironmentObject var vm: AppViewModel
    @StateObject private var droid = DroidController()

    // Droid control
    @State private var group: Int = 0
    @State private var track: Int = 0

    // Beacon broadcaster
    @State private var locationId: UInt8 = 0x01
    @State private var personalityId: UInt8 = 0x01
    @State private var affiliationId: UInt8 = 0x01
    @State private var paired: Bool = false
    /// The beacon being broadcast right now (nil = none), re-sent to the relay on a timer.
    @State private var activeBeaconHex: String? = nil
    @State private var activeBeaconLabel: String = ""

    private let beaconTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                nearbySection
                if droid.isConnected {
                    connectedSection
                }
                broadcastSection
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MMTheme.navy)
        .onAppear {
            droid.activate()
            droid.startScan()
        }
        .onDisappear {
            droid.stopScan()
            stopBeacon()
        }
        .onReceive(beaconTimer) { _ in
            if let hex = activeBeaconHex {
                vm.tx.transmit(hex: hex, label: activeBeaconLabel)
            }
        }
    }

    // MARK: - Nearby droids

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("NEARBY DROIDS")
                    .font(MMTheme.techHeader())
                    .foregroundStyle(MMTheme.cyan)
                Spacer(minLength: 4)
                MMCompactButton(title: droid.scanning ? "STOP" : "SCAN") {
                    if droid.scanning { droid.stopScan() } else { droid.startScan() }
                }
            }
            Text(droid.statusText)
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
                .lineLimit(2)
            if droid.droids.isEmpty {
                Text("NO DROIDS HEARD YET — WALK NEAR ONE AND TAP SCAN")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
            } else {
                ForEach(droid.droids) { entry in
                    droidRow(entry)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MMTheme.cyan.opacity(0.06))
    }

    private func droidRow(_ entry: DroidController.HeardDroid) -> some View {
        let isConnected = entry.id == droid.connectedId
        let isConnecting = entry.id == droid.connectingId
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.personalityName)
                    .font(MMTheme.techHeader())
                    .foregroundStyle(isConnected ? MMTheme.cyan : MMTheme.textPrimary)
                Text("\(entry.affiliationName) · \(entry.rssi) dBm\(entry.paired ? " · paired" : "")")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isConnected {
                MMCompactButton(title: "DISCONNECT") { droid.disconnect() }
            } else if isConnecting {
                Text("LINKING…")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.amber)
            } else {
                MMCompactButton(title: "CONNECT") { droid.connect(entry) }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Connected droid controls

    private var connectedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("DROID CONTROL")
                .font(MMTheme.techHeader())
                .foregroundStyle(MMTheme.cyan)

            HStack(spacing: 10) {
                MMAttachedDropdown(options: groupDropdownOptions, minWidth: 160) {
                    pickerLabel("GROUP", "\(group)")
                }
                stepper("TRACK", value: track, dec: { track = max(0, track - 1) }, inc: { track += 1 })
            }

            HStack(spacing: 10) {
                MMPrimaryButton(title: "PLAY") { droid.playTrack(group: group, track: track) }
                MMCompactButton(title: "NEXT TRACK") { droid.playNextTrack() }
                MMCompactButton(title: "CHIRP") { droid.playActivation() }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("VOLUME \(Int(droid.volumePercent.rounded()))%")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.textDim)
                Slider(value: $droid.volumePercent, in: 0...100, step: 1) { editing in
                    if !editing { droid.sendVolume() }
                }
                .tint(MMTheme.cyan)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MMTheme.cyan.opacity(0.10))
    }

    private var groupDropdownOptions: [MMAttachedDropdownOption] {
        (0..<DroidController.groupCount).map { (g: Int) in
            MMAttachedDropdownOption(id: "g-\(g)", title: "Group \(g)", selected: group == g) {
                group = g
            }
        }
    }

    private var locationDropdownOptions: [MMAttachedDropdownOption] {
        DroidBeacons.locations.map { loc in
            MMAttachedDropdownOption(id: "loc-\(loc.id)", title: loc.name, selected: locationId == loc.id) {
                locationId = loc.id
            }
        }
    }

    private var personalityDropdownOptions: [MMAttachedDropdownOption] {
        DroidBeacons.personalities.map { p in
            MMAttachedDropdownOption(id: "chip-\(p.id)", title: p.name, selected: personalityId == p.id) {
                personalityId = p.id
                affiliationId = p.affiliation
            }
        }
    }

    private var affiliationDropdownOptions: [MMAttachedDropdownOption] {
        DroidBeacons.affiliations.map { a in
            MMAttachedDropdownOption(id: "side-\(a.id)", title: a.name, selected: affiliationId == a.id) {
                affiliationId = a.id
            }
        }
    }

    // MARK: - Beacon broadcaster

    private var broadcastSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("BROADCAST BEACON")
                .font(MMTheme.techHeader())
                .foregroundStyle(MMTheme.cyan)

            Text(broadcastStatus)
                .font(MMTheme.techLabel())
                .foregroundStyle(vm.remoteLinkReady ? MMTheme.textDim : MMTheme.amber)
                .lineLimit(3)

            // Location beacon
            Text("LOCATION BEACON")
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
            HStack(spacing: 10) {
                MMAttachedDropdown(options: locationDropdownOptions) {
                    pickerLabel("AREA", DroidBeacons.location(id: locationId)?.name ?? "—")
                }
                MMPrimaryButton(title: "BROADCAST") { startLocationBeacon() }
            }

            Rectangle().fill(MMTheme.panelLine).frame(height: 0.5)

            // Droid beacon
            Text("DROID BEACON")
                .font(MMTheme.techLabel())
                .foregroundStyle(MMTheme.textDim)
            HStack(spacing: 10) {
                MMAttachedDropdown(options: personalityDropdownOptions) {
                    pickerLabel("CHIP", DroidBeacons.personality(id: personalityId)?.name ?? "—")
                }
                MMAttachedDropdown(options: affiliationDropdownOptions, minWidth: 160) {
                    pickerLabel("SIDE", DroidBeacons.affiliation(id: affiliationId)?.name ?? "—")
                }
            }
            HStack(spacing: 10) {
                Toggle(isOn: $paired) {
                    Text("PAIRED WITH REMOTE")
                        .font(MMTheme.techLabel())
                        .foregroundStyle(MMTheme.textDim)
                }
                .toggleStyle(.switch)
                .tint(MMTheme.cyan)
                MMPrimaryButton(title: "BROADCAST") { startDroidBeacon() }
            }

            if let hex = activeBeaconHex {
                Rectangle().fill(MMTheme.panelLine).frame(height: 0.5)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ON AIR · \(activeBeaconLabel)")
                            .font(MMTheme.techLabel())
                            .foregroundStyle(MMTheme.cyan)
                        Text(hex)
                            .font(MMTheme.techLabel())
                            .foregroundStyle(MMTheme.textDim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    MMCompactButton(title: "STOP") { stopBeacon() }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MMTheme.cyan.opacity(0.06))
    }

    private var broadcastStatus: String {
        if !vm.remoteLinkReady {
            return "Link a relay on the LINK tab to broadcast. iPhone can't send beacons on its own."
        }
        return "Broadcasts through your relay while this screen is open. Location beacons work now; droid beacons need the relay to advertise as DROID."
    }

    // MARK: - Beacon actions

    private func startLocationBeacon() {
        let hex = DroidBeacons.locationHex(id: locationId)
        let name = DroidBeacons.location(id: locationId)?.name ?? "Location"
        setBeacon(hex: hex, label: "Location: \(name)")
    }

    private func startDroidBeacon() {
        let hex = DroidBeacons.droidHex(personalityId: personalityId, affiliation: affiliationId, paired: paired)
        let name = DroidBeacons.personality(id: personalityId)?.name ?? "Droid"
        setBeacon(hex: hex, label: "Droid: \(name)")
    }

    private func setBeacon(hex: String, label: String) {
        activeBeaconHex = hex
        activeBeaconLabel = label
        // Send once now; the timer keeps it on air while the screen is open.
        vm.tx.transmit(hex: hex, label: label)
    }

    private func stopBeacon() {
        activeBeaconHex = nil
        activeBeaconLabel = ""
    }

    // MARK: - Small controls

    private func pickerLabel(_ caption: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(caption)
                .font(MMTheme.techLabel(8))
                .foregroundStyle(MMTheme.textDim)
            HStack(spacing: 4) {
                Text(value)
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(MMTheme.cyan)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MMTheme.cyanDim, lineWidth: 0.5))
    }

    private func stepper(_ caption: String, value: Int, dec: @escaping () -> Void, inc: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(caption)
                .font(MMTheme.techLabel(8))
                .foregroundStyle(MMTheme.textDim)
            HStack(spacing: 8) {
                Button(action: dec) {
                    Image(systemName: "minus.circle").foregroundStyle(MMTheme.cyan)
                }
                .buttonStyle(.plain)
                Text("\(value)")
                    .font(MMTheme.techLabel())
                    .foregroundStyle(MMTheme.cyan)
                    .frame(minWidth: 20)
                Button(action: inc) {
                    Image(systemName: "plus.circle").foregroundStyle(MMTheme.cyan)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(MMTheme.cyanDim, lineWidth: 0.5))
    }
}
