package com.magicmaker.android.service

import com.magicmaker.android.core.TxQuick
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** ServiceState.onAirState: what the ON AIR bar reads out of the service's UiState (iOS TxEngine.onAirState). */
class OnAirStateTest {
    private val hex = "8301E100E90A00250FB5B2B9B6A430B0"
    private val now = 1_800_000_000_000L

    private fun text(s: ServiceState.UiState, at: Long = now): String? = TxQuick.onAirText(ServiceState.onAirState(s, at))

    @Test
    fun idleShowsNothing() {
        val s = ServiceState.UiState()
        assertNull(text(s))
        assertFalse(TxQuick.running(ServiceState.onAirState(s, now)))
        assertEquals(-1.0, ServiceState.onAirState(s, now).lastAge, 0.0)
        assertNull(ServiceState.onAirTimeLeftMs(s, now))
        // The defaults the screens see before the store has published its settings.
        assertTrue(s.showBuzzEnabled && s.playlistLoop && !s.showWhenEffectEnds && !s.loopWhenEffectEnds && s.playlistIndex == -1)
    }

    @Test
    fun aSingleSendIsOnAirThenSentThenGone() {
        var s = ServiceState.UiState(lastSentHex = hex, lastSentLabel = "Rainbow", lastSentAtMs = now - 500,
            transmitting = true, lastTransmitHex = hex)
        assertEquals("ON AIR: RAINBOW", text(s))
        // A loop's own burst on air is not the user's send.
        assertEquals("SENT: RAINBOW", text(s.copy(lastTransmitHex = "8301E100E90500250EFBB0")))
        s = s.copy(transmitting = false)
        assertEquals("SENT: RAINBOW", text(s))
        assertEquals(0.5, ServiceState.onAirState(s, now).lastAge, 1e-9)
        assertNull("after six seconds the bar is gone", text(s, now + 6_000))
        assertEquals("NOT SENT: RAINBOW", text(s.copy(sendFailed = true)))
    }

    @Test
    fun loopsShowPlaylistAndReplay() {
        val loop = ServiceState.UiState(txLoopEnabled = true, txLoopLabel = "Blue wave", txLoopIntervalMs = 3000L)
        assertEquals("ON AIR: BLUE WAVE · LOOP 3.0 S", text(loop))
        assertEquals("ON AIR: BLUE WAVE · LOOP", text(loop.copy(loopWhenEffectEnds = true)))
        assertEquals("ON AIR: LOOP 3.0 S", text(ServiceState.UiState(txLoopEnabled = true)))
        val wand = ServiceState.UiState(starlightLoopEnabled = true, starlightLoopLabel = "Red", starlightIntervalMs = 1500L)
        assertEquals("ON AIR: RED · WAND LOOP 1.5 S", text(wand))
        val show = loop.copy(randomShowEnabled = true, randomShowLabel = "Show: Sparkle")
        assertEquals("ON AIR: SHOW: SPARKLE · SHOW", text(show))
        val playlist = show.copy(playlistEnabled = true, playlistIndex = 2, playlistCount = 6, playlistLabel = "Finale")
        assertEquals("ON AIR: FINALE · PLAYLIST 3/6", text(playlist))
        assertTrue(TxQuick.running(ServiceState.onAirState(playlist, now)))
        val replay = ServiceState.UiState(replayActive = true, replayProgress = 4, replayTotal = 20)
        assertEquals("ON AIR: REPLAY 4/20", text(replay))
    }

    @Test
    fun timeLeftCountsDownToTheEffectsEnd() {
        val s = ServiceState.UiState(onAirHex = hex, onAirEndsAtMs = now + 4_200)
        assertEquals(4_200L, ServiceState.onAirTimeLeftMs(s, now))
        assertEquals(0L, ServiceState.onAirTimeLeftMs(s, now + 9_000))
    }
}
