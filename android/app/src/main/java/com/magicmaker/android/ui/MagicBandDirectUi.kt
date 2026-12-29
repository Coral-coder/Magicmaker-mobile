package com.magicmaker.android.ui

import androidx.compose.foundation.Canvas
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
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.magicmaker.android.ble.MagicBandDirectClient
import com.magicmaker.android.core.Animagictotl
import com.magicmaker.android.core.AnimagictotlFrame
import com.magicmaker.android.core.MagicBandDirectProtocol
import com.magicmaker.android.core.RGB8
import kotlinx.coroutines.delay

/**
 * Setup / Settings section for pairing and connecting directly to a retail MagicBand+ over BLE GATT
 * (AMA service 0xFE03). Used in both Standard Settings and the VFD Setup sheet.
 */
@Composable
fun MagicBandPairingSection() {
    val ctx = LocalContext.current
    val st by MagicBandDirectClient.state.collectAsState()

    LaunchedEffect(Unit) {
        MagicBandDirectClient.init(ctx)
    }

    val shape = RoundedCornerShape(AppColors.Radius)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("MAGICBAND+ DIRECT PAIR", style = techHeader())
        Text(
            "Pair directly with your MagicBand+ over Bluetooth (0xFE03) to unlock and set any color palette or custom LED sequence as the band's default.",
            style = techLabel(),
            color = AppColors.TextDim,
        )

        Column(
            Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(AppColors.Panel)
                .border(1.dp, if (st.isReady) AppColors.Cyan else AppColors.PanelLine, shape)
                .padding(8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("STATUS", style = techLabel(), color = AppColors.TextDim, modifier = Modifier.weight(1f))
                Text(
                    st.phase.label,
                    style = techLabel(),
                    color = when {
                        st.isReady -> AppColors.Cyan
                        st.isError -> Color(0xFFFF6655)
                        else -> AppColors.TextPrimary
                    },
                )
            }
            if (st.pairedName.isNotEmpty() || st.connectedName.isNotEmpty()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("BAND", style = techLabel(), color = AppColors.TextDim, modifier = Modifier.weight(1f))
                    Text(
                        st.connectedName.ifEmpty { st.pairedName },
                        style = techLabel(),
                        color = AppColors.TextPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            st.bandColors?.let { colors ->
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text("BAND COLORS", style = techLabel(), color = AppColors.TextDim, modifier = Modifier.weight(1f))
                    colors.forEach { rgb ->
                        Box(
                            Modifier
                                .size(14.dp)
                                .clip(CircleShape)
                                .background(rgb.toComposeColor())
                                .border(0.5.dp, AppColors.PanelLine, CircleShape),
                        )
                    }
                }
            }
            if (st.statusText.isNotEmpty()) {
                Text(
                    st.statusText,
                    style = techLabel(),
                    color = if (st.isError) Color(0xFFFF6655) else AppColors.CyanDim,
                )
            }

            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (st.phase == MagicBandDirectClient.Phase.SCANNING) {
                    OutlinedButton(
                        onClick = { MagicBandDirectClient.stopScan() },
                        modifier = Modifier.weight(1f),
                    ) { Text("STOP SCAN", style = techLabel()) }
                } else {
                    Button(
                        onClick = { MagicBandDirectClient.startScan(ctx) },
                        modifier = Modifier.weight(1f),
                    ) { Text("SCAN & PAIR", style = techLabel()) }
                }
                if (st.isReady) {
                    OutlinedButton(
                        onClick = { MagicBandDirectClient.disconnect() },
                        modifier = Modifier.weight(1f),
                    ) { Text("DISCONNECT", style = techLabel()) }
                } else if (st.hasSavedBand) {
                    OutlinedButton(
                        onClick = { MagicBandDirectClient.reconnectSaved(ctx) },
                        modifier = Modifier.weight(1f),
                    ) { Text("RECONNECT", style = techLabel()) }
                }
            }

            if (st.isReady) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    OutlinedButton(
                        onClick = {
                            val testFrames = MagicBandDirectProtocol.generateSequence(
                                MagicBandDirectProtocol.PALETTES.first(),
                                MagicBandDirectProtocol.SequenceStyle.SWIRL,
                            )
                            MagicBandDirectClient.previewSequence(testFrames, loopCount = 1, label = "Test Blink")
                        },
                        enabled = !st.busy,
                        modifier = Modifier.weight(1f),
                    ) { Text("TEST BLINK", style = techLabel()) }
                    OutlinedButton(
                        onClick = { MagicBandDirectClient.readPersonalizedColor() },
                        enabled = !st.busy,
                        modifier = Modifier.weight(1f),
                    ) { Text("READ COLORS", style = techLabel()) }
                }
            }

            if (st.hasSavedBand) {
                OutlinedButton(
                    onClick = { MagicBandDirectClient.forgetPaired(ctx) },
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("FORGET PAIRED BAND", style = techLabel(), color = AppColors.TextDim) }
            }
        }

        if (st.discovered.isNotEmpty()) {
            Text("NEARBY / BONDED BANDS (TAP TO PAIR)", style = techLabel(), color = AppColors.CyanDim)
            st.discovered.forEach { band ->
                val active: Boolean = band.address == st.connectedAddress && st.isReady
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(shape)
                        .background(if (active) AppColors.Cyan.copy(alpha = 0.14f) else AppColors.Panel)
                        .border(0.5.dp, if (active) AppColors.Cyan else AppColors.PanelLine, shape)
                        .clickable { MagicBandDirectClient.connect(ctx, band.address, band.name) }
                        .padding(horizontal = 8.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(band.name, style = techLabel(), color = AppColors.TextPrimary)
                        Text(
                            band.address + (if (band.bonded) " · BONDED" else "") + (if (band.rssi != 0) " · ${band.rssi} dBm" else ""),
                            style = techLabel(),
                            color = AppColors.TextDim,
                        )
                    }
                    Text(
                        if (active) "LINKED" else "PAIR",
                        style = techLabel(),
                        color = AppColors.Cyan,
                    )
                }
            }
        }

        Text(
            "Tip: Hold the button on the back of your MagicBand+ until it pulses blue before pairing for the first time.",
            style = techLabel(),
            color = AppColors.TextDim,
        )
    }
}

