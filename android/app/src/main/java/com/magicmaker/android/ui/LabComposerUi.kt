package com.magicmaker.android.ui

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.filled.UnfoldMore
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandCall
import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandEngine
import com.magicmaker.android.core.BandFrameGenerator
import com.magicmaker.android.core.BandLayout
import com.magicmaker.android.core.BandMotion
import com.magicmaker.android.core.BandParam
import com.magicmaker.android.core.BandParams
import com.magicmaker.android.core.BandScenes
import com.magicmaker.android.core.BandStored
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.ui.vfd.VFDColorPickerDialog
import com.magicmaker.android.ui.vfd.VFDRGB
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.LabSummary
import com.magicmaker.android.core.PacketBuilder
import com.magicmaker.android.core.ProgramStep
import com.magicmaker.android.core.StarlightColors
import com.magicmaker.android.core.StepField

/**
 * The Lab's packet builder, rebuilt on the band's own reading of a packet (BandComposer / BandCheck
 * / BandBlocks): one packet, a live "what the band will do" verdict, the plain controls (start,
 * colours, motion, timing, buzz, who gets it) and under them every program step, each editable.
 * Mirror of iOS LabComposerPanel. Nothing here transmits; every change hands the whole new packet
 * to [onChange]. [onSendOther] sends a packet other than the one being built (a "store on the
 * band" packet): hex, label; [onStoredChange] runs after the app's record of what the band holds
 * changed, so the caller can save it (BandStored.snapshot()).
 */
@Composable
fun LabComposerUi(
    hex: String,
    extended: Boolean,
    onChange: (String) -> Unit,
    onSendOther: ((String, String) -> Unit)? = null,
    onStoredChange: () -> Unit = {},
    /** Goes up when the caller wants the packet started over (press and hold on the band). */
    resetRequest: Int = 0,
) {
    val packet = remember(hex) { HexUtils.canonicalHex(hex).uppercase() }
    // Bumped when a stored effect is remembered or forgotten: the verdict and the menu follow.
    var storedRev by remember { mutableIntStateOf(0) }
    val check = remember(packet, storedRev) { BandCheck.check(packet, true) }
    val hasEffect = remember(packet) { BandComposer.locate(packet) != null }
    var undo by remember { mutableStateOf("") }
    var help by remember { mutableStateOf("") }
    // Kept across the packet change it describes (as iOS): "what changed" stays until the next one.
    var message by remember { mutableStateOf<String?>(null) }
    var gallery by remember { mutableStateOf<GalleryRequest?>(null) }
    var editStep by remember { mutableStateOf<Int?>(null) }
    var adding by remember { mutableStateOf(false) }
    var paramGroup by remember { mutableStateOf<BandParam.Group?>(null) }
    var comparing by remember { mutableStateOf(false) }
    var varying by remember { mutableStateOf(false) }
    var longEffect by remember { mutableStateOf(false) }
    // The folded sections and LAST EDITS are kept by the store (the VFD theme's Lab reads the same).
    val context = LocalContext.current
    val store = remember(context) { runCatching { (context.applicationContext as? MagicMakerApp)?.store }.getOrNull() }
    var sections by remember { mutableStateOf(store?.getLabSections() ?: LabSummary.Lists(emptyList(), emptyList())) }
    var history by remember { mutableStateOf(store?.getLabHistory() ?: emptyList()) }
    val fold = LabFold(packet, sections) { section ->
        sections = store?.toggleLabSection(section) ?: LabSummary.toggled(section, sections.opened, sections.folded)
    }

    fun apply(edited: String?, what: String) {
        if (edited == null) { message = "That change does not fit in the packet"; return }
        val clean = HexUtils.canonicalHex(edited).uppercase()
        if (clean.isEmpty() || clean == packet) return
        undo = packet
        message = what
        history = store?.recordLabHistory(packet, clean)
            ?: LabSummary.pushHistory(LabSummary.pushHistory(history, packet), clean)
        onChange(clean)
    }

    fun setParam(id: Int, value: Int, slot: Int? = null, knob: String = "") {
        val next = BandMotion.setting(packet, id, slot, value)
        if (next != null) apply(next, (if (knob.isEmpty()) BandParams.name(id) else knob) + " = " + BandParams.valueText(id, value))
        else message = "No room left in the packet for that — remove a step first"
    }

    /** Press and hold a setting: put it back to its idle value. */
    fun resetParam(id: Int, slot: Int?, name: String) {
        val next = BandMotion.resetting(packet, id, slot)
        if (next != null) apply(next, "$name reset") else message = "Could not reset $name in this packet"
    }

    // Press and hold the band: start the packet over (UNDO brings this one back).
    var resetSeen by remember { mutableIntStateOf(resetRequest) }
    LaunchedEffect(resetRequest) {
        if (resetRequest != resetSeen) {
            resetSeen = resetRequest
            BandBlocks.looks.firstOrNull()?.let { apply(it.hex, "Packet reset — UNDO brings the old one back") }
        }
    }

    CompositionLocalProvider(LocalLabFold provides fold) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        CheckCard(check, packet)
        message?.let { Text(it.uppercase(), style = techLabel(), color = AppColors.Cyan) }
        LabLastEditsRow(history, packet) { picked -> apply(picked, "Back to an earlier packet — UNDO returns") }
        ActionRow(packet, hasEffect, undo, onAdd = { adding = true }, onUndo = { apply(undo, "Undid the last change") },
            onCompare = { comparing = true }, onVary = { varying = true }, add = false)

        StartSection(packet, extended, help, { help = it }, openGallery = { gallery = it }, apply = ::apply)
        if (hasEffect) {
            ColoursSection(packet, help, { help = it }, { message = it }, ::apply)
            MotionSection(packet, help, { help = it }, openGallery = { gallery = it }, say = { message = it }, apply = ::apply, setParam = { id, v, slot, knob -> setParam(id, v, slot, knob) },
                resetParam = ::resetParam,
                storedRev = storedRev, onSendOther = onSendOther, onStoredChange = { storedRev++; onStoredChange() },
                onLongEffect = { longEffect = true })
            TimingSection(packet, help, { help = it }, ::apply)
            BuzzSection(packet, help, { help = it }, ::apply)
            ReachSection(packet, help, { help = it }, ::apply)
            StepsSection(packet, help, { help = it }, onTap = { editStep = it })
            ParametersSection(packet, help, { help = it }, paramGroup, { paramGroup = it }, { id, v -> setParam(id, v) },
                resetParam = ::resetParam, say = { message = it }, apply = ::apply)
        } else if (packet.isNotBlank()) {
            PacketAnatomy(packet, onEdit = { edited -> apply(edited, "Edited a block") })
        }
        ActionRow(packet, hasEffect, undo, onAdd = { adding = true }, onUndo = { apply(undo, "Undid the last change") },
            onCompare = { comparing = true }, onVary = { varying = true })
    }
    }

    if (comparing) {
        LabCompareDialog(undo, packet, onKeepBefore = { comparing = false; apply(undo, "Undid the last change") },
            onSend = onSendOther, onDismiss = { comparing = false })
    }
    if (varying) {
        LabVariationsDialog(packet, onPick = { v -> varying = false; apply(v.hex, "Variation: " + v.label) }, onDismiss = { varying = false })
    }
    if (longEffect && onSendOther != null) {
        LabLongEffectDialog(packet, onSend = onSendOther, onStoredChange = { storedRev++; onStoredChange() },
            onKeepCall = { call, what -> longEffect = false; apply(call, what) }, onDismiss = { longEffect = false })
    }

    gallery?.let { req ->
        LabGalleryDialog(req, onPick = { tile -> gallery = null; apply(tile.hex, tile.change) }, onDismiss = { gallery = null })
    }
    editStep?.let { i ->
        LabStepEditorDialog(packet, i, onApply = { edited, what -> editStep = null; apply(edited, what) }, onDismiss = { editStep = null })
    }
    if (adding) {
        AddStepDialog(onPick = { choice ->
            adding = false
            val next = BandComposer.appendingStep(packet, choice.bytes)
            if (next != null) apply(next, "Added " + choice.name) else message = "No room for another step (31 bytes at most)"
        }, onDismiss = { adding = false })
    }
}

