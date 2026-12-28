package com.beamdrop.beamdrop

import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Tiny zero-internet RFC 5389 UDP STUN Binding responder.
 * Used for local Wi-Fi Hotspot / Wi-Fi Direct voice & video calls so each
 * peer discovers its true reachable LAN address without needing the internet.
 */
class LocalStunServer {
    companion object {
        private const val TAG = "BeamDropCall"
        private const val BINDING_REQUEST: Short = 0x0001
        private const val BINDING_RESPONSE: Short = 0x0101
        private const val MAGIC_COOKIE = 0x2112A442
        private const val ATTR_XOR_MAPPED_ADDRESS: Short = 0x0020
    }

    private val running = AtomicBoolean(false)
    private var socket: DatagramSocket? = null
    private var thread: Thread? = null

    @Volatile
    var port: Int = 0
        private set

    fun ensureStarted(): Int {
        if (running.get() && port > 0) return port
        return synchronized(this) {
            if (running.get() && port > 0) return port
            try {
                val s = DatagramSocket(0)
                socket = s
                port = s.localPort
                running.set(true)
                thread = Thread({ loop(s) }, "BeamDrop-LocalStun").apply {
                    isDaemon = true
                    start()
                }
                Log.i(TAG, "LocalStunServer listening on UDP port $port")
                port
            } catch (e: Exception) {
                Log.w(TAG, "Failed to start LocalStunServer: ${e.message}")
                0
            }
        }
    }

    private fun loop(s: DatagramSocket) {
        val buf = ByteArray(1500)
        while (running.get()) {
            try {
                val packet = DatagramPacket(buf, buf.size)
                s.receive(packet)
                if (packet.length < 20) continue
                val req = ByteBuffer.wrap(packet.data, packet.offset, packet.length)
                val msgType = req.short
                val msgLen = req.short.toInt() and 0xFFFF
                val cookie = req.int
                if (msgType != BINDING_REQUEST || cookie != MAGIC_COOKIE || packet.length < 20 + msgLen) {
                    continue
                }
                val txId = ByteArray(12)
                req.get(txId)

                val addr = packet.address
                if (addr !is Inet4Address) continue
                val rawIp = addr.address
                val xorPort = (packet.port xor (MAGIC_COOKIE ushr 16)) and 0xFFFF
                val cookieBytes = ByteBuffer.allocate(4).putInt(MAGIC_COOKIE).array()
                val xorIp = ByteArray(4) { i -> (rawIp[i].toInt() xor cookieBytes[i].toInt()).toByte() }

                // 20-byte header + 12-byte XOR-MAPPED-ADDRESS (IPv4)
                val resp = ByteBuffer.allocate(32)
                resp.putShort(BINDING_RESPONSE)
                resp.putShort(12)
                resp.putInt(MAGIC_COOKIE)
                resp.put(txId)
                resp.putShort(ATTR_XOR_MAPPED_ADDRESS)
                resp.putShort(8)
                resp.put(0) // reserved
                resp.put(0x01) // IPv4
                resp.putShort(xorPort.toShort())
                resp.put(xorIp)

                val outBytes = resp.array()
                s.send(DatagramPacket(outBytes, outBytes.size, packet.address, packet.port))
            } catch (_: Exception) {
                if (!running.get()) break
            }
        }
    }

    fun stop() {
        running.set(false)
        port = 0
        try {
            socket?.close()
        } catch (_: Exception) {}
        socket = null
        thread = null
    }
}
