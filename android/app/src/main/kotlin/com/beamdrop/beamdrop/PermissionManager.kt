package com.beamdrop.beamdrop

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat

class PermissionManager(private val activity: Activity) {

    companion object {
        const val REQUEST_CODE_PERMISSIONS = 4101
        const val REQUEST_CODE_CALL_PERMISSIONS = 4102
    }

    private var pendingResultCallback: ((Map<String, Any>) -> Unit)? = null
    private var pendingCallResultCallback: ((Boolean) -> Unit)? = null
    private var pendingCallRequiresVideo: Boolean = false

    fun requiredRuntimePermissions(): List<String> {
        val perms = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            perms.add(Manifest.permission.NEARBY_WIFI_DEVICES)
            perms.add(Manifest.permission.READ_MEDIA_IMAGES)
            perms.add(Manifest.permission.READ_MEDIA_VIDEO)
            perms.add(Manifest.permission.READ_MEDIA_AUDIO)
            perms.add(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            perms.add(Manifest.permission.ACCESS_FINE_LOCATION)
            perms.add(Manifest.permission.READ_EXTERNAL_STORAGE)
            if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P) {
                perms.add(Manifest.permission.WRITE_EXTERNAL_STORAGE)
            }
        }
        return perms
    }

    fun getStatusMap(): Map<String, Any> {
        val nearbyOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            isGranted(Manifest.permission.NEARBY_WIFI_DEVICES)
        } else {
            isGranted(Manifest.permission.ACCESS_FINE_LOCATION)
        }

        val storageOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            isGranted(Manifest.permission.READ_MEDIA_IMAGES) ||
                isGranted(Manifest.permission.READ_MEDIA_VIDEO) ||
                isGranted(Manifest.permission.READ_MEDIA_AUDIO)
        } else {
            val readOk = isGranted(Manifest.permission.READ_EXTERNAL_STORAGE)
            val writeOk = if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P) {
                isGranted(Manifest.permission.WRITE_EXTERNAL_STORAGE)
            } else true
            readOk && writeOk
        }

        val notificationsOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            isGranted(Manifest.permission.POST_NOTIFICATIONS)
        } else true

        val canInstallPackages = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            activity.packageManager.canRequestPackageInstalls()
        } else true

        return mapOf(
            "nearbyDevices" to nearbyOk,
            "storage" to storageOk,
            "notifications" to notificationsOk,
            "installPackages" to canInstallPackages,
            "sdkInt" to Build.VERSION.SDK_INT,
            "allCoreGranted" to (nearbyOk && storageOk)
        )
    }

    fun hasCallPermissions(video: Boolean): Boolean {
        val audioOk = isGranted(Manifest.permission.RECORD_AUDIO)
        val cameraOk = !video || isGranted(Manifest.permission.CAMERA)
        return audioOk && cameraOk
    }

    fun requestCallPermissions(video: Boolean, callback: (Boolean) -> Unit) {
        val required = mutableListOf(Manifest.permission.RECORD_AUDIO)
        if (video) required.add(Manifest.permission.CAMERA)
        val missing = required.filter { !isGranted(it) }
        if (missing.isEmpty()) {
            callback(true)
            return
        }
        pendingCallRequiresVideo = video
        pendingCallResultCallback = callback
        ActivityCompat.requestPermissions(
            activity,
            missing.toTypedArray(),
            REQUEST_CODE_CALL_PERMISSIONS
        )
    }

    fun requestAllPermissions(callback: (Map<String, Any>) -> Unit) {
        val missing = requiredRuntimePermissions().filter { !isGranted(it) }
        if (missing.isEmpty()) {
            callback(getStatusMap())
            return
        }
        pendingResultCallback = callback
        ActivityCompat.requestPermissions(
            activity,
            missing.toTypedArray(),
            REQUEST_CODE_PERMISSIONS
        )
    }

    fun onRequestPermissionsResult(requestCode: Int) {
        if (requestCode == REQUEST_CODE_PERMISSIONS) {
            val cb = pendingResultCallback
            pendingResultCallback = null
            cb?.invoke(getStatusMap())
        } else if (requestCode == REQUEST_CODE_CALL_PERMISSIONS) {
            val cb = pendingCallResultCallback
            val needVideo = pendingCallRequiresVideo
            pendingCallResultCallback = null
            pendingCallRequiresVideo = false
            cb?.invoke(hasCallPermissions(needVideo))
        }
    }

    fun openInstallPermissionSettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${activity.packageName}")
            )
            activity.startActivity(intent)
        }
    }

    fun openAppSettings() {
        val intent = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:${activity.packageName}")
        )
        activity.startActivity(intent)
    }

    private fun isGranted(permission: String): Boolean {
        return ContextCompat.checkSelfPermission(
            activity as Context,
            permission
        ) == PackageManager.PERMISSION_GRANTED
    }
}
