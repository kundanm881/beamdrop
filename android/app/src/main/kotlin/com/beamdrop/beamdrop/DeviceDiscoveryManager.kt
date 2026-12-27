package com.beamdrop.beamdrop

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.location.LocationManager
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.net.wifi.WpsInfo
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pDevice
import android.net.wifi.p2p.WifiP2pDeviceList
import android.net.wifi.p2p.WifiP2pGroup
import android.net.wifi.p2p.WifiP2pInfo
import android.net.wifi.p2p.WifiP2pManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.nio.charset.StandardCharsets
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean

class DeviceDiscoveryManager(
    private val context: Context,
    private val deviceId: String,
    private var deviceName: String,
    private val onEvent: (String, Map<String, Any?>) -> Unit
) {
    private val nsdManager: NsdManager? =
        context.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private val wifiManager: WifiManager? =
        context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val locationManager: LocationManager? =
        context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
    private val p2pManager: WifiP2pManager? =
        context.getSystemService(Context.WIFI_P2P_SERVICE) as? WifiP2pManager
    private var p2pChannel: WifiP2pManager.Channel? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private var multicastLock: WifiManager.MulticastLock? = null
    private var registeredServiceName: String? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var p2pReceiver: BroadcastReceiver? = null
    private var serverPort: Int = BeamProtocol.DEFAULT_PORT

    private val isLanDiscovering = AtomicBoolean(false)
    private val isP2pDiscovering = AtomicBoolean(false)
    private val isP2pStartPending = AtomicBoolean(false)
    private val isResolving = AtomicBoolean(false)
    private val resolveQueue = ConcurrentLinkedQueue<NsdServiceInfo>()
    private var p2pRetryRunnable: Runnable? = null
    private var lastP2pDiscoveryAttemptMs: Long = 0L

    private val lanPeers = ConcurrentHashMap<String, PeerDevice>()
    private val p2pPeers = ConcurrentHashMap<String, PeerDevice>()
    private val manualPeers = ConcurrentHashMap<String, PeerDevice>()

    private var currentP2pInfo: Map<String, Any?> = mapOf(
        "supported" to (p2pManager != null),
        "enabled" to (wifiManager?.isWifiEnabled == true),
        "connected" to false,
        "isGroupOwner" to false,
        "groupOwnerAddress" to null,
        "networkName" to null,
        "passphrase" to null,
        "clientCount" to 0
    )

    init {
        initWifiDirect()
    }

    private fun initWifiDirect() {
        val manager = p2pManager ?: return
        try {
            initializeP2pChannel(manager)
            val filter = IntentFilter().apply {
                addAction(WifiP2pManager.WIFI_P2P_STATE_CHANGED_ACTION)
                addAction(WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION)
                addAction(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION)
                addAction(WifiP2pManager.WIFI_P2P_DISCOVERY_CHANGED_ACTION)
                addAction(WifiP2pManager.WIFI_P2P_THIS_DEVICE_CHANGED_ACTION)
            }
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(ctx: Context?, intent: Intent?) {
                    handleP2pBroadcast(intent)
                }
            }
            p2pReceiver = receiver
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(receiver, filter)
            }
        } catch (_: Exception) {
            // Wi-Fi Direct may be unavailable on emulators or stripped devices
        }
    }

    private fun initializeP2pChannel(manager: WifiP2pManager) {
        p2pChannel = manager.initialize(context, Looper.getMainLooper()) {
            // Android dropped the P2P binder channel; recreate it on next scan
            p2pChannel = null
            isP2pDiscovering.set(false)
            isP2pStartPending.set(false)
            emitEvent("wifiDirectState", currentP2pInfo)
        }
    }

    private fun ensureP2pChannel(): WifiP2pManager.Channel? {
        val manager = p2pManager ?: return null
        if (p2pChannel == null) {
            initializeP2pChannel(manager)
        }
        return p2pChannel
    }

    @SuppressLint("MissingPermission")
    private fun handleP2pBroadcast(intent: Intent?) {
        val action = intent?.action ?: return
        when (action) {
            WifiP2pManager.WIFI_P2P_STATE_CHANGED_ACTION -> {
                val state = intent.getIntExtra(WifiP2pManager.EXTRA_WIFI_STATE, -1)
                val enabled = state == WifiP2pManager.WIFI_P2P_STATE_ENABLED
                currentP2pInfo = currentP2pInfo.toMutableMap().apply {
                    put("enabled", enabled)
                }
                if (!enabled) {
                    isP2pDiscovering.set(false)
                    isP2pStartPending.set(false)
                    cancelP2pRetry()
                }
                emitEvent("wifiDirectState", currentP2pInfo)
            }

            WifiP2pManager.WIFI_P2P_DISCOVERY_CHANGED_ACTION -> {
                val state = intent.getIntExtra(
                    WifiP2pManager.EXTRA_DISCOVERY_STATE,
                    WifiP2pManager.WIFI_P2P_DISCOVERY_STOPPED
                )
                val discovering = state == WifiP2pManager.WIFI_P2P_DISCOVERY_STARTED
                isP2pDiscovering.set(discovering)
                if (discovering) {
                    isP2pStartPending.set(false)
                }
                emitEvent(
                    "discoveryState",
                    mapOf(
                        "lanDiscovering" to isLanDiscovering.get(),
                        "p2pDiscovering" to discovering
                    )
                )
            }

            WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION -> {
                val channel = ensureP2pChannel() ?: return
                try {
                    p2pManager?.requestPeers(channel) { list: WifiP2pDeviceList? ->
                        updateP2pPeers(list)
                    }
                } catch (_: SecurityException) {
                    emitError("Permission required to read Wi-Fi Direct peers.")
                }
            }

            WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION -> {
                val channel = ensureP2pChannel() ?: return
                try {
                    p2pManager?.requestConnectionInfo(channel) { info: WifiP2pInfo? ->
                        updateP2pConnectionInfo(info)
                    }
                } catch (_: SecurityException) {
                    // Ignored when permission missing
                }
            }

            WifiP2pManager.WIFI_P2P_THIS_DEVICE_CHANGED_ACTION -> {
                emitEvent("wifiDirectState", currentP2pInfo)
            }
        }
    }

    private fun updateP2pPeers(list: WifiP2pDeviceList?) {
        p2pPeers.clear()
        val now = System.currentTimeMillis()
        list?.deviceList?.forEach { device ->
            val statusStr = when (device.status) {
                WifiP2pDevice.CONNECTED -> "connected"
                WifiP2pDevice.INVITED -> "invited"
                WifiP2pDevice.FAILED -> "failed"
                else -> "available"
            }
            val peerId = "p2p_${device.deviceAddress}"
            val goAddress = if (device.status == WifiP2pDevice.CONNECTED) {
                (currentP2pInfo["groupOwnerAddress"] as? String) ?: ""
            } else ""

            p2pPeers[peerId] = PeerDevice(
                id = peerId,
                name = device.deviceName.ifBlank { "Android Device" },
                ip = goAddress,
                port = BeamProtocol.DEFAULT_PORT,
                transport = "wifi_direct",
                deviceAddress = device.deviceAddress,
                status = statusStr,
                lastSeenMs = now,
                isGroupOwner = device.isGroupOwner
            )
        }
        emitPeersChanged()
    }

    private fun updateP2pConnectionInfo(info: WifiP2pInfo?) {
        val connected = info?.groupFormed == true
        val isGo = info?.isGroupOwner == true
        val goIp = info?.groupOwnerAddress?.hostAddress
        val updated = currentP2pInfo.toMutableMap().apply {
            put("supported", p2pManager != null)
            put("enabled", currentP2pInfo["enabled"] == true)
            put("connected", connected)
            put("isGroupOwner", isGo)
            put("groupOwnerAddress", goIp)
            if (!connected) {
                put("networkName", null)
                put("passphrase", null)
                put("clientCount", 0)
            }
        }
        currentP2pInfo = updated

        if (connected && !goIp.isNullOrBlank()) {
            // Update connected peer IP or create a direct Group Owner peer entry so clients can send immediately
            if (!isGo) {
                var matchedGo = false
                p2pPeers.replaceAll { _, peer ->
                    if (peer.status == "connected" && peer.ip.isBlank()) {
                        matchedGo = true
                        peer.copy(ip = goIp)
                    } else {
                        if (peer.ip == goIp) matchedGo = true
                        peer
                    }
                }
                if (!matchedGo) {
                    val hostPeerId = "p2p_go_$goIp"
                    p2pPeers[hostPeerId] = PeerDevice(
                        id = hostPeerId,
                        name = (currentP2pInfo["networkName"] as? String) ?: "Wi-Fi Direct Host",
                        ip = goIp,
                        port = BeamProtocol.DEFAULT_PORT,
                        transport = "wifi_direct",
                        status = "connected",
                        lastSeenMs = System.currentTimeMillis(),
                        isGroupOwner = true
                    )
                }
            }
            if (isLanDiscovering.get()) {
                restartNsdRegistration()
            }
            requestGroupInfo()
        } else {
            p2pPeers.entries.removeIf { it.key.startsWith("p2p_go_") }
        }
        emitEvent("wifiDirectState", currentP2pInfo)
        emitPeersChanged()
    }

    @SuppressLint("MissingPermission")
    fun requestGroupInfo() {
        val manager = p2pManager ?: return
        val channel = ensureP2pChannel() ?: return
        try {
            manager.requestGroupInfo(channel) { group: WifiP2pGroup? ->
                if (group == null) return@requestGroupInfo
                val clients = group.clientList?.size ?: 0
                val ownerName = group.owner?.deviceName?.takeIf { it.isNotBlank() }
                val updated = currentP2pInfo.toMutableMap().apply {
                    put("connected", true)
                    put("isGroupOwner", group.isGroupOwner)
                    put("networkName", group.networkName)
                    put("passphrase", group.passphrase)
                    put("clientCount", clients)
                }
                currentP2pInfo = updated

                // Update Group Owner peer display name if client
                if (!group.isGroupOwner) {
                    val goIp = currentP2pInfo["groupOwnerAddress"] as? String
                    if (!goIp.isNullOrBlank()) {
                        val hostPeerId = "p2p_go_$goIp"
                        if (p2pPeers.containsKey(hostPeerId)) {
                            p2pPeers[hostPeerId] = p2pPeers[hostPeerId]!!.copy(
                                name = ownerName ?: group.networkName ?: "Wi-Fi Direct Host"
                            )
                        }
                    }
                }
                emitEvent("wifiDirectState", currentP2pInfo)
                emitPeersChanged()
            }
        } catch (_: SecurityException) {
            // Ignored when permission missing
        }
    }

    fun updateDeviceName(newName: String) {
        val cleaned = newName.trim().ifBlank { "BeamDrop Device" }
        if (cleaned == deviceName) return
        deviceName = cleaned
        if (registrationListener != null) {
            restartNsdRegistration()
        }
    }

    fun setServerPort(port: Int) {
        serverPort = port
    }

    fun startDiscovery(mode: String = "all") {
        if (mode == "all" || mode == "lan") {
            startLanRegistration()
            startLanDiscovery()
        }
        if (mode == "all" || mode == "wifi_direct") {
            startWifiDirectDiscovery()
        } else if (mode == "lan") {
            stopWifiDirectDiscovery()
        }
    }

    fun stopDiscovery() {
        stopLanDiscovery()
        stopLanRegistration()
        stopWifiDirectDiscovery()
    }

    fun startAdvertisingOnly() {
        startLanRegistration()
    }

    private fun acquireMulticastLock() {
        try {
            if (multicastLock == null) {
                multicastLock = wifiManager?.createMulticastLock("BeamDropMulticastLock")?.apply {
                    setReferenceCounted(false)
                }
            }
            if (multicastLock?.isHeld == false) {
                multicastLock?.acquire()
            }
        } catch (_: Exception) {
            // Some networks/devices disallow multicast lock
        }
    }

    private fun releaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Exception) {
            // Ignore release errors
        }
    }

    private fun startLanRegistration() {
        val manager = nsdManager ?: return
        if (registrationListener != null) return

        val safeServiceName = "BeamDrop-${deviceId.take(6)}"
        val serviceInfo = NsdServiceInfo().apply {
            serviceName = safeServiceName
            serviceType = BeamProtocol.SERVICE_TYPE
            port = serverPort
            setAttribute("id", deviceId)
            setAttribute("name", deviceName.take(48))
            setAttribute("v", BeamProtocol.PROTOCOL_VERSION.toString())
        }

        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo?) {
                registeredServiceName = info?.serviceName ?: safeServiceName
                emitEvent(
                    "discoveryState",
                    mapOf("lanAdvertising" to true, "lanDiscovering" to isLanDiscovering.get())
                )
            }

            override fun onRegistrationFailed(info: NsdServiceInfo?, errorCode: Int) {
                registrationListener = null
                emitEvent(
                    "discoveryState",
                    mapOf(
                        "lanAdvertising" to false,
                        "lanDiscovering" to isLanDiscovering.get(),
                        "error" to "NSD registration failed (code $errorCode)"
                    )
                )
            }

            override fun onServiceUnregistered(info: NsdServiceInfo?) {
                registeredServiceName = null
                emitEvent(
                    "discoveryState",
                    mapOf("lanAdvertising" to false, "lanDiscovering" to isLanDiscovering.get())
                )
            }

            override fun onUnregistrationFailed(info: NsdServiceInfo?, errorCode: Int) {
                registeredServiceName = null
            }
        }

        registrationListener = listener
        try {
            manager.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: Exception) {
            registrationListener = null
            emitError("Could not advertise on LAN: ${e.message}")
        }
    }

    private fun stopLanRegistration() {
        val listener = registrationListener ?: return
        registrationListener = null
        try {
            nsdManager?.unregisterService(listener)
        } catch (_: Exception) {
            // Already unregistered
        }
    }

    private fun restartNsdRegistration() {
        stopLanRegistration()
        startLanRegistration()
    }

    private fun startLanDiscovery() {
        val manager = nsdManager ?: return
        if (isLanDiscovering.getAndSet(true)) return
        acquireMulticastLock()

        val listener = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {
                isLanDiscovering.set(false)
                discoveryListener = null
                emitEvent(
                    "discoveryState",
                    mapOf(
                        "lanDiscovering" to false,
                        "p2pDiscovering" to isP2pDiscovering.get(),
                        "error" to "LAN discovery failed (code $errorCode)"
                    )
                )
            }

            override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) {
                isLanDiscovering.set(false)
                discoveryListener = null
            }

            override fun onDiscoveryStarted(serviceType: String?) {
                emitEvent(
                    "discoveryState",
                    mapOf("lanDiscovering" to true, "p2pDiscovering" to isP2pDiscovering.get())
                )
            }

            override fun onDiscoveryStopped(serviceType: String?) {
                isLanDiscovering.set(false)
                emitEvent(
                    "discoveryState",
                    mapOf("lanDiscovering" to false, "p2pDiscovering" to isP2pDiscovering.get())
                )
            }

            override fun onServiceFound(service: NsdServiceInfo?) {
                val info = service ?: return
                if (!info.serviceType.contains("_beamdrop._tcp")) return
                if (info.serviceName == registeredServiceName) return
                resolveQueue.offer(info)
                processNextResolve()
            }

            override fun onServiceLost(service: NsdServiceInfo?) {
                val lostName = service?.serviceName ?: return
                val removed = lanPeers.entries.removeIf { it.value.id == lostName || it.key == lostName }
                if (removed) emitPeersChanged()
            }
        }

        discoveryListener = listener
        try {
            manager.discoverServices(BeamProtocol.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: Exception) {
            isLanDiscovering.set(false)
            discoveryListener = null
            emitError("Could not start LAN discovery: ${e.message}")
        }
    }

    private fun stopLanDiscovery() {
        val listener = discoveryListener ?: return
        discoveryListener = null
        isLanDiscovering.set(false)
        resolveQueue.clear()
        try {
            nsdManager?.stopServiceDiscovery(listener)
        } catch (_: Exception) {
            // Already stopped
        }
        releaseMulticastLock()
    }

    @Suppress("DEPRECATION")
    private fun processNextResolve() {
        if (!isResolving.compareAndSet(false, true)) return
        val next = resolveQueue.poll()
        if (next == null) {
            isResolving.set(false)
            return
        }
        val manager = nsdManager
        if (manager == null) {
            isResolving.set(false)
            return
        }
        try {
            manager.resolveService(next, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo?, errorCode: Int) {
                    isResolving.set(false)
                    processNextResolve()
                }

                override fun onServiceResolved(serviceInfo: NsdServiceInfo?) {
                    try {
                        val resolved = serviceInfo ?: return
                        val host = resolved.host?.hostAddress ?: return
                        val attrs = resolved.attributes ?: emptyMap()
                        val peerId = attrs["id"]?.let { String(it, StandardCharsets.UTF_8) }
                            ?: resolved.serviceName
                        if (peerId == deviceId) return

                        val peerName = attrs["name"]?.let { String(it, StandardCharsets.UTF_8) }
                            ?.takeIf { it.isNotBlank() }
                            ?: resolved.serviceName

                        lanPeers[peerId] = PeerDevice(
                            id = peerId,
                            name = peerName,
                            ip = host,
                            port = if (resolved.port > 0) resolved.port else BeamProtocol.DEFAULT_PORT,
                            transport = "lan",
                            status = "available",
                            lastSeenMs = System.currentTimeMillis()
                        )
                        emitPeersChanged()
                    } finally {
                        isResolving.set(false)
                        processNextResolve()
                    }
                }
            })
        } catch (_: Exception) {
            isResolving.set(false)
            processNextResolve()
        }
    }

    @SuppressLint("MissingPermission")
    fun startWifiDirectDiscovery(attempt: Int = 0, forceRestart: Boolean = false) {
        val manager = p2pManager ?: return
        val channel = ensureP2pChannel() ?: return

        // Avoid spamming discoverPeers() if Wi-Fi is off — many OEMs return BUSY instead of ERROR
        if (wifiManager?.isWifiEnabled == false) {
            isP2pDiscovering.set(false)
            isP2pStartPending.set(false)
            emitEvent(
                "discoveryState",
                mapOf(
                    "lanDiscovering" to isLanDiscovering.get(),
                    "p2pDiscovering" to false,
                    "p2pError" to "Turn on Wi-Fi to scan with Wi-Fi Direct."
                )
            )
            return
        }

        // On Android 12 and below, Wi-Fi Direct peer discovery requires Location to be turned on
        if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.S_V2 && !isLocationEnabled()) {
            emitEvent(
                "discoveryState",
                mapOf(
                    "lanDiscovering" to isLanDiscovering.get(),
                    "p2pDiscovering" to false,
                    "p2pError" to "Turn on Location (GPS) to scan with Wi-Fi Direct."
                )
            )
            return
        }

        // Always fetch any already-cached P2P peers immediately
        try {
            manager.requestPeers(channel) { list: WifiP2pDeviceList? ->
                updateP2pPeers(list)
            }
        } catch (_: SecurityException) {
            emitError("Grant Nearby Devices / Location permission to use Wi-Fi Direct.")
            return
        }

        // If already scanning or a call is in flight (within throttle window), don't re-trigger BUSY
        val now = System.currentTimeMillis()
        if (!forceRestart && attempt == 0) {
            if (isP2pDiscovering.get()) {
                emitEvent(
                    "discoveryState",
                    mapOf("lanDiscovering" to isLanDiscovering.get(), "p2pDiscovering" to true)
                )
                return
            }
            if (isP2pStartPending.get() || (now - lastP2pDiscoveryAttemptMs) < 1500L) {
                return
            }
        }

        cancelP2pRetry()
        isP2pStartPending.set(true)
        lastP2pDiscoveryAttemptMs = now

        try {
            manager.discoverPeers(channel, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    isP2pStartPending.set(false)
                    isP2pDiscovering.set(true)
                    emitEvent(
                        "discoveryState",
                        mapOf("lanDiscovering" to isLanDiscovering.get(), "p2pDiscovering" to true)
                    )
                }

                override fun onFailure(reason: Int) {
                    isP2pStartPending.set(false)
                    if (reason == WifiP2pManager.BUSY && attempt < 2) {
                        // Framework is often busy briefly right after launch, mode switch, or previous scan.
                        // Clear any stuck scan and retry with backoff before surfacing an error.
                        val delayMs = if (attempt == 0) 1200L else 2400L
                        val retry = Runnable {
                            if (attempt == 1) {
                                try {
                                    manager.stopPeerDiscovery(channel, object : WifiP2pManager.ActionListener {
                                        override fun onSuccess() {
                                            mainHandler.postDelayed(
                                                { startWifiDirectDiscovery(attempt + 1, forceRestart = true) },
                                                400L
                                            )
                                        }

                                        override fun onFailure(stopReason: Int) {
                                            startWifiDirectDiscovery(attempt + 1, forceRestart = true)
                                        }
                                    })
                                } catch (_: Exception) {
                                    startWifiDirectDiscovery(attempt + 1, forceRestart = true)
                                }
                            } else {
                                startWifiDirectDiscovery(attempt + 1, forceRestart = true)
                            }
                        }
                        p2pRetryRunnable = retry
                        mainHandler.postDelayed(retry, delayMs)
                        return
                    }

                    isP2pDiscovering.set(false)
                    emitEvent(
                        "discoveryState",
                        mapOf(
                            "lanDiscovering" to isLanDiscovering.get(),
                            "p2pDiscovering" to false,
                            "p2pError" to p2pFailureText(reason)
                        )
                    )
                }
            })
        } catch (_: SecurityException) {
            isP2pStartPending.set(false)
            emitError("Grant Nearby Devices / Location permission to use Wi-Fi Direct.")
        }
    }

    private fun cancelP2pRetry() {
        p2pRetryRunnable?.let { mainHandler.removeCallbacks(it) }
        p2pRetryRunnable = null
    }

    private fun isLocationEnabled(): Boolean {
        val lm = locationManager ?: return true
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            lm.isLocationEnabled
        } else {
            @Suppress("DEPRECATION")
            lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        }
    }

    @SuppressLint("MissingPermission")
    fun stopWifiDirectDiscovery() {
        cancelP2pRetry()
        val manager = p2pManager ?: return
        val channel = p2pChannel ?: return
        isP2pDiscovering.set(false)
        isP2pStartPending.set(false)
        try {
            manager.stopPeerDiscovery(channel, null)
        } catch (_: Exception) {
            // Ignore
        }
    }

    @SuppressLint("MissingPermission")
    fun connectWifiDirectPeer(
        deviceAddress: String,
        attempt: Int = 0,
        callback: (Boolean, String?) -> Unit
    ) {
        val manager = p2pManager
        val channel = ensureP2pChannel()
        if (manager == null || channel == null) {
            callback(false, "Wi-Fi Direct is not supported on this device.")
            return
        }
        cancelP2pRetry()

        val performConnect = {
            val config = WifiP2pConfig().apply {
                this.deviceAddress = deviceAddress
                wps.setup = WpsInfo.PBC
            }
            try {
                manager.connect(channel, config, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {
                        callback(true, null)
                    }

                    override fun onFailure(reason: Int) {
                        if (reason == WifiP2pManager.BUSY && attempt < 1) {
                            try {
                                manager.cancelConnect(channel, object : WifiP2pManager.ActionListener {
                                    override fun onSuccess() {
                                        mainHandler.postDelayed(
                                            { connectWifiDirectPeer(deviceAddress, attempt + 1, callback) },
                                            800L
                                        )
                                    }

                                    override fun onFailure(cancelReason: Int) {
                                        mainHandler.postDelayed(
                                            { connectWifiDirectPeer(deviceAddress, attempt + 1, callback) },
                                            800L
                                        )
                                    }
                                })
                            } catch (_: Exception) {
                                callback(false, p2pFailureText(reason))
                            }
                            return
                        }
                        callback(false, "Wi-Fi Direct connect failed: ${p2pFailureText(reason)}")
                    }
                })
            } catch (_: SecurityException) {
                callback(false, "Missing Nearby Devices / Location permission.")
            }
        }

        // Stop active peer discovery first — many Android devices return BUSY if you connect while scanning
        if (isP2pDiscovering.get() && attempt == 0) {
            isP2pDiscovering.set(false)
            isP2pStartPending.set(false)
            try {
                manager.stopPeerDiscovery(channel, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {
                        mainHandler.postDelayed({ performConnect() }, 250L)
                    }

                    override fun onFailure(reason: Int) {
                        performConnect()
                    }
                })
            } catch (_: Exception) {
                performConnect()
            }
        } else {
            performConnect()
        }
    }

    @SuppressLint("MissingPermission")
    fun createWifiDirectGroup(
        attempt: Int = 0,
        callback: (Boolean, String?) -> Unit
    ) {
        val manager = p2pManager
        val channel = ensureP2pChannel()
        if (manager == null || channel == null) {
            callback(false, "Wi-Fi Direct is not supported on this device.")
            return
        }
        if (wifiManager?.isWifiEnabled == false) {
            callback(false, "Turn on Wi-Fi first to create a Wi-Fi Direct group.")
            return
        }
        if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.S_V2 && !isLocationEnabled()) {
            callback(false, "Turn on Location (GPS) first to create a Wi-Fi Direct group.")
            return
        }

        cancelP2pRetry()

        val performCreate = {
            try {
                manager.createGroup(channel, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {
                        // Fetch group SSID, passphrase, and Group Owner IP right away
                        mainHandler.postDelayed({
                            try {
                                manager.requestConnectionInfo(channel) { info: WifiP2pInfo? ->
                                    updateP2pConnectionInfo(info)
                                }
                                requestGroupInfo()
                            } catch (_: SecurityException) {
                                // Ignored
                            }
                        }, 350L)
                        callback(true, null)
                    }

                    override fun onFailure(reason: Int) {
                        if (reason == WifiP2pManager.BUSY && attempt < 1) {
                            // Clear any stale group and retry once
                            try {
                                manager.removeGroup(channel, object : WifiP2pManager.ActionListener {
                                    override fun onSuccess() {
                                        mainHandler.postDelayed(
                                            { createWifiDirectGroup(attempt + 1, callback) },
                                            650L
                                        )
                                    }

                                    override fun onFailure(removeReason: Int) {
                                        mainHandler.postDelayed(
                                            { createWifiDirectGroup(attempt + 1, callback) },
                                            650L
                                        )
                                    }
                                })
                            } catch (_: Exception) {
                                callback(false, p2pFailureText(reason))
                            }
                            return
                        }
                        callback(false, p2pFailureText(reason))
                    }
                })
            } catch (_: SecurityException) {
                callback(false, "Grant Nearby Devices / Location permission to create Wi-Fi Direct.")
            } catch (e: Exception) {
                callback(false, e.message ?: "Failed to create Wi-Fi Direct group.")
            }
        }

        // Stop any active peer scan first so createGroup() doesn't collide and return BUSY
        if (isP2pDiscovering.get() && attempt == 0) {
            isP2pDiscovering.set(false)
            isP2pStartPending.set(false)
            try {
                manager.stopPeerDiscovery(channel, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {
                        mainHandler.postDelayed({ performCreate() }, 250L)
                    }

                    override fun onFailure(reason: Int) {
                        performCreate()
                    }
                })
            } catch (_: Exception) {
                performCreate()
            }
        } else {
            performCreate()
        }
    }

    fun disconnectWifiDirect(callback: (Boolean) -> Unit) {
        val manager = p2pManager
        val channel = p2pChannel
        if (manager == null || channel == null) {
            callback(false)
            return
        }
        cancelP2pRetry()
        try {
            manager.removeGroup(channel, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    currentP2pInfo = currentP2pInfo.toMutableMap().apply {
                        put("connected", false)
                        put("isGroupOwner", false)
                        put("groupOwnerAddress", null)
                        put("networkName", null)
                        put("passphrase", null)
                        put("clientCount", 0)
                    }
                    p2pPeers.entries.removeIf { it.key.startsWith("p2p_go_") }
                    emitEvent("wifiDirectState", currentP2pInfo)
                    emitPeersChanged()
                    callback(true)
                }

                override fun onFailure(reason: Int) {
                    callback(false)
                }
            })
        } catch (_: Exception) {
            callback(false)
        }
    }

    fun addManualPeer(name: String, ip: String, port: Int): PeerDevice {
        val id = "manual_${ip}_$port"
        val peer = PeerDevice(
            id = id,
            name = name.trim().ifBlank { ip },
            ip = ip.trim(),
            port = if (port in 1..65535) port else BeamProtocol.DEFAULT_PORT,
            transport = "manual",
            status = "available",
            lastSeenMs = System.currentTimeMillis()
        )
        manualPeers[id] = peer
        emitPeersChanged()
        return peer
    }

    fun removeManualPeer(id: String) {
        if (manualPeers.remove(id) != null) {
            emitPeersChanged()
        }
    }

    fun getPeersList(): List<Map<String, Any?>> {
        val merged = LinkedHashMap<String, PeerDevice>()
        // Prioritize LAN peers with known IPs, then Wi-Fi Direct, then manual entries
        lanPeers.values.forEach { merged[it.id] = it }
        p2pPeers.values.forEach { merged[it.id] = it }
        manualPeers.values.forEach { merged[it.id] = it }
        return merged.values
            .sortedWith(compareByDescending<PeerDevice> { it.status == "connected" }.thenBy { it.name.lowercase() })
            .map { it.toMap() }
    }

    fun isConnectedPeer(ip: String, peerId: String? = null): Boolean {
        val normalizedIp = BeamProtocol.normalizeIp(ip)
        val hasIp = normalizedIp.isNotEmpty() && normalizedIp != "0.0.0.0"
        val hasId = !peerId.isNullOrBlank()
        if (!hasIp && !hasId) return false

        val connectedP2p = currentP2pInfo["connected"] == true
        val goIp = BeamProtocol.normalizeIp(currentP2pInfo["groupOwnerAddress"] as? String)
        if (connectedP2p && hasIp && goIp == normalizedIp) return true

        val matches: (PeerDevice) -> Boolean = { peer ->
            val peerIp = BeamProtocol.normalizeIp(peer.ip)
            (hasIp && peerIp.isNotEmpty() && peerIp == normalizedIp) ||
                (hasId && peer.id == peerId)
        }
        return manualPeers.values.any(matches) ||
            lanPeers.values.any(matches) ||
            p2pPeers.values.any { it.status == "connected" && matches(it) }
    }

    fun getWifiDirectState(): Map<String, Any?> = currentP2pInfo

    fun buildConnectionUri(): String {
        val ip = BeamProtocol.primaryIp()
        val encodedName = java.net.URLEncoder.encode(deviceName, "UTF-8")
        return "beamdrop://connect?ip=$ip&port=$serverPort&name=$encodedName&id=$deviceId"
    }

    private fun p2pFailureText(reason: Int): String = when (reason) {
        WifiP2pManager.P2P_UNSUPPORTED -> "Wi-Fi Direct is not supported on this device."
        WifiP2pManager.BUSY ->
            "Wi-Fi Direct is busy. Turn off Mobile Hotspot or toggle Wi-Fi off and on, then retry."
        WifiP2pManager.ERROR ->
            "Wi-Fi Direct error. Make sure Wi-Fi and Nearby permissions are enabled."
        else -> "Wi-Fi Direct error (code $reason)"
    }

    private fun emitPeersChanged() {
        emitEvent("peers", mapOf("peers" to getPeersList()))
    }

    private fun emitError(message: String) {
        emitEvent("error", mapOf("message" to message))
    }

    private fun emitEvent(type: String, payload: Map<String, Any?>) {
        onEvent(type, payload)
    }

    fun destroy() {
        cancelP2pRetry()
        mainHandler.removeCallbacksAndMessages(null)
        stopDiscovery()
        p2pReceiver?.let {
            try {
                context.unregisterReceiver(it)
            } catch (_: Exception) {
                // Already unregistered
            }
            p2pReceiver = null
        }
    }
}
