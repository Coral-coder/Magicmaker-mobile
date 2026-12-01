package com.magicmaker.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.BandShowOptions
import com.magicmaker.android.core.ShowHistoryEntry
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.service.ServiceState

// IMAGINE tab: the random light show and everything it has made. NOW PLAYING (the current show
// effect on an animated band face, what the band does with it, STOP / START SHOW, SKIP, SAVE
// THIS), the show's switches and pace, TUNE THE SHOW, then the HISTORY of every effect the show
// has made (tap a row to send it again, SAVE keeps it in the library, LAB opens it in the Lab).
// The show itself runs in the foreground service, so it keeps playing across tabs and with the
// screen off. Port of ios/MagicMaker/Views/ImagineScreen.swift.

/** Pure text rules of the IMAGINE tab (unit-tested). */
internal object ImagineText {
    /** A show effect's label without the show's "Show: " in front. */
    fun plainLabel(label: String): String = if (label.startsWith("Show: ")) label.substring(6) else label

    fun nowPlaying(label: String, showOn: Boolean): String {
        val plain: String = plainLabel(label)
        if (plain.isBlank()) return if (showOn) "ROLLING THE DICE…" else "NOTHING YET — START THE SHOW OR SKIP"
        return plain.uppercase()
    }

    /** "2.4 S · MOVES · BUZZ" from what the band engine makes of the effect. */
    fun facts(plays: Boolean, headline: String, durationMs: Int, moves: Boolean, buzzes: Boolean): String {
        if (!plays) return headline.uppercase()
        val tenths: Int = (durationMs + 50) / 100
        return listOf(
            "${tenths / 10}.${tenths % 10} S",
            if (moves) "MOVES" else "STEADY",
            if (buzzes) "BUZZ" else "NO BUZZ",
        ).joinToString(" · ")
    }
}

@Composable
private fun ImagineSwitchRow(title: String, on: Boolean, onChange: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), style = techLabel(), color = if (on) AppColors.Cyan else AppColors.TextDim)
        Switch(on, onChange, modifier = Modifier.height(32.dp))
    }
}