// MARK: verdict

@Composable
private fun CheckCard(check: BandCheck, packet: String) {
    val tone = when (check.level) {
        BandCheck.Level.bad -> MaterialTheme.colorScheme.error
        BandCheck.Level.ok -> AppColors.Cyan
        else -> AppColors.Amber
    }
    Column(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(AppColors.Panel)
            .border(1.dp, tone.copy(alpha = 0.7f), RoundedCornerShape(6.dp)).padding(8.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Text("WHAT THE BAND WILL DO", style = techLabel(), color = AppColors.TextDim)
        Text(check.headline.uppercase(), style = techHeader(), color = tone)
        check.notes.forEach { Text(it, style = techLabel(), color = AppColors.TextPrimary) }
        val line = remember(packet) { runCatching { LabSummary.oneLine(packet) }.getOrDefault("") }
        Text(if (line.isEmpty()) "${packet.length / 2} BYTES" else line, style = techLabel(), color = AppColors.TextDim)
    }
}

// MARK: section header with "?"

/** The Lab's folded sections: which are open, and the packet their summaries are read from. */
internal class LabFold(val packet: String, val lists: LabSummary.Lists, val toggle: (LabSummary.Section) -> Unit)

internal val LocalLabFold = compositionLocalOf<LabFold?> { null }

/**
 * A numbered section's header: a tap folds or opens it (kept by the store), and a folded one says
 * what it holds in a few words (LabSummary). Its "?" opens the explanation. Returns whether the
 * section is open; the caller draws its rows only then.
 */
@Composable
private fun SectionHeader(title: String, id: String, text: String, help: String, setHelp: (String) -> Unit): Boolean {
    val fold = LocalLabFold.current
    val section = remember(id) { LabSummary.Section.from(id) }
    val open = fold == null || section == null || LabSummary.isOpen(section, fold.lists.opened, fold.lists.folded)
    val summary = remember(fold?.packet, section) {
        if (fold == null || section == null) "" else runCatching { LabSummary.text(section, fold.packet) }.getOrDefault("")
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(
            Modifier.fillMaxWidth().clickable(enabled = fold != null && section != null) { if (section != null) fold?.toggle?.invoke(section) },
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (fold != null && section != null) {
                Icon(if (open) Icons.Default.ExpandMore else Icons.Default.ChevronRight, null, tint = AppColors.CyanDim, modifier = Modifier.size(16.dp))
            }
            Text(title, style = techLabel(), color = AppColors.Cyan)
            Text(if (open) "" else summary, style = techLabel(), color = AppColors.TextPrimary, maxLines = 1,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Box(
                Modifier.size(22.dp).clip(CircleShape)
                    .background(if (help == id) AppColors.Cyan else AppColors.Panel)
                    .border(1.dp, AppColors.CyanDim, CircleShape)
                    .clickable { setHelp(if (help == id) "" else id) },
                contentAlignment = Alignment.Center,
            ) { Text("?", style = techLabel(), color = if (help == id) AppColors.Navy else AppColors.TextPrimary) }
        }
        if (help == id) Text(text, style = techLabel(), color = AppColors.TextPrimary)
    }
    return open
}

/**
 * A row that opens its choices. With [preview] (the packet as it would be with a choice) they
 * open as a gallery where every choice plays its own animation; without, as a plain menu.
 */
@Composable
private fun ChoiceRow(label: String, value: String, options: List<Pair<Int, String>>, current: Int,
                      preview: ((Int) -> String?)? = null, pick: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp)).background(AppColors.Panel)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(5.dp))
                .clickable { open = true }.padding(horizontal = 8.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(label.uppercase(), style = techLabel(), color = AppColors.TextDim)
            Spacer(Modifier.width(8.dp))
            Text(value.uppercase(), style = techLabel(), color = AppColors.TextPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Icon(if (preview != null) Icons.Default.GridView else Icons.Default.UnfoldMore, null, tint = AppColors.CyanDim, modifier = Modifier.size(14.dp))
        }
        DropdownMenu(expanded = open && preview == null, onDismissRequest = { open = false }, modifier = Modifier.background(AppColors.Panel)) {
            options.forEach { (v, l) ->
                DropdownMenuItem(
                    text = { Text(l, style = techLabel(), color = if (v == current) AppColors.Cyan else AppColors.TextPrimary) },
                    onClick = { open = false; pick(v) },
                )
            }
        }
    }
    if (open && preview != null) {
        LabOptionGalleryDialog(label, "NOW " + value.uppercase() + ". EVERY TILE PLAYS THIS PACKET WITH THAT CHOICE.", options, current,
            make = preview, onPick = { v -> open = false; pick(v) }, onDismiss = { open = false })
    }
}

// MARK: sections

@Composable
private fun StartSection(packet: String, extended: Boolean, help: String, setHelp: (String) -> Unit,
                         openGallery: (GalleryRequest) -> Unit, apply: (String?, String) -> Unit) {
    val tiles = remember(extended) { startTiles(extended) }
    val current = tiles.firstOrNull { it.hex == packet }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val open = SectionHeader("1 · START FROM", "start",
            "Pick a whole effect to begin with. Every tile is playing exactly what the band would show. Then change anything below.", help, setHelp)
        if (open) Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(AppColors.Panel)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(6.dp))
                .clickable { openGallery(GalleryRequest("START FROM", tiles, packet)) }.padding(8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            LabBandTile(packet, Modifier.size(44.dp))
            Column(Modifier.weight(1f)) {
                Text((current?.name ?: "Your own packet").uppercase(), style = techLabel(), color = AppColors.TextPrimary)
                Text("TAP TO BROWSE ${tiles.size} LOOKS", style = techLabel(), color = AppColors.CyanDim)
            }
        }
    }
}

@Composable
private fun ColoursSection(packet: String, help: String, setHelp: (String) -> Unit, say: (String) -> Unit, apply: (String?, String) -> Unit) {
    val cur = remember(packet) { BandComposer.colours(packet) }
    val layouts = BandComposer.Layout.values().toList()
    var layoutName = BandComposer.Layout.none.label
    var selected = layouts.indexOf(BandComposer.Layout.none)
    if (cur != null) {
        val layout = cur.layout
        if (layout != null) { layoutName = layout.label; selected = layouts.indexOf(layout) }
        else { layoutName = "Custom · ${cur.colours.size} colour" + (if (cur.colours.size == 1) "" else "s"); selected = -1 }
    }
    val have = cur?.colours ?: emptyList()
    val custom = remember(packet) { BandComposer.customColours(packet) }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val open = SectionHeader("2 · COLOURS", "colours",
            "Which LEDs light and in what colour. The centre is LED 0; the corners go clockwise from top-right. Some effects bring their own colours and ignore these.", help, setHelp)
        val seed = if (have.isEmpty()) listOf(0x1B, 0x15, 0x19, 0x16, 0x04) else have
        if (open) ChoiceRow("Layout", layoutName, layouts.mapIndexed { i, l -> i to l.label }, selected,
            preview = { v -> layouts.getOrNull(v)?.let { BandComposer.settingColours(packet, it, seed) } }) { picked ->
            if (picked in layouts.indices) {
                apply(BandComposer.settingColours(packet, layouts[picked], seed), "Layout: " + layouts[picked].label)
            }
        }
        if (open && cur != null) {
            val fields = cur.step.fields.filter { it.kind == StepField.Kind.palette }
            fields.forEachIndexed { k, f ->
                if (k < cur.colours.size) {
                    val slot = cur.layout?.slotLabel(k) ?: f.label
                    val target = BandComposer.slotOfColour(packet, k)
                    val rgb = target?.let { custom[it] }
                    LabPaletteStrip(slot, cur.colours[k], custom = rgb, onAny = if (target == null) null else { typed ->
                        val value = BandComposer.slotRGB(typed)
                        if (value == null) {
                            say("A colour is six hex digits, like FF8800")
                        } else {
                            val next = BandComposer.settingCustomColour(packet, target, value)
                            if (next != null) apply(next, slot + ": any colour #" + BandComposer.displayHex(value))
                            else say("No room left in the packet for an RGB colour — remove a step first")
                        }
                    }) { picked ->
                        var base = packet
                        if (target != null && rgb != null) base = BandComposer.settingCustomColour(packet, target, null) ?: packet
                        apply(BandComposer.setting(base, cur.step, f, picked), slot + ": " + BandBlocks.colourLabel(picked))
                    }
                }
            }
        }
    }
}

