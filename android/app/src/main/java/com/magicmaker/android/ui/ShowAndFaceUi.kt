package com.magicmaker.android.ui

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandFaceRender
import com.magicmaker.android.core.BandFaceStyle
import com.magicmaker.android.core.ShowHistoryEntry
import com.magicmaker.android.data.MagicStore
import com.magicmaker.android.service.MagicMakerForegroundService
import com.magicmaker.android.service.ServiceState
import kotlin.math.roundToInt

// The show history, the show's switches, the buzz played on the phone and the band preview styles:
// the Compose side of iOS TxEngine's show history, BandBuzzPlayer and SETTINGS → BAND PREVIEW.

// MARK: - A buzz, felt on the phone

/**
 * Plays one of the band's buzz patterns on the phone's own motor (the pulses come from
 * `BandBlocks.buzzPulses`), so a buzz can be felt before it is sent.
 */
object BandBuzzPlayer {
    fun play(context: Context, pattern: Int) {
        val pulses = BandBlocks.buzzPulses(pattern).filter { it.ms > 0 }
        if (pulses.isEmpty()) return
        runCatching {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                context.getSystemService(VibratorManager::class.java)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            if (vibrator == null || !vibrator.hasVibrator()) return
            val timings = LongArray(pulses.size) { pulses[it].ms.toLong() }
            // Strengths as they are when the motor can do them; otherwise every pulse at the
            // phone's own strength.
            val strengths = vibrator.hasAmplitudeControl()
            val amplitudes = IntArray(pulses.size) {
                val s = pulses[it].strength.coerceIn(0, 255)
                if (s == 0) 0 else if (strengths) s else VibrationEffect.DEFAULT_AMPLITUDE
            }
            vibrator.cancel()
            vibrator.vibrate(VibrationEffect.createWaveform(timings, amplitudes, -1))
        }
    }
}

// MARK: - The band preview's style

/** The band preview's style (SETTINGS → BAND PREVIEW), read once and kept in step with changes. */
object BandFaceUi {
    private var loaded: Boolean = false
    var style: BandFaceStyle by mutableStateOf(BandFaceStyle())
        private set

    private fun store(context: Context): MagicStore? =
        runCatching { (context.applicationContext as? MagicMakerApp)?.store }.getOrNull()

    fun ensureLoaded(context: Context) {
        if (loaded) return
        val s = store(context) ?: return
        loaded = true
        style = s.getBandFaceStyle()
    }

    fun set(context: Context, next: BandFaceStyle) {
        loaded = true
        style = next
        store(context)?.saveBandFaceStyle(next)
    }
}

/** The style every band face is drawn in; a face that reads it follows SETTINGS → BAND PREVIEW. */
@Composable
fun rememberBandFaceStyle(): BandFaceStyle {
    val context = LocalContext.current
    remember(context) { BandFaceUi.ensureLoaded(context); 0 }
    return BandFaceUi.style
}

/**
 * Draw the band's face in [style]. [leds] are the five LEDs in hardware order (centre, top-right,
 * bottom-right, bottom-left, top-left), each a display colour or null when off. The dots style is
 * the plain face ([drawBandFace]); the others paint `BandFaceRender`'s grid, one rect a cell.
 */
