package com.magicmaker.android.ui

import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

// Story skins for the standard (Compose) screens: a colour palette, a corner style and a
// decorative header strip of plain shapes (arches, waves, domes, stars, a sun, ice, a ribbon,
// thorns). CLASSIC is the standard look unchanged. The VFD theme is separate and not affected.
// Port of ios/MagicMaker/Views/MMSkin.swift.

/** An opaque colour from 0xRRGGBB. Top level: the palettes are built while [MMSkin] itself loads. */
fun mmSkinColor(hex: Int): Color = Color(0xFF000000L or (hex.toLong() and 0xFFFFFFL))

/** The colours and shape style [AppColors] hands to the standard screens (0xRRGGBB values). */
data class MMPalette(
    val navyHex: Int,
    val panelHex: Int,
    val panelLineHex: Int,
    val cyanHex: Int,
    val cyanDimHex: Int,
    val amberHex: Int,
    val textPrimaryHex: Int,
    val textDimHex: Int,
    val errorHex: Int,
    /** Corner radius of buttons and tab cells, in dp. */
    val radius: Int,
    /** Serif titles. */
    val serif: Boolean,
    /** A light background (dark text). */
    val light: Boolean = false,
) {
    val navy: Color = mmSkinColor(navyHex)
    val panel: Color = mmSkinColor(panelHex)
    val panelLine: Color = mmSkinColor(panelLineHex)
    val cyan: Color = mmSkinColor(cyanHex)
    val cyanDim: Color = mmSkinColor(cyanDimHex)
    val amber: Color = mmSkinColor(amberHex)
    val textPrimary: Color = mmSkinColor(textPrimaryHex)
    val textDim: Color = mmSkinColor(textDimHex)
    val error: Color = mmSkinColor(errorHex)
}

enum class MMSkin(val rawValue: String, val label: String, val palette: MMPalette) {
    classic(
        "classic", "CLASSIC",
        MMPalette(0x060D18, 0x0C1E36, 0x1E3A5F, 0x5CE1E6, 0x2A8FA0, 0xFFB81C, 0xE8F4FF, 0x7FA3C4, 0xFF6B6B, radius = 4, serif = false),
    ),
    rose(
        "rose", "ENCHANTED ROSE",
        MMPalette(0x1C0810, 0x3A1220, 0x7A4A2A, 0xE9C46A, 0xB8892C, 0xFF5A78, 0xFFF3DF, 0xC9A58F, 0xFF7A6B, radius = 4, serif = true),
    ),
    lagoon(
        "lagoon", "LAGOON",
        MMPalette(0x04202B, 0x0B4756, 0x1F7F86, 0x39D0C8, 0x1F8F8C, 0xFF8F7A, 0xEAFFFB, 0x8FC9C9, 0xFF6B6B, radius = 16, serif = false),
    ),
    palace(
        "palace", "DESERT PALACE",
        MMPalette(0x150F3A, 0x27195C, 0x5A3FA8, 0xFFD166, 0xC29A3A, 0x35D0C0, 0xFFF6E0, 0xB9A8E0, 0xFF7A8A, radius = 3, serif = true),
    ),
    ball(
        "ball", "MIDNIGHT BALL",
        MMPalette(0x0B1433, 0x16224D, 0x3A5296, 0xBCDCFF, 0x7FA8E8, 0xFFE9A8, 0xF2F8FF, 0x93A8D6, 0xFF8A9A, radius = 12, serif = true),
    ),
    savanna(
        "savanna", "SAVANNA SUNRISE",
        MMPalette(0x2A0F06, 0x47200D, 0x8A4A1E, 0xFFB347, 0xC97A2A, 0xFFE08A, 0xFFF0D6, 0xD9A57A, 0xFF6B5A, radius = 6, serif = false),
    ),
    ice(
        "ice", "ICE PALACE",
        MMPalette(0x0D2A47, 0x17456F, 0x5FA8D8, 0xE8F8FF, 0x8FD3FF, 0x6FD0FF, 0xFFFFFF, 0xA9CFE8, 0xFF8A9A, radius = 2, serif = false),
    ),
    storybook(
        "storybook", "STORYBOOK",
        MMPalette(0xF4EAD2, 0xFBF4E2, 0xB8892C, 0xA32A2A, 0x7C1F1F, 0x8A5A00, 0x2B1D10, 0x7A654A, 0xB3261E, radius = 4, serif = true, light = true),
    ),
    lair(
        "lair", "VILLAIN'S LAIR",
        MMPalette(0x0A0612, 0x1A0F2C, 0x4A2A80, 0x8DFF4A, 0x5FB52E, 0x8A4DFF, 0xF0E8FF, 0x9A86C0, 0xFF5A7A, radius = 0, serif = true),
    ),
    ;

