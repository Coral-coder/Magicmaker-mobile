package com.magicmaker.android.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.core.LivePacketSection
import com.magicmaker.android.core.LivePacketSort
import com.magicmaker.android.core.MagicClassifier
import com.magicmaker.android.core.MagicPacket
import com.magicmaker.android.core.PacketBuilder
import com.magicmaker.android.core.TxLibrary
import com.magicmaker.android.core.TxQuick
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.service.ServiceState

// TX tab: the transmit library (built-in presets and everything learned) with FAVOURITES and the
// user's FOLDERS on top, a search, the library as a list or a grid of band-face tiles, the TX loop, the
// show PLAYLIST, effect links (share / import) and the last packet sent with AGAIN.
// iOS: TxScreen.swift, plus what the iPhone's VFD TX screen adds (favourites, folders, grid,
// search, playlist, share): Android's Standard theme shows those too.

/** One group of the library list. */
internal data class TxGroup(
    /** What folding goes by: a section's name, [TxGroups.FAVOURITES] or [TxGroups.FOLDER_PREFIX] + name. */
    val key: String,
    val title: String,
    /** A LivePacketSection group (the CLASS filter applies); false for FAVOURITES and folders. */
    val builtIn: Boolean,
    /** The folder's name for a folder group, else null. */
    val folder: String?,
    val packets: List<MagicPacket>,
)

/** The pure rules of the TX library list (unit-tested). */
internal object TxGroups {
    /** Group keys as the iPhone's (VFDTxGroupKeys): they start with "*" so they never match a section. */
    const val FAVOURITES: String = "*FAV"
    const val FOLDER_PREFIX: String = "*F:"

    fun folderKey(name: String): String = FOLDER_PREFIX + name

    /**
     * The library as the list shows it: FAVOURITES, then the folders in name order, then the
     * sections. A favourite / foldered packet also stays in its section. Empty groups are left out.
     */
    fun build(
        all: List<MagicPacket>,
        favourites: Set<String>,
        folders: Map<String, String>,
        visibleSections: Set<LivePacketSection>,
    ): List<TxGroup> {
        val out = ArrayList<TxGroup>()
        val seen = HashSet<String>()
        // One row per packet hex in the user's groups, in library order.
        val unique: List<Pair<String, MagicPacket>> = all.mapNotNull { p ->
            val canonical: String = TxLibrary.canonical(p.hex)
            if (canonical.isEmpty() || !seen.add(canonical)) null else canonical to p
        }
        val favs: List<MagicPacket> = unique.filter { it.first in favourites }.map { it.second }
        if (favs.isNotEmpty()) out.add(TxGroup(FAVOURITES, "FAVOURITES", builtIn = false, folder = null, packets = favs))
        for (name in TxLibrary.folderNames(folders)) {
            val inFolder: List<MagicPacket> = unique.filter { folders[it.first] == name }.map { it.second }
            if (inFolder.isNotEmpty()) out.add(TxGroup(folderKey(name), name.uppercase(), builtIn = false, folder = name, packets = inFolder))
        }
        for ((section, packets) in LivePacketSort.groupedMagicPackets(all)) {
            if (packets.isEmpty() || section !in visibleSections) continue
            out.add(TxGroup(section.name, section.title, builtIn = true, folder = null, packets = packets))
        }
        return out
    }

    /** The whole library filtered by the search text, one row per packet, in library order. */
    fun search(all: List<MagicPacket>, query: String): List<MagicPacket> {
        if (TxQuick.normalized(query).isEmpty()) return emptyList()
        val seen = HashSet<String>()
        return all.filter { p -> TxQuick.matches(p.label, p.hex, query) && seen.add("${p.id}|${p.hex}") }
    }

    /** "LAST: BLUE WAVE" / null when nothing was sent yet. */
    fun lastSentLine(label: String, hex: String): String? {
        if (hex.isEmpty()) return null
        val name: String = label.trim().ifEmpty { hex.take(18) }
        return "LAST: " + name.uppercase()
    }
}

@Composable
private fun TxSmallButton(text: String, color: androidx.compose.ui.graphics.Color = AppColors.Cyan, enabled: Boolean = true, onClick: () -> Unit) {
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.height(28.dp),
        shape = RoundedCornerShape(AppColors.Radius),
        contentPadding = PaddingValues(horizontal = 10.dp, vertical = 0.dp),
    ) { Text(text, style = techLabel(), color = if (enabled) color else AppColors.TextDim, maxLines = 1) }
}

