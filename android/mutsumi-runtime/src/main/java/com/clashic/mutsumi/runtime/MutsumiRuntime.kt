package com.clashic.mutsumi.runtime

enum class RuntimeMode(val value: String) {
    EMBEDDED("embedded"),
    EXTERNAL_PROXY("external_proxy"),
    DIRECT("direct")
}

object MutsumiErrorCode {
    const val E_OK: Long = 0
    const val E_INVALID_STATE: Long = 1001
    const val E_INVALID_CONFIG: Long = 1002
    const val E_PORT_IN_USE: Long = 1003
    const val E_LOOP_DETECTED: Long = 1004
    const val E_START_FAILED: Long = 1005
    const val E_INTERNAL: Long = 1099
}

data class MutsumiErrorInfo(val code: Long, val message: String)

data class MutsumiStatus(
    val id: Long,
    val state: String,
    val lifecycle: String,
    val code: Long,
    val message: String,
    val epoch: Long,
    val mixedPort: Long,
    val controller: String,
    val tunFd: Int,
    val tunMtu: Int,
    val lastError: String
)

class MutsumiRuntime(var mode: RuntimeMode = RuntimeMode.EMBEDDED) {
    private var sessionId: Long = -1
    var lastError: MutsumiErrorInfo = MutsumiErrorInfo(MutsumiErrorCode.E_OK, "")
        private set

    val session: Long
        get() = sessionId

    fun create(homeDir: String = "", lowMemory: Boolean = false, lenientMode: Boolean = false): Long {
        if (sessionId > 0) return sessionId
        val id = nativeCreateSession(homeDir, lowMemory, lenientMode)
        if (id <= 0) {
            lastError = MutsumiErrorInfo(MutsumiErrorCode.E_INTERNAL, "failed to create native session")
            return -1
        }
        sessionId = id
        return id
    }

    private fun ensureSession(): Boolean {
        return sessionId > 0 || create() > 0
    }

    fun startFlat(flatJson: String, epoch: Long = 1): Int {
        if (!ensureSession()) return -1
        return refreshError(nativeStart(sessionId, flatJson, epoch))
    }

    fun startYaml(yaml: String, epoch: Long = 1): Int {
        if (!ensureSession()) return -1
        return refreshError(nativeStart(sessionId, yaml, epoch))
    }

    fun reloadFlat(flatJson: String, epoch: Long): Int {
        if (!ensureSession()) return -1
        return refreshError(nativeReload(sessionId, flatJson, epoch))
    }

    fun reloadYaml(yaml: String, epoch: Long): Int {
        if (!ensureSession()) return -1
        return refreshError(nativeReload(sessionId, yaml, epoch))
    }

    fun stop(epoch: Long, timeoutMs: Int = 2000): Int {
        if (!ensureSession()) return -1
        return refreshError(nativeStop(sessionId, epoch, timeoutMs))
    }

    fun attachTunFd(fd: Int, mtu: Int, epoch: Long): Int {
        if (!ensureSession()) return -1
        return refreshError(nativeAttachTunFd(sessionId, fd, mtu, epoch))
    }

    fun onNetworkChanged(): Int {
        if (!ensureSession()) return -1
        return refreshError(nativeOnNetworkChanged(sessionId))
    }

    fun setDnsServers(csv: String): Int {
        return refreshError(nativeSetDnsServers(csv))
    }

    fun statusJson(): String {
        if (sessionId <= 0) {
            return "{\"state\":\"idle\",\"lifecycle\":\"STOPPED\",\"code\":0,\"message\":\"\"}"
        }
        return nativeStatusJson(sessionId)
    }

    fun shrinkMemory(): Long {
        return nativeShrinkMemory()
    }

    fun onBackground(): Long {
        return shrinkMemory()
    }

    fun destroy() {
        if (sessionId > 0) {
            nativeDestroy(sessionId)
            sessionId = -1
        }
        lastError = MutsumiErrorInfo(MutsumiErrorCode.E_OK, "")
    }

    private fun refreshError(rc: Int): Int {
        if (rc == 0) {
            lastError = MutsumiErrorInfo(MutsumiErrorCode.E_OK, "")
            return 0
        }
        val text = statusJson()
        val codeMatch = Regex("\"code\":(\\d+)").find(text)
        val msgMatch = Regex("\"message\":\"([^\"]*)\"").find(text)
        val code = codeMatch?.groupValues?.getOrNull(1)?.toLongOrNull() ?: MutsumiErrorCode.E_INTERNAL
        val message = msgMatch?.groupValues?.getOrNull(1) ?: "native call failed"
        lastError = MutsumiErrorInfo(code, message)
        return rc
    }

    private external fun nativeCreateSession(homeDir: String, lowMemory: Boolean, lenientMode: Boolean): Long
    private external fun nativeStart(id: Long, configText: String, epoch: Long): Int
    private external fun nativeReload(id: Long, configText: String, epoch: Long): Int
    private external fun nativeStop(id: Long, epoch: Long, timeoutMs: Int): Int
    private external fun nativeDestroy(id: Long)
    private external fun nativeAttachTunFd(id: Long, fd: Int, mtu: Int, epoch: Long): Int
    private external fun nativeOnNetworkChanged(id: Long): Int
    private external fun nativeStatusJson(id: Long): String
    private external fun nativeSetDnsServers(csv: String): Int
    private external fun nativeShrinkMemory(): Long

    companion object {
        init {
            System.loadLibrary("mutsumi_runtime")
        }
    }
}
