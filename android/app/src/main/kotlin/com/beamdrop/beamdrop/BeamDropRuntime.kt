package com.beamdrop.beamdrop

import android.content.Context
import android.content.SharedPreferences
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Process-scoped owner for BeamDrop's TCP server, discovery manager, app browser,
 * and chat notification helper so they outlive Activity recreation while
 * [BeamDropService] keeps the process alive in the foreground.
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

    val deviceId: String = prefs.getString(BeamProtocol.KEY_DEVICE_ID, null) ?: run {
        val generated = UUID.randomUUID().toString()
        prefs.edit().putString(BeamProtocol.KEY_DEVICE_ID, generated).apply()
        generated
    }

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
    var profileAvatar: String = prefs.getString(BeamProtocol.KEY_PROFILE_AVATAR, "person") ?: "person"
        private set

    @Volatile
    var profileColor: Int = prefs.getInt(BeamProtocol.KEY_PROFILE_COLOR, 0xFF0E7490.toInt())
        private set

    @Volatile
    var internetCode: String = run {
        val saved = prefs.getString(BeamProtocol.KEY_INTERNET_CODE, null)
        if (saved != null && saved.length in 7..10 && saved.all { it.isDigit() }) {
            saved
        } else {
            val generated = generateNumericInternetCode()
            prefs.edit().putString(BeamProtocol.KEY_INTERNET_CODE, generated).apply()
            generated
        }
    }
        private set

    private fun generateNumericInternetCode(): String {
        val random = java.security.SecureRandom()
        return (10_000_000 + random.nextInt(90_000_000)).toString()
    }

    fun regenerateInternetCode(): String {
        val generated = generateNumericInternetCode()
        internetCode = generated
        prefs.edit().putString(BeamProtocol.KEY_INTERNET_CODE, generated).apply()
        transferEngine.updateInternetCode(generated)
        return generated
    }

    fun getPairedPeersJson(): String =
        prefs.getString(BeamProtocol.KEY_PAIRED_PEERS, "[]") ?: "[]"

    fun savePairedPeersJson(json: String) {
        prefs.edit().putString(BeamProtocol.KEY_PAIRED_PEERS, json).apply()
    }

    fun getCustomChatListsJson(): String =
        prefs.getString(BeamProtocol.KEY_CHAT_LISTS, "[]") ?: "[]"

    fun saveCustomChatListsJson(json: String) {
        prefs.edit().putString(BeamProtocol.KEY_CHAT_LISTS, json).apply()
    }

    val appBrowser: AppBrowserManager = AppBrowserManager(appContext)
    val mediaThumbnails: MediaThumbnailHelper = MediaThumbnailHelper(appContext)
    val chatNotifications: ChatNotificationHelper = ChatNotificationHelper(appContext)
    val chatDb: ChatDatabase = ChatDatabase(appContext)
    val engineHost: BeamDropEngineHost by lazy { BeamDropEngineHost(appContext, this) }
    val networkMonitor: NetworkMonitor
    val discoveryManager: DeviceDiscoveryManager
    val transferEngine: TransferEngine

    @Volatile
    var isUiResumed: Boolean = false

    @Volatile
    var activeChatPeerIp: String? = null

    private val connectedChatPeerIps = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    @Volatile
    private var uiEventListener: ((String, Map<String, Any?>) -> Unit)? = null

    @Volatile
    private var serviceStateListener: ((String) -> Unit)? = null

    private val pendingChatMessages = mutableListOf<Map<String, Any?>>()
    private var serverStarted = false

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var keepAliveWifiLock: WifiManager.WifiLock? = null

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
        transferEngine.updateInternetCode(internetCode)
        networkMonitor = NetworkMonitor(appContext) { state ->
            dispatchEvent("networkState", state)
        }
        ensureServerStarted()
    }

    fun markChatPeerConnected(ip: String) {
        val normalized = BeamProtocol.normalizeIp(ip)
        if (normalized.isNotEmpty() && normalized != "0.0.0.0") {
            connectedChatPeerIps.add(normalized)
        }
    }

    private fun isKnownConnectedPeer(ip: String, peerId: String?): Boolean {
        val normalized = BeamProtocol.normalizeIp(ip)
        if (normalized.isEmpty() || normalized == "0.0.0.0") return false
        return activeChatPeerIp == normalized ||
            connectedChatPeerIps.contains(normalized) ||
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
            serviceStateListener?.invoke("Listening for files & chat on port $port")
        }
    }

    fun updateDeviceName(rawName: String): String {
        val updated = rawName.trim().ifBlank { deviceName }
        deviceName = updated
        prefs.edit().putString(BeamProtocol.KEY_DEVICE_NAME, updated).apply()
        discoveryManager.updateDeviceName(updated)
        transferEngine.updateDeviceName(updated)
        return updated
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

    fun updateServiceStatus(text: String, keepAlive: Boolean = false) {
        if (text.isNotBlank()) {
            serviceStateListener?.invoke(text)
        }
        setKeepAliveWifiLock(keepAlive && isBackgroundEnabled())
    }

    @Suppress("DEPRECATION")
    private fun setKeepAliveWifiLock(active: Boolean) {
        try {
            if (active) {
                if (keepAliveWifiLock == null) {
                    val wm = appContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                    val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                    } else {
                        WifiManager.WIFI_MODE_FULL_HIGH_PERF
                    }
                    keepAliveWifiLock = wm.createWifiLock(lockMode, "BeamDrop::KeepAliveWifiLock")
                }
                if (keepAliveWifiLock?.isHeld == false) {
                    keepAliveWifiLock?.acquire()
                }
            } else {
                if (keepAliveWifiLock?.isHeld == true) keepAliveWifiLock?.release()
            }
        } catch (_: Exception) {
            // Safe guard for lock operations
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
        if (type == "chatMessage") {
            val peerIp = BeamProtocol.normalizeIp(payload["peerIp"] as? String)
            if (peerIp.isNotEmpty() && peerIp != "0.0.0.0") {
                connectedChatPeerIps.add(peerIp)
            }
            val peerName = (payload["peerName"] as? String) ?: peerIp
            val peerPort =
                (payload["peerPort"] as? Number)?.toInt() ?: BeamProtocol.DEFAULT_PORT
            val text = (payload["text"] as? String) ?: ""
            val ts = (payload["timestampMs"] as? Number)?.toLong() ?: System.currentTimeMillis()
            val groupId = (payload["groupId"] as? String)?.trim()?.ifEmpty { null }
            val groupName = (payload["groupName"] as? String)?.trim()?.ifEmpty { null }
            // Persist incoming chat immediately even when the Flutter UI is closed.
            if (peerIp.isNotEmpty() && text.isNotEmpty()) {
                val threadKey = if (groupId != null) "group:$groupId" else peerIp
                try {
                    chatDb.upsertMessage(threadKey, payload)
                } catch (_: Exception) {
                    // Guard against rare DB errors during shutdown
                }
            }
            val chatOpenInForeground = isUiResumed && !activeChatPeerIp.isNullOrBlank()
            if (!chatOpenInForeground && peerIp.isNotEmpty() && text.isNotEmpty()) {
                val notifTitle = groupName ?: peerName
                val notifBody = if (groupName != null) "$peerName: $text" else text
                chatNotifications.showChatNotification(peerIp, notifTitle, peerPort, notifBody, ts)
            }
            if (uiEventListener == null) {
                synchronized(pendingChatMessages) {
                    pendingChatMessages.add(payload)
                }
            }
        } else if (type == "transferProgress") {
            val status = payload["status"] as? String
            val itemName = (payload["itemName"] as? String) ?: "file"
            val peerName = (payload["peerName"] as? String) ?: "device"
            if (status == "transferring") {
                val direction = payload["direction"] as? String
                val verb = if (direction == "send") "Sending" else "Receiving"
                serviceStateListener?.invoke("$verb $itemName · $peerName")
            } else if (status == "completed" || status == "failed" || status == "cancelled" || status == "declined") {
                serviceStateListener?.invoke(
                    "Listening for files & chat on port ${transferEngine.listeningPort}"
                )
            }
        }

        val listener = uiEventListener ?: return
        mainHandler.post { listener(type, payload) }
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
        } catch (_: Exception) {
            // Safe guard for lock operations
        }
    }

    private fun shutdown() {
        setTransferLocksActive(false)
        setKeepAliveWifiLock(false)
        engineHost.destroy()
        uiEventListener = null
        serviceStateListener = null
        networkMonitor.destroy()
        discoveryManager.destroy()
        transferEngine.destroy()
        try {
            chatDb.close()
        } catch (_: Exception) {
            // Ignore
        }
        backgroundExecutor.shutdownNow()
    }
}
