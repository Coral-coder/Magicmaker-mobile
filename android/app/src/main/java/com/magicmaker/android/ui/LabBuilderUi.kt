package com.magicmaker.android.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material3.Icon
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.magicmaker.android.core.BandProgramDecoder
import com.magicmaker.android.core.ProgramStep
import com.magicmaker.android.core.DisneyTlv
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.LabPacketBuilder
import com.magicmaker.android.core.MagicClassifier

/**
 * The Lab's "what am I building" layer. Everything on this screen answers that question in plain
 * words before it shows a single hex digit:
 *
 *  - [PacketSummaryCard] says what the packet does, in a sentence, and whether it will fit in a
 *    BLE advertisement.
 *  - [PacketAnatomy] lays the bytes out as labelled segments — company ID, channel marker, effect
 *    record, header, each colour byte, tail — so the hex stops being a wall.
 *
 * Both are driven by [DisneyTlv], the same parser the classifier uses, so the Lab never disagrees
 * with the scanner about what a packet is.
 */

/** One-sentence description of the packet plus its size/fit, derived from the classifier + TLV walk. */
@Composable
fun PacketSummaryCard(hex: String, modifier: Modifier = Modifier) {
    val canonical = remember(hex) { HexUtils.canonicalHex(hex) }
    val classified = remember(canonical) { runCatching { MagicClassifier.classify(canonical) }.getOrNull() }
    val parsed = remember(canonical) { DisneyTlv.parse(canonical) }
    val reject = remember(canonical) { HexUtils.legacyAdvertiseRejectReason(canonical) }
    val bytes = remember(canonical) { HexUtils.hexToBytes(canonical).size }

    val headline = classified?.label ?: parsed?.records?.firstOrNull()?.let { r ->
        when {
            r.isChannelMarker() -> "Channel marker only — no effect"
            else -> "Unrecognised packet (type ${r.typeHex()})"
        }
    } ?: "Empty packet"

    val details = buildList {
        parsed?.let { p ->
            if (p.records.firstOrNull()?.type == DisneyTlv.TYPE_PING && p.effect != null) add("wake ping first")
            val ch = p.channel
            if (ch != null) add("channel ${ch.type - DisneyTlv.TYPE_CHANNEL_1 + 1}")
            else if (p.effect != null) add("no channel marker")
            p.effect?.let { e ->
                val tail = e.value.lastOrNull()?.toInt()?.and(0xFF)
                if (tail != null && (tail and 0xF0) == 0xB0) {
                    val vib = tail and 0x0F
                    add(if (vib == 0) "no buzz" else "buzz " + (LabPacketBuilder.vibrationPatterns.firstOrNull { it.id == vib }?.label ?: "#$vib").lowercase())
                }
            }
            if (!p.exact) add("MALFORMED")
        }
        add("$bytes bytes")
        add(if (reject == null) "fits in BLE" else "TOO LONG")
    }

    val tone = when {
        reject != null || parsed?.exact == false -> MaterialTheme.colorScheme.error
        classified != null -> AppColors.Cyan
        else -> AppColors.Amber
    }

    Column(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(6.dp))
            .background(AppColors.Panel)
            .border(1.dp, tone.copy(alpha = 0.5f), RoundedCornerShape(6.dp))
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text("YOU ARE BUILDING", style = techLabel(), color = AppColors.TextDim)
        Text(headline.uppercase(), style = techHeader(), color = tone, maxLines = 2, overflow = TextOverflow.Ellipsis)
        val colors = classified?.colors.orEmpty()
        if (colors.isNotBlank()) Text(colors.uppercase(), style = techLabel(), color = AppColors.CyanDim)
        Text(details.joinToString(" · ").uppercase(), style = techLabel(), color = AppColors.TextDim)
        reject?.let { Text(it, style = techLabel(), color = MaterialTheme.colorScheme.error) }
    }
}

private fun segmentColor(kind: DisneyTlv.SegmentKind): Color = when (kind) {
    DisneyTlv.SegmentKind.COMPANY -> AppColors.TextDim
    DisneyTlv.SegmentKind.CHANNEL -> AppColors.Amber
    DisneyTlv.SegmentKind.PING -> AppColors.Amber
    DisneyTlv.SegmentKind.EFFECT_HEAD -> AppColors.Cyan
    DisneyTlv.SegmentKind.HEADER -> AppColors.CyanDim
    DisneyTlv.SegmentKind.COLOR -> AppColors.Cyan
    DisneyTlv.SegmentKind.DATA -> AppColors.CyanDim
    DisneyTlv.SegmentKind.TAIL -> AppColors.TextDim
    DisneyTlv.SegmentKind.WAND -> AppColors.Cyan
    DisneyTlv.SegmentKind.BEACON -> AppColors.TextDim
    DisneyTlv.SegmentKind.OTHER -> AppColors.TextDim
    DisneyTlv.SegmentKind.ERROR -> Color(0xFFFF5252)
}

