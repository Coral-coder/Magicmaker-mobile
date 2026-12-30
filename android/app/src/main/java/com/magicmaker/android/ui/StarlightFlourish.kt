package com.magicmaker.android.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color

/**
 * A short Starlight sparkle and glow flourish, played once each time [trigger] changes. Reuses the
 * app's own Starlight glow colour. Quick and subtle, never a constant animation. Matches the iOS
 * StarlightFlourish so both platforms look the same.
 */
@Composable
fun StarlightFlourish(
    trigger: Int,
    modifier: Modifier = Modifier,
    tint: Color = starlightGlowColor(4),
) {
    val phase = remember { Animatable(0f) }
    LaunchedEffect(trigger) {
        if (trigger > 0) {
            phase.snapTo(0f)
            phase.animateTo(1f, animationSpec = tween(durationMillis = 700, easing = FastOutSlowInEasing))
        }
    }
    val points = remember {
        listOf(
            0.20f to 0.32f, 0.44f to 0.14f, 0.68f to 0.40f,
            0.32f to 0.64f, 0.80f to 0.66f, 0.56f to 0.82f,
        )
    }
    Canvas(modifier = modifier.fillMaxSize()) {
        val p = phase.value
        val twinkle = kotlin.math.sin(p.coerceIn(0f, 1f).toDouble() * Math.PI).toFloat()
        val radius = size.minDimension * (0.35f + 0.5f * p)
        if (radius > 0f) {
            drawCircle(
                brush = Brush.radialGradient(
                    colors = listOf(tint.copy(alpha = 0.5f * (1f - p)), Color.Transparent),
                    center = center,
                    radius = radius,
                ),
                radius = radius,
                center = center,
            )
        }
        points.forEach { (sx, sy) ->
            drawCircle(
                color = Color.White.copy(alpha = twinkle.coerceIn(0f, 1f)),
                radius = 2f + twinkle * 2.5f,
                center = Offset(sx * size.width, sy * size.height),
            )
        }
    }
}