@Composable
private fun MotionSection(packet: String, help: String, setHelp: (String) -> Unit, openGallery: (GalleryRequest) -> Unit,
                          say: (String) -> Unit, apply: (String?, String) -> Unit,
                          setParam: (Int, Int, Int?, String) -> Unit,
                          resetParam: (Int, Int?, String) -> Unit,
                          storedRev: Int, onSendOther: ((String, String) -> Unit)?, onStoredChange: () -> Unit,
                          onLongEffect: () -> Unit = {}) {
    val motion = remember(packet) { BandComposer.motion(packet) }
    val facts = remember(packet) { BandMotion.facts(packet) }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val open = SectionHeader("3 · MOTION", "motion",
            "What the colours do over time. Each tile plays this packet with that motion. Rotate and Shuffle move your colours; the built-ins are effects stored in the band, and the ones marked OWN COLOURS ignore yours.", help, setHelp)
        if (open) {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp)).background(AppColors.Panel)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(6.dp))
                .clickable {
                    val tiles = BandBlocks.motions.mapNotNull { ch ->
                        val h = BandComposer.settingMotion(packet, ch.motion) ?: return@mapNotNull null
                        val own = (ch.motion as? BandComposer.Motion.builtIn)?.let { BandBlocks.builtIn(it.id)?.usesColours == false } ?: false
                        GalleryTile(if (own) ch.name + " · own colours" else ch.name, h, "Motion: " + ch.name)
                    }
                    openGallery(GalleryRequest("MOTION", tiles, packet))
                }.padding(8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            LabBandTile(packet, Modifier.size(44.dp))
            Column(Modifier.weight(1f)) {
                Text(BandBlocks.motionName(motion).uppercase(), style = techLabel(), color = AppColors.TextPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("TAP TO SEE EVERY MOTION PLAY", style = techLabel(), color = AppColors.CyanDim)
            }
        }
        ScenesRows(packet, say, apply)
        StoredRow(packet, storedRev, say, apply, onSendOther, onStoredChange, onLongEffect)
        if (onSendOther != null) {
            SceneButton("BUILD A LONG EFFECT", onClick = onLongEffect)
            if (remember(packet) { HexUtils.legacyAdvertiseRejectReason(packet) != null }) {
                Text("TOO LONG FOR ONE PACKET — BUILD A LONG EFFECT SENDS IT IN TWO PARTS.", style = techLabel(), color = AppColors.Cyan)
            }
        }
        // What the motion sets up, in words: one row per parameter it changed.
        if (facts.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                facts.forEach { f ->
                    val knob = if (f.arg == null) "" else f.name
                    key(f.param, f.arg) {
                        ParamRow(f.param, f.value, set = true, slot = f.arg, knob = knob, packet = packet,
                            setParam = { id, v -> setParam(id, v, f.arg, knob) },
                            onReset = { resetParam(f.param, f.arg, f.name) })
                    }
                }
            }
        }
        }
    }
}

private fun sceneOptions(last: Boolean, removable: Boolean): List<Pair<Int, String>> {
    val out = ArrayList<Pair<Int, String>>()
    for (h in BandScenes.holdChoices(last)) out.add(h to ("Hold " + BandScenes.holdText(h)))
    if (removable) out.add(-1 to "Remove this scene")
    return out
}

/** SCENES: a looping sequence of looks, each held for a while. */
@Composable
private fun ScenesRows(packet: String, say: (String) -> Unit, apply: (String?, String) -> Unit) {
    val scenes = remember(packet) { BandScenes.scenes(packet) }
    if (scenes != null) {
        scenes.forEachIndexed { n, scene ->
            val last = n == scenes.size - 1
            val options = sceneOptions(last, removable = scenes.size > 1)
            ChoiceRow("Scene ${n + 1} of ${scenes.size}", "Hold " + BandScenes.holdText(scene.hold), options, scene.hold,
                preview = { v ->
                    val edit = scenes.toMutableList()
                    if (v == -1) edit.removeAt(n) else edit[n] = scene.copy(hold = v)
                    BandScenes.setting(packet, edit)
                }) { picked ->
                val edit = scenes.toMutableList()
                if (picked == -1) edit.removeAt(n) else edit[n] = scene.copy(hold = picked)
                apply(BandScenes.setting(packet, edit),
                    if (picked == -1) "Scene removed" else "Scene ${n + 1}: hold " + BandScenes.holdText(picked))
            }
            val step = BandScenes.colourStep(packet, n)
            if (step != null) {
                step.fields.filter { it.kind == StepField.Kind.palette }.forEach { f ->
                    LabPaletteStrip("Scene ${n + 1} · " + f.label, BandComposer.value(packet, step, f) ?: 0) { picked ->
                        apply(BandComposer.setting(packet, step, f, picked), "Scene ${n + 1}: " + BandBlocks.colourLabel(picked))
                    }
                }
            }
        }
        SceneButton("+ ADD SCENE") {
            val edit = scenes.toMutableList()
            scenes.lastOrNull()?.let { tail -> edit.add(BandScenes.Scene(BandScenes.variation(tail.colour), tail.hold)) }
            val next = BandScenes.setting(packet, edit)
            if (next != null) apply(next, "Scene ${edit.size} added")
            else say("No room: a sequence is 19 bytes at most — use one-colour scenes for up to six")
        }
    } else {
        SceneButton("MAKE A SCENE SEQUENCE") {
            val next = BandScenes.starting(packet)
            if (next != null) apply(next, "Two scenes that take turns — set each one's colours and time below")
            else say("These colours are too long for a sequence — pick a simpler layout first")
        }
    }
}

/** STORED ON BAND: keep this program on the band (opcode 14) and call a kept one from any packet. */
@Composable
private fun StoredRow(packet: String, storedRev: Int, say: (String) -> Unit, apply: (String?, String) -> Unit,
                      onSendOther: ((String, String) -> Unit)?, onStoredChange: () -> Unit, onLongEffect: () -> Unit = {}) {
    val sendOther = onSendOther ?: return
    var open by remember { mutableStateOf(false) }
    val known = remember(storedRev, open) { BandStored.ids.filter { BandStored.known(it) != null } }
    Box {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp)).background(AppColors.Panel)
                .clickable { open = true }.padding(horizontal = 8.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("STORED ON BAND", style = techLabel(), color = AppColors.TextDim)
            Spacer(Modifier.weight(1f).widthIn(min = 4.dp))
            Text(if (known.isEmpty()) "KEEP 17 BYTES ON THE BAND · CALL THEM LATER" else "${known.size} KEPT · CALL THEM FROM ANY PACKET",
                style = techLabel(), color = AppColors.CyanDim, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, modifier = Modifier.background(AppColors.Panel)) {
            BandStored.ids.forEach { id ->
                DropdownMenuItem(
                    text = { Text("Send this to the band as " + BandStored.name(id), style = techLabel(), color = AppColors.TextPrimary) },
                    onClick = {
                        open = false
                        val program = BandStored.program(packet)
                        val store = program?.let { BandStored.storePacket(it, id) }
                        if (program == null || store == null) {
                            say("Too long to store: the band keeps 17 program bytes (colours + motion, without the buzz)")
                        } else {
                            sendOther(store, "Store " + BandStored.name(id))
                            BandStored.remember(id, program)
                            onStoredChange()
                            say(BandStored.name(id) + " sent to the band — now use it in any packet")
                        }
                    },
                )
                if (id in known) {
                    DropdownMenuItem(
                        text = { Text("Use " + BandStored.name(id) + " in this packet", style = techLabel(), color = AppColors.TextPrimary) },
                        onClick = {
                            open = false
                            apply(BandStored.callPacket(packet, id), "This packet now runs " + BandStored.name(id) + " — add steps after it")
                        },
                    )
                    DropdownMenuItem(
                        text = { Text("Forget " + BandStored.name(id), style = techLabel(), color = MaterialTheme.colorScheme.error) },
                        onClick = {
                            open = false
                            BandStored.remember(id, null)
                            onStoredChange()
                            say(BandStored.name(id) + " forgotten by the app (the band keeps it until it is overwritten)")
                        },
                    )
                }
            }
            DropdownMenuItem(
                text = { Text("Build a long effect (two parts)", style = techLabel(), color = AppColors.Cyan) },
                onClick = { open = false; onLongEffect() },
            )
        }
    }
}