/**
 * The packet as labelled byte groups. Tap a segment to read its explanation. Colour-slot
 * segments also show a swatch of the palette colour they encode.
 */
@OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)
@Composable
fun PacketAnatomy(hex: String, modifier: Modifier = Modifier, onEdit: ((String) -> Unit)? = null) {
    val segments = remember(hex) { runCatching { DisneyTlv.anatomy(hex) }.getOrDefault(emptyList()) }
    var selected by remember(hex) { mutableStateOf<Int?>(null) }

    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("PACKET ANATOMY — TAP A BLOCK", style = techLabel(), color = AppColors.CyanDim)
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            segments.forEachIndexed { i, seg ->
                val tone = segmentColor(seg.kind)
                val isSel = selected == i
                Column(
                    Modifier
                        .clip(RoundedCornerShape(4.dp))
                        .background(if (isSel) tone.copy(alpha = 0.18f) else AppColors.Panel)
                        .border(1.dp, tone.copy(alpha = if (isSel) 1f else 0.45f), RoundedCornerShape(4.dp))
                        .clickable { selected = if (isSel) null else i }
                        .padding(horizontal = 6.dp, vertical = 4.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (seg.kind == DisneyTlv.SegmentKind.COLOR) {
                            val idx = seg.hex.toIntOrNull(16)?.and(0x1F) ?: 0
                            Box(Modifier.size(8.dp).clip(RoundedCornerShape(2.dp)).background(labSwatchColor(idx)))
                        }
                        Text(seg.hex.ifEmpty { "!" }, style = techLabel(), color = tone, maxLines = 1)
                    }
                    Text(seg.title.uppercase(), style = techLabel(), color = AppColors.TextDim, maxLines = 1)
                }
            }
        }
        selected?.let { i ->
            segments.getOrNull(i)?.let { seg ->
                Text(
                    seg.detail,
                    style = techLabel(),
                    color = segmentColor(seg.kind),
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(AppColors.Panel, RoundedCornerShape(4.dp))
                        .padding(8.dp),
                )
            }
        }
        ProgramInspector(hex, onEdit = onEdit)
    }
}

/** "WHAT IT DOES": the E9 program decoded byte by byte (BandProgramDecoder), so the long "data"
 *  run reads as the real instructions — set a colour, rotate, write a motion parameter, buzz. When
 *  [onEdit] is given, each step is tappable and opens an editor that rewrites those bytes and hands
 *  back the whole new packet hex. */
@Composable
fun ProgramInspector(hex: String, modifier: Modifier = Modifier, onEdit: ((String) -> Unit)? = null) {
    val canonical = remember(hex) { HexUtils.canonicalHex(hex) }
    val steps = remember(canonical) {
        runCatching {
            DisneyTlv.parse(canonical)?.effect?.value?.let { BandProgramDecoder.explain(it) }
        }.getOrNull().orEmpty()
    }
    if (steps.isEmpty()) return
    var open by remember { mutableStateOf(true) }
    var editing by remember(canonical) { mutableStateOf<ProgramStep?>(null) }
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Row(
            Modifier.fillMaxWidth().clickable { open = !open },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(
                if (open) Icons.Default.ExpandMore else Icons.Default.ChevronRight,
                contentDescription = null,
                tint = AppColors.CyanDim,
                modifier = Modifier.size(14.dp),
            )
            Text(
                if (onEdit != null) "WHAT IT DOES — TAP A STEP TO CHANGE IT" else "WHAT IT DOES — EVERY BYTE EXPLAINED",
                style = techLabel(), color = AppColors.CyanDim,
            )
        }
        if (open) {
            steps.forEach { s ->
                val editable = onEdit != null && s.length > 0
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(AppColors.Panel, RoundedCornerShape(4.dp))
                        .then(if (editable) Modifier.clickable { editing = s } else Modifier)
                        .padding(horizontal = 6.dp, vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        s.hex.ifEmpty { "—" },
                        style = techLabel(),
                        color = AppColors.Cyan,
                        maxLines = 1,
                        modifier = Modifier.width(74.dp),
                    )
                    Column(Modifier.weight(1f)) {
                        Text(s.title.uppercase(), style = techLabel(), color = AppColors.TextPrimary)
                        Text(s.detail, style = techLabel(), color = AppColors.TextDim)
                    }
                    if (editable) {
                        Icon(
                            Icons.Default.Edit, contentDescription = "Edit",
                            tint = AppColors.CyanDim, modifier = Modifier.size(12.dp),
                        )
                    }
                }
            }
        }
    }
    val target = editing
    if (target != null && onEdit != null) {
        ProgramStepEditor(
            packetHex = canonical,
            step = target,
            onApply = { newHex -> editing = null; onEdit(newHex) },
            onDismiss = { editing = null },
        )
    }
}

