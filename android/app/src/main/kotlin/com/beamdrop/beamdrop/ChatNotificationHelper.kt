package com.beamdrop.beamdrop

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import androidx.core.content.ContextCompat
import java.util.concurrent.ConcurrentHashMap

class ChatNotificationHelper(private val context: Context) {

    companion object {
        const val CHANNEL_ID = "beamdrop_chat"
        const val CALL_CHANNEL_ID = "beamdrop_calls"
        const val EXTRA_OPEN_CHAT_IP = "extra_open_chat_ip"
        const val EXTRA_OPEN_CHAT_NAME = "extra_open_chat_name"
        const val EXTRA_OPEN_CHAT_PORT = "extra_open_chat_port"
        private const val MAX_MESSAGES_PER_NOTIFICATION = 6
        private const val BASE_NOTIFICATION_ID = 7100
        private const val CALL_NOTIFICATION_ID = 7999
    }

    private val manager: NotificationManager =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private val recentMessagesByPeer =
        ConcurrentHashMap<String, MutableList<Pair<String, Long>>>()

    init {
        createChannel()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Chat Messages",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Incoming messages from connected BeamDrop devices"
                enableVibration(true)
            }
            manager.createNotificationChannel(channel)

            val ringtoneUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            val callChannel = NotificationChannel(
                CALL_CHANNEL_ID,
                "Voice & Video Calls",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Incoming voice and video calls from connected BeamDrop devices"
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 800, 400, 800)
                setSound(
                    ringtoneUri,
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
            }
            manager.createNotificationChannel(callChannel)
        }
    }

    fun showChatNotification(
        peerIp: String,
        peerName: String,
        peerPort: Int,
        text: String,
        timestampMs: Long
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return
        }

        val normalizedIp = BeamProtocol.normalizeIp(peerIp)
        if (normalizedIp.isEmpty()) return

        val history = recentMessagesByPeer.getOrPut(normalizedIp) { mutableListOf() }
        synchronized(history) {
            history.add(text to timestampMs)
            while (history.size > MAX_MESSAGES_PER_NOTIFICATION) {
                history.removeAt(0)
            }
        }

        val notificationId = notificationIdFor(normalizedIp)
        val launchIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_OPEN_CHAT_IP, normalizedIp)
            putExtra(EXTRA_OPEN_CHAT_NAME, peerName)
            putExtra(EXTRA_OPEN_CHAT_PORT, peerPort)
        }

        val pendingIntent = PendingIntent.getActivity(
            context,
            notificationId,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val sender = Person.Builder()
            .setName(peerName.ifBlank { normalizedIp })
            .setKey(normalizedIp)
            .build()

        val style = NotificationCompat.MessagingStyle(sender)
            .setConversationTitle(peerName.ifBlank { normalizedIp })
        synchronized(history) {
            for ((msgText, ts) in history) {
                style.addMessage(msgText, ts, sender)
            }
        }

        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle(peerName.ifBlank { normalizedIp })
            .setContentText(text)
            .setStyle(style)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .setGroup("beamdrop_chat_group")
            .build()

        try {
            NotificationManagerCompat.from(context).notify(notificationId, notification)
        } catch (_: SecurityException) {
            // Permission revoked concurrently
        } catch (_: Exception) {
            // Ignore unexpected notification service errors
        }
    }

    fun cancelForPeer(peerIp: String) {
        val normalizedIp = BeamProtocol.normalizeIp(peerIp)
        if (normalizedIp.isEmpty()) return
        recentMessagesByPeer.remove(normalizedIp)
        try {
            NotificationManagerCompat.from(context).cancel(notificationIdFor(normalizedIp))
        } catch (_: Exception) {
            // Ignored
        }
    }

    fun showIncomingCallNotification(
        peerIp: String,
        peerName: String,
        peerPort: Int,
        isVideo: Boolean
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return
        }

        val normalizedIp = BeamProtocol.normalizeIp(peerIp)
        val launchIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            if (normalizedIp.isNotEmpty()) {
                putExtra(EXTRA_OPEN_CHAT_IP, normalizedIp)
                putExtra(EXTRA_OPEN_CHAT_NAME, peerName)
                putExtra(EXTRA_OPEN_CHAT_PORT, peerPort)
            }
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            CALL_NOTIFICATION_ID,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val title = peerName.ifBlank { normalizedIp.ifBlank { "BeamDrop Peer" } }
        val text = if (isVideo) "Incoming video call..." else "Incoming voice call..."
        val notification = NotificationCompat.Builder(context, CALL_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_phone_call)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setOngoing(true)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .setFullScreenIntent(pendingIntent, true)
            .build()

        try {
            NotificationManagerCompat.from(context).notify(CALL_NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
            // Permission revoked concurrently
        } catch (_: Exception) {
            // Ignore notification errors
        }
    }

    fun cancelCallNotification() {
        try {
            NotificationManagerCompat.from(context).cancel(CALL_NOTIFICATION_ID)
        } catch (_: Exception) {
            // Ignored
        }
    }

    private fun notificationIdFor(peerIp: String): Int {
        return BASE_NOTIFICATION_ID + (peerIp.hashCode() and 0x0FFF)
    }
}
