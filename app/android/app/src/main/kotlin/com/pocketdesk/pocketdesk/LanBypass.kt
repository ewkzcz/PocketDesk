package com.pocketdesk.pocketdesk

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * 局域网直连绕过：手机开启代理或 VPN 时，把发往私有局域网 IP 的连接直接绑定到物理 Wi-Fi/以太网，避免流量进入 VPN 隧道。
 */
class LanBypass(context: Context) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newCachedThreadPool()
    private val nextId = AtomicInteger(1)
    private val tunnels = ConcurrentHashMap<Int, TunnelEntry>()

    private class TunnelEntry {
        val canceled = AtomicBoolean(false)

        @Volatile
        var remote: Socket? = null

        @Volatile
        var local: Socket? = null

        @Volatile
        var server: ServerSocket? = null

        fun closeAll() {
            canceled.set(true)
            try {
                server?.close()
            } catch (_: Exception) {
            }
            try {
                local?.close()
            } catch (_: Exception) {
            }
            try {
                remote?.close()
            } catch (_: Exception) {
            }
        }
    }

    /** handle：处理来自 Flutter 的网络状态查询与直连隧道请求 */
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "networkStatus" -> {
                executor.execute {
                    val status = queryStatus()
                    mainHandler.post { result.success(status) }
                }
            }

            "connectLan" -> {
                val host = call.argument<String>("host") ?: ""
                val port = call.argument<Int>("port") ?: 0
                val timeoutMs = (call.argument<Int>("timeoutMs") ?: 4000).coerceIn(500, 15000)
                if (host.isEmpty() || port <= 0) {
                    result.success(null)
                    return
                }
                executor.execute {
                    val opened = openTunnel(host, port, timeoutMs)
                    mainHandler.post { result.success(opened) }
                }
            }

            "closeLan" -> {
                val id = call.argument<Int>("id")
                if (id != null) {
                    tunnels.remove(id)?.closeAll()
                }
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    /** closeAll：释放全部未关闭的直连隧道 */
    fun closeAll() {
        val entries = tunnels.values.toList()
        tunnels.clear()
        for (e in entries) {
            e.closeAll()
        }
    }

    /** queryStatus：检测当前是否处于 VPN 状态以及是否存在物理 Wi-Fi/以太网接口 */
    private fun queryStatus(): Map<String, Boolean> {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        if (cm == null) {
            return mapOf("vpn" to hasTunnelInterface(), "wifi" to false)
        }
        return mapOf(
            "vpn" to isVpnActive(cm),
            "wifi" to findLanNetworks(cm, null).isNotEmpty(),
        )
    }

    /** isVpnActive：先检查系统 VPN 网络能力，再补充排查未走 VpnService 的 tun/wg/ppp 接口 */
    @Suppress("DEPRECATION")
    private fun isVpnActive(cm: ConnectivityManager): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val active = cm.activeNetwork
            if (active != null && cm.getNetworkCapabilities(active)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true) {
                return true
            }
        }
        for (net in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(net) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                return true
            }
        }
        return hasTunnelInterface()
    }

    /** hasTunnelInterface：检查系统网卡列表里是否存在活跃的隧道网卡 */
    private fun hasTunnelInterface(): Boolean {
        return try {
            val ifs = NetworkInterface.getNetworkInterfaces() ?: return false
            while (ifs.hasMoreElements()) {
                val ifc = ifs.nextElement()
                if (!ifc.isUp || ifc.isLoopback) continue
                val name = ifc.name.lowercase()
                if (name.startsWith("tun") || name.startsWith("utun") || name.startsWith("ppp") || name.startsWith("wg") || name.startsWith("ipsec")) {
                    return true
                }
            }
            false
        } catch (_: Exception) {
            false
        }
    }

    /** findLanNetworks：筛选不经过 VPN 的 Wi-Fi 与以太网 Network，同子网匹配者优先 */
    @Suppress("DEPRECATION")
    private fun findLanNetworks(cm: ConnectivityManager, target: InetAddress?): List<Network> {
        val candidates = ArrayList<Pair<Network, Int>>()
        val targetBytes = target?.address
        for (net in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(net) ?: continue
            if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue
            val isWifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
            val isEth = caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
            if (!isWifi && !isEth) continue

            var score = if (isEth) 2 else 1
            if (targetBytes != null) {
                val lp = cm.getLinkProperties(net)
                if (lp != null) {
                    for (la in lp.linkAddresses) {
                        val localBytes = la.address.address
                        if (localBytes.size == targetBytes.size && sameSubnet(localBytes, targetBytes, la.prefixLength)) {
                            score += 10
                            break
                        }
                    }
                }
            }
            candidates.add(net to score)
        }
        candidates.sortByDescending { it.second }
        return candidates.map { it.first }
    }

    /** sameSubnet：按前缀长度比对两个 IP 是否处于同一子网 */
    private fun sameSubnet(a: ByteArray, b: ByteArray, prefixLen: Int): Boolean {
        if (a.size != b.size || prefixLen <= 0) return false
        val full = prefixLen / 8
        val rem = prefixLen % 8
        for (i in 0 until full.coerceAtMost(a.size)) {
            if (a[i] != b[i]) return false
        }
        if (rem > 0 && full < a.size) {
            val mask = (0xff shl (8 - rem)) and 0xff
            if ((a[full].toInt() and mask) != (b[full].toInt() and mask)) return false
        }
        return true
    }

    /**
     * openTunnel：通过物理局域网网卡直连目标，并开启本机回环中继端口
     *
     * 处理流程：
     * 1、仅在检测到 VPN 活跃且存在物理局域网网卡时介入，否则返回 null 交给系统默认通道
     * 2、用 Network.socketFactory 绕过 VPN 路由直连目标 IP 与端口
     * 3、在 127.0.0.1 开启一次性监听端口并在后台双向转发字节流
     */
    private fun openTunnel(host: String, port: Int, timeoutMs: Int): Map<String, Int>? {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return null
        // 1、检查 VPN 与物理网卡
        if (!isVpnActive(cm)) return null
        val targetAddr = try {
            InetAddress.getByName(host)
        } catch (_: Exception) {
            return null
        }
        val networks = findLanNetworks(cm, targetAddr)
        if (networks.isEmpty()) return null

        val id = nextId.getAndIncrement()
        val entry = TunnelEntry()
        tunnels[id] = entry

        // 2、直连物理网卡
        var connected: Socket? = null
        val deadline = System.currentTimeMillis() + timeoutMs
        for (net in networks) {
            if (entry.canceled.get()) break
            val left = (deadline - System.currentTimeMillis()).toInt()
            if (left <= 0) break
            var sock: Socket? = null
            try {
                sock = net.socketFactory.createSocket()
                sock.tcpNoDelay = true
                entry.remote = sock
                sock.connect(InetSocketAddress(targetAddr, port), left)
                connected = sock
                break
            } catch (_: Exception) {
                try {
                    sock?.close()
                } catch (_: Exception) {
                }
                entry.remote = null
            }
        }

        if (connected == null || entry.canceled.get()) {
            tunnels.remove(id)
            entry.closeAll()
            return null
        }

        // 3、启动本机回环中继
        val server = try {
            ServerSocket(0, 1, InetAddress.getByAddress("127.0.0.1", byteArrayOf(127, 0, 0, 1))).apply {
                soTimeout = 5000
            }
        } catch (_: Exception) {
            tunnels.remove(id)
            entry.closeAll()
            return null
        }
        entry.server = server
        val localPort = server.localPort

        executor.execute {
            relayLoop(id, entry, server, connected)
        }
        return mapOf("id" to id, "port" to localPort)
    }

    /** relayLoop：等待 Dart 连入回环端口并执行双向流转发 */
    private fun relayLoop(id: Int, entry: TunnelEntry, server: ServerSocket, remote: Socket) {
        val local = try {
            server.accept().apply { tcpNoDelay = true }
        } catch (_: Exception) {
            tunnels.remove(id)
            entry.closeAll()
            return
        } finally {
            try {
                server.close()
            } catch (_: Exception) {
            }
            entry.server = null
        }

        if (entry.canceled.get()) {
            try {
                local.close()
            } catch (_: Exception) {
            }
            tunnels.remove(id)
            entry.closeAll()
            return
        }
        entry.local = local

        val remaining = AtomicInteger(2)
        fun finishSide() {
            if (remaining.decrementAndGet() <= 0) {
                tunnels.remove(id)
                entry.closeAll()
            }
        }

        executor.execute {
            try {
                pipe(local.getInputStream(), remote.getOutputStream()) {
                    try {
                        remote.shutdownOutput()
                    } catch (_: Exception) {
                    }
                }
            } catch (_: Exception) {
                tunnels.remove(id)
                entry.closeAll()
            } finally {
                finishSide()
            }
        }
        executor.execute {
            try {
                pipe(remote.getInputStream(), local.getOutputStream()) {
                    try {
                        local.shutdownOutput()
                    } catch (_: Exception) {
                    }
                }
            } catch (_: Exception) {
                tunnels.remove(id)
                entry.closeAll()
            } finally {
                finishSide()
            }
        }
    }

    /** pipe：单向复制字节流并在正常 EOF 时执行半关闭 */
    private fun pipe(input: InputStream, output: OutputStream, onEof: () -> Unit) {
        val buf = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buf)
            if (n < 0) {
                onEof()
                return
            }
            if (n > 0) {
                output.write(buf, 0, n)
                output.flush()
            }
        }
    }
}
