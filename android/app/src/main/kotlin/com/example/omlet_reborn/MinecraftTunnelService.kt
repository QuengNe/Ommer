
package com.example.omlet_reborn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketException
import java.net.SocketTimeoutException
import java.util.concurrent.atomic.AtomicBoolean

class MinecraftTunnelService : Service() {

    companion object {
        const val ACTION_START = "com.omletreborn.START_TUNNEL"
        const val ACTION_STOP = "com.omletreborn.STOP_TUNNEL"

        const val EXTRA_HOST = "relay_host"
        const val EXTRA_ROOM = "room"
        const val EXTRA_TOKEN = "token"
        const val EXTRA_PORT = "relay_port"

        private const val TAG = "OmletTunnel"

        private const val CHANNEL_ID = "minecraft_tunnel"
        private const val NOTIFICATION_ID = 19132

        private const val HEADER_SIZE = 60
        private const val MAX_PACKET_SIZE = 65507

        private const val TYPE_REGISTER = 1
        private const val TYPE_DATA = 2
        private const val TYPE_ACK = 3

        private const val HEARTBEAT_INTERVAL = 10000L
        private const val SOCKET_TIMEOUT = 1000

        private val MAGIC = byteArrayOf(79, 77, 76, 84)
    }

    private val running = AtomicBoolean(false)

    @Volatile
    private var relaySocket: DatagramSocket? = null

    @Volatile
    private var minecraftSocket: DatagramSocket? = null

    @Volatile
    private var startupThread: Thread? = null

    @Volatile
    private var relayThread: Thread? = null

    @Volatile
    private var minecraftThread: Thread? = null

    @Volatile
    private var relayHost: String = ""

    @Volatile
    private var relayAddress: InetAddress? = null

    @Volatile
    private var room: String = ""

    @Volatile
    private var token: String = ""

