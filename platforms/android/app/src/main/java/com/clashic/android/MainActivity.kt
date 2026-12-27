package com.clashic.android

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import com.clashic.android.ui.ClashicApp
import com.clashic.android.ui.ClashicTheme

class MainActivity : ComponentActivity() {

    private val vpnPermLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        val repo = ClashicCoreRepository.get(applicationContext)
        if (res.resultCode == RESULT_OK) {
            sendVpnAction(ClashicVpnService.ACTION_START)
        } else {
            repo.setError("VPN 权限被拒绝，无法建立连接")
        }
    }

    private val notifPermLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (!granted) {
            ClashicCoreRepository.get(applicationContext)
                .setNotice("通知权限未授予（不影响 VPN 运行，仅隐藏状态栏提示）")
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        val repo = ClashicCoreRepository.get(applicationContext)
        setContent {
            ClashicTheme {
                ClashicApp(
                    repo = repo,
                    onToggleVpn = { enable ->
                        if (enable) {
                            maybeRequestNotificationPermission()
                            val prep = VpnService.prepare(this)
                            if (prep != null) {
                                vpnPermLauncher.launch(prep)
                            } else {
                                sendVpnAction(ClashicVpnService.ACTION_START)
                            }
                        } else {
                            sendVpnAction(ClashicVpnService.ACTION_STOP)
                        }
                    },
                    onReloadCore = {
                        if (ClashicVpnService.isRunning && ClashicVpnService.sessionId > 0L) {
                            sendVpnAction(ClashicVpnService.ACTION_RELOAD)
                            "已发送热重载指令，正在等待内核响应…"
                        } else {
                            val msg = "配置已保存，点击连接页开关即可按新配置启动"
                            repo.setNotice(msg)
                            msg
                        }
                    }
                )
            }
        }
    }

    private fun maybeRequestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33) {
            val perm = Manifest.permission.POST_NOTIFICATIONS
            if (ContextCompat.checkSelfPermission(this, perm) != PackageManager.PERMISSION_GRANTED) {
                notifPermLauncher.launch(perm)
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
            repo.setError("发送服务指令失败 ($action): ${e.javaClass.simpleName}: ${e.message}")
        }
    }
}
