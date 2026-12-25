package com.magicmaker.android

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.magicmaker.android.ui.AppTheme
import com.magicmaker.android.ui.MMSkinState
import com.magicmaker.android.ui.MagicMakerAppRoot
import com.magicmaker.android.ui.PendingEffectLink
import com.magicmaker.android.update.AppUpdater

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // A VFD launch that crashed before settling starts in the standard theme instead.
        com.magicmaker.android.ui.vfd.VFDSettings.shared(this).armLaunchGuard()
        // The story theme of the standard screens, before the first frame is drawn.
        MMSkinState.load(this)
        offerEffectLink(intent)
        setContent {
            AppTheme { MagicMakerAppRoot() }
        }
    }

    /** The app was already open (launchMode singleTop) when a link was tapped. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        offerEffectLink(intent)
    }

    /**
     * A tapped magicmaker://effect link (the manifest's VIEW filter): handed to the screen, which
     * shows the effect and offers to save, load or send it. Nothing happens without a tap there.
     * A link is taken once: a rotation or a return from Recents does not bring it back.
     */
    private fun offerEffectLink(intent: Intent?) {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val link: String = intent.dataString ?: return
        if (PendingEffectLink.offer(link)) {
            intent.action = Intent.ACTION_MAIN
            intent.data = null
        }
    }

    override fun onResume() {
        super.onResume()
        // OTA: check for a newer build each time the app comes to the foreground.
        AppUpdater.checkForUpdate(this)
        // Cloud dictionary: reconcile the shared packet list on every open.
        (application as? MagicMakerApp)?.store?.cloudSync(force = true)
    }

    override fun onStop() {
        super.onStop()
        // A clean move to the background is not a crash: clear the VFD launch guard so the theme sticks.
        com.magicmaker.android.ui.vfd.VFDSettings.shared(this).clearLaunchPending()
    }
}
