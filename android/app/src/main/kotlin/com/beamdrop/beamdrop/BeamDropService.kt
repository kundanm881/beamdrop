package com.beamdrop.beamdrop

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

class BeamDropService : Service() {

    companion object {
        const val CHANNEL_ID = "beamdrop_service"
        const val NOTIFICATION_ID = 7001
        const val ACTION_START = "com.beamdrop.beamdrop.action.START_BG"
        const val ACTION_STOP = "com.beamdrop.beamdrop.action.STOP_BG"

        @Volatile
        var isRunning: Boolean = false
            private set

        fun start(context: Context) {
            val intent = Intent(context, BeamDropService::class.java).apply {
                action = ACTION_START
            }
            try {
                ContextCompat.startForegroundService(context, intent)
            } catch (_: Exception) {
                // On restricted background launches, ignore silently
            }
        }

        fun stop(context: Context, disablePreference: Boolean = false) {
            if (disablePreference) {
                BeamDropRuntime.peek()?.setBackgroundEnabled(false)
            }
            val intent = Intent(context, BeamDropService::class.java).apply {
                action = ACTION_STOP
            }
            try {
                context.stopService(intent)
            } catch (_: Exception) {
                // Ignored
            }
        }
    }

    private lateinit var runtime: BeamDropRuntime
    private lateinit var notificationManager: NotificationManager
    private var currentStatusText: String = "Listening for files & chat"

    override fun onCreate() {
        super.onCreate()
        notificationManager =
            getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        createChannel()
        runtime = BeamDropRuntime.get(applicationContext)
        currentStatusText =
            "Listening for files & chat on port ${runtime.transferEngine.listeningPort}"
        runtime.attachServiceStateListener(::updateNotificationText)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            runtime.setBackgroundEnabled(false)
            runtime.dispatchEvent("backgroundServiceState", mapOf("running" to false, "enabled" to false))
            isRunning = false
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf()
            if (!runtime.isUiResumed) {
                BeamDropRuntime.shutdownIfIdle()
            }
            return START_NOT_STICKY
        }

        if (!promoteToForeground()) {
            stopSelf()
            return START_NOT_STICKY
        }

        isRunning = true
        runtime.ensureServerStarted()
        // Keep the shared FlutterEngine alive in the foreground service so
        // WebRTC stays connected even when MainActivity is closed or swiped away.
        runtime.engineHost.ensureEngine(applicationContext)
        runtime.dispatchEvent(
            "backgroundServiceState",
            mapOf("running" to true, "enabled" to runtime.isBackgroundEnabled())
        )
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        runtime.attachServiceStateListener(null)
        runtime.dispatchEvent(
            "backgroundServiceState",
            mapOf("running" to false, "enabled" to runtime.isBackgroundEnabled())
        )
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun promoteToForeground(): Boolean {
        val notification = buildNotification(currentStatusText)
        return try {
            val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            } else {
                0
            }
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, type)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun updateNotificationText(text: String) {
        currentStatusText = text
        if (!isRunning) return
        try {
            notificationManager.notify(NOTIFICATION_ID, buildNotification(text))
        } catch (_: Exception) {
            // Ignored
        }
    }

    private fun buildNotification(statusText: String): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, BeamDropService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            NOTIFICATION_ID + 1,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_notify_sync_noanim)
            .setContentTitle("BeamDrop is running")
            .setContentText(statusText)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(openPending)
            .addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                "Stop",
                stopPending
            )
            .build()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Background Service",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps BeamDrop ready to receive files and chat messages"
                setShowBadge(false)
            }
            notificationManager.createNotificationChannel(channel)
        }
    }
}
