package com.magicmaker.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandEngine
import com.magicmaker.android.core.BandFrameGenerator
import com.magicmaker.android.core.BandParam
import com.magicmaker.android.core.BandParams
import com.magicmaker.android.core.BandPattern
import com.magicmaker.android.core.BandStored
import com.magicmaker.android.core.BandTimeline
import com.magicmaker.android.core.BandVariations
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.LabSummary
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

// The Lab's picture editors and pages (Standard theme): the option gallery where every choice
// plays its own animation, LAST EDITS, COMPARE, MORE LIKE THIS, the gradients and the sequences
// as pictures, and BUILD A LONG EFFECT. The Compose side of what iOS VFDLabScreen draws for the
// same things; every change goes back to the composer as a whole new packet.

private val labBad: Color @Composable get() = MaterialTheme.colorScheme.error

/** A page over the Lab: a bordered panel with a title and CLOSE. */
@Composable
internal fun LabPage(title: String, onDismiss: () -> Unit, tall: Boolean = true, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(
            (if (tall) Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.9f) else Modifier.fillMaxWidth(0.96f))
                .clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(title.uppercase(), style = techHeader(), color = AppColors.Cyan, modifier = Modifier.weight(1f))
                TextButton(onClick = onDismiss) { Text("CLOSE", style = techLabel()) }
            }
            content()
        }
    }
}

/** A full-width outlined action ("+ ADD SCENE"). */
@Composable
internal fun LabGhostButton(title: String, modifier: Modifier = Modifier.fillMaxWidth(), enabled: Boolean = true, onClick: () -> Unit) {
    Box(
        modifier.clip(RoundedCornerShape(5.dp))
            .border(1.dp, if (enabled) AppColors.CyanDim else AppColors.PanelLine, RoundedCornerShape(5.dp))
            .clickable(enabled = enabled, onClick = onClick).padding(horizontal = 8.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center,
    ) { Text(title, style = techLabel(), color = if (enabled) AppColors.Cyan else AppColors.TextDim, textAlign = TextAlign.Center) }
}

// MARK: - Option gallery

/**
 * Every choice of one setting as a live band face: each tile plays the packet as it would be
 * with that choice ([make]; null = it does not fit, the tile is dimmed), the current one framed.
 * [extras] are further actions under the grid ("TYPE A BYTE…").
 */
@Composable
internal fun LabOptionGalleryDialog(
    title: String,
    note: String,
    options: List<Pair<Int, String>>,
    current: Int,
    make: (Int) -> String?,
    extras: List<Pair<String, () -> Unit>> = emptyList(),
    onPick: (Int) -> Unit,
    onDismiss: () -> Unit,
) {
    // Worked out once, off the main thread: a setting can have a hundred choices.
    val made: List<String?>? by produceState<List<String?>?>(initialValue = null, options) {
        value = withContext(Dispatchers.Default) { options.map { o -> runCatching { make(o.first) }.getOrNull() } }
    }
    LabPage(title, onDismiss) {
        if (note.isNotEmpty()) Text(note, style = techLabel(), color = AppColors.TextDim)
        val tiles = made
        if (tiles == null) {
            Text("WORKING OUT EVERY CHOICE…", style = techLabel(), color = AppColors.TextDim, modifier = Modifier.weight(1f))
        } else {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(92.dp), modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                itemsIndexed(options) { i, option ->
                    val hex = tiles.getOrNull(i)
                    val selected = option.first == current
                    Column(
                        Modifier.clip(RoundedCornerShape(8.dp)).background(AppColors.Panel.copy(alpha = if (hex == null) 0.4f else 1f))
                            .border(if (selected) 2.dp else 1.dp, if (selected) AppColors.Cyan else AppColors.PanelLine, RoundedCornerShape(8.dp))
                            .clickable(enabled = hex != null) { onPick(option.first) }.padding(6.dp),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (hex != null) LabBandTile(hex, Modifier.size(64.dp))
                        else Box(Modifier.size(64.dp), contentAlignment = Alignment.Center) {
                            Text("NO ROOM", style = techLabel(), color = AppColors.TextDim)
                        }
                        Text(option.second.uppercase(), style = techLabel(), color = if (selected) AppColors.Cyan else AppColors.TextPrimary,
                            maxLines = 3, minLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
                    }
                }
            }
        }
        extras.forEach { (label, action) -> LabGhostButton(label, onClick = action) }
    }
}

// MARK: - LAST EDITS

/**
 * LAST EDITS: the last packets the Lab held as small playing faces, the newest at the right and
 * the one the builder holds now framed. A tap goes back to that packet.
 */
@Composable
internal fun LabLastEditsRow(history: List<String>, packet: String, onPick: (String) -> Unit) {
    if (history.size < 2) return
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("LAST EDITS", style = techLabel(), color = AppColors.TextDim)
        history.takeLast(LabSummary.historyLimit).forEach { item ->
            val now = item == packet
            Box(
                Modifier.clip(RoundedCornerShape(4.dp))
                    .border(if (now) 2.dp else 1.dp, if (now) AppColors.Cyan else AppColors.PanelLine, RoundedCornerShape(4.dp))
                    .clickable(enabled = !now) { onPick(item) }.padding(3.dp),
            ) { BandLoopFace(item, Modifier.size(30.dp), cells = 19) }
        }
    }
}

