package com.beamdrop.beamdrop

import android.content.Context
import android.content.SharedPreferences
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject

/**
 * Process-scoped Kotlin core owning BeamDrop's permanent unique Device ID,
 * local TCP server, NSD/Wi-Fi Direct discovery, SQLite database, notifications,
 * app browser, and background service lifecycle.
 */
class BeamDropRuntime private constructor(private val appContext: Context) {

    companion object {
        @Volatile
        private var instance: BeamDropRuntime? = null

        fun get(context: Context): BeamDropRuntime {
            val existing = instance
            if (existing != null) return existing
            return synchronized(this) {
                instance ?: BeamDropRuntime(context.applicationContext).also {
                    instance = it
                }
            }
        }

        fun peek(): BeamDropRuntime? = instance

        fun shutdownIfIdle() {
            synchronized(this) {
                instance?.shutdown()
                instance = null
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val backgroundExecutor = Executors.newSingleThreadExecutor()

    val prefs: SharedPreferences =
        appContext.getSharedPreferences(BeamProtocol.PREFS_NAME, Context.MODE_PRIVATE)

    /** Permanent, unique device identifier (`BD-XXXX-XXXX-XXXX`). */
    val deviceId: String = BeamProtocol.resolveStableDeviceId(appContext, prefs)

    @Volatile
    var deviceName: String = run {
        val defaultName =
            "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
                .trim()
                .ifBlank { "Android Device" }
        prefs.getString(BeamProtocol.KEY_DEVICE_NAME, defaultName) ?: defaultName
    }
        private set

    @Volatile
    var profileBio: String = prefs.getString(BeamProtocol.KEY_PROFILE_BIO, "") ?: ""
        private set

    @Volatile
    var profileAvatar: String =
        prefs.getString(BeamProtocol.KEY_PROFILE_AVATAR, "person") ?: "person"
        private set

    @Volatile
    var profileColor: Int = prefs.getInt(BeamProtocol.KEY_PROFILE_COLOR, 0xFF0E7490.toInt())
        private set

    val appBrowser: AppBrowserManager = AppBrowserManager(appContext)
    val mediaThumbnails: MediaThumbnailHelper = MediaThumbnailHelper(appContext)
    val chatNotifications: ChatNotificationHelper = ChatNotificationHelper(appContext)
    val chatDb: ChatDatabase = ChatDatabase(appContext)
    val engineHost: BeamDropEngineHost by lazy { BeamDropEngineHost(appContext, this) }
    val discoveryManager: DeviceDiscoveryManager
    val transferEngine: TransferEngine
    val internetSignaling: InternetSignalingClient

    private val probeExecutor = Executors.newCachedThreadPool()
    private val pendingDeviceConnects =
        ConcurrentHashMap<String, MutableList<(Map<String, Any?>) -> Unit>>()

    @Volatile
    var isUiResumed: Boolean = false

    @Volatile
    var activeChatPeerId: String? = null

    private val connectedPeerIds = ConcurrentHashMap.newKeySet<String>()
    private val connectedPeerIps = ConcurrentHashMap.newKeySet<String>()

    @Volatile
    private var uiEventListener: ((String, Map<String, Any?>) -> Unit)? = null

    @Volatile
    private var serviceStateListener: ((String) -> Unit)? = null

    private val pendingChatMessages = mutableListOf<Map<String, Any?>>()
    private var serverStarted = false

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    init {
        discoveryManager = DeviceDiscoveryManager(
            context = appContext,
            deviceId = deviceId,
            deviceName = deviceName,
            onEvent = ::dispatchEvent
        )
        transferEngine = TransferEngine(
            context = appContext,
            prefs = prefs,
            appBrowser = appBrowser,
            deviceId = deviceId,
            deviceName = deviceName,
            onEvent = ::dispatchEvent,
            onTransferStateActive = ::setTransferLocksActive,
            isPeerConnected = ::isKnownConnectedPeer
        )
        internetSignaling = InternetSignalingClient(
            selfDeviceId = deviceId,
            getDeviceName = { deviceName },
            getLocalPort = { transferEngine.listeningPort },
            onPacket = ::handleIncomingInternetPacket
        )
        ensureServerStarted()
        internetSignaling.start()
    }

    fun resolveCanonicalPeerId(
        rawPeerId: String?,
        rawPeerIp: String?,
        peerName: String? = null,
        peerPort: Int = BeamProtocol.DEFAULT_PORT,
        transport: String = "lan",
        persistPeer: Boolean = true
    ): String {
        val cleanId = rawPeerId?.trim().orEmpty()
        val cleanIp = BeamProtocol.normalizeIp(rawPeerIp)
        val canonical = when {
            cleanId.isNotEmpty() -> cleanId
            cleanIp.isNotEmpty() && cleanIp != "0.0.0.0" ->
                chatDb.findPeerIdByIp(cleanIp) ?: cleanIp
            else -> ""
        }
        val canPersist = persistPeer && canonical.isNotEmpty() &&
            (transport == "internet" || (cleanIp.isNotEmpty() && cleanIp != "0.0.0.0"))
        if (canPersist) {
            val existing = chatDb.findPeerById(canonical)
            val resolvedName = peerName?.trim()?.ifEmpty { null }
                ?: (existing?.get("name") as? String)
                ?: if (cleanIp.isNotEmpty() && cleanIp != "0.0.0.0") cleanIp else canonical
            val resolvedIp = if (cleanIp.isNotEmpty() && cleanIp != "0.0.0.0") {
                cleanIp
            } else {
                (existing?.get("ip") as? String) ?: "0.0.0.0"
            }
            val resolvedPort = if (peerPort in 1..65535) {
                peerPort
            } else {
                ((existing?.get("port") as? Number)?.toInt()) ?: BeamProtocol.DEFAULT_PORT
            }
            chatDb.upsertPeer(
                deviceId = canonical,
                name = resolvedName,
                ip = resolvedIp,
                port = resolvedPort,
                transport = transport
            )
            connectedPeerIds.add(canonical)
            if (resolvedIp.isNotEmpty() && resolvedIp != "0.0.0.0") {
                connectedPeerIps.add(resolvedIp)
            }
        }
        return canonical
    }

    fun markPeerConnected(peerId: String?, ip: String?) {
        val cleanId = peerId?.trim().orEmpty()
        val cleanIp = BeamProtocol.normalizeIp(ip)
        if (cleanId.isNotEmpty()) connectedPeerIds.add(cleanId)
        if (cleanIp.isNotEmpty() && cleanIp != "0.0.0.0") connectedPeerIps.add(cleanIp)
    }

    private fun isKnownConnectedPeer(ip: String, peerId: String?): Boolean {
        val cleanId = peerId?.trim().orEmpty()
        val normalized = BeamProtocol.normalizeIp(ip)
        if (cleanId.isNotEmpty() && (activeChatPeerId == cleanId || connectedPeerIds.contains(cleanId) || chatDb.findPeerById(cleanId) != null)) {
            return true
        }
        if (normalized.isEmpty() || normalized == "0.0.0.0") return false
        return activeChatPeerId == normalized ||
            connectedPeerIps.contains(normalized) ||
            discoveryManager.isConnectedPeer(normalized, peerId) ||
            transferEngine.hasHistoryWithIp(normalized)
    }

    fun isBackgroundEnabled(): Boolean =
        prefs.getBoolean(BeamProtocol.KEY_BACKGROUND_ENABLED, true)

    fun setBackgroundEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(BeamProtocol.KEY_BACKGROUND_ENABLED, enabled).apply()
    }

    fun getThemeMode(): String =
        prefs.getString(BeamProtocol.KEY_THEME_MODE, "system") ?: "system"

    fun setThemeMode(mode: String): String {
        val clean = when (mode.trim().lowercase()) {
            "light" -> "light"
            "dark" -> "dark"
            else -> "system"
        }
        prefs.edit().putString(BeamProtocol.KEY_THEME_MODE, clean).apply()
        return clean
    }

    fun getIncludeSystemApps(): Boolean =
        prefs.getBoolean(BeamProtocol.KEY_INCLUDE_SYSTEM_APPS, false)

    fun setIncludeSystemApps(include: Boolean): Boolean {
        prefs.edit().putBoolean(BeamProtocol.KEY_INCLUDE_SYSTEM_APPS, include).apply()
        return include
    }

    fun ensureServerStarted() {
        synchronized(this) {
            if (serverStarted) return
            serverStarted = true
        }
        backgroundExecutor.execute {
            val port = transferEngine.startServer()
            discoveryManager.setServerPort(port)
            discoveryManager.startAdvertisingOnly()
            serviceStateListener?.invoke("Listening locally on port $port")
        }
    }

    fun updateProfile(
        rawName: String?,
        rawBio: String?,
        rawAvatar: String?,
        rawColor: Int?
    ) {
        val editor = prefs.edit()
        if (!rawName.isNullOrBlank()) {
            val updatedName = rawName.trim().take(36)
            deviceName = updatedName
            editor.putString(BeamProtocol.KEY_DEVICE_NAME, updatedName)
            discoveryManager.updateDeviceName(updatedName)
            transferEngine.updateDeviceName(updatedName)
        }
        if (rawBio != null) {
            val updatedBio = rawBio.trim().take(60)
            profileBio = updatedBio
            editor.putString(BeamProtocol.KEY_PROFILE_BIO, updatedBio)
        }
        if (!rawAvatar.isNullOrBlank()) {
            val updatedAvatar = rawAvatar.trim().take(32)
            profileAvatar = updatedAvatar
            editor.putString(BeamProtocol.KEY_PROFILE_AVATAR, updatedAvatar)
        }
        if (rawColor != null) {
            profileColor = rawColor
            editor.putInt(BeamProtocol.KEY_PROFILE_COLOR, rawColor)
        }
        editor.apply()
    }

    fun attachUiListener(listener: ((String, Map<String, Any?>) -> Unit)?) {
        uiEventListener = listener
    }

    fun attachServiceStateListener(listener: ((String) -> Unit)?) {
        serviceStateListener = listener
    }

    fun updateServiceStatus(text: String) {
        if (text.isNotBlank()) {
            serviceStateListener?.invoke(text)
        }
    }

    fun consumePendingChatMessages(): List<Map<String, Any?>> {
        return synchronized(pendingChatMessages) {
            val copy = pendingChatMessages.toList()
            pendingChatMessages.clear()
            copy
        }
    }

    fun dispatchEvent(type: String, payload: Map<String, Any?>) {
        var outgoing = payload
        when (type) {
            "peerInfo" -> {
                val peerIp = BeamProtocol.normalizeIp(payload["localIp"] as? String)
                val peerPort = (payload["localPort"] as? Number)?.toInt() ?: BeamProtocol.DEFAULT_PORT
                val peerName = (payload["name"] as? String)?.trim().orEmpty()
                val rawPeerId = (payload["deviceId"] as? String)?.trim()
                val transport = (payload["transport"] as? String)?.ifBlank { "lan" } ?: "lan"
                val peerId = resolveCanonicalPeerId(
                    rawPeerId = rawPeerId,
                    rawPeerIp = peerIp,
                    peerName = peerName,
                    peerPort = peerPort,
                    transport = transport
                )
                outgoing = payload.toMutableMap().apply {
                    put("deviceId", peerId)
                    put("transport", transport)
                }
            }

            "chatMessage" -> {
                val peerIp = BeamProtocol.normalizeIp(payload["peerIp"] as? String)
                val peerName = (payload["peerName"] as? String) ?: peerIp
                val peerPort = (payload["peerPort"] as? Number)?.toInt() ?: BeamProtocol.DEFAULT_PORT
                val rawPeerId = (payload["peerId"] as? String)?.trim()
                val transport = (payload["transport"] as? String)?.ifBlank { "lan" } ?: "lan"
                val peerId = resolveCanonicalPeerId(
                    rawPeerId = rawPeerId,
                    rawPeerIp = peerIp,
                    peerName = peerName,
                    peerPort = peerPort,
                    transport = transport
                )
                val text = (payload["text"] as? String) ?: ""
                val ts = (payload["timestampMs"] as? Number)?.toLong() ?: System.currentTimeMillis()
                outgoing = payload.toMutableMap().apply {
                    put("peerId", peerId)
                    put("peerIp", peerIp)
                    put("transport", transport)
                }
                if (peerId.isNotEmpty() && text.isNotEmpty()) {
                    try {
                        chatDb.upsertMessage(outgoing)
                    } catch (_: Exception) {}
                    val chatOpenInForeground = isUiResumed && !activeChatPeerId.isNullOrBlank()
                    if (!chatOpenInForeground) {
                        chatDb.incrementUnread(peerId)
                        chatNotifications.showChatNotification(peerId, peerIp, peerName, peerPort, text, ts)
                    }
                }
                if (uiEventListener == null) {
                    synchronized(pendingChatMessages) {
                        pendingChatMessages.add(outgoing)
                    }
                }
            }

            "callSignal" -> {
                val peerIp = BeamProtocol.normalizeIp(payload["peerIp"] as? String)
                val peerName = (payload["peerName"] as? String) ?: peerIp
                val peerPort = (payload["peerPort"] as? Number)?.toInt() ?: BeamProtocol.DEFAULT_PORT
                val rawPeerId = (payload["peerId"] as? String)?.trim()
                val transport = (payload["transport"] as? String)?.ifBlank { "lan" } ?: "lan"
                val peerId = resolveCanonicalPeerId(
                    rawPeerId = rawPeerId,
                    rawPeerIp = peerIp,
                    peerName = peerName,
                    peerPort = peerPort,
                    transport = transport
                )
                outgoing = payload.toMutableMap().apply {
                    put("peerId", peerId)
                    put("peerIp", peerIp)
                    put("transport", transport)
                }
            }

            "chatRead" -> {
                val peerIp = BeamProtocol.normalizeIp(payload["peerIp"] as? String)
                val rawPeerId = (payload["peerId"] as? String)?.trim()
                val peerId = resolveCanonicalPeerId(rawPeerId, peerIp, persistPeer = false)
                val ids = (payload["messageIds"] as? List<*>)?.filterIsInstance<String>() ?: emptyList()
                if (ids.isNotEmpty()) {
                    try {
                        chatDb.markMessagesRead(ids)
                    } catch (_: Exception) {}
                }
                outgoing = payload.toMutableMap().apply {
                    put("peerId", peerId)
                }
            }

            "chatTyping" -> {
                val peerIp = BeamProtocol.normalizeIp(payload["peerIp"] as? String)
                val rawPeerId = (payload["peerId"] as? String)?.trim()
                val peerId = resolveCanonicalPeerId(rawPeerId, peerIp, persistPeer = false)
                outgoing = payload.toMutableMap().apply {
                    put("peerId", peerId)
                }
            }

            "transferProgress" -> {
                val status = payload["status"] as? String
                val itemName = (payload["itemName"] as? String) ?: "file"
                val peerName = (payload["peerName"] as? String) ?: "device"
                if (status == "transferring") {
                    val direction = payload["direction"] as? String
                    val verb = if (direction == "send") "Sending" else "Receiving"
                    serviceStateListener?.invoke("$verb $itemName · $peerName")
                } else if (status == "completed" || status == "failed" || status == "cancelled" || status == "declined") {
                    serviceStateListener?.invoke(
                        "Listening locally on port ${transferEngine.listeningPort}"
                    )
                }
            }
        }

        val listener = uiEventListener ?: return
        mainHandler.post { listener(type, outgoing) }
    }

    @Suppress("DEPRECATION")
    private fun setTransferLocksActive(active: Boolean) {
        try {
            if (active) {
                if (wakeLock == null) {
                    val pm = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
                    wakeLock = pm.newWakeLock(
                        PowerManager.PARTIAL_WAKE_LOCK,
                        "BeamDrop::TransferWakeLock"
                    )
                }
                if (wakeLock?.isHeld == false) {
                    wakeLock?.acquire(15 * 60 * 1000L)
                }
                if (wifiLock == null) {
                    val wm = appContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                    val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                    } else {
                        WifiManager.WIFI_MODE_FULL_HIGH_PERF
                    }
                    wifiLock = wm.createWifiLock(lockMode, "BeamDrop::TransferWifiLock")
                }
                if (wifiLock?.isHeld == false) {
                    wifiLock?.acquire()
                }
            } else {
                if (wakeLock?.isHeld == true) wakeLock?.release()
                if (wifiLock?.isHeld == true) wifiLock?.release()
            }
        } catch (_: Exception) {}
    }

    private fun shutdown() {
        setTransferLocksActive(false)
        internetSignaling.stop()
        engineHost.destroy()
        uiEventListener = null
        serviceStateListener = null
        discoveryManager.destroy()
        transferEngine.destroy()
        try {
            chatDb.close()
        } catch (_: Exception) {}
        probeExecutor.shutdownNow()
        backgroundExecutor.shutdownNow()
    }

    // ─── Device ID Auto Connect (Local First, Internet Fallback) ─────────────

    private fun probeTcp(ip: String, port: Int, timeoutMs: Int = 700): Boolean {
        val cleanIp = BeamProtocol.normalizeIp(ip)
        if (cleanIp.isEmpty() || cleanIp == "0.0.0.0" || port !in 1..65535) return false
        return try {
            Socket().use { s ->
                s.connect(InetSocketAddress(cleanIp, port), timeoutMs)
                true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun findReachableLocalIp(ips: List<String>, port: Int): String? {
        for (raw in ips) {
            val clean = BeamProtocol.normalizeIp(raw)
            if (clean.isEmpty() || clean == "0.0.0.0") continue
            if (probeTcp(clean, port, 700)) return clean
        }
        return null
    }

    private fun parseLocalIps(json: JSONObject): List<String> {
        val arr = json.optJSONArray("localIps") ?: return emptyList()
        val out = mutableListOf<String>()
        for (i in 0 until arr.length()) {
            val ip = BeamProtocol.normalizeIp(arr.optString(i, ""))
            if (ip.isNotEmpty() && ip != "0.0.0.0") out.add(ip)
        }
        return out
    }

    private fun emitPeerResolved(
        peerId: String,
        peerName: String,
        ip: String,
        port: Int,
        transport: String
    ) {
        val cleanIp = BeamProtocol.normalizeIp(ip).ifEmpty { "0.0.0.0" }
        val resolvedName = peerName.trim().ifEmpty {
            (chatDb.findPeerById(peerId)?.get("name") as? String)
                ?: if (cleanIp != "0.0.0.0") cleanIp else peerId
        }
        dispatchEvent(
            "peerInfo",
            mapOf(
                "deviceId" to peerId,
                "name" to resolvedName,
                "localIp" to cleanIp,
                "localPort" to port,
                "transport" to transport
            )
        )
        val callbacks = pendingDeviceConnects.remove(peerId)
        if (!callbacks.isNullOrEmpty()) {
            val peerMap = mapOf(
                "id" to peerId,
                "name" to resolvedName,
                "ip" to cleanIp,
                "port" to port,
                "transport" to transport,
                "status" to "connected",
                "lastSeenMs" to System.currentTimeMillis()
            )
            val result = mapOf("ok" to true, "peer" to peerMap, "transport" to transport)
            mainHandler.post { callbacks.forEach { it(result) } }
        }
    }

    fun connectByDeviceId(
        rawId: String,
        label: String? = null,
        onResult: (Map<String, Any?>) -> Unit
    ) {
        val targetId = BeamProtocol.normalizeDeviceId(rawId)
        if (targetId.isEmpty()) {
            mainHandler.post {
                onResult(mapOf("ok" to false, "error" to "Enter a valid Device ID (BD-XXXX-XXXX-XXXX)"))
            }
            return
        }
        if (targetId == deviceId) {
            mainHandler.post {
                onResult(mapOf("ok" to false, "error" to "That is your own Device ID"))
            }
            return
        }

        probeExecutor.execute {
            // 1. Check existing known peer or discovered LAN/Wi-Fi Direct peer first.
            val known = chatDb.findPeerById(targetId)
            val knownIp = BeamProtocol.normalizeIp(known?.get("ip") as? String)
            val knownPort = ((known?.get("port") as? Number)?.toInt()) ?: BeamProtocol.DEFAULT_PORT
            val knownName = label?.trim()?.ifEmpty { null }
                ?: (known?.get("name") as? String)
                ?: targetId

            if (knownIp.isNotEmpty() && knownIp != "0.0.0.0" && probeTcp(knownIp, knownPort, 700)) {
                transferEngine.sendPeerInfo(knownIp, knownPort) { _, info ->
                    val name = (info?.get("name") as? String)?.ifBlank { knownName } ?: knownName
                    val port = (info?.get("localPort") as? Int) ?: knownPort
                    emitPeerResolved(targetId, name, knownIp, port, "lan")
                }
                val peerMap = mapOf(
                    "id" to targetId,
                    "name" to knownName,
                    "ip" to knownIp,
                    "port" to knownPort,
                    "transport" to "lan",
                    "status" to "connected",
                    "lastSeenMs" to System.currentTimeMillis()
                )
                mainHandler.post { onResult(mapOf("ok" to true, "peer" to peerMap, "transport" to "lan")) }
                return@execute
            }

            // 2. Send rendezvous hello over internet signaling (peer may be on same Wi-Fi or different network).
            val waiters = pendingDeviceConnects.computeIfAbsent(targetId) { mutableListOf() }
            synchronized(waiters) { waiters.add(onResult) }

            internetSignaling.sendPacket(targetId, "hello") { ok, err ->
                if (!ok) {
                    val cbs = pendingDeviceConnects.remove(targetId)
                    if (!cbs.isNullOrEmpty()) {
                        val fail = mapOf(
                            "ok" to false,
                            "error" to (err ?: "Device unreachable. Check internet or local Wi-Fi.")
                        )
                        mainHandler.post { cbs.forEach { it(fail) } }
                    }
                }
            }

            // Timeout gracefully after 7s; keep peer saved as internet so retries work automatically.
            mainHandler.postDelayed({
                val cbs = pendingDeviceConnects.remove(targetId)
                if (!cbs.isNullOrEmpty()) {
                    val fallbackPeer = mapOf(
                        "id" to targetId,
                        "name" to knownName,
                        "ip" to (knownIp.ifEmpty { "0.0.0.0" }),
                        "port" to knownPort,
                        "transport" to "internet",
                        "status" to "offline",
                        "lastSeenMs" to System.currentTimeMillis()
                    )
                    resolveCanonicalPeerId(
                        rawPeerId = targetId,
                        rawPeerIp = fallbackPeer["ip"] as String,
                        peerName = knownName,
                        peerPort = knownPort,
                        transport = "internet"
                    )
                    val resp = mapOf(
                        "ok" to true,
                        "peer" to fallbackPeer,
                        "transport" to "internet",
                        "pending" to true
                    )
                    cbs.forEach { it(resp) }
                }
            }, 7_000L)
        }
    }

    private fun handleIncomingInternetPacket(packet: JSONObject) {
        val type = packet.optString("type", "")
        val senderId = BeamProtocol.normalizeDeviceId(packet.optString("senderId", ""))
        val senderName = packet.optString("senderName", senderId).trim().ifEmpty { senderId }
        val senderPort = packet.optInt("localPort", BeamProtocol.DEFAULT_PORT)
        val senderIps = parseLocalIps(packet)

        when (type) {
            "hello", "hello_ack" -> {
                if (type == "hello") {
                    internetSignaling.sendPacket(senderId, "hello_ack")
                }
                probeExecutor.execute {
                    val reachableLocalIp = findReachableLocalIp(senderIps, senderPort)
                    if (reachableLocalIp != null) {
                        transferEngine.sendPeerInfo(reachableLocalIp, senderPort) { _, info ->
                            val resolvedName =
                                (info?.get("name") as? String)?.ifBlank { senderName } ?: senderName
                            emitPeerResolved(senderId, resolvedName, reachableLocalIp, senderPort, "lan")
                        }
                    } else {
                        emitPeerResolved(senderId, senderName, "0.0.0.0", senderPort, "internet")
                    }
                }
            }

            "chat" -> {
                val messageId = packet.optString("messageId", "")
                val text = packet.optString("text", "").trim().take(4000)
                val ts = packet.optLong("timestampMs", System.currentTimeMillis())
                if (messageId.isEmpty() || text.isEmpty()) return
                val ack = JSONObject().apply {
                    put("messageId", messageId)
                    put("status", "received")
                }
                internetSignaling.sendPacket(senderId, "chat_ack", ack)
                dispatchEvent(
                    "chatMessage",
                    mapOf(
                        "id" to messageId,
                        "peerId" to senderId,
                        "peerIp" to (chatDb.findPeerById(senderId)?.get("ip") as? String ?: "0.0.0.0"),
                        "peerName" to senderName,
                        "peerPort" to senderPort,
                        "text" to text,
                        "direction" to "received",
                        "timestampMs" to ts,
                        "status" to "received",
                        "transport" to "internet"
                    )
                )
            }

            "chat_ack" -> {
                val messageId = packet.optString("messageId", "")
                val status = packet.optString("status", "received")
                if (messageId.isNotEmpty()) {
                    try {
                        chatDb.updateMessageStatus(messageId, status, null)
                    } catch (_: Exception) {}
                    dispatchEvent(
                        "chatAck",
                        mapOf(
                            "messageId" to messageId,
                            "peerId" to senderId,
                            "status" to status
                        )
                    )
                }
            }

            "chat_read" -> {
                val arr = packet.optJSONArray("messageIds") ?: JSONArray()
                val ids = mutableListOf<String>()
                for (i in 0 until arr.length()) {
                    val id = arr.optString(i, "")
                    if (id.isNotEmpty()) ids.add(id)
                }
                if (ids.isNotEmpty()) {
                    dispatchEvent(
                        "chatRead",
                        mapOf(
                            "peerId" to senderId,
                            "peerIp" to (chatDb.findPeerById(senderId)?.get("ip") as? String ?: "0.0.0.0"),
                            "messageIds" to ids
                        )
                    )
                }
            }

            "chat_typing" -> {
                val isTyping = packet.optBoolean("isTyping", false)
                dispatchEvent(
                    "chatTyping",
                    mapOf(
                        "peerId" to senderId,
                        "peerIp" to (chatDb.findPeerById(senderId)?.get("ip") as? String ?: "0.0.0.0"),
                        "isTyping" to isTyping
                    )
                )
            }

            "call_signal" -> {
                val signalObj = packet.optJSONObject("signal") ?: return
                dispatchEvent(
                    "callSignal",
                    mapOf(
                        "peerId" to senderId,
                        "peerIp" to (chatDb.findPeerById(senderId)?.get("ip") as? String ?: "0.0.0.0"),
                        "peerName" to senderName,
                        "peerPort" to senderPort,
                        "peerStunPort" to 0,
                        "transport" to "internet",
                        "signalJson" to signalObj.toString()
                    )
                )
            }
        }
    }

    fun sendChatMessageAuto(
        peerId: String,
        targetIp: String,
        targetPort: Int,
        peerName: String,
        messageId: String,
        text: String,
        onResult: (Map<String, Any?>) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        val canTryLocal = cleanIp.isNotEmpty() && cleanIp != "0.0.0.0" && targetPort in 1..65535
        val cleanPeerId = BeamProtocol.normalizeDeviceId(peerId)

        if (canTryLocal) {
            transferEngine.sendChatMessage(
                targetIp = cleanIp,
                targetPort = targetPort,
                messageId = messageId,
                text = text
            ) { ok, status, err ->
                if (ok) {
                    resolveCanonicalPeerId(
                        rawPeerId = cleanPeerId.ifEmpty { peerId },
                        rawPeerIp = cleanIp,
                        peerName = peerName,
                        peerPort = targetPort,
                        transport = "lan"
                    )
                    onResult(mapOf("ok" to true, "status" to (status ?: "received"), "transport" to "lan"))
                } else if (cleanPeerId.isNotEmpty()) {
                    sendChatOverInternet(cleanPeerId, messageId, text, onResult)
                } else {
                    onResult(mapOf("ok" to false, "error" to (err ?: "Delivery failed")))
                }
            }
        } else if (cleanPeerId.isNotEmpty()) {
            sendChatOverInternet(cleanPeerId, messageId, text, onResult)
        } else {
            onResult(mapOf("ok" to false, "error" to "Peer unreachable"))
        }
    }

    private fun sendChatOverInternet(
        targetDeviceId: String,
        messageId: String,
        text: String,
        onResult: (Map<String, Any?>) -> Unit
    ) {
        val extras = JSONObject().apply {
            put("messageId", messageId)
            put("text", text)
            put("timestampMs", System.currentTimeMillis())
        }
        internetSignaling.sendPacket(targetDeviceId, "chat", extras) { ok, err ->
            if (ok) {
                onResult(mapOf("ok" to true, "status" to "sent", "transport" to "internet"))
            } else {
                onResult(mapOf("ok" to false, "error" to (err ?: "Internet delivery failed")))
            }
        }
    }

    fun sendChatReadAuto(
        peerId: String,
        targetIp: String,
        targetPort: Int,
        messageIds: List<String>,
        onResult: (Boolean) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        val cleanPeerId = BeamProtocol.normalizeDeviceId(peerId)
        if (cleanIp.isNotEmpty() && cleanIp != "0.0.0.0" && targetPort in 1..65535) {
            transferEngine.sendChatRead(cleanIp, targetPort, messageIds) { ok ->
                if (ok || cleanPeerId.isEmpty()) {
                    onResult(ok)
                } else {
                    internetSignaling.sendPacket(
                        cleanPeerId,
                        "chat_read",
                        JSONObject().apply { put("messageIds", JSONArray(messageIds)) }
                    ) { netOk, _ -> onResult(netOk) }
                }
            }
        } else if (cleanPeerId.isNotEmpty() && messageIds.isNotEmpty()) {
            internetSignaling.sendPacket(
                cleanPeerId,
                "chat_read",
                JSONObject().apply { put("messageIds", JSONArray(messageIds)) }
            ) { netOk, _ -> onResult(netOk) }
        } else {
            onResult(false)
        }
    }

    fun sendChatTypingAuto(
        peerId: String,
        targetIp: String,
        targetPort: Int,
        isTyping: Boolean,
        onResult: (Boolean) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        val cleanPeerId = BeamProtocol.normalizeDeviceId(peerId)
        if (cleanIp.isNotEmpty() && cleanIp != "0.0.0.0" && targetPort in 1..65535) {
            transferEngine.sendChatTyping(cleanIp, targetPort, isTyping) { ok ->
                if (ok || cleanPeerId.isEmpty()) {
                    onResult(ok)
                } else {
                    internetSignaling.sendPacket(
                        cleanPeerId,
                        "chat_typing",
                        JSONObject().apply { put("isTyping", isTyping) }
                    ) { netOk, _ -> onResult(netOk) }
                }
            }
        } else if (cleanPeerId.isNotEmpty()) {
            internetSignaling.sendPacket(
                cleanPeerId,
                "chat_typing",
                JSONObject().apply { put("isTyping", isTyping) }
            ) { netOk, _ -> onResult(netOk) }
        } else {
            onResult(false)
        }
    }

    fun sendCallSignalAuto(
        peerId: String,
        targetIp: String,
        targetPort: Int,
        transport: String,
        signalJson: String,
        onResult: (Boolean) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        val cleanPeerId = BeamProtocol.normalizeDeviceId(peerId)
        val forceInternet = transport == "internet" || cleanIp.isEmpty() || cleanIp == "0.0.0.0"

        if (!forceInternet && targetPort in 1..65535) {
            transferEngine.sendCallSignal(cleanIp, targetPort, signalJson) { ok ->
                if (ok || cleanPeerId.isEmpty()) {
                    onResult(ok)
                } else {
                    sendCallSignalOverInternet(cleanPeerId, signalJson, onResult)
                }
            }
        } else if (cleanPeerId.isNotEmpty()) {
            sendCallSignalOverInternet(cleanPeerId, signalJson, onResult)
        } else {
            onResult(false)
        }
    }

    private fun sendCallSignalOverInternet(
        targetDeviceId: String,
        signalJson: String,
        onResult: (Boolean) -> Unit
    ) {
        val extras = JSONObject().apply {
            put("signal", JSONObject(signalJson))
        }
        internetSignaling.sendPacket(targetDeviceId, "call_signal", extras) { ok, _ ->
            onResult(ok)
        }
    }
}
