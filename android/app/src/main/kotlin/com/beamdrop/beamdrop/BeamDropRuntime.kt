package com.beamdrop.beamdrop

import android.content.Context
import android.content.SharedPreferences
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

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
        ensureServerStarted()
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
        if (persistPeer && canonical.isNotEmpty() && cleanIp.isNotEmpty() && cleanIp != "0.0.0.0") {
            val resolvedName = peerName?.trim()?.ifEmpty { null }
                ?: (chatDb.findPeerById(canonical)?.get("name") as? String)
                ?: cleanIp
            chatDb.upsertPeer(
                deviceId = canonical,
                name = resolvedName,
                ip = cleanIp,
                port = peerPort,
                transport = transport
            )
            connectedPeerIds.add(canonical)
            connectedPeerIps.add(cleanIp)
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
                val peerId = resolveCanonicalPeerId(
                    rawPeerId = rawPeerId,
                    rawPeerIp = peerIp,
                    peerName = peerName,
                    peerPort = peerPort
                )
                outgoing = payload.toMutableMap().apply {
                    put("deviceId", peerId)
                }
            }

            "chatMessage" -> {
                val peerIp = BeamProtocol.normalizeIp(payload["peerIp"] as? String)
                val peerName = (payload["peerName"] as? String) ?: peerIp
                val peerPort = (payload["peerPort"] as? Number)?.toInt() ?: BeamProtocol.DEFAULT_PORT
                val rawPeerId = (payload["peerId"] as? String)?.trim()
                val peerId = resolveCanonicalPeerId(
                    rawPeerId = rawPeerId,
                    rawPeerIp = peerIp,
                    peerName = peerName,
                    peerPort = peerPort
                )
                val text = (payload["text"] as? String) ?: ""
                val ts = (payload["timestampMs"] as? Number)?.toLong() ?: System.currentTimeMillis()
                outgoing = payload.toMutableMap().apply {
                    put("peerId", peerId)
                    put("peerIp", peerIp)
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
                val peerId = resolveCanonicalPeerId(
                    rawPeerId = rawPeerId,
                    rawPeerIp = peerIp,
                    peerName = peerName,
                    peerPort = peerPort
                )
                outgoing = payload.toMutableMap().apply {
                    put("peerId", peerId)
                    put("peerIp", peerIp)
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
        engineHost.destroy()
        uiEventListener = null
        serviceStateListener = null
        discoveryManager.destroy()
        transferEngine.destroy()
        try {
            chatDb.close()
        } catch (_: Exception) {}
        backgroundExecutor.shutdownNow()
    }
}
