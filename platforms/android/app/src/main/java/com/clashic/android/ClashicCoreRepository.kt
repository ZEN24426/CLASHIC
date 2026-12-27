package com.clashic.android

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.concurrent.Executors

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

        private const val DEFAULT_CONTROLLER = "127.0.0.1:19090"

        private val DEFAULT_YAML = """
            mixed-port: 17890
            allow-lan: false
            mode: rule
            log-level: info
            ipv6: true
            external-controller: $DEFAULT_CONTROLLER
            rules:
              - MATCH,DIRECT
        """.trimIndent() + "\n"
    }

    private val cfgFile = File(appCtx.filesDir, "config.yaml")
    private val subFile = File(appCtx.filesDir, "sub_url.txt")
    private val refreshExecutor = Executors.newSingleThreadExecutor()

    val running = MutableStateFlow(false)
    val starting = MutableStateFlow(false)
    val coreVersion = MutableStateFlow("mutsumi 1.0.0")
    val mixedPort = MutableStateFlow(17890)
    val controllerAddr = MutableStateFlow(DEFAULT_CONTROLLER)
    val controllerSecret = MutableStateFlow("")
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
    val diagSummary = MutableStateFlow("")
    val testGeneration = MutableStateFlow(0)

    fun setRunningState(on: Boolean) {
        running.value = on
        if (on) starting.value = false
    }

    fun setStartingState(on: Boolean) {
        starting.value = on
    }

    fun setError(msg: String) {
        lastError.value = msg
    }

    fun setNotice(msg: String) {
        statusNotice.value = msg
    }

    private fun stripBom(bytes: ByteArray): ByteArray =
        if (bytes.size >= 3 && bytes[0] == 0xEF.toByte() && bytes[1] == 0xBB.toByte() && bytes[2] == 0xBF.toByte()) {
            bytes.copyOfRange(3, bytes.size)
        } else bytes

    private fun unquoteYamlScalar(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.length >= 2) {
            if ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
                (trimmed.startsWith('\'') && trimmed.endsWith('\''))
            ) {
                return trimmed.substring(1, trimmed.length - 1).trim()
            }
        }
        return trimmed
    }

    private fun isLoopbackController(addr: String): Boolean {
        val host = when {
            addr.startsWith("[") -> addr.substringAfter("[").substringBefore("]")
            addr.contains(":") -> addr.substringBeforeLast(":")
            else -> addr
        }.trim().lowercase()
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    private fun loadConfig(): String {
        if (!cfgFile.exists()) {
            runCatching { cfgFile.writeText(DEFAULT_YAML, Charsets.UTF_8) }
        }
        val raw = runCatching { String(stripBom(cfgFile.readBytes()), Charsets.UTF_8) }.getOrDefault(DEFAULT_YAML)
        return raw.also { parseControllerMeta(it) }
    }

    private fun loadSubUrl(): String =
        if (subFile.exists()) runCatching { subFile.readText(Charsets.UTF_8).trim() }.getOrDefault("") else ""

    private fun parseControllerMeta(yaml: String) {
        Regex("(?m)^mixed-port\\s*:\\s*(\\d+)").find(yaml)?.groupValues?.get(1)?.toIntOrNull()?.let {
            if (it in 1..65535) mixedPort.value = it
        }
        val rawSecret = Regex("(?m)^secret\\s*:\\s*([^\\r\\n#]+)").find(yaml)?.groupValues?.get(1) ?: ""
        controllerSecret.value = unquoteYamlScalar(rawSecret)

        val rawCtrl = Regex("(?m)^external-controller\\s*:\\s*([^\\r\\n#]+)").find(yaml)?.groupValues?.get(1) ?: ""
        val parsedCtrl = unquoteYamlScalar(rawCtrl)
        controllerAddr.value = if (parsedCtrl.isNotEmpty() && (isLoopbackController(parsedCtrl) || controllerSecret.value.isNotEmpty())) {
            parsedCtrl
        } else {
            DEFAULT_CONTROLLER
        }
    }

    private fun ensureController(raw: String): String {
        var text = String(stripBom(raw.toByteArray(Charsets.UTF_8)), Charsets.UTF_8)
        val rawSecret = Regex("(?m)^secret\\s*:\\s*([^\\r\\n#]+)").find(text)?.groupValues?.get(1) ?: ""
        val secret = unquoteYamlScalar(rawSecret)
        val ctrlRegex = Regex("(?m)^external-controller\\s*:\\s*([^\\r\\n#]*)")
        val match = ctrlRegex.find(text)

        if (match == null) {
            text = text.trimEnd() + "\nexternal-controller: $DEFAULT_CONTROLLER\n"
        } else {
            val currentCtrl = unquoteYamlScalar(match.groupValues[1])
            val needsRewrite = currentCtrl.isEmpty() || (!isLoopbackController(currentCtrl) && secret.isEmpty())
            if (needsRewrite) {
                text = text.replaceRange(match.range, "external-controller: $DEFAULT_CONTROLLER")
            }
        }
        parseControllerMeta(text)
        return text
    }

    fun prepareYamlBytes(): ByteArray = ensureController(loadConfig()).toByteArray(Charsets.UTF_8)

    fun saveConfig(yaml: String): Boolean {
        return try {
            val clean = ensureController(yaml)
            val tmp = File(appCtx.filesDir, "config.yaml.tmp")
            tmp.writeText(clean, Charsets.UTF_8)
            val renamed = tmp.renameTo(cfgFile)
            if (!renamed) {
                cfgFile.writeText(clean, Charsets.UTF_8)
                runCatching { tmp.delete() }
            }
            configText.value = clean
            lastError.value = ""
            diagSummary.value = "配置已写入 ${cfgFile.name} (${clean.toByteArray(Charsets.UTF_8).size} bytes)"
            true
        } catch (e: Throwable) {
            val msg = "保存失败: ${e.javaClass.simpleName}: ${e.message}"
            lastError.value = msg
            diagSummary.value = msg
            false
        }
    }

    suspend fun fetchSubscription(url: String): Result<Int> = withContext(Dispatchers.IO) {
        val trimmed = url.trim()
        if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) {
            val err = IllegalArgumentException("仅支持 http/https 订阅链接")
            lastError.value = err.message ?: "订阅链接无效"
            return@withContext Result.failure(err)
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
                val err = IllegalStateException("订阅请求失败: HTTP $code")
                lastError.value = err.message ?: "HTTP $code"
                return@withContext Result.failure(err)
            }
            val body = stripBom(conn.inputStream.readBytes())
            if (body.isEmpty() || body.size > 16 * 1024 * 1024) {
                val err = IllegalStateException("订阅内容为空或超过 16MB")
                lastError.value = err.message ?: "订阅无效"
                return@withContext Result.failure(err)
            }
            val text = String(body, Charsets.UTF_8)
            val head = text.trimStart().lowercase()
            if (head.startsWith("<!doctype") || head.startsWith("<html")) {
                val err = IllegalStateException("响应为 HTML 报错页，已保护原有配置")
                lastError.value = err.message ?: "HTML 报错页"
                return@withContext Result.failure(err)
            }
            if (!saveConfig(text)) {
                return@withContext Result.failure(IllegalStateException(lastError.value.ifEmpty { "保存订阅配置失败" }))
            }
            subFile.writeText(trimmed, Charsets.UTF_8)
            subUrl.value = trimmed
            Result.success(body.size)
        } catch (e: Throwable) {
            lastError.value = "拉取订阅失败: ${e.javaClass.simpleName}: ${e.message}"
            Result.failure(e)
        }
    }

    private fun apiUrl(path: String): String = "http://${controllerAddr.value}$path"

    fun refreshWithBackoff() {
        refreshExecutor.execute {
            val delaysMs = longArrayOf(200L, 500L, 1000L, 2000L)
            for (i in delaysMs.indices) {
                try {
                    Thread.sleep(delaysMs[i])
                } catch (_: InterruptedException) {
                    return@execute
                }
                val ok = refreshAllBlocking(reportErrors = (i == delaysMs.lastIndex))
                if (ok && groups.value.isNotEmpty()) {
                    lastError.value = ""
                    return@execute
                }
            }
        }
    }

    fun refreshAll() {
        refreshExecutor.execute {
            refreshAllBlocking(reportErrors = running.value)
        }
    }

    private fun refreshAllBlocking(reportErrors: Boolean): Boolean {
        val verRes = httpGetDetailed("/version")
        if (verRes.body != null) {
            runCatching {
                val o = JSONObject(verRes.body)
                coreVersion.value = "mutsumi ${o.optString("version", "1.0.0")}"
            }.onFailure {
                diagSummary.value = "解析 /version 失败: ${it.message}"
            }
        } else if (reportErrors) {
            val msg = "控制面连接失败 (${apiUrl("/version")}): ${verRes.error}"
            lastError.value = msg
            diagSummary.value = msg
            return false
        } else {
            diagSummary.value = "等待控制面就绪 (${controllerAddr.value}): ${verRes.error}"
            return false
        }

        val cfgRes = httpGetDetailed("/configs")
        if (cfgRes.body != null) {
            runCatching {
                val o = JSONObject(cfgRes.body)
                mode.value = o.optString("mode", mode.value)
                logLevel.value = o.optString("log-level", logLevel.value)
                allowLan.value = o.optBoolean("allow-lan", allowLan.value)
                ipv6.value = o.optBoolean("ipv6", ipv6.value)
                val mp = o.optInt("mixed-port", mixedPort.value)
                if (mp in 1..65535) mixedPort.value = mp
            }
        }

        val pxRes = httpGetDetailed("/proxies")
        if (pxRes.body == null) {
            if (reportErrors) {
                val msg = "拉取策略组失败 (${apiUrl("/proxies")}): ${pxRes.error}"
                lastError.value = msg
                diagSummary.value = msg
            }
            return false
        }

        return try {
            val root = JSONObject(pxRes.body).optJSONObject("proxies") ?: JSONObject()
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
            diagSummary.value = "控制面正常 (${controllerAddr.value}) · ${groups.value.size} 策略组 / ${tMap.size} 项"
            true
        } catch (e: Throwable) {
            val msg = "解析 /proxies 失败: ${e.javaClass.simpleName}: ${e.message}"
            if (reportErrors) lastError.value = msg
            diagSummary.value = msg
            false
        }
    }

    suspend fun selectProxy(group: String, proxy: String): Boolean = withContext(Dispatchers.IO) {
        val enc = URLEncoder.encode(group, "UTF-8").replace("+", "%20")
        val body = JSONObject().put("name", proxy).toString()
        val res = httpRequestDetailed("PUT", "/proxies/$enc", body)
        if (res.code in 200..299) {
            lastError.value = ""
            refreshAll()
            true
        } else {
            lastError.value = "切换节点失败: ${res.error}"
            false
        }
    }

    suspend fun testDelay(proxy: String): Int? = withContext(Dispatchers.IO) {
        val enc = URLEncoder.encode(proxy, "UTF-8").replace("+", "%20")
        val res = httpGetDetailed("/proxies/$enc/delay?timeout=5000&url=https://www.gstatic.com/generate_204")
        if (res.body == null) {
            diagSummary.value = "测速失败 ($proxy): ${res.error}"
            return@withContext null
        }
        val delay = runCatching { JSONObject(res.body).optInt("delay", -1) }.getOrNull()?.takeIf { it > 0 }
        if (delay != null) {
            nodeDelays.value = nodeDelays.value + (proxy to delay)
            testGeneration.value = testGeneration.value + 1
        }
        delay
    }

    suspend fun patchConfig(patch: JSONObject): String = withContext(Dispatchers.IO) {
        val res = httpRequestDetailed("PATCH", "/configs", patch.toString())
        when {
            res.code in 200..299 -> {
                refreshAll()
                statusNotice.value = "已应用设置"
                "OK"
            }
            res.code == 403 -> {
                statusNotice.value = "该字段在嵌入模式下受保护，请修改 YAML 后重载"
                "403"
            }
            else -> {
                val msg = "更新设置失败: ${res.error}"
                statusNotice.value = msg
                lastError.value = msg
                "ERR:${res.code}"
            }
        }
    }

    private data class HttpResult(val code: Int, val body: String?, val error: String)

    private fun applyAuthHeader(conn: HttpURLConnection) {
        val secret = controllerSecret.value
        if (secret.isNotEmpty()) {
            conn.setRequestProperty("Authorization", "Bearer $secret")
        }
    }

    private fun httpGetDetailed(path: String): HttpResult {
        val url = apiUrl(path)
        return try {
            val c = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 2500
                readTimeout = 4000
                applyAuthHeader(this)
            }
            val code = c.responseCode
            if (code in 200..299) {
                HttpResult(code, c.inputStream.bufferedReader().use { it.readText() }, "")
            } else {
                val errBody = runCatching { c.errorStream?.bufferedReader()?.use { it.readText() } }.getOrNull().orEmpty().take(160)
                HttpResult(code, null, "HTTP $code${if (errBody.isNotEmpty()) " $errBody" else ""}")
            }
        } catch (e: Throwable) {
            HttpResult(-1, null, "${e.javaClass.simpleName}: ${e.message}")
        }
    }

    private fun httpRequestDetailed(method: String, path: String, body: String): HttpResult {
        val url = apiUrl(path)
        return try {
            val c = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                doOutput = true
                connectTimeout = 2500
                readTimeout = 4000
                setRequestProperty("Content-Type", "application/json")
                applyAuthHeader(this)
            }
            c.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = c.responseCode
            if (code in 200..299) {
                HttpResult(code, runCatching { c.inputStream.bufferedReader().use { it.readText() } }.getOrNull(), "")
            } else {
                val errBody = runCatching { c.errorStream?.bufferedReader()?.use { it.readText() } }.getOrNull().orEmpty().take(160)
                HttpResult(code, null, "HTTP $code${if (errBody.isNotEmpty()) " $errBody" else ""}")
            }
        } catch (e: Throwable) {
            HttpResult(-1, null, "${e.javaClass.simpleName}: ${e.message}")
        }
    }
}
