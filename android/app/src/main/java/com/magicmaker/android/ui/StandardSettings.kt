package com.magicmaker.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.core.BandDisplayMode
import com.magicmaker.android.core.MapHeatMetric
import com.magicmaker.android.core.MapHeatRadius
import com.magicmaker.android.core.MapPrefs
import com.magicmaker.android.core.PacketBuilder
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.service.ServiceState
import com.magicmaker.android.ui.vfd.VFDSettings
import com.magicmaker.android.ui.vfd.VFDTheme

// SETTINGS in the Standard theme: the sections the iPhone's settings have and Android lacked
// (STORY THEME, BAND DISPLAY, MAP, KEEP BAND AWAKE with its explanation, the app's version), as
// one page next to the settings that were already there (theme, band preview, transmission,
// cloud). Each section is its own public composable, so it can be placed inside another page.
// iOS: SettingsScreen.swift (SettingsAppearanceSection, SettingsMapSection, keepAwakeRow).

@Composable
private fun SettingsSwitchRow(text: String, on: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(text, Modifier.weight(1f), style = techLabel(), color = if (on) AppColors.Cyan else AppColors.TextDim)
        Switch(on, onChange, modifier = Modifier.height(28.dp))
    }
}

/** A row of equal choices, the chosen one lit (a segmented picker). */
@Composable
private fun <T> SettingsChoiceRow(options: List<Pair<T, String>>, current: T, onPick: (T) -> Unit) {
    val shape = RoundedCornerShape(AppColors.Radius)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        options.forEach { (value, label) ->
            val on: Boolean = value == current
            Box(
                Modifier.weight(1f).height(30.dp).clip(shape)
                    .background(if (on) AppColors.Cyan.copy(alpha = 0.14f) else AppColors.Panel.copy(alpha = 0.5f))
                    .border(0.5.dp, if (on) AppColors.Cyan else AppColors.PanelLine, shape)
                    .clickable { onPick(value) },
                contentAlignment = Alignment.Center,
            ) {
                Text(label, style = techLabel(), color = if (on) AppColors.Cyan else AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/**
 * STORY THEME: the colours and shapes of the standard screens (the VFD theme is separate). The
 * choice is saved and every screen redraws in it at once.
 */
@Composable
fun StorySkinSettingsSection() {
    val ctx = LocalContext.current
    var open by remember { mutableStateOf(false) }
    val skin: MMSkin = MMSkinState.skin
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text("STORY THEME", style = techHeader())
        Box {
            Row(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(AppColors.Radius)).background(AppColors.Panel)
                    .border(1.dp, AppColors.PanelLine, RoundedCornerShape(AppColors.Radius))
                    .clickable { open = true }.padding(horizontal = 8.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SkinSwatches(skin)
                Spacer(Modifier.width(8.dp))
                Text(skin.label, Modifier.weight(1f), style = techLabel(), color = AppColors.TextPrimary)
                Text("CHANGE", style = techLabel(), color = AppColors.Cyan)
            }
            DropdownMenu(expanded = open, onDismissRequest = { open = false }, modifier = Modifier.background(AppColors.Panel)) {
                MMSkin.entries.forEach { option ->
                    DropdownMenuItem(
                        text = {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                SkinSwatches(option)
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    option.label + (if (option == skin) " ✓" else ""), style = techLabel(),
                                    color = if (option == skin) AppColors.Cyan else AppColors.TextPrimary,
                                )
                            }
                        },
                        onClick = {
                            open = false
                            MMSkinState.select(ctx, option)
                        },
                    )
                }
            }
        }
        Text(
            "THE COLOURS AND SHAPES OF THE STANDARD SCREENS. CLASSIC IS THE ORIGINAL LOOK. THE VFD THEME IS NOT AFFECTED.",
            style = techLabel(), color = AppColors.TextDim,
        )
    }
}

/** Three dots of a skin's own colours: its background, its accent and its second colour. */
@Composable
private fun SkinSwatches(skin: MMSkin) {
    Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        listOf(skin.palette.navy, skin.palette.cyan, skin.palette.amber).forEach { color ->
            Box(Modifier.size(12.dp).clip(CircleShape).background(color).border(0.5.dp, AppColors.PanelLine, CircleShape))
        }
    }
}

/**
 * BAND DISPLAY: how every band face is drawn, in both themes — the dot-matrix band or the smooth
 * band. Until one is picked it shows what this theme drew before the setting.
 */
@Composable
fun BandDisplaySettingsSection() {
    val mode: BandDisplayMode = BandDisplayState.mode
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text("BAND DISPLAY", style = techHeader())
        SettingsChoiceRow(BandDisplayMode.values().map { it to it.label }, mode) { next -> BandDisplayState.set(next) }
        Text(
            "HOW EVERY BAND FACE IS DRAWN, IN BOTH THEMES: THE VFD DOT-MATRIX BAND (IN THE VFD THEME'S BAND PREVIEW STYLE) OR THE SMOOTH BAND.",
            style = techLabel(), color = AppColors.TextDim,
        )
    }
}

/**
 * MAP: the capture map's heatmap (the map is a section of DIAG): on / off, the pins, what the
 * heat stands for and how far one cell spreads. Both themes' maps follow these (MapPrefs).
 */
