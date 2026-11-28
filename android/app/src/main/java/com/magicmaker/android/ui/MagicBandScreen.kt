package com.magicmaker.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.magicmaker.android.core.AnimagictotlFrame
import com.magicmaker.android.core.MagicBandSample
import com.magicmaker.android.core.MagicBandSamples
import com.magicmaker.android.core.RGB8
import kotlinx.coroutines.delay

// MAGICBAND+ EMULATOR (docs/RENDER_SPEC): a self-contained, offline emulator of a MagicBand+ face.
// It plays the band's real `animagictotl` MAP light sequences on the five RGB LEDs (four corners +
// centre) at full brightness, stepping frame to frame on each frame's own duration. A tap picks a
// slot. The sequences are bundled (MagicBandSamples) and decoded on the phone (Animagictotl), so no
// band and no network are needed. Port of ios/MagicMakerWatch/MagicBandPage.swift (the watch
// emulator). This is the emulator only — it is not tied to the Lab or any receive-path model.

/** RENDER_SPEC §3: the band emulates its global brightness scalar at full. */
private const val BRIGHTNESS_PCT = 100

/** 5 LEDs off — shown before anything is loaded or when a sequence fails to decode. */
private val DARK_FRAME = AnimagictotlFrame(100, List(5) { RGB8(0, 0, 0) })

/**
 * LED index -> position on the square face as a fraction (RENDER_SPEC §4 working layout, matching
 * the broadcast-side zones Z1..Z5): 0 bottom-left, 1 top-left, 2 centre, 3 top-right, 4 bottom-right.
 */
private val LED_FRAC = listOf(
    Offset(0.19f, 0.81f),
    Offset(0.19f, 0.19f),
    Offset(0.50f, 0.50f),
    Offset(0.81f, 0.19f),
    Offset(0.81f, 0.81f),
)

private fun RGB8.compose(): Color = Color(red = r / 255f, green = g / 255f, blue = b / 255f, alpha = 1f)

/**
 * The MAGICBAND+ emulator tab: the five-LED face animating a decoded MAP sequence at full
 * brightness with step playback, and a row of the slots to switch between.
 */
@Composable
fun MagicBandTab(modifier: Modifier = Modifier) {
    val samples = MagicBandSamples.slots
    // Default to the first animated slot (slot 0 is a single all-off frame).
    val defaultIndex = remember {
        samples.indexOfFirst { (com.magicmaker.android.core.Animagictotl.decodeOrNull(it.base64)?.size ?: 0) > 1 }
            .coerceAtLeast(0)
    }
    var slotIndex by remember { mutableIntStateOf(defaultIndex) }
    val sample = samples.getOrElse(slotIndex) { samples.first() }
    val frames = remember(sample.slot) {
        com.magicmaker.android.core.Animagictotl.decodeOrNull(sample.base64) ?: listOf(DARK_FRAME)
    }

    // Step player: hold each frame for its own ms, wrap to 0 at the end. Static when one frame.
    var frameIndex by remember(sample.slot) { mutableIntStateOf(0) }
    LaunchedEffect(sample.slot, frames.size) {
        if (frames.size <= 1) {
            frameIndex = 0
            return@LaunchedEffect
        }
        var cursor = 0
        while (true) {
            frameIndex = cursor
            delay(maxOf(1, frames[cursor].durationMs).toLong())
            cursor = (cursor + 1) % frames.size
        }
    }
    val leds = frames.getOrElse(frameIndex) { DARK_FRAME }.leds

    Column(
        modifier
            .fillMaxSize()
            .background(AppColors.Navy)
            .padding(horizontal = AppDimens.pad),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text("MAGICBAND+ EMULATOR", style = techHeader(), color = AppColors.Cyan)
        Text(
            "REAL ${MagicBandSamples.MAP_IN_USE} LIGHT SEQUENCES · FULL BRIGHTNESS · STEP PLAYBACK",
            style = techLabel(), color = AppColors.TextDim, maxLines = 2, overflow = TextOverflow.Ellipsis,
        )
        Spacer(Modifier.height(8.dp))
        BandFace(leds, Modifier.weight(1f).fillMaxWidth().aspectRatio(1f, matchHeightConstraintsFirst = false))
        Spacer(Modifier.height(6.dp))
        Text(sample.name, style = techHeader(), color = AppColors.Cyan, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(
            "SLOT ${sample.slot} · ${slotIndex + 1}/${samples.size} · ${frames.size} FRAMES · TAP A SLOT",
            style = techLabel(), color = AppColors.TextDim, maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        Spacer(Modifier.height(8.dp))
        LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            items(samples, key = { it.slot }) { s ->
                val selected = s.slot == sample.slot
                Text(
                    s.name,
                    style = techLabel(),
                    color = if (selected) AppColors.Navy else AppColors.Cyan,
                    maxLines = 1,
                    modifier = Modifier
                        .clip(RoundedCornerShape(2.dp))
                        .background(if (selected) AppColors.Cyan else AppColors.Cyan.copy(alpha = 0.10f))
                        .clickable { slotIndex = samples.indexOfFirst { it.slot == s.slot }.coerceAtLeast(0) }
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                )
            }
        }
        Spacer(Modifier.height(10.dp))
        Text(
            "These are the band's own stored MAP light sequences, decoded and played exactly as the " +
                "hardware would at full brightness.",
            style = techLabel(), color = AppColors.TextDim,
        )
        Spacer(Modifier.height(8.dp))
    }
}

/** The square band face with its five lit LEDs in their true colour; an off LED is a dim disc. */
@Composable
fun BandFace(leds: List<RGB8>, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val w = size.minDimension
        val face = Rect(w * 0.08f, w * 0.08f, w * 0.92f, w * 0.92f)
        val ledR = w * 0.085f
        drawRoundRect(Color(0xFF0B1424), topLeft = face.topLeft, size = face.size, cornerRadius = CornerRadius(w * 0.07f))
        drawRoundRect(
            Color(0xFF1E3A5F), topLeft = face.topLeft, size = face.size,
            cornerRadius = CornerRadius(w * 0.07f), style = Stroke(width = w * 0.012f),
        )
        val dim = Color(0xFF14233A)
        for (i in 0 until 5) {
            val frac = LED_FRAC[i]
            val p = Offset(face.left + frac.x * face.width, face.top + frac.y * face.height)
            val raw = leds.getOrElse(i) { RGB8(0, 0, 0) }.scaled(BRIGHTNESS_PCT)
            if (raw.lit) {
                val c = raw.compose()
                drawCircle(c.copy(alpha = 0.30f), radius = ledR * 2.2f, center = p) // halo
                drawCircle(c, radius = ledR, center = p)
            } else {
                drawCircle(dim, radius = ledR, center = p)
            }
        }
    }
}
