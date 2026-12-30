package com.magicmaker.android.ui

import android.Manifest
import android.content.Context
import android.content.SharedPreferences
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.basicMarquee
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.MagicClassifier
import org.json.JSONObject
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.core.*
import com.magicmaker.android.service.AllFilesAccess
import com.magicmaker.android.service.BatteryOptimization
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.service.ServiceState
import com.magicmaker.android.relay.RelayPairingPayload
import com.magicmaker.android.relay.RelayProtocol
import com.magicmaker.android.ui.vfd.VFDHost
import com.magicmaker.android.ui.vfd.VFDRoot
import com.magicmaker.android.ui.vfd.VFDSettings
import com.magicmaker.android.ui.vfd.VFDTheme
import kotlinx.coroutines.launch

/**
 * The ten tabs, in the iPhone's order (MainTab in ContentView.swift; RELAY is this phone's side of
 * the iPhone's LINK). IMAGINE (the light show and its history) has the slot the MAP tab had; the
 * map is a section of DIAG now, and so is the MagicBand+ emulator that had a tab of its own.
 */
private enum class AppTab(val label: String) {
    Scan("SCAN"),
    Transmit("TX"),
    Wand("WAND"),
    Auto("AUTO"),
    Relay("RELAY"),
    Logs("LOGS"),
    Imagine("IMAGINE"),
    Diagnostics("DIAG"),
    Lab("LAB"),
    Settings("SETTINGS"),
}

/** The VFD theme's key for a tab (VFDRoot, VFDContext.selectTab / openStandard). */
private fun vfdKey(t: AppTab): String = when (t) {
    AppTab.Scan -> "scan"
    AppTab.Transmit -> "tx"
    AppTab.Wand -> "wand"
    AppTab.Auto -> "auto"
    AppTab.Relay -> "relay"
    AppTab.Logs -> "logs"
    AppTab.Imagine -> "imagine"
    AppTab.Diagnostics -> "diag"
    AppTab.Lab -> "lab"
    AppTab.Settings -> "settings"
}

/** The tab of a key. "map" (a section of DIAG now) gives DIAG. */
private fun appTabForVfdKey(key: String): AppTab? = when (key) {
    "map" -> AppTab.Diagnostics
    else -> AppTab.entries.firstOrNull { vfdKey(it) == key }
}

private fun tabIcon(t: AppTab): ImageVector = when (t) {
    AppTab.Scan -> Icons.Default.BluetoothSearching
    AppTab.Transmit -> Icons.Default.Send
    AppTab.Wand -> Icons.Default.AutoAwesome
    AppTab.Auto -> Icons.Default.AutoMode
    AppTab.Relay -> Icons.Default.Wifi
    AppTab.Logs -> Icons.Default.History
    AppTab.Imagine -> Icons.Default.AutoFixHigh
    AppTab.Diagnostics -> Icons.Default.Insights
    AppTab.Lab -> Icons.Default.Science
    AppTab.Settings -> Icons.Default.Settings
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MagicMakerAppRoot() {
    val context = LocalContext.current
    val app = context.applicationContext as MagicMakerApp
    var state by remember { mutableStateOf(ServiceState.state.value) }
    var tab by remember { mutableStateOf(AppTab.Scan) }
    // The last four tabs visited, most recent first (the current tab is the front). Both themes'
    // taskbars read it; it updates whenever the tab changes, by any route.
    var recentTabs by remember { mutableStateOf(listOf(AppTab.Scan)) }
    LaunchedEffect(tab) {
        recentTabs = (listOf(tab) + recentTabs.filter { it != tab }).take(4)
    }

    DisposableEffect(Unit) {
        val l: (ServiceState.UiState) -> Unit = { state = it }
        ServiceState.addListener(l)
        onDispose { ServiceState.removeListener(l) }
    }

    val corePerms = remember {
        buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                add(Manifest.permission.BLUETOOTH_SCAN)
                add(Manifest.permission.BLUETOOTH_ADVERTISE)
                add(Manifest.permission.BLUETOOTH_CONNECT)
            }
            add(Manifest.permission.ACCESS_FINE_LOCATION)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
    }
    val wifiPerms = remember {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            listOf(Manifest.permission.NEARBY_WIFI_DEVICES)
        } else {
            emptyList()
        }
    }
    val allPerms = remember { corePerms + wifiPerms }
    var coreGranted by remember {
        mutableStateOf(corePerms.all { ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED })
    }
    var wifiGranted by remember {
        mutableStateOf(
            wifiPerms.isEmpty() || wifiPerms.all {
                ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
            },
        )
    }
    val permLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { r ->
        coreGranted = corePerms.all { r[it] == true || ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED }
        wifiGranted = wifiPerms.isEmpty() || wifiPerms.all {
            ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
        }
        if (coreGranted) MagicMakerForegroundService.start(context)
    }
    val wifiPermLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { _ ->
        wifiGranted = wifiPerms.isEmpty() || wifiPerms.all {
            ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
        }
        if (wifiGranted && state.relayMode == RelayControlMode.WIFI_HOTSPOT) {
            MagicMakerForegroundService.send(context, MagicMakerForegroundService.ACTION_SET_RELAY) {
                putExtra(MagicMakerForegroundService.EXTRA_RELAY_MODE, RelayControlMode.WIFI_HOTSPOT.name)
            }
        }
    }
    LaunchedEffect(coreGranted) {
        if (coreGranted && !state.running) MagicMakerForegroundService.start(context)
        if (coreGranted && !BatteryOptimization.isIgnored(context)) {
            context.startActivity(BatteryOptimization.requestIgnoreIntent(context))
        }
    }

    val loadInLab: (String, String) -> Unit = { hex, label ->
        app.store.saveLabHex(HexUtils.canonicalHex(hex))
        app.store.saveLabLabel(label)
        ServiceState.requestLabLoad()
        tab = AppTab.Lab
    }

    // A tapped magicmaker://effect link (MainActivity): shown with what the band would do with
    // it; nothing is saved or sent until a button is tapped. In either theme.
    PendingEffectLink.text?.let { link ->
        EffectLinkImportDialog(
            app = app,
            initialText = link,
            onLoadInLab = loadInLab,
            onDismiss = { PendingEffectLink.text = null },
            onDone = { text ->
                PendingEffectLink.text = null
                Toast.makeText(context, text, Toast.LENGTH_SHORT).show()
            },
        )
    }

    // Theme (Settings -> APPEARANCE): only the visible content swaps; the permission launchers,
    // the service start and the listener above stay the same for both.
    val vfdSettings = remember { VFDSettings.shared(context) }
    // A light story theme (STORYBOOK) needs dark status and navigation bar icons; the VFD theme
    // and every other story theme are dark.
    val lightBars: Boolean = vfdSettings.theme != VFDTheme.vfd && MMSkinState.skin.palette.light
    val rootView = LocalView.current
    if (!rootView.isInEditMode) {
        SideEffect {
            (rootView.context as? android.app.Activity)?.window?.let { window ->
                val bars = WindowCompat.getInsetsController(window, rootView)
                bars.isAppearanceLightStatusBars = lightBars
                bars.isAppearanceLightNavigationBars = lightBars
            }
        }
    }
    val closeTab: (AppTab) -> Unit = { target ->
        val remaining: List<AppTab> = recentTabs.filter { it != target }
        if (remaining.isEmpty()) {
            recentTabs = listOf(AppTab.Scan)
            tab = AppTab.Scan
        } else {
            recentTabs = remaining
            if (tab == target) {
                tab = remaining.first()
            }
        }
    }
    var tab2 by remember { mutableStateOf(AppTab.Logs) }
    var secondaryOpen by remember { mutableStateOf(true) }
    var pane2PickerOpen by remember { mutableStateOf(false) }

    if (vfdSettings.theme == VFDTheme.vfd) {
        VFDRoot(
            app = app,
            state = state,
            tab = vfdKey(tab),
            recent = recentTabs.map { vfdKey(it) },
            onSelectTab = { key -> appTabForVfdKey(key)?.let { tab = it } },
            onCloseTab = { key -> appTabForVfdKey(key)?.let { closeTab(it) } },
            host = VFDHost(
                coreGranted = coreGranted,
                wifiGranted = wifiGranted,
                requestPermissions = { permLauncher.launch(allPerms.toTypedArray()) },
                requestWifiPermission = { wifiPermLauncher.launch(wifiPerms.toTypedArray()) },
                loadInLab = loadInLab,
            ),
        )
        return
    }

    val skin: MMSkin = MMSkinState.skin
    val tabItems: List<GridTabItem> = remember { AppTab.entries.map { GridTabItem(it.label, tabIcon(it)) } }
    val cfg = LocalConfiguration.current
    val isLandscapeWide: Boolean = cfg.screenWidthDp >= 600 && cfg.screenWidthDp > cfg.screenHeightDp
    val canSplit: Boolean = vfdSettings.multiViewEnabled && isLandscapeWide
    val showSplit: Boolean = canSplit && secondaryOpen

    @Composable
    fun RenderTabContent(which: AppTab) {
        when (which) {
            AppTab.Scan -> ScanTab(state, loadInLab)
            AppTab.Transmit -> TransmitTab(app, state, loadInLab)
            AppTab.Wand -> WandTab(
                app = app,
                storeRevision = state.storeRevision,
                starlightLoopEnabled = state.starlightLoopEnabled,
                starlightLoopPacketId = state.starlightLoopPacketId,
                starlightIntervalMs = state.starlightIntervalMs,
                wandDisplayColorIndex = state.wandDisplayColorIndex,
                running = state.running,
            )
            AppTab.Auto -> AutoTab(app, state)
            AppTab.Relay -> RelayTab(state, coreGranted, wifiGranted) { wifiPermLauncher.launch(wifiPerms.toTypedArray()) }
            AppTab.Logs -> LogsTab(app, state)
            AppTab.Imagine -> ImagineTab(app, state, loadInLab)
            AppTab.Diagnostics -> DiagnosticsTab(state)
            AppTab.Lab -> LabTabScreen(app, LocalContext.current, state.storeRevision, state.labLoadTick)
            AppTab.Settings -> SettingsTabScreen(app, state.storeRevision)
        }
    }

    Scaffold(
        containerColor = AppColors.Navy,
        topBar = {
            // The telemetry line, then the story theme's strip with the tab's name (nothing for CLASSIC).
            Column(Modifier.background(AppColors.Navy).statusBarsPadding()) {
                TelemetryLine(state)
                MMSkinHeader(skin, tab.label)
            }
        },
        bottomBar = {
            // What is on air (every tab), then the Windows-style taskbar: a START menu of every tab,
            // open windows with close (×) buttons, and a split toggle on wide landscape displays.
            Column(Modifier.background(AppColors.Panel).navigationBarsPadding()) {
                if (coreGranted) OnAirBar(state)
                MMTaskBar(
                    tabs = tabItems,
                    selectedIndex = AppTab.entries.indexOf(tab),
                    onSelect = { index -> AppTab.entries.getOrNull(index)?.let { tab = it } },
                    recent = recentTabs.map { AppTab.entries.indexOf(it) },
                    onCloseTab = { index -> AppTab.entries.getOrNull(index)?.let { closeTab(it) } },
                    canSplit = canSplit,
                    splitOpen = secondaryOpen,
                    onToggleSplit = { secondaryOpen = !secondaryOpen },
                    onOpenInSplit = { index ->
                        AppTab.entries.getOrNull(index)?.let {
                            tab2 = it
                            secondaryOpen = true
                        }
                    },
                )
            }
        },
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize()) {
            if (!coreGranted) {
                Column(Modifier.padding(AppDimens.pad)) {
                    Text("PERMS REQUIRED: BT · LOC · NOTIFY", style = techLabel(), color = AppColors.Amber)
                    Spacer(Modifier.height(AppDimens.gap))
                    OutlinedButton({ permLauncher.launch(allPerms.toTypedArray()) }) { Text("GRANT", style = techLabel()) }
                }
            } else if (showSplit) {
                Row(Modifier.fillMaxSize()) {
                    Box(Modifier.weight(1f).fillMaxHeight()) {
                        RenderTabContent(tab)
                    }
                    Box(Modifier.width(1.dp).fillMaxHeight().background(AppColors.PanelLine))
                    Column(Modifier.width(340.dp).fillMaxHeight().background(AppColors.Navy)) {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .background(AppColors.Panel)
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text("SPLIT", style = techLabel(), color = AppColors.TextDim)
                            Box {
                                Row(
                                    Modifier
                                        .clip(RoundedCornerShape(AppColors.Radius))
                                        .background(AppColors.Navy)
                                        .border(1.dp, AppColors.PanelLine, RoundedCornerShape(AppColors.Radius))
                                        .clickable { pane2PickerOpen = true }
                                        .padding(horizontal = 8.dp, vertical = 4.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Text(tab2.label, style = techLabel(), color = AppColors.Cyan)
                                    Text("▾", style = techLabel(), color = AppColors.Cyan)
                                }
                                DropdownMenu(
                                    expanded = pane2PickerOpen,
                                    onDismissRequest = { pane2PickerOpen = false },
                                    modifier = Modifier.background(AppColors.Panel),
                                ) {
                                    AppTab.entries.forEach { candidate ->
                                        DropdownMenuItem(
                                            text = {
                                                Text(
                                                    candidate.label + if (candidate == tab2) " ✓" else "",
                                                    style = techLabel(),
                                                    color = if (candidate == tab2) AppColors.Cyan else AppColors.TextPrimary,
                                                )
                                            },
                                            onClick = {
                                                tab2 = candidate
                                                pane2PickerOpen = false
                                            },
                                        )
                                    }
                                }
                            }
                            Spacer(Modifier.weight(1f))
                            Text(
                                "⇄",
                                style = techLabel(),
                                color = AppColors.Cyan,
                                modifier = Modifier
                                    .clickable {
                                        val prev = tab
                                        tab = tab2
                                        tab2 = prev
                                    }
                                    .padding(horizontal = 6.dp, vertical = 4.dp),
                            )
                            Text(
                                "×",
                                style = techLabel(),
                                color = AppColors.TextDim,
                                modifier = Modifier
                                    .clickable { secondaryOpen = false }
                                    .padding(horizontal = 6.dp, vertical = 4.dp),
                            )
                        }
                        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
                        Box(Modifier.fillMaxWidth().weight(1f)) {
                            RenderTabContent(tab2)
                        }
                    }
                }
            } else {
                RenderTabContent(tab)
            }
        }
    }
}

