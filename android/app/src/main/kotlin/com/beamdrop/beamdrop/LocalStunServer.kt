package com.beamdrop.beamdrop

import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Lightweight RFC 5389 UDP STUN Binding responder for local-network / hotspot
 * WebRTC voice and video calls.
 *
 * When a phone hosts an Android Wi-Fi Hotspot (SoftAP: `ap0` / `swlan0`) or
 * Wi-Fi Direct group (`p2p-*`), `libwebrtc`'s network monitors often fail to
 * enumerate the SoftAP interface (Android 11+ restricts `NETLINK_ROUTE` and
 * `ConnectivityManager.getAllNetworks()` omits SoftAP). Pointing each peer's
 * `iceServers` at the other peer's local TCP-verified IP + this UDP port lets
 * the OS kernel route the STUN Binding Request directly over the hotspot
 * interface and return the exact reachable IPv4:port as a `srflx` candidate
 * — with zero internet access required.
 */
class LocalStunServer {
    companion object {
        private const val TAG = "BeamDropCall"
        private const val STUN_HEADER_LEN = 20
        private const val BINDING_REQUEST_TYPE_MSB = 0x00.toByte()
        private const val BINDING_REQUEST_TYPE_LSB = 0x01.toByte()
        private const val BINDING_RESPONSE_TYPE_MSB = 0x01.toByte()
        private const val BINDING_RESPONSE_TYPE_LSB = 0x01.toByte()
        private val MAGIC_COOKIE = byteArrayOf(0x21, 0x12, 0xA4.toByte(), 0x42)
    }

    private val running = AtomicBoolean(false)

    @Volatile
    private var socket: DatagramSocket? = null

    @Volatile
    private var workerThread: Thread? = null

    @Volatile
    var port: Int = 0
        private set

    @Synchronized
    fun ensureStarted(): Int {
        if (running.get() && socket != null && port > 0) {
            return port
        }
        return try {
            val s = DatagramSocket(null).apply {
                reuseAddress = true
                bind(InetSocketAddress(0))
            }
            socket = s
            port = s.localPort
            running.set(true)
            val thread = Thread({ serveLoop(s) }, "BeamDrop-LocalStun").apply {
                isDaemon = true
                start()
            }
            workerThread = thread
            Log.i(TAG, "LocalStunServer listening on UDP port $port")
            port
        } catch (e: Exception) {
            Log.w(TAG, "Failed to start LocalStunServer: ${e.message}")
            running.set(false)
            port = 0
            0
        }
    }

    private fun serveLoop(s: DatagramSocket) {
        val buf = ByteArray(1500)
        while (running.get() && !s.isClosed) {
            try {
                val packet = DatagramPacket(buf, buf.size)
                s.receive(packet)
                if (packet.length < STUN_HEADER_LEN) continue
                val data = packet.data
                val off = packet.offset
                if (data[off] != BINDING_REQUEST_TYPE_MSB ||
                    data[off + 1] != BINDING_REQUEST_TYPE_LSB
                ) {
                    continue
                }
                if (data[off + 4] != MAGIC_COOKIE[0] ||
                    data[off + 5] != MAGIC_COOKIE[1] ||
                    data[off + 6] != MAGIC_COOKIE[2] ||
                    data[off + 7] != MAGIC_COOKIE[3]
                ) {
                    continue
                }
                val response = buildBindingSuccessResponse(
                    txId = data,
                    txOffset = off + 8,
                    clientAddr = packet.address,
                    clientPort = packet.port
                ) ?: continue
                s.send(DatagramPacket(response, response.size, packet.address, packet.port))
            } catch (_: SocketException) {
                if (!running.get()) break
            } catch (e: Exception) {
                Log.w(TAG, "LocalStunServer error: ${e.message}")
            }
        }
    }

    private fun buildBindingSuccessResponse(
        txId: ByteArray,
        txOffset: Int,
        clientAddr: InetAddress?,
        clientPort: Int
    ): ByteArray? {
        if (clientAddr == null || clientPort !in 1..65535) return null
        val raw = clientAddr.address ?: return null
        val isIpv4Mapped = raw.size == 16 &&
            (0 until 10).all { raw[it] == 0.toByte() } &&
            raw[10] == 0xFF.toByte() &&
            raw[11] == 0xFF.toByte()
        val addrBytes = if (isIpv4Mapped) raw.copyOfRange(12, 16) else raw
        val isIpv4 = addrBytes.size == 4
        if (!isIpv4 && addrBytes.size != 16) return null

        val attrValueLen = if (isIpv4) 8 else 20
        val bodyLen = 4 + attrValueLen
        val out = ByteArray(STUN_HEADER_LEN + bodyLen)

        // Header: Binding Success Response
        out[0] = BINDING_RESPONSE_TYPE_MSB
        out[1] = BINDING_RESPONSE_TYPE_LSB
        out[2] = ((bodyLen ushr 8) and 0xFF).toByte()
        out[3] = (bodyLen and 0xFF).toByte()
        System.arraycopy(MAGIC_COOKIE, 0, out, 4, 4)
        System.arraycopy(txId, txOffset, out, 8, 12)

        // Attribute: XOR-MAPPED-ADDRESS (0x0020)
        out[20] = 0x00
        out[21] = 0x20
        out[22] = ((attrValueLen ushr 8) and 0xFF).toByte()
        out[23] = (attrValueLen and 0xFF).toByte()
        out[24] = 0x00 // reserved
        out[25] = if (isIpv4) 0x01 else 0x02

        val xPort = clientPort xor 0x2112
        out[26] = ((xPort ushr 8) and 0xFF).toByte()
        out[27] = (xPort and 0xFF).toByte()

        if (isIpv4) {
            for (i in 0 until 4) {
                out[28 + i] = (addrBytes[i].toInt() xor MAGIC_COOKIE[i].toInt()).toByte()
            }
        } else {
            for (i in 0 until 4) {
                out[28 + i] = (addrBytes[i].toInt() xor MAGIC_COOKIE[i].toInt()).toByte()
            }
            for (i in 0 until 12) {
                out[32 + i] = (addrBytes[4 + i].toInt() xor txId[txOffset + i].toInt()).toByte()
            }
        }
        return out
    }

    @Synchronized
    fun stop() {
        running.set(false)
        try {
            socket?.close()
        } catch (_: Exception) {
            // Ignored
        }
        socket = null
        workerThread = null
        port = 0
    }
}
