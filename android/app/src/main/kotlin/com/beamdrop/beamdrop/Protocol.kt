package com.beamdrop.beamdrop

import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.Inet4Address
import java.net.NetworkInterface
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID

object BeamProtocol {
    const val METHOD_CHANNEL = "com.beamdrop.share/native"
    const val EVENT_CHANNEL = "com.beamdrop.share/events"

    const val SERVICE_TYPE = "_beamdrop._tcp."
    const val DEFAULT_PORT = 45454
    const val PROTOCOL_VERSION = 1
    const val CHUNK_SIZE = 64 * 1024 // 64 KB
    const val SOCKET_CONNECT_TIMEOUT_MS = 8_000
    const val SOCKET_READ_TIMEOUT_MS = 60_000
    const val MAX_HEADER_BYTES = 2 * 1024 * 1024 // 2 MB safety cap
    const val PREFS_NAME = "beamdrop_prefs"
    const val KEY_DEVICE_ID = "device_id"
    const val KEY_DEVICE_NAME = "device_name"
    const val KEY_PROFILE_BIO = "profile_bio"
    const val KEY_PROFILE_AVATAR = "profile_avatar"
    const val KEY_PROFILE_COLOR = "profile_color"
    const val KEY_BACKGROUND_ENABLED = "background_enabled"
    const val KEY_THEME_MODE = "theme_mode"
    const val KEY_INCLUDE_SYSTEM_APPS = "include_system_apps"
    const val KEY_HISTORY = "transfer_history"
    const val DOWNLOAD_SUBDIR = "BeamDrop"
    const val MAX_HISTORY_ITEMS = 200

    /**
     * Generates a unique, permanent device ID tied to this Android device.
     * Uses `Settings.Secure.ANDROID_ID` (persists across restarts, clear-data,
     * and reinstalls) hashed with SHA-256 into a readable `BD-XXXX-XXXX-XXXX`
     * identifier. Falls back to a persisted random UUID only on rare emulators
     * that return a null/blank or known dummy `ANDROID_ID`.
     */
    fun resolveStableDeviceId(context: Context, prefs: SharedPreferences): String {
        val rawAndroidId = try {
            Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ANDROID_ID
            )?.trim()?.lowercase(Locale.ROOT)
        } catch (_: Exception) {
            null
        }
        val validAndroidId = !rawAndroidId.isNullOrBlank() &&
            rawAndroidId != "9774d56d682e549c" &&
            rawAndroidId.length >= 8