fun DrawScope.drawStyledBandFace(leds: List<Color?>, style: BandFaceStyle, spill: Boolean = true) {
    fun led(k: Int): Color? = leds.getOrNull(k)
    val s: Float = size.minDimension
    // Cells of about three pixels, never more than the full face.
    val n: Int = (s / 3f).toInt().coerceIn(17, BandFaceRender.size)
    val img: IntArray = if (style.kind == BandFaceStyle.Kind.dots) IntArray(0) else BandFaceRender.render(
        List(5) { k -> led(k)?.let { BandFaceRender.Led(it.red.toDouble(), it.green.toDouble(), it.blue.toDouble()) } },
        style, n,
    )
    if (img.size != n * n * 3) {
        drawBandFace(tr = led(1), br = led(2), bl = led(3), tl = led(4), core = led(0), spill = spill)
        return
    }
    val ox: Float = (size.width - s) / 2f
    val oy: Float = (size.height - s) / 2f
    val cell: Float = s / n
    val cellSize = Size(cell + 0.6f, cell + 0.6f)   // a hair over, so no seams show between cells
    for (y in 0 until n) {
        for (x in 0 until n) {
            val i = (y * n + x) * 3
            val r = img[i]
            val g = img[i + 1]
            val b = img[i + 2]
            if (r == 0 && g == 0 && b == 0) continue
            drawRect(Color(r, g, b), topLeft = Offset(ox + x * cell, oy + y * cell), size = cellSize)
        }
    }
}

// MARK: - The show's switches

@Composable
private fun SwitchRow(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), style = techLabel(), color = if (checked) AppColors.Cyan else AppColors.TextDim)
        Switch(checked, onChange, modifier = Modifier.height(32.dp))
    }
}

/**
 * NEXT WHEN EFFECT ENDS and SHOW BUZZES: the show's pacing and whether its effects may buzz. The
 * service reads both from the store at every show step, so a change takes hold with the next one.
 */
@Composable
fun ShowOptionSwitches(store: MagicStore) {
    // Read again whenever the show history changes too, so two open copies stay in step.
    val svc by ServiceState.state.collectAsState()
    var whenEnds by remember(svc.showHistoryRevision) { mutableStateOf(store.getShowWhenEffectEnds()) }
    var buzzes by remember(svc.showHistoryRevision) { mutableStateOf(store.getShowBuzzEnabled()) }
    Column {
        SwitchRow("NEXT WHEN EFFECT ENDS", whenEnds) { on ->
            whenEnds = on
            store.saveShowWhenEffectEnds(on)
        }
        SwitchRow("SHOW BUZZES", buzzes) { on ->
            buzzes = on
            store.saveShowBuzzEnabled(on)
        }
    }
}

// MARK: - SHOW HISTORY

/**
 * SHOW HISTORY: every effect the show has made, newest first. Each row plays its effect; a tap
 * sends it, SAVE puts it in the Transmit library as a preset.
 */
