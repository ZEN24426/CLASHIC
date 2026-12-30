package com.clashic.android

import android.util.Log
import java.util.concurrent.CopyOnWriteArrayList

object ClashicNative {
    @Volatile
    var protectCallback: ((Int) -> Boolean)? = null

    private val recentLogs = CopyOnWriteArrayList<String>()

    init {
        System.loadLibrary("clashic_jni")
    }

    @JvmStatic
    fun onProtectFd(fd: Int): Boolean {
        val cb = protectCallback ?: return true
        return try {
            cb(fd)
        } catch (e: Throwable) {
            Log.w("CLASHIC", "protect_fd error: ${e.message}")
            false
        }
    }

    @JvmStatic
    fun onCoreLog(level: Int, msg: String) {
        if (recentLogs.size >= 80) {
            recentLogs.removeAt(0)
        }
        recentLogs.add("[$level] $msg")
    }

    fun getRecentLogs(): List<String> = recentLogs.toList()

    external fun nativeSetNativeLibDir(dir: String)
    external fun nativeLastInitError(): String
    external fun nativeCreate(homeDir: String, lenient: Boolean): Long
    external fun nativeStart(id: Long, yaml: ByteArray, epoch: Long): Int
    external fun nativeReload(id: Long, yaml: ByteArray, epoch: Long): Int
    external fun nativeStop(id: Long, epoch: Long, timeoutMs: Int): Int
    external fun nativeDestroy(id: Long)
    external fun nativeAttachTunFd(id: Long, fd: Int, mtu: Int, epoch: Long): Int
    external fun nativeOnNetworkChanged(id: Long): Int
    external fun nativeSetDnsServers(csv: String): Int
    external fun nativeStatusJson(id: Long): String
}
