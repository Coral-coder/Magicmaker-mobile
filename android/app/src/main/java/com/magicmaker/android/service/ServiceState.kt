package com.magicmaker.android.service

import com.magicmaker.android.core.RelayControlMode
import com.magicmaker.android.core.HexUtils
import com.magicmaker.android.core.MagicCategory
import com.magicmaker.android.core.LivePacketSort
import com.magicmaker.android.core.MagicClassifier
import com.magicmaker.android.core.TransmitTiming
import com.magicmaker.android.core.TxQuick
import com.magicmaker.android.relay.RelayCommands
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject

object ServiceState {
    data class LivePacket(
        val hex: String,
        val label: String,
        val rssi: Int,
        val note: String,
        val category: MagicCategory = MagicCategory.UNKNOWN,
        val typeInfo: String = "raw",
        val dedupeKey: String = "",
        val timestampMs: Long = System.currentTimeMillis(),
        val address: String = "",
        val isBand: Boolean = false,
    )

    /** A BLE advertiser address heard during scanning — feeds the "pick my band" UI. */
    data class SeenAddress(
        val address: String,
        val rssi: Int,
        val lastSeenMs: Long,
        val count: Int,
    )

    /** Per-broadcaster diagnostics: one entry per source MAC. */
    data class SourceStat(
        val address: String,
        val count: Int,
        val bestRssi: Int,
        val lastRssi: Int,
        val lastSeenMs: Long,
        val priority: Boolean,        // sent at least one show control / animation / color
        val categories: Set<String>,
    )

    data class UiState(
        val running: Boolean = false,
        val status: String = "Idle",
        val lastHeardHex: String = "",
        val lastHeardLabel: String = "",
        /** Last heard packet that lights the band (see BandEffectModel.lightsBand) — the Scan strip. */
        val lastLightHex: String = "",
        val lastLightLabel: String = "",
        val lightsHeard: Int = 0,
        val lastTransmitHex: String = "",
        val scanActive: Boolean = false,
        val recordSessionActive: Boolean = false,
        val activeSessionName: String = "",
        val relayMode: RelayControlMode = RelayControlMode.STANDALONE,
        val hotspotSsid: String = "",
        val hotspotPassword: String = "",
        val relayIp: String = "",
        val httpPort: Int = 8765,
        val autoEnabled: Boolean = true,
        val packetsHeard: Int = 0,
        val autoResponsesSent: Int = 0,
        val storeRevision: Int = 0,
        val livePackets: List<LivePacket> = emptyList(),
        val rawLivePackets: List<LivePacket> = emptyList(),
        val seenAddresses: List<SeenAddress> = emptyList(),
        val sources: List<SourceStat> = emptyList(),
        val starlightLoopEnabled: Boolean = false,
        val starlightLoopPacketId: Long = -1L,
        val starlightIntervalMs: Long = 3000L,
        val starlightLoopLabel: String = "none",
        val txLoopEnabled: Boolean = false,
        val txLoopPacketId: Long = -1L,
        val txLoopIntervalMs: Long = 3000L,
        val txLoopLabel: String = "none",
        val randomShowEnabled: Boolean = false,
        val randomShowIntervalMs: Long = 3000L,
        val randomShowLabel: String = "",
        /**
         * The packet of the show effect made last (the one [randomShowLabel] names): what IMAGINE's
         * NOW PLAYING card plays. Empty until the show, or SKIP, has made one.
         */
        val randomShowHex: String = "",
        /** Whether the show's effects may buzz (MagicStore "random_show_buzz"). */
        val showBuzzEnabled: Boolean = true,
        /** Show pacing: false = a new effect every [randomShowIntervalMs]; true = when the current one ends. */
        val showWhenEffectEnds: Boolean = false,
        /** Loop pacing: false = every [txLoopIntervalMs]; true = again as soon as the effect has played out. */
        val loopWhenEffectEnds: Boolean = false,
        /** The show playlist is playing: the store's playlist entries in order, each for its own time. */
        val playlistEnabled: Boolean = false,
        /** The position of the entry sent last while the playlist plays, else -1. */
        val playlistIndex: Int = -1,
        /** The label of the playlist entry sent last. */
        val playlistLabel: String = "",
        /** After the playlist's last entry: start over (true) or stop. */
        val playlistLoop: Boolean = true,
        /** How many entries the stored playlist has (MagicStore.playlist().size). */
        val playlistCount: Int = 0,
        /**
         * The last single packet the user sent (ACTION_TRANSMIT): its canonical hex, its label and
         * when (System.currentTimeMillis(); 0 = never). ACTION_RESEND_LAST sends it again.
         */
        val lastSentHex: String = "",
        val lastSentLabel: String = "",
        val lastSentAtMs: Long = 0L,
        /** That single send is on air (or waiting for the radio) right now. */
        val transmitting: Boolean = false,
        /** That single send did not go out (Bluetooth off, or a packet too long to advertise). */
        val sendFailed: Boolean = false,
        /**
         * The packet on air now (or sent last) by a single send, the loop, the show or the
         * playlist, and when its effect ends on the band (System.currentTimeMillis(); 0 = not
         * known, e.g. a packet the band does not play). See [ServiceState.onAirTimeLeftMs].
         */
        val onAirHex: String = "",
        val onAirEndsAtMs: Long = 0L,
        /** Goes up whenever the show history changes (MagicStore.getShowHistory). */
        val showHistoryRevision: Int = 0,
        val wandDisplayColorIndex: Int = 0x1B,
        val wakeupPreambleMs: Int = 520,
        val commandBurstMs: Int = TransmitTiming.COMMAND_BURST_MS,
        val starlightBurstMs: Int = TransmitTiming.STARLIGHT_BURST_MS,
        val relayLinked: Boolean = false,
        val replayActive: Boolean = false,
        val replayProgress: Int = 0,
        val replayTotal: Int = 0,
        val replayLabel: String = "",
        val cloudSyncStatus: String = "",
        val labLoadTick: Int = 0,
        val keepAwakeActive: Boolean = false,
        val keepAwakeHex: String = "",
        /** The ESP32 transmitter's battery, from its heartbeat adverts (null = not heard lately). */
        val esp32Battery: com.magicmaker.android.ble.Esp32Heartbeat? = null,
    )

