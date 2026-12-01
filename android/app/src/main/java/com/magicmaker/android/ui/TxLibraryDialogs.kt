package com.magicmaker.android.ui

import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.EffectLink
import com.magicmaker.android.core.EffectPlaylist
import com.magicmaker.android.core.PlaylistEntry
import com.magicmaker.android.core.TxLibrary
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.service.ServiceState

// The TX tab's pages and dialogs: the show PLAYLIST, the folder picker, and effect links
// (magicmaker://effect?hex=…&name=…): share one, or read one that was pasted or tapped.

/**
 * An effect link the app was opened with (MainActivity: a tapped magicmaker:// link). The root
 * screen shows the import dialog while this is set, in either theme.
 */
object PendingEffectLink {
    var text: String? by mutableStateOf(null)

    /** Takes [raw] when it is a magicmaker:// link; anything else is ignored. */
    fun offer(raw: String?): Boolean {
        val value: String = raw?.trim().orEmpty()
        if (!value.startsWith(EffectLink.scheme + ":", ignoreCase = true)) return false
        // A link is short; a huge text is not one.
        if (value.length > 4096) return false
        text = value
        return true
    }
}

/** Pure rules of these dialogs (unit-tested). */
internal object TxDialogRules {
    /** A playlist entry's time choices in tap order: ENDS (0 = when the effect ends), then seconds. */
    val secondCycle: List<Int> = listOf(0) + EffectPlaylist.secondChoices

    /** The next time choice after [seconds] (a value not on the list goes to the next larger one). */
    fun nextSeconds(seconds: Int): Int {
        val at: Int = secondCycle.indexOf(seconds)
        if (at >= 0) return secondCycle[(at + 1) % secondCycle.size]
        return secondCycle.firstOrNull { it > seconds } ?: secondCycle.first()
    }

    /** What an imported effect is saved as. */
    fun importName(label: String): String = label.trim().ifEmpty { "Imported effect" }
}

@Composable
private fun DialogButton(text: String, color: Color = AppColors.Cyan, enabled: Boolean = true, onClick: () -> Unit) {
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.height(32.dp),
        shape = RoundedCornerShape(AppColors.Radius),
        contentPadding = PaddingValues(horizontal = 10.dp, vertical = 0.dp),
    ) { Text(text, style = techLabel(), color = if (enabled) color else AppColors.TextDim, maxLines = 1) }
}

// MARK: - PLAYLIST

/**
 * PLAYLIST: effects played one after another by the service, each for its own time (ENDS = until
 * the effect has played out). Tap an entry to start there; ▲ ▼ reorder; ✕ removes; LOOP starts
 * over after the last one. Entries are added from a library row's menu (ADD TO PLAYLIST).
 */