    companion object {
        /** SharedPreferences key (file "magicmaker_ui"), the same name as the iPhone's. */
        const val key: String = "MMSkin"
        const val prefsName: String = "magicmaker_ui"

        fun from(raw: String?): MMSkin = entries.firstOrNull { it.rawValue == raw } ?: classic

        fun color(hex: Int): Color = mmSkinColor(hex)
    }
}

/**
 * The skin in use, as Compose state: [AppColors] reads it on every colour lookup, so choosing
 * another skin recomposes every screen that shows a colour.
 */
object MMSkinState {
    var skin: MMSkin by mutableStateOf(MMSkin.classic)
        private set

    val palette: MMPalette get() = skin.palette

    /** Reads the saved skin (MainActivity, before the first frame). */
    fun load(context: Context) {
        val raw: String? = runCatching {
            context.applicationContext.getSharedPreferences(MMSkin.prefsName, Context.MODE_PRIVATE)
                .getString(MMSkin.key, null)
        }.getOrNull()
        skin = MMSkin.from(raw)
    }

    fun select(context: Context, next: MMSkin) {
        skin = next
        runCatching {
            context.applicationContext.getSharedPreferences(MMSkin.prefsName, Context.MODE_PRIVATE)
                .edit().putString(MMSkin.key, next.rawValue).apply()
        }
    }
}

/** A small repeatable random sequence (the same strip every time it is drawn). */
class MMSkinDice(seed: Int) {
    private var state: UInt = seed.toUInt()

    fun next(): Double {
        state = state * 1664525u + 1013904223u
        return ((state shr 8) and 0xFFFFu).toDouble() / 65535.0
    }
}

/**
 * The decorative strip under the telemetry line: the skin's shapes with the tab's name on it.
 * Nothing is shown for CLASSIC.
 */
@Composable
fun MMSkinHeader(skin: MMSkin, title: String, modifier: Modifier = Modifier) {
    if (skin == MMSkin.classic) return
    Box(modifier.fillMaxWidth().height(MMSkinArt.heightDp.dp).clipToBounds(), contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) { MMSkinArt.draw(this, skin) }
        Text(
            title.uppercase(),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            style = TextStyle(
                color = MMSkinArt.titleColor(skin),
                fontSize = 20.sp,
                fontWeight = FontWeight.Bold,
                fontFamily = if (skin.palette.serif) FontFamily.Serif else FontFamily.SansSerif,
                letterSpacing = 2.sp,
                shadow = Shadow(color = MMSkinArt.titleShadow(skin), offset = Offset(0f, 2f), blurRadius = 6f),
            ),
        )
    }
}

/** The shapes of each skin, drawn in a strip of any width. Coordinates are dp, as iOS points. */
object MMSkinArt {
    const val heightDp: Int = 58

    fun titleColor(skin: MMSkin): Color = when (skin) {
        MMSkin.savanna -> MMSkin.color(0x2A0D05)
        MMSkin.storybook -> MMSkin.color(0xFFF3DF)
        MMSkin.ice -> Color.White
        else -> skin.palette.cyan
    }

    fun titleShadow(skin: MMSkin): Color = when (skin) {
        MMSkin.savanna -> MMSkin.color(0xFFE08A).copy(alpha = 0.7f)
        else -> Color.Black.copy(alpha = 0.6f)
    }

    private fun c(hex: Int, alpha: Double = 1.0): Color = MMSkin.color(hex).copy(alpha = alpha.toFloat().coerceIn(0f, 1f))

    private fun DrawScope.fill(path: Path, hex: Int, alpha: Double = 1.0) = drawPath(path, c(hex, alpha))

    private fun DrawScope.line(path: Path, hex: Int, width: Float, alpha: Double = 1.0) =
        drawPath(path, c(hex, alpha), style = Stroke(width = width))

    private fun DrawScope.seg(x0: Float, y0: Float, x1: Float, y1: Float, hex: Int, width: Float, alpha: Double = 1.0) =
        drawLine(c(hex, alpha), Offset(x0, y0), Offset(x1, y1), strokeWidth = width)