@Composable
fun MapSettingsSection() {
    val rev: Int = MapPrefsState.revision
    val heatOn: Boolean = remember(rev) { MapPrefs.heatOn }
    val pinsOn: Boolean = remember(rev) { MapPrefs.pinsOn }
    val heatBy: MapHeatMetric = remember(rev) { MapPrefs.heatBy }
    val radius: MapHeatRadius = remember(rev) { MapPrefs.heatRadius }
    val standardMap: Boolean = remember(rev) { MapPrefs.standardMap }
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text("MAP", style = techHeader())
        SettingsSwitchRow(if (heatOn) "HEATMAP: ON" else "HEATMAP: OFF", heatOn) { on ->
            MapPrefs.heatOn = on
            MapPrefsState.changed()
        }
        SettingsSwitchRow(if (pinsOn) "PINS: ON" else "PINS: OFF", pinsOn) { on ->
            MapPrefs.pinsOn = on
            MapPrefsState.changed()
        }
        Text("HEAT BY", style = techLabel(), color = AppColors.TextDim)
        SettingsChoiceRow(MapHeatMetric.values().map { it to it.label }, heatBy) { next ->
            MapPrefs.heatBy = next
            MapPrefsState.changed()
        }
        Text("RADIUS", style = techLabel(), color = AppColors.TextDim)
        SettingsChoiceRow(MapHeatRadius.values().map { it to it.label }, radius) { next ->
            MapPrefs.heatRadius = next
            MapPrefsState.changed()
        }
        SettingsSwitchRow(
            if (standardMap) "VFD MAP: STANDARD STREET MAP: ON" else "VFD MAP: STANDARD STREET MAP: OFF", standardMap,
        ) { on ->
            MapPrefs.standardMap = on
            MapPrefsState.changed()
        }
        Text(
            "The map is in DIAG. By packets: how many were heard at a spot. By signal: how strong the best one was.",
            style = techLabel(), color = AppColors.TextDim,
        )
    }
}

/** What the line under KEEP BAND AWAKE says (unit-tested). */
internal fun keepAwakeExplanation(active: Boolean, running: Boolean): String = when {
    active -> "STREAMING WAKE PINGS: THE BAND STAYS LISTENING BETWEEN SENDS. A SEND GOES OUT FOR THE COMMAND INTERVAL, THEN THE PINGS RESUME. THE LOOPS, THE SHOW AND THE PLAYLIST STOP WHILE IT IS ON."
    !running -> "OFF. TURNING IT ON STARTS THE SERVICE AND STREAMS WAKE PINGS SO THE BAND STAYS LISTENING BETWEEN SENDS."
    else -> "OFF. ON: STREAMS WAKE PINGS SO THE BAND STAYS LISTENING BETWEEN SENDS. SCANNING STAYS ON."
}

/** KEEP BAND AWAKE: always tappable, with a line that says what it does now. */
@Composable
fun KeepBandAwakeSettingsSection() {
    val ctx = LocalContext.current
    val svc by ServiceState.state.collectAsState()
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text("BAND", style = techHeader())
        SettingsSwitchRow(if (svc.keepAwakeActive) "KEEP BAND AWAKE: ON" else "KEEP BAND AWAKE: OFF", svc.keepAwakeActive) { on ->
            if (on && !svc.running) MagicMakerForegroundService.start(ctx)
            MagicMakerForegroundService.setKeepAwake(ctx, on, PacketBuilder.WAKEUP_PING)
        }
        Text(keepAwakeExplanation(svc.keepAwakeActive, svc.running), style = techLabel(), color = AppColors.TextDim)
    }
}

/** "MAGICMAKER 1.3.0 (66)". */
@Composable
fun AppVersionLine() {
    val ctx = LocalContext.current
    val text: String = remember {
        runCatching {
            val info = ctx.packageManager.getPackageInfo(ctx.packageName, 0)
            @Suppress("DEPRECATION")
            "MAGICMAKER ${info.versionName} (${info.versionCode})"
        }.getOrDefault("MAGICMAKER")
    }
    Text(text, style = techLabel(), color = AppColors.TextDim)
}

/** The page of sections this file adds. */
@Composable
fun LookSettingsPage(modifier: Modifier = Modifier) {
    val ctx = LocalContext.current
    val vfd = remember { VFDSettings.shared(ctx) }
    Column(
        modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(AppDimens.pad),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        // The story theme belongs to the standard screens.
        if (vfd.theme == VFDTheme.standard) StorySkinSettingsSection()
        BandDisplaySettingsSection()
        MapSettingsSection()
        KeepBandAwakeSettingsSection()
        AppVersionLine()
    }
}

/**
 * The SETTINGS tab of the Standard theme: two pages under a fixed chooser. LOOK · MAP · BAND is
 * [LookSettingsPage]; THEME · TX · CLOUD is the settings page that was already there.
 */
@Composable
fun StandardSettingsScreen(app: MagicMakerApp, storeRev: Int) {
    var page by rememberSaveable { mutableStateOf(0) }
    Column(Modifier.fillMaxSize()) {
        Box(Modifier.padding(horizontal = AppDimens.pad, vertical = 4.dp)) {
            SettingsChoiceRow(listOf(0 to "LOOK · MAP · BAND", 1 to "THEME · TX · CLOUD"), page) { page = it }
        }
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        if (page == 0) LookSettingsPage(Modifier.weight(1f)) else Box(Modifier.weight(1f)) { SettingsTabScreen(app, storeRev) }
    }
}