@Composable
private fun SceneButton(title: String, onClick: () -> Unit) {
    Box(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp))
            .border(1.dp, AppColors.CyanDim, RoundedCornerShape(5.dp))
            .clickable(onClick = onClick).padding(vertical = 8.dp),
        contentAlignment = Alignment.Center,
    ) { Text(title, style = techLabel(), color = AppColors.Cyan) }
}

// MARK: parameters

/**
 * One engine parameter: "NAME  value". A tap opens its choices (a level or period also gets a
 * slider and a typed percent / seconds); press and hold offers to put it back to its idle value.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ParamRow(id: Int, value: Int, set: Boolean, slot: Int? = null, knob: String = "", packet: String = "",
                     setParam: (Int, Int) -> Unit, onReset: (() -> Unit)? = null) {
    val options = remember(id) { BandParams.options(id) }
    val param = remember(id) { BandParams.param(id) }
    val isLevel = param?.kind == BandParam.Kind.level
    val isPeriod = id == 0x3E || id == 0x42 || id == 0x47 || (id in 0x51..0x54)
    val title = if (slot == null) BandParams.name(id) else knob
    var open by remember { mutableStateOf(false) }
    var typing by remember { mutableStateOf(false) }
    var typed by remember { mutableStateOf("") }
    var resetting by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)).background(AppColors.Panel.copy(alpha = if (set) 1f else 0.5f))
                .combinedClickable(onClick = { open = true }, onLongClick = { if (onReset != null) resetting = true })
                .padding(horizontal = 8.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text((if (slot == null) BandParams.name(id) else "KNOB · $knob").uppercase(), style = techLabel(), color = if (set) AppColors.Cyan else AppColors.TextDim, modifier = Modifier.weight(1f))
            Text(BandParams.valueText(id, value), style = techLabel(), color = AppColors.TextPrimary, textAlign = TextAlign.End, modifier = Modifier.weight(1f))
        }
        DropdownMenu(expanded = open && !isLevel && packet.isEmpty(), onDismissRequest = { open = false }, modifier = Modifier.background(AppColors.Panel)) {
            options.forEach { o ->
                val current = o.value == value
                DropdownMenuItem(
                    text = { Text(o.label, style = techLabel(), color = if (current) AppColors.Cyan else AppColors.TextPrimary) },
                    leadingIcon = if (current) { { Icon(Icons.Default.Check, null, tint = AppColors.Cyan, modifier = Modifier.size(14.dp)) } } else null,
                    onClick = { open = false; setParam(id, o.value) },
                )
            }
            DropdownMenuItem(
                text = { Text("Type a byte…", style = techLabel(), color = AppColors.TextPrimary) },
                onClick = { open = false; typed = "%02X".format(value); typing = true },
            )
        }
    }
    // A level that is a fixed amount now: a bar in the row, set when the thumb is let go.
    if (LabSummary.hasSlider(id, value)) {
        InRowSlider(
            label = "", value = LabSummary.sliderFraction(value).toFloat(), range = 0f..1f,
            text = { f -> BandParams.valueText(id, LabSummary.sliderValue(id, f.toDouble())) },
        ) { f ->
            val v = LabSummary.sliderValue(id, f.toDouble())
            if (v != value) setParam(id, v)
        }
    }
    // Every choice as a live face: this packet with the parameter set to it.
    if (open && !isLevel && packet.isNotEmpty()) {
        LabOptionGalleryDialog(
            title, "NOW " + "%02X".format(maxOf(0, value)) + " · " + BandParams.valueText(id, maxOf(0, value)) + ". " + (param?.doc ?: ""),
            options.map { it.value to it.label }, value,
            make = { v -> BandMotion.setting(packet, id, slot, v) },
            extras = listOf("TYPE A BYTE…" to { open = false; typed = "%02X".format(value); typing = true }),
            onPick = { v -> open = false; setParam(id, v) }, onDismiss = { open = false },
        )
    }
    if (open && isLevel) {
        LevelParamDialog(id, value, title, slot, isPeriod, options, setParam,
            onTypeByte = { open = false; typed = "%02X".format(value); typing = true }, onDismiss = { open = false })
    }
    if (resetting) {
        val idle = if (slot == null) BandEngine.defaultParameters.getOrElse(id) { 0 } else BandCall.idleArgument
        AlertDialog(
            onDismissRequest = { resetting = false },
            confirmButton = {
                TextButton(onClick = { resetting = false; onReset?.invoke() }) {
                    Text("RESET", style = techLabel(), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { resetting = false }) { Text("CANCEL", style = techLabel()) } },
            title = { Text("RESET " + title.uppercase() + "?", style = techHeader(), color = AppColors.Cyan) },
            text = { Text("Back to " + BandParams.valueText(id, idle) + ".", style = techLabel(), color = AppColors.TextPrimary) },
            containerColor = AppColors.Navy,
        )
    }
    if (typing) {
        fun commit() {
            val digits = typed.uppercase().filter { it.isDigit() || it in 'A'..'F' }.take(2)
            if (digits.length == 2) setParam(id, digits.toInt(16))
            typing = false
        }
        AlertDialog(
            onDismissRequest = { typing = false },
            confirmButton = { TextButton(onClick = { commit() }) { Text("SET", style = techLabel()) } },
            dismissButton = { TextButton(onClick = { typing = false }) { Text("CANCEL", style = techLabel()) } },
            title = { Text("TYPE A BYTE", style = techHeader(), color = AppColors.Cyan) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Two hex digits. 00–7F is a fixed amount, 80 and up follows a driver.", style = techLabel(), color = AppColors.TextPrimary)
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
}

/**
 * A level or period parameter's picker: what it is and its value now, a slider for the fixed
 * amounts (00–7F), a typed percent (or seconds for a period), then its choices and TYPE A BYTE.
 * A slide or a typed number sets the value and the picker stays open on the new packet.
 */