    private fun DrawScope.disc(cx: Float, cy: Float, r: Float, hex: Int, alpha: Double = 1.0) =
        drawCircle(c(hex, alpha), radius = r, center = Offset(cx, cy))

    private fun DrawScope.ring(cx: Float, cy: Float, r: Float, hex: Int, width: Float, alpha: Double = 1.0) =
        drawCircle(c(hex, alpha), radius = r, center = Offset(cx, cy), style = Stroke(width = width))

    /** A star with [points] tips. */
    private fun star(cx: Float, cy: Float, r: Float, points: Int, inner: Float): Path {
        val path = Path()
        val count = points * 2
        for (i in 0 until count) {
            val angle = PI.toFloat() * i / points
            val radius = if (i % 2 == 0) r else r * inner
            val x = cx + radius * sin(angle)
            val y = cy - radius * cos(angle)
            if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
        }
        path.close()
        return path
    }

    private fun polygon(vararg points: Pair<Float, Float>): Path {
        val path = Path()
        points.forEachIndexed { i, p -> if (i == 0) path.moveTo(p.first, p.second) else path.lineTo(p.first, p.second) }
        path.close()
        return path
    }

    fun draw(scope: DrawScope, skin: MMSkin) {
        if (skin == MMSkin.classic) return
        val d: Float = scope.density
        if (d <= 0f) return
        val w: Float = scope.size.width / d
        val h: Float = scope.size.height / d
        if (w <= 0f || h <= 0f) return
        // Drawn in dp, then scaled to pixels from the top-left corner.
        scope.scale(d, d, pivot = Offset.Zero) {
            when (skin) {
                MMSkin.classic -> Unit
                MMSkin.rose -> rose(w, h)
                MMSkin.lagoon -> lagoon(w, h)
                MMSkin.palace -> palace(w, h)
                MMSkin.ball -> ball(w, h)
                MMSkin.savanna -> savanna(w, h)
                MMSkin.ice -> ice(w, h)
                MMSkin.storybook -> storybook(w, h)
                MMSkin.lair -> lair(w, h)
            }
        }
    }

    private fun DrawScope.all(w: Float, h: Float, hex: Int) =
        drawRect(c(hex), topLeft = Offset.Zero, size = Size(w, h))

    // Enchanted Rose: light through a tall window, a rose at each side, gold flourishes.
    private fun DrawScope.rose(w: Float, h: Float) {
        all(w, h, 0x2A0D18)
        val cx = w / 2
        for (i in 0 until 11) {
            val angle = PI.toFloat() * (i + 0.5f) / 11
            seg(cx, h, cx - cos(angle) * w, h - sin(angle) * h * 2.2f, 0xB8892C, 1f, 0.45)
        }
        for (side in listOf(-1f, 1f)) {
            val rx = cx + side * (w / 2 - 30)
            val ry = h / 2
            val petals = listOf(13f to 0xB3122F, 9f to 0xD9264A, 5f to 0xFF5A78)
            for ((radius, hex) in petals) {
                for (k in 0 until 5) {
                    val angle = 2 * PI.toFloat() * k / 5 + radius
                    disc(rx + cos(angle) * radius * 0.45f, ry + sin(angle) * radius * 0.45f, radius * 0.6f, hex)
                }
            }
            val fx = rx - side * 46
            val fy = h + 8
            drawArc(
                c(0xE9C46A), startAngle = 200f, sweepAngle = 140f, useCenter = false,
                topLeft = Offset(fx - 34, fy - 34), size = Size(68f, 68f), style = Stroke(width = 1f),
            )
        }
        seg(0f, h - 0.5f, w, h - 0.5f, 0xE9C46A, 1f)
    }

