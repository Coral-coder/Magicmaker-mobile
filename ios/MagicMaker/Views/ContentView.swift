import Combine
import SwiftUI

/// The ten tabs, in Android's order (`AppTab` in `MagicMakerScreens.kt`). LINK is the iPhone side
/// of Android's RELAY tab. The raw values are the ids `AppViewModel.requestedTab` uses
/// (`AppViewModel.labTabId` is "lab"). Shared with the VFD theme, whose tab bar uses the same keys.
/// IMAGINE (the light show and its history) has the slot the MAP tab had; the map is a section of
/// DIAG now.
enum MainTab: String, CaseIterable, Identifiable {
    case scan, tx, wand, auto, link, logs, imagine, diag, lab, settings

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
    /// Compact on every iPhone (portrait only), regular on the iPhone Duo's inner display and on
    /// iPad. The standard theme lays the tabs out along the bottom when compact and down a side rail
    /// when regular, so the wider inner display gives the screen its full width. Apple's HIG,
    /// "Designing for iPhone Duo": a compact layout for the outer display and a regular one for the
    /// inner display cover every pose, propped included.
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
    }

    /// Only the content changes with the theme; the relay poll and the hooks above stay.
    @ViewBuilder
    private var themedContent: some View {
        if vfdSettings.theme == .vfd {
            VFDRootView(tab: $tab)
                .preferredColorScheme(.dark)
        } else {
            standardContent
        }
    }

    @ViewBuilder
    private var standardContent: some View {
        Group {
            if hSize == .regular {
                wideContent
            } else {
                compactContent
            }
        }
        .background(MMTheme.navy)
        // A story skin changes every colour: rebuild the screens so all of them re-read it.
        .id(vfdSettings.skin)
        .environment(\.colorScheme, MMSkin.palette.light ? ColorScheme.light : ColorScheme.dark)
    }

    /// iPhone (portrait) and the Duo's outer display: one screen with the 5-across tab grid along the
    /// bottom. Unchanged from before the Duo work.
    private var compactContent: some View {
        VStack(spacing: 0) {
            TelemetryBar()
            MMSkinHeader(skin: vfdSettings.skin, title: tab.title)
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MMGridTabBar(
                selection: $tab,
                tabs: MainTab.allCases,
                columns: 5,
                title: { (item: MainTab) -> String in item.title },
                icon: { (item: MainTab) -> String in item.icon }
            )
        }
    }

    /// The Duo's inner display (and iPad): the same telemetry bar and header across the top, then the
    /// tabs as a single-column rail down the leading edge with the active screen taking the rest of
    /// the width. The rail sits on the leading side so it stays clear of the centre folding region.
    private var wideContent: some View {
        VStack(spacing: 0) {
            TelemetryBar()
            MMSkinHeader(skin: vfdSettings.skin, title: tab.title)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    MMGridTabBar(
                        selection: $tab,
                        tabs: MainTab.allCases,
                        columns: 1,
                        title: { (item: MainTab) -> String in item.title },
                        icon: { (item: MainTab) -> String in item.icon }
                    )
                    Spacer(minLength: 0)  // fill the rest of the rail height with the panel colour
                }
                .frame(width: 96, alignment: .top)
                .frame(maxHeight: .infinity)
                .background(MMTheme.panel)
                Rectangle()
                    .fill(MMTheme.panelLine)
                    .frame(width: 0.5)
                tabContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .scan: ScanScreen()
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