@Composable
internal fun PlaylistDialog(app: MagicMakerApp, state: ServiceState.UiState, onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val entries: List<PlaylistEntry> = remember(state.storeRevision, state.playlistCount) { app.store.playlist() }
    var confirmClear by remember { mutableStateOf(false) }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(
            Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.92f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(AppDimens.gap), verticalAlignment = Alignment.CenterVertically) {
                DialogButton("← BACK", onClick = onDismiss)
                Button(
                    onClick = {
                        if (!state.playlistEnabled && !state.running) MagicMakerForegroundService.start(ctx)
                        MagicMakerForegroundService.setPlaylist(ctx, enabled = !state.playlistEnabled, startAt = if (state.playlistEnabled) null else 0)
                    },
                    enabled = state.playlistEnabled || entries.isNotEmpty(),
                    modifier = Modifier.height(32.dp),
                    shape = RoundedCornerShape(AppColors.Radius),
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp),
                ) { Text(if (state.playlistEnabled) "STOP" else "PLAY", style = techLabel()) }
                DialogButton("CLEAR", color = AppColors.Amber, enabled = entries.isNotEmpty()) { confirmClear = true }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "LOOP (START OVER AFTER THE LAST ONE)", Modifier.weight(1f), style = techLabel(),
                    color = if (state.playlistLoop) AppColors.Cyan else AppColors.TextDim,
                )
                Switch(state.playlistLoop, { on -> MagicMakerForegroundService.setPlaylistLoop(ctx, on) }, modifier = Modifier.height(32.dp))
            }
            Text(
                when {
                    state.playlistEnabled && state.playlistIndex >= 0 ->
                        "PLAYING ${state.playlistIndex + 1}/${entries.size}: ${state.playlistLabel.uppercase()}"
                    entries.isEmpty() -> "PLAYLIST · EMPTY"
                    else -> "PLAYLIST · ${entries.size} · TAP AN ENTRY TO START THERE · TAP ITS TIME TO CHANGE IT"
                },
                style = techLabel(), maxLines = 2, overflow = TextOverflow.Ellipsis,
                color = if (state.playlistEnabled) AppColors.Cyan else AppColors.TextDim,
            )
            HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
            if (entries.isEmpty()) {
                Text("NOTHING IN THE PLAYLIST YET", style = techLabel(), color = AppColors.TextDim)
                Text("HOLD A LIBRARY ROW AND PICK ADD TO PLAYLIST", style = techLabel(), color = AppColors.TextDim)
            } else {
                LazyColumn(Modifier.weight(1f)) {
                    itemsIndexed(entries, key = { _, e -> e.id }) { index, entry ->
                        val playing: Boolean = state.playlistEnabled && state.playlistIndex == index
                        Row(
                            Modifier.fillMaxWidth()
                                .background(if (playing) AppColors.Cyan.copy(alpha = 0.12f) else Color.Transparent)
                                .padding(vertical = 3.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Row(
                                Modifier.weight(1f).clickable {
                                    if (!state.running) MagicMakerForegroundService.start(ctx)
                                    MagicMakerForegroundService.setPlaylist(ctx, enabled = true, startAt = index)
                                },
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(String.format("%02d", index + 1), style = techLabel(), color = AppColors.TextDim)
                                val timeline = rememberRowFaceTimeline(entry.hex)
                                if (timeline != null) PacketRowFace(timeline, side = 30.dp) else Spacer(Modifier.size(30.dp))
                                Text(
                                    entry.label.uppercase(), style = techLabel(), maxLines = 2, overflow = TextOverflow.Ellipsis,
                                    color = if (playing) AppColors.Cyan else AppColors.TextPrimary,
                                )
                            }
                            TextButton(
                                onClick = {
                                    app.store.savePlaylist(
                                        EffectPlaylist.settingSeconds(app.store.playlist(), entry.id, TxDialogRules.nextSeconds(entry.seconds)),
                                    )
                                },
                                contentPadding = PaddingValues(horizontal = 6.dp, vertical = 0.dp),
                            ) { Text(EffectPlaylist.timeText(entry.seconds), style = techLabel(), color = AppColors.Cyan) }
                            Icon(
                                Icons.Default.KeyboardArrowUp, contentDescription = "Move up",
                                tint = if (index > 0) AppColors.Cyan else AppColors.PanelLine,
                                modifier = Modifier.size(30.dp).clickable(enabled = index > 0) {
                                    app.store.savePlaylist(EffectPlaylist.moving(app.store.playlist(), entry.id, -1))
                                }.padding(4.dp),
                            )
                            Icon(
                                Icons.Default.KeyboardArrowDown, contentDescription = "Move down",
                                tint = if (index < entries.size - 1) AppColors.Cyan else AppColors.PanelLine,
                                modifier = Modifier.size(30.dp).clickable(enabled = index < entries.size - 1) {
                                    app.store.savePlaylist(EffectPlaylist.moving(app.store.playlist(), entry.id, 1))
                                }.padding(4.dp),
                            )
                            Icon(
                                Icons.Default.Close, contentDescription = "Remove from playlist", tint = AppColors.TextDim,
                                modifier = Modifier.size(30.dp).clickable {
                                    app.store.savePlaylist(EffectPlaylist.removing(app.store.playlist(), entry.id))
                                }.padding(6.dp),
                            )
                        }
                        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
                    }
                }
            }
        }
    }

    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            confirmButton = {
                TextButton(onClick = {
                    confirmClear = false
                    if (state.playlistEnabled) MagicMakerForegroundService.setPlaylist(ctx, enabled = false)
                    app.store.savePlaylist(emptyList())
                }) { Text("CLEAR", style = techLabel(), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("CANCEL", style = techLabel()) } },
            title = { Text("CLEAR THE PLAYLIST?", style = techHeader()) },
            text = { Text("The effects stay in the library.", style = techLabel(), color = AppColors.TextPrimary) },
            containerColor = AppColors.Navy,
        )
    }
}

// MARK: - Folders

/**
 * Put a packet in a folder: one of the folders there are, a new one (typing a name creates it),
 * or none. A folder exists only while a packet is in it.
 */
