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

class MainActivity : ComponentActivity() {

    private val notifGrantedState = mutableStateOf(true)
    @Volatile
    private var pendingStart = false

    private val vpnPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        pendingStart = false
        val repo = ClashicCoreRepository.get(applicationContext)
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
        if (granted) {
            repo.setNotice("通知权限已授予")
        } else {
            repo.setNotice("通知权限未授予（不影响 VPN 运行，仅隐藏状态栏提示）")
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        refreshNotificationPermissionState()
        val repo = ClashicCoreRepository.get(applicationContext)
        setContent {
            ClashicTheme {
                ClashicApp(
                    repo = repo,
                    notifPermissionGranted = notifGrantedState.value,
                    onRequestNotifPermission = { requestNotificationPermission() },
                    onToggleVpn = { enable ->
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
        if (pendingStart || ClashicVpnService.isRunning) return
        val repo = ClashicCoreRepository.get(applicationContext)
        val prepareIntent = VpnService.prepare(this)
        if (prepareIntent != null) {
            pendingStart = true
            repo.setStartingState(true)
            repo.setError("")
            try {
                vpnPermissionLauncher.launch(prepareIntent)
            } catch (e: Throwable) {
                pendingStart = false
                repo.setStartingState(false)
                repo.setError("拉起系统 VPN 授权失败: ${e.javaClass.simpleName}: ${e.message}")
            }
        } else {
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
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (e: Throwable) {
            pendingStart = false
            repo.setStartingState(false)
            repo.setError("发送服务指令失败 ($action): ${e.javaClass.simpleName}: ${e.message}")
        }
    }
}