    // Lagoon: three layers of waves, bubbles and a shell.
    private fun DrawScope.lagoon(w: Float, h: Float) {
        all(w, h, 0x04202B)
        val layers = listOf(Triple(0x0A5D78, 5f, 30f), Triple(0x0D7F8F, 4f, 22f), Triple(0x14A3A3, 3f, 13f))
        var index = 0f
        for ((hex, amp, base) in layers) {
            val wave = Path()
            wave.moveTo(0f, 0f)
            var x = 0f
            while (x <= w + 4) {
                wave.lineTo(x, base + sin(x / 26 + index * 1.7f) * amp)
                x += 4
            }
            wave.lineTo(w, 0f)
            wave.close()
            fill(wave, hex, 0.75)
            index += 1
        }
        val dice = MMSkinDice(3)
        repeat(14) {
            val bx = dice.next().toFloat() * w
            val by = h * 0.55f + dice.next().toFloat() * h * 0.4f
            val br = 1.5f + dice.next().toFloat() * 3
            ring(bx, by, br, 0xBFF6F0, 1f, 0.7)
        }
        for (side in listOf(-1f, 1f)) {
            val sx = w / 2 + side * (w / 2 - 28)
            for (i in 0 until 7) {
                drawArc(
                    c(if (i % 2 == 0) 0xFFB39F else 0xFF8F7A),
                    startAngle = 180f + i * 180f / 7, sweepAngle = 180f / 7, useCenter = true,
                    topLeft = Offset(sx - 18, h - 4 - 18), size = Size(36f, 36f),
                )
            }
        }
    }

    // Desert Palace: a night sky, a crescent and domes.
    private fun DrawScope.palace(w: Float, h: Float) {
        all(w, h, 0x150F3A)
        val dice = MMSkinDice(5)
        repeat(26) {
            val sx = dice.next().toFloat() * w
            val sy = dice.next().toFloat() * h
            val sr = 1.2f + dice.next().toFloat() * 2
            fill(star(sx, sy, sr, 4, 0.3f), 0xFFE9A8, 0.5 + dice.next() * 0.5)
        }
        disc(26f, 18f, 10f, 0xFFE9A8)
        disc(31f, 15f, 10f, 0x150F3A)
        val domes = listOf((w - 34) to 15f, (w - 70) to 10f, 64f to 10f)
        for ((dx, radius) in domes) {
            val base = h
            val dome = Path()
            dome.addOval(Rect(dx - radius, base - radius * 1.5f, dx + radius, base + radius * 0.5f))
            dome.moveTo(dx - radius * 0.3f, base - radius * 1.4f)
            dome.lineTo(dx, base - radius * 2.3f)
            dome.lineTo(dx + radius * 0.3f, base - radius * 1.4f)
            dome.close()
            fill(dome, 0x2A1A5E)
            line(dome, 0xFFD166, 1f)
        }
    }

    // Midnight Ball: sweeping light, sparkles and a clock at twelve.
    private fun DrawScope.ball(w: Float, h: Float) {
        drawRect(
            Brush.verticalGradient(listOf(c(0x0B1433), c(0x16275C)), startY = 0f, endY = h),
            topLeft = Offset.Zero, size = Size(w, h),
        )
        for (k in 0 until 3) {
            val sweep = Path()
            sweep.moveTo(-10f, h * 0.85f + k * 4)
            sweep.quadraticBezierTo(w / 2, -h * 0.5f + k * 4, w + 10, h * 0.55f + k * 4)
            line(sweep, 0xCFE6FF, (3 - k).toFloat(), 0.8 - k * 0.25)
        }
        val dice = MMSkinDice(8)
        repeat(22) {
            val sx = dice.next().toFloat() * w
            val sy = dice.next().toFloat() * h
            val sr = 1.5f + dice.next().toFloat() * 5
            fill(star(sx, sy, sr, 4, 0.18f), 0xFFFFFF, 0.4 + dice.next() * 0.6)
        }
        val cx = w - 30
        val cy = h / 2
        val cr = 16f
        disc(cx, cy, cr, 0x101C44)
        ring(cx, cy, cr, 0xBCDCFF, 2f)
        for (i in 0 until 12) {
            val angle = 2 * PI.toFloat() * i / 12
            seg(
                cx + sin(angle) * cr * 0.78f, cy - cos(angle) * cr * 0.78f,
                cx + sin(angle) * cr * 0.93f, cy - cos(angle) * cr * 0.93f, 0xBCDCFF, 1f,
            )
        }
        seg(cx, cy, cx, cy - cr * 0.7f, 0xFFFFFF, 2f)
    }

    // Savanna Sunrise: a rising sun over a wide horizon.
    private fun DrawScope.savanna(w: Float, h: Float) {
        drawRect(
            Brush.verticalGradient(listOf(c(0x7A2408), c(0xFFB347)), startY = 0f, endY = h),
            topLeft = Offset.Zero, size = Size(w, h),
        )
        disc(w / 2, h, h * 0.8f, 0xFFE08A)
        drawRect(c(0x2A0D05), topLeft = Offset(0f, h - 3), size = Size(w, 3f))
        for (tx in listOf(34f, w - 40)) {
            seg(tx, h - 2, tx + 4, h - 26, 0x2A0D05, 2.5f)
            drawOval(c(0x2A0D05), topLeft = Offset(tx - 18, h - 36), size = Size(44f, 11f))
        }
    }