        val resolved = if (validAndroidId) {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest("beamdrop:$rawAndroidId".toByteArray(Charsets.UTF_8))
            val hex = digest.joinToString("") { "%02X".format(it) }.take(12)
            "BD-${hex.substring(0, 4)}-${hex.substring(4, 8)}-${hex.substring(8, 12)}"
        } else {
            val existing = prefs.getString(KEY_DEVICE_ID, null)?.trim()
            if (!existing.isNullOrBlank()) {
                existing
            } else {
                val randomHex = UUID.randomUUID().toString()
                    .replace("-", "")
                    .uppercase(Locale.ROOT)
                    .take(12)
                "BD-${randomHex.substring(0, 4)}-${randomHex.substring(4, 8)}-${randomHex.substring(8, 12)}"
            }
        }
        if (prefs.getString(KEY_DEVICE_ID, null) != resolved) {
            prefs.edit().putString(KEY_DEVICE_ID, resolved).apply()
        }
        return resolved
    }

    private val DEVICE_ID_REGEX = Regex("^BD-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$")

    /**
     * Normalizes a user-entered Device ID into `BD-XXXX-XXXX-XXXX` uppercase form.
     * Accepts raw hex with or without `BD-` prefix, spaces, or dashes.
     * Returns empty string when invalid.
     */
    fun normalizeDeviceId(raw: String?): String {
        if (raw.isNullOrBlank()) return ""
        val alnum = raw.trim().uppercase(Locale.ROOT).replace(Regex("[^0-9A-F]"), "")
        val hex = if (raw.trim().uppercase(Locale.ROOT).startsWith("BD") && alnum.length == 14 && alnum.startsWith("BD")) {
            alnum.substring(2)
        } else if (alnum.length == 12) {
            alnum
        } else {
            return ""
        }
        if (hex.length != 12) return ""
        return "BD-${hex.substring(0, 4)}-${hex.substring(4, 8)}-${hex.substring(8, 12)}"
    }

    fun isValidDeviceId(raw: String?): Boolean {
        val normalized = normalizeDeviceId(raw)
        return normalized.isNotEmpty() && DEVICE_ID_REGEX.matches(normalized)
    }

    /** Computes a deterministic, non-reversible rendezvous topic for a Device ID. */
    fun topicForDeviceId(deviceId: String): String {
        val normalized = normalizeDeviceId(deviceId).ifEmpty { deviceId.trim().uppercase(Locale.ROOT) }
        val digest = MessageDigest.getInstance("SHA-256")
            .digest("beamdrop:v2:rendezvous:$normalized".toByteArray(Charsets.UTF_8))
        return "bd2_" + digest.joinToString("") { "%02x".format(it) }.take(20)
    }

    fun getLocalIpv4Addresses(): List<Map<String, String>> {
        val results = mutableListOf<Map<String, String>>()
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return results
            for (nif in interfaces) {
                if (!nif.isUp || nif.isLoopback) continue
                val addrs = nif.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        val iface = nif.name ?: "net"
                        val kind = when {
                            iface.startsWith("p2p") -> "wifi_direct"
                            iface.startsWith("ap") || iface.startsWith("softap") ||
                                iface.startsWith("swlan") || ip.startsWith("192.168.43.") ||
                                ip.startsWith("192.168.49.") -> "hotspot"
                            iface.startsWith("wlan") -> "wifi"
                            else -> "lan"
                        }
                        results.add(
                            mapOf(
                                "ip" to ip,
                                "interface" to iface,
                                "kind" to kind
                            )
                        )
                    }
                }
            }
        } catch (_: Exception) {
            // Return whatever we gathered
        }
        return results.sortedBy {
            when (it["kind"]) {
                "wifi" -> 0
                "wifi_direct" -> 1
                "hotspot" -> 2
                else -> 3
            }
        }
    }

    fun primaryIp(): String {
        return getLocalIpv4Addresses().firstOrNull()?.get("ip") ?: "0.0.0.0"
    }

    fun normalizeIp(raw: String?): String {
        if (raw.isNullOrBlank()) return ""
        var cleaned = raw.trim()
        val zoneIdx = cleaned.indexOf('%')
        if (zoneIdx > 0) {
            cleaned = cleaned.substring(0, zoneIdx)
        }
        if (cleaned.startsWith("::ffff:", ignoreCase = true)) {
            cleaned = cleaned.substring(7)
        }
        return cleaned.trim()
    }

    fun sanitizeFileName(raw: String): String {
        val cleaned = raw.trim()
            .replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
            .trim('.')
        return if (cleaned.isEmpty()) "beamdrop_file" else cleaned.take(180)
    }

    fun guessMimeType(fileName: String, fallback: String? = null): String {
        if (!fallback.isNullOrBlank() && fallback != "*/*") return fallback
        val ext = fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)
        if (ext == "apk") return "application/vnd.android.package-archive"
        if (ext == "apks" || ext == "xapk") return "application/zip"
        val mapped = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
        return mapped ?: "application/octet-stream"
    }

    fun queryUriDisplayInfo(context: Context, uri: Uri): Pair<String, Long> {
        var name = "shared_file"
        var size = -1L
        try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                        name = cursor.getString(nameIdx) ?: name
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        size = cursor.getLong(sizeIdx)
                    }
                }
            }
        } catch (_: Exception) {
            // Fall back to URI segment
        }
        if (name == "shared_file") {
            uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() }?.let {
                name = it
            }
        }
        if (size < 0 && uri.scheme == "file") {
            uri.path?.let { path ->
                val file = File(path)
                if (file.exists()) size = file.length()
            }
        }
        return sanitizeFileName(name) to maxOf(0L, size)
    }

    fun ByteArray.toHexString(): String {
        val chars = CharArray(size * 2)
        val hex = "0123456789abcdef"
        for (i in indices) {
            val v = this[i].toInt() and 0xFF
            chars[i * 2] = hex[v ushr 4]
            chars[i * 2 + 1] = hex[v and 0x0F]
        }
        return String(chars)
    }

    fun newSha256(): MessageDigest = MessageDigest.getInstance("SHA-256")
}

data class PeerDevice(
    val id: String,
    val name: String,
    val ip: String,
    val port: Int,
    val transport: String, // "lan", "wifi_direct", "manual"
    val deviceAddress: String? = null, // Wi-Fi Direct MAC
    val status: String = "available", // "available", "connected", "invited", "failed"
    val lastSeenMs: Long = System.currentTimeMillis(),
    val isGroupOwner: Boolean = false
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "id" to id,
        "name" to name,
        "ip" to ip,
        "port" to port,
        "transport" to transport,
        "deviceAddress" to deviceAddress,
        "status" to status,
        "lastSeenMs" to lastSeenMs,
        "isGroupOwner" to isGroupOwner
    )
}

