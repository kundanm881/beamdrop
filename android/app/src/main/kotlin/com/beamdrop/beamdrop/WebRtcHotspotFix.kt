package com.beamdrop.beamdrop

import android.app.Activity
import android.content.Context
import android.os.Build
import android.util.Log
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin

/**
 * Enables WebRTC ICE gathering on Android Wi-Fi Hotspot (SoftAP) interfaces
 * such as `ap0` / `swlan0` / `softap0` and Wi-Fi Direct (`p2p-*`).
 *
 * Initializes `flutter_webrtc`'s `MethodCallHandlerImpl.mFactory` EXACTLY ONCE
 * (before `WebRTC.initialize()` runs) with `options.disableNetworkMonitor = true`
 * and `options.networkIgnoreMask = 0`.
 *
 * Doing this BEFORE `MethodCallHandlerImpl.initialize()` avoids creating a
 * second `PeerConnectionFactory`, which crashes `libjingle_peerconnection_so.so`
 * on CheckJNI (`CallBooleanMethodV` on unattached native thread).
 */
object WebRtcHotspotFix {
    private const val TAG = "BeamDropCall"

    @Volatile
    private var patchedFactoryRef: Int = 0

    fun applyIfNeeded(preferredPlugin: FlutterWebRTCPlugin? = null): Boolean {
        return try {
            val plugin = preferredPlugin ?: FlutterWebRTCPlugin.sharedSingleton
            if (plugin == null) {
                Log.w(TAG, "WebRtcHotspotFix: FlutterWebRTCPlugin instance is null")
                return false
            }
            val handlerField = plugin.javaClass.getDeclaredField("methodCallHandler").apply {
                isAccessible = true
            }
            val handler = handlerField.get(plugin)
            if (handler == null) {
                Log.w(
                    TAG,
                    "WebRtcHotspotFix: methodCallHandler is null (preferred=${preferredPlugin != null})"
                )
                return false
            }

            val factoryField = handler.javaClass.getDeclaredField("mFactory").apply {
                isAccessible = true
            }
            val existingFactory = factoryField.get(handler)
            if (existingFactory != null) {
                val id = System.identityHashCode(existingFactory)
                if (id == patchedFactoryRef) {
                    return true
                }
                Log.w(TAG, "WebRtcHotspotFix: mFactory already initialized unpatched ($id); skipping rebuild to avoid native crash")
                return false
            }

            val context = handler.javaClass.getDeclaredField("context").apply {
                isAccessible = true
            }.get(handler) as? Context ?: run {
                Log.w(TAG, "WebRtcHotspotFix: handler.context is null")
                return false
            }
            val activity = handler.javaClass.getDeclaredField("activity").apply {
                isAccessible = true
            }.get(handler) as? Activity

            val pcfClass = Class.forName("org.webrtc.PeerConnectionFactory")
            val initOptionsClass =
                Class.forName("org.webrtc.PeerConnectionFactory\$InitializationOptions")
            val initBuilder = initOptionsClass
                .getMethod("builder", Context::class.java)
                .invoke(null, context)
            initBuilder.javaClass
                .getMethod("setEnableInternalTracer", Boolean::class.javaPrimitiveType)
                .invoke(initBuilder, true)
            val initOptions = initBuilder.javaClass
                .getMethod("createInitializationOptions")
                .invoke(initBuilder)
            pcfClass.getMethod("initialize", initOptionsClass).invoke(null, initOptions)

            val stateProviderClass = Class.forName("com.cloudwebrtc.webrtc.StateProvider")
            val gumClass = Class.forName("com.cloudwebrtc.webrtc.GetUserMediaImpl")
            val gum = gumClass
                .getDeclaredConstructor(stateProviderClass, Context::class.java)
                .apply { isAccessible = true }
                .newInstance(handler, context)
            handler.javaClass.getDeclaredField("getUserMediaImpl").apply {
                isAccessible = true
            }.set(handler, gum)

            val cameraUtilsClass = Class.forName("com.cloudwebrtc.webrtc.video.camera.CameraUtils")
            val cameraUtils = cameraUtilsClass
                .getDeclaredConstructor(gumClass, Activity::class.java)
                .apply { isAccessible = true }
                .newInstance(gum, activity)
            handler.javaClass.getDeclaredField("cameraUtils").apply {
                isAccessible = true
            }.set(handler, cameraUtils)

            val fcClass = Class.forName("com.cloudwebrtc.webrtc.FlutterRTCFrameCryptor")
            val fc = fcClass
                .getDeclaredConstructor(stateProviderClass)
                .apply { isAccessible = true }
                .newInstance(handler)
            handler.javaClass.getDeclaredField("frameCryptor").apply {
                isAccessible = true
            }.set(handler, fc)

            val dpcClass = Class.forName("com.cloudwebrtc.webrtc.FlutterDataPacketCryptor")
            val dpc = dpcClass
                .getDeclaredConstructor(fcClass)
                .apply { isAccessible = true }
                .newInstance(fc)
            handler.javaClass.getDeclaredField("dataPacketCryptor").apply {
                isAccessible = true
            }.set(handler, dpc)

            val recAdapter = Class
                .forName("com.cloudwebrtc.webrtc.audio.RecordSamplesReadyCallbackAdapter")
                .getDeclaredConstructor()
                .newInstance()
            val playAdapter = Class
                .forName("com.cloudwebrtc.webrtc.audio.PlaybackSamplesReadyCallbackAdapter")
                .getDeclaredConstructor()
                .newInstance()
            handler.javaClass.getField("recordSamplesReadyCallbackAdapter").set(handler, recAdapter)
            handler.javaClass.getField("playbackSamplesReadyCallbackAdapter").set(handler, playAdapter)

            val admClass = Class.forName("org.webrtc.audio.JavaAudioDeviceModule")
            val admBuilder = admClass.getMethod("builder", Context::class.java).invoke(null, context)
            val admBuilderClass = admBuilder.javaClass
            val useLowLatency = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
            admBuilderClass
                .getMethod("setUseHardwareAcousticEchoCanceler", Boolean::class.javaPrimitiveType)
                .invoke(admBuilder, false)
            admBuilderClass
                .getMethod("setUseLowLatency", Boolean::class.javaPrimitiveType)
                .invoke(admBuilder, useLowLatency)
            admBuilderClass
                .getMethod("setUseHardwareNoiseSuppressor", Boolean::class.javaPrimitiveType)
                .invoke(admBuilder, false)
            admBuilderClass
                .getMethod(
                    "setSamplesReadyCallback",
                    Class.forName("org.webrtc.audio.JavaAudioDeviceModule\$SamplesReadyCallback")
                )
                .invoke(admBuilder, recAdapter)
            admBuilderClass
                .getMethod(
                    "setPlaybackSamplesReadyCallback",
                    Class.forName("org.webrtc.audio.JavaAudioDeviceModule\$PlaybackSamplesReadyCallback")
                )
                .invoke(admBuilder, playAdapter)
            val adm = admBuilderClass.getMethod("createAudioDeviceModule").invoke(admBuilder)

            val isNsSupported = admClass.getMethod("isBuiltInNoiseSuppressorSupported").invoke(null) as? Boolean ?: false
            if (isNsSupported) {
                admClass
                    .getMethod("setNoiseSuppressorEnabled", Boolean::class.javaPrimitiveType)
                    .invoke(adm, true)
            }

            handler.javaClass.getDeclaredField("audioDeviceModule").apply {
                isAccessible = true
            }.set(handler, adm)
            gumClass.getDeclaredField("audioDeviceModule").apply {
                isAccessible = true
            }.set(gum, adm)

            val optionsClass = Class.forName("org.webrtc.PeerConnectionFactory\$Options")
            val options = optionsClass.getDeclaredConstructor().newInstance()
            optionsClass.getField("disableNetworkMonitor").setBoolean(options, true)
            optionsClass.getField("networkIgnoreMask").setInt(options, 0)

            val eglContext = Class.forName("com.cloudwebrtc.webrtc.utils.EglUtils")
                .getMethod("getRootEglBaseContext")
                .invoke(null)
            val eglContextClass = Class.forName("org.webrtc.EglBase\$Context")

            val encClass = Class.forName("org.webrtc.video.CustomVideoEncoderFactory")
            val enc = encClass
                .getDeclaredConstructor(
                    eglContextClass,
                    Boolean::class.javaPrimitiveType,
                    Boolean::class.javaPrimitiveType
                )
                .newInstance(eglContext, true, true)
            handler.javaClass.getDeclaredField("videoEncoderFactory").apply {
                isAccessible = true
            }.set(handler, enc)

            val decClass = Class.forName("org.webrtc.video.CustomVideoDecoderFactory")
            val dec = decClass.getDeclaredConstructor(eglContextClass).newInstance(eglContext)
            handler.javaClass.getDeclaredField("videoDecoderFactory").apply {
                isAccessible = true
            }.set(handler, dec)

            val apcClass = Class.forName("com.cloudwebrtc.webrtc.audio.AudioProcessingController")
            val apc = apcClass.getDeclaredConstructor().newInstance()
            handler.javaClass.getDeclaredField("audioProcessingController").apply {
                isAccessible = true
            }.set(handler, apc)
            val extApf = apcClass.getField("externalAudioProcessingFactory").get(apc)

            val builder = pcfClass.getMethod("builder").invoke(null)
            val builderClass = builder.javaClass
            builderClass.getMethod("setOptions", optionsClass).invoke(builder, options)
            builderClass
                .getMethod("setVideoEncoderFactory", Class.forName("org.webrtc.VideoEncoderFactory"))
                .invoke(builder, enc)
            builderClass
                .getMethod("setVideoDecoderFactory", Class.forName("org.webrtc.VideoDecoderFactory"))
                .invoke(builder, dec)
            if (extApf != null) {
                builderClass
                    .getMethod("setAudioProcessingFactory", Class.forName("org.webrtc.AudioProcessingFactory"))
                    .invoke(builder, extApf)
            }
            builderClass
                .getMethod("setAudioDeviceModule", Class.forName("org.webrtc.audio.AudioDeviceModule"))
                .invoke(builder, adm)

            val factory = builderClass.getMethod("createPeerConnectionFactory").invoke(builder)
                ?: return false
            factoryField.set(handler, factory)
            patchedFactoryRef = System.identityHashCode(factory)
            Log.i(TAG, "Applied WebRtcHotspotFix on initial mFactory (disableNetworkMonitor=true, id=$patchedFactoryRef)")
            true
        } catch (e: Throwable) {
            Log.w(TAG, "Could not apply WebRtcHotspotFix: ${e.javaClass.simpleName}: ${e.message}")
            false
        }
    }
}
