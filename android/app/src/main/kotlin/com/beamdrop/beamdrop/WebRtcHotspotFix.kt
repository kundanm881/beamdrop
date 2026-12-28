package com.beamdrop.beamdrop

import android.util.Log
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin

/**
 * Enables WebRTC ICE gathering on Android Wi-Fi Hotspot (SoftAP) interfaces
 * such as `ap0` / `swlan0` / `softap0` and Wi-Fi Direct (`p2p-*`).
 *
 * By default, `libwebrtc`'s AndroidNetworkMonitor only enumerates interfaces
 * registered with `ConnectivityManager.getAllNetworks()`. SoftAP interfaces
 * are omitted from that list, causing WebRTC to log
 * "Android network monitor found 0 networks" and only bind `lo` (127.0.0.1).
 *
 * Uses reflection so we have zero compile-time dependency on `org.webrtc.*`
 * while still rebuilding `flutter_webrtc`'s `PeerConnectionFactory` with
 * `options.disableNetworkMonitor = true`.
 */
object WebRtcHotspotFix {
    private const val TAG = "BeamDropCall"

    @Volatile
    private var patchedFactoryRef: Int = 0

    @Synchronized
    fun applyIfNeeded(): Boolean {
        return try {
            val plugin = FlutterWebRTCPlugin.sharedSingleton ?: run {
                Log.w(TAG, "WebRtcHotspotFix: FlutterWebRTCPlugin.sharedSingleton is null")
                return false
            }
            val handlerField = plugin.javaClass.getDeclaredField("methodCallHandler").apply {
                isAccessible = true
            }
            val handler = handlerField.get(plugin) ?: run {
                Log.w(TAG, "WebRtcHotspotFix: methodCallHandler is null")
                return false
            }

            val factoryField = handler.javaClass.getDeclaredField("mFactory").apply {
                isAccessible = true
            }
            val currentFactory = factoryField.get(handler) ?: run {
                Log.w(TAG, "WebRtcHotspotFix: mFactory not initialized yet")
                return false
            }

            val identity = System.identityHashCode(currentFactory)
            if (identity == patchedFactoryRef) {
                return true
            }

            val pcfClass = Class.forName("org.webrtc.PeerConnectionFactory")
            val optionsClass = Class.forName("org.webrtc.PeerConnectionFactory\$Options")
            val options = optionsClass.getDeclaredConstructor().newInstance()
            val disableField = optionsClass.getField("disableNetworkMonitor")
            disableField.setBoolean(options, true)

            val builder = pcfClass.getMethod("builder").invoke(null)
            val builderClass = builder.javaClass
            builderClass.getMethod("setOptions", optionsClass).invoke(builder, options)

            val encField = handler.javaClass.getDeclaredField("videoEncoderFactory").apply {
                isAccessible = true
            }
            val videoEncoderFactory = encField.get(handler)
            if (videoEncoderFactory != null) {
                val encInterface = Class.forName("org.webrtc.VideoEncoderFactory")
                builderClass
                    .getMethod("setVideoEncoderFactory", encInterface)
                    .invoke(builder, videoEncoderFactory)
            }

            val decField = handler.javaClass.getDeclaredField("videoDecoderFactory").apply {
                isAccessible = true
            }
            val videoDecoderFactory = decField.get(handler)
            if (videoDecoderFactory != null) {
                val decInterface = Class.forName("org.webrtc.VideoDecoderFactory")
                builderClass
                    .getMethod("setVideoDecoderFactory", decInterface)
                    .invoke(builder, videoDecoderFactory)
            }

            try {
                val apcField = handler.javaClass.getDeclaredField("audioProcessingController").apply {
                    isAccessible = true
                }
                val apc = apcField.get(handler)
                if (apc != null) {
                    val extField = apc.javaClass.getField("externalAudioProcessingFactory")
                    val extFactory = extField.get(apc)
                    if (extFactory != null) {
                        val apfInterface = Class.forName("org.webrtc.AudioProcessingFactory")
                        builderClass
                            .getMethod("setAudioProcessingFactory", apfInterface)
                            .invoke(builder, extFactory)
                    }
                }
            } catch (e: Throwable) {
                Log.w(TAG, "WebRtcHotspotFix: skipped setAudioProcessingFactory: ${e.message}")
            }

            val admField = handler.javaClass.getDeclaredField("audioDeviceModule").apply {
                isAccessible = true
            }
            val adm = admField.get(handler)
            if (adm != null) {
                val admInterface = Class.forName("org.webrtc.audio.AudioDeviceModule")
                builderClass
                    .getMethod("setAudioDeviceModule", admInterface)
                    .invoke(builder, adm)
            }

            val newFactory = builderClass.getMethod("createPeerConnectionFactory").invoke(builder)
                ?: return false
            factoryField.set(handler, newFactory)
            patchedFactoryRef = System.identityHashCode(newFactory)
            Log.i(TAG, "Applied WebRtcHotspotFix (disableNetworkMonitor=true)")
            true
        } catch (e: Throwable) {
            Log.w(TAG, "Could not apply WebRtcHotspotFix: ${e.javaClass.simpleName}: ${e.message}")
            false
        }
    }
}
