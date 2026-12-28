package com.beamdrop.beamdrop

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Process-scoped host for BeamDrop's single cached [FlutterEngine] and its
 * MethodChannel / EventChannel handlers.
 *
 * Keeping the engine inside [FlutterEngineCache] (owned by [BeamDropRuntime]
 * and kept alive by [BeamDropService]) lets WebRTC peer connections, data
 * channels, chat syncing, and file transfers stay connected even after the user
 * closes or swipes away [MainActivity].
 */
class BeamDropEngineHost(
    private val appContext: Context,
    private val runtime: BeamDropRuntime
) {
    companion object {
        const val ENGINE_ID = "beamdrop_shared_engine"
        private const val REQUEST_CODE_PICK_FILES = 4201
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val backgroundExecutor = Executors.newSingleThreadExecutor()
    private val iconExecutor = Executors.newFixedThreadPool(4)

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var activity: MainActivity? = null

    @Volatile
    private var permissionManager: PermissionManager? = null

    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingSharedItems: List<Map<String, Any?>>? = null
    private var pendingOpenChat: Map<String, Any?>? = null

    @Volatile
    private var channelsRegistered = false

    private val appBrowser get() = runtime.appBrowser
    private val discoveryManager get() = runtime.discoveryManager
    private val transferEngine get() = runtime.transferEngine
    private val chatNotifications get() = runtime.chatNotifications

    @Synchronized
    fun ensureEngine(context: Context = appContext): FlutterEngine {
        val cache = FlutterEngineCache.getInstance()
        val existing = cache.get(ENGINE_ID)
        if (existing != null) {
            if (!channelsRegistered) {
                registerChannels(existing)
            }
            return existing
        }

        val engine = FlutterEngine(context.applicationContext)
        registerChannels(engine)
        // Must register plugins explicitly when instantiating FlutterEngine manually.
        try {
            GeneratedPluginRegistrant.registerWith(engine)
        } catch (_: Exception) {
            // Avoid crashing if a plugin expects an Activity during registration
        }
        cache.put(ENGINE_ID, engine)
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint.createDefault()
        )
        return engine
    }

    private fun registerChannels(engine: FlutterEngine) {
        if (channelsRegistered) return
        channelsRegistered = true
        runtime.attachUiListener(::emitToFlutter)

        EventChannel(engine.dartExecutor.binaryMessenger, BeamProtocol.EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    pendingSharedItems?.let { shared ->
                        pendingSharedItems = null
                        emitToFlutter("externalShare", mapOf("items" to shared))
                    }
                    val bufferedChats = runtime.consumePendingChatMessages()
                    bufferedChats.forEach { msg ->
                        emitToFlutter("chatMessage", msg)
                    }
                    pendingOpenChat?.let { open ->
                        pendingOpenChat = null
                        emitToFlutter("openChat", open)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(engine.dartExecutor.binaryMessenger, BeamProtocol.METHOD_CHANNEL)
            .setMethodCallHandler(::handleMethodCall)
    }

    fun attachActivity(act: MainActivity, perms: PermissionManager) {
        activity = act
        permissionManager = perms
    }

    fun detachActivity(act: MainActivity) {
        if (activity === act) {
            activity = null
            permissionManager = null
        }
    }

    fun captureIncomingShareIntent(intent: Intent?) {
        if (intent == null) return
        val uris = mutableListOf<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val uri: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                uri?.let { uris.add(it) }
            }

            Intent.ACTION_SEND_MULTIPLE -> {
                val list: ArrayList<Uri>? =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
                    }
                list?.let { uris.addAll(it) }
            }
        }
        if (uris.isNotEmpty()) {
            val mapped = uris.map { uri -> uriToShareItemMap(uri) }
            if (eventSink != null) {
                emitToFlutter("externalShare", mapOf("items" to mapped))
            } else {
                pendingSharedItems = mapped
            }
        }
    }

    fun captureOpenChatIntent(intent: Intent?) {
        if (intent == null) return
        val ip = BeamProtocol.normalizeIp(
            intent.getStringExtra(ChatNotificationHelper.EXTRA_OPEN_CHAT_IP)
        )
        val peerId = intent.getStringExtra(ChatNotificationHelper.EXTRA_OPEN_CHAT_ID)
            ?.trim()
            ?.ifEmpty { null }
            ?: ip
        if (peerId.isEmpty() && ip.isEmpty()) return
        val name = intent.getStringExtra(ChatNotificationHelper.EXTRA_OPEN_CHAT_NAME) ?: ip
        val port = intent.getIntExtra(
            ChatNotificationHelper.EXTRA_OPEN_CHAT_PORT,
            BeamProtocol.DEFAULT_PORT
        )
        intent.removeExtra(ChatNotificationHelper.EXTRA_OPEN_CHAT_ID)
        intent.removeExtra(ChatNotificationHelper.EXTRA_OPEN_CHAT_IP)
        val payload = mapOf(
            "peerId" to peerId,
            "peerIp" to ip,
            "peerName" to name,
            "peerPort" to port
        )
        if (eventSink != null) {
            emitToFlutter("openChat", payload)
        } else {
            pendingOpenChat = payload
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_PICK_FILES) return false
        val callback = pendingPickResult ?: return true
        pendingPickResult = null

        if (resultCode != Activity.RESULT_OK || data == null) {
            callback.success(emptyList<Map<String, Any?>>())
            return true
        }

        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { uris.add(it) }
            }
        } ?: data.data?.let { uris.add(it) }

        val items = uris.map { uri -> uriToShareItemMap(uri) }
        callback.success(items)
        return true
    }

    fun onRequestPermissionsResult(requestCode: Int) {
        permissionManager?.onRequestPermissionsResult(requestCode)
    }

    fun emitToFlutter(type: String, payload: Map<String, Any?>) {
        runOnMain {
            eventSink?.success(
                mapOf(
                    "type" to type,
                    "data" to payload
                )
            )
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDeviceInfo" -> {
                backgroundExecutor.execute {
                    val info = buildDeviceInfoMap()
                    runOnMain { result.success(info) }
                }
            }

            "updateProfile" -> {
                val name = call.argument<String>("name")
                val bio = call.argument<String>("bio")
                val avatar = call.argument<String>("avatar")
                val color = (call.argument<Number>("color"))?.toInt()
                runtime.updateProfile(name, bio, avatar, color)
                backgroundExecutor.execute {
                    val info = buildDeviceInfoMap()
                    runOnMain { result.success(info) }
                }
            }

            "getPermissions" -> {
                val pm = permissionManager ?: activity?.let { PermissionManager(it) }
                if (pm != null) {
                    result.success(pm.getStatusMap())
                } else {
                    result.success(
                        mapOf(
                            "nearbyDevices" to false,
                            "storage" to false,
                            "notifications" to false,
                            "installPackages" to false,
                            "sdkInt" to Build.VERSION.SDK_INT,
                            "allCoreGranted" to false
                        )
                    )
                }
            }

            "requestPermissions" -> {
                val pm = permissionManager
                if (pm == null) {
                    result.success(
                        mapOf(
                            "nearbyDevices" to false,
                            "storage" to false,
                            "notifications" to false,
                            "installPackages" to false,
                            "sdkInt" to Build.VERSION.SDK_INT,
                            "allCoreGranted" to false
                        )
                    )
                    return
                }
                pm.requestAllPermissions { status ->
                    if (runtime.isBackgroundEnabled() && !BeamDropService.isRunning) {
                        BeamDropService.start(appContext)
                    }
                    runOnMain { result.success(status) }
                }
            }

            "openInstallPermissionSettings" -> {
                permissionManager?.openInstallPermissionSettings()
                result.success(true)
            }

            "openAppSettings" -> {
                permissionManager?.openAppSettings()
                result.success(true)
            }

            "setBackgroundService" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                runtime.setBackgroundEnabled(enabled)
                if (enabled) {
                    BeamDropService.start(appContext)
                } else {
                    BeamDropService.stop(appContext)
                }
                result.success(
                    mapOf(
                        "enabled" to enabled,
                        "running" to enabled
                    )
                )
            }

            "updateBackgroundStatus" -> {
                val text = call.argument<String>("text") ?: ""
                val keepAlive = call.argument<Boolean>("keepAlive") ?: false
                runtime.updateServiceStatus(text)
                result.success(true)
            }

            "startDiscovery" -> {
                val mode = call.argument<String>("mode") ?: "all"
                discoveryManager.startDiscovery(mode)
                result.success(true)
            }

            "stopDiscovery" -> {
                discoveryManager.stopDiscovery()
                result.success(true)
            }

            "getPeers" -> result.success(discoveryManager.getPeersList())

            "getWifiDirectState" -> result.success(discoveryManager.getWifiDirectState())

            "connectWifiDirect" -> {
                val address = call.argument<String>("deviceAddress") ?: ""
                discoveryManager.connectWifiDirectPeer(address) { ok, err ->
                    runOnMain {
                        result.success(mapOf("ok" to ok, "error" to err))
                    }
                }
            }

            "createWifiDirectGroup" -> {
                discoveryManager.createWifiDirectGroup { ok, err ->
                    runOnMain {
                        result.success(mapOf("ok" to ok, "error" to err))
                    }
                }
            }

            "disconnectWifiDirect" -> {
                discoveryManager.disconnectWifiDirect { ok ->
                    runOnMain { result.success(ok) }
                }
            }

            "addManualPeer" -> {
                val name = call.argument<String>("name") ?: ""
                val ip = call.argument<String>("ip") ?: ""
                val port = call.argument<Int>("port") ?: BeamProtocol.DEFAULT_PORT
                val peer = discoveryManager.addManualPeer(name, ip, port)
                result.success(peer.toMap())
            }

            "removeManualPeer" -> {
                val id = call.argument<String>("id") ?: ""
                discoveryManager.removeManualPeer(id)
                result.success(true)
            }

            "getInstalledApps" -> {
                val includeSystem = call.argument<Boolean>("includeSystem") ?: false
                val forceRefresh = call.argument<Boolean>("forceRefresh") ?: false
                backgroundExecutor.execute {
                    val apps = appBrowser.listInstalledApps(includeSystem, forceRefresh)
                    runOnMain { result.success(apps) }
                }
            }

            "getAppIcon" -> {
                val pkg = call.argument<String>("packageName") ?: ""
                iconExecutor.execute {
                    val bytes = appBrowser.getAppIconBytes(pkg)
                    runOnMain { result.success(bytes) }
                }
            }

            "getMediaThumbnail" -> {
                val path = call.argument<String>("path") ?: ""
                val mime = call.argument<String>("mimeType") ?: ""
                val name = call.argument<String>("name") ?: ""
                val maxSize = (call.argument<Number>("maxSize"))?.toInt() ?: 512
                iconExecutor.execute {
                    val bytes = runtime.mediaThumbnails.getThumbnailBytes(path, mime, name, maxSize)
                    runOnMain { result.success(bytes) }
                }
            }

            "pickFiles" -> {
                val mimeType = call.argument<String>("mimeType") ?: "*/*"
                val multiple = call.argument<Boolean>("multiple") ?: true
                val extraMimes = call.argument<List<String>>("extraMimeTypes")
                launchSystemFilePicker(mimeType, multiple, extraMimes, result)
            }

            "sendItems" -> {
                val ip = call.argument<String>("targetIp") ?: ""
                val port = call.argument<Int>("targetPort") ?: BeamProtocol.DEFAULT_PORT
                val targetName = call.argument<String>("targetName") ?: ip
                val rawItems = call.argument<List<Map<*, *>>>("items") ?: emptyList()
                val specs = rawItems.map { ShareItemSpec.fromMap(it) }
                if (ip.isBlank() || specs.isEmpty()) {
                    result.error(
                        "INVALID_ARGS",
                        "Recipient IP and at least one item are required.",
                        null
                    )
                    return
                }
                val batchId = transferEngine.sendItems(ip, port, targetName, specs)
                result.success(batchId)
            }

            "connectByDeviceId" -> {
                val deviceIdArg = call.argument<String>("deviceId") ?: ""
                val label = call.argument<String>("name")
                runtime.connectByDeviceId(deviceIdArg, label) { res ->
                    runOnMain { result.success(res) }
                }
            }

            "sendChatMessage" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                val ip = call.argument<String>("targetIp") ?: ""
                val port = call.argument<Int>("targetPort") ?: BeamProtocol.DEFAULT_PORT
                val peerName = call.argument<String>("peerName") ?: ip
                val messageId = call.argument<String>("messageId") ?: UUID.randomUUID().toString()
                val text = call.argument<String>("text") ?: ""
                val transport = call.argument<String>("transport") ?: if (ip.isEmpty() || ip == "0.0.0.0") "internet" else "lan"
                val canonicalId = runtime.resolveCanonicalPeerId(peerId, ip, peerName, port, transport = transport)
                runtime.markPeerConnected(canonicalId, ip)
                runtime.sendChatMessageAuto(canonicalId, ip, port, peerName, messageId, text) { res ->
                    val out = res.toMutableMap().apply { put("peerId", canonicalId) }
                    runOnMain { result.success(out) }
                }
            }

            "sendChatRead" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                val ip = call.argument<String>("targetIp") ?: ""
                val port = call.argument<Int>("targetPort") ?: BeamProtocol.DEFAULT_PORT
                val ids = call.argument<List<String>>("messageIds") ?: emptyList()
                runtime.sendChatReadAuto(peerId, ip, port, ids) { ok ->
                    runOnMain { result.success(ok) }
                }
            }

            "sendChatTyping" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                val ip = call.argument<String>("targetIp") ?: ""
                val port = call.argument<Int>("targetPort") ?: BeamProtocol.DEFAULT_PORT
                val isTyping = call.argument<Boolean>("isTyping") ?: false
                runtime.sendChatTypingAuto(peerId, ip, port, isTyping) { ok ->
                    runOnMain { result.success(ok) }
                }
            }

            "setActiveChatPeer" -> {
                val peerId = call.argument<String>("peerId")?.trim()?.ifEmpty { null }
                    ?: BeamProtocol.normalizeIp(call.argument<String>("peerIp")).ifEmpty { null }
                runtime.activeChatPeerId = peerId
                if (peerId != null) {
                    chatNotifications.cancelForPeer(peerId)
                    backgroundExecutor.execute { runtime.chatDb.setUnreadCount(peerId, 0) }
                }
                result.success(true)
            }

            "consumePendingOpenChat" -> {
                val payload = pendingOpenChat
                pendingOpenChat = null
                result.success(payload)
            }

            "consumePendingChatMessages" -> {
                result.success(runtime.consumePendingChatMessages())
            }

            "respondToIncoming" -> {
                val batchId = call.argument<String>("batchId") ?: ""
                val accepted = call.argument<Boolean>("accepted") ?: false
                transferEngine.respondToIncoming(batchId, accepted)
                result.success(true)
            }

            "cancelTransfer" -> {
                val batchId = call.argument<String>("batchId") ?: ""
                transferEngine.cancelTransfer(batchId)
                result.success(true)
            }

            "pauseTransfer" -> {
                val batchId = call.argument<String>("batchId") ?: ""
                transferEngine.pauseTransfer(batchId)
                result.success(true)
            }

            "resumeTransfer" -> {
                val batchId = call.argument<String>("batchId") ?: ""
                transferEngine.resumeTransfer(batchId)
                result.success(true)
            }

            "setThemeMode" -> {
                val mode = call.argument<String>("mode") ?: "system"
                val saved = runtime.setThemeMode(mode)
                result.success(saved)
            }

            "setIncludeSystemApps" -> {
                val include = call.argument<Boolean>("include") ?: false
                val saved = runtime.setIncludeSystemApps(include)
                result.success(saved)
            }

            "getHistory" -> result.success(transferEngine.getHistoryList())

            "deleteHistoryRecord" -> {
                val id = call.argument<String>("id") ?: ""
                transferEngine.deleteHistoryRecord(id)
                result.success(true)
            }

            "deleteHistoryForPeer" -> {
                val peerIp = call.argument<String>("peerIp") ?: ""
                transferEngine.deleteHistoryForPeer(peerIp)
                result.success(true)
            }

            "openFile" -> {
                val path = call.argument<String>("path") ?: ""
                val mime = call.argument<String>("mimeType") ?: "*/*"
                val (ok, err) = transferEngine.openFileOrInstall(path, mime)
                result.success(mapOf("ok" to ok, "error" to err))
            }

            "consumePendingSharedItems" -> {
                val items = pendingSharedItems ?: emptyList()
                pendingSharedItems = null
                result.success(items)
            }

            "sendPeerInfo" -> {
                val targetIp = call.argument<String>("targetIp") ?: ""
                val targetPort = call.argument<Int>("targetPort") ?: BeamProtocol.DEFAULT_PORT
                transferEngine.sendPeerInfo(targetIp, targetPort) { ok, info ->
                    val peerId = info?.get("deviceId") as? String
                    val name = info?.get("name") as? String
                    val localIp = (info?.get("localIp") as? String) ?: targetIp
                    val localPort = (info?.get("localPort") as? Int) ?: targetPort
                    val canonicalId = if (ok) {
                        runtime.resolveCanonicalPeerId(peerId, localIp, name, localPort)
                    } else ""
                    runOnMain {
                        result.success(
                            mapOf(
                                "ok" to ok,
                                "peer" to if (ok && info != null) info.toMutableMap().apply { put("deviceId", canonicalId) } else null
                            )
                        )
                    }
                }
            }

            "sendCallSignal" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                val targetIp = call.argument<String>("targetIp") ?: ""
                val targetPort = call.argument<Int>("targetPort") ?: BeamProtocol.DEFAULT_PORT
                val transport = call.argument<String>("transport") ?: ""
                val signalJson = call.argument<String>("signalJson") ?: "{}"
                runtime.sendCallSignalAuto(peerId, targetIp, targetPort, transport, signalJson) { ok ->
                    runOnMain { result.success(ok) }
                }
            }

            "requestCallPermissions" -> {
                val video = call.argument<Boolean>("video") ?: false
                val pm = permissionManager ?: activity?.let { PermissionManager(it) }
                if (pm != null) {
                    pm.requestCallPermissions(video) { granted ->
                        runOnMain { result.success(granted) }
                    }
                } else {
                    result.success(false)
                }
            }

            "showCallNotification" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                val peerIp = BeamProtocol.normalizeIp(call.argument<String>("peerIp"))
                val peerName = call.argument<String>("peerName") ?: peerIp
                val peerPort = call.argument<Int>("peerPort") ?: BeamProtocol.DEFAULT_PORT
                val isVideo = call.argument<Boolean>("isVideo") ?: false
                chatNotifications.showIncomingCallNotification(peerId, peerIp, peerName, peerPort, isVideo)
                result.success(true)
            }

            "cancelCallNotification" -> {
                chatNotifications.cancelCallNotification()
                result.success(true)
            }

            "enableWebRtcHotspotMode" -> {
                val engine = FlutterEngineCache.getInstance().get(ENGINE_ID)
                val plugin = engine?.plugins?.get(
                    com.cloudwebrtc.webrtc.FlutterWebRTCPlugin::class.java
                ) as? com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
                val applied = WebRtcHotspotFix.applyIfNeeded(plugin)
                result.success(applied)
            }

            "getStoredChats" -> {
                backgroundExecutor.execute {
                    val snapshot = runtime.chatDb.loadSnapshot()
                    runOnMain { result.success(snapshot) }
                }
            }

            "saveChatMessage" -> {
                @Suppress("UNCHECKED_CAST")
                val message = call.argument<Map<String, Any?>>("message") ?: emptyMap()
                backgroundExecutor.execute {
                    runtime.chatDb.upsertMessage(message)
                    runOnMain { result.success(true) }
                }
            }

            "deleteKnownPeer" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                backgroundExecutor.execute {
                    runtime.chatDb.deletePeer(peerId)
                    runtime.chatDb.deleteThread(peerId)
                    runOnMain { result.success(true) }
                }
            }

            "updateChatStatus" -> {
                val id = call.argument<String>("id") ?: ""
                val status = call.argument<String>("status") ?: "sent"
                val error = call.argument<String>("error")
                backgroundExecutor.execute {
                    runtime.chatDb.updateMessageStatus(id, status, error)
                    runOnMain { result.success(true) }
                }
            }

            "markChatMessagesRead" -> {
                val ids = call.argument<List<String>>("ids") ?: emptyList()
                backgroundExecutor.execute {
                    runtime.chatDb.markMessagesRead(ids)
                    runOnMain { result.success(true) }
                }
            }

            "deleteChatMessage" -> {
                val id = call.argument<String>("id") ?: ""
                backgroundExecutor.execute {
                    runtime.chatDb.deleteMessage(id)
                    runOnMain { result.success(true) }
                }
            }

            "clearChatThread" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                backgroundExecutor.execute {
                    runtime.chatDb.deleteThread(peerId)
                    runOnMain { result.success(true) }
                }
            }

            "setChatUnread" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                val count = call.argument<Int>("count") ?: 0
                backgroundExecutor.execute {
                    runtime.chatDb.setUnreadCount(peerId, count)
                    runOnMain { result.success(true) }
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun buildDeviceInfoMap(): Map<String, Any?> {
        return mapOf(
            "id" to runtime.deviceId,
            "name" to runtime.deviceName,
            "profileBio" to runtime.profileBio,
            "profileAvatar" to runtime.profileAvatar,
            "profileColor" to runtime.profileColor,
            "port" to transferEngine.listeningPort,
            "primaryIp" to BeamProtocol.primaryIp(),
            "addresses" to BeamProtocol.getLocalIpv4Addresses(),
            "connectionUri" to discoveryManager.buildConnectionUri(),
            "backgroundEnabled" to runtime.isBackgroundEnabled(),
            "backgroundServiceRunning" to BeamDropService.isRunning,
            "themeMode" to runtime.getThemeMode(),
            "includeSystemApps" to runtime.getIncludeSystemApps(),
            "model" to Build.MODEL,
            "manufacturer" to Build.MANUFACTURER,
            "androidVersion" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "wifiDirect" to discoveryManager.getWifiDirectState()
        )
    }

    private fun launchSystemFilePicker(
        mimeType: String,
        multiple: Boolean,
        extraMimeTypes: List<String>?,
        result: MethodChannel.Result
    ) {
        val act = activity
        if (act == null) {
            result.error("NO_ACTIVITY", "Open BeamDrop to pick files.", null)
            return
        }
        if (pendingPickResult != null) {
            result.error("BUSY", "File picker is already open.", null)
            return
        }
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            if (!extraMimeTypes.isNullOrEmpty()) {
                putExtra(Intent.EXTRA_MIME_TYPES, extraMimeTypes.toTypedArray())
            }
        }
        try {
            @Suppress("DEPRECATION")
            act.startActivityForResult(intent, REQUEST_CODE_PICK_FILES)
        } catch (e: Exception) {
            pendingPickResult = null
            result.error("PICK_FAILED", e.message, null)
        }
    }

    private fun uriToShareItemMap(uri: Uri): Map<String, Any?> {
        val (name, size) = BeamProtocol.queryUriDisplayInfo(appContext, uri)
        val mime = appContext.contentResolver.getType(uri) ?: BeamProtocol.guessMimeType(name)
        return mapOf(
            "id" to UUID.randomUUID().toString(),
            "name" to name,
            "kind" to "file",
            "uriOrPath" to uri.toString(),
            "size" to size,
            "mimeType" to mime,
            "packageName" to null,
            "versionName" to null,
            "isSplitApk" to false
        )
    }

    @Synchronized
    fun destroy() {
        runtime.attachUiListener(null)
        eventSink = null
        activity = null
        permissionManager = null
        channelsRegistered = false
        val cache = FlutterEngineCache.getInstance()
        val cached = cache.get(ENGINE_ID)
        if (cached != null) {
            cache.remove(ENGINE_ID)
            runOnMain {
                try {
                    cached.destroy()
                } catch (_: Exception) {
                    // Ignore
                }
            }
        }
        backgroundExecutor.shutdownNow()
        iconExecutor.shutdownNow()
    }
}
