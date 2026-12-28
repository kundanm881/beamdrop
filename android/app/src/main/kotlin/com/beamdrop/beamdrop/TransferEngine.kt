package com.beamdrop.beamdrop

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.SystemClock
import android.provider.MediaStore
import androidx.core.content.FileProvider
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import com.beamdrop.beamdrop.BeamProtocol.toHexString

class TransferEngine(
    private val context: Context,
    private val prefs: SharedPreferences,
    private val appBrowser: AppBrowserManager,
    private val deviceId: String,
    private var deviceName: String,
    private val onEvent: (String, Map<String, Any?>) -> Unit,
    private val onTransferStateActive: (Boolean) -> Unit,
    private val isPeerConnected: (String, String?) -> Boolean = { _, _ -> false }
) {
    private val executor = Executors.newCachedThreadPool()
    private val callSignalExecutor = Executors.newFixedThreadPool(4)
    private val localStunServer = LocalStunServer()
    private val isRunning = AtomicBoolean(false)
    private var serverSocket: ServerSocket? = null
    var listeningPort: Int = BeamProtocol.DEFAULT_PORT
        private set

    @Volatile
    private var internetCode: String = prefs.getString(BeamProtocol.KEY_INTERNET_CODE, "") ?: ""

    private val cancelFlags = ConcurrentHashMap<String, AtomicBoolean>()
    private val pauseFlags = ConcurrentHashMap<String, AtomicBoolean>()
    private val pauseMonitors = ConcurrentHashMap<String, Any>()
    private val activeSockets = ConcurrentHashMap<String, Socket>()
    private val pendingApprovals = ConcurrentHashMap<String, PendingApproval>()
    private val historyLock = Any()
    private val history: MutableList<TransferRecord> =
        TransferRecord.listFromJsonString(prefs.getString(BeamProtocol.KEY_HISTORY, null))

    private class PendingApproval(
        val latch: CountDownLatch = CountDownLatch(1),
        val accepted: AtomicReference<Boolean?> = AtomicReference(null)
    )

    fun updateDeviceName(name: String) {
        deviceName = name.trim().ifBlank { "BeamDrop Device" }
    }

    fun updateInternetCode(code: String) {
        internetCode = code.trim()
    }

    fun hasHistoryWithIp(ip: String): Boolean {
        val normalized = BeamProtocol.normalizeIp(ip)
        if (normalized.isEmpty() || normalized == "0.0.0.0") return false
        return synchronized(historyLock) {
            history.any { BeamProtocol.normalizeIp(it.peerIp) == normalized }
        }
    }

    fun startServer(): Int {
        if (isRunning.getAndSet(true)) return listeningPort
        val socket = try {
            ServerSocket().apply {
                reuseAddress = true
                bind(InetSocketAddress(BeamProtocol.DEFAULT_PORT))
            }
        } catch (_: Exception) {
            ServerSocket().apply {
                reuseAddress = true
                bind(InetSocketAddress(0))
            }
        }
        serverSocket = socket
        listeningPort = socket.localPort
        emitEvent("serverState", mapOf("running" to true, "port" to listeningPort))

        executor.execute {
            while (isRunning.get()) {
                try {
                    val client = socket.accept()
                    executor.execute { handleIncomingConnection(client) }
                } catch (_: Exception) {
                    if (!isRunning.get()) break
                }
            }
        }
        return listeningPort
    }

    fun stopServer() {
        isRunning.set(false)
        try {
            serverSocket?.close()
        } catch (_: Exception) {
            // Ignored
        }
        serverSocket = null
        activeSockets.values.forEach {
            try {
                it.close()
            } catch (_: Exception) {
                // Ignored
            }
        }
        activeSockets.clear()
        pendingApprovals.values.forEach {
            it.accepted.compareAndSet(null, false)
            it.latch.countDown()
        }
        pendingApprovals.clear()
        emitEvent("serverState", mapOf("running" to false, "port" to listeningPort))
    }

    fun respondToIncoming(batchId: String, accepted: Boolean) {
        val pending = pendingApprovals.remove(batchId) ?: return
        pending.accepted.set(accepted)
        pending.latch.countDown()
    }

    fun cancelTransfer(batchId: String) {
        cancelFlags[batchId]?.set(true)
        pauseFlags[batchId]?.set(false)
        pauseMonitors[batchId]?.let { lock ->
            synchronized(lock) { (lock as Object).notifyAll() }
        }
        activeSockets[batchId]?.let {
            try {
                it.close()
            } catch (_: Exception) {
                // Ignored
            }
        }
        pendingApprovals.remove(batchId)?.let {
            it.accepted.set(false)
            it.latch.countDown()
        }
    }

    fun pauseTransfer(batchId: String) {
        pauseFlags.getOrPut(batchId) { AtomicBoolean(false) }.set(true)
        activeSockets[batchId]?.let {
            try {
                it.soTimeout = 0
            } catch (_: Exception) {
                // Ignored
            }
        }
    }

    fun resumeTransfer(batchId: String) {
        pauseFlags[batchId]?.set(false)
        activeSockets[batchId]?.let {
            try {
                it.soTimeout = BeamProtocol.SOCKET_READ_TIMEOUT_MS
            } catch (_: Exception) {
                // Ignored
            }
        }
        pauseMonitors[batchId]?.let { lock ->
            synchronized(lock) { (lock as Object).notifyAll() }
        }
    }

    private fun waitIfPaused(
        batchId: String,
        direction: String,
        peerName: String,
        peerIp: String,
        itemName: String,
        itemIndex: Int,
        itemCount: Int,
        bytesTransferred: Long,
        totalBytes: Long,
        cancelFlag: AtomicBoolean
    ) {
        val flag = pauseFlags.getOrPut(batchId) { AtomicBoolean(false) }
        val lock = pauseMonitors.getOrPut(batchId) { Any() }
        if (!flag.get()) return

        emitProgress(
            batchId = batchId,
            direction = direction,
            peerName = peerName,
            peerIp = peerIp,
            status = "paused",
            itemName = itemName,
            itemIndex = itemIndex,
            itemCount = itemCount,
            bytesTransferred = bytesTransferred,
            totalBytes = totalBytes,
            speedBps = 0L
        )
        synchronized(lock) {
            while (flag.get() && !cancelFlag.get()) {
                try {
                    (lock as Object).wait(500L)
                } catch (_: InterruptedException) {
                    break
                }
            }
        }
        if (cancelFlag.get()) throw CancelledException()
        emitProgress(
            batchId = batchId,
            direction = direction,
            peerName = peerName,
            peerIp = peerIp,
            status = "transferring",
            itemName = itemName,
            itemIndex = itemIndex,
            itemCount = itemCount,
            bytesTransferred = bytesTransferred,
            totalBytes = totalBytes,
            speedBps = 0L
        )
    }

    fun sendItems(
        targetIp: String,
        targetPort: Int,
        targetName: String,
        items: List<ShareItemSpec>
    ): String {
        val batchId = UUID.randomUUID().toString()
        val cancelFlag = AtomicBoolean(false)
        cancelFlags[batchId] = cancelFlag

        executor.execute {
            var socket: Socket? = null
            val tempFiles = mutableListOf<File>()
            val resolvedEntries = mutableListOf<PreparedSendEntry>()
            val totalBytes = try {
                onTransferStateActive(true)
                emitProgress(
                    batchId = batchId,
                    direction = "send",
                    peerName = targetName,
                    peerIp = targetIp,
                    status = "preparing",
                    itemName = items.firstOrNull()?.name ?: "Items",
                    itemIndex = 0,
                    itemCount = items.size,
                    bytesTransferred = 0L,
                    totalBytes = items.sumOf { maxOf(0L, it.size) },
                    speedBps = 0L
                )

                // Prepare APKs / split APK bundles / file streams metadata
                for (item in items) {
                    if (cancelFlag.get()) throw CancelledException()
                    if (item.kind == "app" && !item.packageName.isNullOrBlank()) {
                        val prepared = appBrowser.prepareAppArchiveForSend(item.packageName)
                        if (prepared.isTemp) tempFiles.add(prepared.file)
                        val shareName = if (prepared.isSplitArchive && !item.name.endsWith(".apks")) {
                            item.name.substringBeforeLast('.') + ".apks"
                        } else if (!prepared.isSplitArchive && !item.name.endsWith(".apk")) {
                            item.name + ".apk"
                        } else item.name
                        resolvedEntries.add(
                            PreparedSendEntry(
                                spec = item.copy(
                                    name = BeamProtocol.sanitizeFileName(shareName),
                                    size = prepared.file.length(),
                                    mimeType = prepared.mimeType,
                                    isSplitApk = prepared.isSplitArchive
                                ),
                                file = prepared.file,
                                contentUri = null
                            )
                        )
                    } else {
                        val uri = Uri.parse(item.uriOrPath)
                        val file = if (uri.scheme == "file" || uri.scheme == null) {
                            File(uri.path ?: item.uriOrPath)
                        } else null
                        val actualSize = if (file != null && file.exists()) {
                            file.length()
                        } else {
                            val (_, qSize) = BeamProtocol.queryUriDisplayInfo(context, uri)
                            if (qSize > 0) qSize else item.size
                        }
                        resolvedEntries.add(
                            PreparedSendEntry(
                                spec = item.copy(size = actualSize),
                                file = file,
                                contentUri = if (file == null) uri else null
                            )
                        )
                    }
                }
                resolvedEntries.sumOf { maxOf(0L, it.spec.size) }
            } catch (e: Exception) {
                val status = if (e is CancelledException) "cancelled" else "failed"
                emitProgress(
                    batchId = batchId,
                    direction = "send",
                    peerName = targetName,
                    peerIp = targetIp,
                    status = status,
                    itemName = items.firstOrNull()?.name ?: "Items",
                    itemIndex = 0,
                    itemCount = items.size,
                    bytesTransferred = 0L,
                    totalBytes = 0L,
                    speedBps = 0L,
                    error = if (status == "failed") e.message ?: "Failed to prepare files" else null
                )
                cleanupSend(batchId, socket, tempFiles)
                return@execute
            }

            try {
                emitProgress(
                    batchId = batchId,
                    direction = "send",
                    peerName = targetName,
                    peerIp = targetIp,
                    status = "connecting",
                    itemName = resolvedEntries.firstOrNull()?.spec?.name ?: "Items",
                    itemIndex = 0,
                    itemCount = resolvedEntries.size,
                    bytesTransferred = 0L,
                    totalBytes = totalBytes,
                    speedBps = 0L
                )

                val s = Socket()
                s.tcpNoDelay = true
                s.soTimeout = BeamProtocol.SOCKET_READ_TIMEOUT_MS
                s.connect(InetSocketAddress(targetIp, targetPort), BeamProtocol.SOCKET_CONNECT_TIMEOUT_MS)
                socket = s
                activeSockets[batchId] = s

                val out = DataOutputStream(BufferedOutputStream(s.getOutputStream(), BeamProtocol.CHUNK_SIZE))
                val input = DataInputStream(BufferedInputStream(s.getInputStream(), BeamProtocol.CHUNK_SIZE))

                val itemsArray = JSONArray()
                resolvedEntries.forEach { itemsArray.put(it.spec.toJson()) }
                val manifest = JSONObject().apply {
                    put("version", BeamProtocol.PROTOCOL_VERSION)
                    put("batchId", batchId)
                    put("senderId", deviceId)
                    put("senderName", deviceName)
                    put("totalBytes", totalBytes)
                    put("items", itemsArray)
                }
                writeJsonFrame(out, manifest)

                emitProgress(
                    batchId = batchId,
                    direction = "send",
                    peerName = targetName,
                    peerIp = targetIp,
                    status = "waiting_approval",
                    itemName = resolvedEntries.firstOrNull()?.spec?.name ?: "Items",
                    itemIndex = 0,
                    itemCount = resolvedEntries.size,
                    bytesTransferred = 0L,
                    totalBytes = totalBytes,
                    speedBps = 0L
                )

                // Wait for receiver response (up to 60s via socket read timeout)
                val response = readJsonFrame(input)
                val accepted = response.optBoolean("accepted", false)
                if (!accepted) {
                    val reason = response.optString("reason", "Declined by receiver")
                    emitProgress(
                        batchId = batchId,
                        direction = "send",
                        peerName = targetName,
                        peerIp = targetIp,
                        status = "declined",
                        itemName = resolvedEntries.firstOrNull()?.spec?.name ?: "Items",
                        itemIndex = 0,
                        itemCount = resolvedEntries.size,
                        bytesTransferred = 0L,
                        totalBytes = totalBytes,
                        speedBps = 0L,
                        error = reason
                    )
                    resolvedEntries.forEach { entry ->
                        addHistory(
                            TransferRecord(
                                id = UUID.randomUUID().toString(),
                                batchId = batchId,
                                direction = "sent",
                                peerName = targetName,
                                peerIp = targetIp,
                                itemName = entry.spec.name,
                                kind = entry.spec.kind,
                                size = entry.spec.size,
                                mimeType = entry.spec.mimeType,
                                savedPath = null,
                                status = "declined",
                                sha256 = null,
                                verified = false,
                                timestampMs = System.currentTimeMillis(),
                                error = reason
                            )
                        )
                    }
                    return@execute
                }

                // Stream each item + send per-item SHA-256 trailer
                val buffer = ByteArray(BeamProtocol.CHUNK_SIZE)
                var globalBytes = 0L
                val startTimeMs = SystemClock.elapsedRealtime()
                var lastEmitMs = 0L

                resolvedEntries.forEachIndexed { index, entry ->
                    if (cancelFlag.get()) throw CancelledException()
                    val digest = BeamProtocol.newSha256()
                    val inputStream: InputStream = when {
                        entry.file != null -> FileInputStream(entry.file)
                        entry.contentUri != null -> context.contentResolver.openInputStream(entry.contentUri)
                            ?: throw IllegalStateException("Cannot open ${entry.spec.name}")
                        else -> throw IllegalStateException("Missing source for ${entry.spec.name}")
                    }

                    out.writeLong(entry.spec.size)
                    var itemBytes = 0L
                    inputStream.use { stream ->
                        val buffered = BufferedInputStream(stream, BeamProtocol.CHUNK_SIZE)
                        while (true) {
                            if (cancelFlag.get()) throw CancelledException()
                            waitIfPaused(
                                batchId = batchId,
                                direction = "send",
                                peerName = targetName,
                                peerIp = targetIp,
                                itemName = entry.spec.name,
                                itemIndex = index,
                                itemCount = resolvedEntries.size,
                                bytesTransferred = globalBytes,
                                totalBytes = maxOf(totalBytes, globalBytes),
                                cancelFlag = cancelFlag
                            )
                            val read = buffered.read(buffer)
                            if (read <= 0) break
                            out.write(buffer, 0, read)
                            digest.update(buffer, 0, read)
                            itemBytes += read
                            globalBytes += read

                            val now = SystemClock.elapsedRealtime()
                            if (now - lastEmitMs >= 100) {
                                lastEmitMs = now
                                val elapsedSec = maxOf(0.05, (now - startTimeMs) / 1000.0)
                                val speed = (globalBytes / elapsedSec).toLong()
                                emitProgress(
                                    batchId = batchId,
                                    direction = "send",
                                    peerName = targetName,
                                    peerIp = targetIp,
                                    status = "transferring",
                                    itemName = entry.spec.name,
                                    itemIndex = index,
                                    itemCount = resolvedEntries.size,
                                    bytesTransferred = globalBytes,
                                    totalBytes = maxOf(totalBytes, globalBytes),
                                    speedBps = speed
                                )
                            }
                        }
                    }
                    out.flush()
                    val shaHex = digest.digest().toHexString()
                    writeJsonFrame(out, JSONObject().apply {
                        put("id", entry.spec.id)
                        put("size", itemBytes)
                        put("sha256", shaHex)
                    })

                    val ack = readJsonFrame(input)
                    val verified = ack.optBoolean("verified", false)

                    addHistory(
                        TransferRecord(
                            id = UUID.randomUUID().toString(),
                            batchId = batchId,
                            direction = "sent",
                            peerName = targetName,
                            peerIp = targetIp,
                            itemName = entry.spec.name,
                            kind = entry.spec.kind,
                            size = itemBytes,
                            mimeType = entry.spec.mimeType,
                            savedPath = entry.file?.absolutePath,
                            status = "completed",
                            sha256 = shaHex,
                            verified = verified,
                            timestampMs = System.currentTimeMillis()
                        )
                    )
                }

                val elapsedSec = maxOf(0.05, (SystemClock.elapsedRealtime() - startTimeMs) / 1000.0)
                emitProgress(
                    batchId = batchId,
                    direction = "send",
                    peerName = targetName,
                    peerIp = targetIp,
                    status = "completed",
                    itemName = resolvedEntries.lastOrNull()?.spec?.name ?: "Items",
                    itemIndex = resolvedEntries.size,
                    itemCount = resolvedEntries.size,
                    bytesTransferred = globalBytes,
                    totalBytes = maxOf(totalBytes, globalBytes),
                    speedBps = (globalBytes / elapsedSec).toLong(),
                    verified = true
                )
            } catch (e: Exception) {
                val cancelled = cancelFlag.get() || e is CancelledException
                emitProgress(
                    batchId = batchId,
                    direction = "send",
                    peerName = targetName,
                    peerIp = targetIp,
                    status = if (cancelled) "cancelled" else "failed",
                    itemName = resolvedEntries.firstOrNull()?.spec?.name ?: "Items",
                    itemIndex = 0,
                    itemCount = resolvedEntries.size,
                    bytesTransferred = 0L,
                    totalBytes = totalBytes,
                    speedBps = 0L,
                    error = if (cancelled) null else (e.message ?: "Transfer failed")
                )
            } finally {
                cleanupSend(batchId, socket, tempFiles)
            }
        }
        return batchId
    }

    fun sendChatMessage(
        targetIp: String,
        targetPort: Int,
        messageId: String,
        text: String,
        groupId: String? = null,
        groupName: String? = null,
        groupMembers: List<Map<String, Any?>>? = null,
        onResult: (Boolean, String?, String?) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        val cleanText = text.trim()
        if (cleanIp.isEmpty() || cleanIp == "0.0.0.0" || targetPort !in 1..65535) {
            onResult(false, null, "Invalid recipient address ($targetIp:$targetPort).")
            return
        }
        if (cleanText.isEmpty()) {
            onResult(false, null, "Message cannot be empty.")
            return
        }
        val payload = JSONObject().apply {
            put("version", BeamProtocol.PROTOCOL_VERSION)
            put("type", "chat")
            put("messageId", messageId)
            put("senderId", deviceId)
            put("senderName", deviceName)
            put("senderPort", listeningPort)
            put("text", cleanText.take(4000))
            put("timestampMs", System.currentTimeMillis())
            if (!groupId.isNullOrBlank()) {
                put("groupId", groupId)
                put("groupName", groupName ?: "Group Chat")
                if (!groupMembers.isNullOrEmpty()) {
                    val arr = JSONArray()
                    groupMembers.forEach { m ->
                        val obj = JSONObject()
                        obj.put("ip", BeamProtocol.normalizeIp(m["ip"] as? String))
                        obj.put("name", (m["name"] as? String) ?: "")
                        obj.put("port", ((m["port"] as? Number)?.toInt()) ?: BeamProtocol.DEFAULT_PORT)
                        arr.put(obj)
                    }
                    put("groupMembers", arr)
                }
            }
        }
        sendChatFrame(
            targetIp = cleanIp,
            targetPort = targetPort,
            payload = payload,
            connectTimeoutMs = 5_000,
            readTimeoutMs = 8_000
        ) { ok, ack, err ->
            if (ok) {
                val status = ack?.optString("status", "received") ?: "received"
                onResult(true, status.ifBlank { "received" }, null)
            } else {
                onResult(false, null, err ?: "Could not deliver message")
            }
        }
    }

    fun sendChatRead(
        targetIp: String,
        targetPort: Int,
        messageIds: List<String>,
        onResult: (Boolean) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        if (cleanIp.isEmpty() || cleanIp == "0.0.0.0" || targetPort !in 1..65535 || messageIds.isEmpty()) {
            onResult(false)
            return
        }
        val arr = JSONArray()
        messageIds.forEach { arr.put(it) }
        val payload = JSONObject().apply {
            put("version", BeamProtocol.PROTOCOL_VERSION)
            put("type", "chat_read")
            put("senderId", deviceId)
            put("senderName", deviceName)
            put("senderPort", listeningPort)
            put("messageIds", arr)
            put("readAtMs", System.currentTimeMillis())
        }
        sendChatFrame(
            targetIp = cleanIp,
            targetPort = targetPort,
            payload = payload,
            connectTimeoutMs = 3_000,
            readTimeoutMs = 4_000
        ) { ok, _, _ -> onResult(ok) }
    }

    fun sendChatTyping(
        targetIp: String,
        targetPort: Int,
        isTyping: Boolean,
        onResult: (Boolean) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        if (cleanIp.isEmpty() || cleanIp == "0.0.0.0" || targetPort !in 1..65535) {
            onResult(false)
            return
        }
        val payload = JSONObject().apply {
            put("version", BeamProtocol.PROTOCOL_VERSION)
            put("type", "chat_typing")
            put("senderId", deviceId)
            put("senderName", deviceName)
            put("senderPort", listeningPort)
            put("isTyping", isTyping)
        }
        sendChatFrame(
            targetIp = cleanIp,
            targetPort = targetPort,
            payload = payload,
            connectTimeoutMs = 2_500,
            readTimeoutMs = 3_000
        ) { ok, _, _ -> onResult(ok) }
    }

    fun sendPeerInfo(
        targetIp: String,
        targetPort: Int,
        onResult: (Boolean, Map<String, Any?>?) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        if (cleanIp.isEmpty() || cleanIp == "0.0.0.0" || targetPort !in 1..65535) {
            onResult(false, null)
            return
        }
        val payload = JSONObject().apply {
            put("version", BeamProtocol.PROTOCOL_VERSION)
            put("type", "peer_info")
            put("senderId", deviceId)
            put("senderName", deviceName)
            put("senderPort", listeningPort)
            put("internetCode", internetCode)
            put("localIp", BeamProtocol.primaryIp())
        }
        sendChatFrame(
            targetIp = cleanIp,
            targetPort = targetPort,
            payload = payload,
            connectTimeoutMs = 2_000,
            readTimeoutMs = 3_000
        ) { ok, ack, _ ->
            if (ok && ack != null) {
                val remoteIp = BeamProtocol.normalizeIp(ack.optString("localIp", "")).ifEmpty { cleanIp }
                onResult(
                    true,
                    mapOf(
                        "deviceId" to ack.optString("senderId", ""),
                        "name" to ack.optString("senderName", ""),
                        "localIp" to remoteIp,
                        "localPort" to ack.optInt("senderPort", targetPort),
                        "internetCode" to ack.optString("internetCode", "")
                    )
                )
            } else {
                onResult(false, null)
            }
        }
    }

    fun sendCallSignal(
        targetIp: String,
        targetPort: Int,
        signalJson: String,
        onResult: (Boolean) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(targetIp)
        if (cleanIp.isEmpty() || cleanIp == "0.0.0.0" || targetPort !in 1..65535) {
            onResult(false)
            return
        }
        val stunPort = localStunServer.ensureStarted()
        val payload = JSONObject().apply {
            put("version", BeamProtocol.PROTOCOL_VERSION)
            put("type", "call_signal")
            put("senderId", deviceId)
            put("senderName", deviceName)
            put("senderPort", listeningPort)
            if (stunPort > 0) put("senderStunPort", stunPort)
            put("signal", JSONObject(signalJson))
        }
        sendChatFrame(
            targetIp = cleanIp,
            targetPort = targetPort,
            payload = payload,
            connectTimeoutMs = 3_500,
            readTimeoutMs = 4_000,
            worker = callSignalExecutor
        ) { ok, _, err ->
            if (!ok) {
                android.util.Log.w(
                    "BeamDropCall",
                    "sendCallSignal failed to $cleanIp:$targetPort: ${err ?: "unknown"}"
                )
            }
            onResult(ok)
        }
    }

    private fun sendChatFrame(
        targetIp: String,
        targetPort: Int,
        payload: JSONObject,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
        worker: java.util.concurrent.Executor = executor,
        onResult: (Boolean, JSONObject?, String?) -> Unit
    ) {
        worker.execute {
            var socket: Socket? = null
            try {
                val s = Socket()
                s.tcpNoDelay = true
                s.connect(InetSocketAddress(targetIp, targetPort), connectTimeoutMs)
                s.soTimeout = readTimeoutMs
                socket = s

                val out = DataOutputStream(BufferedOutputStream(s.getOutputStream(), 4 * 1024))
                val input = DataInputStream(BufferedInputStream(s.getInputStream(), 4 * 1024))

                writeJsonFrame(out, payload)

                val ack = readJsonFrame(input)
                val ok = ack.optBoolean("ok", false)
                if (ok) {
                    onResult(true, ack, null)
                } else {
                    onResult(false, ack, ack.optString("error", "Message was not accepted"))
                }
            } catch (_: java.net.ConnectException) {
                onResult(false, null, "Device is unreachable on $targetIp:$targetPort.")
            } catch (_: java.net.SocketTimeoutException) {
                onResult(false, null, "Connection timed out. Check Wi-Fi or Wi-Fi Direct.")
            } catch (e: Exception) {
                onResult(false, null, e.message ?: "Could not deliver message")
            } finally {
                try {
                    socket?.close()
                } catch (_: Exception) {
                    // Ignored
                }
            }
        }
    }

    private fun handleIncomingConnection(client: Socket) {
        var batchId = UUID.randomUUID().toString()
        var senderName = "Unknown Device"
        val senderIp = BeamProtocol.normalizeIp(client.inetAddress?.hostAddress).ifEmpty { "0.0.0.0" }
        val cancelFlag = AtomicBoolean(false)
        var isChatFrame = false

        try {
            client.tcpNoDelay = true
            client.soTimeout = BeamProtocol.SOCKET_READ_TIMEOUT_MS

            val input = DataInputStream(BufferedInputStream(client.getInputStream(), BeamProtocol.CHUNK_SIZE))
            val out = DataOutputStream(BufferedOutputStream(client.getOutputStream(), BeamProtocol.CHUNK_SIZE))

            val manifest = readJsonFrame(input)
            when (manifest.optString("type", "transfer")) {
                "chat" -> {
                    isChatFrame = true
                    handleIncomingChatMessage(manifest, senderIp, out)
                    return
                }
                "chat_read" -> {
                    isChatFrame = true
                    handleIncomingChatRead(manifest, senderIp, out)
                    return
                }
                "chat_typing" -> {
                    isChatFrame = true
                    handleIncomingChatTyping(manifest, senderIp, out)
                    return
                }
                "peer_info" -> {
                    isChatFrame = true
                    handleIncomingPeerInfo(manifest, senderIp, out)
                    return
                }
                "call_signal" -> {
                    isChatFrame = true
                    handleIncomingCallSignal(manifest, senderIp, out)
                    return
                }
            }

            onTransferStateActive(true)
            batchId = manifest.optString("batchId", batchId)
            val senderId = manifest.optString("senderId", "").trim().ifEmpty { null }
            senderName = manifest.optString("senderName", senderName)
            val totalBytes = manifest.optLong("totalBytes", 0L)
            val itemsJson = manifest.optJSONArray("items") ?: JSONArray()
            val itemList = mutableListOf<IncomingItem>()
            for (i in 0 until itemsJson.length()) {
                val obj = itemsJson.getJSONObject(i)
                itemList.add(
                    IncomingItem(
                        id = obj.optString("id", UUID.randomUUID().toString()),
                        name = BeamProtocol.sanitizeFileName(obj.optString("name", "file_$i")),
                        kind = obj.optString("kind", "file"),
                        size = obj.optLong("size", 0L),
                        mimeType = obj.optString("mimeType", "application/octet-stream"),
                        packageName = if (obj.has("packageName")) obj.optString("packageName") else null,
                        versionName = if (obj.has("versionName")) obj.optString("versionName") else null,
                        isSplitApk = obj.optBoolean("isSplitApk", false)
                    )
                )
            }

            cancelFlags[batchId] = cancelFlag
            activeSockets[batchId] = client

            val accepted = if (isPeerConnected(senderIp, senderId)) {
                true
            } else {
                val approval = PendingApproval()
                pendingApprovals[batchId] = approval
                emitEvent(
                    "incomingRequest",
                    mapOf(
                        "batchId" to batchId,
                        "senderName" to senderName,
                        "senderIp" to senderIp,
                        "totalBytes" to totalBytes,
                        "items" to itemList.map { it.toMap() }
                    )
                )
                val answered = approval.latch.await(55, TimeUnit.SECONDS)
                pendingApprovals.remove(batchId)
                answered && approval.accepted.get() == true
            }

            if (!accepted) {
                writeJsonFrame(out, JSONObject().apply {
                    put("accepted", false)
                    put("reason", "Transfer declined by recipient")
                })
                emitProgress(
                    batchId = batchId,
                    direction = "receive",
                    peerName = senderName,
                    peerIp = senderIp,
                    status = "declined",
                    itemName = itemList.firstOrNull()?.name ?: "Items",
                    itemIndex = 0,
                    itemCount = itemList.size,
                    bytesTransferred = 0L,
                    totalBytes = totalBytes,
                    speedBps = 0L
                )
                return
            }

            writeJsonFrame(out, JSONObject().apply { put("accepted", true) })

            val buffer = ByteArray(BeamProtocol.CHUNK_SIZE)
            var globalBytes = 0L
            val startTimeMs = SystemClock.elapsedRealtime()
            var lastEmitMs = 0L
            var allVerified = true

            itemList.forEachIndexed { index, item ->
                if (cancelFlag.get()) throw CancelledException()
                val expectedSize = input.readLong()
                val digest = BeamProtocol.newSha256()

                val target = createReceiveOutputTarget(item.name, item.mimeType)
                var receivedBytes = 0L
                try {
                    BufferedOutputStream(target.outputStream, BeamProtocol.CHUNK_SIZE).use { fos ->
                        var remaining = expectedSize
                        while (remaining > 0) {
                            if (cancelFlag.get()) throw CancelledException()
                            waitIfPaused(
                                batchId = batchId,
                                direction = "receive",
                                peerName = senderName,
                                peerIp = senderIp,
                                itemName = item.name,
                                itemIndex = index,
                                itemCount = itemList.size,
                                bytesTransferred = globalBytes,
                                totalBytes = maxOf(totalBytes, globalBytes),
                                cancelFlag = cancelFlag
                            )
                            val toRead = minOf(buffer.size.toLong(), remaining).toInt()
                            val read = input.read(buffer, 0, toRead)
                            if (read < 0) throw EOFException("Connection closed unexpectedly")
                            fos.write(buffer, 0, read)
                            digest.update(buffer, 0, read)
                            remaining -= read
                            receivedBytes += read
                            globalBytes += read

                            val now = SystemClock.elapsedRealtime()
                            if (now - lastEmitMs >= 100) {
                                lastEmitMs = now
                                val elapsedSec = maxOf(0.05, (now - startTimeMs) / 1000.0)
                                emitProgress(
                                    batchId = batchId,
                                    direction = "receive",
                                    peerName = senderName,
                                    peerIp = senderIp,
                                    status = "transferring",
                                    itemName = item.name,
                                    itemIndex = index,
                                    itemCount = itemList.size,
                                    bytesTransferred = globalBytes,
                                    totalBytes = maxOf(totalBytes, globalBytes),
                                    speedBps = (globalBytes / elapsedSec).toLong()
                                )
                            }
                        }
                        fos.flush()
                    }
                    target.commit()
                } catch (e: Exception) {
                    target.abort()
                    throw e
                }

                val trailer = readJsonFrame(input)
                val expectedSha = trailer.optString("sha256", "")
                val actualSha = digest.digest().toHexString()
                val verified = expectedSha.isNotEmpty() && expectedSha.equals(actualSha, ignoreCase = true)
                if (!verified) allVerified = false

                writeJsonFrame(out, JSONObject().apply {
                    put("id", item.id)
                    put("verified", verified)
                    put("sha256", actualSha)
                })

                addHistory(
                    TransferRecord(
                        id = UUID.randomUUID().toString(),
                        batchId = batchId,
                        direction = "received",
                        peerName = senderName,
                        peerIp = senderIp,
                        itemName = item.name,
                        kind = item.kind,
                        size = receivedBytes,
                        mimeType = item.mimeType,
                        savedPath = target.referencePath,
                        status = "completed",
                        sha256 = actualSha,
                        verified = verified,
                        timestampMs = System.currentTimeMillis()
                    )
                )
            }

            val elapsedSec = maxOf(0.05, (SystemClock.elapsedRealtime() - startTimeMs) / 1000.0)
            emitProgress(
                batchId = batchId,
                direction = "receive",
                peerName = senderName,
                peerIp = senderIp,
                status = "completed",
                itemName = itemList.lastOrNull()?.name ?: "Items",
                itemIndex = itemList.size,
                itemCount = itemList.size,
                bytesTransferred = globalBytes,
                totalBytes = maxOf(totalBytes, globalBytes),
                speedBps = (globalBytes / elapsedSec).toLong(),
                verified = allVerified
            )
        } catch (e: Exception) {
            if (!isChatFrame && e !is EOFException) {
                val cancelled = cancelFlag.get() || e is CancelledException
                emitProgress(
                    batchId = batchId,
                    direction = "receive",
                    peerName = senderName,
                    peerIp = senderIp,
                    status = if (cancelled) "cancelled" else "failed",
                    itemName = "Incoming transfer",
                    itemIndex = 0,
                    itemCount = 1,
                    bytesTransferred = 0L,
                    totalBytes = 0L,
                    speedBps = 0L,
                    error = if (cancelled) null else (e.message ?: "Receive failed")
                )
            }
        } finally {
            if (!isChatFrame) {
                cancelFlags.remove(batchId)
                pauseFlags.remove(batchId)
                pauseMonitors.remove(batchId)
                activeSockets.remove(batchId)
                pendingApprovals.remove(batchId)
            }
            try {
                client.close()
            } catch (_: Exception) {
                // Ignored
            }
            if (!isChatFrame && activeSockets.isEmpty()) {
                onTransferStateActive(false)
            }
        }
    }

    private fun handleIncomingPeerInfo(
        manifest: JSONObject,
        senderIp: String,
        out: DataOutputStream
    ) {
        val remoteDeviceId = manifest.optString("senderId", "").trim()
        val remoteName = manifest.optString("senderName", "").trim().ifEmpty { senderIp }
        val remotePort = manifest.optInt("senderPort", BeamProtocol.DEFAULT_PORT)
        val remoteInternetCode = manifest.optString("internetCode", "").trim()
        val reportedLocalIp = BeamProtocol.normalizeIp(manifest.optString("localIp", ""))
            .ifEmpty { senderIp }
        writeJsonFrame(out, JSONObject().apply {
            put("ok", true)
            put("senderId", deviceId)
            put("senderName", deviceName)
            put("senderPort", listeningPort)
            put("internetCode", internetCode)
            put("localIp", BeamProtocol.primaryIp())
        })
        onEvent(
            "peerInfo",
            mapOf(
                "deviceId" to remoteDeviceId,
                "name" to remoteName,
                "localIp" to if (senderIp != "0.0.0.0") senderIp else reportedLocalIp,
                "localPort" to remotePort,
                "internetCode" to remoteInternetCode
            )
        )
    }

    private fun handleIncomingCallSignal(
        manifest: JSONObject,
        senderIp: String,
        out: DataOutputStream
    ) {
        val remoteName = manifest.optString("senderName", "").trim().ifEmpty { senderIp }
        val remotePort = manifest.optInt("senderPort", BeamProtocol.DEFAULT_PORT)
        val remoteStunPort = manifest.optInt("senderStunPort", 0)
        val localStunPort = localStunServer.ensureStarted()
        val signalObj = manifest.optJSONObject("signal")
        writeJsonFrame(out, JSONObject().apply {
            put("ok", true)
            if (localStunPort > 0) put("senderStunPort", localStunPort)
        })
        if (signalObj == null) return
        android.util.Log.d(
            "BeamDropCall",
            "recv callSignal kind=${signalObj.optString("kind")} from $senderIp:$remotePort (stun=$remoteStunPort)"
        )
        onEvent(
            "callSignal",
            mapOf(
                "peerIp" to senderIp,
                "peerName" to remoteName,
                "peerPort" to remotePort,
                "peerStunPort" to remoteStunPort,
                "signalJson" to signalObj.toString()
            )
        )
    }

    private fun handleIncomingChatMessage(
        manifest: JSONObject,
        senderIp: String,
        out: DataOutputStream
    ) {
        val messageId = manifest.optString("messageId", UUID.randomUUID().toString())
        val senderName = manifest.optString("senderName", "Device")
        val senderPort = manifest.optInt("senderPort", BeamProtocol.DEFAULT_PORT)
        val text = manifest.optString("text", "").trim().take(4000)
        val timestampMs = manifest.optLong("timestampMs", System.currentTimeMillis())

        if (text.isEmpty()) {
            writeJsonFrame(out, JSONObject().apply {
                put("ok", false)
                put("messageId", messageId)
                put("error", "Empty message")
            })
            return
        }

        writeJsonFrame(out, JSONObject().apply {
            put("ok", true)
            put("messageId", messageId)
            put("status", "received")
        })

        val groupId = manifest.optString("groupId", "").trim().ifEmpty { null }
        val groupName = manifest.optString("groupName", "").trim().ifEmpty { null }
        val rawMembers = manifest.optJSONArray("groupMembers")
        val groupMembers = if (rawMembers != null && rawMembers.length() > 0) {
            val out = mutableListOf<Map<String, Any?>>()
            for (i in 0 until rawMembers.length()) {
                val obj = rawMembers.optJSONObject(i) ?: continue
                val mip = BeamProtocol.normalizeIp(obj.optString("ip", ""))
                if (mip.isEmpty()) continue
                out.add(
                    mapOf(
                        "ip" to mip,
                        "name" to obj.optString("name", mip),
                        "port" to obj.optInt("port", BeamProtocol.DEFAULT_PORT)
                    )
                )
            }
            out
        } else null

        emitEvent(
            "chatMessage",
            mapOf(
                "id" to messageId,
                "peerIp" to senderIp,
                "peerName" to senderName,
                "peerPort" to senderPort,
                "text" to text,
                "direction" to "received",
                "timestampMs" to timestampMs,
                "status" to "received",
                "groupId" to groupId,
                "groupName" to groupName,
                "groupMembers" to groupMembers
            )
        )
    }

    private fun handleIncomingChatRead(
        manifest: JSONObject,
        senderIp: String,
        out: DataOutputStream
    ) {
        val rawIds = manifest.optJSONArray("messageIds") ?: JSONArray()
        val messageIds = mutableListOf<String>()
        for (i in 0 until rawIds.length()) {
            val id = rawIds.optString(i, "").trim()
            if (id.isNotEmpty()) messageIds.add(id)
        }
        writeJsonFrame(out, JSONObject().apply {
            put("ok", true)
        })
        if (messageIds.isNotEmpty()) {
            emitEvent(
                "chatRead",
                mapOf(
                    "peerIp" to senderIp,
                    "messageIds" to messageIds,
                    "readAtMs" to manifest.optLong("readAtMs", System.currentTimeMillis())
                )
            )
        }
    }

    private fun handleIncomingChatTyping(
        manifest: JSONObject,
        senderIp: String,
        out: DataOutputStream
    ) {
        val senderName = manifest.optString("senderName", "Device")
        val senderPort = manifest.optInt("senderPort", BeamProtocol.DEFAULT_PORT)
        val isTyping = manifest.optBoolean("isTyping", false)
        writeJsonFrame(out, JSONObject().apply {
            put("ok", true)
        })
        emitEvent(
            "chatTyping",
            mapOf(
                "peerIp" to senderIp,
                "peerName" to senderName,
                "peerPort" to senderPort,
                "isTyping" to isTyping
            )
        )
    }

    private fun createReceiveOutputTarget(rawName: String, mimeType: String): ReceiveOutputTarget {
        val safeName = BeamProtocol.sanitizeFileName(rawName)
        val resolvedMime = BeamProtocol.guessMimeType(safeName, mimeType)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.MIME_TYPE, resolvedMime)
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    "${Environment.DIRECTORY_DOWNLOADS}/${BeamProtocol.DOWNLOAD_SUBDIR}"
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            if (uri != null) {
                val os = resolver.openOutputStream(uri)
                if (os != null) {
                    return ReceiveOutputTarget(
                        outputStream = os,
                        referencePath = uri.toString(),
                        commit = {
                            val done = ContentValues().apply {
                                put(MediaStore.Downloads.IS_PENDING, 0)
                            }
                            resolver.update(uri, done, null, null)
                        },
                        abort = {
                            try {
                                resolver.delete(uri, null, null)
                            } catch (_: Exception) {
                                // Ignored
                            }
                        }
                    )
                }
            }
        }

        // Fallback for Android 9 and below (or if MediaStore insert fails)
        @Suppress("DEPRECATION")
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            BeamProtocol.DOWNLOAD_SUBDIR
        ).apply { mkdirs() }
        val targetFile = uniqueFile(dir, safeName)
        return ReceiveOutputTarget(
            outputStream = FileOutputStream(targetFile),
            referencePath = targetFile.absolutePath,
            commit = { /* already written */ },
            abort = { targetFile.delete() }
        )
    }

    private fun uniqueFile(dir: File, fileName: String): File {
        var candidate = File(dir, fileName)
        if (!candidate.exists()) return candidate
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        var index = 1
        while (candidate.exists()) {
            candidate = File(dir, "${stem}_($index)$ext")
            index++
        }
        return candidate
    }

    fun openFileOrInstall(pathOrUri: String, mimeType: String): Pair<Boolean, String?> {
        return try {
            val resolvedMime = BeamProtocol.guessMimeType(pathOrUri, mimeType)
            val uri: Uri = if (pathOrUri.startsWith("content://")) {
                Uri.parse(pathOrUri)
            } else {
                val file = File(pathOrUri)
                if (!file.exists()) return false to "File not found on device."
                FileProvider.getUriForFile(
                    context,
                    "${context.packageName}.fileprovider",
                    file
                )
            }

            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, resolvedMime)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(intent)
            true to null
        } catch (e: Exception) {
            false to (e.message ?: "No compatible app found to open this file.")
        }
    }

    fun getHistoryList(): List<Map<String, Any?>> = synchronized(historyLock) {
        history.map { it.toMap() }
    }

    fun addExternalHistoryRecord(
        batchId: String,
        direction: String,
        peerName: String,
        peerIp: String,
        itemName: String,
        kind: String,
        size: Long,
        mimeType: String,
        savedPath: String?,
        status: String = "completed"
    ) {
        addHistory(
            TransferRecord(
                id = UUID.randomUUID().toString(),
                batchId = batchId,
                direction = direction,
                peerName = peerName,
                peerIp = peerIp,
                itemName = itemName,
                kind = kind,
                size = size,
                mimeType = mimeType,
                savedPath = savedPath,
                status = status,
                sha256 = null,
                verified = false,
                timestampMs = System.currentTimeMillis()
            )
        )
    }

    fun createWebRtcIncomingFile(fileName: String, mimeType: String): Pair<String, String>? {
        return try {
            val safeName = BeamProtocol.sanitizeFileName(fileName)
            val cacheDir = File(context.cacheDir, "webrtc_incoming").apply { mkdirs() }
            val tempFile = uniqueFile(cacheDir, safeName)
            tempFile.createNewFile()
            tempFile.absolutePath to BeamProtocol.guessMimeType(safeName, mimeType)
        } catch (_: Exception) {
            null
        }
    }

    fun appendTempFileBytes(tempPath: String, bytes: ByteArray): Boolean {
        return try {
            FileOutputStream(File(tempPath), true).use { it.write(bytes) }
            true
        } catch (_: Exception) {
            false
        }
    }

    fun commitWebRtcIncomingFile(
        tempPath: String,
        fileName: String,
        mimeType: String
    ): String? {
        val tempFile = File(tempPath)
        if (!tempFile.exists()) return null
        val target = createReceiveOutputTarget(fileName, mimeType)
        return try {
            FileInputStream(tempFile).use { input ->
                BufferedOutputStream(target.outputStream, BeamProtocol.CHUNK_SIZE).use { out ->
                    input.copyTo(out, BeamProtocol.CHUNK_SIZE)
                    out.flush()
                }
            }
            target.commit()
            tempFile.delete()
            target.referencePath
        } catch (_: Exception) {
            target.abort()
            null
        }
    }

    fun readShareItemChunk(
        uriOrPath: String,
        packageName: String?,
        offset: Long,
        length: Int
    ): Map<String, Any?> {
        return try {
            val resolvedFile: File?
            val stream: InputStream
            if (!packageName.isNullOrBlank()) {
                val prepared = appBrowser.prepareAppArchiveForSend(packageName)
                resolvedFile = prepared.file
                stream = FileInputStream(prepared.file)
            } else {
                val uri = Uri.parse(uriOrPath)
                if (uri.scheme == "file" || uri.scheme == null) {
                    val file = File(uri.path ?: uriOrPath)
                    resolvedFile = file
                    stream = FileInputStream(file)
                } else {
                    resolvedFile = null
                    stream = context.contentResolver.openInputStream(uri)
                        ?: return mapOf("ok" to false, "error" to "Cannot open file")
                }
            }

            stream.use { input ->
                if (offset > 0) {
                    var skipped = 0L
                    while (skipped < offset) {
                        val s = input.skip(offset - skipped)
                        if (s <= 0) {
                            if (input.read() < 0) break
                            skipped += 1
                        } else {
                            skipped += s
                        }
                    }
                }
                val buf = ByteArray(length.coerceIn(1024, 64 * 1024))
                val read = input.read(buf)
                val outBytes = if (read > 0) buf.copyOf(read) else ByteArray(0)
                val totalSize = resolvedFile?.length() ?: -1L
                mapOf(
                    "ok" to true,
                    "bytes" to outBytes,
                    "eof" to (read <= 0),
                    "totalSize" to totalSize
                )
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to (e.message ?: "Read failed"))
        }
    }

    fun deleteHistoryRecord(id: String) {
        if (id.isBlank()) return
        val snapshot = synchronized(historyLock) {
            val removed = history.removeAll { it.id == id }
            if (!removed) return
            prefs.edit()
                .putString(BeamProtocol.KEY_HISTORY, TransferRecord.listToJsonString(history))
                .apply()
            history.map { it.toMap() }
        }
        emitEvent("historyUpdated", mapOf("history" to snapshot))
    }

    fun deleteHistoryForPeer(peerIp: String) {
        val normalized = BeamProtocol.normalizeIp(peerIp)
        if (normalized.isEmpty()) return
        val snapshot = synchronized(historyLock) {
            val removed = history.removeAll {
                BeamProtocol.normalizeIp(it.peerIp) == normalized
            }
            if (!removed) return
            prefs.edit()
                .putString(BeamProtocol.KEY_HISTORY, TransferRecord.listToJsonString(history))
                .apply()
            history.map { it.toMap() }
        }
        emitEvent("historyUpdated", mapOf("history" to snapshot))
    }

    private fun addHistory(record: TransferRecord) {
        val snapshot = synchronized(historyLock) {
            history.add(0, record)
            while (history.size > BeamProtocol.MAX_HISTORY_ITEMS) {
                history.removeAt(history.lastIndex)
            }
            prefs.edit()
                .putString(BeamProtocol.KEY_HISTORY, TransferRecord.listToJsonString(history))
                .apply()
            history.map { it.toMap() }
        }
        emitEvent("historyUpdated", mapOf("history" to snapshot))
    }

    private fun cleanupSend(batchId: String, socket: Socket?, tempFiles: List<File>) {
        cancelFlags.remove(batchId)
        activeSockets.remove(batchId)
        try {
            socket?.close()
        } catch (_: Exception) {
            // Ignored
        }
        tempFiles.forEach { file ->
            try {
                file.delete()
            } catch (_: Exception) {
                // Ignored
            }
        }
        if (activeSockets.isEmpty()) {
            onTransferStateActive(false)
        }
    }

    private fun writeJsonFrame(out: DataOutputStream, json: JSONObject) {
        val bytes = json.toString().toByteArray(StandardCharsets.UTF_8)
        out.writeInt(bytes.size)
        out.write(bytes)
        out.flush()
    }

    private fun readJsonFrame(input: DataInputStream): JSONObject {
        val length = input.readInt()
        if (length <= 0 || length > BeamProtocol.MAX_HEADER_BYTES) {
            throw IllegalStateException("Invalid frame header length: $length")
        }
        val bytes = ByteArray(length)
        input.readFully(bytes)
        return JSONObject(String(bytes, StandardCharsets.UTF_8))
    }

    private fun emitProgress(
        batchId: String,
        direction: String,
        peerName: String,
        peerIp: String,
        status: String,
        itemName: String,
        itemIndex: Int,
        itemCount: Int,
        bytesTransferred: Long,
        totalBytes: Long,
        speedBps: Long,
        verified: Boolean = false,
        error: String? = null
    ) {
        val progress = if (totalBytes > 0) {
            (bytesTransferred.toDouble() / totalBytes.toDouble()).coerceIn(0.0, 1.0)
        } else if (status == "completed") 1.0 else 0.0

        val etaSeconds = if (speedBps > 0 && totalBytes > bytesTransferred) {
            ((totalBytes - bytesTransferred) / speedBps).toInt()
        } else 0

        emitEvent(
            "transferProgress",
            mapOf(
                "batchId" to batchId,
                "direction" to direction,
                "peerName" to peerName,
                "peerIp" to peerIp,
                "status" to status,
                "itemName" to itemName,
                "itemIndex" to itemIndex,
                "itemCount" to itemCount,
                "bytesTransferred" to bytesTransferred,
                "totalBytes" to totalBytes,
                "progress" to progress,
                "speedBps" to speedBps,
                "etaSeconds" to etaSeconds,
                "verified" to verified,
                "error" to error
            )
        )
    }

    private fun emitEvent(type: String, payload: Map<String, Any?>) {
        onEvent(type, payload)
    }

    fun destroy() {
        stopServer()
        localStunServer.stop()
        executor.shutdownNow()
        callSignalExecutor.shutdownNow()
    }

    private class CancelledException : Exception("Cancelled")

    private data class PreparedSendEntry(
        val spec: ShareItemSpec,
        val file: File?,
        val contentUri: Uri?
    )

    private data class IncomingItem(
        val id: String,
        val name: String,
        val kind: String,
        val size: Long,
        val mimeType: String,
        val packageName: String?,
        val versionName: String?,
        val isSplitApk: Boolean
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "id" to id,
            "name" to name,
            "kind" to kind,
            "size" to size,
            "mimeType" to mimeType,
            "packageName" to packageName,
            "versionName" to versionName,
            "isSplitApk" to isSplitApk
        )
    }

    private class ReceiveOutputTarget(
        val outputStream: OutputStream,
        val referencePath: String,
        val commit: () -> Unit,
        val abort: () -> Unit
    )
}