@Composable
private fun LevelParamDialog(id: Int, value: Int, title: String, slot: Int?, isPeriod: Boolean,
                             options: List<BandComposer.Option>, setParam: (Int, Int) -> Unit,
                             onTypeByte: () -> Unit, onDismiss: () -> Unit) {
    val param = remember(id) { BandParams.param(id) }
    val doc = (if (slot == null) "" else "A knob of the built-in effect this packet calls (argument ${slot + 1}). ") + (param?.doc ?: "")
    val start = if (value in 0 until 0x80) value else 0x40
    var slide by remember(value) { mutableFloatStateOf(start.toFloat()) }
    fun unitText(v: Int): String =
        if (isPeriod) "%.1f".format(java.util.Locale.US, maxOf(1, v and 0x7F) * 0.2) else "${maxOf(0, v and 0x7F) * 100 / 0x7F}"
    var typed by remember(value) { mutableStateOf(unitText(maxOf(0, value))) }
    fun commitTyped() {
        if (isPeriod) {
            val sec = typed.replace(",", ".").toDoubleOrNull() ?: return
            setParam(id, Math.round(sec / 0.2).toInt().coerceIn(1, 0x7F))
        } else {
            val pct = typed.filter { it.isDigit() }.toIntOrNull() ?: return
            setParam(id, ((minOf(100, pct) * 0x7F + 50) / 100).coerceIn(0, 0x7F))
        }
    }
    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth(0.98f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(title.uppercase(), style = techHeader(), color = AppColors.Cyan)
            Text("NOW " + "%02X".format(maxOf(0, value)) + " · " + BandParams.valueText(id, maxOf(0, value)) + ". " + doc,
                style = techLabel(), color = AppColors.TextDim)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Slider(
                    value = slide, onValueChange = { slide = it },
                    onValueChangeFinished = { setParam(id, slide.toInt().coerceIn(0, 0x7F)) },
                    valueRange = 0f..127f, modifier = Modifier.weight(1f).height(40.dp),
                    colors = SliderDefaults.colors(thumbColor = AppColors.Cyan, activeTrackColor = AppColors.Cyan, inactiveTrackColor = AppColors.PanelLine),
                )
                Text(BandParams.valueText(id, slide.toInt().coerceIn(0, 0x7F)), style = techLabel(), color = AppColors.Cyan,
                    textAlign = TextAlign.End, modifier = Modifier.width(92.dp))
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    typed, { t -> typed = t.filter { it.isDigit() || (isPeriod && (it == '.' || it == ',')) }.take(5) },
                    label = { Text(if (isPeriod) "Seconds for one cycle, 0.2 to 25.4." else "0 to 100.", style = techLabel()) },
                    singleLine = true, textStyle = techLabel().copy(color = AppColors.TextPrimary), modifier = Modifier.weight(1f),
                )
                TextButton(onClick = { commitTyped() }) {
                    Text(if (isPeriod) "SET SECONDS" else "SET PERCENT", style = techLabel(), color = AppColors.Cyan)
                }
            }
            Column(Modifier.heightIn(max = 240.dp).verticalScroll(rememberScrollState())) {
                options.forEach { o ->
                    val current = o.value == value
                    Text(o.label, style = techLabel(), color = if (current) AppColors.Cyan else AppColors.TextPrimary,
                        modifier = Modifier.fillMaxWidth().clickable { setParam(id, o.value); onDismiss() }.padding(vertical = 7.dp))
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                TextButton(onClick = onTypeByte) { Text("TYPE A BYTE…", style = techLabel(), color = AppColors.TextPrimary) }
                TextButton(onClick = onDismiss) { Text("DONE", style = techLabel(), color = AppColors.Cyan) }
            }
        }
    }
}

// MARK: colour slots as colours

private val slotQuickColours: List<String> = listOf(
    "FF0000", "FF4000", "FF8800", "FFD000", "80FF00", "00FF60", "00FFD0", "0090FF",
    "4020FF", "A000FF", "FF00C0", "FF6090", "FFB0A0", "FFFFFF", "606060", "000000",
)

/**
 * COLOUR SLOTS: each slot is ONE colour - a block per slot with the LEDs that show it, then all
 * five side by side. A tap opens the slot's picker.
 */
@Composable
private fun SlotRows(packet: String, now: IntArray, say: (String) -> Unit, apply: (String?, String) -> Unit) {
    val slotColours = remember(packet) { BandComposer.slots(packet) }
    val ledNames = listOf("CENTRE", "TOP-R", "BOT-R", "BOT-L", "TOP-L")
    var picking by remember { mutableStateOf<Int?>(null) }
    slotColours.forEachIndexed { index, sc ->
        val users = ArrayList<String>()
        for (led in 0 until 5) {
            if (0x10 + led >= now.size) continue
            val src = now[0x10 + led]
            // A source of 00-04 is the slot itself; 05-09 reads it through its pointer.
            var shows = -1
            if (src <= 4) shows = src else if (src <= 9 && 0x15 + (src - 5) < now.size) shows = now[0x15 + (src - 5)]
            if (shows == index) users.add(ledNames[led])
        }
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)).background(AppColors.Panel)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(4.dp))
                .clickable { picking = index }.padding(horizontal = 8.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(Modifier.size(26.dp).clip(RoundedCornerShape(4.dp)).background(slotColour(sc))
                .border(0.5.dp, AppColors.PanelLine, RoundedCornerShape(4.dp)))
            val who = if (users.isEmpty()) "NOT SHOWN" else users.joinToString(" ")
            Text("SLOT ${index + 1} #" + BandComposer.displayHex(sc) + " · " + who, style = techLabel(),
                color = if (users.isEmpty()) AppColors.TextDim else AppColors.Cyan, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
    if (slotColours.isNotEmpty()) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("TOGETHER", style = techLabel(), color = AppColors.TextDim)
            Row(Modifier.weight(1f).height(14.dp)) {
                slotColours.forEach { sc -> Box(Modifier.weight(1f).fillMaxHeight().background(slotColour(sc))) }
            }
        }
    }
    picking?.let { slot ->
        SlotPickerDialog(packet, slot, slotColours.getOrNull(slot), onDismiss = { picking = null }) { rgb ->
            picking = null
            if (rgb == null) {
                say("A colour is six hex digits, like FF8800")
            } else {
                val next = BandComposer.settingSlot(packet, slot, rgb)
                if (next != null) apply(next, "Colour slot ${slot + 1} = #" + BandComposer.displayHex(rgb))
                else say("No room left in the packet for that — remove a step first")
            }
        }
    }
}

/** One colour slot's picker: quick colours and the palette as blocks, or TYPE RRGGBB. */
@Composable
private fun SlotPickerDialog(packet: String, slot: Int, now: BandComposer.SlotRGB?, onDismiss: () -> Unit,
                             onPick: (BandComposer.SlotRGB?) -> Unit) {
    val nowHex = now?.let { BandComposer.displayHex(it) } ?: ""
    var typed by remember { mutableStateOf(nowHex) }
    val quick = remember {
        slotQuickColours.mapNotNull { q ->
            val rgb = if (q == "000000") BandComposer.SlotRGB(0, 0, 0) else BandComposer.slotRGB(q)
            rgb?.let { q to it }
        }
    }
    val palette = remember {
        val seen = ArrayList<BandComposer.SlotRGB>(quick.map { it.second })
        val out = ArrayList<Pair<String, BandComposer.SlotRGB>>()
        for (i in 0 until 0x1D) {
            val rgb = BandComposer.paletteSlot(i) ?: continue
            if (seen.contains(rgb)) continue
            seen.add(rgb)
            out.add("%02X".format(i) to rgb)
        }
        out
    }
    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth(0.98f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text("COLOUR SLOT ${slot + 1}", style = techHeader(), color = AppColors.Cyan)
            Text("NOW #$nowHex. One colour: red, green and blue together.", style = techLabel(), color = AppColors.TextDim)
            quick.chunked(8).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    row.forEach { (_, rgb) ->
                        Box(Modifier.weight(1f).aspectRatio(1f).clip(RoundedCornerShape(4.dp)).background(slotColour(rgb))
                            .border(0.5.dp, AppColors.PanelLine, RoundedCornerShape(4.dp)).clickable { onPick(rgb) })
                    }
                    repeat(8 - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
            Text("PALETTE", style = techLabel(), color = AppColors.Cyan)
            palette.chunked(8).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    row.forEach { (code, rgb) ->
                        val fill = slotColour(rgb)
                        val luma = 0.299f * fill.red + 0.587f * fill.green + 0.114f * fill.blue
                        Box(Modifier.weight(1f).aspectRatio(1f).clip(RoundedCornerShape(4.dp)).background(fill)
                            .border(0.5.dp, AppColors.PanelLine, RoundedCornerShape(4.dp)).clickable { onPick(rgb) },
                            contentAlignment = Alignment.Center,
                        ) { Text(code, style = techLabel(), color = if (luma > 0.6f) Color.Black else Color.White, maxLines = 1) }
                    }
                    repeat(8 - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    typed, { t -> typed = t.uppercase().filter { it.isDigit() || it in 'A'..'F' }.take(6) },
                    label = { Text("Six hex digits, RRGGBB — like FF8800.", style = techLabel()) }, singleLine = true,
                    textStyle = techLabel().copy(color = AppColors.TextPrimary), modifier = Modifier.weight(1f),
                )
                TextButton(onClick = { onPick(BandComposer.slotRGB(typed)) }) { Text("USE", style = techLabel(), color = AppColors.Cyan) }
            }
        }
    }
}

