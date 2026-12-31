package com.magicmaker.android.ui

import androidx.compose.foundation.BorderStroke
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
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
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.magicmaker.android.ble.MagicBandDirectClient
import com.magicmaker.android.core.Animagictotl
import com.magicmaker.android.core.AnimagictotlFrame
import com.magicmaker.android.core.MagicBandDirectProtocol
import com.magicmaker.android.core.RGB8
import com.magicmaker.android.ui.vfd.VFDInk
import com.magicmaker.android.ui.vfd.VFDSettings
import kotlinx.coroutines.delay

private data class DirectUiPalette(
    val isVfd: Boolean,
    val bg: Color,
    val panel: Color,
    val accent: Color,
    val accentDim: Color,
    val text: Color,
    val dim: Color,
    val line: Color,
    val error: Color,
    val radius: Dp,
)

@Composable
private fun rememberDirectUiPalette(): DirectUiPalette {
    val ctx = LocalContext.current
    val vfd = remember(ctx) { VFDSettings.shared(ctx) }
    val isVfd: Boolean = vfd.isVFD
    if (!isVfd) {
        return DirectUiPalette(
            isVfd = false,
            bg = AppColors.Navy,
            panel = AppColors.Panel,
            accent = AppColors.Cyan,
            accentDim = AppColors.CyanDim,
            text = AppColors.TextPrimary,
            dim = AppColors.TextDim,
            line = AppColors.PanelLine,
            error = Color(0xFFFF6655),
            radius = AppColors.Radius,
        )
    }
    val pal = vfd.palette
    val hi = Color(pal[VFDInk.highlight].argb)
    val dim = Color(pal[VFDInk.dim].argb)
    val txt = Color(pal[VFDInk.text].argb)
    val alarm = Color(pal[VFDInk.alarm].argb)
    return DirectUiPalette(
        isVfd = true,
        bg = Color.Black,
        panel = Color(0xFF080808),
        accent = hi,
        accentDim = dim,
        text = txt,
        dim = dim,
        line = dim,
        error = alarm,
        radius = 0.dp,
    )
}

/**
 * Setup / Settings section for pairing and connecting directly to a retail MagicBand+ over BLE GATT
 * (AMA service 0xFE03). Used in both Standard Settings and the VFD Setup sheet.
 */
