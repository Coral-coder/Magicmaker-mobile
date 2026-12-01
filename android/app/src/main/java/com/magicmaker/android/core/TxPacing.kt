package com.magicmaker.android.core

import kotlin.random.Random

// The pure parts of the transmit engine's pacing (iOS TxEngine): how long to wait between loop
// sends, show effects and playlist entries, which playlist entry is next, and what the random
// show makes next. The foreground service does the timing and the radio; these are its rules.

object TxPacing {
    const val minIntervalMs: Int = 500
    const val maxIntervalMs: Int = 60_000
    /** Added to an effect's own length when a loop / show / playlist waits for it to end. */
    const val effectEndPadMs: Int = 150

    /** iOS TxEngine.clampInterval. */
    fun clampInterval(ms: Int): Int = minOf(maxOf(ms, minIntervalMs), maxIntervalMs)

    /** How long the band plays `hex`, in ms (0 when it would not play it). iOS TxEngine.effectLengthMs. */
    fun effectLengthMs(hex: String?): Int {
        if (hex.isNullOrEmpty()) return 0
        val v = BandCheck.check(hex)
        return if (v.plays) v.durationMs else 0
    }

    /**
     * The gap before the next send of a loop or the show (iOS txLoopGapMs / showGapMs): the
     * slider's interval, or — with `whenEffectEnds` — the effect's own length plus a little, when
     * the band plays `hex`.
     */
    fun gapMs(whenEffectEnds: Boolean, hex: String?, intervalMs: Int): Int {
        if (whenEffectEnds) {
            val length = effectLengthMs(hex)
            if (length > 0) return clampInterval(length + effectEndPadMs)
        }
        return intervalMs
    }

    /**
     * A playlist entry's time in ms, counted from the moment it is sent: its seconds, or the
     * effect's own length when it has none (the default time when the band would not play it).
     * iOS TxEngine.playlistGapMs.
     */
    fun playlistGapMs(entry: PlaylistEntry): Int {
        if (entry.seconds > 0) return clampInterval(entry.seconds * 1000)
        val length = effectLengthMs(entry.hex)
        if (length > 0) return clampInterval(length + effectEndPadMs)
        return clampInterval(EffectPlaylist.defaultSeconds * 1000)
    }

    /** What the playlist does at a tick. */
    sealed class PlaylistStep {
        /** Send the entry at `index`. */
        data class Play(val index: Int) : PlaylistStep()
        /** Stop: the list is empty, or its end was reached and it does not loop. `status` says which. */
        data class Stop(val status: String) : PlaylistStep()
    }

    /**
     * The playlist's move when its clock fires with `nextIndex` up next in a list of `count`
     * entries (iOS TxEngine.playlistTick): past the last entry it goes round again when
     * `loop`, else it is finished.
     */
    fun playlistStep(nextIndex: Int, count: Int, loop: Boolean): PlaylistStep {
        if (nextIndex >= count) {
            if (count <= 0 || !loop) {
                return PlaylistStep.Stop(if (count <= 0) "Playlist is empty" else "Playlist finished")
            }
            return PlaylistStep.Play(0)
        }
        return PlaylistStep.Play(maxOf(0, nextIndex))
    }

    /**
     * The random show's next effect (iOS TxEngine.nextShowStep, without the history): mostly a
     * newly generated one (BandShowGenerator, within `options`); one time in five a classic step
     * (`classic`), but only when `options` rules nothing out — the classic steps know nothing of
     * TUNE THE SHOW. With `buzzEnabled` off the effect goes out with its buzz removed.
     */
    fun nextShowStep(
        options: BandShowOptions,
        buzzEnabled: Boolean,
        rng: Random = Random.Default,
        classic: (Random) -> BandShowGenerator.Made = { r ->
            LabPacketBuilder.buildRandomShow(r).let { BandShowGenerator.Made(it.first, it.second) }
        },
    ): BandShowGenerator.Made {
        val useClassic = rng.nextInt(5) == 0 && options.isEverything
        val step = if (useClassic) classic(rng) else BandShowGenerator.next(options, rng)
        var hex = step.hex
        if (!buzzEnabled && BandComposer.buzz(hex) != 0) {
            BandComposer.settingBuzz(hex, 0)?.let { hex = it }
        }
        return BandShowGenerator.Made(step.label, hex)
    }
}
