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

private const val SHELL_R = 0.08f
private const val SHELL_G = 0.09f
private const val SHELL_B = 0.11f
private val SHELL = Color(red = SHELL_R, green = SHELL_G, blue = SHELL_B)      // dark unlit diffuser
private val FACE_TOP = Color(red = 0.10f, green = 0.11f, blue = 0.14f)
private val FACE_BOTTOM = Color(red = 0.05f, green = 0.06f, blue = 0.08f)
private val STENCIL_FILL = Color(red = 0.03f, green = 0.035f, blue = 0.045f)
private val ENGRAVE = Color(red = 0.01f, green = 0.01f, blue = 0.02f)

/** A lit LED's colour on the diffuser; an unlit one (null) stays dark charcoal, and a dim one is
 *  mixed toward the dark shell as its level drops (iOS BandFaceView.ringColor). */
private fun ringColor(c: Color?): Color {
    if (c == null) return SHELL
    val m: Float = maxOf(c.red, maxOf(c.green, c.blue))
    if (m <= 0f) return SHELL
    val k: Float = minOf(1f, m * 1.15f)
    return Color(
        red = c.red / m * k + SHELL_R * (1 - k),
        green = c.green / m * k + SHELL_G * (1 - k),
        blue = c.blue / m * k + SHELL_B * (1 - k),
    )
}

private fun ringHotColor(c: Color?): Color {
    if (c == null) return Color.Transparent
    val m: Float = maxOf(c.red, maxOf(c.green, c.blue))
    if (m <= 0f) return Color.Transparent
    return Color(
        red = minOf(1f, c.red / m * 0.65f + 0.35f),
        green = minOf(1f, c.green / m * 0.65f + 0.35f),
        blue = minOf(1f, c.blue / m * 0.65f + 0.35f),
        alpha = minOf(0.55f, m * 0.65f),
    )
}

private fun mix(a: Color, b: Color): Color = Color(
    red = (a.red + b.red) / 2f,
    green = (a.green + b.green) / 2f,
    blue = (a.blue + b.blue) / 2f,
    alpha = (a.alpha + b.alpha) / 2f,
)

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

    // Light spilling onto whatever the band rests on (only where LEDs are actually lit).
    if (spill && anyLit) {
        val sTR = tr ?: Color.Transparent
        val sBR = br ?: Color.Transparent
        val sBL = bl ?: Color.Transparent
        val sTL = tl ?: Color.Transparent
        val sMid = mix(sTR, sBR)
        val spillSweep = Brush.sweepGradient(
            0.0f to sMid, 0.125f to sBR, 0.375f to sBL, 0.625f to sTL, 0.875f to sTR, 1.0f to sMid,
            center = center,
        )
        for (i in 0 until 3) {
            val grow = s * (0.015f + 0.018f * i)
            val r = Rect(outer.left - grow, outer.top - grow, outer.right + grow, outer.bottom + grow)
            drawPath(roundRectPath(r, w * 0.30f + grow), spillSweep, alpha = 0.16f)
        }
    }

    // The dark smoked diffuser ring.
    drawPath(outerPath, sweep)
    // Brighter core line ONLY where LEDs are lit (dark when off).
    if (anyLit) {
        val hTR = ringHotColor(tr); val hBR = ringHotColor(br); val hBL = ringHotColor(bl); val hTL = ringHotColor(tl)
        val hMid = mix(hTR, hBR)
        val hotSweep = Brush.sweepGradient(
            0.0f to hMid, 0.125f to hBR, 0.375f to hBL, 0.625f to hTL, 0.875f to hTR, 1.0f to hMid,
            center = center,
        )
        val midRect = Rect(outer.left + ringW * 0.5f, outer.top + ringW * 0.5f,
                           outer.right - ringW * 0.5f, outer.bottom - ringW * 0.5f)
        drawPath(roundRectPath(midRect, w * 0.25f), brush = hotSweep,
                 style = Stroke(width = ringW * 0.42f))
    }
    drawPath(outerPath, color = Color.White.copy(alpha = 0.08f), style = Stroke(width = maxOf(0.75f, w * 0.006f)))

    // The dark raised centre face.
    val innerPath = roundRectPath(inner, w * 0.21f)
    drawPath(innerPath, Brush.verticalGradient(listOf(FACE_TOP, FACE_BOTTOM), startY = inner.top, endY = inner.bottom))
    drawPath(innerPath, color = Color.Black.copy(alpha = 0.55f), style = Stroke(width = maxOf(1f, w * 0.008f)))

    // Mickey-head silhouette: dark recessed stencil until the centre core LED illuminates it.
    val iw: Float = inner.width
    val cx: Float = inner.center.x
    val head = Rect(cx - iw * 0.22f, inner.top + iw * 0.36f, cx + iw * 0.22f, inner.top + iw * 0.36f + iw * 0.44f)
    val earR: Float = iw * 0.13f
    val earL = Rect(cx - iw * 0.30f - earR, inner.top + iw * 0.24f - earR, cx - iw * 0.30f + earR, inner.top + iw * 0.24f + earR)
    val earRt = Rect(cx + iw * 0.30f - earR, inner.top + iw * 0.24f - earR, cx + iw * 0.30f + earR, inner.top + iw * 0.24f + earR)
    val mickey = Path().apply { addOval(head); addOval(earL); addOval(earRt) }
    drawPath(mickey, color = STENCIL_FILL)

    // The core LED glowing up through the dark stencil.
    if (core != null) {
        val glow = Brush.radialGradient(
            0.0f to core, 0.55f to core.copy(alpha = 0.75f), 1.0f to core.copy(alpha = 0.25f),
            center = Offset(head.center.x, head.center.y - iw * 0.05f),
            radius = iw * 0.38f,
        )
        clipPath(mickey) {
            drawRect(glow, topLeft = Offset(inner.left, inner.top), size = Size(inner.width, inner.height))
        }
    }
    // Dark recessed stencil outline (stays dark when unlit).
    drawPath(mickey, color = ENGRAVE.copy(alpha = 0.95f), style = Stroke(width = maxOf(1f, iw * 0.022f)))
}