    // Ice Palace: crystal shards and a snowflake.
    private fun DrawScope.ice(w: Float, h: Float) {
        all(w, h, 0x0D2A47)
        val dice = MMSkinDice(2)
        val shades = listOf(0xBFE9FF, 0x8FD3FF, 0xE8F8FF, 0x6FB8EE)
        repeat(12) {
            val sx = dice.next().toFloat() * w
            val sw = 8 + dice.next().toFloat() * 12
            val sh = h * (0.35f + dice.next().toFloat() * 0.6f)
            val shade = shades[(dice.next() * 3.99).toInt().coerceIn(0, 3)]
            fill(polygon((sx - sw) to h, sx to (h - sh), (sx + sw) to h), shade, 0.35 + dice.next() * 0.35)
        }
        for (fx in listOf(24f, w - 24)) {
            val fy = 18f
            for (i in 0 until 6) {
                val angle = PI.toFloat() * i / 3
                val arm = Path()
                arm.moveTo(fx, fy)
                arm.lineTo(fx + sin(angle) * 12, fy - cos(angle) * 12)
                for (side in listOf(-1f, 1f)) {
                    val branch = angle + side * 0.6f
                    arm.moveTo(fx + sin(angle) * 7, fy - cos(angle) * 7)
                    arm.lineTo(fx + sin(angle) * 7 + sin(branch) * 4, fy - cos(angle) * 7 - cos(branch) * 4)
                }
                line(arm, 0xFFFFFF, 1.2f)
            }
        }
    }

    // Storybook: parchment with a ribbon banner.
    private fun DrawScope.storybook(w: Float, h: Float) {
        all(w, h, 0xEFE2C4)
        val y0 = 10f
        val y1 = h - 12
        val mid = (y0 + y1) / 2 + 5
        fill(polygon(14f to (y0 + 5), 46f to (y0 + 5), 46f to (y1 + 5), 14f to (y1 + 5), 26f to mid), 0x7C1F1F)
        fill(
            polygon((w - 14) to (y0 + 5), (w - 46) to (y0 + 5), (w - 46) to (y1 + 5), (w - 14) to (y1 + 5), (w - 26) to mid),
            0x7C1F1F,
        )
        drawRect(c(0xA32A2A), topLeft = Offset(34f, y0), size = Size(w - 68, y1 - y0))
        drawRect(c(0xD9B45A), topLeft = Offset(34f, y0), size = Size(w - 68, y1 - y0), style = Stroke(width = 2f))
        seg(10f, h - 3, w - 10, h - 3, 0xB8892C, 1f)
    }

    // Villain's Lair: hanging spikes, a green glow and a thorn vine.
    private fun DrawScope.lair(w: Float, h: Float) {
        all(w, h, 0x0A0612)
        drawRect(
            Brush.radialGradient(
                listOf(c(0x7DFF3A, 0.35), Color.Transparent),
                center = Offset(w / 2, h), radius = (w * 0.45f).coerceAtLeast(1f),
            ),
            topLeft = Offset.Zero, size = Size(w, h),
        )
        val dice = MMSkinDice(11)
        var x = 0f
        while (x < w) {
            val sw = 8 + dice.next().toFloat() * 14
            val sh = h * (0.2f + dice.next().toFloat() * 0.5f)
            val spike = polygon(x to 0f, (x + sw / 2) to sh, (x + sw) to 0f)
            fill(spike, 0x120A1C)
            line(spike, 0x3D1F66, 1f)
            x += sw
        }
        val vine = Path()
        var vx = 0f
        var count = 0
        vine.moveTo(0f, h - 8)
        while (vx <= w) {
            val vy = h - 8 + sin(vx / 22) * 4
            vine.lineTo(vx, vy)
            if (count % 5 == 0) {
                val up = if ((count / 5) % 2 == 0) -1f else 1f
                fill(polygon((vx - 3) to vy, (vx + 3) to vy, (vx + 1.5f) to (vy + up * 9)), 0x5B2A99)
            }
            vx += 5
            count += 1
        }
        line(vine, 0x5B2A99, 2.5f)
    }
}