// MARK: - COMPARE

/**
 * COMPARE: BEFORE (the packet before the last change, what UNDO restores) and NOW side by side,
 * each a large live face over the band's verdict, with KEEP and SEND under each.
 */
@Composable
internal fun LabCompareDialog(
    before: String, now: String,
    onKeepBefore: () -> Unit,
    onSend: ((String, String) -> Unit)?,
    onDismiss: () -> Unit,
) {
    LabPage("COMPARE", onDismiss, tall = false) {
        if (before.isEmpty() || before == now) {
            Text("Nothing to compare yet. Change something in the packet, then COMPARE shows the packet before the change beside the new one.",
                style = techLabel(), color = AppColors.TextPrimary)
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(Triple("BEFORE", before, false), Triple("NOW", now, true)).forEach { (title, hex, isNow) ->
                    val check = remember(hex) { BandCheck.check(hex, true) }
                    val line = remember(hex) { runCatching { LabSummary.oneLine(hex) }.getOrDefault("") }
                    Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(title, style = techLabel(), color = if (isNow) AppColors.Cyan else AppColors.TextPrimary)
                        BandLoopFace(hex, Modifier.fillMaxWidth(0.8f), cells = 55, outline = true, spill = true)
                        Text(check.headline.uppercase(), style = techLabel(),
                            color = if (check.level == BandCheck.Level.bad) labBad else AppColors.Cyan, maxLines = 4, overflow = TextOverflow.Ellipsis)
                        Text(line, style = techLabel(), color = AppColors.TextDim, maxLines = 3, overflow = TextOverflow.Ellipsis)
                        if (isNow) {
                            Button(onClick = onDismiss, modifier = Modifier.fillMaxWidth().height(34.dp), contentPadding = PaddingValues(0.dp),
                                colors = ButtonDefaults.buttonColors(containerColor = AppColors.Cyan, contentColor = AppColors.Navy)) {
                                Text("KEEP NOW", style = techLabel())
                            }
                        } else {
                            OutlinedButton(onClick = onKeepBefore, modifier = Modifier.fillMaxWidth().height(34.dp), contentPadding = PaddingValues(0.dp)) {
                                Text("KEEP BEFORE", style = techLabel())
                            }
                        }
                        if (onSend != null) {
                            OutlinedButton(onClick = { onSend(hex, if (isNow) "Lab · now" else "Lab · before") },
                                modifier = Modifier.fillMaxWidth().height(34.dp), contentPadding = PaddingValues(0.dp)) {
                                Text(if (isNow) "SEND NOW" else "SEND BEFORE", style = techLabel())
                            }
                        }
                    }
                }
            }
            Text("SEND each one to the band to judge it for real. KEEP BEFORE is UNDO: the packet you leave stays one UNDO away.",
                style = techLabel(), color = AppColors.TextDim)
        }
    }
}

