package com.beamdrop.beamdrop

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Executors

/**
 * Monitors active network transports (Wi-Fi, Cellular, Ethernet) and internet
 * validation state via [ConnectivityManager.NetworkCallback], emitting debounced
 * updates so BeamDrop can prefer local LAN links, warn when offline, and
 * auto-reconnect when connectivity returns.
 */
class NetworkMonitor(
    context: Context,
    private val onStateChanged: (Map<String, Any?>) -> Unit
) {
    private val cm =
        context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val probeExecutor = Executors.newCachedThreadPool()

    @Volatile
    private var lastSignature: String = ""

    @Volatile
    private var lastState: Map<String, Any?> = emptyMap()

    private var emitRunnable: Runnable? = null
    private var callback: ConnectivityManager.NetworkCallback? = null

    init {
        lastState = computeState()
        lastSignature = (lastState["signature"] as? String) ?: ""
        registerCallback()
    }

    fun currentState(): Map<String, Any?> {
        val state = computeState()
        lastState = state
        lastSignature = (state["signature"] as? String) ?: ""
        return state
    }

    fun probeTcpPeer(
        ip: String,
        port: Int,
        timeoutMs: Int,
        callback: (Boolean) -> Unit
    ) {
        val cleanIp = BeamProtocol.normalizeIp(ip)
        if (cleanIp.isEmpty() || cleanIp == "0.0.0.0" || port !in 1..65535) {
            callback(false)
            return
        }
        val clampedTimeout = timeoutMs.coerceIn(300, 5000)
        probeExecutor.execute {
            var reachable = false
            var socket: Socket? = null
            try {
                val s = Socket()
                s.tcpNoDelay = true
                s.connect(InetSocketAddress(cleanIp, port), clampedTimeout)
                reachable = true
                socket = s
            } catch (_: Exception) {
                reachable = false
            } finally {
                try {
                    socket?.close()
                } catch (_: Exception) {
                    // Ignore
                }
            }
            callback(reachable)
        }
    }

    private fun registerCallback() {
        val manager = cm ?: return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = scheduleEmit()
            override fun onLost(network: Network) = scheduleEmit()
            override fun onCapabilitiesChanged(
                network: Network,
                networkCapabilities: NetworkCapabilities
            ) = scheduleEmit()

            override fun onLinkPropertiesChanged(
                network: Network,
                linkProperties: android.net.LinkProperties
            ) = scheduleEmit()
        }
        callback = cb
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                manager.registerDefaultNetworkCallback(cb)
            } else {
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                manager.registerNetworkCallback(req, cb)
            }
        } catch (_: Exception) {
            // Device may restrict network callback registration
        }
    }

    private fun scheduleEmit() {
        emitRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            val state = computeState()
            val sig = (state["signature"] as? String) ?: ""
            lastState = state
            if (sig != lastSignature) {
                lastSignature = sig
                onStateChanged(state)
            }
        }
        emitRunnable = r
        mainHandler.postDelayed(r, 250L)
    }

    private fun computeState(): Map<String, Any?> {
        var hasWifi = false
        var hasCellular = false
        var hasEthernet = false
        var hasInternetCap = false
        var isValidated = false

        val manager = cm
        if (manager != null) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    val active = manager.activeNetwork
                    val caps = active?.let { manager.getNetworkCapabilities(it) }
                    if (caps != null) {
                        hasWifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                        hasCellular = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
                        hasEthernet = caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                        hasInternetCap =
                            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                        isValidated =
                            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                    }
                } else {
                    @Suppress("DEPRECATION")
                    val info = manager.activeNetworkInfo
                    if (info != null && info.isConnected) {
                        hasInternetCap = true
                        isValidated = true
                        @Suppress("DEPRECATION")
                        when (info.type) {
                            ConnectivityManager.TYPE_WIFI -> hasWifi = true
                            ConnectivityManager.TYPE_MOBILE -> hasCellular = true
                            ConnectivityManager.TYPE_ETHERNET -> hasEthernet = true
                        }
                    }
                }
            } catch (_: Exception) {
                // Keep defaults
            }
        }

        val addrs = BeamProtocol.getLocalIpv4Addresses().filter { entry ->
            val kind = entry["kind"]
            val ip = entry["ip"] ?: ""
            // Exclude cellular CGNAT (100.64.0.0/10) and 464XLAT (192.0.0.x)
            // so mobile data addresses are never probed as local Wi-Fi IPs.
            val isLanKind = kind == "wifi" || kind == "wifi_direct" || kind == "hotspot"
            val isCgnat = ip.startsWith("100.") || ip.startsWith("192.0.0.")
            isLanKind && !isCgnat
        }
        val localWifiOrLan = addrs.firstOrNull()
        val localIp = localWifiOrLan?.get("ip") ?: "0.0.0.0"
        val hasLocalLan = localIp != "0.0.0.0"

        val hasNetwork = hasWifi || hasCellular || hasEthernet || hasLocalLan
        // Treat internet as reachable when the network has INTERNET capability
        // and either Android validated it or it's cellular (where validation can lag).
        val hasInternet = hasInternetCap && (isValidated || hasCellular)

        val transport = when {
            hasWifi -> "wifi"
            hasEthernet -> "ethernet"
            hasCellular -> "cellular"
            hasLocalLan -> "local"
            else -> "none"
        }
        val signature = "$transport|$localIp|$hasInternet|$isValidated"

        return mapOf(
            "hasNetwork" to hasNetwork,
            "hasInternet" to hasInternet,
            "hasWifi" to (hasWifi || hasLocalLan),
            "hasCellular" to hasCellular,
            "validated" to isValidated,
            "localIp" to localIp,
            "transport" to transport,
            "signature" to signature
        )
    }

    fun destroy() {
        emitRunnable?.let { mainHandler.removeCallbacks(it) }
        emitRunnable = null
        callback?.let {
            try {
                cm?.unregisterNetworkCallback(it)
            } catch (_: Exception) {
                // Already unregistered
            }
        }
        callback = null
        probeExecutor.shutdownNow()
    }
}
