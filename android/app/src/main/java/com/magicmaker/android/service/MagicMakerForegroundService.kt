package com.magicmaker.android.service

import android.app.*
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import com.magicmaker.android.MainActivity
import com.magicmaker.android.MagicMakerApp
import com.magicmaker.android.R
import com.magicmaker.android.ble.BleAdvertiser
import com.magicmaker.android.ble.BleScanner
import com.magicmaker.android.core.*
import com.magicmaker.android.data.MagicStore
import com.magicmaker.android.relay.HotspotManager
import com.magicmaker.android.relay.RelayCommands
import com.magicmaker.android.relay.RelayGattServer
import com.magicmaker.android.relay.RelayHttpServer
import com.magicmaker.android.relay.RelayPairingPayload
import com.magicmaker.android.relay.RelayProtocol
import com.magicmaker.android.relay.RelayStatusLayout
import com.magicmaker.android.sync.SyncEngine
import com.magicmaker.android.sync.SyncPorts
import com.magicmaker.android.sync.SyncStatus
import java.util.concurrent.Executors

/**
 * Background BLE engine: scan, auto-response, transmit.
 * Relay (WiFi / GATT) reserved for future iPhone remote control.
 */
class MagicMakerForegroundService : Service() {

    companion object {
        const val CHANNEL_ID = "magicmaker_ble"
        const val NOTIFICATION_ID = 1001
        /** The ESP32 battery leaves the top bar after this long without a heartbeat advert. */
        const val ESP32_HEARTBEAT_STALE_MS = 120_000L

        const val ACTION_START = "com.magicmaker.android.START"
        const val ACTION_STOP = "com.magicmaker.android.STOP"
        const val ACTION_TRANSMIT = "com.magicmaker.android.TRANSMIT"
        const val ACTION_VIBRATE = "com.magicmaker.android.VIBRATE"
        const val ACTION_SET_RELAY = "com.magicmaker.android.SET_RELAY"
        const val ACTION_SET_RECORDING = "com.magicmaker.android.SET_RECORDING"
        const val ACTION_SET_AUTO = "com.magicmaker.android.SET_AUTO"
        const val ACTION_CLEAR_LIVE = "com.magicmaker.android.CLEAR_LIVE"
        const val ACTION_SET_SCAN = "com.magicmaker.android.SET_SCAN"
        const val ACTION_SET_STARLIGHT_LOOP = "com.magicmaker.android.SET_STARLIGHT_LOOP"
        const val ACTION_SET_TX_LOOP = "com.magicmaker.android.SET_TX_LOOP"
        const val ACTION_SET_RANDOM_SHOW = "com.magicmaker.android.SET_RANDOM_SHOW"
        const val ACTION_SET_KEEP_AWAKE = "com.magicmaker.android.SET_KEEP_AWAKE"
        /** Send the last single packet again (the ON AIR bar's AGAIN). No extras. */
        const val ACTION_RESEND_LAST = "com.magicmaker.android.RESEND_LAST"
        /** SKIP: a newly generated show effect goes out now. No extras. */
        const val ACTION_SKIP_SHOW = "com.magicmaker.android.SKIP_SHOW"
        /** Whether the show's effects may buzz. Extra: EXTRA_ENABLED. */
        const val ACTION_SET_SHOW_BUZZ = "com.magicmaker.android.SET_SHOW_BUZZ"
        /** Loop pacing: again when the effect ends (true) or on the interval. Extra: EXTRA_ENABLED. */
        const val ACTION_SET_LOOP_WHEN_EFFECT_ENDS = "com.magicmaker.android.SET_LOOP_WHEN_EFFECT_ENDS"
        /** Show pacing: a new effect when the current one ends (true) or on the interval. Extra: EXTRA_ENABLED. */
        const val ACTION_SET_SHOW_WHEN_EFFECT_ENDS = "com.magicmaker.android.SET_SHOW_WHEN_EFFECT_ENDS"
        /** Start / stop the show playlist. Extras: EXTRA_PLAYLIST_ENABLED, EXTRA_PLAYLIST_START_AT (optional). */
        const val ACTION_SET_PLAYLIST = "com.magicmaker.android.SET_PLAYLIST"
        /** After the playlist's last entry: start over or stop. Extra: EXTRA_ENABLED. */
        const val ACTION_SET_PLAYLIST_LOOP = "com.magicmaker.android.SET_PLAYLIST_LOOP"
        /** STOP: the loops, the show, the playlist and the replay stop and the queue is emptied. No extras. */
        const val ACTION_STOP_ALL = "com.magicmaker.android.STOP_ALL"
        const val EXTRA_KEEP_AWAKE_ENABLED = "keep_awake_enabled"
        const val EXTRA_KEEP_AWAKE_HEX = "keep_awake_hex"
        /** One wake slice. Short, because a manual SEND waits for the slice in flight to end. */
        private const val KEEP_AWAKE_SLICE_MS = 600
        const val ACTION_REFRESH_RELAY_CACHE = "com.magicmaker.android.REFRESH_RELAY_CACHE"
        const val ACTION_REPLAY = "com.magicmaker.android.REPLAY"
        const val ACTION_REPLAY_STOP = "com.magicmaker.android.REPLAY_STOP"

        const val EXTRA_HEX = "hex"
        /** With ACTION_TRANSMIT: the packet's name, for the ON AIR bar and RESEND LAST (optional). */
        const val EXTRA_LABEL = "label"
        /** The on/off value of the simple switch actions. */
        const val EXTRA_ENABLED = "enabled"
        const val EXTRA_PLAYLIST_ENABLED = "playlist_enabled"
        /** The playlist position to start from (0 = the first entry, the default). */
        const val EXTRA_PLAYLIST_START_AT = "playlist_start_at"
        const val EXTRA_RELAY_MODE = "relay_mode"
        private const val PREF_STANDALONE_DEFAULT = "relay_standalone_default_v1"
        const val EXTRA_RECORDING = "recording"
        const val EXTRA_SCAN = "scan_active"
        const val EXTRA_AUTO = "auto"
        const val EXTRA_STARLIGHT_ENABLED = "starlight_enabled"
        const val EXTRA_STARLIGHT_PACKET_ID = "starlight_packet_id"
        const val EXTRA_STARLIGHT_INTERVAL_MS = "starlight_interval_ms"
        const val EXTRA_TX_LOOP_ENABLED = "tx_loop_enabled"
        const val EXTRA_TX_LOOP_PACKET_ID = "tx_loop_packet_id"
        const val EXTRA_TX_LOOP_INTERVAL_MS = "tx_loop_interval_ms"
        const val EXTRA_RANDOM_SHOW_ENABLED = "random_show_enabled"
        const val EXTRA_RANDOM_SHOW_INTERVAL_MS = "random_show_interval_ms"
        const val EXTRA_REPLAY_PATH = "replay_path"
        const val EXTRA_REPLAY_CATEGORIES = "replay_categories"
        const val EXTRA_REPLAY_ADDRESS = "replay_address"
        const val EXTRA_REPLAY_BAND_ONLY = "replay_band_only"

        fun start(context: Context) {
            launch(context, ACTION_START)
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putBoolean(PREF_SERVICE_STARTED, true)
                .apply()
        }

        fun stop(context: Context) {
            launch(context, ACTION_STOP)
        }

        fun transmit(context: Context, hex: String, label: String = "") {
            launch(context, ACTION_TRANSMIT) {
                putExtra(EXTRA_HEX, hex)
                if (label.isNotEmpty()) putExtra(EXTRA_LABEL, label)
            }
        }

        /** Sends the last single packet again (ServiceState lastSentHex / lastSentLabel). */
        fun resendLast(context: Context) {
            launch(context, ACTION_RESEND_LAST)
        }

        /** SKIP: a new show effect now. A running show starts its clock again from it; a stopped one sends one effect. */
        fun skipShow(context: Context) {
            launch(context, ACTION_SKIP_SHOW)
        }

        fun setShowBuzz(context: Context, enabled: Boolean) {
            launch(context, ACTION_SET_SHOW_BUZZ) { putExtra(EXTRA_ENABLED, enabled) }
        }

        fun setLoopWhenEffectEnds(context: Context, enabled: Boolean) {
            launch(context, ACTION_SET_LOOP_WHEN_EFFECT_ENDS) { putExtra(EXTRA_ENABLED, enabled) }
        }

        fun setShowWhenEffectEnds(context: Context, enabled: Boolean) {
            launch(context, ACTION_SET_SHOW_WHEN_EFFECT_ENDS) { putExtra(EXTRA_ENABLED, enabled) }
        }

        /** Starts the stored playlist (from `startAt`, else its first entry) or stops it. */
        fun setPlaylist(context: Context, enabled: Boolean, startAt: Int? = null) {
            launch(context, ACTION_SET_PLAYLIST) {
                putExtra(EXTRA_PLAYLIST_ENABLED, enabled)
                startAt?.let { putExtra(EXTRA_PLAYLIST_START_AT, it) }
            }
        }

        fun setPlaylistLoop(context: Context, enabled: Boolean) {
            launch(context, ACTION_SET_PLAYLIST_LOOP) { putExtra(EXTRA_ENABLED, enabled) }
        }

        /** STOP: everything that keeps sending by itself stops (the ON AIR bar's STOP). */
        fun stopAll(context: Context) {
            launch(context, ACTION_STOP_ALL)
        }

        fun vibrate(context: Context) {
            launch(context, ACTION_VIBRATE)
        }

        fun send(context: Context, action: String, configure: Intent.() -> Unit = {}) {
            launch(context, action, configure)
        }

        fun setStarlightLoop(
            context: Context,
            enabled: Boolean,
            packetId: Long? = null,
            intervalMs: Long? = null,
        ) {
            launch(context, ACTION_SET_STARLIGHT_LOOP) {
                putExtra(EXTRA_STARLIGHT_ENABLED, enabled)
                packetId?.let { putExtra(EXTRA_STARLIGHT_PACKET_ID, it) }
                intervalMs?.let { putExtra(EXTRA_STARLIGHT_INTERVAL_MS, it) }
            }
        }

        fun setTxLoop(
            context: Context,
            enabled: Boolean,
            packetId: Long? = null,
            intervalMs: Long? = null,
        ) {
            launch(context, ACTION_SET_TX_LOOP) {
                putExtra(EXTRA_TX_LOOP_ENABLED, enabled)
                packetId?.let { putExtra(EXTRA_TX_LOOP_PACKET_ID, it) }
                intervalMs?.let { putExtra(EXTRA_TX_LOOP_INTERVAL_MS, it) }
            }
        }

        /**
         * Keep the band awake: stream [hex] (a wake/control ping) continuously.
         * A SEND while this is on goes out for the command interval with no wake preamble —
         * the band is already listening — and then the pings resume.
         */
        fun setKeepAwake(context: Context, enabled: Boolean, hex: String = PacketBuilder.WAKEUP_PING) {
            launch(context, ACTION_SET_KEEP_AWAKE) {
                putExtra(EXTRA_KEEP_AWAKE_ENABLED, enabled)
                putExtra(EXTRA_KEEP_AWAKE_HEX, hex)
            }
        }

        fun setRandomShow(
            context: Context,
            enabled: Boolean,
            intervalMs: Long? = null,
        ) {
            launch(context, ACTION_SET_RANDOM_SHOW) {
                putExtra(EXTRA_RANDOM_SHOW_ENABLED, enabled)
                intervalMs?.let { putExtra(EXTRA_RANDOM_SHOW_INTERVAL_MS, it) }
            }
        }

        /** Push latest storeRevision / catalog to GATT after UI-side MagicStore edits. */
        fun refreshRelayCache(context: Context) {
            launch(context, ACTION_REFRESH_RELAY_CACHE)
        }

        fun replay(
            context: Context,
            path: String,
            categories: List<String>,
            address: String,
            bandOnly: Boolean,
        ) {
            launch(context, ACTION_REPLAY) {
                putExtra(EXTRA_REPLAY_PATH, path)
                putExtra(EXTRA_REPLAY_CATEGORIES, categories.joinToString(","))
                putExtra(EXTRA_REPLAY_ADDRESS, address)
                putExtra(EXTRA_REPLAY_BAND_ONLY, bandOnly)
            }
        }

        fun stopReplay(context: Context) {
            launch(context, ACTION_REPLAY_STOP)
        }

        private fun launch(context: Context, action: String, configure: Intent.() -> Unit = {}) {
            val i = Intent(context, MagicMakerForegroundService::class.java)
                .setAction(action)
                .apply(configure)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(i)
            } else {
                context.startService(i)
            }
        }