    /**
     * What is on air now, for the ON AIR bar (`TxQuick.onAirText` / `onAirLine` / `running`):
     * what is playing, and the loop / show / playlist / replay state. iOS TxEngine.onAirState.
     * `nowMs` is System.currentTimeMillis(); call it again as time passes (a single send leaves
     * the bar TxQuick.lastSendSeconds after it was asked for).
     */
    fun onAirState(s: UiState = _state.value, nowMs: Long = System.currentTimeMillis()): TxQuick.OnAirState =
        TxQuick.OnAirState(
            // Only a single send asked for by the user counts here: auto-responses, VIBRATE and
            // the loops' own bursts do not bring the bar up as a send.
            transmitting = s.transmitting && s.lastSentHex.isNotEmpty() && s.lastTransmitHex == s.lastSentHex,
            sendFailed = s.sendFailed,
            loopOn = s.txLoopEnabled,
            loopLabel = s.txLoopLabel,
            loopIntervalMs = s.txLoopIntervalMs.toInt(),
            loopWhenEffectEnds = s.loopWhenEffectEnds,
            wandLoopOn = s.starlightLoopEnabled,
            wandLoopLabel = s.starlightLoopLabel,
            wandLoopIntervalMs = s.starlightIntervalMs.toInt(),
            showOn = s.randomShowEnabled,
            showLabel = s.randomShowLabel,
            playlistOn = s.playlistEnabled,
            playlistIndex = s.playlistIndex,
            playlistCount = s.playlistCount,
            playlistLabel = s.playlistLabel,
            replayOn = s.replayActive,
            replayProgress = s.replayProgress,
            replayTotal = s.replayTotal,
            lastLabel = s.lastSentLabel,
            lastAge = if (s.lastSentAtMs > 0) (nowMs - s.lastSentAtMs) / 1000.0 else -1.0,
        )

    /**
     * How long (ms) until the effect on air ends, or null when that is not known: the playlist
     * entry's time, the show's or the loop's effect when they wait for the effect to end, or the
     * length of the single effect sent last. For the ON AIR bar's "time left".
     */
    fun onAirTimeLeftMs(s: UiState = _state.value, nowMs: Long = System.currentTimeMillis()): Long? {
        if (s.onAirEndsAtMs <= 0L) return null
        return maxOf(0L, s.onAirEndsAtMs - nowMs)
    }

    fun setCloudSyncStatus(status: String) {
        update { it.copy(cloudSyncStatus = status) }
    }

    /** Bumped when a packet is sent to the Lab from another screen, so the Lab reloads it. */
    fun requestLabLoad() {
        update { it.copy(labLoadTick = it.labLoadTick + 1) }
    }

    private const val MAX_LIVE = 120
    private const val MAX_ADDRESSES = 80
    private const val MAX_SOURCES = 300
    private const val MAX_SOURCE_STATS = 500

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()

    private val listeners = mutableSetOf<(UiState) -> Unit>()