// MARK: - MORE LIKE THIS

/**
 * MORE LIKE THIS: variations of the packet (BandVariations), each playing, each named by what
 * changed. A tap takes one; AGAIN makes a new set.
 */
@Composable
internal fun LabVariationsDialog(packet: String, onPick: (BandVariations.Made) -> Unit, onDismiss: () -> Unit) {
    var round by remember { mutableIntStateOf(0) }
    val made: List<BandVariations.Made>? by produceState<List<BandVariations.Made>?>(initialValue = null, packet, round) {
        value = null
        value = withContext(Dispatchers.Default) { runCatching { BandVariations.of(packet, 8) }.getOrDefault(emptyList()) }
    }
    LabPage("MORE LIKE THIS", onDismiss) {
        val list = made
        if (list == null) {
            Text("MAKING VARIATIONS…", style = techLabel(), color = AppColors.TextDim, modifier = Modifier.weight(1f))
        } else if (list.isEmpty()) {
            Text("No variations of this packet: it has no effect the band plays, or nothing in it can be varied.",
                style = techLabel(), color = AppColors.TextPrimary, modifier = Modifier.weight(1f))
        } else {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(100.dp), modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                itemsIndexed(list) { _, v ->
                    Column(
                        Modifier.clip(RoundedCornerShape(8.dp)).background(AppColors.Panel)
                            .border(1.dp, AppColors.PanelLine, RoundedCornerShape(8.dp)).clickable { onPick(v) }.padding(6.dp),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        LabBandTile(v.hex, Modifier.size(72.dp))
                        Text(v.label.uppercase(), style = techLabel(), color = AppColors.TextPrimary, maxLines = 3, minLines = 2,
                            overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
                    }
                }
            }
        }
        LabGhostButton("AGAIN — NEW VARIATIONS") { round += 1 }
        Text("Each one plays, lights and differs from this packet. Picking one makes it the Lab's packet; UNDO brings this one back.",
            style = techLabel(), color = AppColors.TextDim)
    }
}

// MARK: - Gradients as pictures

/** Palette entries as one strip of colour blocks (an OFF entry is an empty box). */
@Composable
internal fun LabColourStrip(entries: List<Int>, modifier: Modifier = Modifier) {
    Row(modifier.height(10.dp).clip(RoundedCornerShape(2.dp)).border(0.5.dp, AppColors.PanelLine, RoundedCornerShape(2.dp))) {
        entries.take(32).forEach { e ->
            Box(Modifier.weight(1f).fillMaxHeight().background(if (e == 0x1D) AppColors.Navy else labSwatchColor(e)))
        }
    }
}

private fun rgbBlock(rgb: List<Int>): Color {
    val d = BandComposer.led(BandComposer.SlotRGB(rgb.getOrElse(0) { 0 }, rgb.getOrElse(1) { 0 }, rgb.getOrElse(2) { 0 })).display()
    return Color(d.first.toFloat().coerceIn(0f, 1f), d.second.toFloat().coerceIn(0f, 1f), d.third.toFloat().coerceIn(0f, 1f))
}

/**
 * EVERY PARAMETER → Gradients, as pictures: gradient 1 and 2 each with the strip of colours its
 * selector picks, then YOUR GRADIENT A and B as colour blocks (a tap on a block opens the colour
 * grid), with ADD COLOUR / REMOVE LAST. The selector rows themselves are the parameter rows the
 * caller draws under this.
 */
