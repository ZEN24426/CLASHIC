package com.clashic.android

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.mutableStateOf
import androidx.core.content.ContextCompat
import com.clashic.android.ui.ClashicApp
import com.clashic.android.ui.ClashicTheme
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : ComponentActivity() {

    companion object {
        private val crashHandlerInstalled = AtomicBoolean(false)
    }

    private val notifGrantedState = mutableStateOf(true)
    @Volatile
    private var pendingStart = false

    private val vpnPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        pendingStart = false
        val repo = ClashicCoreRepository.get(applicationContext)
        repo.trace("vpnPermissionLauncher 回调: resultCode=${res.resultCode} (OK=${Activity.RESULT_OK})")
        if (res.resultCode == Activity.RESULT_OK) {
            repo.setError("")
            startVpnService()
        } else {
            repo.setStartingState(false)
            repo.setRunningState(false)
            repo.setError("未授予系统 VPN 权限，已取消连接")
        }
    }

    private val notifPermLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        notifGrantedState.value = granted
        val repo = ClashicCoreRepository.get(applicationContext)
        repo.trace("POST_NOTIFICATIONS 回调: granted=$granted")
        if (granted) {
            repo.setNotice("通知权限已授予")
        } else {
            repo.setNotice("通知权限未授予（不影响 VPN 运行，仅隐藏状态栏提示）")
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        val repo = ClashicCoreRepository.get(applicationContext)
        if (crashHandlerInstalled.compareAndSet(false, true)) {
            val prevHandler = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
                repo.trace("UNCAUGHT EXCEPTION on ${thread.name}: ${throwable.javaClass.simpleName}: ${throwable.message}", isError = true)
                repo.writeCrashLogSync(thread.name, throwable)
                prevHandler?.uncaughtException(thread, throwable)
            }
        }
        refreshNotificationPermissionState()
        val libDir = applicationInfo.nativeLibraryDir ?: ""
        runCatching { ClashicNative.nativeSetNativeLibDir(libDir) }
            .onSuccess { repo.trace("MainActivity.onCreate: nativeLibraryDir=$libDir") }
            .onFailure { repo.trace("nativeSetNativeLibDir 异常: ${it.javaClass.simpleName}: ${it.message}", isError = true) }
        setContent {
            ClashicTheme {
                ClashicApp(
                    repo = repo,
                    notifPermissionGranted = notifGrantedState.value,
                    onRequestNotifPermission = { requestNotificationPermission() },
                    onToggleVpn = { enable ->
                        repo.trace("点击连接总开关: enable=$enable running=${ClashicVpnService.isRunning} pendingStart=$pendingStart sessionId=${ClashicVpnService.sessionId}")
                        if (enable) {
                            requestStartVpn()
                        } else {
                            pendingStart = false
                            sendVpnAction(ClashicVpnService.ACTION_STOP)
                        }
                    },
                    onReloadCore = {
                        if (ClashicVpnService.isRunning && ClashicVpnService.sessionId > 0L) {
                            sendVpnAction(ClashicVpnService.ACTION_RELOAD)
                            "已发送热重载指令，正在等待内核响应…"
                        } else {
                            val msg = "已切换/保存配置，启动连接后生效"
                            repo.setNotice(msg)
                            msg
                        }
                    }
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        refreshNotificationPermissionState()
    }

    override fun onDestroy() {
        pendingStart = false
        super.onDestroy()
    }

    private fun refreshNotificationPermissionState() {
        notifGrantedState.value = if (Build.VERSION.SDK_INT >= 33) {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    /**
     * Single entry point for starting VPN with debounce guard.
     * Strictly requests VpnService.prepare() alone so system/HyperOS never swallows the dialog.
     */
    private fun requestStartVpn() {
        val repo = ClashicCoreRepository.get(applicationContext)
        if (pendingStart || ClashicVpnService.isRunning) {
            repo.trace("requestStartVpn 跳过: pendingStart=$pendingStart isRunning=${ClashicVpnService.isRunning}")
            return
        }
        val prepareIntent = try {
            VpnService.prepare(this)
        } catch (e: Throwable) {
            repo.setStartingState(false)
            val msg = "VpnService.prepare 异常: ${e.javaClass.simpleName}: ${e.message}"
            repo.trace(msg, isError = true)
            repo.setError(msg)
            return
        }
        if (prepareIntent != null) {
            pendingStart = true
            repo.setStartingState(true)
            repo.setError("")
            repo.trace("VpnService.prepare 返回 Intent [拉起系统授权框]")
            try {
                vpnPermissionLauncher.launch(prepareIntent)
            } catch (e: Throwable) {
                pendingStart = false
                repo.setStartingState(false)
                val msg = "拉起系统 VPN 授权失败: ${e.javaClass.simpleName}: ${e.message}"
                repo.trace(msg, isError = true)
                repo.setError(msg)
            }
        } else {
            repo.trace("VpnService.prepare 返回 null [已授权]")
            startVpnService()
        }
    }

    private fun startVpnService() {
        sendVpnAction(ClashicVpnService.ACTION_START)
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33) {
            val perm = Manifest.permission.POST_NOTIFICATIONS
            if (ContextCompat.checkSelfPermission(this, perm) != PackageManager.PERMISSION_GRANTED) {
                notifPermLauncher.launch(perm)
            } else {
                notifGrantedState.value = true
            }
        }
    }

    private fun sendVpnAction(action: String) {
        val repo = ClashicCoreRepository.get(applicationContext)
        val intent = Intent(this, ClashicVpnService::class.java).apply { this.action = action }
        try {
            if (action == ClashicVpnService.ACTION_START) {
                ContextCompat.startForegroundService(this, intent)
                repo.trace("startForegroundService($action) 调用成功")
            } else {
                startService(intent)
                repo.trace("startService($action) 调用成功")
            }
        } catch (e: Throwable) {
            pendingStart = false
            repo.setStartingState(false)
            val msg = "发送服务指令失败 ($action): ${e.javaClass.simpleName}: ${e.message}"
            repo.trace(msg, isError = true)
            repo.setError(msg)
        }
    }
}