    // ServiceState is shared across three threads — the main/UI thread, the service's
    // single-thread packet executor, and BLE binder threads. Every read-modify-write of
    // _state and every listener iteration MUST hold this lock, or concurrent updates race
    // (lost packets → "only one shown") and listeners.forEach throws ConcurrentModification
    // (→ crash, e.g. sending to the Lab while packets stream in). Listeners are invoked
    // outside the lock (on a snapshot) so a listener that calls back into update can't deadlock.
    private val lock = Any()

    fun update(transform: (UiState) -> UiState) {
        val next: UiState
        val snapshot: List<(UiState) -> Unit>
        synchronized(lock) {
            next = transform(_state.value)
            _state.value = next
            snapshot = listeners.toList()
        }
        snapshot.forEach { it(next) }
    }

    fun addListener(listener: (UiState) -> Unit) {
        val current = synchronized(lock) {
            listeners.add(listener)
            _state.value
        }
        listener(current)
    }

    fun removeListener(listener: (UiState) -> Unit) {
        synchronized(lock) { listeners.remove(listener) }
    }

    fun appendLive(hex: String, label: String, rssi: Int, note: String, address: String = "", isBand: Boolean = false) {
        val canonical = HexUtils.canonicalHex(hex)
        val classified = MagicClassifier.classify(canonical)
        val txHex = classified?.hex ?: canonical
        val dedupeKey = LivePacketSort.liveDedupeKey(hex, classified)
        val now = System.currentTimeMillis()
        val packet = LivePacket(
            hex = txHex,
            label = classified?.label ?: label,
            rssi = rssi,
            note = note,
            category = classified?.category ?: MagicCategory.UNKNOWN,
            typeInfo = classified?.typeInfo ?: "raw",
            dedupeKey = dedupeKey,
            timestampMs = now,
            address = address,
            isBand = isBand,
        )
        val sourcesList = synchronized(lock) {
            if (address.isNotEmpty()) {
                val s = sourceStats.getOrPut(address) { MutSource(0, Int.MIN_VALUE, rssi, now, mutableSetOf()) }
                s.count += 1
                s.lastRssi = rssi
                if (rssi > s.bestRssi) s.bestRssi = rssi
                s.lastSeenMs = now
                s.cats.add(packet.category.name)
            }
            sourcesThrottled(now)
        }
        update {
            val withoutDup = it.livePackets.filter { p -> p.dedupeKey != dedupeKey }
            val addresses = if (address.isEmpty()) {
                it.seenAddresses
            } else {
                val prev = it.seenAddresses.firstOrNull { a -> a.address == address }
                val updated = SeenAddress(
                    address = address,
                    rssi = rssi,
                    lastSeenMs = now,
                    count = (prev?.count ?: 0) + 1,
                )
                (listOf(updated) + it.seenAddresses.filter { a -> a.address != address })
                    .sortedByDescending { a -> a.lastSeenMs }
                    .take(MAX_ADDRESSES)
            }
            // NOTE: do NOT bump storeRevision here. This runs on every received packet, and
            // storeRevision drives `remember(storeRev) { store.read() }` across every tab —
            // bumping it per packet forced a full recomposition/store re-read storm near many
            // bands, grinding the UI and starving the packet pipeline. The library data hasn't
            // changed here; only the live feed has, which Compose observes directly.
            it.copy(
                livePackets = (listOf(packet) + withoutDup).take(MAX_LIVE),
                rawLivePackets = (listOf(packet) + it.rawLivePackets).take(MAX_LIVE),
                seenAddresses = addresses,
                sources = sourcesList,
            )
        }
    }

    private data class MutSource(
        var count: Int,
        var bestRssi: Int,
        var lastRssi: Int,
        var lastSeenMs: Long,
        val cats: MutableSet<String>,
    )
    private val sourceStats = LinkedHashMap<String, MutSource>()
    private val priorityCats = setOf("SHOW", "ANIMATION", "COLOR")
    private var cachedSources: List<SourceStat> = emptyList()
    private var lastSourcesBuildMs = 0L

    /** The Sources panel doesn't need per-packet freshness, and rebuilding it per advert is a
     *  sort + allocation storm. Rebuild at most ~2Hz; reuse the last list in between. */
    private fun sourcesThrottled(now: Long): List<SourceStat> {
        if (cachedSources.isNotEmpty() && now - lastSourcesBuildMs < 500) return cachedSources
        lastSourcesBuildMs = now
        trimSourceStats()
        cachedSources = buildSourcesList()
        return cachedSources
    }

    /** Rotating private addresses mean this map grows without bound in a crowd (only the
     *  OUTPUT was capped before) — evict the stalest entries. */
    private fun trimSourceStats() {
        val over = sourceStats.size - MAX_SOURCE_STATS
        if (over <= 0) return
        sourceStats.entries.sortedBy { it.value.lastSeenMs }.take(over).forEach {
            sourceStats.remove(it.key)
        }
    }