/** The search box: one slim line, a ✕ to clear. */
@Composable
private fun TxSearchField(value: String, onChange: (String) -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(AppColors.Radius)
    Row(
        modifier.height(28.dp).clip(shape).border(0.5.dp, AppColors.PanelLine, shape).padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            if (value.isEmpty()) Text("SEARCH NAME OR HEX", style = techLabel(), color = AppColors.TextDim, maxLines = 1)
            BasicTextField(
                value = value,
                onValueChange = { onChange(it.replace("\n", " ")) },
                singleLine = true,
                textStyle = techLabel().copy(color = AppColors.TextPrimary),
                cursorBrush = SolidColor(AppColors.Cyan),
                modifier = Modifier.fillMaxWidth(),
            )
        }
        if (value.isNotEmpty()) {
            Icon(
                Icons.Default.Close, contentDescription = "Clear search", tint = AppColors.TextDim,
                modifier = Modifier.size(16.dp).clickable { onChange("") },
            )
        }
    }
}

/** A group's header: chevron, title, count, and for a folder its RENAME / DELETE menu. */
@Composable
private fun TxGroupHeader(group: TxGroup, collapsed: Boolean, onToggle: () -> Unit, onRename: () -> Unit, onDelete: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onToggle).padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(if (collapsed) Icons.Default.ExpandMore else Icons.Default.ExpandLess, contentDescription = null, modifier = Modifier.size(16.dp))
        Text(
            if (group.folder != null) "FOLDER · " + group.title else group.title.uppercase(),
            style = techHeader(), maxLines = 1, overflow = TextOverflow.Ellipsis,
            color = if (group.builtIn) AppColors.Cyan else AppColors.Amber,
            modifier = Modifier.weight(1f).padding(start = 4.dp),
        )
        Text(String.format("%03d", group.packets.size), style = techLabel(), color = AppColors.TextDim)
        if (group.folder != null) {
            Box {
                Icon(
                    Icons.Default.MoreVert, contentDescription = "Folder menu", tint = AppColors.TextDim,
                    modifier = Modifier.padding(start = 6.dp).size(18.dp).clickable { menu = true },
                )
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, modifier = Modifier.background(AppColors.Panel)) {
                    DropdownMenuItem(text = { Text("RENAME FOLDER", style = techLabel()) }, onClick = { menu = false; onRename() })
                    DropdownMenuItem(
                        text = { Text("DELETE FOLDER", style = techLabel(), color = AppColors.Error) },
                        onClick = { menu = false; onDelete() },
                    )
                }
            }
        }
    }
}

/** About one grid tile every this much width; never fewer than four across. */
private val TxTileMinWidth: Dp = 64.dp

private fun txGridColumns(width: Dp): Int = maxOf(4, (width / TxTileMinWidth).toInt())

/**
 * A packet as a grid tile: only its band face, playing. A packet with no effect the face can play
 * shows its name instead. A tap sends, a hold opens the menu.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun TxTile(packet: MagicPacket, selected: Boolean, onTap: () -> Unit, onLongPress: () -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(AppColors.Radius)
    Box(
        modifier
            .aspectRatio(1f)
            .clip(shape)
            .background(if (selected) AppColors.Cyan.copy(alpha = 0.12f) else AppColors.Panel.copy(alpha = 0.6f))
            .border(if (selected) 1.dp else 0.5.dp, if (selected) AppColors.Cyan else AppColors.PanelLine, shape)
            .combinedClickable(onClick = onTap, onLongClick = onLongPress)
            .semantics { contentDescription = packet.label }
            .padding(4.dp),
        contentAlignment = Alignment.Center,
    ) {
        if (rememberPacketPlays(packet.hex)) {
            BandLoopFace(packet.hex, Modifier.fillMaxSize(), cells = 19)
        } else {
            Text(
                packet.label.uppercase(), style = techLabel(), maxLines = 3, overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center, color = if (selected) AppColors.Cyan else AppColors.TextPrimary,
            )
        }
    }
}

/** One row of grid tiles, padded out with empty cells so every tile keeps the same width. */
@Composable
private fun TxTileRow(
    row: List<MagicPacket>,
    columns: Int,
    selectedId: Long,
    onTap: (MagicPacket) -> Unit,
    onLongPress: (MagicPacket) -> Unit,
) {
    Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        row.forEach { packet ->
            TxTile(
                packet, selected = packet.id == selectedId,
                onTap = { onTap(packet) },
                onLongPress = { onLongPress(packet) },
                modifier = Modifier.weight(1f),
            )
        }
        repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
    }
}

