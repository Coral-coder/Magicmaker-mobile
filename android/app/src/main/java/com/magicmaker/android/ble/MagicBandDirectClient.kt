package com.magicmaker.android.ble

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import com.magicmaker.android.core.AnimagictotlFrame
import com.magicmaker.android.core.MagicBandDirectProtocol
import com.magicmaker.android.core.RGB8
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.ArrayDeque
import java.util.UUID

/**
 * Direct BLE GATT client for retail MagicBand+ hardware over the Amazon AMA service (`0xFE03`).
 *
 * Handles scanning, BLE bonding/pairing, MTU negotiation, AMA Stream 2 chunked writes, and
 * response decoding for `SetPersonalizedColor`, `GetPersonalizedColor`, `CustomizeAsset`, and
 * `PlayCustomAnimation`. Independent of the park-broadcast transmitter and relay stack.
 */
@SuppressLint("MissingPermission")
object MagicBandDirectClient {
    enum class Phase(val label: String) {
        IDLE("NOT CONNECTED"),
        SCANNING("SCANNING"),
        CONNECTING("CONNECTING"),
        BONDING("PAIRING"),
        READY("CONNECTED"),
        BUSY("SENDING"),
        ERROR("ERROR"),
    }

    data class FoundBand(
        val address: String,
        val name: String,
        val rssi: Int,
        val bonded: Boolean,
    )

    data class State(
        val phase: Phase = Phase.IDLE,
        val discovered: List<FoundBand> = emptyList(),
        val pairedAddress: String = "",
        val pairedName: String = "",
        val connectedAddress: String = "",
        val connectedName: String = "",
        val statusText: String = "",
        val isError: Boolean = false,
        val bandColors: List<RGB8>? = null,
        val busy: Boolean = false,
        /** On-screen pairing log: every TX/RX packet in hex, each handshake step, and the real error. */
        val pairingLog: List<String> = emptyList(),
    ) {
        val isReady: Boolean get() = (phase == Phase.READY || phase == Phase.BUSY) && connectedAddress.isNotEmpty()
        val hasSavedBand: Boolean get() = pairedAddress.isNotEmpty()
    }

    private const val PREFS_NAME: String = "magicband_direct"
    private const val KEY_PAIRED_ADDR: String = "paired_address"
    private const val KEY_PAIRED_NAME: String = "paired_name"

    private val UUID_AMA_SVC: UUID = UUID.fromString(MagicBandDirectProtocol.AMA_SERVICE_UUID)
    private val UUID_AMA_RX: UUID = UUID.fromString(MagicBandDirectProtocol.AMA_RX_CHAR_UUID)
    private val UUID_AMA_TX: UUID = UUID.fromString(MagicBandDirectProtocol.AMA_TX_CHAR_UUID)
    private val UUID_CCCD: UUID = UUID.fromString(MagicBandDirectProtocol.CCCD_UUID)

    private val mainHandler = Handler(Looper.getMainLooper())
    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private var appCtx: Context? = null
    private var scanner: BluetoothLeScanner? = null
    private var scanning: Boolean = false
    private var gatt: BluetoothGatt? = null
    private var rxChar: BluetoothGattCharacteristic? = null
    private var txChar: BluetoothGattCharacteristic? = null
    private var maxWriteBytes: Int = 20
    private var bandSerial: String = ""
    private var bandAppId: Int = 0
    private var dataTxn: Int = 0
    private val reassembler = MagicBandDirectProtocol.AmaStreamReassembler()

    private enum class HandshakeStage {
        NONE,
        WAIT_VERSION,       // subscribed; waiting for the band's 20-byte version packet
        WAIT_DEVICE_INFO,   // sent GetDeviceInformation (08 14)
        WAIT_FEATURES,      // sent GetDeviceFeatures (08 1C)
        WAIT_FIRMWARE,      // sent GetFirmwareInformation (08 5A)
        WAIT_DISCOVER,      // sent Discover; waiting for the band's next message
        WAIT_CENTRAL_SENT,  // sent CentralInformation
        COMPLETE,
    }

    private data class QueuedOp(
        val label: String,
        val streamId: Int,
        val payload: ByteArray,
        val rawPacket: ByteArray? = null,
        val isHandshake: Boolean = false,
        val completesHandshake: Boolean = false,
    )

    private val opQueue: ArrayDeque<QueuedOp> = ArrayDeque()
    private val chunkQueue: ArrayDeque<ByteArray> = ArrayDeque()
    private var currentOpLabel: String = ""
    private var currentOpIsHandshake: Boolean = false
    private var currentOpCompletesHandshake: Boolean = false
    private var writeInFlight: Boolean = false
    private var pendingNotifyEnable: Boolean = false
    private var bondReceiverRegistered: Boolean = false
    private var handshakeStage: HandshakeStage = HandshakeStage.NONE
    private var bandPacketSize: Int = 0

