package com.magicmaker.android.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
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
import com.magicmaker.android.core.BandComposer
import androidx.compose.foundation.Canvas
import com.magicmaker.android.core.BandDisplayMode
import com.magicmaker.android.core.BandDotFace
import com.magicmaker.android.core.BandRGB
import com.magicmaker.android.core.BandFaceRender
import com.magicmaker.android.core.BandFaceStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

// SETTINGS → BAND DISPLAY and BAND PREVIEW: how every band face is drawn (dot matrix or smooth)
// and the dot-matrix band's style - the kind of face, its amounts, the silhouette on it and the
// user's own picture - with the rainbow wheel playing on a loop while it is adjusted. The Compose
// side of iOS SettingsScreen's BAND DISPLAY picker and VFDSettingsScreen's BAND PREVIEW section.

/** The rainbow wheel on five LEDs: what the BAND PREVIEW section plays while it is adjusted. */
private val facePreviewHex: String by lazy {
    BandComposer.compose(
        BandComposer.Layout.five, listOf(0x15, 0x12, 0x19, 0x16, 0x04), BandComposer.Motion.builtIn(0xB0), 0,
        BandComposer.Timing(startDelay = 0, hold = 0, speed = 1, fade = 0, repeats = 15), BandComposer.Reach.plain, 0,
    )
}

// MARK: - A picture as a silhouette

/** A picked picture turned into the band preview's silhouette mask and colours. */
object BandFaceImage {
    /** The side the picture is drawn at before it is read (iOS VFDSilhouettePicker: 110). */
    const val side: Int = 110

    class Made(val mask: List<Int>, val rgb: List<Int>)

    /**
     * The mask and colours of a picture drawn centred on a clear [side] x [side] square.
     * [argb] are its pixels (not premultiplied, row by row); [drawnW] x [drawnH] is the part of
     * the square the picture covers. Clear areas (and the bars beside a picture that is not
     * square) stay dark: no light there. A picture that fills its frame and is solid everywhere
     * has no shape of its own, so its brightness is the mask. Null when nothing could be read.
     */
    fun make(argb: IntArray, drawnW: Int, drawnH: Int, side: Int = BandFaceImage.side): Made? {
        val count = side * side
        if (side <= 0 || argb.size < count) return null
        val gray = IntArray(count)
        val alpha = IntArray(count)
        val colour = IntArray(count * 3)
        var clear = 0
        for (i in 0 until count) {
            val p = argb[i]
            val a = (p ushr 24) and 0xFF
            if (a < 128) clear += 1
            // As drawn on black: a see-through pixel is as dark as it is clear.
            val r = ((p ushr 16) and 0xFF) * a / 255
            val g = ((p ushr 8) and 0xFF) * a / 255
            val b = (p and 0xFF) * a / 255
            gray[i] = minOf(255, (r * 30 + g * 59 + b * 11) / 100)
            alpha[i] = a
            colour[i * 3] = r
            colour[i * 3 + 1] = g
            colour[i * 3 + 2] = b
        }
        val letterbox = count - drawnW.coerceIn(0, side) * drawnH.coerceIn(0, side)
        val hasAlpha = clear > letterbox + side
        val mask = BandFaceRender.mask(gray, if (hasAlpha) alpha else IntArray(0), side, side)
        val tints = BandFaceRender.colours(colour, side, side)
        if (mask.isEmpty() || tints.isEmpty()) return null
        return Made(mask, tints)
    }

    /** Read the picture at [uri], upright, and make its mask and colours. Call off the main thread. */
    fun load(context: Context, uri: Uri): Made? = runCatching {
        val source: Bitmap = decode(context, uri) ?: return@runCatching null
        if (source.width <= 0 || source.height <= 0) return@runCatching null
        val fit = side.toFloat() / maxOf(source.width, source.height)
        val w = (source.width * fit).roundToInt().coerceIn(1, side)
        val h = (source.height * fit).roundToInt().coerceIn(1, side)
        val small = Bitmap.createScaledBitmap(source, w, h, true)
        val part = IntArray(w * h)
        small.getPixels(part, 0, w, 0, 0, w, h)
        val all = IntArray(side * side)
        val ox = (side - w) / 2
        val oy = (side - h) / 2
        for (y in 0 until h) {
            System.arraycopy(part, y * w, all, (oy + y) * side + ox, w)
        }
        make(all, w, h)
    }.getOrNull()

