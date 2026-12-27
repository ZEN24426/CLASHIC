package com.clashic.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.ParcelFileDescriptor
import android.util.Log
import java.net.Inet6Address
import java.util.concurrent.atomic.AtomicLong

class ClashicVpnService : VpnService() {

    companion object {
        const val ACTION_START = "com.clashic.android.ACTION_START"
        const val ACTION_STOP = "com.clashic.android.ACTION_STOP"
        const val ACTION_RELOAD = "com.clashic.android.ACTION_RELOAD"
        private const val CHANNEL_ID = "clashic_vpn"
        private const val NOTIF_ID = 1001
        private val epochSeq = AtomicLong(1L)

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        var sessionId: Long = -1L
            private set
    }

    private var tunPfd: ParcelFileDescriptor? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopVpn()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_RELOAD -> {
                reloadCore()
                return START_STICKY
            }
            else -> {
                startForeground(NOTIF_ID, buildNotification("正在启动…"))
                startVpn()
                return START_STICKY
            }
        }
    }

    private fun startVpn() {
        val repo = ClashicCoreRepository.get(applicationContext)
        ClashicNative.protectCallback = { fd -> protect(fd) }

        val yamlBytes = repo.prepareYamlBytes()
        val mixedPort = repo.mixedPort.value
        val epoch = epochSeq.incrementAndGet()

        if (sessionId <= 0L) {
            sessionId = ClashicNative.nativeCreate(filesDir.absolutePath, true)
        }
        if (sessionId <= 0L) {
            repo.setError("核心初始化失败 (nativeCreate=$sessionId)")
            stopVpn()
            return
        }

        // Seed host DNS before starting core (Android has no /etc/resolv.conf)
        syncSystemDns()

        val startRc = ClashicNative.nativeStart(sessionId, yamlBytes, epoch)
        if (startRc != 0) {
            repo.setError("核心启动失败 (rc=$startRc): ${ClashicNative.nativeStatusJson(sessionId)}")
            stopVpn()
            return
        }

        try {
            tunPfd?.close()
            val builder = Builder()
                .setSession("CLASHIC")
                .addAddress("172.19.0.1", 30)
                .addRoute("0.0.0.0", 0)
                .addDnsServer("172.19.0.2")
                .setMtu(1500)
                .addDisallowedApplication(packageName)

            tunPfd = builder.establish()
            val pfd = tunPfd
            if (pfd != null) {
                val tunRc = ClashicNative.nativeAttachTunFd(sessionId, pfd.fd, 1500, epoch)
                if (tunRc != 0) {
                    repo.setError("挂载 TUN fd 失败 (rc=$tunRc)")
                    stopVpn()
                    return
                }
            }
        } catch (e: Throwable) {
            Log.e("CLASHIC", "TUN establish error", e)
            repo.setError("建立 VPN 接口失败: ${e.message}")
            stopVpn()
            return
        }

        registerNetworkCallback()
        isRunning = true
        repo.setRunningState(true)
        updateNotification("运行中 · 端口 $mixedPort")
        repo.refreshAll()
    }

    private fun reloadCore() {
        val id = sessionId
        if (id <= 0L) return
        val repo = ClashicCoreRepository.get(applicationContext)
        val epoch = epochSeq.incrementAndGet()
        val rc = ClashicNative.nativeReload(id, repo.prepareYamlBytes(), epoch)
        if (rc != 0) {
            repo.setError("热重载失败 (rc=$rc)")
        } else {
            repo.setError("")
            repo.refreshAll()
        }
    }

    private fun stopVpn() {
        unregisterNetworkCallback()
        // Stop mutsumi first so StopTunAndWait exits the TUN reader loop
        // BEFORE we close the host-owned ParcelFileDescriptor (owns=false).
        val id = sessionId
        if (id > 0L) {
            ClashicNative.nativeStop(id, epochSeq.incrementAndGet(), 2000)
        }
        try {
            tunPfd?.close()
        } catch (_: Throwable) {}
        tunPfd = null

        ClashicNative.protectCallback = null
        isRunning = false
        ClashicCoreRepository.get(applicationContext).setRunningState(false)
        stopForeground(STOP_FOREGROUND_REMOVE)
    }

    private fun syncSystemDns() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val active = cm.activeNetwork ?: return
        val lp = cm.getLinkProperties(active) ?: return
        val dns = lp.dnsServers
            .filter { !(it is Inet6Address && it.isSiteLocalAddress) }
            .mapNotNull { it.hostAddress }
            .distinct()
        if (dns.isNotEmpty()) {
            ClashicNative.nativeSetDnsServers(dns.joinToString(","))
        }
    }

    private fun registerNetworkCallback() {
        unregisterNetworkCallback()
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val req = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onLinkPropertiesChanged(network: Network, linkProperties: android.net.LinkProperties) {
                val dns = linkProperties.dnsServers
                    .filter { !(it is Inet6Address && it.isSiteLocalAddress) }
                    .mapNotNull { it.hostAddress }
                    .distinct()
                ClashicNative.nativeSetDnsServers(dns.joinToString(","))
                if (sessionId > 0L) {
                    ClashicNative.nativeOnNetworkChanged(sessionId)
                }
            }
        }
        netCallback = cb
        cm.registerNetworkCallback(req, cb)
    }

    private fun unregisterNetworkCallback() {
        val cb = netCallback ?: return
        netCallback = null
        try {
            getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb)
        } catch (_: Throwable) {}
    }

    private fun buildNotification(text: String): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        val ch = NotificationChannel(CHANNEL_ID, "CLASHIC VPN", NotificationManager.IMPORTANCE_LOW)
        nm.createNotificationChannel(ch)
        val pi = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("CLASHIC")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentIntent(pi)
            .setOngoing(true)
            .build()
    }

    private fun updateNotification(text: String) {
        val nm = getSystemService(NotificationManager::class.java)
        nm.notify(NOTIF_ID, buildNotification(text))
    }

    override fun onDestroy() {
        stopVpn()
        val id = sessionId
        if (id > 0L) {
            ClashicNative.nativeDestroy(id)
            sessionId = -1L
        }
        super.onDestroy()
    }
}
