package com.beamdrop.beamdrop

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {

    companion object {
        private const val REQUEST_CODE_PICK_FILES = 4201
    }

    private lateinit var prefs: SharedPreferences
    private lateinit var deviceId: String
    private lateinit var deviceName: String

    private lateinit var permissionManager: PermissionManager
    private lateinit var appBrowser: AppBrowserManager
    private lateinit var discoveryManager: DeviceDiscoveryManager
    private lateinit var transferEngine: TransferEngine

    private var eventSink: EventChannel.EventSink? = null
    private val backgroundExecutor = Executors.newSingleThreadExecutor()
    private val iconExecutor = Executors.newFixedThreadPool(4)
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingSharedItems: List<Map<String, Any?>>? = null

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = getSharedPreferences(BeamProtocol.PREFS_NAME, Context.MODE_PRIVATE)
        deviceId = prefs.getString(BeamProtocol.KEY_DEVICE_ID, null) ?: run {
            val generated = UUID.randomUUID().toString()
            prefs.edit().putString(BeamProtocol.KEY_DEVICE_ID, generated).apply()
            generated
        }
        val defaultName = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
            .trim()
            .ifBlank { "Android Device" }
        deviceName = prefs.getString(BeamProtocol.KEY_DEVICE_NAME, defaultName) ?: defaultName

        permissionManager = PermissionManager(this)
        appBrowser = AppBrowserManager(applicationContext)
        discoveryManager = DeviceDiscoveryManager(
            context = applicationContext,
            deviceId = deviceId,
            deviceName = deviceName,
            onEvent = ::emitEvent
        )
        transferEngine = TransferEngine(
            context = applicationContext,
            prefs = prefs,
            appBrowser = appBrowser,
            deviceId = deviceId,
            deviceName = deviceName,
            onEvent = ::emitEvent,
            onTransferStateActive = ::setTransferLocksActive
        )

        // Start TCP server and mDNS advertisement off the main thread for instant launch
        backgroundExecutor.execute {
            val port = transferEngine.startServer()
            discoveryManager.setServerPort(port)
            discoveryManager.startAdvertisingOnly()
        }

        captureIncomingShareIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        captureIncomingShareIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, BeamProtocol.EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    // Flush any files shared into BeamDrop from another app
                    pendingSharedItems?.let { shared ->
                        pendingSharedItems = null
                        emitEvent("externalShare", mapOf("items" to shared))
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BeamProtocol.METHOD_CHANNEL)
            .setMethodCallHandler(::handleMethodCall)
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDeviceInfo" -> {
                backgroundExecutor.execute {
                    val info = buildDeviceInfoMap()
                    runOnUiThread { result.success(info) }
                }
            }

            "setDeviceName" -> {
                val raw = call.argument<String>("name") ?: ""
                val updated = raw.trim().ifBlank { deviceName }
                deviceName = updated
                prefs.edit().putString(BeamProtocol.KEY_DEVICE_NAME, updated).apply()
                discoveryManager.updateDeviceName(updated)
                transferEngine.updateDeviceName(updated)
                backgroundExecutor.execute {
                    val info = buildDeviceInfoMap()
                    runOnUiThread { result.success(info) }
                }
            }

            "getPermissions" -> result.success(permissionManager.getStatusMap())

            "requestPermissions" -> {
                permissionManager.requestAllPermissions { status ->
                    runOnUiThread { result.success(status) }
                }
            }

            "openInstallPermissionSettings" -> {
                permissionManager.openInstallPermissionSettings()
                result.success(true)
            }

            "openAppSettings" -> {
                permissionManager.openAppSettings()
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
                    runOnUiThread {
                        result.success(mapOf("ok" to ok, "error" to err))
                    }
                }
            }

            "createWifiDirectGroup" -> {
                discoveryManager.createWifiDirectGroup { ok, err ->
                    runOnUiThread {
                        result.success(mapOf("ok" to ok, "error" to err))
                    }
                }
            }

            "disconnectWifiDirect" -> {
                discoveryManager.disconnectWifiDirect { ok ->
                    runOnUiThread { result.success(ok) }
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
                    runOnUiThread { result.success(apps) }
                }
            }

            "getAppIcon" -> {
                val pkg = call.argument<String>("packageName") ?: ""
                iconExecutor.execute {
                    val bytes = appBrowser.getAppIconBytes(pkg)
                    runOnUiThread { result.success(bytes) }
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
                    result.error("INVALID_ARGS", "Recipient IP and at least one item are required.", null)
                    return
                }
                val batchId = transferEngine.sendItems(ip, port, targetName, specs)
                result.success(batchId)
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

            "setAutoAccept" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                transferEngine.setAutoAccept(enabled)
                result.success(enabled)
            }

            "getHistory" -> result.success(transferEngine.getHistoryList())

            "clearHistory" -> {
                transferEngine.clearHistory()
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

            else -> result.notImplemented()
        }
    }

    private fun buildDeviceInfoMap(): Map<String, Any?> {
        return mapOf(
            "id" to deviceId,
            "name" to deviceName,
            "port" to transferEngine.listeningPort,
            "primaryIp" to BeamProtocol.primaryIp(),
            "addresses" to BeamProtocol.getLocalIpv4Addresses(),
            "connectionUri" to discoveryManager.buildConnectionUri(),
            "autoAccept" to transferEngine.isAutoAccept(),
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
            startActivityForResult(intent, REQUEST_CODE_PICK_FILES)
        } catch (e: Exception) {
            pendingPickResult = null
            result.error("PICK_FAILED", e.message, null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_CODE_PICK_FILES) return
        val callback = pendingPickResult ?: return
        pendingPickResult = null

        if (resultCode != Activity.RESULT_OK || data == null) {
            callback.success(emptyList<Map<String, Any?>>())
            return
        }

        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { uris.add(it) }
            }
        } ?: data.data?.let { uris.add(it) }

        val items = uris.map { uri -> uriToShareItemMap(uri) }
        callback.success(items)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        permissionManager.onRequestPermissionsResult(requestCode)
    }

    private fun captureIncomingShareIntent(intent: Intent?) {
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
                val list: ArrayList<Uri>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
                }
                list?.let { uris.addAll(it) }
            }
        }
        if (uris.isNotEmpty()) {
            val mapped = uris.map { uriToShareItemMap(it) }
            if (eventSink != null) {
                emitEvent("externalShare", mapOf("items" to mapped))
            } else {
                pendingSharedItems = mapped
            }
        }
    }

    private fun uriToShareItemMap(uri: Uri): Map<String, Any?> {
        val (name, size) = BeamProtocol.queryUriDisplayInfo(applicationContext, uri)
        val mime = contentResolver.getType(uri) ?: BeamProtocol.guessMimeType(name)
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

    @Suppress("DEPRECATION")
    private fun setTransferLocksActive(active: Boolean) {
        try {
            if (active) {
                if (wakeLock == null) {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "BeamDrop::TransferWakeLock")
                }
                if (wakeLock?.isHeld == false) {
                    wakeLock?.acquire(15 * 60 * 1000L)
                }
                if (wifiLock == null) {
                    val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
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

    private fun emitEvent(type: String, payload: Map<String, Any?>) {
        runOnUiThread {
            eventSink?.success(
                mapOf(
                    "type" to type,
                    "data" to payload
                )
            )
        }
    }

    override fun onDestroy() {
        setTransferLocksActive(false)
        discoveryManager.destroy()
        transferEngine.destroy()
        backgroundExecutor.shutdownNow()
        iconExecutor.shutdownNow()
        super.onDestroy()
    }
}
