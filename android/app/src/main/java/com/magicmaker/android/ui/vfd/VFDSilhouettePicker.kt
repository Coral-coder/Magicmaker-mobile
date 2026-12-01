package com.magicmaker.android.ui.vfd

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.magicmaker.android.core.BandFaceRender

/** A picked picture as the band face keeps it: the 55 x 55 coverage mask and the picture's
 *  colours at the same size (BandFaceStyle.customMask / customRGB). */
internal class VFDSilhouette(val mask: List<Int>, val colours: List<Int>)

/** Reads a picture into a [VFDSilhouette]. */
internal object VFDSilhouetteReader {
    /** The longest side the picture is read at (the face is 55 cells; more only costs memory). */
    const val maxSide: Int = 220

    /** The power-of-two sample size that brings a w x h picture down to about [maxSide]. */
    fun sampleSize(width: Int, height: Int): Int {
        var sample = 1
        var side: Int = maxOf(width, height)
        while (side / 2 >= maxSide && sample < 64) {
            side /= 2
            sample *= 2
        }
        return sample
    }

    /** The mask and colours of w x h ARGB [pixels] (as Bitmap.getPixels gives them): brightness
     *  0..255 per pixel, its alpha, and its red, green, blue. Null when the size does not fit. */
    fun fromPixels(pixels: IntArray, width: Int, height: Int): VFDSilhouette? {
        val count: Int = width * height
        if (width <= 0 || height <= 0 || pixels.size < count) return null
        val grey = IntArray(count)
        val alpha = IntArray(count)
        val rgb = IntArray(count * 3)
        for (i in 0 until count) {
            val p: Int = pixels[i]
            val r: Int = (p shr 16) and 0xFF
            val g: Int = (p shr 8) and 0xFF
            val b: Int = p and 0xFF
            alpha[i] = (p ushr 24) and 0xFF
            grey[i] = (r * 299 + g * 587 + b * 114 + 500) / 1000
            rgb[i * 3] = r
            rgb[i * 3 + 1] = g
            rgb[i * 3 + 2] = b
        }
        val mask: List<Int> = BandFaceRender.mask(grey, alpha, width, height)
        val colours: List<Int> = BandFaceRender.colours(rgb, width, height)
        val cells: Int = BandFaceRender.size * BandFaceRender.size
        if (mask.size != cells || colours.size != cells * 3) return null
        return VFDSilhouette(mask, colours)
    }

    /** The picture at [uri], read small; null when it cannot be read. */
    fun read(context: Context, uri: Uri): VFDSilhouette? {
        return try {
            val bounds = BitmapFactory.Options()
            bounds.inJustDecodeBounds = true
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            val options = BitmapFactory.Options()
            options.inSampleSize = sampleSize(bounds.outWidth, bounds.outHeight)
            options.inPreferredConfig = Bitmap.Config.ARGB_8888
            val decoded: Bitmap = context.contentResolver.openInputStream(uri)?.use {
                BitmapFactory.decodeStream(it, null, options)
            } ?: return null
            val side: Int = maxOf(decoded.width, decoded.height)
            val bitmap: Bitmap = if (side > maxSide) {
                val w: Int = maxOf(1, decoded.width * maxSide / side)
                val h: Int = maxOf(1, decoded.height * maxSide / side)
                Bitmap.createScaledBitmap(decoded, w, h, true)
            } else {
                decoded
            }
            val w: Int = bitmap.width
            val h: Int = bitmap.height
            val pixels = IntArray(w * h)
            bitmap.copy(Bitmap.Config.ARGB_8888, false).getPixels(pixels, 0, w, 0, 0, w, h)
            fromPixels(pixels, w, h)
        } catch (e: Exception) {
            null
        } catch (e: OutOfMemoryError) {
            null
        }
    }
}

/** MY SILHOUETTE: the system picture picker for the band face's own silhouette. [onDone] gets the
 *  picture read, or null on CANCEL. Shown by VFDContext.sheet. */
@Composable
internal fun VFDSilhouettePicker(onDone: (VFDSilhouette?) -> Unit) {
    val context: Context = LocalContext.current
    var failed: Boolean by remember { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri != null) {
            val picked: VFDSilhouette? = VFDSilhouetteReader.read(context, uri)
            if (picked != null) {
                onDone(picked)
            } else {
                failed = true
            }
        }
    }
    Column(
        Modifier.fillMaxSize().padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically),
    ) {
        Text("MY SILHOUETTE", color = Color.White, fontSize = 18.sp)
        Text(
            "Pick any picture. Its bright parts let the light through and its colours tint it; a picture with a " +
                "clear background keeps its shape. INVERT, STENCIL EDGE and CUT in Settings tidy it up.",
            color = Color.LightGray, fontSize = 12.sp, textAlign = TextAlign.Center,
        )
        Button(onClick = {
            failed = false
            try {
                launcher.launch("image/*")
            } catch (e: Exception) {
                failed = true
            }
        }) {
            Text("CHOOSE A PICTURE")
        }
        if (failed) {
            Text("THAT PICTURE COULD NOT BE READ", color = Color.Red, fontSize = 12.sp)
        }
        TextButton(onClick = { onDone(null) }) {
            Text("CANCEL")
        }
    }
}