@Composable
internal fun LabGradientRows(packet: String, now: IntArray, say: (String) -> Unit, apply: (String?, String) -> Unit,
                             setParam: (Int, Int) -> Unit) {
    val a = remember(packet) { BandComposer.gradient(packet, 0) }
    val b = remember(packet) { BandComposer.gradient(packet, 1) }
    var picking by remember { mutableStateOf<Pair<Int, Int>?>(null) }

    fun applyGradient(which: Int, colours: List<Int>, msg: String) {
        val next = BandComposer.settingGradient(packet, which, colours)
        if (next != null) apply(next, msg) else say("No room left in the packet for that gradient — remove a step first")
    }

    listOf(0x0E, 0x0F).forEachIndexed { n, id ->
        if (id < now.size) {
            val value = now[id]
            val shown = remember(packet, value) { BandComposer.gradientColours(packet, value) }
            Column(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)).background(AppColors.Panel).padding(horizontal = 8.dp, vertical = 5.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(("Gradient ${n + 1} shows: " + BandParams.selectorText(value)).uppercase(), style = techLabel(), color = AppColors.Cyan,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (shown != null) {
                    LabColourStrip(shown, Modifier.fillMaxWidth())
                } else {
                    // The RGB gradient (7F): one to three colours of its own.
                    val rgb = remember(packet) { BandComposer.rgbGradient(packet) }
                    Row(Modifier.fillMaxWidth().height(10.dp)) {
                        rgb.forEach { c -> Box(Modifier.weight(1f).fillMaxHeight().background(rgbBlock(c))) }
                    }
                }
            }
        }
    }
    listOf(a, b).forEachIndexed { which, entries ->
        if (entries.isNotEmpty()) {
            val letter = if (which == 0) "A" else "B"
            val selector = if (which == 0) 0xFF else 0xFE
            val users = ArrayList<String>()
            if (0x0E < now.size && now[0x0E] == selector) users.add("GRADIENT 1")
            if (0x0F < now.size && now[0x0F] == selector) users.add("GRADIENT 2")
            val head = "YOUR GRADIENT $letter · ${entries.size} COLOUR" + (if (entries.size == 1) "" else "S") +
                (if (users.isEmpty()) " · NOT USED" else " · USED BY " + users.joinToString(" + "))
            Text(head, style = techLabel(), color = if (users.isEmpty()) AppColors.TextPrimary else AppColors.Cyan)
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                entries.forEachIndexed { position, entry ->
                    val fill = if (entry == 0x1D) AppColors.Navy else labSwatchColor(entry)
                    val luma = 0.299f * fill.red + 0.587f * fill.green + 0.114f * fill.blue
                    Box(
                        Modifier.weight(1f).height(34.dp).clip(RoundedCornerShape(4.dp)).background(fill)
                            .border(0.5.dp, AppColors.PanelLine, RoundedCornerShape(4.dp)).clickable { picking = which to position },
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(if (entry == 0x1D) "OFF" else "%02X".format(entry and 0xFF), style = techLabel(),
                            color = if (entry != 0x1D && luma > 0.6f) Color.Black else Color.White)
                    }
                }
                repeat(5 - entries.size) { Spacer(Modifier.weight(1f)) }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (entries.size < 5) {
                    LabGhostButton("ADD COLOUR", Modifier.weight(1f)) {
                        val next = entries + (entries.lastOrNull() ?: 0x1B)
                        applyGradient(which, next, "Your gradient $letter: ${next.size} colours")
                    }
                }
                if (entries.size > 1) {
                    LabGhostButton("REMOVE LAST", Modifier.weight(1f)) {
                        val next = entries.dropLast(1)
                        applyGradient(which, next, "Your gradient $letter: ${next.size} colour" + (if (next.size == 1) "" else "s"))
                    }
                }
                if (users.isEmpty()) {
                    LabGhostButton("USE $letter AS GRADIENT 1", Modifier.weight(1.4f)) { setParam(0x0E, selector) }
                }
            }
        }
    }
    picking?.let { (which, position) ->
        val entries = if (which == 0) a else b
        val letter = if (which == 0) "A" else "B"
        LabPaletteGridDialog("GRADIENT $letter · COLOUR ${position + 1}", entries.getOrElse(position) { -1 }, last = 0x1D,
            onDismiss = { picking = null }) { picked ->
            picking = null
            if (position < entries.size) {
                val next = entries.toMutableList()
                next[position] = picked
                applyGradient(which, next, "Your gradient $letter colour ${position + 1}: " +
                    (if (picked == 0x1D) "off" else com.magicmaker.android.core.BandBlocks.colourLabel(picked)))
            }
        }
    }
}