    private fun buildSourcesList(): List<SourceStat> =
        sourceStats.entries.map { (addr, s) ->
            SourceStat(
                address = addr,
                count = s.count,
                bestRssi = s.bestRssi,
                lastRssi = s.lastRssi,
                lastSeenMs = s.lastSeenMs,
                priority = s.cats.any { it in priorityCats },
                categories = s.cats.toSortedSet(),
            )
        }.sortedWith(
            compareByDescending<SourceStat> { it.priority }
                .thenByDescending { it.count }
                .thenByDescending { it.bestRssi },
        ).take(MAX_SOURCES)

    fun clearLive() {
        synchronized(lock) { sourceStats.clear() }
        update { it.copy(livePackets = emptyList(), rawLivePackets = emptyList(), sources = emptyList()) }
    }

    fun removeLive(dedupeKey: String) {
        update {
            it.copy(
                livePackets = it.livePackets.filter { p -> p.dedupeKey != dedupeKey },
                rawLivePackets = it.rawLivePackets.filter { p -> p.dedupeKey != dedupeKey },
            )
        }
    }

    fun removeRawLive(timestampMs: Long, hex: String) {
        update {
            it.copy(
                rawLivePackets = it.rawLivePackets.filterNot { p ->
                    p.timestampMs == timestampMs && p.hex == hex
                },
            )
        }
    }

    /** The show history changed: screens that list it read it again. */
    fun bumpShowHistoryRevision() {
        update { it.copy(showHistoryRevision = it.showHistoryRevision + 1) }
    }

    /** Bumps storeRevision so Compose tabs re-read MagicStore after local edits (auto rules, etc.). */
    fun bumpStoreRevision() {
        update { it.copy(storeRevision = it.storeRevision + 1) }
    }

    /**
     * Short fields first, free text last: a GATT read carries at most 512 bytes, so over the BLE
     * relay link the iPhone only receives the start of this object.
     */
    fun statusJson(): JSONObject = JSONObject().apply {
        put("running", _state.value.running)
        put("status", _state.value.status)
        put("relayMode", _state.value.relayMode.name)
        put("relayLinked", _state.value.relayLinked)
        put("scanActive", _state.value.scanActive)
        put("autoEnabled", _state.value.autoEnabled)
        put("recordSessionActive", _state.value.recordSessionActive)
        put("keepAwake", _state.value.keepAwakeActive)
        put("packetsHeard", _state.value.packetsHeard)
        put("autoResponsesSent", _state.value.autoResponsesSent)
        put("lightsHeard", _state.value.lightsHeard)
        put("wandDisplayColorIndex", _state.value.wandDisplayColorIndex)
        put("storeRevision", _state.value.storeRevision)
        put("wakeupPreambleMs", _state.value.wakeupPreambleMs)
        put("commandBurstMs", _state.value.commandBurstMs)
        put("starlightBurstMs", _state.value.starlightBurstMs)
        put("starlightLoopEnabled", _state.value.starlightLoopEnabled)
        put("txLoopEnabled", _state.value.txLoopEnabled)
        put("starlightLoopPacketId", _state.value.starlightLoopPacketId)
        put("starlightIntervalMs", _state.value.starlightIntervalMs)
        put("txLoopPacketId", _state.value.txLoopPacketId)
        put("txLoopIntervalMs", _state.value.txLoopIntervalMs)
        put("httpPort", _state.value.httpPort)
        put("relayIp", _state.value.relayIp)
        put("hotspotSsid", _state.value.hotspotSsid)
        put("hotspotPassword", _state.value.hotspotPassword)
        put("activeSessionName", _state.value.activeSessionName)
        put("lastLightHex", _state.value.lastLightHex)
        put("lastHeardHex", _state.value.lastHeardHex)
        put("lastTransmitHex", _state.value.lastTransmitHex)
        put("lastLightLabel", _state.value.lastLightLabel)
        put("lastHeardLabel", _state.value.lastHeardLabel)
        put("starlightLoopLabel", _state.value.starlightLoopLabel)
        put("txLoopLabel", _state.value.txLoopLabel)
    }

    fun liveJson(): JSONObject = RelayCommands.livePacketsJson(
        _state.value.rawLivePackets.map { p ->
            RelayCommands.LivePacketDto(
                hex = p.hex,
                label = p.label,
                rssi = p.rssi,
                note = p.note,
                category = p.category.name,
                typeInfo = p.typeInfo,
                dedupeKey = p.dedupeKey,
                timestampMs = p.timestampMs,
            )
        },
    )
}
