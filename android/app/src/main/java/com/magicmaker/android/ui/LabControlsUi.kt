package com.magicmaker.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandControl
import com.magicmaker.android.core.BandControls
import com.magicmaker.android.core.HexUtils

/**
 * ALL BAND CONTROLS — the complete instruction set (BandControls), at the bottom of the Lab above
 * the stored presets. Every control the band understands, grouped by family, each with its plain
 * description, byte format and ADD TO PACKET (appends it to the effect being built). Mirror of iOS
 * LabControlsSection.
 */
@Composable
fun LabControlsSection(hex: String, onAdd: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    var openFamily by remember { mutableStateOf<BandControl.Family?>(null) }
    var detail by remember { mutableStateOf<BandControl?>(null) }
    val canAdd = remember(hex) { BandComposer.locate(HexUtils.canonicalHex(hex)) != null }

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            Modifier.fillMaxWidth().clickable { open = !open },
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(if (open) Icons.Default.ExpandMore else Icons.Default.ChevronRight, null, tint = AppColors.CyanDim, modifier = Modifier.size(16.dp))
            Text("ALL BAND CONTROLS", style = techHeader(), color = AppColors.Cyan, modifier = Modifier.weight(1f))
            Text("${BandControls.all.size}", style = techLabel(), color = AppColors.TextDim)
        }
        if (open) {
            Text("Every instruction the band's light engine understands. Tap one to read what it does; ADD TO PACKET drops it into the effect you are building, where you can edit it like any other step.",
                style = techLabel(), color = AppColors.TextDim)
            if (!canAdd) Text("Load or build an effect above to add controls to it.", style = techLabel(), color = AppColors.Amber)
            BandControl.Family.values().forEach { family ->
                FamilyBlock(family, openFamily == family, onToggle = { openFamily = if (openFamily == family) null else family }, onControl = { detail = it })
            }
        }
    }

    detail?.let { control ->
        ControlDetailDialog(control, canAdd, onAdd = {
            detail = null
            BandComposer.appendingStep(HexUtils.canonicalHex(hex), control.bytes)?.let(onAdd)
        }, onDismiss = { detail = null })
    }
}

@Composable
private fun FamilyBlock(family: BandControl.Family, expanded: Boolean, onToggle: () -> Unit, onControl: (BandControl) -> Unit) {
    val controls = remember(family) { BandControls.inFamily(family) }
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp)).background(AppColors.Panel).clickable { onToggle() }
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(if (expanded) "–" else "+", style = techLabel(), color = AppColors.CyanDim, modifier = Modifier.width(14.dp))
            Text(family.rawValue.uppercase(), style = techLabel(), color = AppColors.TextPrimary, modifier = Modifier.weight(1f))
            Text("${controls.size}", style = techLabel(), color = AppColors.TextDim)
        }
        if (expanded) {
            Text(family.blurb, style = techLabel(), color = AppColors.TextDim, modifier = Modifier.padding(horizontal = 4.dp))
            controls.forEach { control ->
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp)).background(AppColors.Panel.copy(alpha = 0.5f))
                        .clickable { onControl(control) }.padding(horizontal = 6.dp, vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(control.hex, style = techLabel(), color = AppColors.Cyan, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.width(70.dp))
                    Column(Modifier.weight(1f)) {
                        Text(control.name.uppercase(), style = techLabel(), color = AppColors.TextPrimary)
                        Text(control.doc, style = techLabel(), color = AppColors.TextDim, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                    if (control.caution.isNotEmpty()) Icon(Icons.Default.Warning, null, tint = AppColors.Amber, modifier = Modifier.size(12.dp))
                }
            }
        }
    }
}

@Composable
private fun ControlDetailDialog(control: BandControl, canAdd: Boolean, onAdd: () -> Unit, onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth(0.96f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(16.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(control.name.uppercase(), style = techHeader(), color = AppColors.Cyan)
            Text(control.family.rawValue.uppercase(), style = techLabel(), color = AppColors.CyanDim)
            Text(control.doc, style = techLabel(), color = AppColors.TextPrimary)
            field("FORMAT", control.format)
            field("EXAMPLE BYTES", control.hex)
            if (!control.lightsOnItsOwn) Text("This control ends or gates the program; it does not light the LEDs by itself. Combine it with colour and motion steps.", style = techLabel(), color = AppColors.TextDim)
            if (control.caution.isNotEmpty()) Text("⚠︎ " + control.caution, style = techLabel(), color = AppColors.Amber)
            if (control.lightsOnItsOwn) {
                Text("PREVIEW (THIS CONTROL AFTER A SOLID COLOUR)", style = techLabel(), color = AppColors.CyanDim)
                LabBandTile(demo(control), Modifier.size(90.dp))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = onDismiss, modifier = Modifier.weight(1f)) { Text("CLOSE", style = techLabel()) }
                Button(onClick = onAdd, enabled = canAdd, modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(containerColor = AppColors.Cyan, contentColor = AppColors.Navy)) {
                    Text(if (canAdd) "ADD TO PACKET" else "BUILD AN EFFECT FIRST", style = techLabel())
                }
            }
        }
    }
}

@Composable
private fun field(title: String, value: String) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(title, style = techLabel(), color = AppColors.CyanDim)
        Text(value, style = techLabel(), color = AppColors.TextPrimary)
    }
}

/** A minimal effect that shows the control doing something: a solid colour then the control. */
private fun demo(control: BandControl): String {
    val body = byteArrayOf(0x00, 0x25, 0x0E, 0xFB.toByte()) + control.bytes + byteArrayOf(0xB0.toByte())
    return "8301E9" + "%02X".format(body.size) + HexUtils.bytesToHex(body).uppercase()
}
