package com.magicmaker.android.core

import com.magicmaker.android.ble.BleAdvertiser

/**
 * Single transmit API — esp32_magicband timing for all MagicBand commands.
 *
 * - Band commands: wake-ping and command interleaved 1:1 over the command-burst window
 * - Standalone ping only: 2000ms (no double-ping)
 * - Starlight wand: configurable burst (default 500ms), no band wakeup
 */
class MagicTransmitter(
    private val ble: BleAdvertiser,
    private val wakeupPreludeMs: () -> Int = { TransmitTiming.DEFAULT_WAKEUP_PRELUDE_MS },
    private val commandBurstMs: () -> Int = { TransmitTiming.COMMAND_BURST_MS },
    private val starlightBurstMs: () -> Int = { TransmitTiming.STARLIGHT_BURST_MS },
    private val interleaveMode: () -> Boolean = { false },
    /**
     * Applied exactly once to each band command, before it is split into wake/command bursts
     * (PacketFilters.forSending: the repeat-guard rotation). Not the per-burst BleAdvertiser filter:
     * an interleaved send bursts the same packet many times and must keep one marker throughout.
     */
    private val sendFilter: (String) -> String = { it },
) {
    /** Set true to bail out of an in-flight interleave/sequence so a newer command can take over. */
    @Volatile
    private var cancelled = false

    /** Request the current transmission abort at its next slice boundary. */
    fun cancel() {
        cancelled = true
    }

    /** Re-arm before a fresh transmission (called by the service when a new radio job starts). */
    fun clearCancel() {
        cancelled = false
    }

    fun ping(onComplete: () -> Unit = {}) {
        if (cancelled) {
            onComplete()
            return
        }
        ble.burst(PacketBuilder.WAKEUP_PING, TransmitTiming.PING_BURST_MS, onComplete)
    }

    fun vibrateBand(onComplete: () -> Unit = {}) {
        sendBandCommand(PacketBuilder.vibrateBand(), onComplete)
    }

    fun rainbowVibrate(onComplete: () -> Unit = {}) {
        sendBandCommand(PacketBuilder.rainbowFinale(), onComplete)
    }

    /** Any MagicBand packet (presets, lab hex, auto-response). */
    fun send(hex: String, onComplete: () -> Unit = {}) {
        if (cancelled) {
            onComplete()
            return
        }
        val canonical = HexUtils.canonicalHex(hex)
        when {
            isStarlight(canonical) -> {
                val burst = starlightBurstMs().coerceIn(
                    TransmitTiming.MIN_STARLIGHT_BURST_MS,
                    TransmitTiming.MAX_STARLIGHT_BURST_MS,
                )
                ble.burst(canonical, burst, onComplete)
            }
            isStandalonePing(canonical) -> ble.burst(canonical, TransmitTiming.PING_BURST_MS, onComplete)
            else -> sendBandCommand(canonical, onComplete)
        }
    }

    fun sendSequence(hexes: List<String>, onComplete: () -> Unit = {}) {
        val list = hexes.map { HexUtils.canonicalHex(it) }.filter { it.isNotEmpty() }
        if (list.isEmpty()) {
            onComplete()
            return
        }
        fun sendAt(index: Int) {
            if (cancelled || index >= list.size) {
                onComplete()
                return
            }
            send(list[index]) { sendAt(index + 1) }
        }
        sendAt(0)
    }

    private fun sendBandCommand(hexIn: String, onComplete: () -> Unit) {
        val hex = sendFilter(hexIn)
        val wake = wakeupPreludeMs().coerceIn(
            TransmitTiming.MIN_WAKEUP_PRELUDE_MS,
            TransmitTiming.MAX_WAKEUP_PRELUDE_MS,
        )
        val cmd = commandBurstMs().coerceIn(
            TransmitTiming.MIN_COMMAND_BURST_MS,
            TransmitTiming.MAX_COMMAND_BURST_MS,
        )
        if (interleaveMode()) sendInterleaved(hex, wake, cmd, onComplete)
        else sendSustained(hex, wake, cmd, onComplete)
    }

    /** Sustained (default): stream the wake continuously, then stream the command continuously —
     * matches the parks (long wake, then the effect) and gives the band time to latch. Here the
     * WAKE slider = wake stream length, the COMMAND slider = command stream length. */
    private fun sendSustained(hex: String, wakeMs: Int, cmdMs: Int, onComplete: () -> Unit) {
        if (cancelled) {
            onComplete()
            return
        }
        ble.burst(PacketBuilder.WAKEUP_PING, wakeMs) {
            if (cancelled) {
                onComplete()
                return@burst
            }
            ble.burst(hex, cmdMs, onComplete)
        }
    }

    /** Interleave: alternate one wake slice and one command slice (1:1) until the total window
     * elapses. Lighter — good in-park where infrastructure is already waking the band. Here the
     * WAKE slider = per-slice length, the COMMAND slider = total window. */
    private fun sendInterleaved(hex: String, slice: Int, total: Int, onComplete: () -> Unit) {
        val cycles = (total / (slice * 2)).coerceAtLeast(1)
        fun cycle(i: Int) {
            if (cancelled || i >= cycles) {
                onComplete()
                return
            }
            ble.burst(PacketBuilder.WAKEUP_PING, slice) {
                if (cancelled) {
                    onComplete()
                    return@burst
                }
                ble.burst(hex, slice) { cycle(i + 1) }
            }
        }
        cycle(0)
    }

    private fun isStandalonePing(hex: String): Boolean =
        hex.equals(PacketBuilder.WAKEUP_PING, ignoreCase = true) ||
            MagicClassifier.classify(hex)?.typeInfo == "ping"

    private fun isStarlight(hex: String): Boolean = HexUtils.isStarlightPacket(hex)
}