/** Edits one decoded instruction with the right control (colour / buzz / rotate-shuffle / raw bytes),
 *  splices the bytes back into the E9 body in place, and returns the whole new packet hex. Mirror of
 *  iOS ProgramStepEditorSheet. */
@Composable
private fun ProgramStepEditor(
    packetHex: String,
    step: ProgramStep,
    onApply: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val bytes = remember(packetHex) { HexUtils.hexToBytes(packetHex) }
    val range = remember(packetHex, step) { stepRange(bytes, step) }
    val kind = remember(step) {
        when (step.title) {
            "Solid colour", "Per-LED colours" -> "colour"
            "Vibration", "No buzz" -> "buzz"
            "Rotate", "Shuffle" -> "arrange"
            else -> "raw"
        }
    }
    // Initial editor state from the current bytes.
    val slice = range?.let { bytes.copyOfRange(it.first, it.last + 1) } ?: ByteArray(0)
    var colours by remember(step) {
        mutableStateOf(
            when {
                slice.isEmpty() -> listOf(0)
                slice[0].toInt() and 0xFF == 0x0E -> listOf((if (slice.size > 1) slice[1].toInt() else 0) and 0x1F)
                else -> slice.drop(1).map { it.toInt() and 0x1F }.ifEmpty { listOf(0) }
            },
        )
    }
    var buzz by remember(step) { mutableIntStateOf((slice.firstOrNull()?.toInt() ?: 0xB0) and 0x0F) }
    var arrange by remember(step) { mutableIntStateOf(if (slice.firstOrNull()?.toInt()?.and(0xFF) == 0x31) 1 else 0) }
    var rawHex by remember(step) { mutableStateOf(step.hex) }

    fun apply() {
        if (range == null) { onDismiss(); return }
        val repl: ByteArray = when (kind) {
            "colour" -> {
                val op = bytes[range.first].toInt() and 0xFF
                if (op == 0x0E) {
                    val field = (if (range.last > range.first) bytes[range.first + 1].toInt() else 0) and 0xE0
                    byteArrayOf(0x0E, ((field or (colours.firstOrNull() ?: 0)) and 0xFF).toByte())
                } else {
                    val operand = if (range.last > range.first) bytes[range.first + 1].toInt() else 0
                    val out = ArrayList<Byte>()
                    out.add(op.toByte())
                    colours.forEachIndexed { i, c ->
                        out.add((if (i == 0) (operand and 0xE0) or (c and 0x1F) else c and 0x1F).toByte())
                    }
                    out.toByteArray()
                }
            }
            "buzz" -> byteArrayOf((0xB0 or (buzz and 0x0F)).toByte())
            "arrange" -> byteArrayOf((if (arrange == 1) 0x31 else 0x30).toByte())
            else -> {
                val b = HexUtils.hexToBytes(rawHex.filter { it.isDigit() || it in 'a'..'f' || it in 'A'..'F' })
                if (b.isEmpty()) slice else b
            }
        }
        val out = bytes.copyOfRange(0, range.first) + repl + bytes.copyOfRange(range.last + 1, bytes.size)
        onApply(HexUtils.bytesToHex(out).uppercase())
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = { TextButton(onClick = { apply() }) { Text("APPLY", style = techLabel()) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("CANCEL", style = techLabel()) } },
        title = { Text(step.title.uppercase(), style = techHeader(), color = AppColors.Cyan) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(step.detail, style = techLabel(), color = AppColors.TextDim)
                Text("BYTES ${step.hex}", style = techLabel(), color = AppColors.CyanDim)
                when (kind) {
                    "colour" -> colours.forEachIndexed { i, c ->
                        Text(if (colours.size == 1) "COLOUR" else "LED $i", style = techLabel(), color = AppColors.TextDim)
                        PaletteRow(c) { nc -> colours = colours.toMutableList().also { it[i] = nc } }
                    }
                    "buzz" -> {
                        Text("VIBRATION PATTERN", style = techLabel(), color = AppColors.TextDim)
                        FlowRowChips((0..15).toList(), buzz, { buzz = it }) { if (it == 0) "OFF" else "$it" }
                    }
                    "arrange" -> {
                        Text("MOVEMENT", style = techLabel(), color = AppColors.TextDim)
                        FlowRowChips(listOf(0, 1), arrange, { arrange = it }) { if (it == 0) "ROTATE" else "SHUFFLE" }
                    }
                    else -> {
                        OutlinedTextField(
                            rawHex, { rawHex = it.uppercase() },
                            label = { Text("BYTES (HEX)", style = techLabel()) },
                            singleLine = true, modifier = Modifier.fillMaxWidth(),
                            textStyle = techLabel().copy(color = AppColors.CyanDim),
                        )
                        Text("Advanced: keep the same length (${step.length} byte(s)).",
                            style = techLabel(), color = AppColors.TextDim)
                    }
                }
            }
        },
        containerColor = AppColors.Panel,
    )
}

