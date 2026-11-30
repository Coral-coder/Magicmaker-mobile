package com.magicmaker.android.ui

import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath

// The MagicBand+ face as it looks lit, a Compose port of ios/MagicMaker/Views/BandFaceView.swift:
// a pale rounded-square puck whose OUTER RING is a diffuser that the four corner LEDs glow through
// and blend into one another around (a sweep gradient), with a soft spill of light outside; and a
// recessed MICKEY-HEAD silhouette (a head circle + two ear circles) in the middle that the centre
// core LED glows through (a radial gradient clipped to the silhouette), with an engraved outline.
// Shared by the MAGICBAND+ emulator (MagicBandScreen) and the Lab/scan preview (BandPreview).
//
// Compose Canvas has no per-draw blur filter, so the soft glows the iOS Canvas gets from
// GraphicsContext blur are approximated with layered translucent fills / strokes. The corner and
// core colours passed in are already display-mapped (SharedColors.display); null means that LED is
// off (the diffuser shows the pale shell there, the core silhouette stays dark).

private val SHELL = Color(red = 0.86f, green = 0.84f, blue = 0.82f)      // unlit diffuser
private val FACE_TOP = Color(red = 0.84f, green = 0.82f, blue = 0.80f)
private val FACE_BOTTOM = Color(red = 0.74f, green = 0.72f, blue = 0.70f)
private val ENGRAVE = Color(red = 0.55f, green = 0.53f, blue = 0.52f)

/** A lit LED's colour on the diffuser; an unlit one (null) shows the pale shell, and a dim one is
 *  mixed toward the shell as its level drops (iOS BandFaceView.ringColor). */
private fun ringColor(c: Color?): Color {
    if (c == null) return SHELL
    val m: Float = maxOf(c.red, maxOf(c.green, c.blue))
    if (m <= 0f) return SHELL
    val k: Float = minOf(1f, m * 1.15f)
    return Color(
        red = c.red / m * k + 0.86f * (1 - k),
        green = c.green / m * k + 0.84f * (1 - k),
        blue = c.blue / m * k + 0.82f * (1 - k),
    )
}

private fun mix(a: Color, b: Color): Color =
    Color(red = (a.red + b.red) / 2f, green = (a.green + b.green) / 2f, blue = (a.blue + b.blue) / 2f)

private fun roundRectPath(r: Rect, corner: Float): Path =
    Path().apply { addRoundRect(RoundRect(rect = r, cornerRadius = CornerRadius(corner, corner))) }

/**
 * Draw the band face into the whole DrawScope, square and centred. [tr], [br], [bl], [tl] are the
 * four corner LEDs (clockwise from top-right) and [core] the centre LED, each a display-mapped
 * colour or null when off. [spill] draws the soft light bleed outside the puck (off for tiny faces).
 */
fun DrawScope.drawBandFace(
    tr: Color?, br: Color?, bl: Color?, tl: Color?, core: Color?, spill: Boolean = true,
) {
    val s: Float = size.minDimension
    val ox: Float = (size.width - s) / 2f
    val oy: Float = (size.height - s) / 2f
    val pad: Float = if (spill) s * 0.07f else 0f
    val outer = Rect(ox + pad, oy + pad, ox + s - pad, oy + s - pad)
    val w: Float = outer.width
    val ringW: Float = w * 0.13f
    val inner = Rect(outer.left + ringW, outer.top + ringW, outer.right - ringW, outer.bottom - ringW)
    val center: Offset = outer.center

    // Corner colours blended round the ring by a sweep gradient. Compose's sweep starts at 3 o'clock
    // and runs clockwise, so each corner sits at its diagonal fraction (BR 45°, BL 135°, TL 225°,
    // TR 315°) and the right edge (fraction 0 / 1) holds the TR↔BR blend so the ring wraps smoothly.
    val rTR = ringColor(tr); val rBR = ringColor(br); val rBL = ringColor(bl); val rTL = ringColor(tl)
    val rightMid = mix(rTR, rBR)
    val sweep = Brush.sweepGradient(
        0.0f to rightMid, 0.125f to rBR, 0.375f to rBL, 0.625f to rTL, 0.875f to rTR, 1.0f to rightMid,
        center = center,
    )
    val anyLit = tr != null || br != null || bl != null || tl != null

    val outerPath = roundRectPath(outer, w * 0.30f)

    // Light spilling onto whatever the band rests on (a few expanding translucent fills ≈ blur).
    if (spill && anyLit) {
        for (i in 0 until 3) {
            val grow = s * (0.015f + 0.018f * i)
            val r = Rect(outer.left - grow, outer.top - grow, outer.right + grow, outer.bottom + grow)
            drawPath(roundRectPath(r, w * 0.30f + grow), sweep, alpha = 0.16f)
        }
    }

    // The diffuser ring.
    drawPath(outerPath, sweep)
    // A brighter line along its middle (iOS blurs a white stroke here).
    val midRect = Rect(outer.left + ringW * 0.5f, outer.top + ringW * 0.5f,
                       outer.right - ringW * 0.5f, outer.bottom - ringW * 0.5f)
    drawPath(roundRectPath(midRect, w * 0.25f), color = Color.White.copy(alpha = 0.20f),
             style = Stroke(width = ringW * 0.45f))

    // The raised face.
    val innerPath = roundRectPath(inner, w * 0.21f)
    drawPath(innerPath, Brush.verticalGradient(listOf(FACE_TOP, FACE_BOTTOM), startY = inner.top, endY = inner.bottom))
    drawPath(innerPath, color = Color.Black.copy(alpha = 0.18f), style = Stroke(width = maxOf(1f, w * 0.008f)))

    // Mickey-head silhouette: head and two ears, recessed into the face.
    val iw: Float = inner.width
    val cx: Float = inner.center.x
    val head = Rect(cx - iw * 0.22f, inner.top + iw * 0.36f, cx + iw * 0.22f, inner.top + iw * 0.36f + iw * 0.44f)
    val earR: Float = iw * 0.13f
    val earL = Rect(cx - iw * 0.30f - earR, inner.top + iw * 0.24f - earR, cx - iw * 0.30f + earR, inner.top + iw * 0.24f + earR)
    val earRt = Rect(cx + iw * 0.30f - earR, inner.top + iw * 0.24f - earR, cx + iw * 0.30f + earR, inner.top + iw * 0.24f + earR)
    val mickey = Path().apply { addOval(head); addOval(earL); addOval(earRt) }

    // The core LED glowing up through the silhouette.
    if (core != null) {
        val glow = Brush.radialGradient(
            0.0f to core, 0.5f to core.copy(alpha = 0.55f), 1.0f to core.copy(alpha = 0f),
            center = Offset(head.center.x, head.center.y - iw * 0.04f),
            radius = iw * 0.30f,
        )
        clipPath(mickey) {
            drawRect(glow, topLeft = Offset(inner.left, inner.top), size = Size(inner.width, inner.height))
        }
    }
    // Engraved outline (a dark stroke with a thin light offset below it).
    drawPath(mickey, color = ENGRAVE.copy(alpha = 0.85f), style = Stroke(width = maxOf(1f, iw * 0.022f)))
    val shadow = Path().apply { addPath(mickey, Offset(0f, maxOf(0.5f, iw * 0.006f))) }
    drawPath(shadow, color = Color.White.copy(alpha = 0.35f), style = Stroke(width = maxOf(0.5f, iw * 0.008f)))
}
