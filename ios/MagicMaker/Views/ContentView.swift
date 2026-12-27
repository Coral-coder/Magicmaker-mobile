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
    /// The last four tabs visited, most recent first (the current tab is the front). Both themes'
    /// taskbars read it; it updates whenever the tab changes, by any route.
    @State private var recentTabs: [MainTab] = [.scan]
    /// The second screen shown beside the active one on the inner display (the "Also showing" pane).
    /// Opens on LOGS so the inner display shows two different screens at once (SCAN + LOGS); any of
    /// the ten can be picked from the pane's menu.
    @State private var tab2: MainTab = .logs
    /// Compact on every iPhone (portrait only), regular on the iPhone Duo's inner display and on
    /// iPad. Only the Duo's inner display gets the two-pane layout: that is regular width AND a phone
    /// idiom (`isDuoInner`), which no other iPhone or iPad can be. Every other device, iPad included,
    /// keeps the single-screen layout exactly as it was before the Duo work. Apple's HIG, "Designing
    /// for iPhone Duo": a compact layout for the outer display and a regular one for the inner display
    /// cover every pose, propped included; there is no iOS 17 API that names the Duo, so the
    /// regular-width + phone-idiom pair is the narrowest gate that compiles on the iOS 17 target.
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

    /// Only the content changes with the theme; the relay poll and the hooks above stay.
    @ViewBuilder
    private var themedContent: some View {
        if vfdSettings.theme == .vfd {
            VFDRootView(tab: $tab, recent: recentTabs)
                .preferredColorScheme(.dark)
        } else {
            standardContent
        }
    }

    /// The Duo's inner display gets the two-pane layout; every other device keeps the single-screen
    /// layout. Each branch carries its own full modifier stack, so `compactContent` stays byte-for-byte
    /// the pre-Duo layout (same modifier order and all) and no non-Duo device changes.
    @ViewBuilder
    private var standardContent: some View {
        if isDuoInner {
            wideContent
        } else {
            compactContent
        }
    }

    /// iPhone (portrait), the Duo's outer display and iPad: one screen with the 5-across tab grid along
    /// the bottom. Byte-for-byte the pre-Duo layout; nothing here changed for the Duo work.
    private var compactContent: some View {
        VStack(spacing: 0) {
            TelemetryBar()
            MMSkinHeader(skin: vfdSettings.skin, title: tab.title)
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(MMTheme.navy)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MMTaskBar(selection: $tab, recent: recentTabs)
        }
        // A story skin changes every colour: rebuild the screens so all of them re-read it.
        .id(vfdSettings.skin)
        .environment(\.colorScheme, MMSkin.palette.light ? ColorScheme.light : ColorScheme.dark)
    }

    /// True only on the iPhone Duo's inner display: regular width (never true on a portrait-only
    /// iPhone, including the Duo's narrow outer display) and a phone idiom (never true on iPad). This
    /// is the one place the two-pane layout turns on; everything else keeps `compactContent`.
    private var isDuoInner: Bool {
        hSize == .regular && UIDevice.current.userInterfaceIdiom == .phone
    }

    /// The Duo's inner display only: two screens at once. The active screen fills the leading side and
    /// the bottom tab grid drives it, exactly as on a phone; a second screen fills the trailing side
    /// and the "Also showing" menu picks it. The stats ticker is hidden here (the two screens already
    /// show live state, and she asked for more content on the inner display, not a ticker). The panes
    /// meet at the centre, where the Duo's folding region sits when partly open.
    private var wideContent: some View {
        HStack(spacing: 0) {
            // Primary pane: the active screen, driven by the bottom tab grid.
            VStack(spacing: 0) {
                MMSkinHeader(skin: vfdSettings.skin, title: tab.title)
                tabContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(MMTheme.panelLine)
                .frame(width: 0.5)
            // Secondary pane: a second screen, picked from the "Also showing" menu.
            VStack(spacing: 0) {
                secondaryHeader
                secondaryContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: 360)
            .frame(maxHeight: .infinity)
            .background(MMTheme.navy)
        }
        .frame(maxHeight: .infinity)
        .background(MMTheme.navy)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MMTaskBar(selection: $tab, recent: recentTabs)
        }
        // A story skin changes every colour: rebuild the screens so all of them re-read it.
        .id(vfdSettings.skin)
        .environment(\.colorScheme, MMSkin.palette.light ? ColorScheme.light : ColorScheme.dark)
    }

    /// The secondary pane's own header: a label and a menu that picks which screen it shows. Shown on
    /// the inner display only, and always visible there (unlike `MMSkinHeader`, which the classic skin
    /// hides) because it carries the pane's one control.
    private var secondaryHeader: some View {
        HStack(spacing: 8) {
            Text("ALSO SHOWING")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(MMTheme.textDim)
            Spacer(minLength: 0)
            Menu {
                ForEach(MainTab.allCases) { (item: MainTab) in
                    Button(item.title) { tab2 = item }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(tab2.title)
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundColor(MMTheme.cyan)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .frame(maxWidth: .infinity)
        .background(MMTheme.panel)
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

/// Windows-style taskbar for the standard theme: a START button that opens a menu of every tab,
/// and the current tab shown as the active window. Replaces the bottom tab grid for stage 1 of the
/// nav rework; MMGridTabBar stays defined for later stages.
private struct MMTaskBar: View {
    @Binding var selection: MainTab
    /// The last four tabs visited, most recent first; drawn as window buttons with the current tab
    /// active. Fewer than four show until four distinct tabs have been visited.
    var recent: [MainTab] = []
    /// Bumped each time the MENU menu opens, to play the Starlight flourish over the button.
    @State private var flourish: Int = 0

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
        HStack(spacing: 6) {
            Menu {
                ForEach(MainTab.allCases) { (item: MainTab) in
                    Button {
                        selection = item
                    } label: {
                        Label(item.title, systemImage: item.icon)
                    }
                }
            } label: {
                Text("MENU")
                    .font(.system(size: 12, weight: .heavy))
                    .lineLimit(1)
                    .foregroundColor(MMTheme.navy)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(MMTheme.cyan)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay { StarlightFlourish(trigger: flourish).allowsHitTesting(false) }
            }
            .simultaneousGesture(TapGesture().onEnded { flourish += 1 })
            ForEach(shown) { (item: MainTab) in
                let active: Bool = item == selection
                HStack(spacing: 5) {
                    Image(systemName: item.icon)
                        .font(.system(size: 11, weight: .semibold))
                    Text(item.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundColor(active ? MMTheme.navy : MMTheme.cyan)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .frame(maxWidth: .infinity)
                .background(active ? MMTheme.cyan : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(active ? Color.clear : MMTheme.panelLine, lineWidth: 1)
                )
                .contentShape(Rectangle())
                .onTapGesture { selection = item }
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