/** The telemetry line both themes show (the standard TelemetryLine, the VFD header). */
internal fun telemetryLineText(state: ServiceState.UiState): String {
    val ble = when {
        !state.running -> "BLE:OFF"
        state.scanActive -> "BLE:SCAN"
        else -> "BLE:LINK"
    }
    return buildString {
        append("MM/RF ")
        append(ble)
        // The ESP32 transmitter's battery (its heartbeat adverts), right at the front.
        state.esp32Battery?.telemetryToken()?.let { append(" | "); append(it) }
        append(" | RX:")
        append(state.packetsHeard)
        append(" | TX-AUTO:")
        append(state.autoResponsesSent)
        if (state.scanActive) append(" | SCAN:ON")
        if (state.autoEnabled) append(" | AUTO:ARM")
        if (state.recordSessionActive) append(" | LOG:REC")
        if (state.starlightLoopEnabled) append(" | WAND:LOOP")
        if (state.txLoopEnabled) append(" | TX:LOOP")
        if (state.relayLinked) append(" | IPHONE:LINK")
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun TelemetryLine(state: ServiceState.UiState) {
    Column(Modifier.fillMaxWidth()) {
        // Scrolls sideways like a ticker (normal reading speed) when wider than the screen.
        Text(
            telemetryLineText(state),
            style = techLabel(),
            color = AppColors.TextDim,
            maxLines = 1,
            softWrap = false,
            modifier = Modifier
                .padding(horizontal = AppDimens.pad, vertical = 2.dp)
                .fillMaxWidth()
                .basicMarquee(iterations = Int.MAX_VALUE, velocity = 32.dp),
        )
        HorizontalDivider(color = AppColors.PanelLine, thickness = 1.dp)
    }
}

private enum class ScanViewMode(val label: String) {
    GROUPED("GROUPED"),
    RAW("RAW"),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SectionFilterDropdown(
    visible: Set<LivePacketSection>,
    onToggle: (LivePacketSection) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    val summary = "CLASS ${visible.size}/${LivePacketSection.entries.size}"
    ExposedDropdownMenuBox(expanded, { expanded = it }) {
        OutlinedButton(
            onClick = { expanded = true },
            modifier = Modifier.menuAnchor().height(28.dp),
            contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
        ) {
            Text(summary, style = techLabel(), color = AppColors.Cyan)
            Icon(Icons.Default.ArrowDropDown, null, Modifier.size(14.dp), tint = AppColors.Cyan)
        }
        ExposedDropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier.background(AppColors.Panel),
        ) {
            LivePacketSection.entries.forEach { section ->
                DropdownMenuItem(
                    text = {
                        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                            Checkbox(
                                checked = section in visible,
                                onCheckedChange = null,
                                modifier = Modifier.size(32.dp),
                                colors = CheckboxDefaults.colors(
                                    checkedColor = AppColors.Cyan,
                                    checkmarkColor = AppColors.Navy,
                                ),
                            )
                            Text(section.title.uppercase(), style = techLabel(), modifier = Modifier.weight(1f))
                        }
                    },
                    onClick = { onToggle(section) },
                )
            }
        }
    }
}

@Composable
internal fun TxLoopSettingsSection(
    collapsed: Boolean,
    onToggleCollapsed: () -> Unit,
    loopOn: Boolean,
    onLoopOnChange: (Boolean) -> Unit,
    loopEnabled: Boolean,
    intervalSec: Float,
    onIntervalCommit: (Float) -> Unit,
    statusLabel: String?,
    whenEffectEnds: Boolean = false,
    onWhenEffectEndsChange: (Boolean) -> Unit = {},
) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(
            Modifier
                .fillMaxWidth()
                .clickable(onClick = onToggleCollapsed)
                .padding(vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                if (collapsed) Icons.Default.ExpandMore else Icons.Default.ExpandLess,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
            )
            Text(
                if (collapsed) "TX LOOP SETTINGS" else "HIDE TX LOOP",
                style = techLabel(),
                modifier = Modifier.padding(start = 4.dp),
            )
            Spacer(Modifier.weight(1f))
            statusLabel?.let {
                Text(it, style = techLabel(), color = AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (!collapsed) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("LOOP", Modifier.weight(1f), style = techHeader())
                Switch(
                    loopOn,
                    onLoopOnChange,
                    enabled = loopEnabled,
                    modifier = Modifier.height(32.dp),
                )
            }
            // Pace: the interval below, or again as soon as the effect has played out.
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "REPEAT WHEN EFFECT ENDS", Modifier.weight(1f), style = techLabel(),
                    color = if (whenEffectEnds) AppColors.Cyan else AppColors.TextDim,
                )
                Switch(whenEffectEnds, onWhenEffectEndsChange, modifier = Modifier.height(32.dp))
            }
            if (!whenEffectEnds) {
                SettingSlider(
                    committedValue = intervalSec,
                    label = { displaySec ->
                        Text(
                            "${"%.1f".format(displaySec)}S INTERVAL",
                            style = techLabel(),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    },
                    onCommit = onIntervalCommit,
                    valueRange = 0.5f..30f,
                    steps = 59,
                )
            }
        }
    }
}

@Composable
internal fun CollapsibleSectionHeader(
    title: String,
    count: Int,
    collapsed: Boolean,
    onClick: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            if (collapsed) Icons.Default.ExpandMore else Icons.Default.ExpandLess,
            contentDescription = null,
            modifier = Modifier.size(16.dp),
        )
        Text(title.uppercase(), style = techHeader(), modifier = Modifier.weight(1f).padding(start = 4.dp))
        Text(String.format("%03d", count), style = techLabel(), color = AppColors.TextDim)
    }
}

private data class ScanDeleteRequest(
    val packet: ServiceState.LivePacket,
    val raw: Boolean,
)

@Composable
internal fun ConfirmDeleteDialog(
    title: String,
    label: String,
    hex: String? = null,
    confirmLabel: String = "DELETE",
    onDismiss: () -> Unit,
    onConfirm: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title, style = techLabel()) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(label.uppercase(), style = techLabel())
                if (!hex.isNullOrEmpty()) {
                    Text(hex, style = techLabel(), color = AppColors.CyanDim, maxLines = 2)
                }
            }
        },
        confirmButton = {
            TextButton(onConfirm) {
                Text(confirmLabel, style = techLabel(), color = MaterialTheme.colorScheme.error)
            }
        },
        dismissButton = {
            TextButton(onDismiss) { Text("CANCEL", style = techLabel()) }
        },
    )
}

internal fun liveSubtitle(pkt: ServiceState.LivePacket, includeNote: Boolean): String {
    val sb = StringBuilder("RSSI ${pkt.rssi}")
    if (pkt.address.isNotEmpty()) sb.append(" · ${pkt.address}")
    if (pkt.isBand) sb.append(" · BAND")
    if (includeNote && pkt.note.isNotEmpty()) sb.append(" | ${pkt.note}")
    return sb.toString()
}