@Composable
internal fun ImagineTab(app: MagicMakerApp, state: ServiceState.UiState, onLoadInLab: (String, String) -> Unit) {
    val ctx = LocalContext.current
    val history: List<ShowHistoryEntry> = remember(state.showHistoryRevision) { app.store.getShowHistory() }
    var intervalMs by remember { mutableFloatStateOf(state.randomShowIntervalMs.toFloat()) }
    LaunchedEffect(state.randomShowIntervalMs) { intervalMs = state.randomShowIntervalMs.toFloat() }
    // What the last action did (sent, saved, refused); empty shows the list's hint.
    var note by remember { mutableStateOf("") }
    var tuneOpen by remember { mutableStateOf(false) }
    var confirmClear by remember { mutableStateOf(false) }
    val options: BandShowOptions = remember(state.storeRevision, tuneOpen) { app.store.getShowOptions() }

    val currentHex: String = state.randomShowHex
    val facts: String = remember(currentHex) {
        if (currentHex.isEmpty()) "" else runCatching {
            val v: BandCheck = BandCheck.check(currentHex)
            ImagineText.facts(v.plays, v.headline, v.durationMs, v.moves, v.buzzes)
        }.getOrDefault("")
    }

    fun save(label: String, hex: String) {
        if (hex.isEmpty()) return
        val name: String = ImagineText.plainLabel(label).ifBlank { "Show effect" }
        val refusal: String? = app.store.saveCustomPreset(name, hex)
        note = refusal ?: "Saved to the library: $name"
    }

    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = AppDimens.pad, vertical = 4.dp),
    ) {
        item(key = "now") {
            Column(Modifier.padding(vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("NOW PLAYING", style = techHeader())
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (currentHex.isEmpty()) {
                        Box(
                            Modifier.size(72.dp).clip(RoundedCornerShape(10.dp)).background(Color.Black)
                                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)),
                        )
                    } else {
                        LabBandTile(currentHex, Modifier.size(72.dp))
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(
                            ImagineText.nowPlaying(state.randomShowLabel, state.randomShowEnabled),
                            style = techHeader(), maxLines = 2, overflow = TextOverflow.Ellipsis,
                        )
                        if (facts.isNotEmpty()) {
                            Text(facts, style = techLabel(), color = AppColors.TextDim, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(AppDimens.gap), verticalAlignment = Alignment.CenterVertically) {
                    Button(
                        onClick = {
                            if (!state.randomShowEnabled && !state.running) MagicMakerForegroundService.start(ctx)
                            MagicMakerForegroundService.setRandomShow(
                                ctx, enabled = !state.randomShowEnabled, intervalMs = intervalMs.toLong(),
                            )
                        },
                        modifier = Modifier.height(32.dp),
                        shape = RoundedCornerShape(AppColors.Radius),
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp),
                    ) { Text(if (state.randomShowEnabled) "STOP SHOW" else "START SHOW", style = techLabel()) }
                    ImagineOutlineButton("SKIP") {
                        if (!state.running) MagicMakerForegroundService.start(ctx)
                        MagicMakerForegroundService.skipShow(ctx)
                        note = ""
                    }
                    ImagineOutlineButton("SAVE THIS", enabled = currentHex.isNotEmpty()) {
                        save(state.randomShowLabel, currentHex)
                    }
                    ImagineOutlineButton("LAB", enabled = currentHex.isNotEmpty()) {
                        onLoadInLab(currentHex, ImagineText.plainLabel(state.randomShowLabel))
                    }
                }
            }
        }
        item(key = "controls") {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                ImagineSwitchRow("NEXT WHEN EFFECT ENDS", state.showWhenEffectEnds) { on ->
                    MagicMakerForegroundService.setShowWhenEffectEnds(ctx, on)
                }
                ImagineSwitchRow("SHOW BUZZES", state.showBuzzEnabled) { on ->
                    MagicMakerForegroundService.setShowBuzz(ctx, on)
                }
                if (!state.showWhenEffectEnds) {
                    SettingSlider(
                        committedValue = intervalMs,
                        label = { shown ->
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text("INTERVAL", style = techLabel())
                                Text("${shown.toInt()}ms", style = techLabel(), color = AppColors.Cyan)
                            }
                        },
                        onCommit = { ms ->
                            intervalMs = ms
                            // A new pace applies to a running show at once; otherwise it is kept for START.
                            if (state.randomShowEnabled) MagicMakerForegroundService.setRandomShow(ctx, true, ms.toLong())
                        },
                        valueRange = 500f..30_000f,
                        step = 250f,
                    )
                    Text(
                        "Pause between packets (each packet also plays for the command burst time).",
                        style = techLabel(), color = AppColors.TextDim,
                    )
                }
                Text(
                    "TUNE THE SHOW · " + options.summary.uppercase(),
                    style = techLabel(), color = AppColors.Cyan, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.fillMaxWidth().clickable { tuneOpen = true }.padding(vertical = 8.dp),
                )
            }
        }
        item(key = "history-header") {
            Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("HISTORY · ${history.size}", Modifier.weight(1f), style = techHeader())
                    TextButton(
                        onClick = { confirmClear = true },
                        enabled = history.isNotEmpty(),
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                    ) { Text("CLEAR", style = techLabel(), color = if (history.isEmpty()) AppColors.TextDim else AppColors.Amber) }
                }
                Text(
                    if (note.isEmpty()) "TAP A ROW TO SEND IT AGAIN · SAVE KEEPS IT IN THE LIBRARY · LAB OPENS IT" else note.uppercase(),
                    style = techLabel(), color = if (note.isEmpty()) AppColors.TextDim else AppColors.Cyan,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
            }
        }
        if (history.isEmpty()) {
            item(key = "empty") {
                Box(Modifier.fillMaxWidth().padding(vertical = 32.dp), contentAlignment = Alignment.Center) {
                    Text(
                        "NOTHING YET — START THE SHOW. EVERY EFFECT IT MAKES LANDS HERE.",
                        style = techLabel(), color = AppColors.TextDim,
                    )
                }
            }
        } else {
            items(history, key = { it.id }) { entry ->
                ImagineHistoryRow(
                    entry = entry,
                    onSend = {
                        if (!state.running) MagicMakerForegroundService.start(ctx)
                        MagicMakerForegroundService.transmit(ctx, entry.hex, entry.label)
                        note = "Sent: " + ImagineText.plainLabel(entry.label)
                    },
                    onSave = { save(entry.label, entry.hex) },
                    onLab = { onLoadInLab(entry.hex, ImagineText.plainLabel(entry.label)) },
                    onRemove = { app.store.removeShowHistory(entry.id) },
                )
            }
        }
    }

    if (tuneOpen) {
        ImagineTuneDialog(app, onDismiss = { tuneOpen = false })
    }
    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            confirmButton = {
                TextButton(onClick = { confirmClear = false; app.store.clearShowHistory(); note = "" }) {
                    Text("CLEAR", style = techLabel(), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("CANCEL", style = techLabel()) } },
            title = { Text("CLEAR THE SHOW HISTORY?", style = techHeader()) },
            text = { Text("Saved presets stay in the library.", style = techLabel(), color = AppColors.TextPrimary) },
            containerColor = AppColors.Navy,
        )
    }
}

@Composable
private fun ImagineOutlineButton(text: String, enabled: Boolean = true, onClick: () -> Unit) {
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.height(32.dp),
        shape = RoundedCornerShape(AppColors.Radius),
        contentPadding = PaddingValues(horizontal = 10.dp, vertical = 0.dp),
    ) { Text(text, style = techLabel()) }
}

/** One effect the show made: its face playing, its name; a tap sends it, SAVE keeps it, LAB
 *  opens it in the Lab, the bin takes it out of the history. */