/** The palette as a grid of colour blocks with their codes, 00 to [last] (1D = OFF). */
@Composable
internal fun LabPaletteGridDialog(title: String, selected: Int, last: Int, onDismiss: () -> Unit, onPick: (Int) -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth(0.98f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(title.uppercase(), style = techHeader(), color = AppColors.Cyan)
            (0..last).chunked(8).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    row.forEach { i ->
                        val off = i == 0x1D
                        val fill = if (off) AppColors.Panel else labSwatchColor(i)
                        val luma = 0.299f * fill.red + 0.587f * fill.green + 0.114f * fill.blue
                        Box(
                            Modifier.weight(1f).aspectRatio(1f).clip(RoundedCornerShape(4.dp)).background(fill)
                                .border(if (i == selected) 2.5.dp else 0.5.dp, if (i == selected) Color.White else AppColors.PanelLine, RoundedCornerShape(4.dp))
                                .clickable { onPick(i) },
                            contentAlignment = Alignment.Center,
                        ) { Text(if (off) "OFF" else "%02X".format(i), style = techLabel(), color = if (!off && luma > 0.6f) Color.Black else Color.White, maxLines = 1) }
                    }
                    repeat(8 - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
}

// MARK: - Sequences as pictures

/** True when some level in the parameter file follows sequence [which] (hard or smooth). */
internal fun labPatternFollowed(now: IntArray, which: Int): Boolean {
    val hard = 0x80 or BandPattern.driver(which)
    val smooth = hard + 1
    for (p in BandParams.all) {
        if (p.kind != BandParam.Kind.level || p.id >= now.size) continue
        if (now[p.id] == hard || now[p.id] == smooth) return true
    }
    return false
}

private val patternLevels: List<Int> = listOf(0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0, 0xFF)

/**
 * EVERY PARAMETER → Sequences, as pictures: each bit pattern is a row of on/off cells (tap a
 * cell to flip it), each value list a row of level bars (tap one for its level). Speed, length
 * and where the data sits are the parameter rows the caller draws under this.
 */
@Composable
internal fun LabPatternRows(packet: String, now: IntArray, say: (String) -> Unit, apply: (String?, String) -> Unit,
                            setParam: (Int, Int) -> Unit) {
    val perRow = 8
    val maxCells = 48
    var levelOf by remember { mutableStateOf<Pair<Int, Int>?>(null) }
    for (seq in 0 until 4) {
        val name = BandPattern.names.getOrElse(seq) { "Sequence" }
        val length = BandPattern.length(now, seq)
        val followed = labPatternFollowed(now, seq)
        val head = name.uppercase() + " · $length STEP" + (if (length == 1) "" else "S") + (if (followed) "" else " · NOTHING FOLLOWS IT")
        Text(head, style = techLabel(), color = if (followed) AppColors.Cyan else AppColors.TextPrimary)
        if (length == 0) {
            Text("Length 0: set its length below to give it steps.", style = techLabel(), color = AppColors.TextDim)
        } else {
            val shown = minOf(length, maxCells)
            val isBits = BandPattern.isBits(seq)
            val bits = if (isBits) BandPattern.bits(now, seq) else emptyList()
            val levels = if (isBits) emptyList() else BandPattern.values(now, seq)
            (0 until shown).chunked(perRow).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    row.forEach { step ->
                        val editable = BandPattern.editable(now, seq, step)
                        val tone = if (editable) AppColors.Cyan else AppColors.CyanDim
                        val shape = RoundedCornerShape(3.dp)
                        if (isBits) {
                            val on = bits.getOrElse(step) { false }
                            Box(
                                Modifier.weight(1f).height(26.dp).clip(shape).background(if (on) tone else Color.Transparent)
                                    .border(1.dp, AppColors.PanelLine, shape)
                                    .clickable(enabled = editable) {
                                        val next = BandPattern.togglingBit(packet, seq, step)
                                        if (next != null) apply(next, name + ": step ${step + 1} " + (if (on) "off" else "on"))
                                        else say("No room left in the packet for that — remove a step first")
                                    },
                            )
                        } else {
                            val level = levels.getOrElse(step) { 0 }.coerceIn(0, 255)
                            Box(
                                Modifier.weight(1f).height(26.dp).clip(shape).border(1.dp, AppColors.PanelLine, shape)
                                    .clickable(enabled = editable) { levelOf = seq to step },
                                contentAlignment = Alignment.BottomCenter,
                            ) {
                                if (level > 0) Box(Modifier.fillMaxWidth().fillMaxHeight(level / 255f).background(tone))
                            }
                        }
                    }
                    repeat(perRow - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
            if (length > shown) {
                Text("+ ${length - shown} more steps (shown: the first $shown).", style = techLabel(), color = AppColors.TextDim)
            }
            if (!followed) {
                LabGhostButton("BRIGHTNESS FOLLOWS IT") { setParam(0x37, 0x80 or BandPattern.driver(seq)) }
            }
        }
    }
    Text("Tap a cell to change it. A bright cell is on; a bar is a level. Speed, length and where the data sits are the rows below.",
        style = techLabel(), color = AppColors.TextDim)

    levelOf?.let { (which, step) ->
        val name = BandPattern.names.getOrElse(which) { "Value list" }
        val title = "$name step ${step + 1}"
        val value = maxOf(0, BandPattern.values(now, which).getOrElse(step) { 0 })
        var typing by remember { mutableStateOf(false) }
        if (!typing) {
            LabOptionGalleryDialog(
                title, "NOW " + "%02X".format(value) + " · ${value * 100 / 255} %. The level this step gives whatever follows the list.",
                patternLevels.map { v -> v to ("${v * 100 / 255} % (" + "%02X".format(v) + ")") }, value,
                make = { v -> BandPattern.settingValue(packet, which, step, v) },
                extras = listOf("TYPE A BYTE…" to { typing = true }),
                onPick = { v ->
                    levelOf = null
                    val next = BandPattern.settingValue(packet, which, step, v)
                    if (next != null) apply(next, title + " = " + "%02X".format(v))
                    else say("No room left in the packet for that — remove a step first")
                },
                onDismiss = { levelOf = null },
            )
        } else {
            LabByteDialog(title, "One byte, two hex digits: 00 is dark, FF is full.", value, onDismiss = { levelOf = null }) { v ->
                levelOf = null
                val next = BandPattern.settingValue(packet, which, step, v)
                if (next != null) apply(next, title + " = " + "%02X".format(v))
                else say("No room left in the packet for that — remove a step first")
            }
        }
    }
}

/** TYPE A BYTE: two hex digits. */
@Composable
internal fun LabByteDialog(title: String, message: String, value: Int, onDismiss: () -> Unit, onSet: (Int) -> Unit) {
    var typed by remember { mutableStateOf("%02X".format(value and 0xFF)) }
    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            TextButton(onClick = {
                val digits = typed.uppercase().filter { it.isDigit() || it in 'A'..'F' }.take(2)
                if (digits.length == 2) onSet(digits.toInt(16)) else onDismiss()
            }) { Text("SET", style = techLabel()) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("CANCEL", style = techLabel()) } },
        title = { Text(title.uppercase(), style = techHeader(), color = AppColors.Cyan) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(message, style = techLabel(), color = AppColors.TextPrimary)
                OutlinedTextField(
                    typed, { t -> typed = t.uppercase().filter { it.isDigit() || it in 'A'..'F' }.take(2) },
                    label = { Text("00–FF", style = techLabel()) }, singleLine = true,
                    textStyle = techLabel().copy(color = AppColors.TextPrimary),
                )
            }
        },
        containerColor = AppColors.Navy,
    )
}