@Composable
internal fun TransmitTab(app: MagicMakerApp, state: ServiceState.UiState, onLoadInLab: (String, String) -> Unit) {
    val ctx = LocalContext.current
    val storeRev = state.storeRevision
    var visibleSections by remember { mutableStateOf(LivePacketSection.entries.toSet()) }
    var collapsed by remember { mutableStateOf(UiPrefs.loadCollapsedTx(ctx)) }
    var collapsedGroups by remember { mutableStateOf(app.store.getTxCollapsedGroups()) }
    var grid by remember { mutableStateOf(app.store.getTxLibraryGrid()) }
    var search by remember { mutableStateOf("") }
    var recategorizePacket by remember { mutableStateOf<MagicPacket?>(null) }
    var renameTarget by remember { mutableStateOf<MagicPacket?>(null) }
    var deleteTarget by remember { mutableStateOf<MagicPacket?>(null) }
    var actionTarget by remember { mutableStateOf<MagicPacket?>(null) }
    var folderTarget by remember { mutableStateOf<MagicPacket?>(null) }
    var renameFolder by remember { mutableStateOf<String?>(null) }
    var deleteFolder by remember { mutableStateOf<String?>(null) }
    var shareTarget by remember { mutableStateOf<MagicPacket?>(null) }
    var playlistOpen by remember { mutableStateOf(false) }
    var importOpen by remember { mutableStateOf(false) }
    // What the last library action did (added, saved, refused); empty shows the hint.
    var note by remember { mutableStateOf("") }
    var loopOn by remember(state.txLoopEnabled) { mutableStateOf(state.txLoopEnabled) }
    var txLoopSettingsCollapsed by remember { mutableStateOf(UiPrefs.isTxLoopSettingsCollapsed(ctx)) }
    var selectedTxId by remember(state.txLoopPacketId, storeRev) { mutableLongStateOf(state.txLoopPacketId) }
    var intervalSec by remember { mutableFloatStateOf(state.txLoopIntervalMs / 1000f) }
    val wide = isWideLayout()
    val allPackets = remember(storeRev) { app.store.allTransmitPackets() }
    val favourites: Set<String> = remember(storeRev) { app.store.favouriteHexes() }
    val folders: Map<String, String> = remember(storeRev) { app.store.packetFolders() }
    val selectedPacket = allPackets.firstOrNull { it.id == selectedTxId }

    LaunchedEffect(state.txLoopIntervalMs) { intervalSec = state.txLoopIntervalMs / 1000f }

    LaunchedEffect(allPackets) {
        if (selectedTxId >= 0 && allPackets.none { it.id == selectedTxId }) {
            selectedTxId = allPackets.firstOrNull()?.id ?: -1L
        } else if (selectedTxId < 0 && allPackets.isNotEmpty()) {
            selectedTxId = allPackets.first().id
        }
    }

    LaunchedEffect(collapsed) { UiPrefs.saveCollapsedTx(ctx, collapsed) }
    LaunchedEffect(txLoopSettingsCollapsed) { UiPrefs.saveTxLoopSettingsCollapsed(ctx, txLoopSettingsCollapsed) }

    fun onSelectPacket(packet: MagicPacket) {
        selectedTxId = packet.id
        if (!state.running) MagicMakerForegroundService.start(ctx)
        MagicMakerForegroundService.transmit(ctx, packet.hex, packet.label)
        if (loopOn) {
            MagicMakerForegroundService.setTxLoop(
                ctx, enabled = true, packetId = packet.id, intervalMs = (intervalSec * 1000).toLong(),
            )
        }
    }

    fun isCollapsed(group: TxGroup): Boolean =
        if (group.builtIn) LivePacketSection.entries.firstOrNull { it.name == group.key }?.let { it in collapsed } ?: false
        else group.key in collapsedGroups

    fun toggleCollapsed(group: TxGroup) {
        if (group.builtIn) {
            val section = LivePacketSection.entries.firstOrNull { it.name == group.key } ?: return
            collapsed = if (section in collapsed) collapsed - section else collapsed + section
        } else {
            val next: Set<String> = if (group.key in collapsedGroups) collapsedGroups - group.key else collapsedGroups + group.key
            collapsedGroups = next
            app.store.saveTxCollapsedGroups(next)
        }
    }

    val groups: List<TxGroup> = remember(allPackets, favourites, folders, visibleSections) {
        TxGroups.build(allPackets, favourites, folders, visibleSections)
    }
    val searching: Boolean = TxQuick.normalized(search).isNotEmpty()
    val found: List<MagicPacket> = remember(allPackets, search) { TxGroups.search(allPackets, search) }
    val lastLine: String? = TxGroups.lastSentLine(state.lastSentLabel, state.lastSentHex)

    @Composable
    fun PacketRow(packet: MagicPacket) {
        val starred: Boolean = TxLibrary.canonical(packet.hex) in favourites
        val subtitle = if (packet.colors.isNotBlank()) "${packet.category.name} · ${packet.colors}" else packet.category.name
        SwipePacketRow(
            label = packet.label,
            hex = packet.hex,
            subtitle = subtitle,
            selected = packet.id == selectedTxId,
            onTap = { onSelectPacket(packet) },
            onDelete = { deleteTarget = packet },
            onPromote = { recategorizePacket = packet },
            onLongPress = { actionTarget = packet },
            dismissOnDelete = false,
            trailing = {
                IconButton(onClick = { app.store.setFavourite(packet.hex, !starred) }, modifier = Modifier.size(32.dp)) {
                    Icon(
                        if (starred) Icons.Default.Star else Icons.Default.StarBorder,
                        contentDescription = if (starred) "Remove from favourites" else "Add to favourites",
                        tint = if (starred) AppColors.Amber else AppColors.TextDim,
                        modifier = Modifier.size(18.dp),
                    )
                }
            },
        )
    }

    WideScreenColumns(
        controls = {
          Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = AppDimens.pad),
                horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
            ) {
                TxSmallButton("VIBRATE") { MagicMakerForegroundService.vibrate(ctx) }
                TxSmallButton("INTERROGATE") {
                    MagicMakerForegroundService.transmit(ctx, PacketBuilder.WAKEUP_PING, "Interrogate")
                }
                TxSmallButton(
                    if (state.playlistEnabled) "PLAYLIST ${state.playlistIndex + 1}/${state.playlistCount} ▶" else "PLAYLIST ${state.playlistCount}",
                    color = if (state.playlistEnabled) AppColors.Amber else AppColors.Cyan,
                ) { playlistOpen = true }
                TxSmallButton("IMPORT LINK") { importOpen = true }
            }
            if (lastLine != null) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = AppDimens.pad),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
                ) {
                    Text(
                        lastLine, style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        color = if (state.sendFailed) AppColors.Amber else AppColors.TextDim, modifier = Modifier.weight(1f),
                    )
                    TxSmallButton("AGAIN") { MagicMakerForegroundService.resendLast(ctx) }
                }
            }
            Box(Modifier.padding(horizontal = AppDimens.pad)) {
                TxLoopSettingsSection(
                    collapsed = txLoopSettingsCollapsed,
                    onToggleCollapsed = { txLoopSettingsCollapsed = !txLoopSettingsCollapsed },
                    loopOn = loopOn,
                    onLoopOnChange = { enabled ->
                        loopOn = enabled
                        if (enabled && !state.running) MagicMakerForegroundService.start(ctx)
                        if (selectedTxId >= 0) {
                            MagicMakerForegroundService.setTxLoop(
                                ctx, enabled = enabled, packetId = selectedTxId, intervalMs = (intervalSec * 1000).toLong(),
                            )
                        }
                    },
                    loopEnabled = selectedTxId >= 0,
                    intervalSec = intervalSec,
                    onIntervalCommit = { sec ->
                        intervalSec = sec
                        if (loopOn && selectedTxId >= 0) {
                            MagicMakerForegroundService.setTxLoop(
                                ctx, enabled = true, packetId = selectedTxId, intervalMs = (sec * 1000).toLong(),
                            )
                        }
                    },
                    statusLabel = when {
                        loopOn && state.loopWhenEffectEnds && selectedPacket != null -> "ON · ${selectedPacket.label.uppercase()}"
                        loopOn && selectedPacket != null ->
                            "ON · ${"%.1f".format(intervalSec)}S · ${selectedPacket.label.uppercase()}"
                        loopOn -> "ON · ${"%.1f".format(intervalSec)}S"
                        else -> null
                    },
                    whenEffectEnds = state.loopWhenEffectEnds,
                    // The service keeps the choice and re-paces a running loop at once.
                    onWhenEffectEndsChange = { on -> MagicMakerForegroundService.setLoopWhenEffectEnds(ctx, on) },
                )
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = AppDimens.pad),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
            ) {
                TxSearchField(search, { search = it }, Modifier.weight(1f))
                SectionFilterDropdown(visibleSections) { section ->
                    visibleSections = if (section in visibleSections) visibleSections - section else visibleSections + section
                }
                TxSmallButton(if (grid) "GRID" else "LIST") {
                    grid = !grid
                    app.store.saveTxLibraryGrid(grid)
                }
            }
            Text(
                when {
                    note.isNotEmpty() -> note.uppercase()
                    searching -> TxQuick.foundText(found.size)
                    else -> "TAP TX · HOLD MENU · ★ FAVOURITE · SWIPE ← DEL · SWIPE → RECAT"
                },
                style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis,
                color = if (note.isNotEmpty()) AppColors.Cyan else AppColors.TextDim,
                modifier = Modifier.padding(horizontal = AppDimens.pad),
            )
          }
        },
        content = {
            HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
            if (allPackets.isEmpty()) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text("NO TX LIBRARY — RUN RX SESSION", style = techLabel(), color = AppColors.TextDim)
                }
            } else {
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    val columns: Int = txGridColumns(maxWidth - AppDimens.pad * 2)
                    LazyColumn(contentPadding = PaddingValues(horizontal = AppDimens.pad)) {
                        if (searching) {
                            if (grid) {
                                items(found.chunked(columns), key = { row -> "s-grid-${row.first().id}-${row.first().hex}" }) { row ->
                                    TxTileRow(row, columns, selectedTxId, onTap = { onSelectPacket(it) }, onLongPress = { actionTarget = it })
                                }
                            } else {
                                items(found, key = { "s-${it.id}-${it.hex}" }) { packet -> PacketRow(packet) }
                            }
                            return@LazyColumn
                        }
                        groups.forEach { group ->
                            val folded = isCollapsed(group)
                            item(key = "tx-${group.key}") {
                                TxGroupHeader(
                                    group, folded,
                                    onToggle = { toggleCollapsed(group) },
                                    onRename = { renameFolder = group.folder },
                                    onDelete = { deleteFolder = group.folder },
                                )
                            }
                            if (folded) return@forEach
                            if (grid) {
                                // GRID: every group as tiles of just the band face.
                                items(group.packets.chunked(columns), key = { row -> "tx-grid-${group.key}-${row.first().id}-${row.first().hex}" }) { row ->
                                    TxTileRow(row, columns, selectedTxId, onTap = { onSelectPacket(it) }, onLongPress = { actionTarget = it })
                                }
                            } else if (wide) {
                                items(group.packets.chunked(2), key = { row -> "tx-${group.key}-${row.first().id}-${row.first().hex}" }) { row ->
                                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(AppDimens.gap)) {
                                        row.forEach { packet -> Box(Modifier.weight(1f)) { PacketRow(packet) } }
                                        if (row.size == 1) Spacer(Modifier.weight(1f))
                                    }
                                }
                            } else {
                                items(group.packets, key = { "tx-${group.key}-${it.id}-${it.hex}" }) { packet -> PacketRow(packet) }
                            }
                        }
                    }
                }
            }
        },
    )

    if (playlistOpen) {
        PlaylistDialog(app, state, onDismiss = { playlistOpen = false })
    }

    if (importOpen) {
        EffectLinkImportDialog(
            app = app,
            initialText = "",
            onLoadInLab = onLoadInLab,
            onDismiss = { importOpen = false },
            onDone = { text -> note = text; importOpen = false },
        )
    }

    shareTarget?.let { packet ->
        EffectLinkShareDialog(label = packet.label, hex = packet.hex, onDismiss = { shareTarget = null })
    }

    folderTarget?.let { packet ->
        FolderPickerDialog(
            label = packet.label,
            current = folders[TxLibrary.canonical(packet.hex)],
            names = remember(folders) { TxLibrary.folderNames(folders) },
            onDismiss = { folderTarget = null },
            onPick = { name ->
                app.store.setFolder(packet.hex, name)
                note = if (name == null) "Taken out of its folder: ${packet.label}" else "In folder ${TxLibrary.folderName(name)}: ${packet.label}"
                folderTarget = null
            },
        )
    }

    renameFolder?.let { name ->
        RenameDialog(
            currentLabel = name,
            title = "Rename folder",
            onDismiss = { renameFolder = null },
            onConfirm = { typed ->
                val ok: Boolean = app.store.renameFolder(name, typed)
                if (ok) {
                    // The folded state follows the folder to its new name.
                    val oldKey = TxGroups.folderKey(name)
                    if (oldKey in collapsedGroups) {
                        val next = collapsedGroups - oldKey + TxGroups.folderKey(TxLibrary.folderName(typed))
                        collapsedGroups = next
                        app.store.saveTxCollapsedGroups(next)
                    }
                }
                note = if (ok) "Folder renamed: ${TxLibrary.folderName(typed)}" else "Folder not renamed"
                renameFolder = null
            },
        )
    }

    deleteFolder?.let { name ->
        ConfirmDeleteDialog(
            title = "Delete folder?",
            label = "$name — its packets stay in the library",
            onDismiss = { deleteFolder = null },
            onConfirm = {
                val ok: Boolean = app.store.deleteFolder(name)
                note = if (ok) "Folder deleted: $name" else "Folder not deleted"
                deleteFolder = null
            },
        )
    }

    recategorizePacket?.let { packet ->
        CategoryPickerDialog(
            label = packet.label,
            onDismiss = { recategorizePacket = null },
            onPick = { category ->
                app.store.recategorizePacket(packet.id, category)
                recategorizePacket = null
            },
        )
    }

    renameTarget?.let { packet ->
        RenameDialog(
            currentLabel = packet.label,
            onDismiss = { renameTarget = null },
            onConfirm = { newLabel ->
                app.store.renamePacket(packet.id, newLabel)
                renameTarget = null
            },
        )
    }

    deleteTarget?.let { packet ->
        ConfirmDeleteDialog(
            title = "Delete from TX library?",
            label = packet.label,
            hex = packet.hex,
            onDismiss = { deleteTarget = null },
            onConfirm = {
                app.store.deletePacketById(packet.id)
                deleteTarget = null
            },
        )
    }

    actionTarget?.let { packet ->
        val colors = packet.colors.ifBlank { MagicClassifier.classify(packet.hex)?.colors.orEmpty() }
        val canonical: String = TxLibrary.canonical(packet.hex)
        val starred: Boolean = canonical in favourites
        val folder: String? = folders[canonical]
        PacketActionSheet(
            title = packet.label,
            hex = packet.hex,
            subtitle = if (folder != null) "${packet.category.name} · FOLDER $folder" else packet.category.name,
            colors = colors,
            actions = listOf(
                PacketAction("Transmit") { onSelectPacket(packet); actionTarget = null },
                PacketAction("Load in Lab") { onLoadInLab(packet.hex, packet.label); actionTarget = null },
                PacketAction(if (starred) "Remove from favourites" else "Add to favourites") {
                    app.store.setFavourite(packet.hex, !starred)
                    actionTarget = null
                },
                PacketAction(if (folder != null) "Folder: $folder · change" else "Put in a folder") {
                    folderTarget = packet
                    actionTarget = null
                },
                PacketAction("Add to playlist") {
                    val refusal: String? = app.store.addToPlaylist(packet.label, packet.hex)
                    note = refusal ?: "Playlist ${app.store.playlist().size}: + ${packet.label}"
                    actionTarget = null
                },
                PacketAction("Share link") { shareTarget = packet; actionTarget = null },
                PacketAction("Rename") { renameTarget = packet; actionTarget = null },
                PacketAction("Recategorize") { recategorizePacket = packet; actionTarget = null },
                PacketAction("Delete", destructive = true) { deleteTarget = packet; actionTarget = null },
            ),
            onDismiss = { actionTarget = null },
        )
    }
}