    private fun decode(context: Context, uri: Uri): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            // ImageDecoder turns a photo upright (its pixels are often stored turned).
            val made = runCatching {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val big = maxOf(info.size.width, info.size.height)
                    if (big > 1024) decoder.setTargetSampleSize(maxOf(1, big / 512))
                }
            }.getOrNull()
            if (made != null) return made
        }
        return context.contentResolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, BitmapFactory.Options().apply { inSampleSize = 2 })
        }
    }
}

// MARK: - Rows

@Composable
private fun FaceSwitchRow(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), style = techLabel(), color = if (checked) AppColors.Cyan else AppColors.TextDim)
        Switch(checked, onChange, modifier = Modifier.height(32.dp))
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
                SliderValueBox(if (live == (value * 100).roundToInt()) text else "$live %")
            }
        },
        onCommit = { v -> onSet(v.toDouble().coerceIn(0.0, 1.0)) },
        valueRange = 0f..1f,
        step = 0.05f,
    )
}

/** Five lit LEDs (centre white, the corners red, amber, green, blue): what a style tile shows. */
private val tileLeds: List<BandFaceRender.Led?> = bandUnitLeds(listOf(
    BandRGB(255, 255, 255), BandRGB(255, 0, 0), BandRGB(255, 150, 0), BandRGB(0, 255, 0), BandRGB(0, 0, 255),
))

/** A tile's own cell count: no playing face uses it, so a tile's style never evicts their plan. */
private const val tileCells: Int = 27

/**
 * A choice as a small still band face in [style], with its name under it. Still on purpose:
 * BandFaceRender keeps one plan a size, so many styles playing at once would rebuild it each frame.
 */