    private val scanTimeout = Runnable { stopScan() }
    private val handshakeTimeout = Runnable {
        if (handshakeStage != HandshakeStage.COMPLETE && handshakeStage != HandshakeStage.NONE) {
            closeGattOnly()
            updateState {
                it.copy(
                    phase = Phase.ERROR,
                    busy = false,
                    statusText = "Pairing handshake timed out — hold band button until blue pulse and retry",
                    isError = true,
                )
            }
        }
    }
    // The handshake now waits for the band's version packet; there is no timed fallback start,
    // and central info is sent on the band's next message after Discover (no timed complete).
    private val versionFallback = Runnable { }
    private val centralInfoFallback = Runnable { }
    private val writeWatchdog = Runnable {
        if (writeInFlight) {
            writeInFlight = false
            chunkQueue.clear()
            opQueue.clear()
            currentOpCompletesHandshake = false
            updateState {
                it.copy(
                    phase = if (handshakeStage == HandshakeStage.COMPLETE && rxChar != null) Phase.READY else Phase.ERROR,
                    busy = false,
                    statusText = "Band did not confirm write — keep band awake and retry",
                    isError = true,
                )
            }
        }
    }

    private val bondReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != BluetoothDevice.ACTION_BOND_STATE_CHANGED) return
            val device: BluetoothDevice? = if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
            }
            val activeAddr: String = gatt?.device?.address ?: return
            if (device?.address != activeAddr) return
            val bondState: Int = intent.getIntExtra(BluetoothDevice.EXTRA_BOND_STATE, BluetoothDevice.BOND_NONE)
            when (bondState) {
                BluetoothDevice.BOND_BONDING -> updateState {
                    it.copy(phase = Phase.BONDING, statusText = "Confirm Bluetooth pairing on your phone...", isError = false)
                }
                BluetoothDevice.BOND_BONDED -> {
                    val g: BluetoothGatt = gatt ?: return
                    val tx: BluetoothGattCharacteristic? = txChar
                    if (pendingNotifyEnable && tx != null) {
                        pendingNotifyEnable = false
                        enableTxNotifications(g, tx)
                    } else {
                        runCatching { g.discoverServices() }
                    }
                }
                BluetoothDevice.BOND_NONE -> updateState {
                    it.copy(phase = Phase.ERROR, busy = false, statusText = "Pairing cancelled — hold band button until blue pulse", isError = true)
                }
            }
        }
    }

    fun init(context: Context) {
        val ctx: Context = context.applicationContext
        if (appCtx == null) {
            appCtx = ctx
            val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val savedAddr: String = prefs.getString(KEY_PAIRED_ADDR, "") ?: ""
            val savedName: String = prefs.getString(KEY_PAIRED_NAME, "") ?: ""
            updateState { it.copy(pairedAddress = savedAddr, pairedName = savedName) }
            registerBondReceiver(ctx)
        }
        refreshBondedBands(ctx)
    }

    private fun registerBondReceiver(ctx: Context) {
        if (bondReceiverRegistered) return
        val filter = IntentFilter(BluetoothDevice.ACTION_BOND_STATE_CHANGED)
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                ctx.registerReceiver(bondReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                ctx.registerReceiver(bondReceiver, filter)
            }
            bondReceiverRegistered = true
        }
    }

    private fun adapter(ctx: Context): BluetoothAdapter? {
        val mgr = ctx.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        return mgr?.adapter
    }

    private fun looksLikeMagicBand(name: String?, hasAmaService: Boolean): Boolean {
        if (hasAmaService) return true
        val n: String = name?.trim() ?: return false
        return n.contains("MagicBand", ignoreCase = true) || n.startsWith("MGC_", ignoreCase = true)
    }

    fun refreshBondedBands(context: Context) {
        val ad: BluetoothAdapter = adapter(context) ?: return
        val bonded: Set<BluetoothDevice> = runCatching { ad.bondedDevices }.getOrNull().orEmpty()
        val savedAddr: String = _state.value.pairedAddress
        val matches: List<FoundBand> = bonded.mapNotNull { dev ->
            val nm: String = runCatching { dev.name }.getOrNull().orEmpty()
            val addr: String = dev.address ?: return@mapNotNull null
            if (addr == savedAddr || looksLikeMagicBand(nm, false)) {
                FoundBand(addr, nm.ifEmpty { "MagicBand+" }, 0, bonded = true)
            } else null
        }
        if (matches.isNotEmpty()) {
            updateState { cur ->
                val merged = LinkedHashMap<String, FoundBand>()
                matches.forEach { merged[it.address] = it }
                cur.discovered.forEach { d -> merged[d.address] = d.copy(bonded = d.bonded || merged[d.address]?.bonded == true) }
                cur.copy(discovered = merged.values.toList())
            }
        }
    }

    fun startScan(context: Context) {
        init(context)
        val ctx: Context = context.applicationContext
        val ad: BluetoothAdapter? = adapter(ctx)
        if (ad == null || !ad.isEnabled) {
            updateState { it.copy(phase = Phase.ERROR, statusText = "Bluetooth is off", isError = true) }
            return
        }
        stopScan()
        val sc: BluetoothLeScanner? = runCatching { ad.bluetoothLeScanner }.getOrNull()
        if (sc == null) {
            updateState { it.copy(phase = Phase.ERROR, statusText = "BLE scanner unavailable", isError = true) }
            return
        }
        scanner = sc
        scanning = true
        refreshBondedBands(ctx)
        updateState {
            it.copy(
                phase = if (it.isReady) it.phase else Phase.SCANNING,
                statusText = "Hold the band's back button until it pulses blue...",
                isError = false,
            )
        }
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()
        runCatching {
            sc.startScan(null, settings, scanCallback)
            mainHandler.removeCallbacks(scanTimeout)
            mainHandler.postDelayed(scanTimeout, 15_000L)
        }.onFailure { err ->
            scanning = false
            updateState { it.copy(phase = Phase.ERROR, statusText = "Scan failed: ${err.message}", isError = true) }
        }
    }

    fun stopScan() {
        mainHandler.removeCallbacks(scanTimeout)
        if (scanning) {
            scanning = false
            runCatching { scanner?.stopScan(scanCallback) }
            updateState { cur ->
                if (cur.phase == Phase.SCANNING) {
                    cur.copy(
                        phase = if (cur.connectedAddress.isNotEmpty()) Phase.READY else Phase.IDLE,
                        statusText = if (cur.discovered.isEmpty()) "No MagicBand+ found — hold back button for blue pulse" else "Tap a band to pair and connect",
                        isError = false,
                    )
                } else cur
            }
        }
    }

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult?) {
            val res: ScanResult = result ?: return
            val dev: BluetoothDevice = res.device ?: return
            val addr: String = dev.address ?: return
            val rec = res.scanRecord
            val uuids: List<ParcelUuid> = rec?.serviceUuids.orEmpty()
            val hasAma: Boolean = uuids.any { it.uuid == UUID_AMA_SVC }
            val name: String = rec?.deviceName ?: runCatching { dev.name }.getOrNull().orEmpty()
            if (!looksLikeMagicBand(name, hasAma) && addr != _state.value.pairedAddress) return
            val bonded: Boolean = runCatching { dev.bondState == BluetoothDevice.BOND_BONDED }.getOrDefault(false)
            val entry = FoundBand(addr, name.ifEmpty { "MagicBand+" }, res.rssi, bonded)
            mainHandler.post {
                updateState { cur ->
                    val list = cur.discovered.filterNot { it.address == addr } + entry
                    cur.copy(discovered = list.sortedByDescending { if (it.rssi == 0) -60 else it.rssi })
                }
            }
        }
    }

    fun connect(context: Context, address: String, name: String = "") {
        init(context)
        stopScan()
        val ctx: Context = context.applicationContext
        val ad: BluetoothAdapter? = adapter(ctx)
        if (ad == null || !ad.isEnabled) {
            updateState { it.copy(phase = Phase.ERROR, statusText = "Bluetooth is off", isError = true) }
            return
        }
        val dev: BluetoothDevice = runCatching { ad.getRemoteDevice(address) }.getOrNull() ?: run {
            updateState { it.copy(phase = Phase.ERROR, statusText = "Invalid band address", isError = true) }
            return
        }
        closeGattOnly()
        val displayName: String = name.ifBlank { runCatching { dev.name }.getOrNull().orEmpty().ifBlank { "MagicBand+" } }
        updateState {
            it.copy(
                phase = Phase.CONNECTING,
                connectedAddress = "",
                connectedName = displayName,
                statusText = "Connecting to $displayName...",
                isError = false,
                busy = false,
                pairingLog = emptyList(),
            )
        }
        logLine("connecting to band...")
        gatt = dev.connectGatt(ctx, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
    }

    fun reconnectSaved(context: Context) {
        init(context)
        val cur: State = _state.value
        if (cur.pairedAddress.isBlank()) {
            startScan(context)
        } else {
            connect(context, cur.pairedAddress, cur.pairedName)
        }
    }

    fun disconnect() {
        stopScan()
        closeGattOnly()
        updateState {
            it.copy(
                phase = Phase.IDLE,
                connectedAddress = "",
                connectedName = "",
                busy = false,
                statusText = "Disconnected",
                isError = false,
            )
        }
    }

    fun forgetPaired(context: Context) {
        disconnect()
        val ctx: Context = context.applicationContext
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit().clear().apply()
        updateState {
            it.copy(
                pairedAddress = "",
                pairedName = "",
                bandColors = null,
                statusText = "Paired band forgotten",
                isError = false,
            )
        }
    }

    private fun closeGattOnly() {
        mainHandler.removeCallbacks(writeWatchdog)
        mainHandler.removeCallbacks(handshakeTimeout)
        mainHandler.removeCallbacks(versionFallback)
        mainHandler.removeCallbacks(centralInfoFallback)
        handshakeStage = HandshakeStage.NONE
        bandPacketSize = 0
        bandSerial = ""
        bandAppId = 0
        dataTxn = 0
        writeInFlight = false
        pendingNotifyEnable = false
        opQueue.clear()
        chunkQueue.clear()
        currentOpLabel = ""
        currentOpIsHandshake = false
        currentOpCompletesHandshake = false
        reassembler.reset()
        rxChar = null
        txChar = null
        maxWriteBytes = 20
        runCatching { gatt?.disconnect() }
        runCatching { gatt?.close() }
        gatt = null
    }

    private fun savePairedBand(address: String, name: String) {
        val ctx: Context = appCtx ?: return
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_PAIRED_ADDR, address)
            .putString(KEY_PAIRED_NAME, name)
            .apply()
        updateState { it.copy(pairedAddress = address, pairedName = name) }
    }

    // MARK: - High-level MagicBand+ commands

    fun readPersonalizedColor() {
        enqueueDirective("Reading band colors", MagicBandDirectProtocol.buildGetPersonalizedColorDirective(bandSerial))
    }

    fun setPersonalizedColor(palette: MagicBandDirectProtocol.ColorPalette) {
        enqueueDirective(
            "Palette: ${palette.name}",
            MagicBandDirectProtocol.buildSetPersonalizedColorDirective(palette, bandSerial),
        )
        enqueueDirective("Confirming colors", MagicBandDirectProtocol.buildGetPersonalizedColorDirective(bandSerial))
    }

    fun previewSequence(frames: List<AnimagictotlFrame>, loopCount: Int = 2, label: String = "Preview") {
        enqueueDirective(
            "Preview: $label",
            MagicBandDirectProtocol.buildPlayCustomAnimationDirective(frames, serial = bandSerial, loopCount = loopCount),
        )
    }

    fun setDefaultTheme(
        palette: MagicBandDirectProtocol.ColorPalette,
        frames: List<AnimagictotlFrame>,
        target: MagicBandDirectProtocol.AssetTarget = MagicBandDirectProtocol.AssetTarget.DEFAULT_THEME,
    ) {
        enqueueDirective(
            "Palette: ${palette.name}",
            MagicBandDirectProtocol.buildSetPersonalizedColorDirective(palette, bandSerial),
        )
        for (slotId in target.slotIds) {
            enqueueDirective(
                "Writing slot $slotId",
                MagicBandDirectProtocol.buildCustomizeAssetDirective(slotId, frames, bandSerial),
            )
        }
        enqueueDirective(
            "Playing ${palette.name}",
            MagicBandDirectProtocol.buildPlayCustomAnimationDirective(frames, serial = bandSerial, loopCount = 1),
        )
    }

    private fun logLine(line: String) {
        updateState {
            val merged: List<String> = it.pairingLog + line
            it.copy(pairingLog = if (merged.size > 400) merged.takeLast(400) else merged)
        }
    }

    private fun hex(data: ByteArray): String =
        data.joinToString("") { String.format("%02x", it.toInt() and 0xFF) }

    // MARK: - AMA + AGT Handshake State Machine

    // Step 2: GetDeviceInformation (08 14). Sent only after the version packet arrives.
    private fun sendDeviceInfo() {
        if (handshakeStage != HandshakeStage.WAIT_VERSION) return
        mainHandler.removeCallbacks(versionFallback)
        handshakeStage = HandshakeStage.WAIT_DEVICE_INFO
        updateState {
            it.copy(phase = Phase.CONNECTING, statusText = "Handshake 1/5: Reading device info...", isError = false)
        }
        logLine("step 1/5: GetDeviceInformation (08 14)")
        enqueueOp(
            QueuedOp(
                label = "Handshake 1/5: Device info",
                streamId = MagicBandDirectProtocol.AMA_STREAM_CONTROL,
                payload = MagicBandDirectProtocol.buildGetDeviceInformationControl(),
                isHandshake = true,
            ),
        )
    }

    // Step 3: GetDeviceFeatures (08 1C). Sent after the device-info reply.
    private fun sendDeviceFeatures() {
        if (handshakeStage != HandshakeStage.WAIT_DEVICE_INFO) return
        handshakeStage = HandshakeStage.WAIT_FEATURES
        updateState { it.copy(statusText = "Handshake 2/5: Reading features...", isError = false) }
        logLine("step 2/5: GetDeviceFeatures (08 1C)")
        enqueueOp(
            QueuedOp(
                label = "Handshake 2/5: Device features",
                streamId = MagicBandDirectProtocol.AMA_STREAM_CONTROL,
                payload = MagicBandDirectProtocol.buildGetDeviceFeaturesControl(),
                isHandshake = true,
            ),
        )
    }

    // Step 4: GetFirmwareInformation (08 5A), a read. Sent after the features reply.
    private fun sendFirmwareInfo() {
        if (handshakeStage != HandshakeStage.WAIT_FEATURES) return
        handshakeStage = HandshakeStage.WAIT_FIRMWARE
        updateState { it.copy(statusText = "Handshake 3/5: Reading firmware...", isError = false) }
        logLine("step 3/5: GetFirmwareInformation (08 5A)")
        enqueueOp(
            QueuedOp(
                label = "Handshake 3/5: Firmware info",
                streamId = MagicBandDirectProtocol.AMA_STREAM_CONTROL,
                payload = MagicBandDirectProtocol.buildGetFirmwareInformationControl(),
                isHandshake = true,
            ),
        )
    }

    // Step 5: Discover on stream 6. Sent after the firmware reply.
    private fun sendDiscoverHandshake() {
        if (handshakeStage != HandshakeStage.WAIT_FIRMWARE) return
        handshakeStage = HandshakeStage.WAIT_DISCOVER
        updateState {
            it.copy(statusText = "Handshake 4/5: Discovering MagicBand+...", isError = false)
        }
        logLine("step 4/5: Discover on stream 6")
        enqueueOp(
            QueuedOp(
                label = "Handshake 4/5: Discover",
                streamId = MagicBandDirectProtocol.AMA_STREAM_GADGET,
                payload = MagicBandDirectProtocol.buildDiscoverDirective(),
                isHandshake = true,
            ),
        )
    }

    // Step 6: On the band's next message after Discover, send CentralInformation on control.
    private fun sendCentralInfoReply() {
        if (handshakeStage != HandshakeStage.WAIT_DISCOVER) return
        mainHandler.removeCallbacks(centralInfoFallback)
        handshakeStage = HandshakeStage.WAIT_CENTRAL_SENT
        updateState {
            it.copy(statusText = "Handshake 5/5: Confirming Android platform...", isError = false)
        }
        logLine("step 5/5: CentralInformation (field 1 = 103, Android)")
        enqueueOp(
            QueuedOp(
                label = "Handshake 5/5: Platform info",
                streamId = MagicBandDirectProtocol.AMA_STREAM_CONTROL,
                payload = MagicBandDirectProtocol.buildCentralInformationResponse(
                    name = "MagicMaker",
                    platform = MagicBandDirectProtocol.PLATFORM_ANDROID,
                ),
                isHandshake = true,
                completesHandshake = true,
            ),
        )
    }

    private fun completeHandshake(g: BluetoothGatt) {
        mainHandler.removeCallbacks(handshakeTimeout)
        mainHandler.removeCallbacks(versionFallback)
        mainHandler.removeCallbacks(centralInfoFallback)
        handshakeStage = HandshakeStage.COMPLETE
        val addr: String = g.device?.address.orEmpty()
        val name: String = _state.value.connectedName.ifBlank {
            runCatching { g.device?.name }.getOrNull().orEmpty().ifBlank { "MagicBand+" }
        }
        savePairedBand(addr, name)
        updateState {
            it.copy(
                phase = Phase.READY,
                connectedAddress = addr,
                connectedName = name,
                busy = false,
                statusText = "Paired & connected to $name",
                isError = false,
            )
        }
        readPersonalizedColor()
    }

    private fun enqueueDirective(label: String, envelope: ByteArray) {
        mainHandler.post {
            if (gatt == null || rxChar == null || handshakeStage != HandshakeStage.COMPLETE) {
                updateState {
                    it.copy(statusText = "Connect a MagicBand+ in Settings first", isError = true)
                }
                return@post
            }
            enqueueOp(
                QueuedOp(
                    label = label,
                    streamId = MagicBandDirectProtocol.AMA_STREAM_GADGET,
                    payload = envelope,
                ),
            )
        }
    }

    private fun enqueueOp(op: QueuedOp, front: Boolean = false) {
        if (front) {
            opQueue.addFirst(op)
        } else {
            opQueue.addLast(op)
        }
        pumpQueue()
    }

    private fun pumpQueue() {
        val g: BluetoothGatt = gatt ?: return
        val rx: BluetoothGattCharacteristic = rxChar ?: return
        if (writeInFlight) return

        if (chunkQueue.isEmpty()) {
            if (currentOpCompletesHandshake) {
                currentOpCompletesHandshake = false
                currentOpIsHandshake = false
                completeHandshake(g)
                return
            }
            val nextOp: QueuedOp = opQueue.pollFirst() ?: run {
                if (handshakeStage == HandshakeStage.COMPLETE) {
                    updateState {
                        it.copy(
                            phase = Phase.READY,
                            busy = false,
                            statusText = if (currentOpLabel.isNotEmpty() && !currentOpIsHandshake) "Done: $currentOpLabel" else it.statusText,
                            isError = false,
                        )
                    }
                }
                return
            }
            currentOpLabel = nextOp.label
            currentOpIsHandshake = nextOp.isHandshake
            currentOpCompletesHandshake = nextOp.completesHandshake
            val raw: ByteArray? = nextOp.rawPacket
            if (raw != null) {
                chunkQueue.addLast(raw)
            } else {
                // Handshake runs on app 0, transaction 0. After pairing, directives use the app id
                // from the band's AppId event and a transaction that cycles 0-3.
                val appIdForOp: Int = if (nextOp.isHandshake) 0 else bandAppId
                val txnForOp: Int = if (nextOp.isHandshake) {
                    0
                } else {
                    val t = dataTxn
                    dataTxn = (dataTxn + 1) and 0x3
                    t
                }
                val effectiveMax: Int = if (bandPacketSize >= 20) minOf(maxWriteBytes, bandPacketSize) else maxWriteBytes
                val chunks: List<ByteArray> = MagicBandDirectProtocol.frameAmaPacket(
                    streamId = nextOp.streamId,
                    payload = nextOp.payload,
                    appId = appIdForOp,
                    transaction = txnForOp,
                    maxWriteBytes = effectiveMax,
                    requestAck = false,
                )
                chunks.forEach { chunkQueue.addLast(it) }
            }
            if (!nextOp.isHandshake) {
                updateState {
                    it.copy(phase = Phase.BUSY, busy = true, statusText = "${nextOp.label}...", isError = false)
                }
            }
        }

        val chunk: ByteArray = chunkQueue.pollFirst() ?: return
        logLine("TX ${hex(chunk)}")
        writeInFlight = true
        mainHandler.removeCallbacks(writeWatchdog)
        mainHandler.postDelayed(writeWatchdog, 6_000L)
        val ok: Boolean = writeCharacteristicCompat(g, rx, chunk)
        if (!ok) {
            writeInFlight = false
            mainHandler.removeCallbacks(writeWatchdog)
            chunkQueue.clear()
            opQueue.clear()
            currentOpCompletesHandshake = false
            updateState {
                it.copy(
                    phase = if (handshakeStage == HandshakeStage.COMPLETE) Phase.READY else Phase.ERROR,
                    busy = false,
                    statusText = "BLE write failed — retry",
                    isError = true,
                )
            }
        }
    }

    private fun writeCharacteristicCompat(
        g: BluetoothGatt,
        ch: BluetoothGattCharacteristic,
        bytes: ByteArray,
    ): Boolean {
        val writeType: Int = if ((ch.properties and BluetoothGattCharacteristic.PROPERTY_WRITE) != 0) {
            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        } else {
            BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        }
        return runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                g.writeCharacteristic(ch, bytes, writeType) == 0
            } else {
                @Suppress("DEPRECATION")
                ch.writeType = writeType
                @Suppress("DEPRECATION")
                ch.value = bytes
                @Suppress("DEPRECATION")
                g.writeCharacteristic(ch)
            }
        }.getOrDefault(false)
    }

    private fun enableTxNotifications(g: BluetoothGatt, tx: BluetoothGattCharacteristic) {
        handshakeStage = HandshakeStage.WAIT_VERSION
        runCatching { g.setCharacteristicNotification(tx, true) }
        val cccd: BluetoothGattDescriptor? = tx.getDescriptor(UUID_CCCD)
        if (cccd == null) {
            beginPostCccdHandshake()
            return
        }
        val ok: Boolean = runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                g.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) == 0
            } else {
                @Suppress("DEPRECATION")
                cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                @Suppress("DEPRECATION")
                g.writeDescriptor(cccd)
            }
        }.getOrDefault(false)
        if (!ok) {
            // Encrypted CCCD write may require bonding first.
            pendingNotifyEnable = true
            runCatching { g.device.createBond() }
            updateState { it.copy(phase = Phase.BONDING, statusText = "Pairing with MagicBand+...", isError = false) }
        }
    }

    private fun beginPostCccdHandshake() {
        mainHandler.removeCallbacks(handshakeTimeout)
        mainHandler.postDelayed(handshakeTimeout, 25_000L)
        if (handshakeStage == HandshakeStage.WAIT_VERSION) {
            updateState { it.copy(phase = Phase.CONNECTING, statusText = "Waiting for MagicBand+ version packet...", isError = false) }
            logLine("step 0/5: subscribed, waiting for 20-byte version packet")
        }
    }

    private val gattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            mainHandler.post {
                if (g != gatt) return@post
                if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                    updateState { it.copy(phase = Phase.CONNECTING, statusText = "Discovering MagicBand+ services...", isError = false) }
                    if (!runCatching { g.requestMtu(247) }.getOrDefault(false)) {
                        runCatching { g.discoverServices() }
                    }
                } else {
                    val wasConnected: Boolean = _state.value.connectedAddress.isNotEmpty()
                    val wasHandshaking: Boolean = handshakeStage != HandshakeStage.NONE && handshakeStage != HandshakeStage.COMPLETE
                    logLine("error: disconnected (handshaking: $wasHandshaking, status: $status)")
                    closeGattOnly()
                    updateState {
                        it.copy(
                            phase = if (wasHandshaking || (status != BluetoothGatt.GATT_SUCCESS && !wasConnected)) Phase.ERROR else Phase.IDLE,
                            connectedAddress = "",
                            connectedName = "",
                            busy = false,
                            statusText = when {
                                wasHandshaking -> "Band disconnected during handshake (status $status). Hold the band button until it pulses blue and retry; if it keeps failing, remove the band in Android Bluetooth settings and pair again."
                                status == BluetoothGatt.GATT_SUCCESS -> "Disconnected"
                                else -> "Connection dropped (status $status)"
                            },
                            isError = wasHandshaking || (status != BluetoothGatt.GATT_SUCCESS && !wasConnected),
                        )
                    }
                }
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            mainHandler.post {
                if (g != gatt) return@post
                if (status == BluetoothGatt.GATT_SUCCESS && mtu > 23) {
                    maxWriteBytes = minOf(244, mtu - 3)
                }
                runCatching { g.discoverServices() }
            }
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            mainHandler.post {
                if (g != gatt) return@post
                val svc = g.getService(UUID_AMA_SVC)
                val rx = svc?.getCharacteristic(UUID_AMA_RX)
                val tx = svc?.getCharacteristic(UUID_AMA_TX)
                if (status != BluetoothGatt.GATT_SUCCESS || rx == null || tx == null) {
                    closeGattOnly()
                    updateState {
                        it.copy(
                            phase = Phase.ERROR,
                            statusText = "MagicBand+ control service (0xFE03) not found",
                            isError = true,
                        )
                    }
                    return@post
                }
                rxChar = rx
                txChar = tx
                if (g.device.bondState != BluetoothDevice.BOND_BONDED) {
                    pendingNotifyEnable = true
                    updateState { it.copy(phase = Phase.BONDING, statusText = "Pairing with MagicBand+...", isError = false) }
                    if (!runCatching { g.device.createBond() }.getOrDefault(false)) {
                        pendingNotifyEnable = false
                        enableTxNotifications(g, tx)
                    }
                } else {
                    enableTxNotifications(g, tx)
                }
            }
        }

        override fun onDescriptorWrite(g: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            mainHandler.post {
                if (g != gatt) return@post
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    beginPostCccdHandshake()
                } else if (status == BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION ||
                    status == BluetoothGatt.GATT_INSUFFICIENT_ENCRYPTION
                ) {
                    pendingNotifyEnable = true
                    updateState { it.copy(phase = Phase.BONDING, statusText = "Accept Bluetooth pairing prompt...", isError = false) }
                    runCatching { g.device.createBond() }
                } else {
                    beginPostCccdHandshake()
                }
            }
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            mainHandler.post {
                if (g != gatt) return@post
                mainHandler.removeCallbacks(writeWatchdog)
                writeInFlight = false
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    pumpQueue()
                } else if (status == BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION ||
                    status == BluetoothGatt.GATT_INSUFFICIENT_ENCRYPTION
                ) {
                    chunkQueue.clear()
                    opQueue.clear()
                    currentOpCompletesHandshake = false
                    updateState {
                        it.copy(phase = Phase.BONDING, busy = false, statusText = "Pairing required — accept Bluetooth prompt", isError = false)
                    }
                    runCatching { g.device.createBond() }
                } else {
                    chunkQueue.clear()
                    opQueue.clear()
                    currentOpCompletesHandshake = false
                    updateState {
                        it.copy(
                            phase = if (handshakeStage == HandshakeStage.COMPLETE) Phase.READY else Phase.ERROR,
                            busy = false,
                            statusText = "Write rejected (status $status)",
                            isError = true,
                        )
                    }
                }
            }
        }

        @Deprecated("Legacy API < 33 callback")
        override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION")
            val bytes: ByteArray = characteristic.value ?: return
            handleIncomingNotification(bytes)
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            handleIncomingNotification(value)
        }
    }

    private fun handleIncomingNotification(packet: ByteArray) {
        mainHandler.post {
            logLine("RX ${hex(packet)}")

            // 1. Check for 20-byte AMA Transport Version Packet (FE 03 03 00 <pktSize> <maxTx> ...).
            val ver = MagicBandDirectProtocol.parseAmaVersionPacket(packet)
            if (ver != null) {
                if (ver.packetSize >= 20) {
                    bandPacketSize = minOf(244, maxOf(20, ver.packetSize))
                }
                logLine("rx: version packet (packet size ${ver.packetSize})")
                if (handshakeStage == HandshakeStage.WAIT_VERSION) {
                    sendDeviceInfo()
                }
                return@post
            }

            // 2. Feed multi-stream AMA reassembler (Stream 0 Control & Stream 6 Alexa Gadgets).
            val frame = reassembler.feed(packet) ?: return@post
            if (frame.ackRequested) {
                val ack: ByteArray = MagicBandDirectProtocol.buildAmaAck(frame.streamId, frame.txnId, success = true)
                enqueueOp(
                    QueuedOp(
                        label = "AMA ACK",
                        streamId = frame.streamId,
                        payload = ByteArray(0),
                        rawPacket = ack,
                        isHandshake = true,
                    ),
                    front = true,
                )
            }

            if (frame.streamId == MagicBandDirectProtocol.AMA_STREAM_CONTROL) {
                val ctrl = MagicBandDirectProtocol.parseControlEnvelope(frame.payload) ?: return@post
                if (ctrl.isResponse && ctrl.command == MagicBandDirectProtocol.CMD_GET_DEVICE_INFORMATION &&
                    handshakeStage == HandshakeStage.WAIT_DEVICE_INFO) {
                    // Save the serial: response field 9 > device info field 3 > serial field 1.
                    if (ctrl.deviceSerial.isNotEmpty()) bandSerial = ctrl.deviceSerial
                    if (ctrl.deviceName.isNotEmpty()) updateState { it.copy(connectedName = ctrl.deviceName) }
                    logLine("rx: device info (serial ${if (bandSerial.isEmpty()) "not found" else "saved"})")
                    sendDeviceFeatures()
                } else if (ctrl.isResponse && ctrl.command == MagicBandDirectProtocol.CMD_GET_DEVICE_FEATURES &&
                    handshakeStage == HandshakeStage.WAIT_FEATURES) {
                    logLine("rx: device features")
                    sendFirmwareInfo()
                } else if (ctrl.isResponse && ctrl.command == MagicBandDirectProtocol.CMD_GET_FIRMWARE_INFORMATION &&
                    handshakeStage == HandshakeStage.WAIT_FIRMWARE) {
                    logLine("rx: firmware info")
                    sendDiscoverHandshake()
                } else if (!ctrl.isResponse && ctrl.command == MagicBandDirectProtocol.CMD_GET_CENTRAL_INFORMATION) {
                    logLine("rx: GetCentralInformation request")
                    sendCentralInfoReply()
                } else if (handshakeStage == HandshakeStage.WAIT_DISCOVER) {
                    // The band's next message after Discover arrived on control; reply with central info.
                    logLine("rx: control frame after Discover (cmd ${ctrl.command})")
                    sendCentralInfoReply()
                }
                return@post
            }

            if (frame.streamId == MagicBandDirectProtocol.AMA_STREAM_GADGET) {
                val evt = MagicBandDirectProtocol.parseEnvelope(frame.payload) ?: return@post
                if (evt.namespace == MagicBandDirectProtocol.NS_SYSTEM && evt.name == MagicBandDirectProtocol.EVT_APP_ID) {
                    val appId: Int? = MagicBandDirectProtocol.parseAppId(evt.innerProtobuf)
                    if (appId != null) {
                        bandAppId = appId
                        logLine("rx: AppId event -> app id $appId")
                    }
                } else if (evt.name == "PersonalizedColorStatus") {
                    val colors: List<RGB8>? = MagicBandDirectProtocol.parsePersonalizedColorStatus(evt.innerProtobuf)
                    if (colors != null) {
                        updateState { it.copy(bandColors = colors) }
                    }
                } else if (evt.name == "Ack") {
                    if (handshakeStage == HandshakeStage.COMPLETE) {
                        updateState { it.copy(statusText = "Band confirmed: $currentOpLabel", isError = false) }
                    }
                }
                if (handshakeStage == HandshakeStage.WAIT_DISCOVER) {
                    // The band's next message after Discover (Discover.Response, AppId, etc.) arrived
                    // on stream 6; reply with central info to finish the handshake.
                    logLine("rx: gadget message after Discover (${evt.name.ifEmpty { "event" }})")
                    sendCentralInfoReply()
                }
            }
        }
    }

    private inline fun updateState(transform: (State) -> State) {
        _state.value = transform(_state.value)
    }
}
