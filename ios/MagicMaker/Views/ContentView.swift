import Combine
import SwiftUI

/// The ten tabs, in Android's order (`AppTab` in `MagicMakerScreens.kt`). LINK is the iPhone side
/// of Android's RELAY tab. The raw values are the ids `AppViewModel.requestedTab` uses
/// (`AppViewModel.labTabId` is "lab"). Shared with the VFD theme, whose tab bar uses the same keys.
/// IMAGINE (the light show and its history) has the slot the MAP tab had; the map is a section of
/// DIAG now.
enum MainTab: String, CaseIterable, Identifiable {
    case scan, droids, tx, wand, auto, link, logs, imagine, diag, lab, settings

    var id: String { rawValue }

    /// The tab of a stored or requested id. "map" (the tab the map had before it moved into DIAG)
    /// gives DIAG; an unknown id gives nil.
    static func from(_ raw: String) -> MainTab? {
        if let tab = MainTab(rawValue: raw) { return tab }
        if raw == "map" { return MainTab.diag }
        return nil
    }

    var title: String {
        switch self {
        case .scan: return "SCAN"
        case .droids: return "DROIDS"
        case .tx: return "TX"
        case .wand: return "WAND"
        case .auto: return "AUTO"
        case .link: return "LINK"
        case .logs: return "LOGS"
        case .imagine: return "IMAGINE"
        case .diag: return "DIAG"
        case .lab: return "LAB"
        case .settings: return "SETTINGS"
        }
    }

    var icon: String {
        switch self {
        case .scan: return "dot.radiowaves.left.and.right"
        case .droids: return "cpu"
        case .tx: return "paperplane.fill"
        case .wand: return "sparkles"
        case .auto: return "bolt.circle"
        case .link: return "link"
        case .logs: return "clock.arrow.circlepath"
        case .imagine: return "wand.and.stars"
        case .diag: return "waveform.path.ecg"
        case .lab: return "flask"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var vm: AppViewModel
    /// The theme: the standard screens below, or the VFD display.
    @ObservedObject private var vfdSettings: VFDSettings = VFDSettings.shared
    /// Opens like Android, on SCAN. Both themes show and change this tab.
    @State private var tab: MainTab = .scan
    /// The last four open windows, most recent first (the current tab is the front). Both themes'
    /// taskbars read it; users can switch between open windows or close them with ×.
    @State private var recentTabs: [MainTab] = [.scan]
    /// The second screen shown beside the active one on an unfolded Duo in landscape.
    @State private var tab2: MainTab = .logs
    /// Whether the second split pane is currently open in landscape Duo mode.
    @State private var secondaryOpen: Bool = true
    /// Windows-style Start menu open state (anchored directly above the bottom-left START button).
    @State private var startMenuOpen: Bool = false
    /// Attached popover state for the secondary pane screen selector.
    @State private var showPane2Picker: Bool = false
    /// Bumped each time the START button opens the Start menu, to play the Starlight flourish.
    @State private var startFlourish: Int = 0
    /// Compact on every iPhone (portrait only), regular on the iPhone Duo's inner display and on
    /// iPad. Only the Duo's inner display in LANDSCAPE gets the two-pane layout (portrait focuses
    /// on a single screen, and the user can disable Multi-View in Settings).
    @Environment(\.horizontalSizeClass) private var hSize

    /// The relay link and status poll. Kept here, not built in `body`, so a redraw does not
    /// start the 2 s wait again.
    private let relayPoll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            themedContent
        }
        .onAppear {
            startRelayLink()
            followRequestedTab(vm.requestedTab)
        }
        .onReceive(relayPoll) { _ in
            pollRelay()
        }
        .onChange(of: vm.relayCommandReady) { _, ready in
            if ready { vm.refreshAndroidCatalog() }
        }
        .onChange(of: vm.remoteLinkReady) { _, ready in
            if ready { vm.refreshAndroidCatalog() }
        }
        .onChange(of: vm.androidRemote?.storeRevision) { _, _ in
            vm.refreshAndroidCatalog()
        }
        .onChange(of: vm.requestedTab) { _, requested in
            followRequestedTab(requested)
        }
        .onChange(of: tab) { _, newTab in
            recentTabs = Array(([newTab] + recentTabs.filter { $0 != newTab }).prefix(4))
        }
    }

    /// Close an open window tab from the taskbar (or reset to SCAN if it was the only open window).
    private func closeTab(_ target: MainTab) {
        let remaining: [MainTab] = recentTabs.filter { $0 != target }
        if remaining.isEmpty {
            recentTabs = [.scan]
            tab = .scan
        } else {
            recentTabs = remaining
            if tab == target {
                tab = remaining[0]
            }
        }
    }