@Composable
fun MagicBandPairingSection() {
    val ctx = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val st by MagicBandDirectClient.state.collectAsState()
    val ui = rememberDirectUiPalette()

    LaunchedEffect(Unit) {
        MagicBandDirectClient.init(ctx)
    }

    val shape = RoundedCornerShape(ui.radius)
    val primaryBtnColors = ButtonDefaults.buttonColors(containerColor = ui.accent, contentColor = ui.bg)
    val outlineBtnColors = ButtonDefaults.outlinedButtonColors(contentColor = ui.accent)
    val outlineBorder = BorderStroke(1.dp, ui.accent.copy(alpha = 0.75f))

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("MAGICBAND+ DIRECT PAIR", style = techHeader(), color = ui.accent)
        Text(
            "Pair directly with your MagicBand+ over Bluetooth (0xFE03) to unlock and set any color palette or custom LED sequence as the band's default.",
            style = techLabel(),
            color = ui.dim,
        )

        Column(
            Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(ui.panel)
                .border(1.dp, if (st.isReady) ui.accent else ui.line, shape)
                .padding(8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("STATUS", style = techLabel(), color = ui.dim, modifier = Modifier.weight(1f))
                Text(
                    st.phase.label,
                    style = techLabel(),
                    color = when {
                        st.isReady -> ui.accent
                        st.isError -> ui.error
                        else -> ui.text
                    },
                )
            }
            if (st.pairedName.isNotEmpty() || st.connectedName.isNotEmpty()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("BAND", style = techLabel(), color = ui.dim, modifier = Modifier.weight(1f))
                    Text(
                        st.connectedName.ifEmpty { st.pairedName },
                        style = techLabel(),
                        color = ui.text,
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
                    Text("BAND COLORS", style = techLabel(), color = ui.dim, modifier = Modifier.weight(1f))
                    colors.forEach { rgb ->
                        Box(
                            Modifier
                                .size(14.dp)
                                .clip(CircleShape)
                                .background(rgb.toComposeColor())
                                .border(0.5.dp, ui.line, CircleShape),
                        )
                    }
                }
            }
            if (st.statusText.isNotEmpty()) {
                Text(
                    st.statusText,
                    style = techLabel(),
                    color = if (st.isError) ui.error else ui.accentDim,
                )
            }

            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (st.phase == MagicBandDirectClient.Phase.SCANNING) {
                    OutlinedButton(
                        onClick = { MagicBandDirectClient.stopScan() },
                        shape = shape,
                        colors = outlineBtnColors,
                        border = outlineBorder,
                        modifier = Modifier.weight(1f),
                    ) { Text("STOP SCAN", style = techLabel(), color = ui.accent) }
                } else {
                    Button(
                        onClick = { MagicBandDirectClient.startScan(ctx) },
                        shape = shape,
                        colors = primaryBtnColors,
                        modifier = Modifier.weight(1f),
                    ) { Text("SCAN & PAIR", style = techLabel(), color = ui.bg) }
                }
                if (st.isReady) {
                    OutlinedButton(
                        onClick = { MagicBandDirectClient.disconnect() },
                        shape = shape,
                        colors = outlineBtnColors,
                        border = outlineBorder,
                        modifier = Modifier.weight(1f),
                    ) { Text("DISCONNECT", style = techLabel(), color = ui.accent) }
                } else if (st.hasSavedBand) {
                    OutlinedButton(
                        onClick = { MagicBandDirectClient.reconnectSaved(ctx) },
                        shape = shape,
                        colors = outlineBtnColors,
                        border = outlineBorder,
                        modifier = Modifier.weight(1f),
                    ) { Text("RECONNECT", style = techLabel(), color = ui.accent) }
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
                        shape = shape,
                        colors = outlineBtnColors,
                        border = outlineBorder,
                        modifier = Modifier.weight(1f),
                    ) { Text("TEST BLINK", style = techLabel(), color = ui.accent) }
                    OutlinedButton(
                        onClick = { MagicBandDirectClient.readPersonalizedColor() },
                        enabled = !st.busy,
                        shape = shape,
                        colors = outlineBtnColors,
                        border = outlineBorder,
                        modifier = Modifier.weight(1f),
                    ) { Text("READ COLORS", style = techLabel(), color = ui.accent) }
                }
            }

            if (st.hasSavedBand) {
                OutlinedButton(
                    onClick = { MagicBandDirectClient.forgetPaired(ctx) },
                    shape = shape,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = ui.dim),
                    border = BorderStroke(1.dp, ui.line),
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("FORGET PAIRED BAND", style = techLabel(), color = ui.dim) }
            }
        }

        if (st.discovered.isNotEmpty()) {
            Text("NEARBY / BONDED BANDS (TAP TO PAIR)", style = techLabel(), color = ui.accentDim)
            st.discovered.forEach { band ->
                val active: Boolean = band.address == st.connectedAddress && st.isReady
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(shape)
                        .background(if (active) ui.accent.copy(alpha = 0.14f) else ui.panel)
                        .border(0.5.dp, if (active) ui.accent else ui.line, shape)
                        .clickable { MagicBandDirectClient.connect(ctx, band.address, band.name) }
                        .padding(horizontal = 8.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(band.name, style = techLabel(), color = ui.text)
                        Text(
                            band.address + (if (band.bonded) " · BONDED" else "") + (if (band.rssi != 0) " · ${band.rssi} dBm" else ""),
                            style = techLabel(),
                            color = ui.dim,
                        )
                    }
                    Text(
                        if (active) "LINKED" else "PAIR",
                        style = techLabel(),
                        color = ui.accent,
                    )
                }
            }
        }

        // Live pairing log: every TX/RX packet in hex, each handshake step, and the real error,
        // with a Copy button so the whole log can be shared when a pair fails.
        Column(
            Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(ui.panel)
                .border(1.dp, ui.line, shape)
                .padding(8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("PAIRING LOG", style = techLabel(), color = ui.dim, modifier = Modifier.weight(1f))
                OutlinedButton(
                    onClick = { clipboard.setText(AnnotatedString(st.pairingLog.joinToString("\n"))) },
                    enabled = st.pairingLog.isNotEmpty(),
                    shape = shape,
                    colors = outlineBtnColors,
                    border = outlineBorder,
                ) { Text("COPY", style = techLabel(), color = ui.accent) }
            }
            if (st.pairingLog.isEmpty()) {
                Text("No pairing activity yet. Tap SCAN & PAIR to begin.", style = techLabel(), color = ui.dim)
            } else {
                Text(
                    st.pairingLog.joinToString("\n"),
                    style = techLabel(),
                    color = ui.text,
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 180.dp)
                        .verticalScroll(rememberScrollState()),
                )
            }
        }

        Text(
            "Tip: Hold the button on the back of your MagicBand+ until it pulses blue before pairing for the first time.",
            style = techLabel(),
            color = ui.dim,
        )
    }
}

