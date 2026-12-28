package com.beamdrop.beamdrop

import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Lightweight zero-server HTTPS pub/sub signaling & relay client keyed by each
 * device's permanent `BD-XXXX-XXXX-XXXX` ID (`ntfy.sh` SSE + POST).
 *
 * Used strictly as a rendezvous + internet fallback when two devices are NOT
 * reachable over local Wi-Fi / hotspot TCP (port 45454).
 */
class InternetSignalingClient(
    private val selfDeviceId: String,
    private val getDeviceName: () -> String,
    private val getLocalPort: () -> Int,
    private val onPacket: (JSONObject) -> Unit
) {
    companion object {
        private const val TAG = "BeamDropNet"
        private const val BASE_URL = "https://ntfy.sh"
        private const val CONNECT_TIMEOUT_MS = 10_000
        private const val READ_TIMEOUT_MS = 75_000
        private const val MAX_SEEN_IDS = 400
    }

    private val running = AtomicBoolean(false)
    private val sendExecutor = Executors.newSingleThreadExecutor()
    private val seenIds = ConcurrentHashMap<String, Long>()

    @Volatile
    private var sseConnection: HttpURLConnection? = null
    private var listenerThread: Thread? = null

    private val selfTopic: String = BeamProtocol.topicForDeviceId(selfDeviceId)

    @Volatile
    var isConnected: Boolean = false
        private set

    fun start() {
        if (running.getAndSet(true)) return
        listenerThread = Thread(::listenLoop, "BeamDrop-IdSignal").apply {
            isDaemon = true
            start()
        }
        Log.i(TAG, "InternetSignalingClient started for $selfDeviceId")
    }

    fun stop() {
        running.set(false)
        isConnected = false
        try {
            sseConnection?.disconnect()
        } catch (_: Exception) {}
        sseConnection = null
        listenerThread?.interrupt()
        listenerThread = null
        sendExecutor.shutdownNow()
    }

    fun sendPacket(
        targetDeviceId: String,
        type: String,
        extras: JSONObject = JSONObject(),
        onResult: ((Boolean, String?) -> Unit)? = null
    ) {
        val targetId = BeamProtocol.normalizeDeviceId(targetDeviceId)
        if (targetId.isEmpty() || targetId == selfDeviceId) {
            onResult?.invoke(false, "Invalid target Device ID")
            return
        }
        val packetId = UUID.randomUUID().toString()
        val envelope = JSONObject().apply {
            put("v", 2)
            put("packetId", packetId)
            put("type", type)
            put("senderId", selfDeviceId)
            put("senderName", getDeviceName())
            put("targetId", targetId)
            put("localPort", getLocalPort())
            put("localIps", JSONArray(BeamProtocol.getLocalIpv4Addresses().mapNotNull { it["ip"] }))
            put("ts", System.currentTimeMillis())
            val keys = extras.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                put(k, extras.get(k))
            }
        }
        val topic = BeamProtocol.topicForDeviceId(targetId)
        val bodyBytes = envelope.toString().toByteArray(StandardCharsets.UTF_8)

        sendExecutor.execute {
            var conn: HttpURLConnection? = null
            try {
                val url = URL("$BASE_URL/$topic")
                conn = (url.openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    doOutput = true
                    connectTimeout = CONNECT_TIMEOUT_MS
                    readTimeout = 10_000
                    setRequestProperty("Content-Type", "application/json; charset=utf-8")
                    setRequestProperty("Title", "bd")
                    setRequestProperty("Cache", "no")
                    setFixedLengthStreamingMode(bodyBytes.size)
                }
                conn.outputStream.use { it.write(bodyBytes) }
                val code = conn.responseCode
                val ok = code in 200..299
                if (!ok) {
                    Log.w(TAG, "sendPacket type=$type to $targetId HTTP $code")
                }
                onResult?.invoke(ok, if (ok) null else "HTTP $code")
            } catch (e: Exception) {
                Log.w(TAG, "sendPacket type=$type to $targetId failed: ${e.message}")
                onResult?.invoke(false, e.message ?: "Network error")
            } finally {
                try {
                    conn?.disconnect()
                } catch (_: Exception) {}
            }
        }
    }

    private fun listenLoop() {
        var backoffMs = 2_000L
        while (running.get()) {
            var conn: HttpURLConnection? = null
            try {
                val url = URL("$BASE_URL/$selfTopic/sse?since=15s")
                conn = (url.openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = CONNECT_TIMEOUT_MS
                    readTimeout = READ_TIMEOUT_MS
                    setRequestProperty("Accept", "text/event-stream")
                    setRequestProperty("Cache-Control", "no-cache")
                }
                sseConnection = conn
                val code = conn.responseCode
                if (code !in 200..299) {
                    throw IllegalStateException("SSE HTTP $code")
                }
                isConnected = true
                backoffMs = 2_000L
                Log.i(TAG, "SSE connected for $selfDeviceId")

                BufferedReader(InputStreamReader(conn.inputStream, StandardCharsets.UTF_8)).use { reader ->
                    while (running.get()) {
                        val line = reader.readLine() ?: break
                        if (!line.startsWith("data:")) continue
                        val rawJson = line.substring(5).trim()
                        if (rawJson.isEmpty()) continue
                        handleSseEvent(rawJson)
                    }
                }
            } catch (e: Exception) {
                if (running.get()) {
                    Log.d(TAG, "SSE disconnected: ${e.message}; retrying in ${backoffMs}ms")
                }
            } finally {
                isConnected = false
                sseConnection = null
                try {
                    conn?.disconnect()
                } catch (_: Exception) {}
            }

            if (!running.get()) break
            try {
                Thread.sleep(backoffMs)
            } catch (_: InterruptedException) {
                break
            }
            backoffMs = (backoffMs * 2).coerceAtMost(15_000L)
        }
    }

    private fun handleSseEvent(rawSseJson: String) {
        try {
            val wrapper = JSONObject(rawSseJson)
            if (wrapper.optString("event") != "message") return
            val messageStr = wrapper.optString("message", "").trim()
            if (messageStr.isEmpty()) return
            val packet = JSONObject(messageStr)
            val targetId = BeamProtocol.normalizeDeviceId(packet.optString("targetId", ""))
            val senderId = BeamProtocol.normalizeDeviceId(packet.optString("senderId", ""))
            if (targetId != selfDeviceId || senderId.isEmpty() || senderId == selfDeviceId) return

            val packetId = packet.optString("packetId", "")
            if (packetId.isNotEmpty()) {
                val now = System.currentTimeMillis()
                if (seenIds.putIfAbsent(packetId, now) != null) return
                if (seenIds.size > MAX_SEEN_IDS) {
                    val cutoff = now - 5 * 60_000L
                    seenIds.entries.removeIf { it.value < cutoff }
                }
            }

            val ts = packet.optLong("ts", 0L)
            if (ts > 0L && kotlin.math.abs(System.currentTimeMillis() - ts) > 5 * 60_000L) {
                return
            }

            onPacket(packet)
        } catch (e: Exception) {
            Log.d(TAG, "Ignored malformed SSE packet: ${e.message}")
        }
    }
}