// MARK: - A long effect in two parts

/** A long effect's first part is kept on the band as Stored 1. */
internal const val labLongEffectId: Int = 0x60

/** The steps of body bytes [from, to) of [hex], one line each: "TITLE · BYTES". */
internal fun labStepLines(hex: String, from: Int, to: Int): List<String> =
    BandComposer.steps(hex).filter { it.start >= from && it.start < to }.map { it.title.uppercase() + " · " + it.hex.uppercase() }

/** The split of a long effect, worked out once per packet. */
internal class LabLongEffect(
    val split: BandStored.Split?, val refusal: String, val check: BandCheck?, val storeHex: String,
    val firstLines: List<String>, val restLines: List<String>, val firstBytes: Int, val timeline: BandTimeline?,
) {
    companion object {
        fun of(hex: String, id: Int = labLongEffectId): LabLongEffect {
            val parts = runCatching { BandStored.split(hex, id) }.getOrNull()
            val loc = BandComposer.locate(hex)
            val callLoc = parts?.let { BandComposer.locate(it.call) }
            if (parts == null || loc == null || callLoc == null) {
                val why = runCatching { BandStored.splitRefusal(hex, id) }.getOrNull() ?: "This program cannot be split."
                return LabLongEffect(null, why, null, "", emptyList(), emptyList(), 0, null)
            }
            // Part 2 is "48 id" and then the steps from the cut on: the cut is that far from the end.
            val restBytes = maxOf(0, callLoc.bodyLength - 4)
            val cut = maxOf(2, loc.bodyLength - restBytes)
            val check = BandStored.check(parts.call, id, parts.store, true)
            val timeline = if (check.plays) BandStored.assuming(id, parts.store) { BandFrameGenerator.timeline(parts.call) } else null
            return LabLongEffect(
                parts, "", check, BandStored.storePacket(parts.store, id, parts.call) ?: "",
                labStepLines(hex, 2, cut), labStepLines(parts.call, 2, callLoc.bodyLength), cut - 2, timeline,
            )
        }
    }
}

