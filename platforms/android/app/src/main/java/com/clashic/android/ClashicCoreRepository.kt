package com.clashic.android

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

data class ProxyNodeItem(val name: String, val type: String, val delayMs: Int?)

data class ProxyGroupItem(
    val name: String,
    val type: String,
    val now: String,
    val all: List<String>
)

class ClashicCoreRepository private constructor(private val appCtx: Context) {

    companion object {
        @Volatile
        private var instance: ClashicCoreRepository? = null

        fun get(ctx: Context): ClashicCoreRepository =
            instance ?: synchronized(this) {
                instance ?: ClashicCoreRepository(ctx.applicationContext).also { instance = it }
            }

        private val DEFAULT_YAML = """
            mixed-port: 17890
            allow-lan: false
            mode: rule
            log-level: info
            ipv6: true
            external-controller: 127.0.0.1:19090
            rules:
              - MATCH,DIRECT
        """.trimIndent() + "\n"
    }

    private val cfgFile = File(appCtx.filesDir, "config.yaml")
    private val subFile = File(appCtx.filesDir, "sub_url.txt")

    val running = MutableStateFlow(false)
    val coreVersion = MutableStateFlow("mutsumi 1.0.0")
    val mixedPort = MutableStateFlow(17890)
    val controllerAddr = MutableStateFlow("127.0.0.1:19090")
    val mode = MutableStateFlow("rule")
    val logLevel = MutableStateFlow("info")
    val allowLan = MutableStateFlow(false)
    val ipv6 = MutableStateFlow(true)
    val lastError = MutableStateFlow("")
    val configText = MutableStateFlow(loadConfig())
    val subUrl = MutableStateFlow(loadSubUrl())
    val groups = MutableStateFlow<List<ProxyGroupItem>>(emptyList())
    val nodeDelays = MutableStateFlow<Map<String, Int>>(emptyMap())
    val nodeTypes = MutableStateFlow<Map<String, String>>(emptyMap())
    val statusNotice = MutableStateFlow("")
    val testGeneration = MutableStateFlow(0)

    fun setRunningState(on: Boolean) { running.value = on }
    fun setError(msg: String) { lastError.value = msg }

    private fun stripBom(bytes: ByteArray): ByteArray =
        if (bytes.size >= 3 && bytes[0] == 0xEF.toByte() && bytes[1] == 0xBB.toByte() && bytes[2] == 0xBF.toByte()) {
            bytes.copyOfRange(3, bytes.size)
        } else bytes

    private fun loadConfig(): String {
        if (!cfgFile.exists()) {
            cfgFile.writeText(DEFAULT_YAML, Charsets.UTF_8)
        }
        return String(stripBom(cfgFile.readBytes()), Charsets.UTF_8).also { parsePorts(it) }
    }

    private fun loadSubUrl(): String = if (subFile.exists()) subFile.readText(Charsets.UTF_8).trim() else ""

    private fun ensureController(raw: String): String {
        var text = String(stripBom(raw.toByteArray(Charsets.UTF_8)), Charsets.UTF_8)
        if (!Regex("(?m)^external-controller\\s*:").containsMatchIn(text)) {
            text = text.trimEnd() + "\nexternal-controller: 127.0.0.1:19090\n"
        }
        parsePorts(text)
        return text
    }

    private fun parsePorts(yaml: String) {
        Regex("(?m)^mixed-port\\s*:\\s*(\\d+)").find(yaml)?.groupValues?.get(1)?.toIntOrNull()?.let {
            if (it in 1..65535) mixedPort.value = it
        }
        Regex("(?m)^external-controller\\s*:\\s*['\"]?([^'\"\\r\\n]+)").find(yaml)?.groupValues?.get(1)?.trim()?.let {
            if (it.isNotEmpty()) controllerAddr.value = it
        }
    }

    fun prepareYamlBytes(): ByteArray = ensureController(loadConfig()).toByteArray(Charsets.UTF_8)

    fun saveConfig(yaml: String): Boolean {
        return try {
            val clean = ensureController(yaml)
            val tmp = File(appCtx.filesDir, "config.yaml.tmp")
            tmp.writeText(clean, Charsets.UTF_8)
            tmp.renameTo(cfgFile)
            configText.value = clean
            lastError.value = ""
            true
        } catch (e: Throwable) {
            lastError.value = "保存失败: ${e.message}"
            false
        }
    }