@Composable
internal fun FolderPickerDialog(
    label: String,
    current: String?,
    names: List<String>,
    onDismiss: () -> Unit,
    onPick: (String?) -> Unit,
) {
    var typed by remember { mutableStateOf("") }
    val cleaned: String = TxLibrary.folderName(typed)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("FOLDER", style = techHeader()) },
        text = {
            Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(label.uppercase(), style = techLabel(), color = AppColors.TextDim, maxLines = 2, overflow = TextOverflow.Ellipsis)
                names.forEach { name ->
                    val on: Boolean = name == current
                    Text(
                        (if (on) "✓ " else "") + name.uppercase(),
                        style = techLabel(), color = if (on) AppColors.Cyan else AppColors.TextPrimary,
                        modifier = Modifier.fillMaxWidth().clickable { onPick(name) }.padding(vertical = 10.dp),
                    )
                }
                if (current != null) {
                    Text(
                        "NO FOLDER (TAKE IT OUT)", style = techLabel(), color = AppColors.Amber,
                        modifier = Modifier.fillMaxWidth().clickable { onPick(null) }.padding(vertical = 10.dp),
                    )
                }
                OutlinedTextField(
                    value = typed,
                    onValueChange = { typed = it },
                    singleLine = true,
                    textStyle = techLabel(),
                    label = { Text("New folder", style = techLabel()) },
                    modifier = Modifier.fillMaxWidth(),
                )
                if (cleaned.isNotEmpty() && cleaned != typed) {
                    Text("WILL BE: $cleaned", style = techLabel(), color = AppColors.TextDim)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { onPick(cleaned) }, enabled = cleaned.isNotEmpty()) { Text("CREATE", style = techLabel()) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("CANCEL", style = techLabel()) } },
        containerColor = AppColors.Navy,
    )
}

// MARK: - Effect links

/** SHARE LINK: the effect as a magicmaker://effect link, to copy or hand to another app. */
@Composable
internal fun EffectLinkShareDialog(label: String, hex: String, onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val link: String = remember(label, hex) { EffectLink.encode(label, hex) }
    var copied by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("SHARE EFFECT", style = techHeader()) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(label.uppercase(), style = techLabel(), color = AppColors.TextPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(link, style = techLabel(), color = AppColors.CyanDim, maxLines = 6, overflow = TextOverflow.Ellipsis)
                Text(
                    if (copied) "COPIED" else "A TAP ON THE LINK ON ANOTHER PHONE WITH MAGICMAKER OPENS IT THERE. IMPORT LINK READS A PASTED ONE.",
                    style = techLabel(), color = if (copied) AppColors.Cyan else AppColors.TextDim,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                    DialogButton("COPY") {
                        clipboard.setText(AnnotatedString(link))
                        copied = true
                    }
                    DialogButton("SHARE…") {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, link)
                        }
                        runCatching { ctx.startActivity(Intent.createChooser(send, "Share effect")) }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("DONE", style = techLabel()) } },
        containerColor = AppColors.Navy,
    )
}

/**
 * IMPORT LINK: a pasted or tapped magicmaker://effect link (or bare packet hex) is read and shown
 * with what the band would do with it; nothing is sent or saved until a button is tapped.
 * [onDone] gets one line saying what happened.
 */
@Composable
internal fun EffectLinkImportDialog(
    app: MagicMakerApp,
    initialText: String,
    onLoadInLab: (String, String) -> Unit,
    onDismiss: () -> Unit,
    onDone: (String) -> Unit,
) {
    val ctx = LocalContext.current
    val clipboard = LocalClipboardManager.current
    var text by remember(initialText) { mutableStateOf(initialText) }
    val found: EffectLink.Decoded? = remember(text) { runCatching { EffectLink.decode(text) }.getOrNull() }
    val verdict: BandCheck? = remember(found) { found?.let { runCatching { BandCheck.check(it.hex) }.getOrNull() } }
    val name: String = TxDialogRules.importName(found?.label.orEmpty())
    val playable: Boolean = verdict != null && verdict.plays && verdict.lit

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("EFFECT LINK", style = techHeader()) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                OutlinedTextField(
                    value = text,
                    onValueChange = { if (it.length <= 4096) text = it },
                    textStyle = techLabel(),
                    label = { Text("magicmaker://effect link or packet hex", style = techLabel()) },
                    maxLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                )
                DialogButton("PASTE") { clipboard.getText()?.text?.let { text = it.take(4096) } }
                if (found == null) {
                    if (text.isNotBlank()) {
                        Text("NOT AN EFFECT LINK OR PACKET HEX", style = techLabel(), color = AppColors.Amber)
                    }
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        val timeline = rememberRowFaceTimeline(found.hex)
                        if (timeline != null) PacketRowFace(timeline, side = 48.dp)
                        Column(Modifier.weight(1f)) {
                            Text(name.uppercase(), style = techHeader(), maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(found.hex, style = techLabel(), color = AppColors.CyanDim, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    Text(
                        (verdict?.headline ?: "Could not be checked").uppercase(),
                        style = techLabel(), color = if (playable) AppColors.TextDim else AppColors.Amber,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                        DialogButton("SAVE") {
                            val refusal: String? = app.store.saveCustomPreset(name, found.hex)
                            onDone(refusal ?: "Imported to the library: $name")
                        }
                        DialogButton("LAB") {
                            onLoadInLab(found.hex, name)
                            onDone("Loaded in the Lab: $name")
                        }
                        DialogButton("SEND") {
                            MagicMakerForegroundService.transmit(ctx, found.hex, name)
                            onDone("Sent: $name")
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("CLOSE", style = techLabel()) } },
        containerColor = AppColors.Navy,
    )
}