/** Full-screen sheet wrapper for VFD Setup -> [PAIR / SETUP BAND]. */
@Composable
fun MagicBandPairingSheet(onDismiss: () -> Unit) {
    val scroll = rememberScrollState()
    val ui = rememberDirectUiPalette()
    val shape = RoundedCornerShape(ui.radius)
    Surface(Modifier.fillMaxSize(), color = ui.bg) {
        Column(Modifier.fillMaxSize().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("MAGICBAND+ PAIRING", style = techHeader(), color = ui.accent, modifier = Modifier.weight(1f))
                OutlinedButton(
                    onClick = onDismiss,
                    shape = shape,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = ui.accent),
                    border = BorderStroke(1.dp, ui.accent),
                ) { Text("DONE", style = techLabel(), color = ui.accent) }
            }
            HorizontalDivider(color = ui.line, thickness = 0.5.dp)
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
    val ui = rememberDirectUiPalette()
    val shape = RoundedCornerShape(ui.radius)
    val primaryBtnColors = ButtonDefaults.buttonColors(containerColor = ui.accent, contentColor = ui.bg)
    val outlineBtnColors = ButtonDefaults.outlinedButtonColors(contentColor = ui.accent)
    val outlineBorder = BorderStroke(1.dp, ui.accent.copy(alpha = 0.75f))
    val sliderColors = SliderDefaults.colors(thumbColor = ui.accent, activeTrackColor = ui.accent, inactiveTrackColor = ui.dim.copy(alpha = 0.35f))

    Surface(Modifier.fillMaxSize(), color = ui.bg) {
        Column(Modifier.fillMaxSize().padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("BAND PALETTE & SEQUENCE STUDIO", style = techHeader(), color = ui.accent)
                    Text(
                        if (st.isReady) "CONNECTED: ${st.connectedName}" else "NOT CONNECTED — PAIR IN SETTINGS",
                        style = techLabel(),
                        color = if (st.isReady) ui.accent else ui.dim,
                    )
                }
                OutlinedButton(
                    onClick = onDismiss,
                    shape = shape,
                    colors = outlineBtnColors,
                    border = outlineBorder,
                ) { Text("DONE", style = techLabel(), color = ui.accent) }
            }

            // Live 5-LED animated preview of the generated animagictotl sequence
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(shape)
                    .background(ui.panel)
                    .border(1.dp, ui.line, shape)
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                AnimagictotlPreviewFace(frames = frames, modifier = Modifier.size(76.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(activePalette.name.uppercase(), style = techHeader(), color = ui.accent)
                    Text("${style.label} · ${frames.size} FRAMES · $encodedBytes / ${Animagictotl.MAX_CUSTOM_ASSET_BYTES} B", style = techLabel(), color = ui.accentDim)
                    Text(style.note, style = techLabel(), color = ui.dim)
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
                    shape = shape,
                    colors = outlineBtnColors,
                    border = outlineBorder,
                    modifier = Modifier.weight(1f),
                ) { Text("PREVIEW BAND", style = techLabel(), color = ui.accent, maxLines = 1, overflow = TextOverflow.Ellipsis) }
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
                    shape = shape,
                    colors = outlineBtnColors,
                    border = outlineBorder,
                    modifier = Modifier.weight(1f),
                ) { Text("SET PALETTE", style = techLabel(), color = ui.accent, maxLines = 1, overflow = TextOverflow.Ellipsis) }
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
                    shape = shape,
                    colors = primaryBtnColors,
                    modifier = Modifier.weight(1f),
                ) { Text("SET DEFAULT", style = techLabel(), color = ui.bg, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }

            if (!st.isReady && st.hasSavedBand) {
                OutlinedButton(
                    onClick = { MagicBandDirectClient.reconnectSaved(ctx) },
                    shape = shape,
                    colors = outlineBtnColors,
                    border = outlineBorder,
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("RECONNECT TO ${st.pairedName.uppercase()}", style = techLabel(), color = ui.accent) }
            }

            val feedback: String = st.statusText.ifEmpty { localNote.orEmpty() }
            if (feedback.isNotEmpty()) {
                Text(feedback, style = techLabel(), color = if (st.isError) ui.error else ui.accent)
            }

            HorizontalDivider(color = ui.line, thickness = 0.5.dp)

            Column(
                Modifier.weight(1f).verticalScroll(scroll),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // 1. Unlocked color palettes + Custom RGB toggle
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("COLOR PALETTES (ALL UNLOCKED)", style = techHeader(), color = ui.accent, modifier = Modifier.weight(1f))
                    OutlinedButton(
                        onClick = { useCustom = !useCustom },
                        shape = shape,
                        colors = outlineBtnColors,
                        border = outlineBorder,
                    ) {
                        Text(if (useCustom) "PRESETS" else "CUSTOM RGB", style = techLabel(), color = ui.accent)
                    }
                }

                if (useCustom) {
                    CustomRgbPaletteEditor(
                        c1 = customC1,
                        c2 = customC2,
                        c3 = customC3,
                        selectedSlot = editingSlot,
                        ui = ui,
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
                                        .background(if (picked) ui.accent.copy(alpha = 0.16f) else ui.panel)
                                        .border(if (picked) 1.dp else 0.5.dp, if (picked) ui.accent else ui.line, shape)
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
                                        color = if (picked) ui.accent else ui.text,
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
                Text("SEQUENCE GENERATOR", style = techHeader(), color = ui.accent)
                MagicBandDirectProtocol.SequenceStyle.entries.chunked(3).forEach { row ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        row.forEach { stOpt ->
                            val on: Boolean = style == stOpt
                            Box(
                                Modifier
                                    .weight(1f)
                                    .height(30.dp)
                                    .clip(shape)
                                    .background(if (on) ui.accent.copy(alpha = 0.16f) else ui.panel)
                                    .border(0.5.dp, if (on) ui.accent else ui.line, shape)
                                    .clickable { style = stOpt },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(stOpt.label, style = techLabel(), color = if (on) ui.accent else ui.dim, maxLines = 1)
                            }
                        }
                        repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }

                // 3. Speed slider
                if (style != MagicBandDirectProtocol.SequenceStyle.FROM_LAB) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text("FRAME SPEED", style = techLabel(), color = ui.dim, modifier = Modifier.weight(1f))
                        Text("${speedMs} ms/frame", style = techLabel(), color = ui.accent)
                    }
                    Slider(
                        value = speedMs.toFloat(),
                        onValueChange = { speedMs = (it / 10f).toInt() * 10 },
                        valueRange = 60f..350f,
                        colors = sliderColors,
                    )
                }

                // 4. Target band asset slot
                Text("DEFAULT BAND SLOT", style = techHeader(), color = ui.accent)
                MagicBandDirectProtocol.AssetTarget.entries.chunked(2).forEach { row ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        row.forEach { tOpt ->
                            val on: Boolean = target == tOpt
                            Box(
                                Modifier
                                    .weight(1f)
                                    .height(30.dp)
                                    .clip(shape)
                                    .background(if (on) ui.accent.copy(alpha = 0.16f) else ui.panel)
                                    .border(0.5.dp, if (on) ui.accent else ui.line, shape)
                                    .clickable { target = tOpt },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(tOpt.label, style = techLabel(), color = if (on) ui.accent else ui.dim, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                        if (row.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
                Text(target.note, style = techLabel(), color = ui.dim)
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
    ui: DirectUiPalette,
    onSelectSlot: (Int) -> Unit,
    onUpdate: (Int, RGB8) -> Unit,
) {
    val shape = RoundedCornerShape(ui.radius)
    val labels = listOf("PRIMARY", "SECONDARY", "ACCENT")
    val colors = listOf(c1, c2, c3)
    val cur: RGB8 = colors[selectedSlot.coerceIn(0, 2)]

    Column(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(ui.panel)
            .border(0.5.dp, ui.line, shape)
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
                        .background(if (on) ui.accent.copy(alpha = 0.16f) else ui.bg)
                        .border(0.5.dp, if (on) ui.accent else ui.line, shape)
                        .clickable { onSelectSlot(idx) }
                        .padding(horizontal = 6.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Box(Modifier.size(12.dp).clip(CircleShape).background(colors[idx].toComposeColor()))
                    Text(title, style = techLabel(), color = if (on) ui.accent else ui.dim, maxLines = 1)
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
