package com.beamdrop.beamdrop

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {

    private lateinit var runtime: BeamDropRuntime
    private lateinit var permissionManager: PermissionManager

    override fun getCachedEngineId(): String = BeamDropEngineHost.ENGINE_ID

    override fun shouldDestroyEngineWithHost(): Boolean {
        return !BeamDropRuntime.get(applicationContext).isBackgroundEnabled()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        runtime = BeamDropRuntime.get(applicationContext)
        // Ensure the shared engine exists in FlutterEngineCache BEFORE super.onCreate
        // so FlutterActivity binds directly to the background-resident engine.
        runtime.engineHost.ensureEngine(applicationContext)

        super.onCreate(savedInstanceState)

        permissionManager = PermissionManager(this)
        runtime.engineHost.attachActivity(this, permissionManager)

        if (runtime.isBackgroundEnabled()) {
            BeamDropService.start(applicationContext)
        } else {
            runtime.ensureServerStarted()
        }

        runtime.engineHost.captureIncomingShareIntent(intent)
        runtime.engineHost.captureOpenChatIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        runtime.isUiResumed = true
        runtime.engineHost.attachActivity(this, permissionManager)
        runtime.activeChatPeerIp?.let { runtime.chatNotifications.cancelForPeer(it) }
    }

    override fun onPause() {
        runtime.isUiResumed = false
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        runtime.engineHost.captureIncomingShareIntent(intent)
        runtime.engineHost.captureOpenChatIntent(intent)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        runtime.engineHost.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        runtime.engineHost.onRequestPermissionsResult(requestCode)
    }

    override fun onDestroy() {
        runtime.isUiResumed = false
        runtime.activeChatPeerIp = null
        runtime.engineHost.detachActivity(this)
        if (!runtime.isBackgroundEnabled()) {
            BeamDropService.stop(applicationContext)
            BeamDropRuntime.shutdownIfIdle()
        }
        super.onDestroy()
    }
}
