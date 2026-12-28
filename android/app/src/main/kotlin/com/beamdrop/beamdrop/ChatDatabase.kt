package com.beamdrop.beamdrop

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import org.json.JSONObject

/**
 * Local SQLite database (`beamdrop_chat.db`) owned entirely by Kotlin.
 * Stores 1:1 chat messages (including call events), unread counters, and
 * known local peers indexed by each device's permanent unique `device_id`.
 */
class ChatDatabase(context: Context) :
    SQLiteOpenHelper(context.applicationContext, DB_NAME, null, DB_VERSION) {

    companion object {
        private const val DB_NAME = "beamdrop_chat.db"
        private const val DB_VERSION = 3

        private const val TABLE_MESSAGES = "chat_messages"
        private const val TABLE_UNREAD = "chat_unread"
        private const val TABLE_PEERS = "known_peers"
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS $TABLE_MESSAGES (
                id TEXT PRIMARY KEY,
                peer_id TEXT NOT NULL,
                peer_ip TEXT NOT NULL,
                peer_name TEXT NOT NULL,
                peer_port INTEGER NOT NULL,
                text TEXT NOT NULL,
                direction TEXT NOT NULL,
                timestamp_ms INTEGER NOT NULL,
                status TEXT NOT NULL,
                error TEXT,
                msg_type TEXT DEFAULT 'text',
                call_meta_json TEXT
            )
            """.trimIndent()
        )
        db.execSQL(
            "CREATE INDEX IF NOT EXISTS idx_chat_messages_peer_ts ON $TABLE_MESSAGES(peer_id, timestamp_ms)"
        )
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS $TABLE_UNREAD (
                peer_id TEXT PRIMARY KEY,
                unread_count INTEGER NOT NULL DEFAULT 0
            )
            """.trimIndent()
        )
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS $TABLE_PEERS (
                device_id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                ip TEXT NOT NULL,
                port INTEGER NOT NULL,
                transport TEXT NOT NULL,
                last_seen_ms INTEGER NOT NULL
            )
            """.trimIndent()
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        db.execSQL("DROP TABLE IF EXISTS chat_groups")
        db.execSQL("DROP TABLE IF EXISTS $TABLE_MESSAGES")
        db.execSQL("DROP TABLE IF EXISTS $TABLE_UNREAD")
        db.execSQL("DROP TABLE IF EXISTS $TABLE_PEERS")
        onCreate(db)
    }

    @Synchronized
    fun upsertPeer(
        deviceId: String,
        name: String,
        ip: String,
        port: Int,
        transport: String = "lan",
        lastSeenMs: Long = System.currentTimeMillis()
    ) {
        val cleanId = deviceId.trim()
        val cleanIp = BeamProtocol.normalizeIp(ip)
        val cleanTransport = transport.ifBlank { "lan" }
        val isInternet = cleanTransport == "internet"
        if (cleanId.isEmpty()) return
        if (!isInternet && (cleanIp.isEmpty() || cleanIp == "0.0.0.0")) return
        val storedIp = if (cleanIp.isEmpty()) "0.0.0.0" else cleanIp
        val values = ContentValues().apply {
            put("device_id", cleanId)
            put("name", name.trim().ifEmpty { if (storedIp != "0.0.0.0") storedIp else cleanId })
            put("ip", storedIp)
            put("port", if (port in 1..65535) port else BeamProtocol.DEFAULT_PORT)
            put("transport", cleanTransport)
            put("last_seen_ms", lastSeenMs)
        }
        writableDatabase.insertWithOnConflict(
            TABLE_PEERS,
            null,
            values,
            SQLiteDatabase.CONFLICT_REPLACE
        )
    }

    @Synchronized
    fun findPeerById(deviceId: String): Map<String, Any?>? {
        val cleanId = deviceId.trim()
        if (cleanId.isEmpty()) return null
        readableDatabase.rawQuery(
            "SELECT device_id, name, ip, port, transport, last_seen_ms FROM $TABLE_PEERS WHERE device_id = ? LIMIT 1",
            arrayOf(cleanId)
        ).use { c ->
            if (!c.moveToFirst()) return null
            return mapOf(
                "id" to c.getString(0),
                "name" to c.getString(1),
                "ip" to c.getString(2),
                "port" to c.getInt(3),
                "transport" to c.getString(4),
                "lastSeenMs" to c.getLong(5),
                "status" to "connected"
            )
        }
    }

    @Synchronized
    fun findPeerIdByIp(ip: String): String? {
        val cleanIp = BeamProtocol.normalizeIp(ip)
        if (cleanIp.isEmpty() || cleanIp == "0.0.0.0") return null
        readableDatabase.rawQuery(
            "SELECT device_id FROM $TABLE_PEERS WHERE ip = ? ORDER BY last_seen_ms DESC LIMIT 1",
            arrayOf(cleanIp)
        ).use { c ->
            return if (c.moveToFirst()) c.getString(0) else null
        }
    }

    @Synchronized
    fun deletePeer(peerId: String) {
        if (peerId.isBlank()) return
        writableDatabase.delete(TABLE_PEERS, "device_id = ?", arrayOf(peerId))
    }

    @Synchronized
    fun loadPeers(): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        readableDatabase.rawQuery(
            "SELECT device_id, name, ip, port, transport, last_seen_ms FROM $TABLE_PEERS ORDER BY last_seen_ms DESC",
            null
        ).use { c ->
            while (c.moveToNext()) {
                out.add(
                    mapOf(
                        "id" to c.getString(0),
                        "name" to c.getString(1),
                        "ip" to c.getString(2),
                        "port" to c.getInt(3),
                        "transport" to c.getString(4),
                        "lastSeenMs" to c.getLong(5),
                        "status" to "connected"
                    )
                )
            }
        }
        return out
    }

    @Synchronized
    fun upsertMessage(data: Map<String, Any?>) {
        val id = (data["id"] as? String)?.trim().orEmpty()
        val text = (data["text"] as? String).orEmpty()
        if (id.isEmpty() || text.isEmpty()) return
        val peerIp = BeamProtocol.normalizeIp(data["peerIp"] as? String)
        val peerId = (data["peerId"] as? String)?.trim()?.ifEmpty { null } ?: peerIp
        if (peerId.isEmpty()) return

        val values = ContentValues().apply {
            put("id", id)
            put("peer_id", peerId)
            put("peer_ip", peerIp)
            put("peer_name", (data["peerName"] as? String)?.trim().orEmpty().ifEmpty { peerIp.ifEmpty { "Device" } })
            put("peer_port", ((data["peerPort"] as? Number)?.toInt()) ?: BeamProtocol.DEFAULT_PORT)
            put("text", text)
            put("direction", (data["direction"] as? String)?.trim().orEmpty().ifEmpty { "received" })
            put(
                "timestamp_ms",
                ((data["timestampMs"] as? Number)?.toLong()) ?: System.currentTimeMillis()
            )
            put("status", (data["status"] as? String)?.trim().orEmpty().ifEmpty { "received" })
            val err = data["error"] as? String
            if (err != null) put("error", err) else putNull("error")
            val msgType = (data["messageType"] as? String)?.trim()?.ifEmpty { "text" } ?: "text"
            put("msg_type", msgType)
            val rawCallMeta = data["callMeta"] as? Map<*, *>
            if (rawCallMeta != null) {
                val obj = JSONObject()
                for ((k, v) in rawCallMeta) {
                    if (k != null && v != null) obj.put(k.toString(), v)
                }
                put("call_meta_json", obj.toString())
            } else {
                putNull("call_meta_json")
            }
        }
        writableDatabase.insertWithOnConflict(
            TABLE_MESSAGES,
            null,
            values,
            SQLiteDatabase.CONFLICT_REPLACE
        )
    }

    @Synchronized
    fun updateMessageStatus(id: String, status: String, error: String?) {
        if (id.isBlank()) return
        val values = ContentValues().apply {
            put("status", status)
            if (error != null) put("error", error) else putNull("error")
        }
        writableDatabase.update(TABLE_MESSAGES, values, "id = ?", arrayOf(id))
    }

    @Synchronized
    fun markMessagesRead(ids: List<String>) {
        if (ids.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            val values = ContentValues().apply {
                put("status", "read")
                putNull("error")
            }
            for (id in ids) {
                if (id.isNotBlank()) {
                    db.update(TABLE_MESSAGES, values, "id = ? AND direction = 'sent'", arrayOf(id))
                }
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun deleteMessage(id: String) {
        if (id.isBlank()) return
        writableDatabase.delete(TABLE_MESSAGES, "id = ?", arrayOf(id))
    }

    @Synchronized
    fun deleteThread(peerId: String) {
        if (peerId.isBlank()) return
        writableDatabase.delete(TABLE_MESSAGES, "peer_id = ?", arrayOf(peerId))
        writableDatabase.delete(TABLE_UNREAD, "peer_id = ?", arrayOf(peerId))
    }

    @Synchronized
    fun setUnreadCount(peerId: String, count: Int) {
        if (peerId.isBlank()) return
        if (count <= 0) {
            writableDatabase.delete(TABLE_UNREAD, "peer_id = ?", arrayOf(peerId))
            return
        }
        val values = ContentValues().apply {
            put("peer_id", peerId)
            put("unread_count", count)
        }
        writableDatabase.insertWithOnConflict(
            TABLE_UNREAD,
            null,
            values,
            SQLiteDatabase.CONFLICT_REPLACE
        )
    }

    @Synchronized
    fun incrementUnread(peerId: String) {
        if (peerId.isBlank()) return
        var current = 0
        readableDatabase.rawQuery(
            "SELECT unread_count FROM $TABLE_UNREAD WHERE peer_id = ? LIMIT 1",
            arrayOf(peerId)
        ).use { c ->
            if (c.moveToFirst()) current = c.getInt(0)
        }
        setUnreadCount(peerId, current + 1)
    }

    @Synchronized
    fun loadSnapshot(): Map<String, Any?> {
        val messages = mutableListOf<Map<String, Any?>>()
        readableDatabase.rawQuery(
            "SELECT id, peer_id, peer_ip, peer_name, peer_port, text, direction, timestamp_ms, status, error, msg_type, call_meta_json FROM $TABLE_MESSAGES ORDER BY timestamp_ms ASC",
            null
        ).use { c ->
            while (c.moveToNext()) {
                val msgType = if (c.isNull(10)) "text" else (c.getString(10) ?: "text")
                val callMetaJson = if (c.isNull(11)) null else c.getString(11)
                val callMetaMap: Map<String, Any?>? = if (!callMetaJson.isNullOrBlank()) {
                    try {
                        val obj = JSONObject(callMetaJson)
                        buildMap {
                            val keys = obj.keys()
                            while (keys.hasNext()) {
                                val k = keys.next()
                                put(k, obj.opt(k))
                            }
                        }
                    } catch (_: Exception) {
                        null
                    }
                } else null
                messages.add(
                    mapOf(
                        "id" to c.getString(0),
                        "peerId" to c.getString(1),
                        "peerIp" to c.getString(2),
                        "peerName" to c.getString(3),
                        "peerPort" to c.getInt(4),
                        "text" to c.getString(5),
                        "direction" to c.getString(6),
                        "timestampMs" to c.getLong(7),
                        "status" to c.getString(8),
                        "error" to if (c.isNull(9)) null else c.getString(9),
                        "messageType" to msgType,
                        "callMeta" to callMetaMap
                    )
                )
            }
        }

        val unread = mutableMapOf<String, Int>()
        readableDatabase.rawQuery(
            "SELECT peer_id, unread_count FROM $TABLE_UNREAD WHERE unread_count > 0",
            null
        ).use { c ->
            while (c.moveToNext()) {
                unread[c.getString(0)] = c.getInt(1)
            }
        }

        return mapOf(
            "messages" to messages,
            "unread" to unread,
            "peers" to loadPeers()
        )
    }
}
