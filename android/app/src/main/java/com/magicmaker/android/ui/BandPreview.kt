package com.magicmaker.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.magicmaker.android.core.BandBlocks
import com.magicmaker.android.core.BandCheck
import com.magicmaker.android.core.BandComposer
import com.magicmaker.android.core.BandEffectModel
import com.magicmaker.android.core.BandTimeline
import com.magicmaker.android.core.BandTimelineCache
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.MagicClassifier
import java.util.Locale

/**
 * What the band shows for the packet: the square face with its five LEDs (four corners and the
 * centre) playing the EXACT frames a MagicBand+ generates for this effect (BandFrameGenerator):
 * its 30-frame main loop step by step, repeated as many times as the packet says, then its fade
 * to black, looping after a short dark gap. Pinned above the Lab so it always follows the packet
 * being built. The face is drawn as SETTINGS → BAND DISPLAY says (BandLoopFace): the VFD
 * dot-matrix face (the Lab's 55 cells with its outline; a list row's 19 cells on the compact
 * strip) or the smooth puck. Mirror of iOS BandPreviewView.
 */
@Composable
fun BandPreview(hex: String, modifier: Modifier = Modifier, compact: Boolean = false, title: String = "BAND PREVIEW") {
    val model = remember(hex) { runCatching { BandEffectModel.from(hex) }.getOrDefault(BandEffectModel.EMPTY) }
    val canonical = remember(hex) { runCatching { HexUtils.canonicalHex(hex).uppercase() }.getOrDefault("") }

    Row(
        modifier
            .fillMaxWidth()
            .background(AppColors.Navy)
            .padding(horizontal = 12.dp, vertical = if (compact) 2.dp else 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BandLoopFace(
            canonical, Modifier.fillMaxHeight(), cells = if (compact) 19 else 55, spill = !compact, outline = !compact,
            gapMs = BandPreviewText.gapMs, fromStart = true,
        )
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            // No early returns inside composable lambdas: the Compose compiler can emit
            // unbalanced composition groups for them and crash at runtime, not compile time.
            if (compact) {
                // Scan-page strip: exactly two text rows. Title and classification share the first.
                val label = remember(hex) {
                    runCatching { MagicClassifier.classify(hex)?.label }.getOrNull() ?: model.note
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(title, style = techLabel(), color = AppColors.TextDim)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        label.uppercase(),
                        style = techLabel(), color = if (model.kind == BandEffectModel.Kind.NONE) AppColors.TextDim else AppColors.Cyan,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                Text(HexUtils.canonicalHex(hex), style = techLabel(), color = AppColors.CyanDim, maxLines = 1, overflow = TextOverflow.Ellipsis)
            } else {
                // A packet with a light effect is described by the band's own verdict and what it
                // is made of, not by a guess from its shape.
                val hasEffect = remember(canonical) { runCatching { BandComposer.locate(canonical) != null }.getOrDefault(false) }
                val verdict = remember(canonical, hasEffect) {
                    if (hasEffect) runCatching { BandCheck.check(canonical, true) }.getOrNull() else null
                }
                val timeline = remember(canonical) { runCatching { BandTimelineCache.timeline(canonical) }.getOrNull() }
                Text(title, style = techLabel(), color = AppColors.TextDim)
                if (verdict != null) {
                    Text(
                        verdict.headline.uppercase(), style = techHeader(),
                        color = if (verdict.level == BandCheck.Level.bad) MaterialTheme.colorScheme.error else AppColors.Cyan,
                        maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                    Text(BandPreviewText.madeOf(canonical).uppercase(), style = techLabel(), color = AppColors.TextDim,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                } else {
                    Text(
                        model.kind.name.replace('_', ' ').let { if (it == "NONE") "NO EFFECT" else it },
                        style = techHeader(), color = if (model.kind == BandEffectModel.Kind.NONE) AppColors.TextDim else AppColors.Cyan,
                    )
                    val approx = timeline?.exact == false
                    Text(
                        model.note.uppercase() + if (approx) " · APPROX." else "",
                        style = techLabel(), color = if (approx) AppColors.Amber else AppColors.TextDim,
                        maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                }
                if (timeline != null) {
                    Text(BandPreviewText.timingText(timeline), style = techLabel(), color = AppColors.TextDim,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (model.buzz > 0) {
                    // Blinks with the shared face clock (it runs while the face plays).
                    val on by remember { derivedStateOf { BandLedAnimation.buzzOn(BandLedAnimation.phase(BandFaceClock.time)) } }
                    Text("BUZZ · ${BandBlocks.buzzLabel(model.buzz).uppercase()}", style = techLabel(),
                        color = if (on) AppColors.Cyan else AppColors.CyanDim)
                }
            }
        }
    }
}

/** The words of the band preview (iOS BandPreviewView.timingText / madeOf). */
object BandPreviewText {
    /** Dark pause between loops of the preview (the band itself plays once and goes dark). */
    const val gapMs: Int = 800

    private fun s(ms: Int): String = String.format(Locale.US, "%.1fS", ms / 1000.0)

    /** "21.0S · STEP 50MS ×14 · FADE 1.0S": the band's real timing for this packet. */
    fun timingText(tl: BandTimeline): String {
        val step: Int = tl.main.firstOrNull()?.durationMs ?: 0
        var out: String = s(tl.mainMs * tl.repeats) + " · STEP ${step}MS ×${tl.repeats}"
        if (tl.fadeMs > 220) out += " · FADE " + s(tl.fadeMs)
        if (tl.preDelayMs > 0) out += " · +${tl.preDelayMs}MS DELAY"
        return out
    }

    /** "Five LEDs · Rotate": the colour layout and the motion of an effect packet. */
    fun madeOf(canonical: String): String {
        val cur = BandComposer.colours(canonical)
        val layout: String = cur?.layout?.label ?: if (cur == null) "Own colours" else "Custom colours"
        return layout + " · " + BandBlocks.motionName(BandComposer.motion(canonical))
    }
}

/**
 * Scan page: the last heard packet that lights the band, as the band would show it. Small — one
 * row — and always at the top. Pings, beacons and wand colours never appear here; [hex] is
 * `UiState.lastLightHex`, which only light effects update, so the strip holds the last real
 * effect while keep-alive traffic keeps arriving.
 */
@Composable
fun LastHeardStrip(hex: String, lights: Int, modifier: Modifier = Modifier) {
    if (hex.isBlank()) {
        Row(
            modifier.fillMaxWidth().height(40.dp).background(AppColors.Navy).padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) { Text("LAST LIGHTS · NONE HEARD YET", style = techLabel(), color = AppColors.TextDim) }
    } else {
        BandPreview(hex, modifier.height(40.dp), compact = true, title = "LAST LIGHTS · #$lights")
    }
}
