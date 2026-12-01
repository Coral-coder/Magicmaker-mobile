package com.magicmaker.android.ui.vfd

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.magicmaker.android.core.EffectLink
import com.magicmaker.android.ui.RelayQrImage

/** The clipboard and the system share sheet for effect links (magicmaker://effect?...). */
internal object VFDEffectShare {
    /** Puts [text] on the clipboard. False when the clipboard is not there. */
    fun copy(context: Context, text: String): Boolean {
        return try {
            val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return false
            manager.setPrimaryClip(ClipData.newPlainText("MagicMaker effect", text))
            true
        } catch (e: Exception) {
            false
        }
    }

    /** The clipboard's text when it holds an effect link (not bare hex: any text of hex digits
     *  would do), else "". */
    fun clipboardLink(context: Context): String {
        return try {
            val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return ""
            val clip: ClipData = manager.primaryClip ?: return ""
            if (clip.itemCount <= 0) return ""
            val text: String = clip.getItemAt(0).coerceToText(context)?.toString() ?: return ""
            linkIn(text)
        } catch (e: Exception) {
            ""
        }
    }

    /** [text] trimmed when it carries an effect link that decodes, else "". */
    fun linkIn(text: String): String {
        val trimmed: String = text.trim()
        if (trimmed.length > 4000 || !trimmed.contains(EffectLink.prefix, ignoreCase = true)) return ""
        return if (EffectLink.decode(trimmed) != null) trimmed else ""
    }

    /** The system share sheet for [link]. */
    fun send(context: Context, title: String, link: String) {
        try {
            val intent = Intent(Intent.ACTION_SEND)
            intent.type = "text/plain"
            intent.putExtra(Intent.EXTRA_SUBJECT, title)
            intent.putExtra(Intent.EXTRA_TEXT, link)
            context.startActivity(Intent.createChooser(intent, "Share effect link"))
        } catch (e: Exception) {
            // No app to share with: the link is still on screen to copy.
        }
    }
}

/** SHARE AS QR: the effect's link as a QR code another phone can scan, the link itself (it can be
 *  selected and copied), COPY LINK and the system share sheet for it. Shown by VFDContext.sheet. */
@Composable
internal fun VFDEffectShareSheet(title: String, link: String) {
    val context: Context = LocalContext.current
    Column(
        Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        Text(title, color = Color.White, fontSize = 18.sp, textAlign = TextAlign.Center)
        Box(Modifier.background(Color.White).padding(14.dp)) {
            RelayQrImage(link, sizeDp = 240)
        }
        SelectionContainer {
            Text(link, color = Color.White, fontSize = 12.sp, fontFamily = FontFamily.Monospace,
                 textAlign = TextAlign.Center)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            OutlinedButton(onClick = { VFDEffectShare.copy(context, link) }) {
                Text("COPY LINK")
            }
            Button(onClick = { VFDEffectShare.send(context, title, link) }) {
                Text("SHARE LINK")
            }
        }
        Text("On the other phone: TX → IMPORT TEXT, paste the link.", color = Color.LightGray, fontSize = 12.sp,
             textAlign = TextAlign.Center)
    }
}