@Composable
private fun BandConfigSection(app: MagicMakerApp, state: ServiceState.UiState) {
    val ctx = LocalContext.current
    val storeRev = state.storeRevision
    val bandAddrs = remember(storeRev) { app.store.bandAddresses() }
    val savedBands = remember(storeRev) { app.store.savedBandCount() }
    var manual by remember { mutableStateOf("") }
    var collapsed by remember { mutableStateOf(UiPrefs.isBandMenuCollapsed(ctx)) }
    var confirmDeleteBands by remember { mutableStateOf(false) }

    Surface(color = AppColors.Cyan.copy(alpha = 0.06f), shape = RectangleShape) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            CollapsibleSectionHeader("My MagicBand", bandAddrs.size, collapsed) {
                collapsed = !collapsed
                UiPrefs.saveBandMenuCollapsed(ctx, collapsed)
            }
            if (collapsed) return@Column
            if (bandAddrs.isEmpty()) {
                Text("NONE SET — PICK FROM HEARD OR ENTER MAC", style = techLabel(), color = AppColors.TextDim)
            } else {
                bandAddrs.forEach { addr ->
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(addr, style = techLabel(), color = AppColors.Cyan)
                        TextButton(
                            onClick = { app.store.removeBandAddress(addr) },
                            contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                        ) { Text("REMOVE", style = techLabel(), color = AppColors.Amber) }
                    }
                }
            }
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                OutlinedTextField(
                    value = manual,
                    onValueChange = { manual = it },
                    singleLine = true,
                    textStyle = techLabel(),
                    placeholder = { Text("AA:BB:CC:DD:EE:FF", style = techLabel(), color = AppColors.TextDim) },
                    modifier = Modifier.weight(1f),
                )
                OutlinedButton(
                    onClick = { if (manual.isNotBlank()) { app.store.addBandAddress(manual); manual = "" } },
                    modifier = Modifier.height(28.dp),
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                ) { Text("ADD", style = techLabel()) }
            }
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("SAVED BAND PACKETS: $savedBands", style = techLabel(), color = AppColors.TextDim)
                if (savedBands > 0) {
                    TextButton(
                        onClick = { confirmDeleteBands = true },
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                    ) { Text("DELETE ALL", style = techLabel(), color = MaterialTheme.colorScheme.error) }
                }
            }
            if (state.seenAddresses.isNotEmpty()) {
                Text("HEARD (TAP TO TAG):", style = techLabel(), color = AppColors.TextDim)
                state.seenAddresses.take(8).forEach { seen ->
                    val isBand = seen.address.uppercase() in bandAddrs
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "${seen.address}  ${seen.rssi}dBm ·${seen.count}",
                            style = techLabel(),
                            color = if (isBand) AppColors.Cyan else AppColors.TextDim,
                        )
                        TextButton(
                            onClick = {
                                if (isBand) app.store.removeBandAddress(seen.address)
                                else app.store.addBandAddress(seen.address)
                            },
                            contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                        ) { Text(if (isBand) "UNTAG" else "TAG", style = techLabel(), color = AppColors.Cyan) }
                    }
                }
            }
        }
    }

    if (confirmDeleteBands) {
        AlertDialog(
            onDismissRequest = { confirmDeleteBands = false },
            title = { Text("Delete saved band packets?", style = techLabel()) },
            text = {
                Text(
                    "Removes all $savedBands guest-band telemetry packets from your library. " +
                        "Logs and other packets are untouched. This only runs when you tap Delete.",
                    style = techLabel(),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    val n = app.store.deleteSavedBands()
                    confirmDeleteBands = false
                    Toast.makeText(ctx, "Deleted $n band packets", Toast.LENGTH_SHORT).show()
                }) { Text("DELETE", style = techLabel(), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { confirmDeleteBands = false }) { Text("CANCEL", style = techLabel()) }
            },
        )
    }

}