@Composable
private fun FaceTile(name: String, selected: Boolean, style: BandFaceStyle, onClick: () -> Unit) {
    val dim = rememberBandDimInk()
    val bytes = remember(style, dim) { BandDotFace.cells(tileLeds, style, tileCells, dim, false) }
    Column(
        Modifier.width(76.dp).clip(RoundedCornerShape(6.dp)).background(AppColors.Panel)
            .border(if (selected) 2.dp else 1.dp, if (selected) AppColors.Cyan else AppColors.PanelLine, RoundedCornerShape(6.dp))
            .clickable(onClick = onClick).padding(5.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Canvas(Modifier.size(58.dp)) { drawDotCells(bytes, tileCells) }
        Text(name.uppercase(), style = techLabel(), color = if (selected) AppColors.Cyan else AppColors.TextPrimary,
            maxLines = 2, minLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
    }
}

// MARK: - The section

/**
 * BAND DISPLAY and BAND PREVIEW: how every band face is drawn (the VFD dot-matrix band or the
 * smooth band) and the dot-matrix band's style - the kind, its amounts, the silhouette on the
 * face (or the user's own picture) and how see-through it is - with the rainbow wheel playing on
 * a loop.
 */
@Composable
fun BandPreviewSettingsSection() {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val style = rememberBandFaceStyle()
    fun change(edit: (BandFaceStyle) -> BandFaceStyle) = BandFaceUi.set(ctx, edit(BandFaceUi.style))
    fun pct(v: Double): String = "${(v * 100).roundToInt()} %"
    val cells = BandFaceRender.size * BandFaceRender.size
    val hasMine = style.customMask.size == cells
    var imageNote by remember { mutableStateOf("") }
    LaunchedEffect(Unit) { BandDisplayUi.refresh() }
    val mode = BandDisplayUi.mode

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            imageNote = "READING THE PICTURE…"
            scope.launch {
                val made = withContext(Dispatchers.Default) { BandFaceImage.load(ctx.applicationContext, uri) }
                if (made == null || made.mask.size != cells) {
                    imageNote = "THAT PICTURE COULD NOT BE READ"
                } else {
                    imageNote = ""
                    change { it.copy(customMask = made.mask, customRGB = made.rgb, silhouette = BandFaceStyle.Silhouette.custom) }
                }
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("BAND DISPLAY", style = techHeader())
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            BandDisplayMode.values().forEach { m ->
                val on = m == mode
                Column(
                    Modifier.weight(1f).clip(RoundedCornerShape(6.dp)).background(AppColors.Panel)
                        .border(if (on) 2.dp else 1.dp, if (on) AppColors.Cyan else AppColors.PanelLine, RoundedCornerShape(6.dp))
                        .clickable { BandDisplayUi.set(m) }.padding(6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    BandLoopFace(facePreviewHex, Modifier.size(58.dp), cells = 29, mode = m)
                    Text(m.label, style = techLabel(), color = if (on) AppColors.Cyan else AppColors.TextPrimary)
                }
            }
        }
        Text(
            "HOW EVERY BAND FACE IS DRAWN, IN BOTH THEMES: THE VFD DOT-MATRIX BAND (IN THE BAND PREVIEW STYLE BELOW) OR THE SMOOTH BAND.",
            style = techLabel(), color = AppColors.TextDim,
        )

        Text("BAND PREVIEW", style = techHeader())
        if (mode == BandDisplayMode.smooth) {
            Text("THIS STYLE IS THE DOT-MATRIX BAND'S. BAND DISPLAY IS SMOOTH NOW, SO THE APP'S FACES DO NOT SHOW IT.",
                style = techLabel(), color = AppColors.Amber)
        }
        // The live face, centred, on a loop.
        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            Box(Modifier.border(1.dp, AppColors.PanelLine).background(Color.Black).padding(4.dp)) {
                BandLoopFace(facePreviewHex, Modifier.size(165.dp), cells = BandFaceRender.size, mode = BandDisplayMode.dotMatrix)
            }
        }
        Text("STYLE: " + style.kind.label.uppercase(), style = techLabel(), color = AppColors.TextDim)
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            BandFaceStyle.Kind.values().forEach { k ->
                FaceTile(k.label, k == style.kind, style.copy(kind = k)) { change { it.copy(kind = k) } }
            }
        }
        if (style.kind == BandFaceStyle.Kind.dots) {
            Text("FIVE DOTS: EACH LED AS A DISC. PICK ANOTHER STYLE TO SEE THE LIGHT SPREAD THROUGH THE PUCK.",
                style = techLabel(), color = AppColors.TextDim)
        } else {
            val puck = style.kind == BandFaceStyle.Kind.puck
            FaceSlider("SPREAD", style.spread, pct(style.spread)) { v -> change { it.copy(spread = v) } }
            FaceSlider("BRIGHTNESS", style.gain, pct(style.gain)) { v -> change { it.copy(gain = v) } }
            if (style.kind == BandFaceStyle.Kind.ring || puck) {
                FaceSlider("RING WIDTH", style.ring, pct(style.ring)) { v -> change { it.copy(ring = v) } }
            }
            if (puck) {
                FaceSlider("CENTRE BACKLIGHT", style.backlight, pct(style.backlight)) { v -> change { it.copy(backlight = v) } }
            }
            Text("SILHOUETTE: " + style.silhouette.label.uppercase(), style = techLabel(), color = AppColors.TextDim)
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                // "My image" is only offered once there is one.
                val silhouettes = listOf(
                    BandFaceStyle.Silhouette.none to "None", BandFaceStyle.Silhouette.classic to "Three circles",
                    BandFaceStyle.Silhouette.rings to "Three rings", BandFaceStyle.Silhouette.custom to "My image",
                ).filter { it.first != BandFaceStyle.Silhouette.custom || hasMine }
                silhouettes.forEach { (s, name) ->
                    FaceTile(name, s == style.silhouette, style.copy(silhouette = s)) { change { it.copy(silhouette = s) } }
                }
            }
            OutlinedButton(onClick = { runCatching { picker.launch("image/*") }.onFailure { imageNote = "NO APP TO PICK A PICTURE WITH" } },
                modifier = Modifier.fillMaxWidth().height(34.dp), contentPadding = PaddingValues(horizontal = 10.dp, vertical = 0.dp)) {
                Text(if (hasMine) "CHOOSE ANOTHER IMAGE…" else "CHOOSE MY IMAGE…", style = techLabel(), color = AppColors.Cyan)
            }
            if (imageNote.isNotEmpty()) {
                Text(imageNote, style = techLabel(), color = if (imageNote.endsWith("…")) AppColors.TextDim else MaterialTheme.colorScheme.error)
            }
            Text("ANY PICTURE WORKS: ITS BRIGHT PARTS LET THE LIGHT THROUGH AND ITS COLOURS TINT IT; A PICTURE WITH A CLEAR BACKGROUND KEEPS ITS SHAPE.",
                style = techLabel(), color = AppColors.TextDim)
            if (style.silhouette != BandFaceStyle.Silhouette.none) {
                val opacityName = if (puck) "FACE OPACITY" else if (style.stencil) "LAYER OPACITY" else "SILHOUETTE STRENGTH"
                FaceSlider(opacityName, style.silhouetteOpacity, pct(style.silhouetteOpacity)) { v ->
                    change { it.copy(silhouetteOpacity = v) }
                }
                FaceSlider("SILHOUETTE SIZE", style.silhouetteSize, pct(style.silhouetteSize)) { v ->
                    change { it.copy(silhouetteSize = v) }
                }
                if (puck) {
                    if (style.silhouette == BandFaceStyle.Silhouette.custom) {
                        FaceSlider("ARTWORK TINT", style.tint, pct(style.tint)) { v -> change { it.copy(tint = v) } }
                    }
                } else {
                    // STENCIL: a layer over the LEDs with the shape cut into it.
                    FaceSwitchRow("STENCIL (CARVING)", style.stencil) { on -> change { it.copy(stencil = on) } }
                }
                FaceSwitchRow("INVERT (SWAP CUT AND SOLID)", style.invert) { on -> change { it.copy(invert = on) } }
                FaceSlider("STENCIL EDGE", style.hardness, if (style.hardness <= 0) "SOFT" else pct(style.hardness)) { v ->
                    change { it.copy(hardness = v) }
                }
                if (style.hardness > 0) {
                    FaceSlider("STENCIL CUT", style.cut, pct(style.cut)) { v -> change { it.copy(cut = v) } }
                }
            }
            FaceSwitchRow("SHOW THE BAND'S BODY", style.showBody) { on -> change { it.copy(showBody = on) } }
            Text(
                if (puck) "PUCK: THE CORNER LEDS LIGHT THE RING; THE FACE IS BLACK EXCEPT WHERE THE ARTWORK LETS THE BACKLIGHT THROUGH. ANY PICTURE WORKS: ITS BRIGHT PARTS GLOW (INVERT SWAPS THAT), ITS COLOURS TINT THE LIGHT. FACE OPACITY 100 % = ONLY THE ARTWORK GLOWS. STENCIL EDGE AND CUT TURN A PHOTO INTO CLEAN SHAPES."
                else "STENCIL OFF: THE SHAPE IS AN EMBLEM LIT BY THE CENTRE LED. STENCIL ON: A LAYER OVER THE LEDS WITH THE SHAPE CUT INTO IT - THE LEDS SHOW THROUGH THE CUT AND LAYER OPACITY SETS HOW MUCH THE REST LETS THROUGH. INVERT SWAPS CUT AND LAYER. STENCIL EDGE MAKES A SOFT PICTURE A HARD STENCIL; CUT MOVES THE LINE.",
                style = techLabel(), color = AppColors.TextDim,
            )
        }
    }
}