@Composable
fun ShowHistoryDialog(app: MagicMakerApp, state: ServiceState.UiState, onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val items: List<ShowHistoryEntry> = remember(state.showHistoryRevision) { app.store.getShowHistory() }
    var note by remember { mutableStateOf("") }
    var confirmClear by remember { mutableStateOf(false) }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(
            Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.92f).clip(RoundedCornerShape(10.dp)).background(AppColors.Navy)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(10.dp)).padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(AppDimens.gap), verticalAlignment = Alignment.CenterVertically) {
                OutlinedButton(onClick = onDismiss, modifier = Modifier.height(32.dp),
                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 0.dp)) { Text("← BACK", style = techLabel()) }
                Button(onClick = {
                    if (!state.randomShowEnabled && !state.running) MagicMakerForegroundService.start(ctx)
                    MagicMakerForegroundService.setRandomShow(ctx, enabled = !state.randomShowEnabled)
                }, modifier = Modifier.height(32.dp), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 0.dp)) {
                    Text(if (state.randomShowEnabled) "STOP SHOW" else "START SHOW", style = techLabel())
                }
                OutlinedButton(onClick = { confirmClear = true }, enabled = items.isNotEmpty(), modifier = Modifier.height(32.dp),
                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 0.dp)) { Text("CLEAR", style = techLabel()) }
            }
            ShowOptionSwitches(app.store)
            Text(
                if (note.isEmpty()) "SHOW HISTORY · ${items.size} · TAP SENDS · SAVE KEEPS" else note.uppercase(),
                style = techLabel(), color = if (note.isEmpty()) AppColors.TextDim else AppColors.Cyan,
                maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            HorizontalDivider(color = AppColors.PanelLine, thickness = 0.5.dp)
            if (items.isEmpty()) {
                Text("NOTHING YET — START THE SHOW", style = techLabel(), color = AppColors.TextDim)
                Text("EVERY EFFECT IT MAKES LANDS HERE", style = techLabel(), color = AppColors.TextDim)
            } else {
                LazyColumn(Modifier.weight(1f)) {
                    items(items, key = { it.id }) { item ->
                        val name = item.label.removePrefix("Show: ")
                        Row(
                            Modifier.fillMaxWidth().clickable {
                                MagicMakerForegroundService.transmit(ctx, item.hex)
                                note = "SENT: " + item.label
                            }.padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            // The same face as the Lab's, at row size, playing the effect.
                            LabBandTile(item.hex, Modifier.size(40.dp))
                            Text(name.uppercase(), Modifier.weight(1f), style = techLabel(), color = AppColors.TextPrimary,
                                maxLines = 2, overflow = TextOverflow.Ellipsis)
                            OutlinedButton(onClick = {
                                val refusal = app.store.saveCustomPreset(name, item.hex)
                                note = refusal ?: ("SAVED TO THE LIBRARY: $name")
                            }, modifier = Modifier.height(30.dp), contentPadding = PaddingValues(horizontal = 10.dp, vertical = 0.dp)) {
                                Text("SAVE", style = techLabel(), color = AppColors.Cyan)
                            }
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
                TextButton(onClick = { confirmClear = false; app.store.clearShowHistory(); note = "" }) {
                    Text("CLEAR", style = techLabel(), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("CANCEL", style = techLabel()) } },
            title = { Text("CLEAR THE SHOW HISTORY?", style = techHeader(), color = AppColors.Cyan) },
            text = { Text("Saved presets stay in the library.", style = techLabel(), color = AppColors.TextPrimary) },
            containerColor = AppColors.Navy,
        )
    }
}

// MARK: - SETTINGS → BAND PREVIEW

/** The rainbow wheel on five LEDs: what the BAND PREVIEW section plays while it is adjusted. */
private val facePreviewHex: String by lazy {
    BandComposer.compose(
        BandComposer.Layout.five, listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.Motion.builtIn(0xB0), 0,
        BandComposer.Timing(startDelay = 0, hold = 0, speed = 1, fade = 0, repeats = 15), BandComposer.Reach.plain, 0,
    )
}

@Composable
private fun <T> FaceChoiceRow(label: String, value: String, options: List<Pair<T, String>>, current: T, pick: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(5.dp)).background(AppColors.Panel)
                .border(1.dp, AppColors.PanelLine, RoundedCornerShape(5.dp))
                .clickable { open = true }.padding(horizontal = 8.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("$label: ", style = techLabel(), color = AppColors.TextDim)
            Text(value.uppercase(), style = techLabel(), color = AppColors.TextPrimary)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, modifier = Modifier.background(AppColors.Panel)) {
            options.forEach { (v, l) ->
                DropdownMenuItem(
                    text = { Text(l.uppercase() + (if (v == current) " ✓" else ""), style = techLabel(),
                        color = if (v == current) AppColors.Cyan else AppColors.TextPrimary) },
                    onClick = { open = false; pick(v) },
                )
            }
        }
    }
}

@Composable
private fun FaceSlider(label: String, value: Double, text: String, onSet: (Double) -> Unit) {
    SettingSlider(
        committedValue = value.toFloat(),
        label = { shown ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Text(label, style = techLabel())
                // While the thumb moves the label follows it; at rest it is the stored value's text.
                val live = (shown * 100).roundToInt()
                Text(if (live == (value * 100).roundToInt()) text else "$live %", style = techLabel(), color = AppColors.Cyan)
            }
        },
        onCommit = { v -> onSet(v.toDouble().coerceIn(0.0, 1.0)) },
        valueRange = 0f..1f,
        step = 0.05f,
    )
}