/** A scrolling row of palette swatches 0..0x1F; the current one is ringed. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PaletteRow(selected: Int, onPick: (Int) -> Unit) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        for (i in 0 until 32) {
            val special = i == 0x1D || i == 0x1E || i == 0x1F
            Box(
                Modifier
                    .size(22.dp)
                    .clip(RoundedCornerShape(11.dp))
                    .background(if (i == 0x1F) AppColors.Cyan else labSwatchColor(i))
                    .border(if (selected == i) 2.dp else 0.dp, if (selected == i) AppColors.Cyan else Color.Transparent, RoundedCornerShape(11.dp))
                    .clickable { onPick(i) },
                contentAlignment = Alignment.Center,
            ) {
                if (special) Text(if (i == 0x1D) "×" else if (i == 0x1F) "?" else "•", style = techLabel(), color = Color.White)
            }
        }
    }
}

/** A row of selectable chips for a small int choice. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun <T> FlowRowChips(options: List<T>, selected: T, onSelect: (T) -> Unit, label: (T) -> String) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        options.forEach { opt ->
            val sel = opt == selected
            Box(
                Modifier
                    .clip(RoundedCornerShape(4.dp))
                    .background(if (sel) AppColors.Cyan.copy(alpha = 0.2f) else AppColors.Panel)
                    .border(1.dp, if (sel) AppColors.Cyan else AppColors.CyanDim.copy(alpha = 0.4f), RoundedCornerShape(4.dp))
                    .clickable { onSelect(opt) }
                    .padding(horizontal = 10.dp, vertical = 5.dp),
            ) { Text(label(opt), style = techLabel(), color = if (sel) AppColors.Cyan else AppColors.TextDim) }
        }
    }
}

/** Absolute byte range of a decoded step inside the whole packet (E9 body offset + step.start). */
private fun stepRange(bytes: ByteArray, step: ProgramStep): IntRange? {
    val bodyStart = e9BodyStart(bytes) ?: return null
    val lo = bodyStart + step.start
    val hi = minOf(lo + step.length, bytes.size)
    if (lo < 0 || lo >= hi || hi > bytes.size) return null
    return lo until hi
}

private fun e9BodyStart(b: ByteArray): Int? {
    if (b.size < 4 || b[0].toInt() and 0xFF != 0x83 || b[1].toInt() and 0xFF != 0x01) return null
    var i = 2
    while (i + 1 < b.size) {
        val len = b[i + 1].toInt() and 0x1F
        if (b[i].toInt() and 0xFF == 0xE9) return i + 2
        i += 2 + len
    }
    return null
}

/** The band's own palette colour for index (what the effect means, as the band shows it). */
fun labSwatchColor(index: Int): Color = when (index and 0x1F) {
    0x00 -> Color(0xFF64C8FF)
    0x01 -> Color(0xFF4489FF)
    0x02 -> Color(0xFF1050FD)
    0x03 -> Color(0xFF2800FF)
    0x04 -> Color(0xFF0000FF)
    0x05 -> Color(0xFFB74DFF)
    0x06 -> Color(0xFFD799FF)
    0x07 -> Color(0xFF6009E3)
    0x08 -> Color(0xFFAF00FF)
    0x09 -> Color(0xFFF361F3)
    0x0A -> Color(0xFFC336C3)
    0x0B -> Color(0xFFC10BC1)
    0x0C -> Color(0xFFFF00E8)
    0x0D -> Color(0xFFFF00C8)
    0x0E -> Color(0xFFFF000A)
    0x0F -> Color(0xFFFF8205)
    0x10 -> Color(0xFFFFA020)
    0x11 -> Color(0xFFFF8C05)
    0x12 -> Color(0xFFFFFF00)
    0x13 -> Color(0xFFFF6400)
    0x14 -> Color(0xFFFF3200)
    0x15 -> Color(0xFFFF0000)
    0x16 -> Color(0xFF00FFFF)
    0x17 -> Color(0xFF32FFC8)
    0x18 -> Color(0xFF00C878)
    0x19 -> Color(0xFF00FF00)
    0x1A -> Color(0xFF6EFF00)
    0x1B -> Color(0xFFE6E6FF)
    0x1C -> Color(0xFFFFFFFF)
    0x1D -> Color(0xFF4F4F4F)
    0x1E -> Color(0xFFCF93D9)
    else -> Color(0xFFB388FF)
}