/** Full-screen sheet wrapper for VFD Setup -> [PAIR / SETUP BAND]. */
@Composable
fun MagicBandPairingSheet(onDismiss: () -> Unit) {
    val scroll = rememberScrollState()
    Surface(Modifier.fillMaxSize(), color = AppColors.Navy) {
        Column(Modifier.fillMaxSize().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("MAGICBAND+ PAIRING", style = techHeader(), modifier = Modifier.weight(1f))
                OutlinedButton(onClick = onDismiss) { Text("DONE", style = techLabel()) }
            }
            HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
            Column(Modifier.weight(1f).verticalScroll(scroll)) {
                MagicBandPairingSection()
            }
        }
    }
}

// MARK: - Separate Lab Buttons & Palette/Sequence Studio (does not alter existing Lab functions)

/**
 * Separate action bar placed in the Lab tab without touching existing Lab SEND / SAVE / TAG
 * behavior. Opens the Band Palette & Sequence Studio or directly previews/applies the current Lab
 * effect onto a paired MagicBand+.
 */
@Composable
fun LabBandPaletteButtons(labHex: String) {
    val ctx = LocalContext.current
    val st by MagicBandDirectClient.state.collectAsState()
    var studioOpen by remember { mutableStateOf(false) }
    var quickNote by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) { MagicBandDirectClient.init(ctx) }

    if (studioOpen) {
        BandPaletteStudioDialog(labHex = labHex, onDismiss = { studioOpen = false })
    }

    val shape = RoundedCornerShape(AppColors.Radius)
    Column(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(AppColors.Panel.copy(alpha = 0.7f))
            .border(0.5.dp, if (st.isReady) AppColors.Cyan else AppColors.PanelLine, shape)
            .padding(8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("PAIRED MAGICBAND+ PALETTES", style = techHeader(), modifier = Modifier.weight(1f))
            Text(
                if (st.isReady) st.connectedName.ifEmpty { "CONNECTED" } else "NOT PAIRED",
                style = techLabel(),
                color = if (st.isReady) AppColors.Cyan else AppColors.TextDim,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Button(
                onClick = { studioOpen = true },
                modifier = Modifier.weight(1f),
            ) { Text("PALETTE STUDIO", style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis) }
            OutlinedButton(
                onClick = {
                    if (!st.isReady) {
                        quickNote = "Pair a MagicBand+ in Settings first"
                    } else {
                        val frames = MagicBandDirectProtocol.framesFromLabHex(labHex)
                        if (frames == null || frames.isEmpty()) {
                            quickNote = "Current Lab packet has no E9 frames — open Palette Studio"
                        } else {
                            quickNote = "Playing Lab sequence on paired band..."
                            MagicBandDirectClient.previewSequence(frames, loopCount = 2, label = "Lab Effect")
                        }
                    }
                },
                enabled = !st.busy,
                modifier = Modifier.weight(1f),
            ) { Text("PLAY ON BAND", style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
        val msg: String = quickNote ?: st.statusText
        if (msg.isNotEmpty()) {
            Text(msg, style = techLabel(), color = if (st.isError) Color(0xFFFF6655) else AppColors.CyanDim)
        }
    }
}

/**
 * Modal studio for generating any MagicBand+ color palette & `animagictotl` LED sequence and
 * previewing or setting it as the default theme on a paired MagicBand+.
 */
@Composable
fun BandPaletteStudioDialog(labHex: String, onDismiss: () -> Unit) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        BandPaletteStudioContent(labHex = labHex, onDismiss = onDismiss)
    }
}

@Composable
fun BandPaletteStudioContent(labHex: String, onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val st by MagicBandDirectClient.state.collectAsState()
    LaunchedEffect(Unit) { MagicBandDirectClient.init(ctx) }

    var selectedPaletteId by remember { mutableStateOf(MagicBandDirectProtocol.PALETTES.first().id) }
    var useCustom by remember { mutableStateOf(false) }
    var customC1 by remember { mutableStateOf(RGB8(0, 220, 255)) }
    var customC2 by remember { mutableStateOf(RGB8(160, 40, 255)) }
    var customC3 by remember { mutableStateOf(RGB8(255, 200, 40)) }
    var editingSlot by remember { mutableIntStateOf(0) }
    var style by remember { mutableStateOf(MagicBandDirectProtocol.SequenceStyle.SWIRL) }
    var speedMs by remember { mutableIntStateOf(130) }
    var target by remember { mutableStateOf(MagicBandDirectProtocol.AssetTarget.DEFAULT_THEME) }
    var localNote by remember { mutableStateOf<String?>(null) }

    val activePalette: MagicBandDirectProtocol.ColorPalette = remember(
        selectedPaletteId, useCustom, customC1, customC2, customC3,
    ) {
        if (useCustom) {
            MagicBandDirectProtocol.ColorPalette("custom", "Custom Palette", "CUSTOM", customC1, customC2, customC3)
        } else {
            MagicBandDirectProtocol.PALETTES.firstOrNull { it.id == selectedPaletteId }
                ?: MagicBandDirectProtocol.PALETTES.first()
        }
    }

    val frames: List<AnimagictotlFrame> = remember(activePalette, style, speedMs, labHex) {
        MagicBandDirectProtocol.generateSequence(activePalette, style, speedMs, labHex)
    }
    val encodedBytes: Int = remember(frames) { Animagictotl.encode(frames).size }
    val scroll = rememberScrollState()
    val shape = RoundedCornerShape(AppColors.Radius)

    Surface(Modifier.fillMaxSize(), color = AppColors.Navy) {
        Column(Modifier.fillMaxSize().padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("BAND PALETTE & SEQUENCE STUDIO", style = techHeader())
                    Text(
                        if (st.isReady) "CONNECTED: ${st.connectedName}" else "NOT CONNECTED — PAIR IN SETTINGS",
                        style = techLabel(),
                        color = if (st.isReady) AppColors.Cyan else AppColors.TextDim,
                    )
                }
                OutlinedButton(onClick = onDismiss) { Text("DONE", style = techLabel()) }
            }

            // Live 5-LED animated preview of the generated animagictotl sequence
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(shape)
                    .background(AppColors.Panel)
                    .border(1.dp, AppColors.PanelLine, shape)
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                AnimagictotlPreviewFace(frames = frames, modifier = Modifier.size(76.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(activePalette.name.uppercase(), style = techHeader())
                    Text("${style.label} · ${frames.size} FRAMES · $encodedBytes / ${Animagictotl.MAX_CUSTOM_ASSET_BYTES} B", style = techLabel(), color = AppColors.CyanDim)
                    Text(style.note, style = techLabel(), color = AppColors.TextDim)
                }
            }

            // Separate action buttons for the paired MagicBand+
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                OutlinedButton(
                    onClick = {
                        if (!st.isReady) {
                            localNote = "Pair and connect your MagicBand+ in Settings first"
                        } else {
                            localNote = "Previewing ${activePalette.name} (${style.label})..."
                            MagicBandDirectClient.previewSequence(frames, loopCount = 2, label = activePalette.name)
                        }
                    },
                    enabled = !st.busy,
                    modifier = Modifier.weight(1f),
                ) { Text("PREVIEW BAND", style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis) }
                OutlinedButton(
                    onClick = {
                        if (!st.isReady) {
                            localNote = "Pair and connect your MagicBand+ in Settings first"
                        } else {
                            localNote = "Setting personalized RGB palette..."
                            MagicBandDirectClient.setPersonalizedColor(activePalette)
                        }
                    },
                    enabled = !st.busy,
                    modifier = Modifier.weight(1f),
                ) { Text("SET PALETTE", style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis) }
                Button(
                    onClick = {
                        if (!st.isReady) {
                            localNote = "Pair and connect your MagicBand+ in Settings first"
                        } else {
                            localNote = "Writing ${activePalette.name} to ${target.label}..."
                            MagicBandDirectClient.setDefaultTheme(activePalette, frames, target)
                        }
                    },
                    enabled = !st.busy,
                    modifier = Modifier.weight(1f),
                ) { Text("SET DEFAULT", style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }

            if (!st.isReady && st.hasSavedBand) {
                OutlinedButton(
                    onClick = { MagicBandDirectClient.reconnectSaved(ctx) },
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("RECONNECT TO ${st.pairedName.uppercase()}", style = techLabel()) }
            }

            val feedback: String = st.statusText.ifEmpty { localNote.orEmpty() }
            if (feedback.isNotEmpty()) {
                Text(feedback, style = techLabel(), color = if (st.isError) Color(0xFFFF6655) else AppColors.Cyan)
            }

            HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)

            Column(
                Modifier.weight(1f).verticalScroll(scroll),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // 1. Unlocked color palettes + Custom RGB toggle
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("COLOR PALETTES (ALL UNLOCKED)", style = techHeader(), modifier = Modifier.weight(1f))
                    OutlinedButton(onClick = { useCustom = !useCustom }) {
                        Text(if (useCustom) "PRESETS" else "CUSTOM RGB", style = techLabel())
                    }
                }

                if (useCustom) {
                    CustomRgbPaletteEditor(
                        c1 = customC1,
                        c2 = customC2,
                        c3 = customC3,
                        selectedSlot = editingSlot,
                        onSelectSlot = { editingSlot = it },
                        onUpdate = { idx, rgb ->
                            when (idx) {
                                0 -> customC1 = rgb
                                1 -> customC2 = rgb
                                else -> customC3 = rgb
                            }
                        },
                    )
                } else {
                    MagicBandDirectProtocol.PALETTES.chunked(2).forEach { pair ->
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            pair.forEach { pal ->
                                val picked: Boolean = !useCustom && pal.id == selectedPaletteId
                                Row(
                                    Modifier
                                        .weight(1f)
                                        .clip(shape)
                                        .background(if (picked) AppColors.Cyan.copy(alpha = 0.16f) else AppColors.Panel)
                                        .border(if (picked) 1.dp else 0.5.dp, if (picked) AppColors.Cyan else AppColors.PanelLine, shape)
                                        .clickable {
                                            useCustom = false
                                            selectedPaletteId = pal.id
                                            customC1 = pal.primary
                                            customC2 = pal.secondary
                                            customC3 = pal.accent
                                        }
                                        .padding(horizontal = 8.dp, vertical = 7.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    pal.colors.forEach { c ->
                                        Box(Modifier.size(10.dp).clip(CircleShape).background(c.toComposeColor()))
                                    }
                                    Spacer(Modifier.width(2.dp))
                                    Text(
                                        pal.name,
                                        style = techLabel(),
                                        color = if (picked) AppColors.Cyan else AppColors.TextPrimary,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                            if (pair.size == 1) Spacer(Modifier.weight(1f))
                        }
                    }
                }

                // 2. Sequence Style
                Text("SEQUENCE GENERATOR", style = techHeader())
                MagicBandDirectProtocol.SequenceStyle.entries.chunked(3).forEach { row ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        row.forEach { stOpt ->
                            val on: Boolean = style == stOpt
                            Box(
                                Modifier
                                    .weight(1f)
                                    .height(30.dp)
                                    .clip(shape)
                                    .background(if (on) AppColors.Cyan.copy(alpha = 0.16f) else AppColors.Panel)
                                    .border(0.5.dp, if (on) AppColors.Cyan else AppColors.PanelLine, shape)
                                    .clickable { style = stOpt },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(stOpt.label, style = techLabel(), color = if (on) AppColors.Cyan else AppColors.TextDim, maxLines = 1)
                            }
                        }
                        repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }

                // 3. Speed slider
                if (style != MagicBandDirectProtocol.SequenceStyle.FROM_LAB) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text("FRAME SPEED", style = techLabel(), color = AppColors.TextDim, modifier = Modifier.weight(1f))
                        Text("${speedMs} ms/frame", style = techLabel(), color = AppColors.Cyan)
                    }
                    Slider(
                        value = speedMs.toFloat(),
                        onValueChange = { speedMs = (it / 10f).toInt() * 10 },
                        valueRange = 60f..350f,
                    )
                }

                // 4. Target band asset slot
                Text("DEFAULT BAND SLOT", style = techHeader())
                MagicBandDirectProtocol.AssetTarget.entries.chunked(2).forEach { row ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        row.forEach { tOpt ->
                            val on: Boolean = target == tOpt
                            Box(
                                Modifier
                                    .weight(1f)
                                    .height(30.dp)
                                    .clip(shape)
                                    .background(if (on) AppColors.Cyan.copy(alpha = 0.16f) else AppColors.Panel)
                                    .border(0.5.dp, if (on) AppColors.Cyan else AppColors.PanelLine, shape)
                                    .clickable { target = tOpt },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(tOpt.label, style = techLabel(), color = if (on) AppColors.Cyan else AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                        if (row.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
                Text(target.note, style = techLabel(), color = AppColors.TextDim)
            }
        }
    }
}

@Composable
private fun CustomRgbPaletteEditor(
    c1: RGB8,
    c2: RGB8,
    c3: RGB8,
    selectedSlot: Int,
    onSelectSlot: (Int) -> Unit,
    onUpdate: (Int, RGB8) -> Unit,
) {
    val shape = RoundedCornerShape(AppColors.Radius)
    val labels = listOf("PRIMARY", "SECONDARY", "ACCENT")
    val colors = listOf(c1, c2, c3)
    val cur: RGB8 = colors[selectedSlot.coerceIn(0, 2)]

    Column(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(AppColors.Panel)
            .border(0.5.dp, AppColors.PanelLine, shape)
            .padding(8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            labels.forEachIndexed { idx, title ->
                val on: Boolean = idx == selectedSlot
                Row(
                    Modifier
                        .weight(1f)
                        .clip(shape)
                        .background(if (on) AppColors.Cyan.copy(alpha = 0.16f) else AppColors.Navy)
                        .border(0.5.dp, if (on) AppColors.Cyan else AppColors.PanelLine, shape)
                        .clickable { onSelectSlot(idx) }
                        .padding(horizontal = 6.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Box(Modifier.size(12.dp).clip(CircleShape).background(colors[idx].toComposeColor()))
                    Text(title, style = techLabel(), color = if (on) AppColors.Cyan else AppColors.TextDim, maxLines = 1)
                }
            }
        }
        RgbChannelSlider("R", cur.r, Color(0xFFFF5555)) { onUpdate(selectedSlot, cur.copy(r = it)) }
        RgbChannelSlider("G", cur.g, Color(0xFF44EE77)) { onUpdate(selectedSlot, cur.copy(g = it)) }
        RgbChannelSlider("B", cur.b, Color(0xFF4499FF)) { onUpdate(selectedSlot, cur.copy(b = it)) }
    }
}

@Composable
private fun RgbChannelSlider(label: String, value: Int, tint: Color, onChange: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("$label $value", style = techLabel(), color = tint, modifier = Modifier.width(44.dp))
        Slider(
            value = value.toFloat(),
            onValueChange = { onChange(it.toInt().coerceIn(0, 255)) },
            valueRange = 0f..255f,
            modifier = Modifier.weight(1f),
        )
    }
}

/** Live 5-LED band puck preview animating any `List<AnimagictotlFrame>`. */
@Composable
private fun AnimagictotlPreviewFace(frames: List<AnimagictotlFrame>, modifier: Modifier = Modifier) {
    var index by remember(frames) { mutableIntStateOf(0) }
    LaunchedEffect(frames) {
        index = 0
        while (frames.size > 1) {
            val dur: Long = maxOf(40, frames[index % frames.size].durationMs).toLong()
            delay(dur)
            index = (index + 1) % frames.size
        }
    }
    val leds: List<RGB8> = frames.getOrNull(index)?.leds ?: List(5) { RGB8(0, 0, 0) }
    Canvas(modifier) {
        val cx: Float = size.width / 2f
        val cy: Float = size.height / 2f
        val ringR: Float = size.minDimension * 0.44f
        drawCircle(color = Color(0xFF0A0F1A), radius = ringR, center = Offset(cx, cy))
        drawCircle(color = Color(0xFF284060), radius = ringR, center = Offset(cx, cy), style = Stroke(width = 2f))
        val d: Float = ringR * 0.52f
        val pts = listOf(
            Offset(cx, cy),             // 0: centre
            Offset(cx + d, cy - d),     // 1: top-right
            Offset(cx + d, cy + d),     // 2: bottom-right
            Offset(cx - d, cy + d),     // 3: bottom-left
            Offset(cx - d, cy - d),     // 4: top-left
        )
        val dotR: Float = size.minDimension * 0.11f
        pts.forEachIndexed { i, pt ->
            val rgb: RGB8 = leds.getOrElse(i) { RGB8(0, 0, 0) }
            val col: Color = rgb.toComposeColor()
            if (rgb.lit) {
                drawCircle(color = col.copy(alpha = 0.28f), radius = dotR * 1.7f, center = pt)
                drawCircle(color = col, radius = dotR, center = pt)
            } else {
                drawCircle(color = Color(0xFF1A2433), radius = dotR * 0.85f, center = pt)
            }
        }
    }
}

private fun RGB8.toComposeColor(): Color = Color(red = r / 255f, green = g / 255f, blue = b / 255f, alpha = 1f)