    @Volatile
    private var relayPort: Int = 19133

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int
    ): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopTunnel()
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }

            ACTION_START -> {
                val host = intent.getStringExtra(EXTRA_HOST) ?: ""
                val newRoom = intent.getStringExtra(EXTRA_ROOM) ?: ""
                val newToken = intent.getStringExtra(EXTRA_TOKEN) ?: ""
                val port = intent.getIntExtra(EXTRA_PORT, 19133)

                if (!validConfig(host, newRoom, newToken, port)) {
                    Log.e(TAG, "Invalid tunnel configuration")
                    stopSelf()
                    return START_NOT_STICKY
                }

                startForeground(
                    NOTIFICATION_ID,
                    createNotification()
                )

                startTunnel(host, newRoom, newToken, port)
            }
        }

        return START_NOT_STICKY
    }

    private fun validConfig(
        host: String,
        room: String,
        token: String,
        port: Int
    ): Boolean {
        return host.isNotBlank() &&
            room.matches(Regex("^\\d{6}$")) &&
            token.matches(Regex("^[a-fA-F0-9]{48}$")) &&
            port in 1..65535
    }

    private fun createNotification(): Notification {
        val manager = getSystemService(
            NotificationManager::class.java
        )

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Minecraft Tunnel",
                NotificationManager.IMPORTANCE_LOW
            )
            manager.createNotificationChannel(channel)
        }

        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
                .setContentTitle("Omlet Reborn")
                .setContentText("Đang kết nối Minecraft Tunnel...")
                .setSmallIcon(android.R.drawable.stat_sys_upload)
                .setOngoing(true)
                .build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
                .setContentTitle("Omlet Reborn")
                .setContentText("Đang kết nối Minecraft Tunnel...")
                .setSmallIcon(android.R.drawable.stat_sys_upload)
                .setOngoing(true)
                .build()
        }
    }

    private fun startTunnel(
        host: String,
        roomCode: String,
        roomToken: String,
        port: Int
    ) {
        stopTunnel()

        relayHost = host
        room = roomCode
        token = roomToken
        relayPort = port

        running.set(true)

        // All socket creation, DNS and UDP operations run in background.
        startupThread = Thread({
            initializeTunnel()
        }, "OmletTunnelStartup").apply {
            isDaemon = true
            start()
        }
    }

    private fun initializeTunnel() {
        var relay: DatagramSocket? = null
        var minecraft: DatagramSocket? = null

        try {
            if (!running.get()) return

            Log.i(TAG, "Resolving relay address...")

            // DNS lookup is also performed on this background thread.
            val address = InetAddress.getByName(relayHost)

            if (!running.get()) return

            relayAddress = address

            relay = DatagramSocket(null).apply {
                reuseAddress = false
                bind(InetSocketAddress(0))
                soTimeout = SOCKET_TIMEOUT
            }

            minecraft = DatagramSocket(null).apply {
                reuseAddress = false
                bind(InetSocketAddress(0))
                soTimeout = SOCKET_TIMEOUT
            }

            if (!running.get()) {
                relay.close()
                minecraft.close()
                return
            }

            relaySocket = relay
            minecraftSocket = minecraft

            Log.i(
                TAG,
                "UDP sockets ready. Relay local port=${relay.localPort}, " +
                    "Minecraft local port=${minecraft.localPort}"
            )

            // Registration is sent from this background thread.
            if (!sendRegistration()) {
                throw IllegalStateException(
                    "Cannot send UDP registration to relay"
                )
            }

            Log.i(
                TAG,
                "Registration packet sent. Waiting for relay ACK..."
            )

            relayThread = Thread({
                receiveRelayLoop(relay)
            }, "OmletRelayReceiver").apply {
                isDaemon = true
                start()
            }

            minecraftThread = Thread({
                receiveMinecraftLoop(minecraft)
            }, "OmletMinecraftReceiver").apply {
                isDaemon = true
                start()
            }

            Log.i(
                TAG,
                "Tunnel workers started. Room=$room relay=$relayHost:$relayPort"
            )

        } catch (error: Exception) {
            Log.e(TAG, "Tunnel initialization failed", error)

            relay?.close()
            minecraft?.close()

            stopTunnel()
            stopForegroundCompat()
            stopSelf()
        }
    }

    private fun buildPacket(
        type: Int,
        payload: ByteArray = ByteArray(0)
    ): ByteArray {
        val packet = ByteArray(HEADER_SIZE + payload.size)

        System.arraycopy(MAGIC, 0, packet, 0, 4)

        packet[4] = 1
        packet[5] = type.toByte()

        val roomBytes = room.toByteArray(Charsets.US_ASCII)
        val tokenBytes = token.toByteArray(Charsets.US_ASCII)

        System.arraycopy(roomBytes, 0, packet, 6, 6)
        System.arraycopy(tokenBytes, 0, packet, 12, 48)

        if (payload.isNotEmpty()) {
            System.arraycopy(
                payload,
                0,
                packet,
                HEADER_SIZE,
                payload.size
            )
        }

        return packet
    }

    private fun sendRegistration(): Boolean {
        val socket = relaySocket ?: return false
        val address = relayAddress ?: return false

        if (socket.isClosed || !running.get()) {
            return false
        }

        return try {
            val packet = buildPacket(TYPE_REGISTER)

            socket.send(
                DatagramPacket(
                    packet,
                    packet.size,
                    address,
                    relayPort
                )
            )

            Log.i(
                TAG,
                "UDP registration sent to $relayHost:$relayPort"
            )

            true
        } catch (error: Exception) {
            Log.e(TAG, "Registration failed", error)
            false
        }
    }

    private fun sendRelayData(payload: ByteArray) {
        val socket = relaySocket ?: return
        val address = relayAddress ?: return

        if (socket.isClosed || !running.get()) return

        try {
            val packet = buildPacket(TYPE_DATA, payload)

            socket.send(
                DatagramPacket(
                    packet,
                    packet.size,
                    address,
                    relayPort
                )
            )
        } catch (error: Exception) {
            if (running.get()) {
                Log.e(TAG, "Cannot send packet to relay", error)
            }
        }
    }

    private fun receiveRelayLoop(socket: DatagramSocket) {
        val buffer = ByteArray(MAX_PACKET_SIZE)
        var lastRegistration = System.currentTimeMillis()
        var ackReceived = false

        while (running.get() && !socket.isClosed) {
            try {
                val datagram = DatagramPacket(buffer, buffer.size)
                socket.receive(datagram)

                val length = datagram.length
                if (length < HEADER_SIZE) continue

                val data = datagram.data
                val offset = datagram.offset

                if (
                    !data.copyOfRange(
                        offset,
                        offset + 4
                    ).contentEquals(MAGIC)
                ) {
                    continue
                }

                if (data[offset + 4].toInt() != 1) continue

                val packetRoom = String(
                    data,
                    offset + 6,
                    6,
                    Charsets.US_ASCII
                )

                val packetToken = String(
                    data,
                    offset + 12,
                    48,
                    Charsets.US_ASCII
                )

                if (packetRoom != room || packetToken != token) {
                    continue
                }

                val type = data[offset + 5].toInt() and 0xff

                if (type == TYPE_ACK) {
                    if (!ackReceived) {
                        ackReceived = true
                        Log.i(
                            TAG,
                            "RELAY REGISTRATION ACKNOWLEDGED. Room=$room"
                        )
                    }
                    continue
                }

                if (type != TYPE_DATA) continue

                val payloadLength = length - HEADER_SIZE
                if (payloadLength <= 0) continue

                val payload = data.copyOfRange(
                    offset + HEADER_SIZE,
                    offset + length
                )

                // Relay -> local Minecraft UDP port.
                val localSocket = minecraftSocket ?: continue

                if (localSocket.isClosed) continue

                try {
                    val minecraftAddress = InetAddress.getByName("::1")

                    val localPacket = DatagramPacket(
                        payload,
                        payload.size,
                        minecraftAddress,
                        7551
                    )

                    localSocket.send(localPacket)

                    Log.i(
                        TAG,
                        "RELAY -> MINECRAFT SENT: " +
                            "${payload.size} bytes to [::1]:7551"
                    )
                } catch (error: Exception) {
                    Log.e(TAG, "RELAY -> MINECRAFT SEND FAILED", error)
                }

                Log.d(
                    TAG,
                    "Relay -> Minecraft: ${payload.size} bytes"
                )

            } catch (_: SocketTimeoutException) {
                val now = System.currentTimeMillis()

                if (now - lastRegistration >= HEARTBEAT_INTERVAL) {
                    if (sendRegistration()) {
                        Log.d(TAG, "UDP heartbeat sent")
                    }
                    lastRegistration = now
                }

            } catch (error: SocketException) {
                if (running.get()) {
                    Log.e(TAG, "Relay socket error", error)
                }
                break

            } catch (error: Exception) {
                if (running.get()) {
                    Log.e(TAG, "Relay receive error", error)
                }
            }
        }

        Log.i(TAG, "Relay receiver stopped")
    }

    private fun receiveMinecraftLoop(socket: DatagramSocket) {
        val buffer = ByteArray(MAX_PACKET_SIZE)

        while (running.get() && !socket.isClosed) {
            try {
                val datagram = DatagramPacket(buffer, buffer.size)
                socket.receive(datagram)

                val payload = datagram.data.copyOfRange(
                    datagram.offset,
                    datagram.offset + datagram.length
                )

                // Local Minecraft -> OMLT -> Relay.
                sendRelayData(payload)

                Log.d(
                    TAG,
                    "Minecraft -> Relay: ${payload.size} bytes"
                )

            } catch (_: SocketTimeoutException) {
                // Continue while running.

            } catch (error: SocketException) {
                if (running.get()) {
                    Log.e(TAG, "Minecraft socket error", error)
                }
                break

            } catch (error: Exception) {
                if (running.get()) {
                    Log.e(TAG, "Minecraft receive error", error)
                }
            }
        }

        Log.i(TAG, "Minecraft receiver stopped")
    }

    @Synchronized
    private fun stopTunnel() {
        running.set(false)

        relaySocket?.close()
        relaySocket = null

        minecraftSocket?.close()
        minecraftSocket = null

        relayAddress = null

        startupThread = null
        relayThread = null
        minecraftThread = null

        Log.i(TAG, "Tunnel stopped")
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    override fun onDestroy() {
        stopTunnel()
        super.onDestroy()
    }
}