@Composable
private fun ParametersSection(packet: String, help: String, setHelp: (String) -> Unit, openGroup: BandParam.Group?,
                              setOpenGroup: (BandParam.Group?) -> Unit, setParam: (Int, Int) -> Unit,
                              resetParam: (Int, Int?, String) -> Unit, say: (String) -> Unit, apply: (String?, String) -> Unit) {
    val now = remember(packet) { BandComposer.locate(packet)?.let { BandEngine.parameters(it.body) } }
    val idle = BandEngine.defaultParameters
    val groups = remember { BandParam.Group.values().filter { it != BandParam.Group.internalState } }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        val open = SectionHeader("8 · EVERY PARAMETER", "params",
            "The engine's own settings. Every effect works by setting these: what each LED shows, brightness, three oscillators, gradients, patterns. Set any of them here; a value can be fixed or FOLLOW an oscillator, a pattern or random.", help, setHelp)
        if (open && now != null && now.isNotEmpty()) {
            groups.forEach { g ->
                val params = BandParams.inGroup(g).filter { it.id < now.size }
                val changed = params.count { now[it.id] != idle[it.id] }
                val isOpen = openGroup == g
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp)).background(AppColors.Panel)
                        .clickable { setOpenGroup(if (isOpen) null else g) }.padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(if (isOpen) Icons.Default.Remove else Icons.Default.Add, null, tint = AppColors.CyanDim, modifier = Modifier.size(14.dp))
                    Text(g.rawValue.uppercase(), style = techLabel(), color = AppColors.TextPrimary, modifier = Modifier.weight(1f))
                    Text(if (changed > 0) "$changed SET" else "${params.size}", style = techLabel(), color = if (changed > 0) AppColors.Cyan else AppColors.TextDim)
                }
                if (isOpen && g == BandParam.Group.slots) {
                    SlotRows(packet, now, say, apply)
                } else if (isOpen) {
                    // Gradients and sequences first as pictures, then their rows.
                    if (g == BandParam.Group.gradients) LabGradientRows(packet, now, say, apply, setParam)
                    if (g == BandParam.Group.sequences) LabPatternRows(packet, now, say, apply, setParam)
                    params.forEach { p ->
                        key(p.id) {
                            ParamRow(p.id, now[p.id], set = now[p.id] != idle[p.id], packet = packet, setParam = setParam,
                                onReset = { resetParam(p.id, null, p.name) })
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun TimingSection(packet: String, help: String, setHelp: (String) -> Unit, apply: (String?, String) -> Unit) {
    val t = remember(packet) { BandComposer.timing(packet) } ?: return
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val open = SectionHeader("4 · TIMING", "timing",
            "The band draws 30 frames a pass. Speed is how long each frame lasts, Plays is how many passes, Fade is the fade-out at the end, Start delays the beginning, Hold keeps the last image into the fade.", help, setHelp)
        if (open) {
        TimingRow(packet, t, "Speed", StepField.Kind.speed, t.speed, apply) { x, v -> x.copy(speed = v) }
        TimingRow(packet, t, "Plays", StepField.Kind.repeats, t.repeats, apply) { x, v -> x.copy(repeats = v) }
        TimingRow(packet, t, "Fade", StepField.Kind.fade, t.fade, apply) { x, v -> x.copy(fade = v) }
        TimingRow(packet, t, "Start", StepField.Kind.startDelay, t.startDelay, apply) { x, v -> x.copy(startDelay = v) }
        TimingRow(packet, t, "Hold", StepField.Kind.hold, t.hold, apply) { x, v -> x.copy(hold = v) }
        Text(t.summary.uppercase(), style = techLabel(), color = AppColors.TextDim)
        }
    }
}

@Composable
private fun TimingRow(packet: String, t: BandComposer.Timing, label: String, kind: StepField.Kind, current: Int,
                      apply: (String?, String) -> Unit, change: (BandComposer.Timing, Int) -> BandComposer.Timing) {
    val options = BandComposer.options(StepField(0, kind, label)).map { it.value to it.label }
    val value = options.firstOrNull { it.first == current }?.second
        ?: if (kind == StepField.Kind.startDelay) "After " + BandComposer.seconds(current * 20) else "$current"
    ChoiceRow(label, value, options, current, preview = { v -> BandComposer.settingTiming(packet, change(t, v)) }) { picked ->
        apply(BandComposer.settingTiming(packet, change(t, picked)), "$label changed")
    }
}

@Composable
private fun BuzzSection(packet: String, help: String, setHelp: (String) -> Unit, apply: (String?, String) -> Unit) {
    val current = remember(packet) { BandComposer.buzz(packet) }
    val ctx = LocalContext.current
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val open = SectionHeader("5 · BUZZ", "buzz", "The vibration pattern at the end of the program. The band has eleven; the times are the firmware's own. A band can have vibration switched off from the park app.", help, setHelp)
        if (open) ChoiceRow("Buzz", BandBlocks.buzzLabel(current), BandBlocks.buzzOptions, current) { picked ->
            // The phone plays the pattern as it is picked, pulse for pulse.
            BandBuzzPlayer.play(ctx, picked)
            apply(BandComposer.settingBuzz(packet, picked), BandBlocks.buzzLabel(picked))
        }
        if (open && current in 1..11) {
            SceneButton("FEEL THIS BUZZ ON THE PHONE") { BandBuzzPlayer.play(ctx, current) }
        }
    }
}

@Composable
private fun ReachSection(packet: String, help: String, setHelp: (String) -> Unit, apply: (String?, String) -> Unit) {
    val dbm = remember(packet) { BandComposer.rangeDbm(packet) }
    val channel = remember(packet) { BandComposer.channel(packet) }
    val ranges = listOf(0 to "No wake record") + BandComposer.rangeOptions.map { it.dbm to it.label }
    val rangeName = dbm?.let { now -> BandComposer.rangeOptions.firstOrNull { it.dbm == now }?.label ?: "$now dBm" } ?: "No wake record"
    val guards = listOf(0 to "None", 1 to "Marker E1", 2 to "Marker E2", 3 to "Marker E3", 4 to "Marker E0")
    val fields = if (dbm == null) emptyList() else BandComposer.WakeField.values().toList()
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        val open = SectionHeader("6 · WHO GETS IT", "reach",
            "RANGE is how strong the signal must be for a band to react: every band, or only ones close to the transmitter. STAYS ENGAGED is how long the band keeps listening afterwards. REPEAT GUARD: bands ignore a packet whose marker they took in the last 5 s, so one broadcast plays once instead of restarting; RE-FIRE EVERY SEND (Settings) changes the marker on each send so sending again always plays.", help, setHelp)
        if (open) ChoiceRow("Range", rangeName, ranges, dbm ?: 0) { picked ->
            apply(BandComposer.settingRange(packet, if (picked == 0) null else picked), "Range changed")
        }
        if (open) for (f in fields) {
            val now = BandComposer.wakeValue(packet, f) ?: 0
            val options = f.options.map { it.value to it.label }
            ChoiceRow(f.label, f.options.firstOrNull { it.value == now }?.label ?: "$now", options, now) { picked ->
                apply(BandComposer.settingWake(packet, f, picked), f.label + " changed")
            }
        }
        if (open) ChoiceRow("Repeat guard", guards.firstOrNull { it.first == channel }?.second ?: "?", guards, channel) { picked ->
            apply(BandComposer.settingChannel(packet, picked), if (picked == 0) "No repeat guard" else "Repeat guard set")
        }
    }
}