        private const val PREFS = "magicmaker"
        private const val PREF_SERVICE_STARTED = "service_was_started"
        const val PREF_START_ON_BOOT = "start_on_boot"
        const val PREF_SCAN_ACTIVE = "scan_active"
        const val PREF_RECORD_SESSION = "record_session"

        // Replay step bounds: each packet is broadcast for the recorded gap to the next,
        // clamped so BLE advertising is practical.
        private const val REPLAY_MIN_STEP_MS = 60L
        private const val REPLAY_MAX_STEP_MS = 10_000L
        private const val REPLAY_TAIL_MS = 800L
    }

    private lateinit var store: MagicStore
    private var transmitter: MagicTransmitter? = null
    private var bleAdvertiser: BleAdvertiser? = null
    private var bleScanner: BleScanner? = null
    private var leScanner: android.bluetooth.le.BluetoothLeScanner? = null
    private var scanCallback: android.bluetooth.le.ScanCallback? = null
    private var httpServer: RelayHttpServer? = null
    private var gattServer: RelayGattServer? = null
    private var hotspotManager: HotspotManager? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: android.net.wifi.WifiManager.WifiLock? = null
    private var locationManager: LocationManager? = null
    @Volatile private var lastLocation: Location? = null
    private val locationListener = object : LocationListener {
        override fun onLocationChanged(location: Location) { lastLocation = location }
        override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {}
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var scanResumeRunnable: Runnable? = null
    private var relayMode = RelayControlMode.STANDALONE
    /** The sync runtime (docs/SYNC_P3_ANDROID_PLAN.md §5.6); null until part 1's data layer is installed. */
    @Volatile private var syncEngine: SyncEngine? = null
    /** Loops by hex (caps bit5): a hex with no library row runs as given. */
    private var txLoopHexOverride: String? = null
    private var txLoopLabelOverride: String? = null
    private var starlightHexOverride: String? = null
    private var starlightLabelOverride: String? = null
    private var recordSession = true
    private var autoEnabled = true
    private var lastAutoAt = 0L
    private var lastNotifyAt = 0L
    private var lastHeardUiAt = 0L
    private var booted = false
    private var starlightLoopEnabled = false
    private var starlightLoopPacketId = -1L
    private var starlightIntervalMs = 3000L
    private var starlightLoopRunnable: Runnable? = null
    private var txLoopEnabled = false
    private var txLoopPacketId = -1L
    private var txLoopIntervalMs = 3000L
    private var txLoopRunnable: Runnable? = null
    /** Goes up whenever the TX loop starts or stops, so a burst of an earlier run does not re-arm it. */
    private var txLoopGeneration = 0
    private var randomShowEnabled = false
    private var randomShowIntervalMs = 3000L
    private var randomShowLabel = ""
    private var lastShowHex = ""
    private var randomShowRunnable: Runnable? = null
    /** Goes up whenever the show starts, stops or is skipped: a burst of an older run does not re-arm it. */
    private var showGeneration = 0
    /** A show burst is queued or on air. */
    private var showJobPending = false
    private var pendingShowLabel = ""
    private var playlistEnabled = false
    private var playlistRunnable: Runnable? = null
    private var playlistGeneration = 0
    /** A playlist entry is queued (not yet on air) / on air. */
    private var playlistJobPending = false
    private var playlistJobStarted = false
    /** The position the playlist sends at its next tick, and the one it sent last. */
    private var playlistNextIndex = 0
    private var playlistIndex = -1
    private var playlistLabel = ""
    /** The time of the entry on air, and when it went to the radio (elapsedRealtime). */
    private var playlistGapPendingMs = 0
    private var playlistSentAt = 0L
    /** The last single packet the user sent, for RESEND LAST. */
    private var lastSentHex = ""
    private var lastSentLabel = ""
    private var keepAwakeEnabled = false
    private var keepAwakeHex = PacketBuilder.WAKEUP_PING
    /** A keep-awake slice is sitting in the radio queue; prevents stacking duplicates. */
    private var keepAwakeQueued = false
    /** Our own recent transmissions (this phone's bursts and tx_notice reports): echoes are not stored. */
    private val recentTx = com.magicmaker.android.core.RecentTx()
    /** Who asked for the burst now on air (main thread): local, relay, loop, show, auto, wake, replay. */
    @Volatile private var txSource = "local"
    private var screenOn = true
    private var userWantsScan = true
    private var txRunning = false
    private val txQueue = ArrayDeque<() -> Unit>()
    private var replaying = false
    private var replayCancel = false

    private val systemEventsReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    screenOn = false
                    if (booted && userWantsScan) restartScanWithScreenMode()
                }
                Intent.ACTION_SCREEN_ON -> {
                    screenOn = true
                    ensureWakeLockHeld()
                    if (booted && userWantsScan) restartScanWithScreenMode()
                }
                BluetoothAdapter.ACTION_STATE_CHANGED -> {
                    val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
                    when (state) {
                        BluetoothAdapter.STATE_ON -> {
                            if (!booted) boot() else {
                                restartRelay()
                                if (userWantsScan) restartScanWithScreenMode()
                                syncEngine?.bluetoothOn()
                            }
                        }
                        BluetoothAdapter.STATE_OFF -> {
                            syncEngine?.bluetoothOff()
                            publishState { it.copy(running = false, scanActive = false, status = "Turn on Bluetooth") }
                        }
                    }
                }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
        store = (application as MagicMakerApp).store
        loadPrefs()
        registerSystemEventsReceiver()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Every UI action routes an intent through here; a throw in any handler would crash the
        // whole app. Guard the dispatch so a bad command is logged and swallowed instead.
        return try {
            dispatchCommand(intent)
        } catch (t: Throwable) {
            CrashLog.record(t, "onStartCommand ${intent?.action}")
            START_STICKY
        }
    }

    private fun dispatchCommand(intent: Intent?): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                shutdown()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_TRANSMIT -> {
                if (!booted) boot()
                intent.getStringExtra(EXTRA_HEX)?.let { queueSend(it, label = intent.getStringExtra(EXTRA_LABEL).orEmpty()) }
                return START_STICKY
            }
            ACTION_RESEND_LAST -> {
                if (!booted) boot()
                resendLast()
                return START_STICKY
            }
            ACTION_SKIP_SHOW -> {
                if (!booted) boot()
                skipShow()
                return START_STICKY
            }
            ACTION_SET_SHOW_BUZZ -> {
                if (!booted) boot()
                store.saveShowBuzzEnabled(intent.getBooleanExtra(EXTRA_ENABLED, store.getShowBuzzEnabled()))
                return START_STICKY
            }
            ACTION_SET_SHOW_WHEN_EFFECT_ENDS -> {
                if (!booted) boot()
                store.saveShowWhenEffectEnds(intent.getBooleanExtra(EXTRA_ENABLED, store.getShowWhenEffectEnds()))
                return START_STICKY
            }
            ACTION_SET_LOOP_WHEN_EFFECT_ENDS -> {
                if (!booted) boot()
                store.saveLoopWhenEffectEnds(intent.getBooleanExtra(EXTRA_ENABLED, store.getLoopWhenEffectEnds()))
                // A running loop takes the new pace at once.
                if (txLoopEnabled) {
                    startTxLoop()
                    publishTxLoopState()
                }
                return START_STICKY
            }
            ACTION_SET_PLAYLIST -> {
                if (!booted) boot()
                setPlaylist(
                    intent.getBooleanExtra(EXTRA_PLAYLIST_ENABLED, false),
                    if (intent.hasExtra(EXTRA_PLAYLIST_START_AT)) intent.getIntExtra(EXTRA_PLAYLIST_START_AT, 0) else null,
                )
                return START_STICKY
            }
            ACTION_SET_PLAYLIST_LOOP -> {
                if (!booted) boot()
                store.savePlaylistLoop(intent.getBooleanExtra(EXTRA_ENABLED, store.getPlaylistLoop()))
                return START_STICKY
            }
            ACTION_STOP_ALL -> {
                if (!booted) boot()
                stopAllTx()
                return START_STICKY
            }
            ACTION_VIBRATE -> {
                if (!booted) boot()
                queueVibrate()
                return START_STICKY
            }
            ACTION_SET_RELAY -> {
                intent.getStringExtra(EXTRA_RELAY_MODE)?.let {
                    relayMode = runCatching { RelayControlMode.valueOf(it) }.getOrDefault(relayMode)
                    savePrefs()
                    if (!booted) boot() else restartRelay()
                }
                return START_STICKY
            }
            ACTION_SET_RECORDING -> {
                recordSession = intent.getBooleanExtra(EXTRA_RECORDING, recordSession)
                if (recordSession) {
                    val file = store.beginScanSession()
                    publishState {
                        it.copy(recordSessionActive = true, activeSessionName = file.name)
                    }
                } else {
                    val name = store.endScanSession()
                    publishState {
                        it.copy(recordSessionActive = false, activeSessionName = name ?: "")
                    }
                }
                return START_STICKY
            }
            ACTION_SET_AUTO -> {
                autoEnabled = intent.getBooleanExtra(EXTRA_AUTO, autoEnabled)
                savePrefs()
                publishState { it.copy(autoEnabled = autoEnabled) }
                gattServer?.refreshStatusCharacteristic()
                gattServer?.refreshCatalogBuffer()
                return START_STICKY
            }
            ACTION_CLEAR_LIVE -> {
                ServiceState.clearLive()
                return START_STICKY
            }
            ACTION_SET_SCAN -> {
                if (!booted) boot()
                userWantsScan = intent.getBooleanExtra(EXTRA_SCAN, true)
                savePrefs()
                if (userWantsScan) {
                    resumeScan()
                    ensureLoggingStarted() // always-on capture while scanning
                } else {
                    pauseScan()
                    stopLogging()
                }
                return START_STICKY
            }
            ACTION_REPLAY -> {
                if (!booted) boot()
                val path = intent.getStringExtra(EXTRA_REPLAY_PATH)
                if (path != null) {
                    startReplay(
                        path = path,
                        categories = intent.getStringExtra(EXTRA_REPLAY_CATEGORIES)
                            ?.split(",")?.filter { it.isNotEmpty() }?.toSet() ?: emptySet(),
                        address = intent.getStringExtra(EXTRA_REPLAY_ADDRESS).orEmpty(),
                        bandOnly = intent.getBooleanExtra(EXTRA_REPLAY_BAND_ONLY, false),
                    )
                }
                return START_STICKY
            }
            ACTION_REPLAY_STOP -> {
                replayCancel = true
                return START_STICKY
            }
            ACTION_SET_STARLIGHT_LOOP -> {
                if (!booted) boot()
                if (intent.hasExtra(EXTRA_STARLIGHT_ENABLED)) {
                    starlightLoopEnabled = intent.getBooleanExtra(EXTRA_STARLIGHT_ENABLED, false)
                }
                if (intent.hasExtra(EXTRA_STARLIGHT_PACKET_ID)) {
                    starlightLoopPacketId = intent.getLongExtra(EXTRA_STARLIGHT_PACKET_ID, starlightLoopPacketId)
                }
                if (intent.hasExtra(EXTRA_STARLIGHT_INTERVAL_MS)) {
                    starlightIntervalMs = intent.getLongExtra(EXTRA_STARLIGHT_INTERVAL_MS, starlightIntervalMs)
                        .coerceIn(500L, 60_000L)
                }
                savePrefs()
                if (starlightLoopEnabled) {
                    stopTxLoop()
                    stopRandomShow()
                    stopPlaylist()
                    startStarlightLoop()
                } else {
                    stopStarlightLoop()
                }
                publishStarlightState()
                publishRandomShowState()
                publishPlaylistState()
                return START_STICKY
            }
            ACTION_SET_TX_LOOP -> {
                if (!booted) boot()
                if (intent.hasExtra(EXTRA_TX_LOOP_ENABLED)) {
                    txLoopEnabled = intent.getBooleanExtra(EXTRA_TX_LOOP_ENABLED, false)
                }
                if (intent.hasExtra(EXTRA_TX_LOOP_PACKET_ID)) {
                    txLoopPacketId = intent.getLongExtra(EXTRA_TX_LOOP_PACKET_ID, txLoopPacketId)
                }
                if (intent.hasExtra(EXTRA_TX_LOOP_INTERVAL_MS)) {
                    txLoopIntervalMs = intent.getLongExtra(EXTRA_TX_LOOP_INTERVAL_MS, txLoopIntervalMs)
                        .coerceIn(500L, 60_000L)
                }
                savePrefs()
                if (txLoopEnabled) {
                    stopStarlightLoop()
                    stopRandomShow()
                    stopPlaylist()
                    startTxLoop()
                } else {
                    stopTxLoop()
                }
                publishTxLoopState()
                publishRandomShowState()
                publishPlaylistState()
                return START_STICKY
            }
            ACTION_SET_RANDOM_SHOW -> {
                if (!booted) boot()
                if (intent.hasExtra(EXTRA_RANDOM_SHOW_ENABLED)) {
                    randomShowEnabled = intent.getBooleanExtra(EXTRA_RANDOM_SHOW_ENABLED, false)
                }
                if (intent.hasExtra(EXTRA_RANDOM_SHOW_INTERVAL_MS)) {
                    randomShowIntervalMs = intent.getLongExtra(EXTRA_RANDOM_SHOW_INTERVAL_MS, randomShowIntervalMs)
                        .coerceIn(500L, 60_000L)
                }
                savePrefs()
                if (randomShowEnabled) {
                    stopStarlightLoop()
                    stopTxLoop()
                    stopPlaylist()
                    startRandomShow()
                } else {
                    stopRandomShow()
                }
                publishRandomShowState()
                publishPlaylistState()
                return START_STICKY
            }
            ACTION_SET_KEEP_AWAKE -> {
                if (!booted) boot()
                setKeepAwakeInternal(
                    intent.getBooleanExtra(EXTRA_KEEP_AWAKE_ENABLED, false),
                    intent.getStringExtra(EXTRA_KEEP_AWAKE_HEX),
                )
                return START_STICKY
            }
            ACTION_REFRESH_RELAY_CACHE -> {
                if (!booted) boot()
                gattServer?.refreshStatusCharacteristic()
                gattServer?.refreshCatalogBuffer()
                return START_STICKY
            }
            else -> boot()
        }
        return START_STICKY
    }

    private fun boot() {
        ensureWakeLockHeld()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification("Starting…"), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(NOTIFICATION_ID, notification("Starting…"))
        }

        val adapter = getSystemService(BluetoothManager::class.java)?.adapter
        if (adapter == null || !adapter.isEnabled) {
            publishState { it.copy(running = false, status = "Turn on Bluetooth") }
            return
        }

        if (booted) {
            if (userWantsScan && bleScanner?.isScanning != true) resumeScan()
            publishState {
                it.copy(
                    running = true,
                    scanActive = bleScanner?.isScanning == true,
                    status = if (screenOn) "Scanning" else "Scanning (screen off)",
                )
            }
            ensureWakeLockHeld()
            return
        }
        booted = true
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
            .putBoolean(PREF_SERVICE_STARTED, true)
            .apply()

        bleAdvertiser = BleAdvertiser(
            adapter.bluetoothLeAdvertiser,
            onStatus = { msg -> publishStatus(msg) },
            txPowerLevel = { store.getTxPowerLevel() },
            transmitFilter = { hex -> PacketFilters.forTransmit(hex, store.getStripCC03(), store.getWakeAllBands()) },
            // Every Disney burst this phone advertises, with the hex as sent and its planned length.
            onAir = { hex, durationMs -> recentTx.note(hex, SystemClock.elapsedRealtime(), durationMs.toLong(), txSource) },
        )
        transmitter = MagicTransmitter(
            bleAdvertiser!!,
            { store.getWakeupPreambleMs() },
            { store.getCommandBurstMs() },
            { store.getStarlightBurstMs() },
            { store.getTxInterleave() },
            sendFilter = { hex -> filterForSend(hex) },
        )
        startSyncEngine()
        bleScanner = BleScanner(
            onDisneyPacket = { hex, rssi, address -> onHeard(hex, rssi, address) },
            onScanFailed = { code -> restartScanDelayed(code) },
            onEsp32Heartbeat = { hb, address ->
                if (address.isNotEmpty()) esp32Address = address
                syncEngine?.onHubAdvert(address)
                mainHandler.post { onEsp32Heartbeat(hb) }
            },
            onRelayAdvert = { address, name, rssi, sync -> syncEngine?.hubSeen(address, name, rssi, sync) },
            hubDiscovery = { syncEngine?.wantsHubDiscovery() == true },
        )
        leScanner = adapter.bluetoothLeScanner
        scanCallback = bleScanner!!.buildCallback()
        if (userWantsScan) startScan() else publishState { it.copy(scanActive = false) }
        runCatching { restartRelay() }.onFailure { publishStatus("Relay error: ${it.message ?: "unknown"}") }

        publishState {
            it.copy(
                running = true,
                status = "Scanning",
                scanActive = true,
                relayMode = relayMode,
                autoEnabled = autoEnabled,
                recordSessionActive = recordSession,
                activeSessionName = store.scanSessions.firstOrNull()?.name ?: it.activeSessionName,
                starlightLoopEnabled = starlightLoopEnabled,
                starlightLoopPacketId = starlightLoopPacketId,
                starlightIntervalMs = starlightIntervalMs,
                starlightLoopLabel = starlightLoopLabel(),
                txLoopEnabled = txLoopEnabled,
                txLoopPacketId = txLoopPacketId,
                txLoopIntervalMs = txLoopIntervalMs,
                txLoopLabel = txLoopLabel(),
                randomShowEnabled = randomShowEnabled,
                randomShowIntervalMs = randomShowIntervalMs,
                lastSentHex = lastSentHex,
                lastSentLabel = lastSentLabel,
                wakeupPreambleMs = store.getWakeupPreambleMs(),
                commandBurstMs = store.getCommandBurstMs(),
                starlightBurstMs = store.getStarlightBurstMs(),
            )
        }
        store.publishTxPrefs()
        if (userWantsScan) ensureLoggingStarted()
        startLocationUpdates()
        if (starlightLoopEnabled) startStarlightLoop()
        if (txLoopEnabled) startTxLoop()
        if (randomShowEnabled) startRandomShow()
    }

    /** Start the sync runtime once (boot); it runs until shutdown. */
    private fun startSyncEngine() {
        if (syncEngine != null) return
        val data = SyncPorts.data ?: return
        syncEngine = runCatching {
            SyncEngine(applicationContext, data) { txRunning }.also { eng ->
                eng.onGroupTag = { _ -> mainHandler.post { gattServer?.refreshAdvertising() } }
                eng.onStatusChanged = { mainHandler.post { refreshNotification() } }
                eng.start()
            }
        }.onFailure { CrashLog.record(it, "SyncEngine start") }.getOrNull()
    }

    private fun refreshNotification() {
        val now = System.currentTimeMillis()
        if (now - lastNotifyAt < 800) {
            mainHandler.postDelayed({ refreshNotification() }, 850)
            return
        }
        lastNotifyAt = now
        getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, notification(ServiceState.state.value.status))
    }

    private fun txLoopHex(): String? {
        txLoopHexOverride?.let { return it }
        if (txLoopPacketId < 0) return null
        return store.findTransmitPacket(txLoopPacketId)?.hex?.let { HexUtils.canonicalHex(it) }
    }

    private fun txLoopLabel(): String {
        txLoopHexOverride?.let { return txLoopLabelOverride ?: it }
        if (txLoopPacketId < 0) return "none"
        return store.findTransmitPacket(txLoopPacketId)?.label ?: "unknown"
    }

    private fun starlightLoopHex(): String? {
        starlightHexOverride?.let { return it }
        if (starlightLoopPacketId < 0) return null
        return store.findLearnedStarlight(starlightLoopPacketId)?.hex?.let { HexUtils.canonicalHex(it) }
    }

    private fun starlightLoopLabel(): String {
        starlightHexOverride?.let { return starlightLabelOverride ?: it }
        if (starlightLoopPacketId < 0) return "none"
        return store.findLearnedStarlight(starlightLoopPacketId)?.label ?: "unknown"
    }

    /** Stamp each captured packet with the latest fix so packets can be mapped. */
    private fun startLocationUpdates() {
        if (checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) return
        val lm = locationManager
            ?: (getSystemService(Context.LOCATION_SERVICE) as? LocationManager)?.also { locationManager = it }
            ?: return
        runCatching {
            lastLocation = lm.getLastKnownLocation(LocationManager.GPS_PROVIDER)
                ?: lm.getLastKnownLocation(LocationManager.NETWORK_PROVIDER)
        }
        runCatching { lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 2000L, 0f, locationListener) }
        runCatching { lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 2000L, 0f, locationListener) }
    }

    private fun stopLocationUpdates() {
        runCatching { locationManager?.removeUpdates(locationListener) }
    }

    /** Always-on capture: ensure a log session is open while scanning. */
    private fun ensureLoggingStarted() {
        recordSession = true
        if (!store.sessionActive) {
            val file = store.beginScanSession()
            publishState { it.copy(recordSessionActive = true, activeSessionName = file.name) }
        } else {
            publishState { it.copy(recordSessionActive = true) }
        }
    }

    private fun stopLogging() {
        val name = store.endScanSession()
        publishState { it.copy(recordSessionActive = false, activeSessionName = name ?: "") }
    }

    // ---- Replay -------------------------------------------------------------

    private fun startReplay(path: String, categories: Set<String>, address: String, bandOnly: Boolean) {
        if (replaying) return
        executor.execute {
            val filtered = store.readLog(path)
                .filter { p ->
                    (categories.isEmpty() || p.category in categories) &&
                        (address.isEmpty() || p.sourceAddress.equals(address, ignoreCase = true)) &&
                        (!bandOnly || p.isBand)
                }
                .sortedBy { it.timestampMs }
            if (filtered.isEmpty()) {
                publishStatus("Replay: no matching packets")
                return@execute
            }
            val steps = ArrayList<Pair<String, Long>>(filtered.size)
            for (i in filtered.indices) {
                val hex = HexUtils.canonicalHex(filtered[i].hex)
                if (hex.isEmpty()) continue
                val gap = if (i < filtered.lastIndex) {
                    filtered[i + 1].timestampMs - filtered[i].timestampMs
                } else {
                    REPLAY_TAIL_MS
                }
                steps.add(hex to gap.coerceIn(REPLAY_MIN_STEP_MS, REPLAY_MAX_STEP_MS))
            }
            if (steps.isEmpty()) {
                publishStatus("Replay: nothing to send")
                return@execute
            }
            replaying = true
            replayCancel = false
            mainHandler.post {
                // The scan stays paused for a local replay: its bursts go straight to the advertiser,
                // not through the radio queue, so an auto-response to a heard packet would collide
                // with them and shift the replay's timing. One stop and one start per replay.
                pauseScanNow()
                pauseGattForManufacturerTx()
                publishState {
                    it.copy(
                        replayActive = true,
                        replayTotal = steps.size,
                        replayProgress = 0,
                        replayLabel = path.substringAfterLast('/'),
                        status = "Replaying",
                    )
                }
                runReplayStep(steps, 0)
            }
        }
    }

    /**
     * The once-per-send rewrite (strip/widen CC03, then the RE-FIRE EVERY SEND guard rotation).
     * Call it once per user send: every call takes the next marker. BleAdvertiser's own
     * transmitFilter runs per burst (many times in an interleaved send), so it stays the pure
     * forTransmit, which leaves an already-filtered packet unchanged.
     */
    private fun filterForSend(hex: String): String =
        PacketFilters.forSending(
            HexUtils.canonicalHex(hex), store.getStripCC03(), store.getWakeAllBands(), store.getRefireEverySend(),
        )

    private fun runReplayStep(steps: List<Pair<String, Long>>, index: Int) {
        if (replayCancel || index >= steps.size) {
            finishReplay()
            return
        }
        publishState { it.copy(replayProgress = index + 1) }
        val (hex, durationMs) = steps[index]
        val adv = bleAdvertiser
        if (adv == null) {
            finishReplay()
            return
        }
        txSource = "replay"
        adv.burst(hex, durationMs.toInt()) {
            runReplayStep(steps, index + 1)
        }
    }

    private fun finishReplay() {
        if (!replaying) return
        replaying = false
        bleAdvertiser?.stopAll()
        resumeGattAfterManufacturerTx()
        publishState { it.copy(replayActive = false, status = if (scanActiveNow()) "Scanning" else "Idle") }
        if (userWantsScan) scheduleResumeScan()
    }

    private fun scanActiveNow(): Boolean = userWantsScan

    private fun pauseGattForManufacturerTx() {
        gattServer?.pauseConnectableAdvertising()
    }

    private fun resumeGattAfterManufacturerTx() {
        gattServer?.resumeConnectableAdvertising()
    }

    private fun enqueueRadioWork(preempt: Boolean = false, work: () -> Unit) {
        mainHandler.post {
            if (preempt) {
                // A new manual command supersedes anything pending/in-flight: drop the queued
                // backlog and signal the running transmission to abort at its next slice.
                txQueue.clear()
                keepAwakeQueued = false
                transmitter?.cancel()
            }
            txQueue.addLast(work)
            drainRadioQueue()
        }
    }

    private fun drainRadioQueue() {
        if (txRunning || txQueue.isEmpty()) return
        txRunning = true
        transmitter?.clearCancel()
        txQueue.removeFirst()()
    }

    private fun finishRadioWork() {
        txRunning = false
        drainRadioQueue()
    }

    /**
     * Run one manufacturer burst. We deliberately do NOT stop the BLE scan around a transmit:
     * every stop/start counts toward Android's scan-start quota (~5 per 30s) and a transmit-heavy
     * toy trips SCAN_FAILED_SCANNING_TOO_FREQUENTLY, which blocks scanning for ~30s — that's the
     * "scanning stops after I transmit" bug. Android multiplexes advertise + scan on one radio, and
     * the advertiser already busy-waits/retries for contention, so we advertise concurrently and
     * leave the scan running. Only the connectable GATT relay ADV (a true advertise conflict) is
     * paused for the burst.
     */
    private fun runManufacturerTx(
        status: String,
        onCompleteStatus: String,
        send: (onDone: () -> Unit) -> Unit,
        afterComplete: (() -> Unit)? = null,
        preempt: Boolean = false,
        source: String = "local",
    ) {
        enqueueRadioWork(preempt) {
            txSource = source
            pauseGattForManufacturerTx()
            publishStatus(status)
            // Small settle so the connectable GATT ADV slot frees before the manufacturer burst.
            mainHandler.postDelayed({
                send {
                    resumeGattAfterManufacturerTx()
                    publishStatus(onCompleteStatus)
                    // Scan was never stopped; make sure it's alive (no-op if already running)
                    // without churning startScan — only restarts if the radio actually dropped it.
                    ensureScanning()
                    afterComplete?.invoke()
                    finishRadioWork()
                }
            }, TransmitTiming.RADIO_SETTLE_MS)
        }
    }

    /** Restart the scan only if it isn't currently running — avoids the startScan throttle. */
    private fun ensureScanning() {
        if (userWantsScan && bleScanner?.isScanning != true) startScanNow()
    }

    // ---- Keep-awake ------------------------------------------------------------------------

    private fun setKeepAwakeInternal(enabled: Boolean, hex: String?) {
        mainHandler.post {
            hex?.let { HexUtils.canonicalHex(it) }?.takeIf { it.length >= 8 }?.let { keepAwakeHex = it }
            if (enabled == keepAwakeEnabled) {
                publishKeepAwakeState()
                return@post
            }
            keepAwakeEnabled = enabled
            if (enabled) {
                // One transmit loop at a time — the others would fight it for the radio.
                stopRandomShow(); publishRandomShowState()
                stopPlaylist(); publishPlaylistState()
                stopTxLoop()
                stopStarlightLoop()
                // The scan keeps running, as it does around every other transmit: the pings go
                // out through the same advertiser, and stopping and starting the scan is what
                // costs scan-start quota. Echoes of the pings are dropped by recentTx.
                pauseGattForManufacturerTx()
                scheduleKeepAwake()
            } else {
                // The slice in flight finishes on its own and does not re-arm.
                keepAwakeQueued = false
                resumeGattAfterManufacturerTx()
                ensureScanning()
            }
            publishKeepAwakeState()
        }
    }

    private fun scheduleKeepAwake() {
        if (!keepAwakeEnabled || keepAwakeQueued) return
        keepAwakeQueued = true
        enqueueRadioWork {
            keepAwakeQueued = false
            val adv = bleAdvertiser
            if (!keepAwakeEnabled || adv == null) {
                finishRadioWork()
                return@enqueueRadioWork
            }
            txSource = "wake"
            adv.burst(keepAwakeHex, KEEP_AWAKE_SLICE_MS) {
                finishRadioWork()
                scheduleKeepAwake()
            }
        }
    }

    private fun publishKeepAwakeState() {
        publishState {
            it.copy(
                keepAwakeActive = keepAwakeEnabled,
                keepAwakeHex = keepAwakeHex,
                status = if (keepAwakeEnabled) "Keeping band awake" else it.status,
            )
        }
    }

    /**
     * A single send. `label` names the packet for the ON AIR bar; a send asked for on this phone
     * (`source` "local") is remembered as the last one sent (RESEND LAST).
     */
    private fun queueSend(hex: String, source: String = "local", label: String = "") {
        val txHex = HexUtils.canonicalHex(hex)
        val starlight = HexUtils.isStarlightPacket(txHex)
        if (starlight) {
            val idx = MagicClassifier.starlightLearnColorIndex(txHex)
                ?: MagicClassifier.starlightColorIndex(txHex)
            publishState { it.copy(wandDisplayColorIndex = idx) }
        }
        val manual = source == "local" && txHex.isNotEmpty()
        if (manual) {
            lastSentHex = txHex
            lastSentLabel = label
            val now = System.currentTimeMillis()
            publishState {
                it.copy(
                    lastSentHex = txHex, lastSentLabel = label, lastSentAtMs = now,
                    transmitting = true, sendFailed = false,
                )
            }
        }
        val doneStatus = when {
            txLoopEnabled -> "TX loop"
            randomShowEnabled -> "Random show"
            playlistEnabled -> "Playlist"
            starlight && starlightLoopEnabled -> "Wand loop"
            else -> "Scanning"
        }
        runManufacturerTx(
            status = if (starlight) "Wand TX…" else "TX…",
            onCompleteStatus = if (keepAwakeEnabled) "Keeping band awake" else doneStatus,
            send = { onDone ->
                val adv = bleAdvertiser
                if (manual) {
                    // What goes on air cannot be advertised, or there is no radio: it is not sent.
                    val failed = (adv == null && transmitter == null) ||
                        (!starlight && HexUtils.legacyAdvertiseRejectReason(
                            PacketFilters.forTransmit(txHex, store.getStripCC03(), store.getWakeAllBands()),
                        ) != null)
                    if (failed) publishState { it.copy(sendFailed = true) }
                }
                noteOnAir(txHex)
                if (keepAwakeEnabled && !starlight && adv != null) {
                    // The band is already awake: the packet alone, for the full command interval.
                    adv.burst(if (starlight) txHex else filterForSend(txHex), store.getCommandBurstMs(), onDone)
                } else if (transmitter != null) transmitter?.send(txHex, onDone) else onDone()
            },
            afterComplete = {
                if (manual) publishState { if (it.lastSentHex == txHex) it.copy(transmitting = false) else it }
                // The preempt below may have dropped a queued show burst — put the show back
                // on the clock so a manual send never silently kills the loop.
                if (randomShowEnabled) {
                    showJobPending = false
                    scheduleRandomShowBurst(immediate = false)
                }
                // The playlist too: its next entry follows one entry time after this send.
                if (playlistEnabled) {
                    if (playlistJobPending && !playlistJobStarted) {
                        // Never sent (this send cleared the queue): it is that entry's turn again.
                        playlistJobPending = false
                        playlistNextIndex = maxOf(0, playlistIndex)
                    }
                    if (!playlistJobPending) schedulePlaylistBurst(playlistGapPendingMs.toLong())
                }
                if (keepAwakeEnabled) scheduleKeepAwake()
            },
            // A tap supersedes whatever is in flight or queued, so it goes out right away.
            preempt = true,
            source = source,
        )
    }

    /** Sends the last single packet again (the ON AIR bar's AGAIN). False when there is none yet. */
    private fun resendLast(): Boolean {
        val hex = lastSentHex
        if (hex.isEmpty()) return false
        queueSend(hex, label = lastSentLabel)
        return true
    }

    /** `hex` goes on air now: what the status and the ON AIR bar name, and when its effect ends. */
    private fun noteOnAir(hex: String) {
        val canonical = HexUtils.canonicalHex(hex)
        val length = TxPacing.effectLengthMs(canonical)
        val endsAt = if (length > 0) System.currentTimeMillis() + length else 0L
        ServiceState.update { it.copy(lastTransmitHex = canonical, onAirHex = canonical, onAirEndsAtMs = endsAt) }
    }

    /**
     * STOP: the loops, the show, the playlist and the replay stop and the queue is emptied. A
     * packet already on air still finishes its burst. iOS TxEngine.stopAll.
     */
    private fun stopAllTx() {
        stopTxLoop()
        stopStarlightLoop()
        stopRandomShow()
        stopPlaylist()
        savePrefs()
        if (replaying) replayCancel = true
        txQueue.clear()
        keepAwakeQueued = false
        transmitter?.cancel()
        publishTxLoopState()
        publishStarlightState()
        publishRandomShowState()
        publishPlaylistState()
        ServiceState.update { if (it.transmitting) it.copy(transmitting = false) else it }
        if (keepAwakeEnabled) scheduleKeepAwake()
        if (!txRunning) publishStatus(if (keepAwakeEnabled) "Keeping band awake" else if (scanActiveNow()) "Scanning" else "Idle")
    }

    /**
     * One step of a replay driven over the relay: the logged packet alone for exactly its logged
     * gap, as [runReplayStep] sends it — no wake preamble and no stored burst timing. Steps queue
     * in order (no preempt) so none of the log is skipped.
     */
    private fun queueRawBurst(hex: String, durationMs: Int) {
        val txHex = HexUtils.canonicalHex(hex)
        val ms = durationMs.coerceIn(REPLAY_MIN_STEP_MS.toInt(), REPLAY_MAX_STEP_MS.toInt())
        runManufacturerTx(
            status = "Replaying",
            onCompleteStatus = if (keepAwakeEnabled) "Keeping band awake" else if (scanActiveNow()) "Scanning" else "Idle",
            send = { onDone ->
                val adv = bleAdvertiser
                if (adv != null && txHex.isNotEmpty()) adv.burst(txHex, ms, onDone) else onDone()
            },
            source = "replay",
        )
    }

    private fun queueVibrate() {
        runManufacturerTx(
            status = "Vibrate…",
            onCompleteStatus = "Scanning",
            send = { onDone ->
                if (transmitter != null) transmitter?.vibrateBand(onDone) else onDone()
            },
        )
    }

    private fun startStarlightLoop() {
        stopStarlightLoopSchedule()
        starlightLoopEnabled = true
        scheduleStarlightBurst(immediate = true)
    }

    private fun stopStarlightLoop() {
        starlightLoopEnabled = false
        stopStarlightLoopSchedule()
    }

    private fun stopStarlightLoopSchedule() {
        starlightLoopRunnable?.let { mainHandler.removeCallbacks(it) }
        starlightLoopRunnable = null
    }

    private fun scheduleStarlightBurst(immediate: Boolean) {
        stopStarlightLoopSchedule()
        val task = Runnable {
            if (!starlightLoopEnabled || !booted) return@Runnable
            val hex = starlightLoopHex()
            if (hex == null) {
                publishStatus("Wand: pick a learned color")
                stopStarlightLoop()
                publishStarlightState()
                return@Runnable
            }
            runManufacturerTx(
                status = "Wand loop…",
                onCompleteStatus = "Wand loop",
                send = { onDone ->
                    noteOnAir(hex)
                    if (transmitter != null) transmitter?.send(hex, onDone) else onDone()
                },
                afterComplete = {
                    publishStarlightState()
                    if (starlightLoopEnabled) {
                        starlightLoopRunnable = Runnable { scheduleStarlightBurst(immediate = true) }
                        mainHandler.postDelayed(starlightLoopRunnable!!, starlightIntervalMs)
                    }
                },
                source = "loop",
            )
        }
        starlightLoopRunnable = task
        if (immediate) mainHandler.post(task) else mainHandler.postDelayed(task, starlightIntervalMs)
    }

    private fun publishStarlightState() {
        publishState {
            it.copy(
                starlightLoopEnabled = starlightLoopEnabled,
                starlightLoopPacketId = starlightLoopPacketId,
                starlightIntervalMs = starlightIntervalMs,
                starlightLoopLabel = starlightLoopLabel(),
            )
        }
    }

    private fun startTxLoop() {
        stopTxLoopSchedule()
        txLoopEnabled = true
        txLoopGeneration += 1
        scheduleTxBurst(immediate = true)
    }

    private fun stopTxLoop() {
        txLoopEnabled = false
        txLoopGeneration += 1
        stopTxLoopSchedule()
    }

    private fun stopTxLoopSchedule() {
        txLoopRunnable?.let { mainHandler.removeCallbacks(it) }
        txLoopRunnable = null
    }

    private fun scheduleTxBurst(immediate: Boolean) {
        stopTxLoopSchedule()
        val generation = txLoopGeneration
        val task = Runnable {
            if (!txLoopEnabled || !booted || generation != txLoopGeneration) return@Runnable
            val hex = txLoopHex()
            if (hex == null) {
                publishStatus("TX loop: pick a library row")
                stopTxLoop()
                publishTxLoopState()
                return@Runnable
            }
            runManufacturerTx(
                status = "TX loop…",
                onCompleteStatus = "TX loop",
                send = { onDone ->
                    noteOnAir(hex)
                    if (transmitter != null) transmitter?.send(hex, onDone) else onDone()
                },
                afterComplete = {
                    publishTxLoopState()
                    // A burst of an earlier run (the loop was restarted meanwhile) does not re-arm it.
                    if (txLoopEnabled && generation == txLoopGeneration) {
                        txLoopRunnable = Runnable { scheduleTxBurst(immediate = true) }
                        mainHandler.postDelayed(txLoopRunnable!!, txLoopGapMs())
                    }
                },
                source = "loop",
            )
        }
        txLoopRunnable = task
        if (immediate) mainHandler.post(task) else mainHandler.postDelayed(task, txLoopGapMs())
    }

    private fun publishTxLoopState() {
        publishState {
            it.copy(
                txLoopEnabled = txLoopEnabled,
                txLoopPacketId = txLoopPacketId,
                txLoopIntervalMs = txLoopIntervalMs,
                txLoopLabel = txLoopLabel(),
            )
        }
    }

    /** The gap between loop sends: the slider's interval, or the effect's own length. */
    private fun txLoopGapMs(): Long =
        TxPacing.gapMs(store.getLoopWhenEffectEnds(), txLoopHex(), txLoopIntervalMs.toInt()).toLong()

    /** The gap before the show's next effect. */
    private fun showGapMs(): Long =
        TxPacing.gapMs(store.getShowWhenEffectEnds(), lastShowHex, randomShowIntervalMs.toInt()).toLong()

    private fun startRandomShow() {
        stopRandomShowSchedule()
        randomShowEnabled = true
        showGeneration += 1
        showJobPending = false
        scheduleRandomShowBurst(immediate = true)
    }

    private fun stopRandomShow() {
        randomShowEnabled = false
        showGeneration += 1
        showJobPending = false
        stopRandomShowSchedule()
    }

    private fun stopRandomShowSchedule() {
        randomShowRunnable?.let { mainHandler.removeCallbacks(it) }
        randomShowRunnable = null
    }

    /**
     * Makes the show's next effect, keeps it in the history and publishes it as the current one
     * (randomShowLabel / randomShowHex). Mostly newly generated effects (BandShowGenerator, within
     * TUNE THE SHOW); now and then one of the classic steps, which only join in when nothing is
     * ruled out. iOS TxEngine.nextShowStep.
     */
    private fun nextShowStep(): BandShowGenerator.Made {
        val made = TxPacing.nextShowStep(BandShowOptions.load(), store.getShowBuzzEnabled())
        lastShowHex = made.hex
        store.addShowHistory(made.label, made.hex)
        randomShowLabel = made.label
        ServiceState.update { it.copy(randomShowLabel = made.label, randomShowHex = made.hex) }
        return made
    }

    /**
     * SKIP: a newly generated effect goes out now. While the show runs, its clock starts again
     * from this effect (the one waiting is dropped); while it is stopped, one effect is made,
     * kept in the history and sent once, and the show stays stopped. iOS TxEngine.skipShow.
     */
    private fun skipShow() {
        if (randomShowEnabled) {
            startRandomShow()
            return
        }
        val made = nextShowStep()
        queueSend(made.hex, label = made.label)
    }

    /** Random light show: a fresh surprise packet every burst, until stopped. */
    private fun scheduleRandomShowBurst(immediate: Boolean) {
        stopRandomShowSchedule()
        val generation = showGeneration
        val task = Runnable { randomShowTick(generation) }
        randomShowRunnable = task
        if (immediate) mainHandler.post(task) else mainHandler.postDelayed(task, showGapMs())
    }

    private fun randomShowTick(generation: Int) {
        if (!randomShowEnabled || !booted || generation != showGeneration) return
        if (showJobPending) return
        val made = nextShowStep()
        val label = made.label
        val hex = made.hex
        pendingShowLabel = label
        showJobPending = true
        runManufacturerTx(
            status = "$label…",
            onCompleteStatus = "Random show",
            send = { onDone ->
                if (generation == showGeneration) noteOnAir(hex)
                if (transmitter != null && generation == showGeneration) transmitter?.send(hex, onDone) else onDone()
            },
            afterComplete = {
                // A burst of an earlier run (the show was stopped, restarted or skipped) does not re-arm it.
                if (generation == showGeneration) {
                    showJobPending = false
                    randomShowLabel = pendingShowLabel
                    publishRandomShowState()
                    if (randomShowEnabled) scheduleRandomShowBurst(immediate = false)
                }
            },
            source = "show",
        )
    }

    private fun publishRandomShowState() {
        publishState {
            it.copy(
                randomShowEnabled = randomShowEnabled,
                randomShowIntervalMs = randomShowIntervalMs,
                randomShowLabel = randomShowLabel,
                randomShowHex = lastShowHex,
            )
        }
    }

    // ---- Show playlist (iOS TxEngine "Show playlist") ---------------------------------------

    /**
     * Starts the playlist (from `startAt`, else from its first entry) or stops it. Only one of
     * the TX loop, the wand loop, the random show and the playlist runs at a time.
     */
    private fun setPlaylist(enabled: Boolean, startAt: Int?) {
        if (enabled) {
            if (store.playlist().isEmpty()) {
                stopPlaylist()
                publishPlaylistState()
                publishStatus("Playlist is empty")
                return
            }
            stopStarlightLoop()
            stopTxLoop()
            stopRandomShow()
            startPlaylist(startAt ?: 0)
        } else {
            stopPlaylist()
        }
        savePrefs()
        publishStarlightState()
        publishTxLoopState()
        publishRandomShowState()
        publishPlaylistState()
    }

    private fun startPlaylist(index: Int) {
        stopPlaylistSchedule()
        playlistEnabled = true
        playlistNextIndex = maxOf(0, index)
        playlistGapPendingMs = 0
        playlistGeneration += 1
        playlistJobPending = false
        playlistJobStarted = false
        schedulePlaylistBurst(0L)
    }

    private fun stopPlaylist() {
        playlistEnabled = false
        playlistIndex = -1
        playlistGeneration += 1
        playlistJobPending = false
        playlistJobStarted = false
        stopPlaylistSchedule()
    }

    private fun stopPlaylistSchedule() {
        playlistRunnable?.let { mainHandler.removeCallbacks(it) }
        playlistRunnable = null
    }

    private fun schedulePlaylistBurst(delayMs: Long) {
        stopPlaylistSchedule()
        val generation = playlistGeneration
        val task = Runnable { playlistTick(generation) }
        playlistRunnable = task
        if (delayMs <= 0L) mainHandler.post(task) else mainHandler.postDelayed(task, delayMs)
    }

    private fun playlistTick(generation: Int) {
        if (!playlistEnabled || !booted || generation != playlistGeneration) return
        if (playlistJobPending) return
        // Read again every time, so entries added, moved or removed while it plays count.
        val list = store.playlist()
        val index = when (val step = TxPacing.playlistStep(playlistNextIndex, list.size, store.getPlaylistLoop())) {
            is TxPacing.PlaylistStep.Stop -> {
                stopPlaylist()
                publishPlaylistState()
                publishStatus(step.status)
                return
            }
            is TxPacing.PlaylistStep.Play -> step.index
        }
        val entry = list[index]
        val hex = entry.hex
        val label = entry.label
        playlistNextIndex = index + 1
        playlistIndex = index
        playlistLabel = label
        playlistGapPendingMs = TxPacing.playlistGapMs(entry)
        playlistSentAt = SystemClock.elapsedRealtime()
        playlistJobPending = true
        playlistJobStarted = false
        publishPlaylistState()
        runManufacturerTx(
            status = "Playlist ${index + 1}/${list.size}: $label…",
            onCompleteStatus = "Playlist",
            send = { onDone ->
                if (generation == playlistGeneration) {
                    playlistJobStarted = true
                    // The entry's time counts from here, when it goes to the radio.
                    playlistSentAt = SystemClock.elapsedRealtime()
                    noteOnAir(hex)
                    val endsAt = System.currentTimeMillis() + playlistGapPendingMs
                    ServiceState.update { it.copy(onAirEndsAtMs = endsAt) }
                    if (transmitter != null) transmitter?.send(hex, onDone) else onDone()
                } else onDone()
            },
            afterComplete = { playlistJobEnded(generation) },
            source = "playlist",
        )
    }

    /** An entry's burst finished: the next entry goes out when this one's time, counted from its send, is up. */
    private fun playlistJobEnded(generation: Int) {
        if (generation != playlistGeneration) return
        playlistJobPending = false
        playlistJobStarted = false
        if (playlistEnabled) {
            val elapsed = (SystemClock.elapsedRealtime() - playlistSentAt).coerceIn(0L, 3_600_000L)
            schedulePlaylistBurst(maxOf(0L, playlistGapPendingMs - elapsed))
        }
    }

    private fun publishPlaylistState() {
        val count = store.playlist().size
        val loop = store.getPlaylistLoop()
        publishState {
            it.copy(
                playlistEnabled = playlistEnabled,
                playlistIndex = playlistIndex,
                playlistLabel = playlistLabel,
                playlistLoop = loop,
                playlistCount = count,
            )
        }
    }

    /**
     * Relay status plus the settings that live in the store rather than in [ServiceState]. The
     * settings go first so they are still inside the part a truncated BLE read delivers.
     */
    private fun relayStatusJson(): org.json.JSONObject {
        val out = org.json.JSONObject()
            .put("txPowerLevel", store.getTxPowerLevel())
            .put("txInterleave", store.getTxInterleave())
            .put("showControlOnly", store.getShowControlOnly())
        val status = ServiceState.statusJson()
        for (key in status.keys()) out.put(key, status.get(key))
        // nowMs and recentTx (our own transmissions, by age) let the iPhone drop the echoes of
        // packets this phone sent by itself. RelayStatusLayout orders the fields so both arrive
        // inside the 512 bytes one GATT value carries.
        val fields = ArrayList<Pair<String, Any>>()
        for (key in out.keys()) fields.add(key to out.get(key))
        return RelayStatusLayout.toJson(
            RelayStatusLayout.layout(fields, System.currentTimeMillis(), recentTx.snapshot(SystemClock.elapsedRealtime())),
        )
    }

    private fun publishTimingState() {
        publishState {
            it.copy(
                wakeupPreambleMs = store.getWakeupPreambleMs(),
                commandBurstMs = store.getCommandBurstMs(),
                starlightBurstMs = store.getStarlightBurstMs(),
            )
        }
    }

    // ---- ESP32 battery heartbeat (top bar) ---------------------------------------------------
    private var esp32HeartbeatAt = 0L
    /** Our own ESP32 transmitter's address, learned from its heartbeat adverts (firmware 1.4+).
     *  Its Disney packets come from the same address: they are our own transmissions (the wand
     *  loop, keep-awake, the iPhone's sends), so they are never recorded or auto-answered. */
    @Volatile private var esp32Address = ""
    private val esp32HeartbeatStale = Runnable {
        if (System.currentTimeMillis() - esp32HeartbeatAt >= ESP32_HEARTBEAT_STALE_MS - 50) {
            ServiceState.update { it.copy(esp32Battery = null) }
        }
    }

    /** Main thread. Adverts arrive many times a second; the UI only changes on new values. */
    private fun onEsp32Heartbeat(hb: com.magicmaker.android.ble.Esp32Heartbeat) {
        esp32HeartbeatAt = System.currentTimeMillis()
        if (ServiceState.state.value.esp32Battery != hb) ServiceState.update { it.copy(esp32Battery = hb) }
        mainHandler.removeCallbacks(esp32HeartbeatStale)
        mainHandler.postDelayed(esp32HeartbeatStale, ESP32_HEARTBEAT_STALE_MS)
    }

    private fun onHeard(hex: String, rssi: Int, address: String = "") {
        // Guard the whole pipeline: a throw here would otherwise kill the single executor
        // thread, crashing the app AND silently stopping all further packet reception.
        val heardAtMs = SystemClock.elapsedRealtime()
        executor.execute {
            runCatching { handleHeard(hex, rssi, address, heardAtMs) }
                .onFailure { CrashLog.record(it, "onHeard") }
        }
    }

    private fun handleHeard(hex: String, rssi: Int, address: String, heardAtMs: Long = SystemClock.elapsedRealtime()) {
        val loc = lastLocation
        val classified = runCatching { MagicClassifier.classify(HexUtils.canonicalHex(hex)) }.getOrNull()
        // Show-control filter: drop MagicBand/device noise + stationary beacon families (no live
        // entry, no record) unless the user turned the filter off to hunt raw. Uses the strict
        // show-control test, not merely "classifies", so EA/EF/E4 beacons (which classify as
        // decorative 'animations' but never drive a band) don't clutter the library.
        if (store.getShowControlOnly() && !MagicClassifier.isShowControl(hex)) {
            // Hidden from the live feed and the library by the filter, but every 0x0183 packet is
            // still written to the capture log while recording — the filter only changes what is
            // shown, never what is captured. Throw-prone (disk/IO), so it never starves the scanner.
            if (recordSession) {
                runCatching {
                    store.logHeardPacketOnly(
                        hex, rssi, address,
                        lat = loc?.latitude ?: Double.NaN,
                        lng = loc?.longitude ?: Double.NaN,
                        accuracy = loc?.accuracy ?: -1f,
                    )
                }.onFailure { CrashLog.record(it, "logHeardPacketOnly") }
            }
            ServiceState.update { it.copy(packetsHeard = it.packetsHeard + 1) }
            return
        }
        // Our own ESP32 sending (its wand loop, keep-awake or the iPhone's sends through it): shown
        // in the live feed, but never recorded, never auto-answered. Answering it fought the
        // iPhone's own sends on the band and made the ESP32 feel laggy with the wand loop on.
        val hubMac = syncEngine?.hubAddress()
        val ownEsp32 = (esp32Address.isNotEmpty() && address.equals(esp32Address, ignoreCase = true)) ||
            (hubMac != null && address.equals(hubMac, ignoreCase = true))
        if (ownEsp32) {
            syncEngine?.onHubAir(address)
            ServiceState.appendLive(hex, (classified?.label ?: "?") + " (ESP32)", rssi, "Heard", address, false)
            ServiceState.update { it.copy(packetsHeard = it.packetsHeard + 1) }
            return
        }
        // The echo of a packet one of our devices is transmitting right now (this phone, or the
        // ESP32 / iPhone as reported by tx_notice), whatever address it came from: the same
        // treatment. This covers an ESP32 whose address is not known yet.
        val ownSource = recentTx.sourceOf(hex, heardAtMs)
        if (ownSource != null) {
            ServiceState.appendLive(hex, (classified?.label ?: "?") + " (OWN TX)", rssi, "Own TX · $ownSource", address, false)
            ServiceState.update { it.copy(packetsHeard = it.packetsHeard + 1) }
            return
        }
        val isBand = runCatching { store.isBandAddress(address) }.getOrDefault(false)
        val now = System.currentTimeMillis()

        // Update the visible scan feed FIRST and unconditionally. Library save, session
        // persistence, and cloud sync below are throw-prone (disk full, IO, network); a
        // failure there must never starve the scanner — that's the "only one packet" symptom.
        ServiceState.appendLive(hex, classified?.label ?: "?", rssi, "Heard", address, isBand)
        // Heard-packet event for the iPhone (spec §5.7): a post to mm-sync, never blocks here.
        syncEngine?.onHeard(hex, rssi, address, loc?.latitude ?: Double.NaN, loc?.longitude ?: Double.NaN, loc?.accuracy ?: -1f, isBand)

        val event = runCatching {
            store.processHeardPacket(
                hex, rssi, recordSession, address,
                lat = loc?.latitude ?: Double.NaN,
                lng = loc?.longitude ?: Double.NaN,
                accuracy = loc?.accuracy ?: -1f,
            )
        }.onFailure { CrashLog.record(it, "processHeardPacket") }.getOrNull()

        // The Scan strip follows only packets that light the band. Pings, beacons and wand colours
        // arrive far more often than effects and would otherwise push the last real effect off it.
        val lights = runCatching { BandEffectModel.from(hex).lightsBand }.getOrDefault(false)
        val lightLabel = event?.packet?.label ?: classified?.label ?: "?"

        if (now - lastHeardUiAt > 250) {
            lastHeardUiAt = now
            val wandIdx = if (classified?.typeInfo == "starlight") {
                runCatching {
                    MagicClassifier.starlightLearnColorIndex(hex)
                        ?: MagicClassifier.starlightColorIndex(HexUtils.canonicalHex(hex))
                }.getOrNull()
            } else null
            publishState {
                it.copy(
                    packetsHeard = it.packetsHeard + 1,
                    lastHeardHex = hex,
                    lastHeardLabel = lightLabel,
                    lastLightHex = if (lights) hex else it.lastLightHex,
                    lastLightLabel = if (lights) lightLabel else it.lastLightLabel,
                    lightsHeard = it.lightsHeard + if (lights) 1 else 0,
                    wandDisplayColorIndex = wandIdx ?: it.wandDisplayColorIndex,
                )
            }
        } else {
            // Inside the throttle window a light effect still reaches the strip; only the
            // heavier notification / relay-status refresh is skipped.
            ServiceState.update {
                it.copy(
                    packetsHeard = it.packetsHeard + 1,
                    lastLightHex = if (lights) hex else it.lastLightHex,
                    lastLightLabel = if (lights) lightLabel else it.lastLightLabel,
                    lightsHeard = it.lightsHeard + if (lights) 1 else 0,
                )
            }
        }

        if (!autoEnabled || classified == null) return
        if (now - lastAutoAt < 800) return
        val responseHexes = runCatching { store.findAutoResponses(classified, hex) }.getOrNull() ?: return
        lastAutoAt = now
        publishState { it.copy(autoResponsesSent = it.autoResponsesSent + 1, status = "Auto→${classified.label} (${responseHexes.size})") }
        mainHandler.post {
            runManufacturerTx(
                status = "Auto→${classified.label}",
                onCompleteStatus = "Scanning",
                send = { onDone ->
                    if (transmitter != null) transmitter?.sendSequence(responseHexes, onDone) else onDone()
                },
                source = "auto",
            )
        }
    }

    private fun restartRelay() {
        httpServer?.stop()
        httpServer = null
        gattServer?.stop()
        gattServer = null
        hotspotManager?.stopHotspot()

        val handlers = relayCommandHandlers()
        // Standalone: no relay GATT server and no relay advert, so no iPhone can find or link to
        // this phone. In the relay modes the server is also the iPhone's direct sync link; its
        // advert carries the MM_AND tag in the primary ADV, so an iPhone looking for the ESP32 (by
        // name) never grabs this phone; WiFi mode adds HTTP on top.
        if (relayMode != RelayControlMode.STANDALONE) startGattRelay(handlers)

        when (relayMode) {
            RelayControlMode.STANDALONE, RelayControlMode.BLE_GATT -> publishState {
                it.copy(
                    relayMode = relayMode,
                    relayLinked = if (relayMode == RelayControlMode.STANDALONE) false else it.relayLinked,
                    relayIp = "",
                    hotspotSsid = "",
                    hotspotPassword = "",
                    status = if (it.scanActive) "Scanning" else it.status,
                )
            }
            RelayControlMode.WIFI_HOTSPOT -> {
                hotspotManager = HotspotManager(this) { publishStatus(it) }
                hotspotManager?.startHotspot { info ->
                    httpServer = RelayHttpServer(
                        RelayProtocol.HTTP_PORT,
                        onCommand = { hex -> queueSend(hex, source = "relay") },
                        onVibrate = { queueVibrate() },
                        statusProvider = { relayStatusJson() },
                        commandHandlers = handlers,
                    ).also { it.start() }
                    publishState {
                        it.copy(
                            relayMode = relayMode,
                            relayIp = info.gatewayIp,
                            httpPort = RelayProtocol.HTTP_PORT,
                            hotspotSsid = info.ssid,
                            hotspotPassword = info.password,
                            status = "WiFi relay ${info.gatewayIp}:${RelayProtocol.HTTP_PORT}",
                            relayLinked = gattServer != null && ServiceState.state.value.relayLinked,
                        )
                    }
                }
            }
        }
    }

    private fun startGattRelay(handlers: RelayCommands.Handlers) {
        val bt = getSystemService(BluetoothManager::class.java) ?: run {
            publishStatus("Bluetooth unavailable")
            return
        }
        runCatching {
            gattServer = RelayGattServer(
                this, bt,
                onTransmit = { hex, _ -> queueSend(hex, source = "relay") },
                onStatus = { msg ->
                    publishStatus(msg)
                    when {
                        msg.contains("linked", ignoreCase = true) -> {
                            publishState { s -> s.copy(relayLinked = true, status = msg) }
                            gattServer?.refreshStatusCharacteristic()
                            gattServer?.refreshCatalogBuffer()
                        }
                        msg.contains("idle", ignoreCase = true) ||
                            msg.contains("disconnected", ignoreCase = true) -> {
                            publishState { s -> s.copy(relayLinked = false, status = msg) }
                            gattServer?.refreshStatusCharacteristic()
                            gattServer?.refreshCatalogBuffer()
                        }
                        msg.contains("listening", ignoreCase = true) ||
                            msg.contains("failed", ignoreCase = true) -> {
                            publishState { s -> s.copy(status = msg) }
                        }
                    }
                },
                commandHandlers = handlers,
                syncEndpoint = syncEngine?.serverEndpoint,
                groupId = { syncEngine?.groupId() },
                ownClientLink = { address -> syncEngine?.isHubLink(address) == true },
            ).also { it.start() }
        }.onFailure { publishStatus("GATT relay failed: ${it.message}") }
    }

    /** A loop command by hex: a library row by id when the hex has one, else the hex override set by the caller. */
    private fun relayCommandHandlersLoop(enabled: Boolean, packetId: Long?, intervalMs: Long?, starlight: Boolean) {
        val h = relayCommandHandlers()
        if (starlight) h.setStarlightLoop(enabled, packetId, intervalMs) else h.setTxLoop(enabled, packetId, intervalMs)
    }

    private fun relayCommandHandlers(): RelayCommands.Handlers = RelayCommands.Handlers(
        setKeepAwake = { enabled, hex -> setKeepAwakeInternal(enabled, hex) },
        setTxPower = { level ->
            store.saveTxPowerLevel(level)
            gattServer?.refreshStatusCharacteristic()
        },
        setTxInterleave = { on ->
            store.saveTxInterleave(on)
            gattServer?.refreshStatusCharacteristic()
        },
        setShowControlOnly = { on ->
            store.saveShowControlOnly(on)
            gattServer?.refreshStatusCharacteristic()
        },
        rawBurst = { hex, ms -> queueRawBurst(hex, ms) },
        transmit = { hex -> queueSend(hex, source = "relay") },
        txNotice = { hex, durationMs, source ->
            recentTx.note(hex, SystemClock.elapsedRealtime(), durationMs.toLong(), source, remote = true)
        },
        vibrate = { queueVibrate() },
        interrogate = { queueSend(PacketBuilder.WAKEUP_PING, source = "relay") },
        setScan = { enabled ->
            if (enabled) resumeScan() else pauseScan()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        setAuto = { enabled ->
            autoEnabled = enabled
            savePrefs()
            publishState { it.copy(autoEnabled = enabled) }
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        setRecording = { enabled ->
            if (enabled == recordSession) return@Handlers
            recordSession = enabled
            if (enabled) {
                val file = store.beginScanSession()
                publishState { it.copy(recordSessionActive = true, activeSessionName = file.name) }
            } else {
                val name = store.endScanSession()
                publishState { it.copy(recordSessionActive = false, activeSessionName = name ?: "") }
            }
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        clearLive = {
            ServiceState.clearLive()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        setStarlightLoop = { enabled, packetId, intervalMs ->
            if (!booted) boot()
            starlightLoopEnabled = enabled
            packetId?.let {
                starlightLoopPacketId = it
                starlightHexOverride = null
            }
            intervalMs?.let { starlightIntervalMs = it.coerceIn(500L, 60_000L) }
            savePrefs()
            if (starlightLoopEnabled) {
                stopTxLoop()
                stopRandomShow()
                stopPlaylist()
                startStarlightLoop()
            } else {
                stopStarlightLoop()
            }
            publishStarlightState()
            publishPlaylistState()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        setTxLoopHex = { enabled, hex, label, intervalMs ->
            val canon = HexUtils.canonicalHex(hex)
            val match = store.allTransmitPackets().firstOrNull { HexUtils.canonicalHex(it.hex) == canon }
            if (match == null) {
                txLoopHexOverride = canon
                txLoopLabelOverride = label?.takeIf { it.isNotBlank() }
            }
            relayCommandHandlersLoop(enabled, match?.id, intervalMs, starlight = false)
        },
        setStarlightLoopHex = { enabled, hex, label, intervalMs ->
            val canon = HexUtils.canonicalHex(hex)
            val match = store.learnedStarlightPackets().firstOrNull { HexUtils.canonicalHex(it.hex) == canon }
            if (match == null) {
                starlightHexOverride = canon
                starlightLabelOverride = label?.takeIf { it.isNotBlank() }
            }
            relayCommandHandlersLoop(enabled, match?.id, intervalMs, starlight = true)
        },
        setTxLoop = { enabled, packetId, intervalMs ->
            if (!booted) boot()
            txLoopEnabled = enabled
            packetId?.let {
                txLoopPacketId = it
                txLoopHexOverride = null
            }
            intervalMs?.let { txLoopIntervalMs = it.coerceIn(500L, 60_000L) }
            savePrefs()
            if (txLoopEnabled) {
                stopStarlightLoop()
                stopRandomShow()
                stopPlaylist()
                startTxLoop()
            } else {
                stopTxLoop()
            }
            publishTxLoopState()
            publishPlaylistState()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        setWakeupPreamble = { ms ->
            store.saveWakeupPreambleMs(ms)
            publishTimingState()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        setCommandBurst = { ms ->
            store.saveCommandBurstMs(ms)
            publishTimingState()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        setStarlightBurst = { ms ->
            store.saveStarlightBurstMs(ms)
            publishTimingState()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        saveCustomPreset = { label, hex ->
            val err = store.saveCustomPreset(label, hex)
            if (err != null) throw IllegalArgumentException(err)
            ServiceState.bumpStoreRevision()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        removeLive = { dedupeKey ->
            ServiceState.removeLive(dedupeKey)
            gattServer?.refreshStatusCharacteristic()
        },
        removeRawLive = { timestampMs, hex ->
            ServiceState.removeRawLive(timestampMs, hex)
            gattServer?.refreshStatusCharacteristic()
        },
        deleteWandColor = { packetId ->
            store.deleteLearnedColor(packetId)
            if (starlightLoopEnabled && packetId == starlightLoopPacketId) {
                val next = store.learnedStarlightPackets().firstOrNull()
                if (next != null) {
                    starlightLoopPacketId = next.id
                    savePrefs()
                    startStarlightLoop()
                } else {
                    starlightLoopEnabled = false
                    starlightLoopPacketId = -1L
                    savePrefs()
                    stopStarlightLoop()
                }
            }
            publishStarlightState()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        clearWandLibrary = {
            store.clearLearnedStarlight()
            starlightLoopEnabled = false
            starlightLoopPacketId = -1L
            savePrefs()
            stopStarlightLoop()
            publishStarlightState()
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        addAutoRule = { name, triggerId, responseIds, responseHexes ->
            store.addAutoRule(name, triggerId, responseIds, responseHexes)
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        deleteAutoRule = { ruleId ->
            store.deleteAutoRule(ruleId)
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        setAutoRuleEnabled = { ruleId, enabled ->
            store.setAutoRuleEnabled(ruleId, enabled)
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
        catalogJson = {
            RelayCommands.buildCatalog(
                transmitPresets = store.allTransmitPackets(),
                wandColors = store.learnedStarlightPackets(),
                autoRules = store.autoRules,
                wakeupPreambleMs = store.getWakeupPreambleMs(),
                commandBurstMs = store.getCommandBurstMs(),
                starlightBurstMs = store.getStarlightBurstMs(),
            )
        },
        statusJson = { relayStatusJson() },
        liveJson = { ServiceState.liveJson() },
        pairingJson = {
            val s = ServiceState.state.value
            RelayPairingPayload.json(
                ssid = s.hotspotSsid.ifEmpty { HotspotManager.HOTSPOT_SSID },
                password = s.hotspotPassword.ifEmpty { HotspotManager.HOTSPOT_PASSWORD },
                gatewayIp = s.relayIp.ifEmpty { HotspotManager.DEFAULT_GATEWAY },
                httpPort = s.httpPort,
            )
        },
        mbleTap = { token, durationMs ->
            val payload = com.magicmaker.android.core.MbleBeaconBuilder.manufacturerPayload(token)
            bleAdvertiser?.burstManufacturer(
                manufacturerId = com.magicmaker.android.core.MbleBeaconBuilder.MANUFACTURER_ID,
                payload = payload,
                durationMs = durationMs,
            ) {}
            gattServer?.refreshStatusCharacteristic()
            gattServer?.refreshCatalogBuffer()
        },
    )

    private fun restartScanWithScreenMode() {
        mainHandler.post {
            if (!booted || !userWantsScan) return@post
            startScanNow()
        }
    }

    private fun restartScanDelayed(errorCode: Int = 0) {
        val reason = when (errorCode) {
            1 -> "scan failed (already started)"
            2 -> "scan failed (app registration)"
            3 -> "scan failed (internal error)"
            4 -> "scan failed (feature unsupported)"
            5 -> "scan failed (out of hardware resources)"
            6 -> "scan failed (scanning too frequently)"
            else -> "scan restarting"
        }
        publishStatus(reason)
        mainHandler.postDelayed({
            if (leScanner != null && scanCallback != null && userWantsScan) startScanNow()
        }, 800)
    }

    private fun scheduleResumeScan() {
        scanResumeRunnable?.let { mainHandler.removeCallbacks(it) }
        scanResumeRunnable = Runnable { startScanNow() }
        mainHandler.postDelayed(scanResumeRunnable!!, TransmitTiming.SCAN_RESUME_DELAY_MS)
    }

    private fun startScanNow() {
        val s = leScanner ?: return
        val cb = scanCallback ?: return
        val scanner = bleScanner ?: return
        if (!userWantsScan) return
        runCatching {
            runCatching { s.stopScan(cb) }
            scanner.markStopped()
            s.startScan(scanner.scanFilters(screenOn), scanner.scanSettings(screenOn), cb)
            scanner.markStarted()
            publishState {
                it.copy(
                    scanActive = true,
                    status = if (screenOn) "Scanning" else "Scanning (screen off)",
                )
            }
        }.onFailure { e ->
            publishStatus("Scan error: ${e.message ?: "unknown"}")
            restartScanDelayed()
        }
    }

    private fun pauseScanNow() {
        scanResumeRunnable?.let { mainHandler.removeCallbacks(it) }
        val s = leScanner ?: return
        val cb = scanCallback ?: return
        runCatching { s.stopScan(cb) }
        bleScanner?.markStopped()
        publishState { it.copy(scanActive = false) }
    }

    private fun startScan() = mainHandler.post { startScanNow() }

    private fun pauseScanQuiet() {
        val s = leScanner ?: return
        val cb = scanCallback ?: return
        runCatching { s.stopScan(cb) }
        bleScanner?.markStopped()
    }

    private fun pauseScan() = mainHandler.post { pauseScanNow() }

    private fun resumeScan() = scheduleResumeScan()

    private fun shutdown() {
        scanResumeRunnable?.let { mainHandler.removeCallbacks(it) }
        txQueue.clear()
        txRunning = false
        stopStarlightLoop()
        stopTxLoop()
        stopRandomShow()
        stopPlaylist()
        pauseScanNow()
        httpServer?.stop()
        gattServer?.stop()
        syncEngine?.stop()
        syncEngine = null
        hotspotManager?.stopHotspot()
        bleAdvertiser?.stopAll()
        stopLocationUpdates()
        releaseWakeLock()
        booted = false
        ServiceState.update { ServiceState.UiState() }
        store.publishTxPrefs()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    private fun loadPrefs() {
        val p = getSharedPreferences(PREFS, MODE_PRIVATE)
        relayMode = runCatching {
            RelayControlMode.valueOf(p.getString("relay_mode", RelayControlMode.STANDALONE.name)!!)
        }.getOrDefault(RelayControlMode.STANDALONE)
        // Standalone is the default: this phone neither advertises nor accepts an iPhone until
        // a relay mode is picked on it. Installs from before that had BLE GATT saved for them
        // (nobody chose it), so they move to standalone once; a later pick sticks.
        if (!p.getBoolean(PREF_STANDALONE_DEFAULT, false)) {
            relayMode = RelayControlMode.STANDALONE
            p.edit().putBoolean(PREF_STANDALONE_DEFAULT, true)
                .putString("relay_mode", relayMode.name).apply()
        }
        autoEnabled = p.getBoolean("auto_enabled", true)
        recordSession = p.getBoolean(PREF_RECORD_SESSION, true)
        userWantsScan = p.getBoolean(PREF_SCAN_ACTIVE, true)
        starlightLoopEnabled = p.getBoolean("starlight_loop_enabled", false)
        starlightLoopPacketId = p.getLong("starlight_loop_packet_id", -1L)
        starlightIntervalMs = p.getLong("starlight_interval_ms", 3000L).coerceIn(500L, 60_000L)
        txLoopEnabled = p.getBoolean("tx_loop_enabled", false)
        txLoopPacketId = p.getLong("tx_loop_packet_id", -1L)
        txLoopIntervalMs = p.getLong("tx_loop_interval_ms", 3000L).coerceIn(500L, 60_000L)
        randomShowEnabled = p.getBoolean("random_show_enabled", false)
        randomShowIntervalMs = p.getLong("random_show_interval_ms", 3000L).coerceIn(500L, 60_000L)
    }

    private fun savePrefs() {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
            .putString("relay_mode", relayMode.name)
            .putBoolean("auto_enabled", autoEnabled)
            .putBoolean(PREF_RECORD_SESSION, recordSession)
            .putBoolean(PREF_SCAN_ACTIVE, userWantsScan)
            .putBoolean("starlight_loop_enabled", starlightLoopEnabled)
            .putLong("starlight_loop_packet_id", starlightLoopPacketId)
            .putLong("starlight_interval_ms", starlightIntervalMs)
            .putBoolean("tx_loop_enabled", txLoopEnabled)
            .putLong("tx_loop_packet_id", txLoopPacketId)
            .putLong("tx_loop_interval_ms", txLoopIntervalMs)
            .putBoolean("random_show_enabled", randomShowEnabled)
            .putLong("random_show_interval_ms", randomShowIntervalMs)
            .apply()
    }

    private fun publishStatus(msg: String) = publishState { it.copy(status = msg) }

    private fun publishState(transform: (ServiceState.UiState) -> ServiceState.UiState) {
        ServiceState.update(transform)
        gattServer?.refreshStatusCharacteristic()
        gattServer?.refreshCatalogBuffer()
        val now = System.currentTimeMillis()
        if (now - lastNotifyAt < 800) return
        lastNotifyAt = now
        getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, notification(ServiceState.state.value.status))
    }

    private fun acquireWakeLock() {
        ensureWakeLockHeld()
    }

    private fun ensureWakeLockHeld() {
        val pm = getSystemService(PowerManager::class.java) ?: return
        if (wakeLock?.isHeld != true) {
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MagicMaker::Ble").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
        // Keep WiFi awake too so the iPhone relay (HTTP :8765 / hotspot) stays reachable
        // with the screen off — WiFi otherwise powers down and drops the relay.
        ensureWifiLockHeld()
    }

    private fun ensureWifiLockHeld() {
        if (wifiLock?.isHeld == true) return
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? android.net.wifi.WifiManager ?: return
        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            android.net.wifi.WifiManager.WIFI_MODE_FULL_LOW_LATENCY
        } else {
            @Suppress("DEPRECATION")
            android.net.wifi.WifiManager.WIFI_MODE_FULL_HIGH_PERF
        }
        wifiLock = wm.createWifiLock(mode, "MagicMaker::Relay").apply {
            setReferenceCounted(false)
            runCatching { acquire() }
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        wifiLock?.let { if (it.isHeld) it.release() }
        wifiLock = null
    }

    private fun registerSystemEventsReceiver() {
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(systemEventsReceiver, filter, RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(systemEventsReceiver, filter)
        }
    }

    private fun unregisterSystemEventsReceiver() {
        runCatching { unregisterReceiver(systemEventsReceiver) }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL_ID, getString(R.string.notification_channel_name), NotificationManager.IMPORTANCE_LOW),
            )
        }
    }

    private fun notification(text: String): Notification {
        val s = ServiceState.state.value
        val detail = buildString {
            append(text)
            if (s.scanActive) append(" · scan")
            if (s.autoEnabled) append(" · auto")
            if (s.recordSessionActive) append(" · rec")
            if (s.starlightLoopEnabled) append(" · wand ${s.starlightLoopLabel}")
            append(SyncStatus.state.value.notificationToken)
        }
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(getString(R.string.notification_title))
            .setContentText(detail)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setOngoing(true)
            .setContentIntent(
                PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE),
            )
            .build()
    }

    override fun onDestroy() {
        unregisterSystemEventsReceiver()
        shutdown()
        super.onDestroy()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        if (prefs.getBoolean(PREF_SERVICE_STARTED, false)) {
            start(applicationContext)
        }
    }
}