data class ShareItemSpec(
    val id: String,
    val name: String,
    val kind: String, // "file" or "app"
    val uriOrPath: String,
    val size: Long,
    val mimeType: String,
    val packageName: String? = null,
    val versionName: String? = null,
    val isSplitApk: Boolean = false
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("name", name)
        put("kind", kind)
        put("size", size)
        put("mimeType", mimeType)
        if (packageName != null) put("packageName", packageName)
        if (versionName != null) put("versionName", versionName)
        put("isSplitApk", isSplitApk)
    }

    fun toMap(): Map<String, Any?> = mapOf(
        "id" to id,
        "name" to name,
        "kind" to kind,
        "uriOrPath" to uriOrPath,
        "size" to size,
        "mimeType" to mimeType,
        "packageName" to packageName,
        "versionName" to versionName,
        "isSplitApk" to isSplitApk
    )

    companion object {
        fun fromMap(map: Map<*, *>): ShareItemSpec {
            return ShareItemSpec(
                id = (map["id"] as? String) ?: java.util.UUID.randomUUID().toString(),
                name = BeamProtocol.sanitizeFileName((map["name"] as? String) ?: "file"),
                kind = (map["kind"] as? String) ?: "file",
                uriOrPath = (map["uriOrPath"] as? String) ?: "",
                size = ((map["size"] as? Number)?.toLong()) ?: 0L,
                mimeType = (map["mimeType"] as? String) ?: "application/octet-stream",
                packageName = map["packageName"] as? String,
                versionName = map["versionName"] as? String,
                isSplitApk = (map["isSplitApk"] as? Boolean) ?: false
            )
        }
    }
}

data class TransferRecord(
    val id: String,
    val batchId: String,
    val direction: String, // "sent" or "received"
    val peerName: String,
    val peerIp: String,
    val itemName: String,
    val kind: String, // "file" or "app"
    val size: Long,
    val mimeType: String,
    val savedPath: String?,
    val status: String, // "completed", "failed", "cancelled", "declined"
    val sha256: String?,
    val verified: Boolean,
    val timestampMs: Long,
    val error: String? = null
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("batchId", batchId)
        put("direction", direction)
        put("peerName", peerName)
        put("peerIp", peerIp)
        put("itemName", itemName)
        put("kind", kind)
        put("size", size)
        put("mimeType", mimeType)
        put("savedPath", savedPath ?: JSONObject.NULL)
        put("status", status)
        put("sha256", sha256 ?: JSONObject.NULL)
        put("verified", verified)
        put("timestampMs", timestampMs)
        put("error", error ?: JSONObject.NULL)
    }

    fun toMap(): Map<String, Any?> = mapOf(
        "id" to id,
        "batchId" to batchId,
        "direction" to direction,
        "peerName" to peerName,
        "peerIp" to peerIp,
        "itemName" to itemName,
        "kind" to kind,
        "size" to size,
        "mimeType" to mimeType,
        "savedPath" to savedPath,
        "status" to status,
        "sha256" to sha256,
        "verified" to verified,
        "timestampMs" to timestampMs,
        "error" to error
    )

    companion object {
        fun fromJson(obj: JSONObject): TransferRecord = TransferRecord(
            id = obj.optString("id"),
            batchId = obj.optString("batchId"),
            direction = obj.optString("direction"),
            peerName = obj.optString("peerName"),
            peerIp = obj.optString("peerIp"),
            itemName = obj.optString("itemName"),
            kind = obj.optString("kind", "file"),
            size = obj.optLong("size", 0L),
            mimeType = obj.optString("mimeType", "application/octet-stream"),
            savedPath = if (obj.isNull("savedPath")) null else obj.optString("savedPath"),
            status = obj.optString("status", "completed"),
            sha256 = if (obj.isNull("sha256")) null else obj.optString("sha256"),
            verified = obj.optBoolean("verified", false),
            timestampMs = obj.optLong("timestampMs", System.currentTimeMillis()),
            error = if (obj.isNull("error")) null else obj.optString("error")
        )

        fun listToJsonString(records: List<TransferRecord>): String {
            val arr = JSONArray()
            records.take(BeamProtocol.MAX_HISTORY_ITEMS).forEach { arr.put(it.toJson()) }
            return arr.toString()
        }

        fun listFromJsonString(json: String?): MutableList<TransferRecord> {
            if (json.isNullOrBlank()) return mutableListOf()
            return try {
                val arr = JSONArray(json)
                val out = mutableListOf<TransferRecord>()
                for (i in 0 until arr.length()) {
                    out.add(fromJson(arr.getJSONObject(i)))
                }
                out
            } catch (_: Exception) {
                mutableListOf()
            }
        }
    }
}