@Composable
private fun StepsSection(packet: String, help: String, setHelp: (String) -> Unit, onTap: (Int) -> Unit) {
    val steps = remember(packet) { BandComposer.steps(packet) }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        val open = SectionHeader("7 · EVERY STEP — TAP TO CHANGE", "steps",
            "The program exactly as the band reads it, one row per instruction. Tap a row to change it, type its bytes, or remove it. The first two rows are the timing bytes.", help, setHelp)
        if (open) steps.forEachIndexed { i, s ->
            Row(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)).background(AppColors.Panel)
                    .clickable { onTap(i) }.padding(horizontal = 6.dp, vertical = 5.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(s.hex.ifEmpty { "—" }, style = techLabel(), color = AppColors.Cyan, maxLines = 1, modifier = Modifier.width(72.dp))
                Column(Modifier.weight(1f)) {
                    Text(s.title.uppercase(), style = techLabel(), color = AppColors.TextPrimary)
                    Text(s.detail, style = techLabel(), color = AppColors.TextDim)
                }
                Icon(Icons.Default.Edit, "Edit", tint = AppColors.CyanDim, modifier = Modifier.size(12.dp))
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ActionRow(packet: String, hasEffect: Boolean, undo: String, onAdd: () -> Unit, onUndo: () -> Unit,
                      onCompare: () -> Unit = {}, onVary: () -> Unit = {}, add: Boolean = true) {
    val pad = PaddingValues(horizontal = 12.dp, vertical = 0.dp)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (hasEffect && add) {
            OutlinedButton(onClick = onAdd, contentPadding = pad, modifier = Modifier.height(32.dp)) {
                Icon(Icons.Default.Add, null, modifier = Modifier.size(14.dp)); Spacer(Modifier.width(4.dp)); Text("ADD A STEP", style = techLabel())
            }
        }
        if (undo.isNotEmpty() && undo != packet) {
            OutlinedButton(onClick = onUndo, contentPadding = pad, modifier = Modifier.height(32.dp)) {
                Text("UNDO", style = techLabel())
            }
            OutlinedButton(onClick = onCompare, contentPadding = pad, modifier = Modifier.height(32.dp)) {
                Text("COMPARE", style = techLabel())
            }
        }
        if (hasEffect) {
            OutlinedButton(onClick = onVary, contentPadding = pad, modifier = Modifier.height(32.dp)) {
                Text("MORE LIKE THIS", style = techLabel())
            }
        }
    }
}

// MARK: a band face playing a packet

/**
 * A band face that plays [hex] exactly as the band would (its frames, repeats, fade), on a loop.
 * Drawn in the SETTINGS → BAND DISPLAY look, from the shared timeline cache and clock (BandLoopFace).
 */
@Composable
fun LabBandTile(hex: String, modifier: Modifier = Modifier) {
    BandLoopFace(hex, modifier, cells = 29)
}

// MARK: gallery

data class GalleryTile(val name: String, val hex: String, val change: String)
data class GalleryRequest(val title: String, val tiles: List<GalleryTile>, val selectedHex: String)

fun startTiles(extended: Boolean): List<GalleryTile> {
    val out = ArrayList<GalleryTile>()
    BandBlocks.looks.forEach { out.add(GalleryTile(it.name, HexUtils.canonicalHex(it.hex).uppercase(), "Started from " + it.name)) }
    out.add(GalleryTile("Wake ping only", HexUtils.canonicalHex(PacketBuilder.WAKEUP_PING).uppercase(), "Started from the wake ping"))
    if (extended) {
        LabPacketBuilderExperiments().forEach { out.add(it) }
    }
    return out
}

/** Experiments are optional (Extended) looks; kept separate so the list builds even if absent. */
private fun LabPacketBuilderExperiments(): List<GalleryTile> =
    runCatching {
        com.magicmaker.android.core.LabPacketBuilder.experiments.map {
            GalleryTile("Experiment: " + it.name, HexUtils.canonicalHex(it.hex).uppercase(), "Started from an experiment")
        }
    }.getOrDefault(emptyList())

@Composable
private fun LabGalleryDialog(req: GalleryRequest, onPick: (GalleryTile) -> Unit, onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.86f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(req.title, style = techHeader(), color = AppColors.Cyan, modifier = Modifier.weight(1f))
                TextButton(onClick = onDismiss) { Text("CLOSE", style = techLabel()) }
            }
            LazyVerticalGrid(columns = GridCells.Adaptive(100.dp), verticalArrangement = Arrangement.spacedBy(10.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                items(req.tiles) { tile ->
                    val selected = tile.hex == req.selectedHex
                    Column(
                        Modifier.clip(RoundedCornerShape(8.dp)).background(AppColors.Panel)
                            .border(if (selected) 2.dp else 1.dp, if (selected) AppColors.Cyan else AppColors.PanelLine, RoundedCornerShape(8.dp))
                            .clickable { onPick(tile) }.padding(6.dp),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        LabBandTile(tile.hex, Modifier.size(72.dp))
                        Text(tile.name.uppercase(), style = techLabel(), color = if (selected) AppColors.Cyan else AppColors.TextPrimary, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

// MARK: palette strip

private val quickColours: List<String> = listOf(
    "FF0000", "FF4000", "FF8800", "FFD000", "80FF00", "00FF60", "00FFD0", "0090FF",
    "4020FF", "A000FF", "FF00C0", "FF6090", "FFB0A0", "FFFFFF", "606060", "200800",
)

private fun slotColour(rgb: BandComposer.SlotRGB): Color {
    val d = BandComposer.led(rgb).display()
    return Color(d.first.toFloat(), d.second.toFloat(), d.third.toFloat())
}

/** One colour: a block in its true colour with its hex code; a tap opens the band's 32 palette
 *  entries as a grid of colour blocks, each with its code. `custom` is the slot's any-colour value,
 *  when it has one (it then wins over the palette colour); `onAny` sets an any-colour value from
 *  "RRGGBB" (null hides the any-colour controls). */
@Composable
fun LabPaletteStrip(
    label: String, selected: Int, custom: BandComposer.SlotRGB? = null, onAny: ((String) -> Unit)? = null,
    onPick: (Int) -> Unit,
) {
    var picking by remember { mutableStateOf(false) }
    var typed by remember { mutableStateOf("") }
    var wheel by remember { mutableStateOf(false) }
    if (wheel && onAny != null) {
        val start = custom?.let { BandComposer.displayHex(it) } ?: "FF8800"
        val initial = remember(start) {
            val v = start.toIntOrNull(16) ?: 0xFF8800
            VFDRGB((v shr 16) and 0xFF, (v shr 8) and 0xFF, v and 0xFF)
        }
        VFDColorPickerDialog(title = label.uppercase() + " · ANY COLOUR", initial = initial, onDismiss = { wheel = false }) { rgb ->
            wheel = false
            onAny("%02X%02X%02X".format(rgb.r, rgb.g, rgb.b))
        }
    }
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp)).background(AppColors.Panel)
            .border(1.dp, AppColors.PanelLine, RoundedCornerShape(5.dp))
            .clickable { picking = true }.padding(horizontal = 8.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (custom != null) {
            Box(Modifier.size(30.dp).clip(RoundedCornerShape(4.dp)).background(slotColour(custom))
                .border(0.5.dp, AppColors.PanelLine, RoundedCornerShape(4.dp)))
        } else {
            ColourBlock(selected, ringed = false, modifier = Modifier.size(30.dp))
        }
        val text = if (custom != null) label + " · RGB #" + BandComposer.displayHex(custom) else label
        Text(text.uppercase(), style = techLabel(), color = AppColors.TextDim)
    }
    if (picking) {
        Dialog(onDismissRequest = { picking = false }) {
            Column(
                Modifier.fillMaxWidth(0.98f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                    .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(label.uppercase(), style = techHeader(), color = AppColors.Cyan)
                for (row in 0 until 4) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        for (col in 0 until 8) {
                            val i = row * 8 + col
                            ColourBlock(i, ringed = custom == null && i == selected, modifier = Modifier.weight(1f).aspectRatio(1f).clickable {
                                picking = false
                                onPick(i)
                            })
                        }
                    }
                }
                if (onAny != null) {
                    Text("ANY COLOUR", style = techLabel(), color = AppColors.Cyan)
                    for (row in 0 until 2) {
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            for (col in 0 until 8) {
                                val q = quickColours[row * 8 + col]
                                val fill = remember(q) { BandComposer.slotRGB(q)?.let { slotColour(it) } ?: Color.Black }
                                Box(Modifier.weight(1f).aspectRatio(1f).clip(RoundedCornerShape(4.dp)).background(fill)
                                    .border(0.5.dp, AppColors.PanelLine, RoundedCornerShape(4.dp))
                                    .clickable {
                                        picking = false
                                        onAny(q)
                                    })
                            }
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(
                            typed, { t -> typed = t.uppercase().filter { it.isDigit() || it in 'A'..'F' }.take(6) },
                            label = { Text("RRGGBB", style = techLabel()) }, singleLine = true,
                            textStyle = techLabel().copy(color = AppColors.TextPrimary),
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(onClick = {
                            picking = false
                            onAny(typed)
                        }) { Text("USE", style = techLabel(), color = AppColors.Cyan) }
                        TextButton(onClick = {
                            picking = false
                            wheel = true
                        }) { Text("WHEEL…", style = techLabel(), color = AppColors.Cyan) }
                    }
                }
            }
        }
    }
}

/** A palette entry as a block of its true colour with its two-digit hex code on it. */
@Composable
private fun ColourBlock(index: Int, ringed: Boolean, modifier: Modifier = Modifier) {
    val special = index >= 0x1D
    val fill = if (special) Color(0xFF141F33) else labSwatchColor(index)
    val code = when (index) { 0x1D -> "OFF"; 0x1E -> "OWN"; 0x1F -> "RND"; else -> "%02X".format(index) }
    val luma = 0.299f * fill.red + 0.587f * fill.green + 0.114f * fill.blue
    Box(
        modifier.clip(RoundedCornerShape(4.dp)).background(fill)
            .border(if (ringed) 2.5.dp else 0.5.dp, if (ringed) Color.White else AppColors.PanelLine, RoundedCornerShape(4.dp)),
        contentAlignment = Alignment.Center,
    ) { Text(code, style = techLabel(), color = if (!special && luma > 0.6f) Color.Black else Color.White, maxLines = 1) }
}

// MARK: step editor

@Composable
private fun LabStepEditorDialog(packet: String, index: Int, onApply: (String, String) -> Unit, onDismiss: () -> Unit) {
    var draft by remember { mutableStateOf(packet) }
    var typed by remember { mutableStateOf("") }
    var problem by remember { mutableStateOf<String?>(null) }
    val steps = BandComposer.steps(draft)
    val step = steps.getOrNull(index)
    LaunchedEffect(step?.hex) { if (typed.isEmpty()) typed = step?.hex ?: "" }
    val check = BandCheck.check(draft, true)

    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth(0.96f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                LabBandTile(draft, Modifier.size(60.dp))
                Column(Modifier.weight(1f)) {
                    Text(check.headline.uppercase(), style = techLabel(), color = if (check.level == BandCheck.Level.bad) MaterialTheme.colorScheme.error else AppColors.Cyan)
                    step?.let { Text(it.detail, style = techLabel(), color = AppColors.TextDim) }
                }
            }
            if (step != null) {
                step.fields.forEach { f -> StepFieldEditor(draft, step, f) { newDraft -> draft = newDraft; typed = BandComposer.steps(newDraft).getOrNull(index)?.hex ?: typed } }
                OutlinedTextField(typed, { typed = it.uppercase() }, label = { Text("ITS BYTES (HEX)", style = techLabel()) }, singleLine = true, modifier = Modifier.fillMaxWidth(), textStyle = techLabel().copy(color = AppColors.CyanDim))
                problem?.let { Text(it, style = techLabel(), color = MaterialTheme.colorScheme.error) }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = {
                        val digits = typed.uppercase().filter { it.isDigit() || it in 'A'..'F' }
                        if (digits.isEmpty() || digits.length % 2 != 0) { problem = "Type whole bytes: two hex digits each." }
                        else {
                            val next = BandComposer.replacingStep(draft, step, HexUtils.hexToBytes(digits))
                            if (next == null) problem = "That does not fit (31 bytes at most)." else { draft = next; problem = null }
                        }
                    }, modifier = Modifier.weight(1f)) { Text("USE BYTES", style = techLabel()) }
                    if (step.start >= 2 && step.length > 0) {
                        OutlinedButton(onClick = {
                            BandComposer.removingStep(draft, step)?.let { onApply(it, "Removed " + step.title) }
                        }, colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error), modifier = Modifier.weight(1f)) { Text("REMOVE", style = techLabel()) }
                    }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = onDismiss, modifier = Modifier.weight(1f)) { Text("CANCEL", style = techLabel()) }
                Button(onClick = { onApply(draft, "Changed " + (step?.title ?: "a step")) }, enabled = draft != packet, modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(containerColor = AppColors.Cyan, contentColor = AppColors.Navy)) { Text("APPLY", style = techLabel()) }
            }
        }
    }
}

