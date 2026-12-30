package com.clashic.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import java.net.Inet6Address
import java.util.concurrent.Executors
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

    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(null, r, "clashic-vpn-worker", 4L * 1024 * 1024)
    }
    private var tunPfd: ParcelFileDescriptor? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null

    override fun onCreate() {
        super.onCreate()
        SystemCaBundle.ensureInstalled(applicationContext)
    }

    private fun runWorker(taskName: String, block: () -> Unit) {
        if (worker.isShutdown) return
        val repo = ClashicCoreRepository.get(applicationContext)
        runCatching {
            worker.execute {
                try {
                    block()
                } catch (t: Throwable) {
                    Log.e("CLASHIC", "worker task $taskName crashed", t)
                    repo.trace("worker[$taskName] 未捕获异常: ${t.javaClass.simpleName}: ${t.message}", isError = true)
                    repo.writeCrashLogSync(Thread.currentThread().name, t)
                    repo.setStartingState(false)
                    repo.setError("后台任务异常 ($taskName): ${t.javaClass.simpleName}: ${t.message}")
                }
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val repo = ClashicCoreRepository.get(applicationContext)
        val action = intent?.action ?: "null(system)"
        repo.trace("VpnService.onStartCommand: action=$action startId=$startId")
        when (intent?.action) {
            ACTION_STOP -> {
                epochSeq.incrementAndGet()
                runWorker("stop") {
                    stopVpn()
                    stopSelf()
                }
                return START_NOT_STICKY
            }
            ACTION_RELOAD -> {
                if (!isRunning || sessionId <= 0L) {
                    repo.setNotice("配置已保存，点击连接页开关即可按新配置启动")
                    if (!isRunning) {
                        stopSelf()
                    }
                    return START_NOT_STICKY
                }
                runWorker("reload") { reloadCore() }
                return START_STICKY
            }
            else -> {
                repo.beginNewStartupTrace()
                if (!enterForeground("正在启动…")) {
                    return START_NOT_STICKY
                }
                repo.setStartingState(true)
                val myEpoch = epochSeq.incrementAndGet()
                runWorker("start") { startVpn(myEpoch) }
                return START_STICKY
            }
        }
    }

    override fun onRevoke() {
        epochSeq.incrementAndGet()
        val repo = ClashicCoreRepository.get(applicationContext)
        repo.trace("VpnService.onRevoke: VPN 权限被收回", isError = true)
        runWorker("revoke") {
            stopVpn()
            repo.setNotice("VPN 权限已被系统或其他应用收回")
            stopSelf()
        }
        super.onRevoke()
    }

    private fun enterForeground(text: String): Boolean {
        val repo = ClashicCoreRepository.get(applicationContext)
        return try {
            val notification = buildNotification(text)
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIF_ID, notification)
            }
            repo.trace("startForeground 成功 (api=${Build.VERSION.SDK_INT})")
            true
        } catch (e: Throwable) {
            Log.e("CLASHIC", "startForeground failed", e)
            repo.setStartingState(false)
            val msg = "前台服务启动失败: ${e.javaClass.simpleName}: ${e.message}"
            repo.trace(msg, isError = true)
            repo.setError(msg)
            stopSelf()
            false
        }
    }

    private fun isEpochCurrent(epoch: Long): Boolean = epochSeq.get() == epoch

    private fun startVpn(epoch: Long) {
        val repo = ClashicCoreRepository.get(applicationContext)
        if (!isEpochCurrent(epoch)) {
            repo.trace("startVpn 中止: epoch 已过期 ($epoch != ${epochSeq.get()})")
            repo.setStartingState(false)
            return
        }
        ClashicNative.protectCallback = { fd -> protect(fd) }

        val libDir = applicationInfo.nativeLibraryDir ?: ""
        runCatching { ClashicNative.nativeSetNativeLibDir(libDir) }

        val cfgInfo = repo.getConfigFileInfo()
        val yamlBytes = repo.prepareYamlBytes()
        repo.trace("校验 config.yaml: $cfgInfo yamlBytes=${yamlBytes.size}")
        if (yamlBytes.isEmpty()) {
            val msg = "config.yaml 内容为空，无法启动内核"
            repo.trace(msg, isError = true)
            repo.setStartingState(false)
            repo.setError(msg)
            stopVpn()
            stopSelf()
            return
        }
        val mixedPort = repo.mixedPort.value

        if (sessionId <= 0L) {
            val caRes = SystemCaBundle.ensureInstalled(applicationContext)
            if (caRes.ok) {
                repo.trace("ca_bundle_ready certs=${caRes.certCount} cached=${caRes.cached}")
            } else {
                repo.trace("ca_bundle_error: ${caRes.error}", isError = true)
            }
            repo.trace("调用 nativeCreate(homeDir=${filesDir.absolutePath}, libDir=$libDir)")
            sessionId = try {
                ClashicNative.nativeCreate(filesDir.absolutePath, true)
            } catch (e: Throwable) {
                Log.e("CLASHIC", "nativeCreate threw", e)
                val msg = "加载原生内核异常: ${e.javaClass.simpleName}: ${e.message}"
                repo.trace(msg, isError = true)
                repo.setStartingState(false)
                repo.setError(msg)
                stopVpn()
                stopSelf()
                return
            }
            val initErr = if (sessionId <= 0L) runCatching { ClashicNative.nativeLastInitError() }.getOrDefault("") else ""
            repo.trace(
                "nativeCreate 返回 sessionId=$sessionId" + if (initErr.isNotEmpty()) " err=$initErr" else "",
                isError = sessionId <= 0L
            )
        }
        if (sessionId <= 0L) {
            val initErr = runCatching { ClashicNative.nativeLastInitError() }.getOrDefault("")
            val detail = if (initErr.isNotEmpty()) initErr else runCatching { ClashicNative.nativeStatusJson(sessionId) }.getOrDefault("")
            repo.setStartingState(false)
            repo.setError("核心初始化失败 (nativeCreate=$sessionId): $detail")
            stopVpn()
            stopSelf()
            return
        }

        if (!isEpochCurrent(epoch)) {
            stopVpn()
            stopSelf()
            return
        }

        // Seed host DNS before starting core (Android has no /etc/resolv.conf)
        syncSystemDns()

        repo.trace("before nativeStart (sessionId=$sessionId, bytes=${yamlBytes.size}, epoch=$epoch)")
        val startRc = ClashicNative.nativeStart(sessionId, yamlBytes, epoch)
        repo.trace("after nativeStart (rc=$startRc, epoch=$epoch)", isError = startRc != 0)
        if (startRc != 0) {
            val status = runCatching { ClashicNative.nativeStatusJson(sessionId) }.getOrDefault("")
            val stageTail = runCatching {
                val f = java.io.File(filesDir, "last_native_stage.log")
                if (f.exists()) f.readLines().lastOrNull()?.trim().orEmpty() else ""
            }.getOrDefault("")
            val detail = if (status.contains("\"last_error\":\"\"") && stageTail.isNotEmpty()) {
                "$status | stage=$stageTail"
            } else if (status.isBlank() && stageTail.isNotEmpty()) {
                "stage=$stageTail"
            } else {
                status
            }
            val failedId = sessionId
            repo.trace("nativeStart 失败详情 (rc=$startRc, sessionId=$failedId): $detail", isError = true)
            repo.setStartingState(false)
            repo.setError("核心启动失败 (rc=$startRc): $detail")
            stopVpn()
            if (failedId > 0L) {
                runCatching { ClashicNative.nativeDestroy(failedId) }
                sessionId = -1L
                repo.trace("已释放失败会话 sessionId=$failedId")
            }
            stopSelf()
            return
        }

        if (!isEpochCurrent(epoch)) {
            stopVpn()
            stopSelf()
            return
        }

        try {
            runCatching { tunPfd?.close() }
            tunPfd = null
            // Do NOT call setBlocking(false): mutsumi's FdTun.rawRead does not handle EAGAIN/EWOULDBLOCK.
            val builder = Builder()
                .setSession("CLASHIC")
                .addAddress("172.19.0.1", 30)
                .addRoute("0.0.0.0", 0)
                .addDnsServer("172.19.0.2")
                .setMtu(1500)
                .addDisallowedApplication(packageName)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setMetered(false)
            }

            if (repo.ipv6.value) {
                try {
                    builder.addAddress("fdfe:dcba:9876::1", 126)
                    builder.addRoute("::", 0)
                } catch (e: Throwable) {
                    repo.trace("IPv6 TUN 配置被拒，降级纯 IPv4: ${e.message}")
                }
            }

            repo.trace("before builder.establish (mtu=1500, ipv6=${repo.ipv6.value})")
            val established = builder.establish()
            if (established == null) {
                repo.trace("after builder.establish (null)", isError = true)
                repo.setStartingState(false)
                repo.setError("VPN 接口建立失败 (establish 返回 null)：请检查是否已授予 VPN 权限或被其他 VPN 占用")
                stopVpn()
                stopSelf()
                return
            }
            repo.trace("after builder.establish (fd=${established.fd})")

            // Re-validate epoch before handing fd to native core so stale fds are discarded immediately.
            if (!isEpochCurrent(epoch)) {
                repo.trace("establish 后 epoch 已过期，关闭作废 fd=${established.fd}")
                runCatching { established.close() }
                repo.setStartingState(false)
                return
            }

            tunPfd = established
            repo.trace("before nativeAttachTunFd (sessionId=$sessionId, fd=${established.fd}, mtu=1500)")
            val tunRc = ClashicNative.nativeAttachTunFd(sessionId, established.fd, 1500, epoch)
            repo.trace("after nativeAttachTunFd (rc=$tunRc)", isError = tunRc != 0)
            if (tunRc != 0) {
                val status = runCatching { ClashicNative.nativeStatusJson(sessionId) }.getOrDefault("")
                repo.trace("nativeAttachTunFd 失败详情 (rc=$tunRc): $status", isError = true)
                repo.setStartingState(false)
                repo.setError("挂载 TUN fd 失败 (rc=$tunRc): $status")
                stopVpn()
                stopSelf()
                return
            }
        } catch (e: Throwable) {
            Log.e("CLASHIC", "TUN establish error", e)
            val msg = "建立 VPN 接口失败: ${e.javaClass.simpleName}: ${e.message}"
            repo.trace(msg, isError = true)
            repo.setStartingState(false)
            repo.setError(msg)
            stopVpn()
            stopSelf()
            return
        }

        if (!isEpochCurrent(epoch)) {
            stopVpn()
            stopSelf()
            return
        }

        registerNetworkCallback()
        isRunning = true
        repo.setError("")
        repo.setRunningState(true)
        repo.setNotice("连接已建立，正在同步控制面 (${repo.controllerAddr.value})…")
        updateNotification("运行中 · 端口 $mixedPort")
        repo.trace("VPN 启动完成: sessionId=$sessionId controller=${repo.controllerAddr.value}")
        repo.refreshWithBackoff()
        repo.trace("before startTelemetry")
        repo.startTelemetry()
        repo.trace("after startTelemetry")
    }

    private fun reloadCore() {
        val repo = ClashicCoreRepository.get(applicationContext)
        val id = sessionId
        if (id <= 0L || !isRunning) {
            repo.setNotice("配置已保存，点击连接页开关即可按新配置启动")
            return
        }
        val epoch = epochSeq.incrementAndGet()
        val rc = ClashicNative.nativeReload(id, repo.prepareYamlBytes(), epoch)
        repo.trace("nativeReload 返回 rc=$rc", isError = rc != 0)
        if (rc != 0) {
            val status = runCatching { ClashicNative.nativeStatusJson(id) }.getOrDefault("")
            repo.setError("热重载失败 (rc=$rc): $status")
            repo.setNotice("热重载失败 (rc=$rc)")
        } else {
            repo.setError("")
            repo.setNotice("配置已热重载生效，正在刷新策略组…")
            repo.refreshWithBackoff()
        }
    }

    private fun stopVpn() {
        unregisterNetworkCallback()
        val repo = ClashicCoreRepository.get(applicationContext)
        repo.stopTelemetry()
        val id = sessionId
        if (id > 0L) {
            runCatching { ClashicNative.nativeStop(id, epochSeq.incrementAndGet(), 2000) }
        }
        try {
            tunPfd?.close()
        } catch (_: Throwable) {}
        tunPfd = null

        ClashicNative.protectCallback = null
        isRunning = false
        repo.setStartingState(false)
        repo.setRunningState(false)
        repo.setNotice("")
        runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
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
            runCatching { ClashicNative.nativeSetDnsServers(dns.joinToString(",")) }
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
                runCatching { ClashicNative.nativeSetDnsServers(dns.joinToString(",")) }
                if (sessionId > 0L) {
                    runCatching { ClashicNative.nativeOnNetworkChanged(sessionId) }
                }
            }
        }
        netCallback = cb
        runCatching { cm.registerNetworkCallback(req, cb) }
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
        val openPi = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stopIntent = Intent(this, ClashicVpnService::class.java).apply { action = ACTION_STOP }
        val stopPi = PendingIntent.getService(
            this, 1, stopIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("CLASHIC")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentIntent(openPi)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(Notification.Action.Builder(null, "停止", stopPi).build())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private fun updateNotification(text: String) {
        runCatching {
            val nm = getSystemService(NotificationManager::class.java)
            nm.notify(NOTIF_ID, buildNotification(text))
        }
    }

    override fun onDestroy() {
        epochSeq.incrementAndGet()
        worker.execute {
            stopVpn()
            val id = sessionId
            if (id > 0L) {
                runCatching { ClashicNative.nativeDestroy(id) }
                sessionId = -1L
            }
        }
        worker.shutdown()
        super.onDestroy()
    }
}
