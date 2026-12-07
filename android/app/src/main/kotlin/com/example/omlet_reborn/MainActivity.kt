
package com.example.omlet_reborn

import android.content.Intent
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.SocketException
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "com.omletreborn/minecraft_udp"
        private const val DEFAULT_PORT = 19135
        private const val MAX_PACKET_SIZE = 65507
    }

    @Volatile private var udpSocket: DatagramSocket? = null
    @Volatile private var receiverThread: Thread? = null

    private val running = AtomicBoolean(false)
    private val receivedPackets = AtomicLong(0)
    private val receivedBytes = AtomicLong(0)
    private val sentPackets = AtomicLong(0)

    @Volatile private var lastPacket = ""
    @Volatile private var boundPort = 0

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL
        ).setMethodCallHandler { call, result ->

            when (call.method) {

                "startUdp" -> {
                    val port = call.argument<Int>("port") ?: DEFAULT_PORT

                    try {
                        startUdp(port)
                        result.success(statusMap())
                    } catch (e: Exception) {
                        result.error(
                            "UDP_START_FAILED",
                            e.message,
                            null
                        )
                    }
                }

                "getUdpStatus" -> {
                    result.success(statusMap())
                }

                "stopUdp" -> {
                    stopUdp()
                    result.success(statusMap())
                }

                "sendUdp" -> {
                    try {
                        val host = call.argument<String>("host")
                            ?: throw IllegalArgumentException("Thiếu host")

                        val port = call.argument<Int>("port")
                            ?: throw IllegalArgumentException("Thiếu port")

                        val message = call.argument<String>("message") ?: ""

                        sendUdp(host, port, message)
                        result.success(statusMap())
                    } catch (e: Exception) {
                        result.error(
                            "UDP_SEND_FAILED",
                            e.message,
                            null
                        )
                    }
                }

                "startTunnel" -> {
                    try {
                        val host = call.argument<String>("host")
                            ?: throw IllegalArgumentException("Thiếu Relay host")

                        val room = call.argument<String>("room")
                            ?: throw IllegalArgumentException("Thiếu mã phòng")

                        val token = call.argument<String>("token")
                            ?: throw IllegalArgumentException("Thiếu room token")

                        val port = call.argument<Int>("port") ?: 19133

                        startTunnel(host, room, token, port)

                        result.success(
                            mapOf(
                                "started" to true,
                                "host" to host,
                                "room" to room,
                                "port" to port
                            )
                        )
                    } catch (e: Exception) {
                        result.error(
                            "TUNNEL_START_FAILED",
                            e.message,
                            null
                        )
                    }
                }

                "stopTunnel" -> {
                    stopTunnel()
                    result.success(
                        mapOf("stopped" to true)
                    )
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun startTunnel(
        host: String,
        room: String,
        token: String,
        port: Int
    ) {
        require(host.isNotBlank()) { "Relay host không hợp lệ" }
        require(room.matches(Regex("^\\d{6}$"))) {
            "Mã phòng phải có 6 chữ số"
        }
        require(token.matches(Regex("^[a-f0-9]{48}$"))) {
            "Room token không hợp lệ"
        }
        require(port in 1..65535) {
            "Relay UDP port không hợp lệ"
        }

        val intent = Intent(
            this,
            MinecraftTunnelService::class.java
        ).apply {
            action = MinecraftTunnelService.ACTION_START
            putExtra(MinecraftTunnelService.EXTRA_HOST, host)
            putExtra(MinecraftTunnelService.EXTRA_ROOM, room)
            putExtra(MinecraftTunnelService.EXTRA_TOKEN, token)
            putExtra(MinecraftTunnelService.EXTRA_PORT, port)
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    private fun stopTunnel() {
        val intent = Intent(
            this,
            MinecraftTunnelService::class.java
        ).apply {
            action = MinecraftTunnelService.ACTION_STOP
        }

        startService(intent)
    }

    @Synchronized
    @Throws(Exception::class)
    private fun startUdp(port: Int) {
        require(port in 1..65535) {
            "Cổng UDP không hợp lệ"
        }

        stopUdp()

        val socket = DatagramSocket(null)
        socket.reuseAddress = false
        socket.bind(java.net.InetSocketAddress(port))

        udpSocket = socket
        boundPort = port

        receivedPackets.set(0)
        receivedBytes.set(0)
        sentPackets.set(0)
        lastPacket = ""

        running.set(true)

        receiverThread = Thread({
            val buffer = ByteArray(MAX_PACKET_SIZE)

            while (running.get()) {
                try {
                    val packet = DatagramPacket(
                        buffer,
                        buffer.size
                    )

                    socket.receive(packet)

                    if (!running.get()) break

                    receivedPackets.incrementAndGet()
                    receivedBytes.addAndGet(packet.length.toLong())

                    val text = String(
                        packet.data,
                        packet.offset,
                        packet.length,
                        StandardCharsets.UTF_8
                    )

                    lastPacket =
                        "${packet.address.hostAddress}:${packet.port} | $text"

                } catch (_: SocketException) {
                    break
                } catch (e: Exception) {
                    if (running.get()) {
                        lastPacket = "Lỗi nhận UDP: ${e.message}"
                    }
                }
            }
        }, "OmletUdpDiagnosticReceiver").apply {
            isDaemon = true
            start()
        }
    }

    private fun sendUdp(
        host: String,
        port: Int,
        message: String
    ) {
        require(port in 1..65535) {
            "Cổng UDP không hợp lệ"
        }

        val data = message.toByteArray(StandardCharsets.UTF_8)

        DatagramSocket().use { sender ->
            val packet = DatagramPacket(
                data,
                data.size,
                InetAddress.getByName(host),
                port
            )

            sender.send(packet)
            sentPackets.incrementAndGet()
        }
    }

    @Synchronized
    private fun stopUdp() {
        running.set(false)

        val oldSocket = udpSocket
        udpSocket = null

        oldSocket?.close()

        receiverThread = null
        boundPort = 0
    }

    private fun statusMap(): Map<String, Any> {
        return mapOf(
            "running" to running.get(),
            "port" to boundPort,
            "receivedPackets" to receivedPackets.get(),
            "receivedBytes" to receivedBytes.get(),
            "sentPackets" to sentPackets.get(),
            "lastPacket" to lastPacket
        )
    }

    override fun onDestroy() {
        stopUdp()
        stopTunnel()
        super.onDestroy()
    }
}