@Composable
private fun StepFieldEditor(draft: String, step: ProgramStep, field: StepField, onChange: (String) -> Unit) {
    val current = BandComposer.value(draft, step, field) ?: 0
    when (field.kind) {
        StepField.Kind.palette -> LabPaletteStrip(field.label, current) { v -> BandComposer.setting(draft, step, field, v)?.let(onChange) }
        StepField.Kind.value -> {
            val param = field.param
            val choices = if (param != null) BandComposer.options(field).map { it.value to it.label } else emptyList()
            if (param != null && choices.isNotEmpty()) {
                ChoiceRow(field.label, BandParams.valueText(param, current), choices, current) { v ->
                    BandComposer.setting(draft, step, field, v)?.let(onChange)
                }
            } else Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(field.label.uppercase(), style = techLabel(), color = AppColors.TextDim)
                IconButton(onClick = { BandComposer.setting(draft, step, field, (current - 1).coerceAtLeast(0))?.let(onChange) }) { Icon(Icons.Default.Remove, null, tint = AppColors.CyanDim) }
                Text("%02X".format(current), style = techLabel(), color = AppColors.TextPrimary)
                IconButton(onClick = { BandComposer.setting(draft, step, field, (current + 1).coerceAtMost(255))?.let(onChange) }) { Icon(Icons.Default.Add, null, tint = AppColors.CyanDim) }
            }
        }
        else -> {
            val options = BandComposer.options(field).map { it.value to it.label }
            ChoiceRow(field.label, options.firstOrNull { it.first == current }?.second ?: "%02X".format(current), options, current) { v ->
                BandComposer.setting(draft, step, field, v)?.let(onChange)
            }
        }
    }
}

@Composable
private fun AddStepDialog(onPick: (BandBlocks.StepChoice) -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text("CANCEL", style = techLabel()) } },
        title = { Text("ADD A STEP", style = techHeader(), color = AppColors.Cyan) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                BandBlocks.addableSteps.forEach { choice ->
                    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp)).background(AppColors.Panel).clickable { onPick(choice) }.padding(8.dp)) {
                        Column { Text(choice.name.uppercase(), style = techLabel(), color = AppColors.TextPrimary); Text(choice.note, style = techLabel(), color = AppColors.TextDim) }
                    }
                }
            }
        },
        containerColor = AppColors.Navy,
    )
}
