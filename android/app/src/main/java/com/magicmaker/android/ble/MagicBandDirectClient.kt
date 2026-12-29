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
    private var nextTxnId: Int = 1
    private var nextMsgId: Int = 1
    private val reassembler = MagicBandDirectProtocol.AmaStreamReassembler()

    private data class QueuedOp(val label: String, val envelope: ByteArray)
    private val opQueue: ArrayDeque<QueuedOp> = ArrayDeque()
    private val chunkQueue: ArrayDeque<ByteArray> = ArrayDeque()
    private var currentOpLabel: String = ""
    private var writeInFlight: Boolean = false
    private var pendingNotifyEnable: Boolean = false
    private var bondReceiverRegistered: Boolean = false

    private val scanTimeout = Runnable { stopScan() }
    private val writeWatchdog = Runnable {
        if (writeInFlight) {
            writeInFlight = false
            chunkQueue.clear()
            opQueue.clear()
            updateState {
                it.copy(
                    phase = if (rxChar != null) Phase.READY else Phase.ERROR,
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
            )
        }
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
        writeInFlight = false
        pendingNotifyEnable = false
        opQueue.clear()
        chunkQueue.clear()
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
        enqueueDirective("Reading band colors", MagicBandDirectProtocol.buildGetPersonalizedColorDirective(nextId()))
    }

    fun setPersonalizedColor(palette: MagicBandDirectProtocol.ColorPalette) {
        enqueueDirective(
            "Palette: ${palette.name}",
            MagicBandDirectProtocol.buildSetPersonalizedColorDirective(palette, nextId()),
        )
        enqueueDirective("Confirming colors", MagicBandDirectProtocol.buildGetPersonalizedColorDirective(nextId()))
    }

    fun previewSequence(frames: List<AnimagictotlFrame>, loopCount: Int = 2, label: String = "Preview") {
        enqueueDirective(
            "Preview: $label",
            MagicBandDirectProtocol.buildPlayCustomAnimationDirective(frames, loopCount = loopCount, messageId = nextId()),
        )
    }

    fun setDefaultTheme(
        palette: MagicBandDirectProtocol.ColorPalette,
        frames: List<AnimagictotlFrame>,
        target: MagicBandDirectProtocol.AssetTarget = MagicBandDirectProtocol.AssetTarget.DEFAULT_THEME,
    ) {
        enqueueDirective(
            "Palette: ${palette.name}",
            MagicBandDirectProtocol.buildSetPersonalizedColorDirective(palette, nextId()),
        )
        for (slotId in target.slotIds) {
            enqueueDirective(
                "Writing slot $slotId",
                MagicBandDirectProtocol.buildCustomizeAssetDirective(slotId, frames, nextId()),
            )
        }
        enqueueDirective(
            "Playing ${palette.name}",
            MagicBandDirectProtocol.buildPlayCustomAnimationDirective(frames, loopCount = 1, messageId = nextId()),
        )
    }

    private fun nextId(): String = "mm-${nextMsgId++}"

    private fun enqueueDirective(label: String, envelope: ByteArray) {
        mainHandler.post {
            if (gatt == null || rxChar == null) {
                updateState {
                    it.copy(statusText = "Connect a MagicBand+ in Settings first", isError = true)
                }
                return@post
            }
            opQueue.addLast(QueuedOp(label, envelope))
            pumpQueue()
        }
    }

    private fun pumpQueue() {
        val g: BluetoothGatt = gatt ?: return
        val rx: BluetoothGattCharacteristic = rxChar ?: return
        if (writeInFlight) return

        if (chunkQueue.isEmpty()) {
            val nextOp: QueuedOp = opQueue.pollFirst() ?: run {
                updateState {
                    it.copy(
                        phase = Phase.READY,
                        busy = false,
                        statusText = if (currentOpLabel.isNotEmpty()) "Done: $currentOpLabel" else it.statusText,
                        isError = false,
                    )
                }
                return
            }
            currentOpLabel = nextOp.label
            val tid: Int = nextTxnId
            nextTxnId = if (nextTxnId >= 15) 1 else nextTxnId + 1
            val chunks: List<ByteArray> = MagicBandDirectProtocol.frameAmaStream2(
                payload = nextOp.envelope,
                txnId = tid,
                maxWriteBytes = maxWriteBytes,
                requestAck = false,
            )
            chunks.forEach { chunkQueue.addLast(it) }
            updateState {
                it.copy(phase = Phase.BUSY, busy = true, statusText = "${nextOp.label}...", isError = false)
            }
        }

        val chunk: ByteArray = chunkQueue.pollFirst() ?: return
        writeInFlight = true
        mainHandler.removeCallbacks(writeWatchdog)
        mainHandler.postDelayed(writeWatchdog, 6_000L)
        val ok: Boolean = writeCharacteristicCompat(g, rx, chunk)
        if (!ok) {
            writeInFlight = false
            mainHandler.removeCallbacks(writeWatchdog)
            chunkQueue.clear()
            opQueue.clear()
            updateState {
                it.copy(phase = Phase.READY, busy = false, statusText = "BLE write failed — retry", isError = true)
            }
        }
    }

    private fun writeCharacteristicCompat(
        g: BluetoothGatt,
        ch: BluetoothGattCharacteristic,
        bytes: ByteArray,
    ): Boolean {
        return runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                g.writeCharacteristic(ch, bytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == 0
            } else {
                @Suppress("DEPRECATION")
                ch.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                @Suppress("DEPRECATION")
                ch.value = bytes
                @Suppress("DEPRECATION")
                g.writeCharacteristic(ch)
            }
        }.getOrDefault(false)
    }

    private fun enableTxNotifications(g: BluetoothGatt, tx: BluetoothGattCharacteristic) {
        runCatching { g.setCharacteristicNotification(tx, true) }
        val cccd: BluetoothGattDescriptor? = tx.getDescriptor(UUID_CCCD)
        if (cccd == null) {
            markReady(g)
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

    private fun markReady(g: BluetoothGatt) {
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
                statusText = "Connected to $name",
                isError = false,
            )
        }
        readPersonalizedColor()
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
                    closeGattOnly()
                    updateState {
                        it.copy(
                            phase = if (status != BluetoothGatt.GATT_SUCCESS && !wasConnected) Phase.ERROR else Phase.IDLE,
                            connectedAddress = "",
                            connectedName = "",
                            busy = false,
                            statusText = if (status == BluetoothGatt.GATT_SUCCESS) "Disconnected" else "Connection dropped (status $status)",
                            isError = status != BluetoothGatt.GATT_SUCCESS && !wasConnected,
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
                    markReady(g)
                } else if (status == BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION ||
                    status == BluetoothGatt.GATT_INSUFFICIENT_ENCRYPTION
                ) {
                    pendingNotifyEnable = true
                    updateState { it.copy(phase = Phase.BONDING, statusText = "Accept Bluetooth pairing prompt...", isError = false) }
                    runCatching { g.device.createBond() }
                } else {
                    // Proceed anyway so writes can still trigger pairing on devices that allow it.
                    markReady(g)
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
                    updateState {
                        it.copy(phase = Phase.BONDING, busy = false, statusText = "Pairing required — accept Bluetooth prompt", isError = false)
                    }
                    runCatching { g.device.createBond() }
                } else {
                    chunkQueue.clear()
                    opQueue.clear()
                    updateState {
                        it.copy(phase = Phase.READY, busy = false, statusText = "Write rejected (status $status)", isError = true)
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
        val complete: ByteArray = reassembler.feed(packet) ?: return
        val evt = MagicBandDirectProtocol.parseEnvelope(complete) ?: return
        mainHandler.post {
            if (evt.name == "PersonalizedColorStatus") {
                val colors: List<RGB8>? = MagicBandDirectProtocol.parsePersonalizedColorStatus(evt.innerProtobuf)
                if (colors != null) {
                    updateState { it.copy(bandColors = colors) }
                }
            } else if (evt.name == "Ack") {
                updateState { it.copy(statusText = "Band confirmed: $currentOpLabel", isError = false) }
            }
        }
    }

    private inline fun updateState(transform: (State) -> State) {
        _state.value = transform(_state.value)
    }
}
