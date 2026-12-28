package com.beamdrop.beamdrop

import android.util.Log
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin

/**
 * Enables WebRTC ICE gathering on Android Wi-Fi Hotspot (SoftAP) interfaces
 * such as `ap0` / `swlan0` / `softap0` and Wi-Fi Direct (`p2p-*`).
 *
 * Uses zero-dependency reflection to rebuild `flutter_webrtc`'s
 * `PeerConnectionFactory` once with `options.disableNetworkMonitor = true`.
 */
object WebRtcHotspotFix {
    private const val TAG = "BeamDropCall"

    @Volatile
    private var patchedFactoryRef: Int = 0

    fun applyIfNeeded(): Boolean {
        return try {
            val plugin = FlutterWebRTCPlugin.sharedSingleton ?: return false
            val handlerField = plugin.javaClass.getDeclaredField("methodCallHandler").apply {
                isAccessible = true
            }
            val handler = handlerField.get(plugin) ?: return false

            val factoryField = handler.javaClass.getDeclaredField("mFactory").apply {
                isAccessible = true
            }
            val currentFactory = factoryField.get(handler) ?: return false

            val identity = System.identityHashCode(currentFactory)
            if (identity == patchedFactoryRef) return true

            val pcfClass = Class.forName("org.webrtc.PeerConnectionFactory")
            val optionsClass = Class.forName("org.webrtc.PeerConnectionFactory\$Options")
            val options = optionsClass.getDeclaredConstructor().newInstance()
            optionsClass.getField("disableNetworkMonitor").setBoolean(options, true)

            val builder = pcfClass.getMethod("builder").invoke(null)
            val builderClass = builder.javaClass
            builderClass.getMethod("setOptions", optionsClass).invoke(builder, options)

            handler.javaClass.getDeclaredField("videoEncoderFactory").apply { isAccessible = true }
                .get(handler)?.let {
                    builderClass
                        .getMethod("setVideoEncoderFactory", Class.forName("org.webrtc.VideoEncoderFactory"))
                        .invoke(builder, it)
                }

            handler.javaClass.getDeclaredField("videoDecoderFactory").apply { isAccessible = true }
                .get(handler)?.let {
                    builderClass
                        .getMethod("setVideoDecoderFactory", Class.forName("org.webrtc.VideoDecoderFactory"))
                        .invoke(builder, it)
                }

            handler.javaClass.getDeclaredField("audioProcessingController").apply { isAccessible = true }
                .get(handler)?.let { apc ->
                    apc.javaClass.getField("externalAudioProcessingFactory").get(apc)?.let { ext ->
                        try {
                            builderClass
                                .getMethod("setAudioProcessingFactory", Class.forName("org.webrtc.AudioProcessingFactory"))
                                .invoke(builder, ext)
                        } catch (e: Throwable) {
                            Log.w(TAG, "WebRtcHotspotFix: skipped audioProcessingFactory: ${e.message}")
                        }
                    }
                }

            handler.javaClass.getDeclaredField("audioDeviceModule").apply { isAccessible = true }
                .get(handler)?.let {
                    builderClass
                        .getMethod("setAudioDeviceModule", Class.forName("org.webrtc.audio.AudioDeviceModule"))
                        .invoke(builder, it)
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