/**
 * BAND PREVIEW: how the band's face is drawn - the style, its amounts, the silhouette on the face
 * and how see-through it is - with the rainbow wheel playing on a loop.
 */
@Composable
fun BandPreviewSettingsSection() {
    val ctx = LocalContext.current
    val style = rememberBandFaceStyle()
    fun change(edit: (BandFaceStyle) -> BandFaceStyle) = BandFaceUi.set(ctx, edit(BandFaceUi.style))
    fun pct(v: Double): String = "${(v * 100).roundToInt()} %"
    val hasMine = style.customMask.size == BandFaceRender.size * BandFaceRender.size

    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("BAND PREVIEW", style = techHeader())
        // The live face, centred, on a loop.
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            Box(Modifier.border(1.dp, AppColors.PanelLine).background(Color.Black).padding(4.dp)) {
                LabBandTile(facePreviewHex, Modifier.size(150.dp))
            }
        }
        FaceChoiceRow("STYLE", style.kind.label, BandFaceStyle.Kind.values().map { it to it.label }, style.kind) { k ->
            change { it.copy(kind = k) }
        }
        if (style.kind == BandFaceStyle.Kind.dots) {
            Text("FIVE DOTS: EACH LED AS A DISC. PICK ANOTHER STYLE TO SEE THE LIGHT SPREAD THROUGH THE PUCK.",
                style = techLabel(), color = AppColors.TextDim)
        } else {
            FaceSlider("SPREAD", style.spread, pct(style.spread)) { v -> change { it.copy(spread = v) } }
            FaceSlider("BRIGHTNESS", style.gain, pct(style.gain)) { v -> change { it.copy(gain = v) } }
            if (style.kind == BandFaceStyle.Kind.ring) {
                FaceSlider("RING WIDTH", style.ring, pct(style.ring)) { v -> change { it.copy(ring = v) } }
            }
            // "My image" is only offered once there is one (this build has no image picker).
            val silhouettes = BandFaceStyle.Silhouette.values()
                .filter { it != BandFaceStyle.Silhouette.custom || hasMine }.map { it to it.label }
            FaceChoiceRow("SILHOUETTE", style.silhouette.label, silhouettes, style.silhouette) { k ->
                change { it.copy(silhouette = k) }
            }
            if (style.silhouette != BandFaceStyle.Silhouette.none) {
                FaceSlider("SILHOUETTE STRENGTH", style.silhouetteOpacity, pct(style.silhouetteOpacity)) { v ->
                    change { it.copy(silhouetteOpacity = v) }
                }
                FaceSlider("SILHOUETTE SIZE", style.silhouetteSize, pct(style.silhouetteSize)) { v ->
                    change { it.copy(silhouetteSize = v) }
                }
                // STENCIL: like a carved pumpkin - the light only comes through the cut.
                SwitchRow("STENCIL (CARVING)", style.stencil) { on -> change { it.copy(stencil = on) } }
                SwitchRow("INVERT (SWAP CUT AND SOLID)", style.invert) { on -> change { it.copy(invert = on) } }
                FaceSlider("STENCIL EDGE", style.hardness, if (style.hardness <= 0) "SOFT" else pct(style.hardness)) { v ->
                    change { it.copy(hardness = v) }
                }
                if (style.hardness > 0) {
                    FaceSlider("STENCIL CUT", style.cut, pct(style.cut)) { v -> change { it.copy(cut = v) } }
                }
            }
            Text(
                "STRENGTH: 0 % SEE-THROUGH, 100 % SOLID. STENCIL OFF: THE SHAPE IS LIT BY THE CENTRE LED. STENCIL ON: LIGHT ONLY COMES THROUGH THE CUT, LIKE A CARVED PUMPKIN; INVERT SWAPS WHICH PART IS CUT. STENCIL EDGE TURNS A SOFT PICTURE INTO A HARD TWO-TONE STENCIL AND CUT MOVES WHERE THE LINE FALLS.",
                style = techLabel(), color = AppColors.TextDim,
            )
        }
    }
}