    suspend fun fetchSubscription(url: String): Result<Int> = withContext(Dispatchers.IO) {
        val trimmed = url.trim()
        if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) {
            return@withContext Result.failure(IllegalArgumentException("仅支持 http/https 订阅链接"))
        }
        try {
            val conn = (URL(trimmed).openConnection() as HttpURLConnection).apply {
                connectTimeout = 15000
                readTimeout = 15000
                instanceFollowRedirects = true
                setRequestProperty("User-Agent", "clash.meta")
            }
            val code = conn.responseCode
            if (code !in 200..299) {
                return@withContext Result.failure(IllegalStateException("HTTP $code"))
            }
            val body = stripBom(conn.inputStream.readBytes())
            if (body.isEmpty() || body.size > 16 * 1024 * 1024) {
                return@withContext Result.failure(IllegalStateException("订阅内容为空或超过 16MB"))
            }
            val text = String(body, Charsets.UTF_8)
            val head = text.trimStart().lowercase()
            if (head.startsWith("<!doctype") || head.startsWith("<html")) {
                return@withContext Result.failure(IllegalStateException("响应为 HTML 报错页，已保护原有配置"))
            }
            saveConfig(text)
            subFile.writeText(trimmed, Charsets.UTF_8)
            subUrl.value = trimmed
            Result.success(body.size)
        } catch (e: Throwable) {
            Result.failure(e)
        }
    }

    private fun apiUrl(path: String): String = "http://${controllerAddr.value}$path"

    fun refreshAll() {
        // lightweight fire-and-forget via background thread
        Thread {
            try {
                val verJson = httpGet("/version")
                if (verJson != null) {
                    val o = JSONObject(verJson)
                    coreVersion.value = "mutsumi ${o.optString("version", "1.0.0")}"
                }
                val cfgJson = httpGet("/configs")
                if (cfgJson != null) {
                    val o = JSONObject(cfgJson)
                    mode.value = o.optString("mode", mode.value)
                    logLevel.value = o.optString("log-level", logLevel.value)
                    allowLan.value = o.optBoolean("allow-lan", allowLan.value)
                    ipv6.value = o.optBoolean("ipv6", ipv6.value)
                    val mp = o.optInt("mixed-port", mixedPort.value)
                    if (mp in 1..65535) mixedPort.value = mp
                }
                val pxJson = httpGet("/proxies")
                if (pxJson != null) {
                    val root = JSONObject(pxJson).optJSONObject("proxies") ?: JSONObject()
                    val gList = mutableListOf<ProxyGroupItem>()
                    val tMap = mutableMapOf<String, String>()
                    val keys = root.keys()
                    while (keys.hasNext()) {
                        val k = keys.next()
                        val item = root.optJSONObject(k) ?: continue
                        tMap[k] = item.optString("type", "")
                        val allArr = item.optJSONArray("all")
                        if (allArr != null && allArr.length() > 0) {
                            val members = (0 until allArr.length()).map { allArr.optString(it) }
                            gList.add(ProxyGroupItem(k, item.optString("type", "Selector"), item.optString("now", ""), members))
                        }
                    }
                    nodeTypes.value = tMap
                    groups.value = gList.sortedBy { it.name }
                }
            } catch (_: Throwable) {}
        }.start()
    }

    suspend fun selectProxy(group: String, proxy: String): Boolean = withContext(Dispatchers.IO) {
        val enc = URLEncoder.encode(group, "UTF-8").replace("+", "%20")
        val body = JSONObject().put("name", proxy).toString()
        val code = httpRequest("PUT", "/proxies/$enc", body)
        if (code in 200..299) {
            refreshAll()
            true
        } else false
    }

    suspend fun testDelay(proxy: String): Int? = withContext(Dispatchers.IO) {
        val enc = URLEncoder.encode(proxy, "UTF-8").replace("+", "%20")
        val res = httpGet("/proxies/$enc/delay?timeout=5000&url=https://www.gstatic.com/generate_204")
        val delay = res?.let { runCatching { JSONObject(it).optInt("delay", -1) }.getOrNull() }?.takeIf { it > 0 }
        if (delay != null) {
            nodeDelays.value = nodeDelays.value + (proxy to delay)
            testGeneration.value = testGeneration.value + 1
        }
        delay
    }

    suspend fun patchConfig(patch: JSONObject): String = withContext(Dispatchers.IO) {
        val code = httpRequest("PATCH", "/configs", patch.toString())
        when {
            code in 200..299 -> {
                refreshAll()
                statusNotice.value = "已应用设置"
                "OK"
            }
            code == 405 -> {
                statusNotice.value = "当前内核处于 embedMode（405 只读），请修改 YAML 后重载"
                "405"
            }
            else -> {
                statusNotice.value = "更新设置失败 (HTTP $code)"
                "ERR:$code"
            }
        }
    }

    private fun httpGet(path: String): String? = runCatching {
        val c = (URL(apiUrl(path)).openConnection() as HttpURLConnection).apply {
            connectTimeout = 2500
            readTimeout = 4000
        }
        if (c.responseCode in 200..299) c.inputStream.bufferedReader().use { it.readText() } else null
    }.getOrNull()

    private fun httpRequest(method: String, path: String, body: String): Int = runCatching {
        val c = (URL(apiUrl(path)).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            doOutput = true
            connectTimeout = 2500
            readTimeout = 4000
            setRequestProperty("Content-Type", "application/json")
        }
        c.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
        c.responseCode
    }.getOrDefault(-1)
}
