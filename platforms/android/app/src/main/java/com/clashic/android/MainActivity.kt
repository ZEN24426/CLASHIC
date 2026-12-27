package com.clashic.android

import android.content.Intent
import android.net.VpnService
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import com.clashic.android.ui.ClashicApp
import com.clashic.android.ui.ClashicTheme

class MainActivity : ComponentActivity() {

    private val vpnPermLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { res ->
        if (res.resultCode == RESULT_OK) {
            sendVpnAction(ClashicVpnService.ACTION_START)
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
                        sendVpnAction(ClashicVpnService.ACTION_RELOAD)
                    }
                )
            }
        }
    }

    private fun sendVpnAction(action: String) {
        val intent = Intent(this, ClashicVpnService::class.java).apply { this.action = action }
        if (action == ClashicVpnService.ACTION_START) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }
}