    /// Only the content changes with the theme; the relay poll and the hooks above stay.
    @ViewBuilder
    private var themedContent: some View {
        if vfdSettings.theme == .vfd {
            VFDRootView(tab: $tab, recent: recentTabs, onCloseTab: closeTab)
                .preferredColorScheme(.dark)
        } else {
            standardContent
        }
    }

    /// Unfolded Duo gets split screen in LANDSCAPE only (when Multi-View is enabled in Settings);
    /// portrait always focuses on one screen.
    private var standardContent: some View {
        GeometryReader { geo in
            let isLandscape: Bool = geo.size.width > geo.size.height
            let canSplit: Bool = vfdSettings.multiViewEnabled && isDuoInner && isLandscape
            let showSplit: Bool = canSplit && secondaryOpen
            let side: EdgeInsets = geo.safeAreaInsets
            ZStack(alignment: .bottomLeading) {
                VStack(spacing: 0) {
                    if showSplit {
                        widePanes(side)
                    } else {
                        singlePane(side)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MMTheme.navy)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    MMTaskBar(
                        selection: $tab,
                        recent: recentTabs,
                        startOpen: startMenuOpen,
                        flourish: startFlourish,
                        canSplit: canSplit,
                        splitOpen: secondaryOpen,
                        onToggleStart: {
                            startMenuOpen.toggle()
                            if startMenuOpen { startFlourish += 1 }
                        },
                        onCloseTab: closeTab,
                        onToggleSplit: { secondaryOpen.toggle() }
                    )
                }

                if startMenuOpen {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .onTapGesture { startMenuOpen = false }
                    windowsStartMenu(canSplit: canSplit)
                        .padding(.leading, 8)
                        .padding(.bottom, 38)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .mmFullWidth()
            .animation(.easeOut(duration: 0.14), value: startMenuOpen)
            // A story skin changes every colour: rebuild the screens so all of them re-read it.
            .id(vfdSettings.skin)
            .environment(\.colorScheme, MMSkin.palette.light ? ColorScheme.light : ColorScheme.dark)
        }
    }

    /// Single-screen focus (portrait phones, Duo portrait / outer display, iPad, or Multi-View off).
    private func singlePane(_ side: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                TelemetryBar()
                MMSkinHeader(skin: vfdSettings.skin, title: tab.title)
            }
            .mmClearOfCamera(leading: side.leading, trailing: side.trailing)
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// True only on the iPhone Duo's inner display (regular width + phone idiom). Split screen
    /// further requires landscape orientation (`width > height`) and `multiViewEnabled`.
    private var isDuoInner: Bool {
        hSize == .regular && UIDevice.current.userInterfaceIdiom == .phone
    }

    /// Landscape unfolded Duo split view: primary active screen + closeable/swappable secondary screen.
    private func widePanes(_ side: EdgeInsets) -> some View {
        HStack(spacing: 0) {
            // Primary pane: the active screen, driven by the taskbar.
            VStack(spacing: 0) {
                MMSkinHeader(skin: vfdSettings.skin, title: tab.title)
                    .mmClearOfCamera(leading: side.leading, trailing: 0)
                tabContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(MMTheme.panelLine)
                .frame(width: 0.5)
            // Secondary pane: a second screen with attached dropdown selector, swap, and close.
            VStack(spacing: 0) {
                secondaryHeader
                    .mmClearOfCamera(leading: 0, trailing: side.trailing)
                secondaryContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: 360)
            .frame(maxHeight: .infinity)
            .background(MMTheme.navy)
        }
        .frame(maxHeight: .infinity)
    }

    /// Windows-style Start Menu anchored directly above the bottom-left START button.
    private func windowsStartMenu(canSplit: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 11, weight: .bold))
                Text("START")
                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                Spacer(minLength: 0)
                if isDuoInner {
                    Button {
                        vfdSettings.multiViewEnabled.toggle()
                    } label: {
                        Text(vfdSettings.multiViewEnabled ? "MULTI: ON" : "MULTI: OFF")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(MMTheme.navy)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundColor(MMTheme.navy)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(MMTheme.cyan)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(MainTab.allCases) { (item: MainTab) in
                        let isActive: Bool = item == tab
                        HStack(spacing: 6) {
                            Button {
                                tab = item
                                startMenuOpen = false
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 12, weight: .semibold))
                                        .frame(width: 18)
                                    Text(item.title)
                                        .font(.system(size: 12, weight: isActive ? .heavy : .semibold, design: .monospaced))
                                    Spacer(minLength: 0)
                                    if isActive {
                                        Text("ACTIVE")
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundColor(MMTheme.navy)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(MMTheme.cyan)
                                            .clipShape(RoundedRectangle(cornerRadius: 3))
                                    }
                                }
                                .foregroundColor(isActive ? MMTheme.cyan : MMTheme.textPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 7)
                                .background(isActive ? MMTheme.cyan.opacity(0.14) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if canSplit {
                                Button {
                                    tab2 = item
                                    secondaryOpen = true
                                    startMenuOpen = false
                                } label: {
                                    Image(systemName: "rectangle.righthalf.inset.filled")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(tab2 == item && secondaryOpen ? MMTheme.amber : MMTheme.textDim)
                                        .padding(6)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Open \(item.title) in split pane")
                            }
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 360)
        }
        .frame(width: 230)
        .background(MMTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(MMTheme.cyan, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.55), radius: 12, x: 0, y: -4)
    }

    /// The secondary pane's header: an attached dropdown picker for `tab2`, a Swap button, and a Close button.
    private var secondaryHeader: some View {
        HStack(spacing: 8) {
            Text("SPLIT")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(MMTheme.textDim)
            Button {
                showPane2Picker.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: tab2.icon)
                        .font(.system(size: 11, weight: .semibold))
                    Text(tab2.title)
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundColor(MMTheme.cyan)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(MMTheme.navy)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(MMTheme.panelLine, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showPane2Picker, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(MainTab.allCases) { (item: MainTab) in
                        Button {
                            tab2 = item
                            showPane2Picker = false
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 12))
                                    .frame(width: 18)
                                Text(item.title)
                                    .font(.system(size: 12, weight: item == tab2 ? .bold : .regular, design: .monospaced))
                                Spacer(minLength: 0)
                                if item == tab2 {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                }
                            }
                            .foregroundColor(item == tab2 ? MMTheme.cyan : MMTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
                .frame(width: 190)
                .background(MMTheme.panel)
                .presentationCompactAdaptation(.popover)
            }
            Spacer(minLength: 0)
            Button {
                let prevPrimary: MainTab = tab
                tab = tab2
                tab2 = prevPrimary
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(MMTheme.cyan)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Swap split panes")
            Button {
                secondaryOpen = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(MMTheme.textDim)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close split pane")
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .background(MMTheme.panel)
        .overlay(alignment: .bottom) {
            Rectangle().fill(MMTheme.panelLine).frame(height: 0.5)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .scan: ScanScreen()
        case .droids: DroidsScreen()
        case .tx: TxScreen()
        case .wand: WandScreen()
        case .auto: AutoScreen()
        case .link: LinkScreen()
        case .logs: LogsScreen()
        case .imagine: ImagineScreen()
        case .diag: DiagScreen()
        case .lab: LabScreen()
        case .settings: SettingsScreen()
        }
    }

    /// The second screen shown in the inner display's trailing pane. Same screens as `tabContent`,
    /// driven by `tab2`. Rendering two screens at once is safe: the screens share the same view models,
    /// and none does non-idempotent work on appear.
    @ViewBuilder
    private var secondaryContent: some View {
        switch tab2 {
        case .scan: ScanScreen()
        case .droids: DroidsScreen()
        case .tx: TxScreen()
        case .wand: WandScreen()
        case .auto: AutoScreen()
        case .link: LinkScreen()
        case .logs: LogsScreen()
        case .imagine: ImagineScreen()
        case .diag: DiagScreen()
        case .lab: LabScreen()
        case .settings: SettingsScreen()
        }
    }

    private func startRelayLink() {
        if !vm.relayCommandReady {
            vm.reconnectRelay()
        }
        vm.refreshRelayStatus()
        vm.refreshAndroidCatalog()
    }

    /// Every 2 s: keep the relay link up and read its status. On the WiFi relay the link state
    /// itself (`remoteLinkReady`) comes from this status read. "Keep running in background"
    /// follows the work this iPhone runs (its own loops, the show, replays) from here too.
    private func pollRelay() {
        if !vm.relayCommandReady {
            vm.ensureRelayLink()
        }
        if !vm.isCatalogSyncInFlight {
            vm.refreshAndroidRemote()
        }
        vm.refreshRelayStatus()
        if vm.relayCommandReady, !vm.isCatalogSyncInFlight, catalogMissing {
            vm.refreshAndroidCatalog()
        }
        vm.updateBackgroundKeepAlive()
    }

    private var catalogMissing: Bool {
        guard let catalog = vm.androidCatalog else { return true }
        return catalog.transmitPresets.isEmpty
    }

    /// Another screen asked for a tab (Load in Lab asks for the Lab): show it, then clear the ask.
    private func followRequestedTab(_ requested: String?) {
        guard let requested else { return }
        if let wanted = MainTab.from(requested) {
            tab = wanted
        }
        vm.requestedTab = nil
    }
}

/// Windows-style taskbar for the standard theme: a START button that toggles the attached Start
/// menu rising from the bottom-left, open window chips with close (×) buttons, and a split toggle
/// in landscape Duo mode.
private struct MMTaskBar: View {
    @Binding var selection: MainTab
    var recent: [MainTab] = []
    var startOpen: Bool = false
    var flourish: Int = 0
    var canSplit: Bool = false
    var splitOpen: Bool = false
    var onToggleStart: () -> Void
    var onCloseTab: (MainTab) -> Void
    var onToggleSplit: () -> Void

    private var shown: [MainTab] {
        let base: [MainTab] = recent.isEmpty ? [selection] : recent
        var out: [MainTab] = []
        for t in base {
            if !out.contains(t) { out.append(t) }
            if out.count == 4 { break }
        }
        return out.isEmpty ? [selection] : out
    }

    var body: some View {
        HStack(spacing: 5) {
            Button {
                onToggleStart()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text("START")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .lineLimit(1)
                }
                .foregroundColor(startOpen ? MMTheme.cyan : MMTheme.navy)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(startOpen ? MMTheme.navy : MMTheme.cyan)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(MMTheme.cyan, lineWidth: startOpen ? 1.5 : 0)
                )
                .overlay { StarlightFlourish(trigger: flourish).allowsHitTesting(false) }
            }
            .buttonStyle(.plain)

            ForEach(shown) { (item: MainTab) in
                let active: Bool = item == selection
                HStack(spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { selection = item }

                    if shown.count > 1 {
                        Button {
                            onCloseTab(item)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(active ? MMTheme.navy.opacity(0.8) : MMTheme.textDim)
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close \(item.title)")
                    }
                }
                .foregroundColor(active ? MMTheme.navy : MMTheme.cyan)
                .padding(.leading, 6)
                .padding(.trailing, shown.count > 1 ? 2 : 6)
                .frame(height: 28)
                .frame(maxWidth: .infinity)
                .background(active ? MMTheme.cyan : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(active ? Color.clear : MMTheme.panelLine, lineWidth: 1)
                )
            }

            if canSplit {
                Button {
                    onToggleSplit()
                } label: {
                    Image(systemName: splitOpen ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(splitOpen ? MMTheme.navy : MMTheme.cyan)
                        .frame(width: 28, height: 28)
                        .background(splitOpen ? MMTheme.cyan : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(splitOpen ? Color.clear : MMTheme.panelLine, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(splitOpen ? "Hide split view" : "Show split view")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity)
        .background(MMTheme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(MMTheme.panelLine).frame(height: 0.5)
        }
    }
}

/// A short Starlight sparkle and glow flourish, played once each time `trigger` changes. Reuses the
/// app's own Starlight glow colour. Quick and subtle (about 0.7s), never a constant animation.
struct StarlightFlourish: View {
    var trigger: Int
    var tint: Color = starlightGlowColor(4)
    @State private var phase: Double = 0

    private static let points: [CGPoint] = [
        CGPoint(x: 0.20, y: 0.32), CGPoint(x: 0.44, y: 0.14), CGPoint(x: 0.68, y: 0.40),
        CGPoint(x: 0.32, y: 0.64), CGPoint(x: 0.80, y: 0.66), CGPoint(x: 0.56, y: 0.82),
    ]

    var body: some View {
        GeometryReader { geo in
            let twinkle: Double = sin(min(max(phase, 0), 1) * Double.pi)
            ZStack {
                RadialGradient(
                    gradient: Gradient(colors: [tint.opacity(0.5 * (1 - phase)), Color.clear]),
                    center: .center,
                    startRadius: 0,
                    endRadius: max(1, geo.size.width) * (0.35 + 0.5 * phase)
                )
                ForEach(0..<StarlightFlourish.points.count, id: \.self) { i in
                    let p: CGPoint = StarlightFlourish.points[i]
                    Circle()
                        .fill(Color.white)
                        .frame(width: 3, height: 3)
                        .scaleEffect(0.2 + twinkle * 1.6)
                        .opacity(twinkle)
                        .shadow(color: tint, radius: 2)
                        .position(x: p.x * geo.size.width, y: p.y * geo.size.height)
                }
            }
            .allowsHitTesting(false)
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { _, _ in
            phase = 0
            withAnimation(.easeOut(duration: 0.7)) { phase = 1 }
        }
    }
}
