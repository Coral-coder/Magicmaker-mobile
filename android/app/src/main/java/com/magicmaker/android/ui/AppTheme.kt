package com.magicmaker.android.ui

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.remember
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Colours of the standard screens: those of the story skin in use ([MMSkin]; CLASSIC is the
 * original look). Getters over Compose state ([MMSkinState]), so a skin change recomposes.
 */
object AppColors {
    val Navy: Color get() = MMSkinState.palette.navy
    val Panel: Color get() = MMSkinState.palette.panel
    val PanelLine: Color get() = MMSkinState.palette.panelLine
    val Cyan: Color get() = MMSkinState.palette.cyan
    val CyanDim: Color get() = MMSkinState.palette.cyanDim
    val Amber: Color get() = MMSkinState.palette.amber
    val TextPrimary: Color get() = MMSkinState.palette.textPrimary
    val TextDim: Color get() = MMSkinState.palette.textDim
    val Error: Color get() = MMSkinState.palette.error

    /** Corner radius of buttons and tab cells in the skin in use. */
    val Radius: androidx.compose.ui.unit.Dp get() = MMSkinState.palette.radius.dp
}

object AppDimens {
    val pad = 6.dp
    val gap = 4.dp
    val icon = 18.dp
    val cardPad = 4.dp
    val listSpacing = 0.dp
}

val TechMono = FontFamily.Monospace

val LocalTechMono = staticCompositionLocalOf { TechMono }

/** The Material colours of a skin. CLASSIC is the scheme the app always had. */
private fun skinScheme(skin: MMSkin): ColorScheme {
    val p: MMPalette = skin.palette
    if (skin == MMSkin.classic) {
        return darkColorScheme(
            primary = p.cyan,
            onPrimary = p.navy,
            primaryContainer = p.panel,
            onPrimaryContainer = p.cyan,
            secondary = p.amber,
            onSecondary = p.navy,
            background = p.navy,
            onBackground = p.textPrimary,
            surface = p.navy,
            onSurface = p.textPrimary,
            surfaceVariant = p.panel,
            onSurfaceVariant = p.textDim,
            outline = p.panelLine,
            error = p.error,
        )
    }
    val base: ColorScheme = if (p.light) lightColorScheme() else darkColorScheme()
    return base.copy(
        primary = p.cyan,
        onPrimary = p.navy,
        primaryContainer = p.panel,
        onPrimaryContainer = p.cyan,
        secondary = p.amber,
        onSecondary = p.navy,
        secondaryContainer = p.panel,
        onSecondaryContainer = p.textPrimary,
        tertiary = p.amber,
        onTertiary = p.navy,
        background = p.navy,
        onBackground = p.textPrimary,
        surface = p.navy,
        onSurface = p.textPrimary,
        surfaceVariant = p.panel,
        onSurfaceVariant = p.textDim,
        surfaceTint = p.cyan,
        surfaceContainerLowest = p.navy,
        surfaceContainerLow = p.panel,
        surfaceContainer = p.panel,
        surfaceContainerHigh = p.panel,
        surfaceContainerHighest = p.panel,
        outline = p.panelLine,
        outlineVariant = p.panelLine,
        error = p.error,
        onError = p.navy,
    )
}

private val appTypography = Typography(
    titleMedium = Typography().titleMedium.copy(fontSize = 13.sp, fontFamily = TechMono, letterSpacing = 0.8.sp),
    titleSmall = Typography().titleSmall.copy(fontSize = 11.sp, fontFamily = TechMono, letterSpacing = 0.6.sp),
    bodyMedium = Typography().bodyMedium.copy(fontSize = 12.sp, fontFamily = TechMono),
    bodySmall = Typography().bodySmall.copy(fontSize = 10.sp, fontFamily = TechMono),
    labelLarge = Typography().labelLarge.copy(fontSize = 11.sp, fontFamily = TechMono, letterSpacing = 0.5.sp),
    labelMedium = Typography().labelMedium.copy(fontSize = 10.sp, fontFamily = TechMono, letterSpacing = 0.4.sp),
    labelSmall = Typography().labelSmall.copy(fontSize = 9.sp, fontFamily = TechMono, letterSpacing = 0.3.sp),
)

@Composable
fun techLabel(): TextStyle = MaterialTheme.typography.labelSmall

@Composable
fun techHeader(): TextStyle = MaterialTheme.typography.labelMedium.copy(color = AppColors.Cyan)

@Composable
fun AppTheme(content: @Composable () -> Unit) {
    val skin: MMSkin = MMSkinState.skin
    val scheme: ColorScheme = remember(skin) { skinScheme(skin) }
    val corner = RoundedCornerShape(skin.palette.radius.dp)
    // CLASSIC keeps Material's own shapes (the look the app always had).
    val shapes: Shapes = remember(skin) {
        if (skin == MMSkin.classic) Shapes() else Shapes(extraSmall = corner, small = corner, medium = corner)
    }
    MaterialTheme(colorScheme = scheme, typography = appTypography, shapes = shapes, content = content)
}