@Composable
private fun LibraryFileSection(app: MagicMakerApp, state: ServiceState.UiState) {
    val ctx = LocalContext.current
    var granted by remember { mutableStateOf(AllFilesAccess.granted(ctx)) }

    // Re-check access whenever the screen recomposes after returning from Settings.
    LaunchedEffect(state.storeRevision) { granted = AllFilesAccess.granted(ctx) }

    val writePermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { ok -> granted = ok || AllFilesAccess.granted(ctx) }

    Surface(color = AppColors.Cyan.copy(alpha = 0.06f), shape = RectangleShape) {
        Column(Modifier.fillMaxWidth().padding(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("LIBRARY FILE (SD · EDITABLE)", style = techLabel(), color = AppColors.Cyan)
            Text(app.store.libraryFilePath, style = techLabel(), color = AppColors.TextDim, maxLines = 2)
            if (!granted) {
                Text("ACCESS NOT GRANTED", style = techLabel(), color = AppColors.Amber)
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                if (!granted) {
                    OutlinedButton(
                        onClick = {
                            val intent = AllFilesAccess.requestIntent(ctx)
                            if (intent != null) ctx.startActivity(intent)
                            else writePermLauncher.launch(Manifest.permission.WRITE_EXTERNAL_STORAGE)
                        },
                        modifier = Modifier.height(28.dp),
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                    ) { Text("GRANT ACCESS", style = techLabel()) }
                }
                OutlinedButton(
                    onClick = {
                        val path = app.store.exportLibrary()
                        Toast.makeText(
                            ctx,
                            if (path != null) "Exported to $path" else "Grant storage access first",
                            Toast.LENGTH_SHORT,
                        ).show()
                    },
                    modifier = Modifier.height(28.dp),
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                ) { Text("EXPORT", style = techLabel()) }
                OutlinedButton(
                    onClick = {
                        val ok = app.store.importLibrary()
                        Toast.makeText(
                            ctx,
                            if (ok) "Library imported" else "No file at path (or unreadable)",
                            Toast.LENGTH_SHORT,
                        ).show()
                    },
                    modifier = Modifier.height(28.dp),
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                ) { Text("IMPORT", style = techLabel()) }
            }
        }
    }
}

@Composable
internal fun DiagnosticsTab(state: ServiceState.UiState) {
    val ctx = LocalContext.current
    val app = ctx.applicationContext as MagicMakerApp
    var priorityCollapsed by remember { mutableStateOf(false) }
    var otherCollapsed by remember { mutableStateOf(true) }
    var crashCollapsed by remember { mutableStateOf(true) }
    var crashTick by remember { mutableIntStateOf(0) }
    var confirmClearCrash by remember { mutableStateOf(false) }
    var emulatorOpen by remember { mutableStateOf(false) }
    // The MAP section is folded or not (remembered; the VFD theme's DIAG screen shares it).
    val mapRev: Int = MapPrefsState.revision
    val mapCollapsed: Boolean = remember(mapRev) { MapPrefs.diagMapCollapsed }
    val crashLog = remember(crashTick) { CrashLog.recent(ctx) }
    val priority = remember(state.sources) { state.sources.filter { it.priority } }
    val other = remember(state.sources) { state.sources.filter { !it.priority } }

    Column(Modifier.fillMaxSize().padding(horizontal = AppDimens.pad)) {
        // MAP with its chevron: a tap folds the map away and brings it back.
        Row(
            Modifier.fillMaxWidth().clickable {
                MapPrefs.diagMapCollapsed = !mapCollapsed
                MapPrefsState.changed()
            }.padding(vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                if (mapCollapsed) Icons.Default.ExpandMore else Icons.Default.ExpandLess,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
            )
            Text("MAP", style = techHeader(), modifier = Modifier.weight(1f).padding(start = 4.dp))
            Text(
                "MAGICBAND+ EMULATOR", style = techLabel(), color = AppColors.Cyan,
                modifier = Modifier.clickable { emulatorOpen = true }.padding(vertical = 2.dp),
            )
        }
        if (!mapCollapsed) {
            // The map takes the larger share; the sources list below keeps its own scroll.
            MapPanel(app, state.storeRevision, MapPanelStyle.section, Modifier.fillMaxWidth().weight(1.4f))
        }
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                if (crashLog.isBlank()) "CRASH LOG · CLEAN" else "CRASH LOG · HAS ENTRIES",
                Modifier
                    .weight(1f)
                    .clickable {
                        // Opening the log reads it again, so an entry written since shows up.
                        if (crashCollapsed) crashTick++
                        crashCollapsed = !crashCollapsed
                    },
                style = techLabel(),
                color = if (crashLog.isBlank()) AppColors.TextDim else AppColors.Amber,
            )
            if (crashLog.isNotBlank()) {
                TextButton(
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                    onClick = {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, crashLog.takeLast(20_000))
                        }
                        runCatching { ctx.startActivity(Intent.createChooser(send, "Share crash log")) }
                    },
                ) { Text("SHARE", style = techLabel(), color = AppColors.Cyan) }
                TextButton(
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                    onClick = { confirmClearCrash = true },
                ) { Text("CLEAR", style = techLabel(), color = AppColors.Amber) }
            }
        }
        if (!crashCollapsed && crashLog.isNotBlank()) {
            Text(
                crashLog.takeLast(4000),
                style = techLabel(),
                color = AppColors.TextDim,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 220.dp)
                    .verticalScroll(rememberScrollState()),
            )
        }
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        Text("BROADCAST SOURCES · ${state.sources.size}", style = techHeader())
        Text("PRIORITY = SENT SHOW/ANIM/COLOR", style = techLabel(), color = AppColors.TextDim)
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        if (state.sources.isEmpty()) {
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                Text("NO SOURCES — START A SCAN", style = techLabel(), color = AppColors.TextDim)
            }
        } else {
            LazyColumn(Modifier.fillMaxWidth().weight(1f)) {
                item(key = "diag-prio-hdr") {
                    CollapsibleSectionHeader("Priority", priority.size, priorityCollapsed) {
                        priorityCollapsed = !priorityCollapsed
                    }
                }
                if (!priorityCollapsed) items(priority, key = { "p-${it.address}" }) { SourceRow(it) }
                item(key = "diag-other-hdr") {
                    CollapsibleSectionHeader("Other", other.size, otherCollapsed) {
                        otherCollapsed = !otherCollapsed
                    }
                }
                if (!otherCollapsed) items(other, key = { "o-${it.address}" }) { SourceRow(it) }
            }
        }
    }

    if (confirmClearCrash) {
        ConfirmDeleteDialog(
            title = "Clear crash log?",
            label = "The crash log on this phone",
            confirmLabel = "CLEAR",
            onDismiss = { confirmClearCrash = false },
            onConfirm = {
                CrashLog.clear(ctx)
                crashTick++
                confirmClearCrash = false
            },
        )
    }

    if (emulatorOpen) {
        // The MagicBand+ emulator had a tab of its own; it opens from here now.
        Dialog(onDismissRequest = { emulatorOpen = false }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
            Column(
                Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.92f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                    .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(8.dp),
            ) {
                TextButton(onClick = { emulatorOpen = false }, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp)) {
                    Text("← BACK", style = techLabel(), color = AppColors.Cyan)
                }
                MagicBandTab(Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun SourceRow(s: ServiceState.SourceStat) {
    Column(Modifier.fillMaxWidth().padding(vertical = 3.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(
                s.address.ifEmpty { "(unknown)" },
                style = techLabel(),
                color = if (s.priority) AppColors.Cyan else AppColors.TextDim,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text("BEST ${s.bestRssi} · NOW ${s.lastRssi} dBm", style = techLabel(), color = AppColors.TextDim)
        }
        Text(
            "${s.count} PKTS · ${s.categories.joinToString(" ")}",
            style = techLabel(),
            color = AppColors.TextDim,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
    HorizontalDivider(thickness = 0.5.dp, color = AppColors.PanelLine)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun LogsTab(app: MagicMakerApp, state: ServiceState.UiState) {
    val ctx = LocalContext.current
    var refreshTick by remember { mutableIntStateOf(0) }
    val logs = remember(refreshTick, state.recordSessionActive) { app.store.listLogs() }
    var selectedPath by remember { mutableStateOf<String?>(null) }

    val packets = remember(selectedPath, refreshTick) {
        selectedPath?.let { app.store.readLog(it) } ?: emptyList()
    }
    val categories = remember(packets) {
        packets.map { it.category }.filter { it.isNotEmpty() }.distinct().sorted()
    }
    val addresses = remember(packets) {
        packets.map { it.sourceAddress }.filter { it.isNotEmpty() }.distinct()
    }
    var selectedCats by remember(selectedPath) { mutableStateOf(setOf<String>()) }
    var selectedAddr by remember(selectedPath) { mutableStateOf("") }
    var bandOnly by remember(selectedPath) { mutableStateOf(false) }
    var analyzing by remember(selectedPath) { mutableStateOf(false) }
    // Guest-band telemetry and pings are most of any park capture. Hidden by default, but a
    // recording that is nothing else used to analyse to an empty list with no way to see why.
    var hideNoise by remember(selectedPath) { mutableStateOf(true) }
    var namingTarget by remember { mutableStateOf<AnalyzedPacket?>(null) }
    val filtered = remember(packets, selectedCats, selectedAddr, bandOnly) {
        packets.filter { selectedCats.isEmpty() || it.category in selectedCats }
            .filter { selectedAddr.isEmpty() || it.sourceAddress == selectedAddr }
            .filter { !bandOnly || it.isBand }
    }
    val noiseCount = remember(filtered) { filtered.count { MagicClassifier.isLibraryNoise(it.hex) } }
    val analyzed = remember(filtered, hideNoise) {
        filtered.asSequence()
            .filter { !hideNoise || !MagicClassifier.isLibraryNoise(it.hex) }
            .groupBy { MagicClassifier.groupKey(it.hex) }
            .map { (_, list) ->
                val sample = list.first()
                // One classify() for the group, not one per row per redraw.
                val c = MagicClassifier.classify(sample.hex)
                val label = c?.label ?: MagicClassifier.rawLabel(sample.hex)
                AnalyzedPacket(sample.hex, label, sample.category, list.size)
            }
            .sortedByDescending { it.count }
    }

    Column(Modifier.fillMaxSize().padding(horizontal = AppDimens.pad)) {
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("CAPTURE LOGS", style = techHeader())
            TextButton(onClick = { refreshTick++ }, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp)) {
                Text("REFRESH", style = techLabel(), color = AppColors.Cyan)
            }
        }
        if (app.store.cloudSyncConfigured()) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "CLOUD: ${state.cloudSyncStatus.ifBlank { "idle" }}",
                    style = techLabel(),
                    color = AppColors.TextDim,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                TextButton(
                    onClick = { app.store.cloudSync(force = true) },
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                ) {
                    Text("SYNC NOW", style = techLabel(), color = AppColors.Cyan)
                }
            }
        }
        if (state.replayActive) {
            Surface(color = AppColors.Cyan.copy(alpha = 0.12f), shape = RectangleShape) {
                Row(
                    Modifier.fillMaxWidth().padding(8.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "REPLAYING ${state.replayProgress}/${state.replayTotal} · ${state.replayLabel}",
                        style = techLabel(),
                        color = AppColors.Cyan,
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedButton(
                        onClick = { MagicMakerForegroundService.stopReplay(ctx) },
                        modifier = Modifier.height(28.dp),
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                    ) { Text("STOP", style = techLabel(), color = AppColors.Amber) }
                }
            }
        }
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        if (logs.isEmpty()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text("NO LOGS YET — START A SCAN", style = techLabel(), color = AppColors.TextDim)
            }
            return
        }
        LazyColumn {
            items(logs, key = { it.path }) { log ->
                val isSel = selectedPath == log.path
                Surface(
                    onClick = { selectedPath = if (isSel) null else log.path },
                    modifier = Modifier.fillMaxWidth(),
                    shape = RectangleShape,
                    color = if (isSel) MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.35f) else MaterialTheme.colorScheme.surface,
                ) {
                    Column(Modifier.padding(vertical = 4.dp)) {
                        Text(log.name, style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(
                            "${log.packetCount} PKTS · ${log.sizeBytes / 1024}KB",
                            style = techLabel(),
                            color = AppColors.TextDim,
                        )
                    }
                }
                if (isSel) {
                    Column(
                        Modifier.fillMaxWidth().padding(start = 8.dp, bottom = 6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (categories.isNotEmpty()) {
                            Text("FILTER TYPES (NONE = ALL)", style = techLabel(), color = AppColors.TextDim)
                            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                categories.forEach { cat ->
                                    FilterChip(
                                        selected = cat in selectedCats,
                                        onClick = {
                                            selectedCats = if (cat in selectedCats) selectedCats - cat else selectedCats + cat
                                        },
                                        label = { Text(cat, style = techLabel()) },
                                        modifier = Modifier.height(28.dp),
                                    )
                                }
                            }
                        }
                        if (addresses.isNotEmpty()) {
                            Text("FILTER SOURCE (TAP = ONLY THAT MAC)", style = techLabel(), color = AppColors.TextDim)
                            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                addresses.take(12).forEach { addr ->
                                    FilterChip(
                                        selected = selectedAddr == addr,
                                        onClick = { selectedAddr = if (selectedAddr == addr) "" else addr },
                                        label = { Text(addr, style = techLabel()) },
                                        modifier = Modifier.height(28.dp),
                                    )
                                }
                            }
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                            Text("BAND ONLY", style = techLabel(), color = AppColors.TextDim)
                            Switch(checked = bandOnly, onCheckedChange = { bandOnly = it })
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                            OutlinedButton(
                                onClick = {
                                    MagicMakerForegroundService.replay(ctx, log.path, selectedCats.toList(), selectedAddr, bandOnly)
                                },
                                enabled = !state.replayActive,
                                modifier = Modifier.height(30.dp).weight(1f),
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                            ) { Text("REPLAY", style = techLabel()) }
                            OutlinedButton(
                                onClick = {
                                    runCatching {
                                        val f = java.io.File(log.path)
                                        val uri = androidx.core.content.FileProvider.getUriForFile(
                                            ctx, "${ctx.packageName}.fileprovider", f,
                                        )
                                        val send = Intent(Intent.ACTION_SEND).apply {
                                            type = "text/csv"
                                            putExtra(Intent.EXTRA_STREAM, uri)
                                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                        }
                                        ctx.startActivity(Intent.createChooser(send, "Share recording"))
                                    }.onFailure {
                                        Toast.makeText(ctx, "Share failed", Toast.LENGTH_SHORT).show()
                                    }
                                },
                                modifier = Modifier.height(30.dp),
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                            ) { Text("SHARE", style = techLabel(), color = AppColors.Cyan) }
                            OutlinedButton(
                                onClick = {
                                    app.store.deleteLog(log.path)
                                    selectedPath = null
                                    refreshTick++
                                    Toast.makeText(ctx, "Log deleted", Toast.LENGTH_SHORT).show()
                                },
                                modifier = Modifier.height(30.dp),
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                            ) { Text("DELETE", style = techLabel(), color = MaterialTheme.colorScheme.error) }
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                            OutlinedButton(
                                onClick = { analyzing = !analyzing },
                                modifier = Modifier.height(30.dp).weight(1f),
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                            ) { Text(if (analyzing) "HIDE PACKETS" else "ANALYZE", style = techLabel()) }
                            OutlinedButton(
                                onClick = {
                                    val n = app.store.importHexesToLibrary(analyzed.map { it.hex })
                                    refreshTick++
                                    Toast.makeText(ctx, "Added $n to library", Toast.LENGTH_SHORT).show()
                                },
                                modifier = Modifier.height(30.dp).weight(1f),
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                            ) { Text("ADD ALL → LIB", style = techLabel(), color = AppColors.Cyan) }
                        }
                        if (analyzing) {
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    "HIDE BANDS & PINGS ($noiseCount OF ${filtered.size})",
                                    style = techLabel(), color = AppColors.TextDim,
                                )
                                Switch(checked = hideNoise, onCheckedChange = { hideNoise = it })
                            }
                            Text(
                                if (analyzed.isEmpty() && noiseCount > 0)
                                    "EVERYTHING IN THIS FILTER IS BAND TELEMETRY OR PINGS — FLIP THE SWITCH TO SEE IT"
                                else "${analyzed.size} UNIQUE · TAP = TX · NAME = ADD",
                                style = techLabel(),
                                color = if (analyzed.isEmpty() && noiseCount > 0) AppColors.Amber else AppColors.TextDim,
                            )
                            analyzed.take(300).forEachIndexed { rowIndex, row ->
                                Row(
                                    Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    // The effect itself, playing, when the band can play it.
                                    // This list is not lazy: only its first rows get a face.
                                    if (rowIndex < 40 && rememberPacketPlays(row.hex)) PacketRowFace(row.hex, modifier = Modifier.padding(end = 6.dp))
                                    Column(
                                        Modifier.weight(1f).clickable {
                                            MagicMakerForegroundService.transmit(ctx, row.hex, row.label)
                                        },
                                    ) {
                                        Text(
                                            "×${row.count} · ${row.label}",
                                            style = techLabel(),
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            row.hex,
                                            style = techLabel(),
                                            color = AppColors.CyanDim,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                    TextButton(
                                        onClick = { namingTarget = row },
                                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                                    ) { Text("NAME", style = techLabel(), color = AppColors.Cyan) }
                                }
                                HorizontalDivider(thickness = 0.5.dp, color = AppColors.PanelLine)
                            }
                            if (analyzed.size > 300) {
                                Text("…and ${analyzed.size - 300} more (showing top 300)", style = techLabel(), color = AppColors.TextDim)
                            }
                        }
                    }
                }
                HorizontalDivider(thickness = 0.5.dp, color = AppColors.PanelLine)
            }
        }
    }

    namingTarget?.let { row ->
        RenameDialog(
            currentLabel = row.label,
            onDismiss = { namingTarget = null },
            onConfirm = { newLabel ->
                val err = app.store.saveCustomPreset(newLabel.ifBlank { row.label }, row.hex)
                refreshTick++
                Toast.makeText(ctx, err ?: "Added \"$newLabel\" to library", Toast.LENGTH_SHORT).show()
                namingTarget = null
            },
        )
    }
}

/** A distinct packet from a log, with how many times it appeared. */
private data class AnalyzedPacket(val hex: String, val label: String, val category: String, val count: Int)

/** "magicmaker_ui": the SCAN tab's controls are folded away. */
private const val SCAN_CONTROLS_COLLAPSED_KEY = "scan_controls_collapsed"

/** What the folded SCAN CONTROLS bar says: "SCAN:ON | LOG:REC | RX:12". */
internal fun scanControlsSummary(scanActive: Boolean, recording: Boolean, heard: Int): String {
    val parts = ArrayList<String>()
    parts.add(if (scanActive) "SCAN:ON" else "SCAN:OFF")
    if (recording) parts.add("LOG:REC")
    parts.add("RX:$heard")
    return parts.joinToString(" | ")
}

@Composable
internal fun ScanTab(state: ServiceState.UiState, onLoadInLab: (String, String) -> Unit) {
    val ctx = LocalContext.current
    val app = ctx.applicationContext as MagicMakerApp
    var recording by remember(state.recordSessionActive) { mutableStateOf(state.recordSessionActive) }
    var viewMode by remember { mutableStateOf(ScanViewMode.GROUPED) }
    var showCtrlOnly by remember { mutableStateOf(app.store.getShowControlOnly()) }
    var visibleSections by remember { mutableStateOf(LivePacketSection.entries.toSet()) }
    var collapsed by remember { mutableStateOf(UiPrefs.loadCollapsedScan(ctx)) }
    var controlsCollapsed by remember {
        mutableStateOf(
            ctx.getSharedPreferences("magicmaker_ui", Context.MODE_PRIVATE).getBoolean(SCAN_CONTROLS_COLLAPSED_KEY, false),
        )
    }
    var promoteTarget by remember { mutableStateOf<ServiceState.LivePacket?>(null) }
    var recategorizeTarget by remember { mutableStateOf<Pair<String, String>?>(null) } // hex, label
    var deleteScanRequest by remember { mutableStateOf<ScanDeleteRequest?>(null) }
    var actionTarget by remember { mutableStateOf<Pair<ServiceState.LivePacket, Boolean>?>(null) } // packet, raw
    val wide = isWideLayout()
    var batteryOk by remember { mutableStateOf(BatteryOptimization.isIgnored(ctx)) }
    var startOnBoot by remember {
        mutableStateOf(
            ctx.getSharedPreferences("magicmaker", Context.MODE_PRIVATE)
                .getBoolean(MagicMakerForegroundService.PREF_START_ON_BOOT, true),
        )
    }

    LaunchedEffect(state.running) {
        batteryOk = BatteryOptimization.isIgnored(ctx)
    }

    LaunchedEffect(collapsed) { UiPrefs.saveCollapsedScan(ctx, collapsed) }

    WideScreenColumns(
        controls = {
            LastHeardStrip(state.lastLightHex, state.lightsHeard)
            HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
            // SCAN CONTROLS / HIDE SCAN CONTROLS (iOS ScanScreen.controlsBar): on a phone the
            // controls fold away, and open they scroll inside half the screen at most, so a long
            // band list never pushes the packets off the screen.
            if (!wide) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(AppColors.Panel)
                        .clickable {
                            controlsCollapsed = !controlsCollapsed
                            ctx.getSharedPreferences("magicmaker_ui", Context.MODE_PRIVATE).edit()
                                .putBoolean(SCAN_CONTROLS_COLLAPSED_KEY, controlsCollapsed).apply()
                        }
                        .padding(horizontal = AppDimens.pad, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        if (controlsCollapsed) Icons.Default.ExpandMore else Icons.Default.ExpandLess,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                    )
                    Text(
                        if (controlsCollapsed) "SCAN CONTROLS" else "HIDE SCAN CONTROLS",
                        style = techLabel(),
                        modifier = Modifier.weight(1f).padding(start = 4.dp),
                    )
                    Text(
                        scanControlsSummary(state.scanActive, state.recordSessionActive, state.packetsHeard),
                        style = techLabel(), color = AppColors.TextDim, maxLines = 1,
                    )
                }
            }
            if (wide || !controlsCollapsed) Column(
                if (wide) Modifier else Modifier
                    .heightIn(max = (LocalConfiguration.current.screenHeightDp * 0.5f).dp)
                    .verticalScroll(rememberScrollState()),
            ) {
            if (!batteryOk) {
                Surface(color = AppColors.Amber.copy(alpha = 0.12f), shape = RectangleShape) {
                    Row(
                        Modifier.fillMaxWidth().padding(8.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "Unrestricted battery required for screen-off scan.",
                            style = techLabel(),
                            color = AppColors.Amber,
                            modifier = Modifier.weight(1f),
                        )
                        OutlinedButton(
                            onClick = {
                                ctx.startActivity(BatteryOptimization.requestIgnoreIntent(ctx))
                                batteryOk = BatteryOptimization.isIgnored(ctx)
                            },
                            contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                            modifier = Modifier.height(28.dp),
                        ) { Text("OPT OUT", style = techLabel()) }
                    }
                }
                Spacer(Modifier.height(6.dp))
            }
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("RUN IN BACKGROUND", style = techLabel(), color = AppColors.TextDim)
                Switch(
                    checked = startOnBoot,
                    onCheckedChange = { enabled ->
                        startOnBoot = enabled
                        ctx.getSharedPreferences("magicmaker", Context.MODE_PRIVATE).edit()
                            .putBoolean(MagicMakerForegroundService.PREF_START_ON_BOOT, enabled)
                            .apply()
                    },
                )
            }
            Text(
                if (state.running) "Service running · lock screen OK" else "Tap SCAN to start",
                style = techLabel(),
                color = if (state.running) AppColors.Cyan else AppColors.TextDim,
            )
            Spacer(Modifier.height(4.dp))
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                OutlinedButton(
                    onClick = {
                        if (!state.running) MagicMakerForegroundService.start(ctx)
                        val next = !state.scanActive
                        MagicMakerForegroundService.send(ctx, MagicMakerForegroundService.ACTION_SET_SCAN) {
                            putExtra(MagicMakerForegroundService.EXTRA_SCAN, next)
                        }
                    },
                    modifier = Modifier.height(28.dp),
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                ) {
                    Icon(
                        if (state.scanActive) Icons.Default.Pause else Icons.Default.PlayArrow,
                        null,
                        Modifier.size(14.dp),
                    )
                    Spacer(Modifier.width(4.dp))
                    Text(if (state.scanActive) "PAUSE" else "SCAN", style = techLabel())
                }
                OutlinedButton(
                    onClick = {
                        recording = !recording
                        MagicMakerForegroundService.send(ctx, MagicMakerForegroundService.ACTION_SET_RECORDING) {
                            putExtra(MagicMakerForegroundService.EXTRA_RECORDING, recording)
                        }
                    },
                    modifier = Modifier.height(28.dp),
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                ) { Text(if (recording) "LOG:ON" else "LOG", style = techLabel()) }
                ScanViewMode.entries.forEach { mode ->
                    FilterChip(
                        selected = viewMode == mode,
                        onClick = { viewMode = mode },
                        label = { Text(mode.label, style = techLabel()) },
                        modifier = Modifier.height(28.dp),
                    )
                }
                // Filter MagicBand/device noise out of the scan (default on); flip to see all raw.
                FilterChip(
                    selected = showCtrlOnly,
                    onClick = {
                        showCtrlOnly = !showCtrlOnly
                        app.store.saveShowControlOnly(showCtrlOnly)
                    },
                    label = { Text(if (showCtrlOnly) "SHOW-CTRL" else "ALL RAW", style = techLabel()) },
                    modifier = Modifier.height(28.dp),
                )
            }
            SectionFilterDropdown(visibleSections) { section ->
                visibleSections = if (section in visibleSections) visibleSections - section else visibleSections + section
            }
            BandConfigSection(app, state)
            LibraryFileSection(app, state)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Text(
                    if (viewMode == ScanViewMode.RAW) "BUF RAW ${state.rawLivePackets.size}" else "BUF UNIQUE ${state.livePackets.size}",
                    style = techLabel(),
                    color = AppColors.TextDim,
                )
                TextButton(
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                    onClick = {
                        MagicMakerForegroundService.send(ctx, MagicMakerForegroundService.ACTION_CLEAR_LIVE)
                    },
                ) { Text("CLR", style = techLabel(), color = AppColors.Amber) }
            }
            Text("TAP REPLAY · HOLD MENU · SWIPE ← DEL · SWIPE → TX/TAG", style = techLabel(), color = AppColors.TextDim)
            }
        },
        content = {
            HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
            val displayEmpty = when (viewMode) {
                ScanViewMode.GROUPED -> state.livePackets.isEmpty()
                ScanViewMode.RAW -> state.rawLivePackets.isEmpty()
            }
            if (displayEmpty) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text("LISTEN 0x0183 MANUFACTURER", style = techLabel(), color = AppColors.TextDim)
                }
            } else when (viewMode) {
                ScanViewMode.RAW -> {
                    val raw = remember(state.rawLivePackets, visibleSections) {
                        state.rawLivePackets.filter { LivePacketSort.sectionOf(it) in visibleSections }
                    }
                    ScanPacketList(raw, wide = wide) { pkt ->
                        SwipePacketRow(
                            label = pkt.label,
                            hex = pkt.hex,
                            subtitle = liveSubtitle(pkt, includeNote = true),
                            selected = pkt.isBand,
                            onTap = { MagicMakerForegroundService.transmit(ctx, pkt.hex, pkt.label) },
                            onDelete = { deleteScanRequest = ScanDeleteRequest(pkt, raw = true) },
                            onPromote = { promoteTarget = pkt },
                            onLongPress = { actionTarget = pkt to true },
                            dismissOnDelete = false,
                        )
                    }
                }
                ScanViewMode.GROUPED -> {
                    val grouped = remember(state.livePackets, visibleSections) {
                        LivePacketSort.grouped(state.livePackets)
                            .filter { (section, _) -> section in visibleSections }
                    }
                    LazyColumn(contentPadding = PaddingValues(horizontal = AppDimens.pad)) {
                        grouped.forEach { (section, packets) ->
                            val isCollapsed = section in collapsed
                            item(key = "hdr-${section.name}") {
                                CollapsibleSectionHeader(section.title, packets.size, isCollapsed) {
                                    collapsed = if (isCollapsed) collapsed - section else collapsed + section
                                }
                            }
                            if (!isCollapsed) {
                                if (wide) {
                                    items(packets.chunked(2), key = { row -> "${section.name}-${row.first().dedupeKey}" }) { row ->
                                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                                            row.forEach { pkt ->
                                                Box(Modifier.weight(1f)) {
                                                    SwipePacketRow(
                                                        label = pkt.label,
                                                        hex = pkt.hex,
                                                        subtitle = liveSubtitle(pkt, includeNote = false),
                                                        selected = pkt.isBand,
                                                        onTap = { MagicMakerForegroundService.transmit(ctx, pkt.hex, pkt.label) },
                                                        onDelete = { deleteScanRequest = ScanDeleteRequest(pkt, raw = false) },
                                                        onPromote = { promoteTarget = pkt },
                                                        onLongPress = { actionTarget = pkt to false },
                                                        dismissOnDelete = false,
                                                    )
                                                }
                                            }
                                            if (row.size == 1) Spacer(Modifier.weight(1f))
                                        }
                                    }
                                } else {
                                    items(packets, key = { "${section.name}-${it.dedupeKey}" }) { pkt ->
                                        SwipePacketRow(
                                            label = pkt.label,
                                            hex = pkt.hex,
                                            subtitle = liveSubtitle(pkt, includeNote = true),
                                            selected = pkt.isBand,
                                            onTap = { MagicMakerForegroundService.transmit(ctx, pkt.hex, pkt.label) },
                                            onDelete = { deleteScanRequest = ScanDeleteRequest(pkt, raw = false) },
                                            onPromote = { promoteTarget = pkt },
                                            onLongPress = { actionTarget = pkt to false },
                                            dismissOnDelete = false,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        },
    )

    promoteTarget?.let { pkt ->
        AlertDialog(
            onDismissRequest = { promoteTarget = null },
            title = { Text("Packet action", style = techLabel()) },
            text = { Text(pkt.label, style = techLabel()) },
            confirmButton = {
                TextButton({
                    app.store.saveCustomPreset(pkt.label, pkt.hex)
                    promoteTarget = null
                }) { Text("ADD TO TX", style = techLabel()) }
            },
            dismissButton = {
                TextButton({
                    recategorizeTarget = pkt.hex to pkt.label
                    promoteTarget = null
                }) { Text("RECATEGORIZE", style = techLabel()) }
            },
        )
    }

    recategorizeTarget?.let { (hex, label) ->
        CategoryPickerDialog(
            label = label,
            onDismiss = { recategorizeTarget = null },
            onPick = { category ->
                val canonical = HexUtils.canonicalHex(hex)
                app.store.saveCustomPreset(label.ifEmpty { category.name }, hex)
                app.store.allTransmitPackets().firstOrNull {
                    HexUtils.canonicalHex(it.hex) == canonical
                }?.let { app.store.recategorizePacket(it.id, category) }
                recategorizeTarget = null
            },
        )
    }

    deleteScanRequest?.let { request ->
        ConfirmDeleteDialog(
            title = if (request.raw) "Remove raw packet?" else "Remove from scan list?",
            label = request.packet.label,
            hex = request.packet.hex,
            onDismiss = { deleteScanRequest = null },
            onConfirm = {
                if (request.raw) {
                    ServiceState.removeRawLive(request.packet.timestampMs, request.packet.hex)
                } else {
                    ServiceState.removeLive(request.packet.dedupeKey)
                }
                deleteScanRequest = null
            },
        )
    }

    actionTarget?.let { (pkt, raw) ->
        val colors = MagicClassifier.classify(pkt.hex)?.colors
        PacketActionSheet(
            title = pkt.label,
            hex = pkt.hex,
            subtitle = "${pkt.category.name} · RSSI ${pkt.rssi}",
            colors = colors,
            actions = listOf(
                PacketAction("Transmit") { MagicMakerForegroundService.transmit(ctx, pkt.hex, pkt.label); actionTarget = null },
                PacketAction("Load in Lab") { onLoadInLab(pkt.hex, pkt.label); actionTarget = null },
                PacketAction("Add to TX library") { app.store.saveCustomPreset(pkt.label, pkt.hex); actionTarget = null },
                PacketAction("Recategorize") { recategorizeTarget = pkt.hex to pkt.label; actionTarget = null },
                PacketAction("Remove", destructive = true) { deleteScanRequest = ScanDeleteRequest(pkt, raw = raw); actionTarget = null },
            ),
            onDismiss = { actionTarget = null },
        )
    }
}

@Composable
private fun ScanPacketList(
    packets: List<ServiceState.LivePacket>,
    wide: Boolean,
    row: @Composable (ServiceState.LivePacket) -> Unit,
) {
    if (wide) {
        LazyVerticalGrid(
            columns = GridCells.Fixed(2),
            contentPadding = PaddingValues(horizontal = AppDimens.pad),
            horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
        ) {
            items(packets, key = { "${it.timestampMs}-${it.hex}" }) { pkt -> row(pkt) }
        }
    } else {
        LazyColumn(contentPadding = PaddingValues(horizontal = AppDimens.pad)) {
            items(packets, key = { "${it.timestampMs}-${it.hex}" }) { pkt -> row(pkt) }
        }
    }
}

@Composable
internal fun CategoryPickerDialog(
    label: String,
    onDismiss: () -> Unit,
    onPick: (MagicCategory) -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Recategorize", style = techLabel()) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                Text(label, style = techLabel(), color = AppColors.TextDim)
                MagicCategory.entries.forEach { cat ->
                    TextButton({ onPick(cat) }, modifier = Modifier.fillMaxWidth()) {
                        Text(cat.name, style = techLabel())
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onDismiss) { Text("CANCEL", style = techLabel()) }
        },
    )
}

@Composable
internal fun RenameDialog(
    currentLabel: String,
    onDismiss: () -> Unit,
    onConfirm: (String) -> Unit,
    title: String = "Rename packet",
) {
    var text by remember { mutableStateOf(currentLabel) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title, style = techLabel()) },
        text = {
            OutlinedTextField(
                value = text,
                onValueChange = { text = it },
                singleLine = true,
                textStyle = techLabel(),
                modifier = Modifier.fillMaxWidth(),
            )
        },
        confirmButton = {
            TextButton(
                onClick = { onConfirm(text) },
                enabled = text.isNotBlank(),
            ) { Text("SAVE", style = techLabel()) }
        },
        dismissButton = {
            TextButton(onDismiss) { Text("CANCEL", style = techLabel()) }
        },
    )
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun WandTab(
    app: MagicMakerApp,
    storeRevision: Int,
    starlightLoopEnabled: Boolean,
    starlightLoopPacketId: Long,
    starlightIntervalMs: Long,
    wandDisplayColorIndex: Int,
    running: Boolean,
) {
    val ctx = LocalContext.current
    val storeRev = storeRevision
    // Two separate wand libraries: the learned Starlight colors, and the generated New Wand
    // code range. A toggle picks which one drives the carousel + loop.
    var showNewWand by remember { mutableStateOf(false) }
    val prefs = remember { ctx.getSharedPreferences("magicmaker", Context.MODE_PRIVATE) }
    var newWandNames by remember { mutableStateOf(loadNewWandNames(prefs)) }
    var renameTarget by remember { mutableStateOf<MagicPacket?>(null) }
    var renameText by remember { mutableStateOf("") }
    var quickLabel by remember { mutableStateOf(prefs.getString("wand_quick_label", "OFF") ?: "OFF") }
    var quickHex by remember { mutableStateOf(prefs.getString("wand_quick_hex", DEFAULT_WAND_QUICK_HEX) ?: DEFAULT_WAND_QUICK_HEX) }
    var editQuick by remember { mutableStateOf(false) }
    val learned = remember(storeRev, showNewWand) {
        if (showNewWand) {
            app.store.newWandPackets()
        } else {
            // Starlight: one entry per colour, its most recently learned code, and no New Wand
            // codes (StarlightColors.wandColors, the rule the iPhone uses too).
            StarlightColors.wandColors(app.store.learnedStarlightPackets())
        }
    }

    /** Starlight: the list's entry of the colour learned code [id] is listed as (the loop, or an
     *  earlier pick, may be on an older code of a colour the list shows by its newest code);
     *  [id] itself when the list has it or it is no learned Starlight code. */
    fun listEntryId(id: Long): Long {
        if (id < 0 || showNewWand || learned.any { it.id == id }) return id
        val packet: MagicPacket = app.store.findLearnedStarlight(id) ?: return id
        if (StarlightColors.isNewWandHex(packet.hex)) return id
        val key: String = StarlightColors.wandColorKey(packet.hex)
        return learned.firstOrNull { StarlightColors.wandColorKey(it.hex) == key }?.id ?: id
    }

    var loopOn by remember(starlightLoopEnabled) { mutableStateOf(starlightLoopEnabled) }
    var selectedId by remember(starlightLoopPacketId, learned.size) {
        mutableLongStateOf(
            when {
                starlightLoopPacketId >= 0 -> listEntryId(starlightLoopPacketId)
                learned.isNotEmpty() -> learned.first().id
                else -> -1L
            },
        )
    }
    var intervalSec by remember { mutableFloatStateOf(starlightIntervalMs / 1000f) }
    var clearLibConfirm by remember { mutableStateOf(false) }
    var deleteColorTarget by remember { mutableStateOf<MagicPacket?>(null) }
    val selected = learned.firstOrNull { it.id == selectedId }

    LaunchedEffect(starlightIntervalMs) {
        intervalSec = starlightIntervalMs / 1000f
    }

    LaunchedEffect(learned) {
        if (selectedId >= 0 && learned.none { it.id == selectedId }) {
            val sameColor: Long = listEntryId(selectedId)
            selectedId = if (learned.any { it.id == sameColor }) sameColor else learned.firstOrNull()?.id ?: -1L
        }
    }

    /** Deletes the colour: every learned code the list shows as it (the rest of the library
     *  stays). A wand loop sending one of them moves on to the list's first colour, or stops when
     *  none is left — as the iPhone does. */
    fun deleteColor(packet: MagicPacket) {
        val key: String = StarlightColors.wandColorKey(packet.hex)
        val ids: MutableSet<Long> = StarlightColors.wandColorGroup(app.store.learnedStarlightPackets(), key)
            .map { it.id }
            .toMutableSet()
        ids.add(packet.id)
        for (id in ids) app.store.deleteLearnedColor(id)
        if ((starlightLoopEnabled || loopOn) && starlightLoopPacketId in ids) {
            val next: MagicPacket? = StarlightColors.wandColors(app.store.learnedStarlightPackets()).firstOrNull()
            if (next != null) {
                MagicMakerForegroundService.setStarlightLoop(ctx, enabled = true, packetId = next.id)
            } else {
                loopOn = false
                MagicMakerForegroundService.setStarlightLoop(ctx, enabled = false, packetId = -1L)
            }
        }
    }

    fun transmitColor(packet: MagicPacket) {
        selectedId = packet.id
        if (loopOn) {
            MagicMakerForegroundService.setStarlightLoop(
                ctx, enabled = true, packetId = packet.id, intervalMs = (intervalSec * 1000).toLong(),
            )
        } else {
            MagicMakerForegroundService.transmit(ctx, packet.hex, packet.label)
        }
    }

    Column(Modifier.fillMaxSize()) {
        if (showNewWand) {
            // New Wand is a long code range — a scrollable list (keyed by the last 2 bytes)
            // is far more usable than the Starlight wand image.
            NewWandList(
                packets = learned,
                selectedId = selectedId,
                names = newWandNames,
                onSelect = { transmitColor(it) },
                onLongPress = { pkt ->
                    renameText = newWandNames[pkt.hex.uppercase()] ?: pkt.colors
                    renameTarget = pkt
                },
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
        } else {
            StarlightWandView(
                colors = learned,
                displayColorIndex = wandDisplayColorIndex,
                onTransmit = { transmitColor(it) },
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
                onDelete = { deleteColorTarget = it },
            )
        }
        Column(Modifier.padding(AppDimens.pad), verticalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                listOf(false to "STARLIGHT", true to "NEW WAND").forEach { (isNew, name) ->
                    OutlinedButton(
                        onClick = { showNewWand = isNew },
                        modifier = Modifier.weight(1f).height(30.dp),
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                    ) {
                        Text(
                            name,
                            style = techLabel(),
                            color = if (showNewWand == isNew) AppColors.Cyan else AppColors.TextDim,
                        )
                    }
                }
            }
            // Programmable quick button (defaults to the New Wand "Off" code). Tap sends it;
            // long-press reprograms its label + code. Shown for both wand modes.
            Box(
                Modifier
                    .fillMaxWidth()
                    .height(34.dp)
                    .clip(RoundedCornerShape(6.dp))
                    .border(0.5.dp, AppColors.PanelLine, RoundedCornerShape(6.dp))
                    .combinedClickable(
                        onClick = { MagicMakerForegroundService.transmit(ctx, quickHex, quickLabel) },
                        onLongClick = { editQuick = true },
                    ),
                contentAlignment = Alignment.Center,
            ) {
                Text(quickLabel.uppercase(), style = techLabel(), color = AppColors.TextPrimary)
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("LOOP", Modifier.weight(1f), style = techHeader())
                Switch(
                    loopOn,
                    {
                        loopOn = it
                        if (it && !running) MagicMakerForegroundService.start(ctx)
                        if (selectedId >= 0) {
                            MagicMakerForegroundService.setStarlightLoop(
                                ctx, enabled = it, packetId = selectedId, intervalMs = (intervalSec * 1000).toLong(),
                            )
                        }
                    },
                    enabled = selectedId >= 0,
                    modifier = Modifier.height(32.dp),
                )
            }
            SettingSlider(
                committedValue = intervalSec,
                label = { displaySec ->
                    Text(
                        if (selected != null) "${"%.1f".format(displaySec)}S | ${selected.label.uppercase()}"
                        else "NO WAND LIBRARY",
                        style = techLabel(),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                onCommit = { sec ->
                    intervalSec = sec
                    if (loopOn && selectedId >= 0) {
                        MagicMakerForegroundService.setStarlightLoop(
                            ctx, enabled = true, packetId = selectedId, intervalMs = (sec * 1000).toLong(),
                        )
                    }
                },
                valueRange = 0.5f..30f,
                steps = 59,
            )
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Text("LIB ${learned.size}", style = techLabel(), color = AppColors.TextDim)
                // New Wand is a generated range — nothing to clear. Only Starlight is learned.
                if (!showNewWand && learned.isNotEmpty()) {
                    TextButton(
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                        onClick = { clearLibConfirm = true },
                    ) { Text("CLR LIB", style = techLabel(), color = AppColors.Amber) }
                }
            }
        }
    }

    if (clearLibConfirm) {
        ConfirmDeleteDialog(
            title = "Clear wand library?",
            label = "Remove all ${learned.size} learned colors",
            onDismiss = { clearLibConfirm = false },
            onConfirm = {
                app.store.clearLearnedStarlight()
                selectedId = -1L
                if (loopOn) {
                    loopOn = false
                    MagicMakerForegroundService.setStarlightLoop(ctx, enabled = false)
                }
                clearLibConfirm = false
            },
        )
    }

    // One colour row: names how many learned codes go with it before deleting any.
    deleteColorTarget?.let { target ->
        val key: String = StarlightColors.wandColorKey(target.hex)
        val count: Int = maxOf(StarlightColors.wandColorGroup(app.store.learnedStarlightPackets(), key).size, 1)
        ConfirmDeleteDialog(
            title = "Delete wand color?",
            label = StarlightColors.wandDeleteLabel(key, count),
            onDismiss = { deleteColorTarget = null },
            onConfirm = {
                deleteColor(target)
                deleteColorTarget = null
            },
        )
    }

    renameTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { renameTarget = null },
            title = { Text("RENAME CODE", style = techHeader()) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(target.hex.uppercase(), style = techLabel(), color = AppColors.TextDim)
                    OutlinedTextField(
                        value = renameText,
                        onValueChange = { renameText = it },
                        singleLine = true,
                        placeholder = { Text("Name", style = techLabel()) },
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    newWandNames = app.store.setNewWandName(target.hex, renameText)
                    renameTarget = null
                }) { Text("SAVE", style = techLabel(), color = AppColors.Cyan) }
            },
            dismissButton = {
                TextButton(onClick = { renameTarget = null }) {
                    Text("CANCEL", style = techLabel(), color = AppColors.TextDim)
                }
            },
        )
    }

    if (editQuick) {
        var lbl by remember { mutableStateOf(quickLabel) }
        var hx by remember { mutableStateOf(quickHex) }
        AlertDialog(
            onDismissRequest = { editQuick = false },
            title = { Text("QUICK BUTTON", style = techHeader()) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    OutlinedTextField(
                        value = lbl,
                        onValueChange = { lbl = it },
                        singleLine = true,
                        placeholder = { Text("Label", style = techLabel()) },
                    )
                    OutlinedTextField(
                        value = hx,
                        onValueChange = { hx = it },
                        singleLine = true,
                        placeholder = { Text("Hex (8301...)", style = techLabel()) },
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val newLabel = lbl.trim().ifEmpty { "OFF" }
                    val newHex = HexUtils.canonicalHex(hx)
                    prefs.edit()
                        .putString("wand_quick_label", newLabel)
                        .putString("wand_quick_hex", newHex)
                        .apply()
                    quickLabel = newLabel
                    quickHex = newHex
                    editQuick = false
                }) { Text("SAVE", style = techLabel(), color = AppColors.Cyan) }
            },
            dismissButton = {
                TextButton(onClick = { editQuick = false }) {
                    Text("CANCEL", style = techLabel(), color = AppColors.TextDim)
                }
            },
        )
    }
}