/**
 * BUILD A LONG EFFECT: the program cut in two at a step boundary. Part 1 is stored on the band
 * as Stored 1, part 2 is the packet that runs it and then the rest. Both halves, the band
 * engine's verdict, SEND PART 1 (STORE) and SEND PART 2.
 */
@Composable
internal fun LabLongEffectDialog(
    packet: String,
    onSend: (String, String) -> Unit,
    onStoredChange: () -> Unit,
    onKeepCall: (String, String) -> Unit,
    onDismiss: () -> Unit,
) {
    val id = labLongEffectId
    val slotName = BandStored.name(id)
    // On the main thread: BandStored.assuming changes what the engine holds while it works.
    val made: LabLongEffect? = remember(packet) { runCatching { LabLongEffect.of(packet) }.getOrNull() }
    var note by remember { mutableStateOf("") }
    var rev by remember { mutableIntStateOf(0) }
    LabPage("BUILD A LONG EFFECT", onDismiss) {
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (note.isNotEmpty()) Text(note.uppercase(), style = techLabel(), color = AppColors.Cyan)
            Text("One packet carries only so much. The band can keep 17 program bytes as $slotName: part 1 goes there, part 2 is a packet that runs $slotName and then the rest. Send part 1, let it finish, then send part 2.",
                style = techLabel(), color = AppColors.TextPrimary)
            val m = made
            val parts = m?.split
            val check = m?.check
            if (m == null) {
                Text("CANNOT SPLIT THIS ONE", style = techLabel(), color = AppColors.Cyan)
            } else if (parts == null || check == null) {
                Text("CANNOT SPLIT THIS ONE", style = techLabel(), color = AppColors.Cyan)
                Text(m.refusal, style = techLabel(), color = AppColors.TextPrimary)
            } else {
                val sent = remember(rev, parts) { BandStored.known(id)?.contentEquals(parts.store) == true }
                val storeFits = m.storeHex.isNotEmpty() && HexUtils.legacyAdvertiseRejectReason(m.storeHex) == null
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp))
                        .border(1.dp, if (sent) AppColors.Cyan else AppColors.PanelLine, RoundedCornerShape(5.dp)).padding(8.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text("PART 1 · KEPT ON THE BAND AS " + slotName.uppercase(), style = techLabel(), color = AppColors.TextDim)
                    m.firstLines.forEach { Text(it, style = techLabel(), color = AppColors.TextPrimary) }
                    Text("${m.firstBytes} OF ${BandStored.size} BYTES · PACKET ${m.storeHex.length / 2} BYTES · " +
                        (if (storeFits) "PLAYS NOTHING BY ITSELF" else "TOO LONG TO SEND"),
                        style = techLabel(), color = if (storeFits) AppColors.Cyan else AppColors.TextPrimary)
                }
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp))
                        .border(1.dp, if (check.plays) AppColors.Cyan else AppColors.PanelLine, RoundedCornerShape(5.dp)).padding(8.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text("PART 2 · THE PACKET THAT RUNS IT", style = techLabel(), color = AppColors.TextDim)
                    m.restLines.forEach { Text(it, style = techLabel(), color = AppColors.TextPrimary) }
                    Text(check.headline.uppercase(), style = techLabel(), color = if (check.level == BandCheck.Level.bad) labBad else AppColors.Cyan)
                    check.notes.forEach { Text(it, style = techLabel(), color = AppColors.TextPrimary) }
                    Text("${parts.call.length / 2} BYTES · WITH PART 1 STORED", style = techLabel(), color = AppColors.TextDim)
                }
                if (check.plays) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        BandTimelineFace(m.timeline, Modifier.size(64.dp), cells = 29)
                        Text("BOTH PARTS TOGETHER, AS THE BAND PLAYS THEM", style = techLabel(), color = AppColors.TextPrimary)
                    }
                }
                if (BandStored.overflowsSlot(packet)) {
                    Text("This program is over ${BandStored.slotBytes} bytes: sent whole it would overflow the band's program slot and not play as written. In two parts each fits.",
                        style = techLabel(), color = AppColors.TextDim)
                }
                Text(if (sent) "PART 1 IS ON THE BAND (AS FAR AS THE APP KNOWS). NOW SEND PART 2." else "SEND PART 1 FIRST. THE BAND SHOWS NOTHING FOR IT.",
                    style = techLabel(), color = AppColors.Cyan)
                LabGhostButton("SEND PART 1 (STORE)", enabled = storeFits) {
                    onSend(m.storeHex, "Long effect part 1 · store $slotName")
                    BandStored.remember(id, parts.store)
                    onStoredChange()
                    rev += 1
                    note = "Part 1 sent to the band as $slotName — wait for the send to finish, then SEND PART 2"
                }
                LabGhostButton("SEND PART 2", enabled = check.plays) {
                    onSend(parts.call, "Long effect part 2")
                    note = if (sent) "Part 2 sent — the band runs $slotName and then the rest"
                    else "Part 2 sent — it only plays on a band that already holds part 1"
                }
                if (sent) {
                    LabGhostButton("KEEP PART 2 AS THE LAB'S PACKET") {
                        onKeepCall(parts.call, "This packet now runs $slotName and then the rest — SAVE it to send it again (send part 1 again if the band lost it)")
                    }
                }
                Text("The two packets carry different repeat guards, so the band takes part 2 right after part 1. The band keeps $slotName until another effect is stored over it.",
                    style = techLabel(), color = AppColors.TextDim)
            }
            Text("Programs that wait — scene sequences, wait steps (44–47, F1–FF) — are never split: a stored part does not carry on after a wait the way a packet does.",
                style = techLabel(), color = AppColors.TextDim)
        }
    }
}