@Composable
private fun ImagineHistoryRow(
    entry: ShowHistoryEntry,
    onSend: () -> Unit,
    onSave: () -> Unit,
    onLab: () -> Unit,
    onRemove: () -> Unit,
) {
    Column {
        Row(
            Modifier.fillMaxWidth().padding(vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                Modifier.weight(1f).clickable(onClick = onSend),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                val timeline = rememberRowFaceTimeline(entry.hex)
                if (timeline != null) {
                    PacketRowFace(timeline, side = 34.dp)
                } else {
                    Spacer(Modifier.size(34.dp))
                }
                Text(
                    ImagineText.plainLabel(entry.label).uppercase(),
                    style = techLabel(), color = AppColors.TextPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
            }
            TextButton(onClick = onSave, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp)) {
                Text("SAVE", style = techLabel(), color = AppColors.Cyan)
            }
            TextButton(onClick = onLab, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp)) {
                Text("LAB", style = techLabel(), color = AppColors.Cyan)
            }
            IconButton(onClick = onRemove, modifier = Modifier.size(32.dp)) {
                Icon(Icons.Default.Delete, contentDescription = "Remove from history", tint = AppColors.TextDim, modifier = Modifier.size(16.dp))
            }
        }
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
    }
}

/**
 * TUNE THE SHOW: which kinds of effect the random show may make, no flashing, how fast, and the
 * colours it keeps to. Saved at every tap; the running show picks it up at its next effect.
 */
@Composable
private fun ImagineTuneDialog(app: MagicMakerApp, onDismiss: () -> Unit) {
    var options by remember { mutableStateOf(app.store.getShowOptions()) }
    fun apply(next: BandShowOptions) {
        app.store.saveShowOptions(next)
        options = next
    }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(
            Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.92f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("TUNE THE SHOW", Modifier.weight(1f), style = techHeader())
                TextButton(onClick = onDismiss) { Text("DONE", style = techHeader()) }
            }
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    "What the random light show may make. Now: " + options.summary + ".",
                    style = techLabel(), color = AppColors.TextDim,
                )
                if (!options.isEverything) {
                    ImagineOutlineButton("ALLOW EVERYTHING") { apply(BandShowOptions.all) }
                }
                TuneGroupTitle("KINDS OF EFFECT")
                BandShowOptions.Kind.values().forEach { kind ->
                    TuneRow(kind.label.uppercase(), on = options.allows(kind), enabled = true) {
                        apply(options.setting(kind, !options.allows(kind)))
                    }
                }
                TuneGroupTitle("FLASHING")
                TuneRow("NO FLASHING", on = options.noFlashing, enabled = true) {
                    apply(options.copy(noFlashing = !options.noFlashing))
                }
                TuneGroupTitle("HOW FAST")
                for (speed in 0 until 4) {
                    val on: Boolean = options.allowsSpeed(speed)
                    val only: Boolean = on && options.allowedSpeeds.size == 1
                    val title: String = BandShowOptions.speedLabels.getOrElse(speed) { "Speed $speed" }
                    TuneRow(title.uppercase(), on = on, enabled = !only) { apply(options.togglingSpeed(speed)) }
                }
                Text(
                    "The time one frame lasts; a pass is 30 frames. At least one stays on.",
                    style = techLabel(), color = AppColors.TextDim,
                )
                TuneGroupTitle("ONLY THESE COLOURS")
                Text(
                    if (options.restrictsColours) "${options.allowedColours.size} OF ${BandShowOptions.colourCount} COLOURS · TAP TO ADD OR TAKE OUT"
                    else "EVERY COLOUR · TAP ONE TO KEEP THE SHOW TO IT",
                    style = techLabel(), color = AppColors.TextDim,
                )
                val picked: Boolean = options.restrictsColours
                (0 until BandShowOptions.colourCount).chunked(8).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.padding(vertical = 3.dp)) {
                        row.forEach { index ->
                            val on: Boolean = picked && options.allowsColour(index)
                            Box(
                                Modifier.size(28.dp).clip(CircleShape).background(labSwatchColor(index))
                                    .border(if (on) 2.dp else 0.5.dp, if (on) AppColors.TextPrimary else AppColors.PanelLine, CircleShape)
                                    .clickable { apply(options.togglingColour(index)) },
                            )
                        }
                    }
                }
                if (picked) {
                    ImagineOutlineButton("EVERY COLOUR") { apply(options.copy(palette = emptyList())) }
                }
            }
        }
    }
}

@Composable
private fun TuneGroupTitle(text: String) {
    Text(text, style = techHeader(), modifier = Modifier.padding(top = 8.dp))
}

@Composable
private fun TuneRow(title: String, on: Boolean, enabled: Boolean, onClick: () -> Unit) {
    val tint: Color = if (on) AppColors.Cyan else AppColors.TextDim
    Row(
        Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onClick).padding(vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, Modifier.weight(1f), style = techLabel(), color = tint)
        Text(if (on) "ON" else "OFF", style = techLabel(), color = tint)
    }
}
