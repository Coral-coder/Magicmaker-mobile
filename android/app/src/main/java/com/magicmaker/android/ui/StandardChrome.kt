package com.magicmaker.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.magicmaker.android.core.TxQuick
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.service.ServiceState
import kotlinx.coroutines.delay

// The Standard theme's frame around every tab: the fixed two-row tab bar (iOS MMGridTabBar,
// SharedViews.swift) and the ON AIR bar above it.

/** One cell of [MMGridTabBar]. */
data class GridTabItem(val label: String, val icon: ImageVector)

/** The tabs cut into rows of [columns], in order (the last row may be short). */
internal fun <T> gridTabRows(tabs: List<T>, columns: Int): List<List<T>> =
    if (tabs.isEmpty()) emptyList() else tabs.chunked(maxOf(1, columns))

/**
 * A tab bar that never scrolls: every tab is always on screen, in rows of [columns] equal cells
 * (ten tabs in two rows of five), like the VFD theme's tab bar. The selected tab is in the accent
 * colour with a lit top edge and a faint filled cell.
 */
@Composable
fun MMGridTabBar(
    tabs: List<GridTabItem>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier,
    columns: Int = 5,
) {
    val cols: Int = maxOf(1, columns)
    val rows: List<List<IndexedValue<GridTabItem>>> = gridTabRows(tabs.withIndex().toList(), cols)
    Column(modifier.fillMaxWidth().background(AppColors.Panel)) {
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        rows.forEach { row ->
            Row(Modifier.fillMaxWidth()) {
                row.forEach { (index, item) ->
                    GridTabCell(item, selected = index == selectedIndex, onClick = { onSelect(index) }, modifier = Modifier.weight(1f))
                }
                // A short last row is padded with empty cells so the columns line up.
                repeat(cols - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

@Composable
private fun GridTabCell(item: GridTabItem, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val tint: Color = if (selected) AppColors.Cyan else AppColors.TextDim
    val shape = RoundedCornerShape(bottomStart = AppColors.Radius, bottomEnd = AppColors.Radius)
    Column(
        modifier
            .clip(shape)
            .background(if (selected) AppColors.Cyan.copy(alpha = 0.10f) else Color.Transparent)
            .clickable(role = Role.Tab, onClick = onClick)
            .semantics { this.selected = selected },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(Modifier.fillMaxWidth().height(1.5.dp).background(if (selected) AppColors.Cyan else Color.Transparent))
        Spacer(Modifier.height(4.dp))
        Icon(item.icon, contentDescription = null, tint = tint, modifier = Modifier.size(16.dp))
        Text(
            item.label, style = techLabel(), color = tint, maxLines = 1, softWrap = false,
            overflow = TextOverflow.Clip, modifier = Modifier.padding(horizontal = 2.dp),
        )
        Spacer(Modifier.height(4.dp))
    }
}

/**
 * Windows-style taskbar for the standard theme: a START button that toggles a Windows-style Start
 * menu anchored directly above it, open window chips with close (×) buttons, and an optional split
 * toggle in wide landscape mode.
 */
@Composable
fun MMTaskBar(
    tabs: List<GridTabItem>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
    recent: List<Int> = emptyList(),
    onCloseTab: ((Int) -> Unit)? = null,
    canSplit: Boolean = false,
    splitOpen: Boolean = false,
    onToggleSplit: (() -> Unit)? = null,
    onOpenInSplit: ((Int) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    var open by remember { mutableStateOf(false) }
    // Bumped each time the START menu opens, to play the Starlight flourish over the button.
    var flourish by remember { mutableStateOf(0) }
    // Up to the four open windows (most recent first; the current tab is active).
    val shown: List<Int> = run {
        val base: List<Int> = if (recent.isNotEmpty()) recent else listOf(selectedIndex)
        val out = ArrayList<Int>()
        for (i in base) {
            if (i in tabs.indices && i !in out) out.add(i)
            if (out.size == 4) break
        }
        if (out.isEmpty() && selectedIndex in tabs.indices) out.add(selectedIndex)
        out
    }
    Column(modifier.fillMaxWidth().background(AppColors.Panel)) {
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        Row(
            Modifier.fillMaxWidth().padding(horizontal = AppDimens.pad, vertical = AppDimens.gap),
            horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box {
                val startShape = RoundedCornerShape(AppColors.Radius)
                Text(
                    "START",
                    style = techLabel().copy(fontSize = 11.sp),
                    color = if (open) AppColors.Cyan else AppColors.Navy,
                    maxLines = 1,
                    softWrap = false,
                    modifier = Modifier
                        .clip(startShape)
                        .then(
                            if (open) Modifier.background(AppColors.Navy).border(1.5.dp, AppColors.Cyan, startShape)
                            else Modifier.background(AppColors.Cyan),
                        )
                        .clickable(role = Role.Button) {
                            open = !open
                            if (open) flourish++
                        }
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                )
                DropdownMenu(
                    expanded = open,
                    onDismissRequest = { open = false },
                    modifier = Modifier
                        .background(AppColors.Panel)
                        .border(1.dp, AppColors.Cyan, RoundedCornerShape(AppColors.Radius)),
                ) {
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .background(AppColors.Cyan)
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                    ) {
                        Text("START", style = techLabel().copy(fontSize = 11.sp), color = AppColors.Navy)
                    }
                    tabs.forEachIndexed { index, item ->
                        val activeItem: Boolean = index == selectedIndex
                        DropdownMenuItem(
                            leadingIcon = {
                                Icon(
                                    item.icon,
                                    contentDescription = null,
                                    tint = if (activeItem) AppColors.Cyan else AppColors.TextDim,
                                    modifier = Modifier.size(16.dp),
                                )
                            },
                            text = {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        item.label,
                                        style = techLabel(),
                                        color = if (activeItem) AppColors.Cyan else AppColors.TextPrimary,
                                        modifier = Modifier.weight(1f),
                                    )
                                    if (canSplit && onOpenInSplit != null) {
                                        Text(
                                            "SPLIT",
                                            style = techLabel().copy(fontSize = 9.sp),
                                            color = AppColors.Amber,
                                            modifier = Modifier
                                                .clickable {
                                                    open = false
                                                    onOpenInSplit(index)
                                                }
                                                .padding(horizontal = 6.dp, vertical = 2.dp),
                                        )
                                    }
                                }
                            },
                            onClick = {
                                open = false
                                onSelect(index)
                            },
                        )
                    }
                }
                StarlightFlourish(trigger = flourish, modifier = Modifier.matchParentSize())
            }
            shown.forEach { index ->
                val active: Boolean = index == selectedIndex
                val shape = RoundedCornerShape(AppColors.Radius)
                val canClose: Boolean = onCloseTab != null && shown.size > 1
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .clip(shape)
                        .then(
                            if (active) Modifier.background(AppColors.Cyan)
                            else Modifier.border(1.dp, AppColors.PanelLine, shape),
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        tabs.getOrNull(index)?.label ?: "",
                        style = techLabel().copy(fontSize = 11.sp),
                        color = if (active) AppColors.Navy else AppColors.Cyan,
                        maxLines = 1,
                        softWrap = false,
                        overflow = TextOverflow.Clip,
                        modifier = Modifier
                            .weight(1f)
                            .clickable(role = Role.Button) { onSelect(index) }
                            .padding(start = 6.dp, end = if (canClose) 2.dp else 6.dp, top = 4.dp, bottom = 4.dp),
                    )
                    if (canClose) {
                        Text(
                            "×",
                            style = techLabel().copy(fontSize = 12.sp),
                            color = if (active) AppColors.Navy.copy(alpha = 0.85f) else AppColors.TextDim,
                            modifier = Modifier
                                .clickable(role = Role.Button) { onCloseTab?.invoke(index) }
                                .padding(horizontal = 5.dp, vertical = 3.dp),
                        )
                    }
                }
            }
            if (canSplit && onToggleSplit != null) {
                val splitShape = RoundedCornerShape(AppColors.Radius)
                Text(
                    if (splitOpen) "2P" else "1P",
                    style = techLabel().copy(fontSize = 10.sp),
                    color = if (splitOpen) AppColors.Navy else AppColors.Cyan,
                    modifier = Modifier
                        .clip(splitShape)
                        .then(
                            if (splitOpen) Modifier.background(AppColors.Cyan)
                            else Modifier.border(1.dp, AppColors.PanelLine, splitShape),
                        )
                        .clickable(role = Role.Button, onClick = onToggleSplit)
                        .padding(horizontal = 7.dp, vertical = 4.dp),
                )
            }
        }
    }
}

/** "4 S LEFT" for the time an effect still plays, or null when not known / over. */
internal fun onAirLeftText(leftMs: Long?): String? {
    if (leftMs == null || leftMs <= 0L) return null
    val seconds: Long = (leftMs + 999L) / 1000L
    return "$seconds S LEFT"
}

@Composable
private fun OnAirButton(text: String, color: Color, onClick: () -> Unit) {
    val shape = RoundedCornerShape(AppColors.Radius)
    Text(
        text, style = techLabel(), color = color, maxLines = 1,
        modifier = Modifier
            .clip(shape)
            .border(0.5.dp, color.copy(alpha = 0.7f), shape)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 5.dp),
    )
}

/**
 * ON AIR: what this phone is sending now (a single send, the TX loop, the wand loop, the show,
 * the playlist or a replay), on every tab, with AGAIN (send the last packet once more), SKIP
 * (the show's next effect) and STOP (everything that repeats). Hidden while nothing is on air.
 */
@Composable
fun OnAirBar(state: ServiceState.UiState, modifier: Modifier = Modifier) {
    val ctx = LocalContext.current
    // A single send leaves the bar by itself after a few seconds: look again four times a second.
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(250)
            now = System.currentTimeMillis()
        }
    }
    val on: TxQuick.OnAirState = ServiceState.onAirState(state, now)
    val line: TxQuick.OnAirLine = TxQuick.onAirLine(on) ?: return
    val left: String? = onAirLeftText(ServiceState.onAirTimeLeftMs(state, now))
    val failed: Boolean = on.sendFailed
    Column(modifier.fillMaxWidth().background(AppColors.Panel)) {
        HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
        Row(
            Modifier.fillMaxWidth().padding(horizontal = AppDimens.pad, vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(AppDimens.gap),
        ) {
            Column(Modifier.weight(1f)) {
                Text(
                    line.text.uppercase(), style = techLabel(), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    color = if (failed) AppColors.Amber else AppColors.Cyan,
                )
                if (left != null) {
                    Text(left, style = techLabel(), color = AppColors.TextDim, maxLines = 1)
                }
            }
            if (state.lastSentHex.isNotEmpty()) {
                OnAirButton("AGAIN", AppColors.Cyan) { MagicMakerForegroundService.resendLast(ctx) }
            }
            if (on.showOn) {
                OnAirButton("SKIP", AppColors.Cyan) { MagicMakerForegroundService.skipShow(ctx) }
            }
            if (TxQuick.running(on)) {
                OnAirButton("STOP", AppColors.Amber) { MagicMakerForegroundService.stopAll(ctx) }
            }
        }
    }
}
