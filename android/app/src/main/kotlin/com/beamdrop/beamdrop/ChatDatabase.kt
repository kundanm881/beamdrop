package com.beamdrop.beamdrop

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import org.json.JSONArray
import org.json.JSONObject

/**
 * Local SQLite database (`beamdrop_chat.db`) for persisting chat messages,
 * group definitions, and unread counts across app restarts and background runs.
 */
class ChatDatabase(context: Context) :
    SQLiteOpenHelper(context.applicationContext, DB_NAME, null, DB_VERSION) {

    companion object {
        private const val DB_NAME = "beamdrop_chat.db"
        private const val DB_VERSION = 2

        private const val TABLE_MESSAGES = "chat_messages"
        private const val TABLE_GROUPS = "chat_groups"
        private const val TABLE_UNREAD = "chat_unread"
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS $TABLE_MESSAGES (
                id TEXT PRIMARY KEY,
                thread_key TEXT NOT NULL,
                peer_ip TEXT NOT NULL,
                peer_name TEXT NOT NULL,
                peer_port INTEGER NOT NULL,
                text TEXT NOT NULL,
                direction TEXT NOT NULL,
                timestamp_ms INTEGER NOT NULL,
                status TEXT NOT NULL,
                error TEXT,
                group_id TEXT,
                group_name TEXT,
                group_members_json TEXT,
                msg_type TEXT DEFAULT 'text',
                call_meta_json TEXT
            )
            """.trimIndent()
        )
        db.execSQL(
            "CREATE INDEX IF NOT EXISTS idx_chat_messages_thread_ts ON $TABLE_MESSAGES(thread_key, timestamp_ms)"
        )
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS $TABLE_GROUPS (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                members_json TEXT NOT NULL,
                created_at_ms INTEGER NOT NULL
            )
            """.trimIndent()
        )
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS $TABLE_UNREAD (
                thread_key TEXT PRIMARY KEY,
                unread_count INTEGER NOT NULL DEFAULT 0
            )
            """.trimIndent()
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        onCreate(db)
        if (oldVersion < 2) {
            try {
                db.execSQL("ALTER TABLE $TABLE_MESSAGES ADD COLUMN msg_type TEXT DEFAULT 'text'")
            } catch (_: Exception) {}
            try {
                db.execSQL("ALTER TABLE $TABLE_MESSAGES ADD COLUMN call_meta_json TEXT")
            } catch (_: Exception) {}
        }
    }

    @Synchronized
    fun upsertMessage(threadKey: String, data: Map<String, Any?>) {
        val id = (data["id"] as? String)?.trim().orEmpty()
        val text = (data["text"] as? String).orEmpty()
        if (id.isEmpty() || text.isEmpty()) return

        val rawMembers = data["groupMembers"] as? List<*>
        val membersJson = membersListToJson(rawMembers)
        val groupId = (data["groupId"] as? String)?.trim()?.ifEmpty { null }
        val groupName = (data["groupName"] as? String)?.trim()?.ifEmpty { null }
        val key = threadKey.trim().ifEmpty {
            if (groupId != null) "group:$groupId"
            else (data["peerIp"] as? String)?.trim().orEmpty()
        }
        if (key.isEmpty()) return

        val values = ContentValues().apply {
            put("id", id)
            put("thread_key", key)
            put("peer_ip", (data["peerIp"] as? String)?.trim().orEmpty())
            put("peer_name", (data["peerName"] as? String)?.trim().orEmpty().ifEmpty { "Device" })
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
            if (groupId != null) put("group_id", groupId) else putNull("group_id")
            if (groupName != null) put("group_name", groupName) else putNull("group_name")
            if (membersJson != null) put("group_members_json", membersJson) else putNull("group_members_json")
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
    fun deleteThread(threadKey: String) {
        if (threadKey.isBlank()) return
        writableDatabase.delete(TABLE_MESSAGES, "thread_key = ?", arrayOf(threadKey))
        writableDatabase.delete(TABLE_UNREAD, "thread_key = ?", arrayOf(threadKey))
    }

    @Synchronized
    fun upsertGroup(data: Map<String, Any?>) {
        val id = (data["id"] as? String)?.trim().orEmpty()
        if (id.isEmpty()) return
        val name = (data["name"] as? String)?.trim().orEmpty().ifEmpty { "Group Chat" }
        val membersJson = membersListToJson(data["members"] as? List<*>) ?: "[]"
        val createdAtMs =
            ((data["createdAtMs"] as? Number)?.toLong()) ?: System.currentTimeMillis()
        val values = ContentValues().apply {
            put("id", id)
            put("name", name)
            put("members_json", membersJson)
            put("created_at_ms", createdAtMs)
        }
        writableDatabase.insertWithOnConflict(
            TABLE_GROUPS,
            null,
            values,
            SQLiteDatabase.CONFLICT_REPLACE
        )
    }

    @Synchronized
    fun deleteGroup(id: String) {
        if (id.isBlank()) return
        writableDatabase.delete(TABLE_GROUPS, "id = ?", arrayOf(id))
        deleteThread("group:$id")
    }

    @Synchronized
    fun setUnreadCount(threadKey: String, count: Int) {
        if (threadKey.isBlank()) return
        if (count <= 0) {
            writableDatabase.delete(TABLE_UNREAD, "thread_key = ?", arrayOf(threadKey))
            return
        }
        val values = ContentValues().apply {
            put("thread_key", threadKey)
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
    fun loadSnapshot(): Map<String, Any?> {
        val messages = mutableListOf<Map<String, Any?>>()
        readableDatabase.rawQuery(
            "SELECT id, thread_key, peer_ip, peer_name, peer_port, text, direction, timestamp_ms, status, error, group_id, group_name, group_members_json, msg_type, call_meta_json FROM $TABLE_MESSAGES ORDER BY timestamp_ms ASC",
            null
        ).use { c ->
            while (c.moveToNext()) {
                val membersJson = c.getString(12)
                val msgType = if (c.isNull(13)) "text" else (c.getString(13) ?: "text")
                val callMetaJson = if (c.isNull(14)) null else c.getString(14)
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
                        "threadKey" to c.getString(1),
                        "peerIp" to c.getString(2),
                        "peerName" to c.getString(3),
                        "peerPort" to c.getInt(4),
                        "text" to c.getString(5),
                        "direction" to c.getString(6),
                        "timestampMs" to c.getLong(7),
                        "status" to c.getString(8),
                        "error" to if (c.isNull(9)) null else c.getString(9),
                        "groupId" to if (c.isNull(10)) null else c.getString(10),
                        "groupName" to if (c.isNull(11)) null else c.getString(11),
                        "groupMembers" to parseMembersJson(membersJson),
                        "messageType" to msgType,
                        "callMeta" to callMetaMap
                    )
                )
            }
        }

        val groups = mutableListOf<Map<String, Any?>>()
        readableDatabase.rawQuery(
            "SELECT id, name, members_json, created_at_ms FROM $TABLE_GROUPS ORDER BY created_at_ms DESC",
            null
        ).use { c ->
            while (c.moveToNext()) {
                groups.add(
                    mapOf(
                        "id" to c.getString(0),
                        "name" to c.getString(1),
                        "members" to parseMembersJson(c.getString(2)),
                        "createdAtMs" to c.getLong(3)
                    )
                )
            }
        }

        val unread = mutableMapOf<String, Int>()
        readableDatabase.rawQuery(
            "SELECT thread_key, unread_count FROM $TABLE_UNREAD WHERE unread_count > 0",
            null
        ).use { c ->
            while (c.moveToNext()) {
                unread[c.getString(0)] = c.getInt(1)
            }
        }

        return mapOf(
            "messages" to messages,
            "groups" to groups,
            "unread" to unread
        )
    }

    private fun membersListToJson(raw: List<*>?): String? {
        if (raw.isNullOrEmpty()) return null
        val arr = JSONArray()
        for (item in raw) {
            val map = item as? Map<*, *> ?: continue
            val ip = (map["ip"] as? String)?.trim().orEmpty()
            if (ip.isEmpty()) continue
            arr.put(
                JSONObject().apply {
                    put("ip", ip)
                    put("name", (map["name"] as? String)?.trim().orEmpty())
                    put("port", ((map["port"] as? Number)?.toInt()) ?: BeamProtocol.DEFAULT_PORT)
                }
            )
        }
        return if (arr.length() > 0) arr.toString() else null
    }

    private fun parseMembersJson(json: String?): List<Map<String, Any?>> {
        if (json.isNullOrBlank()) return emptyList()
        return try {
            val arr = JSONArray(json)
            val out = mutableListOf<Map<String, Any?>>()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val ip = obj.optString("ip", "").trim()
                if (ip.isEmpty()) continue
                out.add(
                    mapOf(
                        "ip" to ip,
                        "name" to obj.optString("name", ip),
                        "port" to obj.optInt("port", BeamProtocol.DEFAULT_PORT)
                    )
                )
            }
            out
        } catch (_: Exception) {
            emptyList()
        }
    }
}