// Default for the programmable wand quick button: the New Wand "Off" code (tail 6F1D).
internal const val DEFAULT_WAND_QUICK_HEX = "8301CF0B00C020224EAC7807866F1D"
// New Wand codes share a signature (StarlightColors.NEW_WAND_SIGNATURE) — used to keep them out
// of the Starlight list.
internal fun isNewWandHex(hex: String) = StarlightColors.isNewWandHex(hex)

internal fun loadNewWandNames(prefs: SharedPreferences): Map<String, String> {
    val raw = prefs.getString("newwand_names", null) ?: return emptyMap()
    return runCatching {
        val o = JSONObject(raw)
        buildMap { o.keys().forEach { k -> put(k, o.getString(k)) } }
    }.getOrDefault(emptyMap())
}

internal fun saveNewWandName(prefs: SharedPreferences, hex: String, name: String): Map<String, String> {
    val current = loadNewWandNames(prefs).toMutableMap()
    val key = hex.uppercase()
    val trimmed = name.trim()
    if (trimmed.isEmpty()) current.remove(key) else current[key] = trimmed
    val o = JSONObject()
    current.forEach { (k, v) -> o.put(k, v) }
    prefs.edit().putString("newwand_names", o.toString()).apply()
    return current
}

/** Scrollable New Wand code list, each row keyed by its last 2 bytes. Tap sends; long-press renames. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun NewWandList(
    packets: List<MagicPacket>,
    selectedId: Long,
    names: Map<String, String>,
    onSelect: (MagicPacket) -> Unit,
    onLongPress: (MagicPacket) -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(modifier) {
        Text(
            "NEW WAND · ${packets.size} CODES · TAP SENDS · HOLD RENAMES",
            style = techLabel(),
            color = AppColors.TextDim,
            modifier = Modifier.padding(horizontal = AppDimens.pad, vertical = 4.dp),
        )
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = AppDimens.pad)) {
            items(packets, key = { it.id }) { pkt ->
                val isSel = pkt.id == selectedId
                val custom = names[pkt.hex.uppercase()]
                Row(
                    Modifier
                        .fillMaxWidth()
                        .combinedClickable(
                            onClick = { onSelect(pkt) },
                            onLongClick = { onLongPress(pkt) },
                        )
                        .padding(vertical = 8.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        pkt.hex.uppercase().takeLast(4),
                        style = techHeader(),
                        color = if (isSel) AppColors.Cyan else AppColors.CyanDim,
                    )
                    Text(
                        (custom ?: pkt.colors).uppercase(),
                        style = techLabel(),
                        color = if (isSel) AppColors.Cyan else AppColors.TextDim,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
            }
        }
    }
}

// The TX tab is in TxScreen.kt.

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AutoTab(app: MagicMakerApp, state: ServiceState.UiState) {
    val ctx = LocalContext.current
    var auto by remember(state.autoEnabled) { mutableStateOf(state.autoEnabled) }
    var ruleName by remember { mutableStateOf("My rule") }
    var triggerId by remember { mutableStateOf(PacketPatterns.systemTriggers[2].id) }
    var pickResponseId by remember { mutableStateOf(PacketPatterns.systemResponses[1].id) }
    var responseStack by remember { mutableStateOf(listOf<String>()) }
    val storeRev = state.storeRevision
    val learned = remember(storeRev) { app.store.allLearnedPackets }
    val userPresets = remember(storeRev) { app.store.customPresets }
    val triggers = remember(storeRev) { PacketPatterns.buildTriggerOptions(userPresets, learned) }
    val responses = remember(storeRev) { PacketPatterns.buildResponseOptions(userPresets, learned) }
    val autoRules = remember(storeRev) { app.store.autoRules }

    LazyColumn(
        contentPadding = PaddingValues(AppDimens.pad),
        verticalArrangement = Arrangement.spacedBy(AppDimens.gap),
    ) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("AUTO-RESPONSE", style = techHeader())
                    Text("TRIGGER → STACKED TX", style = techLabel(), color = AppColors.TextDim)
                }
                Switch(
                    auto,
                    {
                        auto = it
                        MagicMakerForegroundService.send(ctx, MagicMakerForegroundService.ACTION_SET_AUTO) {
                            putExtra(MagicMakerForegroundService.EXTRA_AUTO, it)
                        }
                    },
                    modifier = Modifier.height(32.dp),
                )
            }
        }
        item {
            OutlinedTextField(
                value = ruleName,
                onValueChange = { ruleName = it },
                label = { Text("Rule name", style = MaterialTheme.typography.labelSmall) },
                modifier = Modifier.fillMaxWidth(),
                singleLine = true,
                textStyle = MaterialTheme.typography.labelMedium,
            )
        }
        item {
            var triggerExpanded by remember { mutableStateOf(false) }
            ExposedDropdownMenuBox(triggerExpanded, { triggerExpanded = it }) {
                OutlinedTextField(
                    triggers.firstOrNull { it.id == triggerId }?.label ?: triggerId,
                    {},
                    readOnly = true,
                    label = { Text("When I hear", style = MaterialTheme.typography.labelSmall) },
                    textStyle = MaterialTheme.typography.labelMedium,
                    trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(triggerExpanded) },
                    modifier = Modifier.menuAnchor().fillMaxWidth(),
                )
                ExposedDropdownMenu(triggerExpanded, { triggerExpanded = false }) {
                    // Built from the whole library, so this can be thousands of rows. forEach
                    // composes every one of them the instant the menu opens; LazyColumn only
                    // composes what's on screen.
                    LazyColumn(Modifier.heightIn(max = 320.dp)) {
                        items(triggers) { opt ->
                            DropdownMenuItem(
                                text = { Text(opt.label, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                                onClick = { triggerId = opt.id; triggerExpanded = false },
                            )
                        }
                    }
                }
            }
        }
        item {
            var responseExpanded by remember { mutableStateOf(false) }
            ExposedDropdownMenuBox(responseExpanded, { responseExpanded = it }) {
                OutlinedTextField(
                    responses.firstOrNull { it.id == pickResponseId }?.label ?: pickResponseId,
                    {},
                    readOnly = true,
                    label = { Text("Add response to stack", style = MaterialTheme.typography.labelSmall) },
                    textStyle = MaterialTheme.typography.labelMedium,
                    trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(responseExpanded) },
                    modifier = Modifier.menuAnchor().fillMaxWidth(),
                )
                ExposedDropdownMenu(responseExpanded, { responseExpanded = false }) {
                    // Same as the trigger menu above: lazy, or opening it stalls the UI thread.
                    LazyColumn(Modifier.heightIn(max = 320.dp)) {
                        items(responses) { opt ->
                            DropdownMenuItem(
                                text = { Text(opt.label, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                                onClick = {
                                    pickResponseId = opt.id
                                    if (opt.id !in responseStack) responseStack = responseStack + opt.id
                                    responseExpanded = false
                                },
                            )
                        }
                    }
                }
            }
        }
        if (responseStack.isNotEmpty()) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text("Stack (${responseStack.size})", style = MaterialTheme.typography.labelSmall)
                    responseStack.forEachIndexed { index, id ->
                        val label = responses.firstOrNull { it.id == id }?.label ?: id
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                "${index + 1}. $label",
                                style = MaterialTheme.typography.labelSmall,
                                modifier = Modifier.weight(1f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            IconButton(
                                onClick = { responseStack = responseStack.filterIndexed { i, _ -> i != index } },
                                modifier = Modifier.size(24.dp),
                            ) {
                                Icon(Icons.Default.Close, contentDescription = "Remove", modifier = Modifier.size(14.dp))
                            }
                        }
                    }
                }
            }
        }
        item {
            Button(
                enabled = responseStack.isNotEmpty(),
                onClick = {
                    val hexes = responseStack.mapNotNull { id ->
                        responses.firstOrNull { it.id == id }?.defaultHex?.takeIf { it.isNotEmpty() }
                    }
                    app.store.addAutoRule(ruleName, triggerId, responseStack, hexes)
                    responseStack = emptyList()
                },
            ) { Text("Add rule") }
        }
        item {
                    Text("Rules (${autoRules.size})", style = techHeader())
        }
        if (autoRules.isEmpty()) {
            item {
                Text("NO RULES — CONFIGURE STACK ABOVE", style = techLabel(), color = AppColors.TextDim)
            }
        }
        items(autoRules, key = { it.id }) { rule ->
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                // What the rule answers with, playing (its first response the band can play).
                val faceHex: String = rule.responseHexes.firstOrNull().orEmpty()
                if (rememberPacketPlays(faceHex)) PacketRowFace(faceHex, modifier = Modifier.padding(end = 6.dp))
                Column(Modifier.weight(1f)) {
                    Text(rule.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelMedium)
                    val stackSize = rule.responseHexes.size.coerceAtLeast(1)
                    Text(
                        "${rule.triggerPatternId} → $stackSize pkt${if (stackSize == 1) "" else "s"}",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Switch(rule.enabled, { app.store.setAutoRuleEnabled(rule.id, it) }, modifier = Modifier.height(32.dp))
                IconButton(onClick = { app.store.deleteAutoRule(rule.id) }, modifier = Modifier.size(32.dp)) {
                    Icon(Icons.Default.Delete, contentDescription = "Delete", modifier = Modifier.size(16.dp))
                }
            }
        }
    }
}

@Composable
private fun GattRelayPanel(state: ServiceState.UiState, bleGranted: Boolean) {
    if (!bleGranted) {
        Text("Bluetooth permissions required for GATT remote.", style = techLabel(), color = AppColors.Amber)
    } else if (!state.running) {
        Text("Service not running — grant permissions and reopen app.", style = techLabel(), color = AppColors.Amber)
    }
    Text("ADV TAG: ${RelayProtocol.RELAY_TAG} (phone name unchanged)", style = techLabel(), color = AppColors.CyanDim)
    Text(
        if (state.relayLinked) "LINK: IPHONE CONNECTED (remote active)" else "LINK: GATT LISTENING (local OK)",
        style = techLabel(),
        color = if (state.relayLinked) AppColors.Cyan else AppColors.TextDim,
    )
    if (state.status.isNotEmpty()) {
        Text("STATUS: ${state.status}", style = techLabel(), color = AppColors.TextDim)
    }
    Text("Local scan/TX/wand keep working — iPhone connects as remote.", style = techLabel(), color = AppColors.TextDim)
}

@Composable
internal fun RelayTab(state: ServiceState.UiState, bleGranted: Boolean, wifiGranted: Boolean, onRequestWifiPerm: () -> Unit) {
    val ctx = LocalContext.current
    Column(Modifier.padding(AppDimens.pad), verticalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
        SyncDevicesCard()
        Text("RELAY / REMOTE", style = techHeader())
        Text(
            "Standalone is the default: this phone works on its own and no iPhone can link to it. " +
                "Pick BLE GATT to let your iPhone use this phone (it is also the sync link). WiFi adds the hotspot.",
            style = techLabel(),
            color = AppColors.TextDim,
        )
        RelayControlMode.entries.forEach { mode ->
            FilterChip(
                selected = state.relayMode == mode,
                onClick = {
                    ctx.getSharedPreferences("magicmaker", Context.MODE_PRIVATE)
                        .edit().putString("relay_mode", mode.name).apply()
                    MagicMakerForegroundService.send(ctx, MagicMakerForegroundService.ACTION_SET_RELAY) {
                        putExtra(MagicMakerForegroundService.EXTRA_RELAY_MODE, mode.name)
                    }
                },
                label = {
                    Text(
                        when (mode) {
                            RelayControlMode.STANDALONE -> "STANDALONE"
                            RelayControlMode.WIFI_HOTSPOT -> "WIFI / IPHONE"
                            RelayControlMode.BLE_GATT -> "BLE GATT / IPHONE"
                        },
                        style = techLabel(),
                    )
                },
            )
        }
        when (state.relayMode) {
            RelayControlMode.STANDALONE -> Text(
                "STANDALONE - not advertising. iPhones cannot see or link to this phone. " +
                    "Scan, TX and wand work as usual. The phone's Bluetooth name is never changed.",
                style = techLabel(),
                color = AppColors.TextDim,
            )
            RelayControlMode.BLE_GATT -> GattRelayPanel(state, bleGranted)
            RelayControlMode.WIFI_HOTSPOT -> {
                if (!wifiGranted) {
                    Text("NEARBY DEVICES permission required for WiFi hotspot.", style = techLabel(), color = AppColors.Amber)
                    OutlinedButton(onClick = onRequestWifiPerm) {
                        Text("GRANT NEARBY", style = techLabel())
                    }
                }
                if (state.hotspotSsid.isNotEmpty()) {
                    Text("SSID: ${state.hotspotSsid}", style = techLabel(), color = AppColors.Cyan)
                    if (state.hotspotPassword.isNotEmpty()) {
                        Text("PASS: ${state.hotspotPassword}", style = techLabel(), color = AppColors.Amber)
                    }
                    Text("GW: ${state.relayIp}:${state.httpPort}", style = techLabel(), color = AppColors.CyanDim)
                    val pairingJson = RelayPairingPayload.json(
                        ssid = state.hotspotSsid,
                        password = state.hotspotPassword,
                        gatewayIp = state.relayIp,
                        httpPort = state.httpPort,
                    ).toString()
                    Text("SCAN WITH IPHONE REMOTE", style = techHeader(), color = AppColors.Cyan)
                    RelayQrImage(content = pairingJson)
                    Text("Or join WiFi manually, then open iPhone LINK tab.", style = techLabel(), color = AppColors.TextDim)
                } else {
                    Text("Expected AP: MagicMaker / magic123", style = techLabel(), color = AppColors.TextDim)
                }
                Text("POST /control  POST /transmit  GET /status  GET /live", style = techLabel(), color = AppColors.TextDim)
                GattRelayPanel(state, bleGranted)
            }
        }
        OutlinedButton({
            ctx.startActivity(BatteryOptimization.requestIgnoreIntent(ctx))
        }) { Text("BATTERY OPT-OUT", style = techLabel()) }
    }
}
