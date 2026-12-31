package com.clashic.android

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.os.Debug
import android.system.Os
import android.system.OsConstants
import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.URL
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

data class ProxyNodeItem(val name: String, val type: String, val delayMs: Int?)

data class ProxyGroupItem(
    val name: String,
    val type: String,
    val now: String,
    val all: List<String>
)

data class ProfileItem(
    val id: String,
    val name: String,
    val type: String, // "url" or "local"
    val url: String = "",
    val updatedAt: Long = 0L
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
    private val profilesMetaFile = File(appCtx.filesDir, "profiles.json")
    private val profilesDir = File(appCtx.filesDir, "profiles").apply { mkdirs() }
    private val refreshExecutor = Executors.newSingleThreadExecutor()
    private val telemetryRunning = AtomicBoolean(false)
    @Volatile
    private var trafficThread: Thread? = null
    @Volatile
    private var metricsThread: Thread? = null
    @Volatile
    private var kernelMemoryThread: Thread? = null

    val appVersion: String = runCatching {
        appCtx.packageManager.getPackageInfo(appCtx.packageName, 0).versionName ?: "0.1.0-mvp"
    }.getOrDefault("0.1.0-mvp")

    val running = MutableStateFlow(false)
    val starting = MutableStateFlow(false)
    val coreVersion = MutableStateFlow("1.0.0")
    val kernelVersionInfo = MutableStateFlow(KernelVersionInfo())
    val raanaReport = MutableStateFlow(RaanaReportInfo())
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
    val profiles = MutableStateFlow<List<ProfileItem>>(emptyList())
    val activeProfileId = MutableStateFlow("")
    val groups = MutableStateFlow<List<ProxyGroupItem>>(emptyList())
    val nodeDelays = MutableStateFlow<Map<String, Int>>(emptyMap())
    val nodeTypes = MutableStateFlow<Map<String, String>>(emptyMap())
    val statusNotice = MutableStateFlow("")
    val diagSummary = MutableStateFlow("")
    val testGeneration = MutableStateFlow(0)
    private val traceLock = Any()
    private val traceBuffer = ArrayDeque<String>(40)
    private val traceFmt = SimpleDateFormat("HH:mm:ss.SSS", Locale.US)

    private val traceFile = File(appCtx.filesDir, "last_startup_trace.log")
    private val prevTraceFile = File(appCtx.filesDir, "prev_startup_trace.log")
    private val crashFile = File(appCtx.filesDir, "last_crash.log")
    private val nativeStageFile = File(appCtx.filesDir, "last_native_stage.log")

    val currentIp = MutableStateFlow("未连接")
    val upBps = MutableStateFlow(0L)
    val downBps = MutableStateFlow(0L)
    val privateDirtyBytes = MutableStateFlow(0L)
    val pssBytes = MutableStateFlow(0L)
    val memoryRssBytes = MutableStateFlow(0L)
    val kernelMemoryBytes = MutableStateFlow(0L)
    val kernelMemoryLimitBytes = MutableStateFlow(0L)
    val memorySource = MutableStateFlow("smaps_rollup")
    val startupTrace = MutableStateFlow<List<String>>(emptyList())
    val hasAbnormalExit = MutableStateFlow(false)
    val lastCrashText = MutableStateFlow("")
    val lastDiskTraceText = MutableStateFlow("")
    val lastNativeStageText = MutableStateFlow("")
    val exitReasonsText = MutableStateFlow("")

    init {
        loadOrMigrateProfiles()
        refreshLocalMetrics()
        loadCrashArtifacts()
        trace("Repo 初始化完成: config=${cfgFile.absolutePath} exists=${cfgFile.exists()} bytes=${if (cfgFile.exists()) cfgFile.length() else 0}")
    }

    fun beginNewStartupTrace() {
        synchronized(traceLock) {
            runCatching {
                if (traceFile.exists() && traceFile.length() > 0L) {
                    if (prevTraceFile.exists()) prevTraceFile.delete()
                    traceFile.copyTo(prevTraceFile, overwrite = true)
                    lastDiskTraceText.value = prevTraceFile.readText(Charsets.UTF_8)
                }
                FileOutputStream(traceFile, false).use { fos ->
                    fos.fd.sync()
                }
            }
        }
        trace("=== 新一轮 VPN 启动检查点 ===")
    }

    fun trace(msg: String, isError: Boolean = false) {
        val line = synchronized(traceLock) {
            val ts = traceFmt.format(Date())
            val entry = "$ts | $msg"
            if (traceBuffer.size >= 40) {
                traceBuffer.removeFirst()
            }
            traceBuffer.addLast(entry)
            startupTrace.value = traceBuffer.toList()
            runCatching {
                if (traceFile.exists() && traceFile.length() > 64 * 1024L) {
                    if (prevTraceFile.exists()) prevTraceFile.delete()
                    traceFile.copyTo(prevTraceFile, overwrite = true)
                    FileOutputStream(traceFile, false).use { fos -> fos.fd.sync() }
                }
                FileOutputStream(traceFile, true).use { fos ->
                    fos.write((entry + "\n").toByteArray(Charsets.UTF_8))
                    fos.flush()
                    fos.fd.sync()
                }
            }
            entry
        }
        if (isError) {
            Log.e("CLASHIC", line)
        } else {
            Log.i("CLASHIC", line)
        }
    }

    fun writeCrashLogSync(threadName: String, throwable: Throwable) {
        val content = buildString {
            val ts = SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US).format(Date())
            appendLine("Time: $ts")
            appendLine("Thread: $threadName")
            appendLine(Log.getStackTraceString(throwable))
        }
        runCatching {
            FileOutputStream(crashFile, false).use { fos ->
                fos.write(content.toByteArray(Charsets.UTF_8))
                fos.flush()
                fos.fd.sync()
            }
        }
    }

    fun loadCrashArtifacts() {
        val crash = runCatching {
            if (crashFile.exists() && crashFile.length() > 0L) crashFile.readText(Charsets.UTF_8).trim() else ""
        }.getOrDefault("")
        lastCrashText.value = crash

        val latestTrace = runCatching {
            when {
                traceFile.exists() && traceFile.length() > 0L -> traceFile.readText(Charsets.UTF_8).trim()
                prevTraceFile.exists() && prevTraceFile.length() > 0L -> prevTraceFile.readText(Charsets.UTF_8).trim()
                else -> ""
            }
        }.getOrDefault("")
        lastDiskTraceText.value = latestTrace

        val nativeStage = runCatching {
            if (nativeStageFile.exists() && nativeStageFile.length() > 0L) nativeStageFile.readText(Charsets.UTF_8).trim() else ""
        }.getOrDefault("")
        lastNativeStageText.value = nativeStage

        var abnormal = crash.isNotEmpty()
        val exitSb = StringBuilder()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching {
                val am = appCtx.getSystemService(ActivityManager::class.java)
                val reasons = am?.getHistoricalProcessExitReasons(appCtx.packageName, 0, 5).orEmpty()
                val fmt = SimpleDateFormat("MM-dd HH:mm:ss", Locale.US)
                reasons.forEachIndexed { idx, info ->
                    val rName = exitReasonName(info.reason)
                    val sigStr = if (info.reason == ApplicationExitInfo.REASON_CRASH_NATIVE) {
                        " (${posixSignalName(info.status)})"
                    } else ""
                    if (idx == 0 && (info.reason == ApplicationExitInfo.REASON_CRASH ||
                            info.reason == ApplicationExitInfo.REASON_CRASH_NATIVE ||
                            info.reason == ApplicationExitInfo.REASON_ANR ||
                            info.reason == ApplicationExitInfo.REASON_LOW_MEMORY ||
                            info.reason == ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE)
                    ) {
                        abnormal = true
                    }
                    exitSb.appendLine("#${idx + 1} ${fmt.format(Date(info.timestamp))} | $rName | status=${info.status}$sigStr | desc=${info.description.orEmpty()}")
                    runCatching {
                        info.traceInputStream?.use { ins ->
                            val buf = ByteArray(8192)
                            val n = ins.read(buf)
                            if (n > 0) {
                                exitSb.appendLine("  trace(前${n}B): ${String(buf, 0, n, Charsets.UTF_8).take(1200)}")
                            }
                        }
                    }
                }
            }.onFailure {
                exitSb.appendLine("读取 ApplicationExitInfo 失败: ${it.javaClass.simpleName}: ${it.message}")
            }
        } else {
            exitSb.appendLine("系统版本低于 Android 11，无 ApplicationExitInfo")
        }
        exitReasonsText.value = exitSb.toString().trim()
        hasAbnormalExit.value = abnormal
    }

    private fun exitReasonName(reason: Int): String = when (reason) {
        ApplicationExitInfo.REASON_ANR -> "ANR"
        ApplicationExitInfo.REASON_CRASH -> "CRASH"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "CRASH_NATIVE"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "DEPENDENCY_DIED"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "EXCESSIVE_RESOURCE_USAGE"
        ApplicationExitInfo.REASON_EXIT_SELF -> "EXIT_SELF"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "INITIALIZATION_FAILURE"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "LOW_MEMORY"
        ApplicationExitInfo.REASON_OTHER -> "OTHER"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "PERMISSION_CHANGE"
        ApplicationExitInfo.REASON_SIGNALED -> "SIGNALED"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "USER_REQUESTED"
        ApplicationExitInfo.REASON_USER_STOPPED -> "USER_STOPPED"
        else -> "UNKNOWN($reason)"
    }

    private fun posixSignalName(status: Int): String = when (status) {
        4 -> "SIGILL"
        6 -> "SIGABRT"
        7 -> "SIGBUS"
        8 -> "SIGFPE"
        9 -> "SIGKILL"
        11 -> "SIGSEGV"
        15 -> "SIGTERM"
        else -> "signal=$status"
    }

    fun getConfigFileInfo(): String {
        return "${cfgFile.absolutePath} (exists=${cfgFile.exists()}, bytes=${if (cfgFile.exists()) cfgFile.length() else 0})"
    }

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

    private fun profileFile(id: String): File = File(profilesDir, "$id.yaml")

    private fun writeFileAtomically(target: File, content: String) {
        target.parentFile?.mkdirs()
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeText(content, Charsets.UTF_8)
        if (!tmp.renameTo(target)) {
            target.writeText(content, Charsets.UTF_8)
            runCatching { tmp.delete() }
        }
    }

    private fun loadOrMigrateProfiles() {
        profilesDir.mkdirs()
        if (profilesMetaFile.exists()) {
            val loaded = runCatching {
                val root = JSONObject(profilesMetaFile.readText(Charsets.UTF_8))
                val actId = root.optString("activeId", "")
                val arr = root.optJSONArray("items") ?: JSONArray()
                val list = mutableListOf<ProfileItem>()
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString("id", "").trim()
                    if (id.isEmpty()) continue
                    list.add(
                        ProfileItem(
                            id = id,
                            name = o.optString("name", "未命名配置"),
                            type = o.optString("type", "local"),
                            url = o.optString("url", ""),
                            updatedAt = o.optLong("updatedAt", 0L)
                        )
                    )
                }
                Pair(actId, list)
            }.getOrNull()

            if (loaded != null && loaded.second.isNotEmpty()) {
                val list = loaded.second
                val validActive = list.firstOrNull { it.id == loaded.first }?.id ?: list.first().id
                profiles.value = list
                activeProfileId.value = validActive
                val pf = profileFile(validActive)
                if (pf.exists()) {
                    val yaml = String(stripBom(pf.readBytes()), Charsets.UTF_8)
                    configText.value = yaml
                    parseControllerMeta(yaml)
                }
                return
            }
        }

        // Smooth migration from legacy config.yaml (+ optional sub_url.txt)
        val initialYaml = loadConfig()
        val legacyUrl = loadSubUrl()
        val defaultId = "default"
        val item = ProfileItem(
            id = defaultId,
            name = "默认配置",
            type = if (legacyUrl.isNotEmpty()) "url" else "local",
            url = legacyUrl,
            updatedAt = if (cfgFile.exists()) cfgFile.lastModified() else System.currentTimeMillis()
        )
        runCatching { writeFileAtomically(profileFile(defaultId), ensureController(initialYaml)) }
        profiles.value = listOf(item)
        activeProfileId.value = defaultId
        persistProfilesMeta()
    }

    private fun persistProfilesMeta() {
        val arr = JSONArray()
        profiles.value.forEach { p ->
            arr.put(
                JSONObject()
                    .put("id", p.id)
                    .put("name", p.name)
                    .put("type", p.type)
                    .put("url", p.url)
                    .put("updatedAt", p.updatedAt)
            )
        }
        val root = JSONObject()
            .put("activeId", activeProfileId.value)
            .put("items", arr)
        writeFileAtomically(profilesMetaFile, root.toString())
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

    fun getDefaultYamlTemplate(): String = DEFAULT_YAML

    fun readProfileYaml(id: String): String {
        val f = profileFile(id)
        if (f.exists()) {
            return runCatching { String(stripBom(f.readBytes()), Charsets.UTF_8) }.getOrDefault(DEFAULT_YAML)
        }
        return if (id == activeProfileId.value) configText.value else DEFAULT_YAML
    }

    fun saveConfig(yaml: String): Boolean {
        return try {
            val clean = ensureController(yaml)
            writeFileAtomically(cfgFile, clean)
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

    fun saveProfile(
        id: String?,
        name: String,
        type: String,
        url: String,
        yaml: String,
        activate: Boolean
    ): Result<ProfileItem> {
        return try {
            val trimmedName = name.trim().ifEmpty {
                if (type == "url") "订阅配置" else "本地配置"
            }
            val cleanYaml = ensureController(yaml.ifBlank { DEFAULT_YAML })
            val now = System.currentTimeMillis()
            val targetId = id?.takeIf { it.isNotBlank() } ?: UUID.randomUUID().toString().replace("-", "").take(12)
            val item = ProfileItem(
                id = targetId,
                name = trimmedName,
                type = if (type == "url") "url" else "local",
                url = if (type == "url") url.trim() else "",
                updatedAt = now
            )

            writeFileAtomically(profileFile(targetId), cleanYaml)

            val currentList = profiles.value.toMutableList()
            val idx = currentList.indexOfFirst { it.id == targetId }
            if (idx >= 0) {
                currentList[idx] = item
            } else {
                currentList.add(item)
            }
            profiles.value = currentList

            val shouldActivate = activate || activeProfileId.value.isEmpty() || activeProfileId.value == targetId
            if (shouldActivate) {
                activeProfileId.value = targetId
                writeFileAtomically(cfgFile, cleanYaml)
                configText.value = cleanYaml
                if (item.url.isNotEmpty()) {
                    runCatching { subFile.writeText(item.url, Charsets.UTF_8) }
                    subUrl.value = item.url
                }
            }
            persistProfilesMeta()
            lastError.value = ""
            diagSummary.value = "配置「${item.name}」已保存 (${cleanYaml.toByteArray(Charsets.UTF_8).size} bytes)"
            Result.success(item)
        } catch (e: Throwable) {
            val msg = "保存配置失败: ${e.javaClass.simpleName}: ${e.message}"
            lastError.value = msg
            Result.failure(e)
        }
    }

    fun activateProfile(id: String): Result<ProfileItem> {
        val target = profiles.value.firstOrNull { it.id == id }
            ?: return Result.failure(IllegalArgumentException("配置不存在"))
        return try {
            val yaml = readProfileYaml(id)
            val clean = ensureController(yaml)
            writeFileAtomically(cfgFile, clean)
            activeProfileId.value = id
            configText.value = clean
            if (target.url.isNotEmpty()) {
                runCatching { subFile.writeText(target.url, Charsets.UTF_8) }
                subUrl.value = target.url
            }
            persistProfilesMeta()
            lastError.value = ""
            diagSummary.value = "当前激活配置：${target.name}"
            Result.success(target)
        } catch (e: Throwable) {
            val msg = "切换配置失败: ${e.javaClass.simpleName}: ${e.message}"
            lastError.value = msg
            Result.failure(e)
        }
    }

    fun deleteProfile(id: String): Result<Boolean> {
        val current = profiles.value
        if (current.size <= 1) {
            val msg = "至少保留一个配置文件，无法删除"
            lastError.value = msg
            return Result.failure(IllegalStateException(msg))
        }
        val target = current.firstOrNull { it.id == id }
            ?: return Result.failure(IllegalArgumentException("配置不存在"))
        return try {
            val remaining = current.filterNot { it.id == id }
            profiles.value = remaining
            runCatching { profileFile(id).delete() }
            val switchedActive = activeProfileId.value == id
            if (switchedActive) {
                val next = remaining.first()
                val nextYaml = ensureController(readProfileYaml(next.id))
                activeProfileId.value = next.id
                writeFileAtomically(cfgFile, nextYaml)
                configText.value = nextYaml
            }
            persistProfilesMeta()
            lastError.value = ""
            statusNotice.value = "已删除配置「${target.name}」"
            Result.success(switchedActive)
        } catch (e: Throwable) {
            val msg = "删除配置失败: ${e.javaClass.simpleName}: ${e.message}"
            lastError.value = msg
            Result.failure(e)
        }
    }

    suspend fun fetchSubscriptionText(url: String): Result<String> = withContext(Dispatchers.IO) {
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
            lastError.value = ""
            Result.success(text)
        } catch (e: Throwable) {
            lastError.value = "拉取订阅失败: ${e.javaClass.simpleName}: ${e.message}"
            Result.failure(e)
        }
    }

    suspend fun updateProfileSubscription(id: String): Result<Pair<Int, Boolean>> = withContext(Dispatchers.IO) {
        val target = profiles.value.firstOrNull { it.id == id }
            ?: return@withContext Result.failure(IllegalArgumentException("配置不存在"))
        if (target.url.isBlank()) {
            return@withContext Result.failure(IllegalStateException("该配置未绑定订阅链接"))
        }
        val fetched = fetchSubscriptionText(target.url)
        val text = fetched.getOrElse { return@withContext Result.failure(it) }
        val isActive = activeProfileId.value == id
        val saved = saveProfile(
            id = target.id,
            name = target.name,
            type = "url",
            url = target.url,
            yaml = text,
            activate = isActive
        )
        saved.fold(
            onSuccess = { Result.success(Pair(text.toByteArray(Charsets.UTF_8).size, isActive)) },
            onFailure = { Result.failure(it) }
        )
    }

    private fun apiUrl(path: String): String = "http://${controllerAddr.value}$path"

    fun refreshLocalMetrics() {
        var gotRollup = false
        runCatching {
            val f = File("/proc/self/smaps_rollup")
            if (f.exists() && f.canRead()) {
                var privateDirtyKb = 0L
                var pssKb = 0L
                var rssKb = 0L
                f.forEachLine { line ->
                    when {
                        line.startsWith("Private_Dirty:") ->
                            privateDirtyKb = line.substringAfter(":").trim().substringBefore(" ").toLongOrNull() ?: privateDirtyKb
                        line.startsWith("Pss:") ->
                            pssKb = line.substringAfter(":").trim().substringBefore(" ").toLongOrNull() ?: pssKb
                        line.startsWith("Rss:") ->
                            rssKb = line.substringAfter(":").trim().substringBefore(" ").toLongOrNull() ?: rssKb
                    }
                }
                if (privateDirtyKb > 0L || pssKb > 0L || rssKb > 0L) {
                    privateDirtyBytes.value = privateDirtyKb * 1024L
                    pssBytes.value = pssKb * 1024L
                    if (rssKb > 0L) memoryRssBytes.value = rssKb * 1024L
                    memorySource.value = "smaps_rollup"
                    gotRollup = true
                }
            }
        }
        if (!gotRollup) {
            runCatching {
                val mi = Debug.MemoryInfo()
                Debug.getMemoryInfo(mi)
                privateDirtyBytes.value = mi.totalPrivateDirty.toLong() * 1024L
                pssBytes.value = mi.totalPss.toLong() * 1024L
                memorySource.value = "Debug.MemoryInfo"
            }
        }
        if (memoryRssBytes.value <= 0L) {
            runCatching {
                val statm = File("/proc/self/statm").readText().trim().split(Regex("\\s+"))
                if (statm.size >= 2) {
                    val rssPages = statm[1].toLongOrNull() ?: 0L
                    val pageSize = runCatching { Os.sysconf(OsConstants._SC_PAGESIZE) }.getOrDefault(4096L)
                    if (rssPages > 0L && pageSize > 0L) {
                        memoryRssBytes.value = rssPages * pageSize
                    }
                }
            }
        }
        runCatching {
            val cm = appCtx.getSystemService(ConnectivityManager::class.java)
            val lp = cm?.activeNetwork?.let { cm.getLinkProperties(it) }
            val addr = lp?.linkAddresses
                ?.map { it.address }
                ?.firstOrNull { !it.isLoopbackAddress && it is Inet4Address }
                ?: lp?.linkAddresses?.map { it.address }?.firstOrNull { !it.isLoopbackAddress }
            currentIp.value = addr?.hostAddress ?: if (running.value) "已连接（未获取到接口 IP）" else "未连接"
        }
    }

    fun startTelemetry() {
        if (!telemetryRunning.compareAndSet(false, true)) return
        trafficThread = Thread {
            while (telemetryRunning.get()) {
                var conn: HttpURLConnection? = null
                try {
                    conn = (URL(apiUrl("/traffic")).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 2500
                        readTimeout = 5000
                        applyAuthHeader(this)
                    }
                    if (conn.responseCode in 200..299) {
                        conn.inputStream.bufferedReader().use { reader ->
                            var line: String?
                            while (telemetryRunning.get()) {
                                line = reader.readLine() ?: break
                                val trimmed = line!!.trim()
                                if (trimmed.isEmpty()) continue
                                runCatching {
                                    val o = JSONObject(trimmed)
                                    upBps.value = o.optLong("up", 0L).coerceAtLeast(0L)
                                    downBps.value = o.optLong("down", 0L).coerceAtLeast(0L)
                                }
                            }
                        }
                    }
                } catch (_: Throwable) {
                    // Retry silently while running; primary control plane errors surface via refreshAll.
                } finally {
                    runCatching { conn?.disconnect() }
                }
                if (telemetryRunning.get()) {
                    try {
                        Thread.sleep(1000L)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }
        }.apply {
            name = "clashic-traffic"
            isDaemon = true
            start()
        }

        kernelMemoryThread = Thread {
            while (telemetryRunning.get()) {
                var conn: HttpURLConnection? = null
                try {
                    conn = (URL(apiUrl("/memory")).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 2500
                        readTimeout = 5000
                        applyAuthHeader(this)
                    }
                    if (conn.responseCode in 200..299) {
                        conn.inputStream.bufferedReader().use { reader ->
                            var line: String?
                            while (telemetryRunning.get()) {
                                line = reader.readLine() ?: break
                                val trimmed = line!!.trim()
                                if (trimmed.isEmpty()) continue
                                runCatching {
                                    val o = JSONObject(trimmed)
                                    val inuse = o.optLong("inuse", 0L)
                                    if (inuse > 0L) {
                                        kernelMemoryBytes.value = inuse
                                    }
                                    val oslimit = o.optLong("oslimit", 0L)
                                    if (oslimit > 0L) {
                                        kernelMemoryLimitBytes.value = oslimit
                                    }
                                }
                            }
                        }
                    }
                } catch (_: Throwable) {
                    // Keep last known or fall back to privateDirty on UI.
                } finally {
                    runCatching { conn?.disconnect() }
                }
                if (telemetryRunning.get()) {
                    try {
                        Thread.sleep(1500L)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }
        }.apply {
            name = "clashic-kmem"
            isDaemon = true
            start()
        }

        metricsThread = Thread {
            while (telemetryRunning.get()) {
                refreshLocalMetrics()
                try {
                    Thread.sleep(2000L)
                } catch (_: InterruptedException) {
                    break
                }
            }
        }.apply {
            name = "clashic-metrics"
            isDaemon = true
            start()
        }
    }

    fun stopTelemetry() {
        telemetryRunning.set(false)
        trafficThread?.interrupt()
        kernelMemoryThread?.interrupt()
        metricsThread?.interrupt()
        trafficThread = null
        kernelMemoryThread = null
        metricsThread = null
        upBps.value = 0L
        downBps.value = 0L
        kernelMemoryBytes.value = 0L
        kernelMemoryLimitBytes.value = 0L
        refreshLocalMetrics()
    }

    fun refreshWithBackoff() {
        refreshExecutor.execute {
            val delaysMs = longArrayOf(200L, 500L, 1000L, 2000L)
            for (i in delaysMs.indices) {
                try {
                    Thread.sleep(delaysMs[i])
                } catch (_: InterruptedException) {
                    return@execute
                }
                val isLast = (i == delaysMs.lastIndex)
                val ok = refreshAllBlocking(reportErrors = isLast)
                if (ok && groups.value.isNotEmpty()) {
                    lastError.value = ""
                    setNotice("")
                    trace("控制面首次就绪 (${controllerAddr.value}): ${groups.value.size} 策略组")
                    return@execute
                }
                if (isLast) {
                    setNotice("控制面同步超时 (${controllerAddr.value})，请检查核心日志")
                    trace("控制面重试结束仍未就绪 (${controllerAddr.value}): ${diagSummary.value}", isError = !ok)
                }
            }
        }
    }

    fun refreshAll() {
        refreshExecutor.execute {
            refreshLocalMetrics()
            if (!ClashicVpnService.isRunning && ClashicVpnService.sessionId <= 0L) {
                return@execute
            }
            refreshAllBlocking(reportErrors = running.value)
        }
    }

    private fun parseVersionJson(body: String): KernelVersionInfo {
        val o = JSONObject(body)
        val comps = o.optJSONObject("components")
        val raanaTop = o.optString("raana", "")
        val snapVer = if (o.has("snapshot_schema_version") && !o.isNull("snapshot_schema_version")) {
            o.optInt("snapshot_schema_version", -1).takeIf { it >= 0 }
        } else null
        val xhttpCap = if (o.has("xhttp") && !o.isNull("xhttp")) {
            o.optBoolean("xhttp", false)
        } else null
        val verStr = o.optString("version", "2.0.0").ifBlank { "2.0.0" }
        val hostVerStr = o.optString("host_version", "").ifBlank { verStr }
        return KernelVersionInfo(
            version = verStr,
            hostVersion = hostVerStr,
            meta = o.optBoolean("meta", false),
            mutsumi = comps?.optString("mutsumi", "").orEmpty(),
            mortis = comps?.optString("mortis", "").orEmpty(),
            raanaPal = comps?.optString("raana_pal", "").orEmpty(),
            raanaClash = comps?.optString("raana_clash", "").orEmpty().ifBlank { raanaTop },
            raana = raanaTop,
            snapshotSchemaVersion = snapVer,
            xhttpSupported = xhttpCap
        )
    }

    private fun parseRaanaReportJson(body: String): RaanaReportInfo {
        val o = JSONObject(body)
        val skipped = mutableListOf<SkippedProxyEntry>()
        val skippedArr = o.optJSONArray("skipped_proxies")
        if (skippedArr != null) {
            for (i in 0 until skippedArr.length()) {
                val item = skippedArr.optJSONObject(i) ?: continue
                skipped.add(
                    SkippedProxyEntry(
                        index = item.optInt("index", i),
                        line = item.optInt("line", 0),
                        name = item.optString("name", ""),
                        type = item.optString("type", ""),
                        reason = item.optString("reason", "")
                    )
                )
            }
        }
        val pruned = mutableListOf<PrunedGroupEntry>()
        val prunedArr = o.optJSONArray("pruned_groups")
        if (prunedArr != null) {
            for (i in 0 until prunedArr.length()) {
                val item = prunedArr.optJSONObject(i) ?: continue
                pruned.add(
                    PrunedGroupEntry(
                        groupName = item.optString("group_name", ""),
                        removedProxies = item.optInt("removed_proxies", 0),
                        fallbackDirect = item.optBoolean("fallback_direct", false)
                    )
                )
            }
        }
        val warnings = mutableListOf<String>()
        val warnArr = o.optJSONArray("warnings")
        if (warnArr != null) {
            for (i in 0 until warnArr.length()) {
                val w = warnArr.optString(i, "")
                if (w.isNotBlank()) warnings.add(w)
            }
        }
        val diagObj = o.optJSONObject("diagnostic")
        return RaanaReportInfo(
            totalProxies = o.optInt("total_proxies", 0),
            acceptedProxies = o.optInt("accepted_proxies", 0),
            skippedProxies = skipped,
            prunedGroups = pruned,
            warnings = warnings,
            parseDurationUs = o.optLong("parse_duration_us", 0L),
            diagnosticJson = diagObj?.toString(2).orEmpty(),
            loaded = true
        )
    }

    private fun fetchVersionBlocking(): HttpResult {
        val verRes = httpGetDetailed("/version")
        if (verRes.body != null) {
            runCatching {
                val info = parseVersionJson(verRes.body)
                kernelVersionInfo.value = info
                coreVersion.value = info.version
            }.onFailure {
                diagSummary.value = "解析 /version 失败: ${it.message}"
            }
        }
        return verRes
    }

    private fun fetchRaanaReportBlocking() {
        val repRes = httpGetDetailed("/raana/report")
        if (repRes.body != null) {
            runCatching {
                raanaReport.value = parseRaanaReportJson(repRes.body)
            }
        }
    }

    fun refreshDiagnosticsApis() {
        refreshExecutor.execute {
            if (!ClashicVpnService.isRunning && ClashicVpnService.sessionId <= 0L) {
                return@execute
            }
            fetchVersionBlocking()
            fetchRaanaReportBlocking()
        }
    }

    fun buildRedactedDiagnosticBundle(nativeInitError: String = ""): String {
        val initErr = nativeInitError.ifBlank {
            runCatching { ClashicNative.nativeLastInitError() }.getOrDefault("")
        }
        val traceText = lastDiskTraceText.value.ifBlank {
            startupTrace.value.joinToString("\n")
        }
        return DiagnosticFormatter.formatBundle(
            appVersion = appVersion,
            buildTag = BuildConfig.CLASHIC_BUILD_TAG,
            running = running.value,
            sessionId = ClashicVpnService.sessionId,
            controllerAddr = controllerAddr.value,
            mixedPort = mixedPort.value,
            versionInfo = kernelVersionInfo.value,
            reportInfo = raanaReport.value,
            lastError = lastError.value,
            nativeInitError = initErr,
            lastNativeStage = lastNativeStageText.value,
            lastStartupTrace = traceText
        )
    }

    private fun refreshAllBlocking(reportErrors: Boolean): Boolean {
        if (!ClashicVpnService.isRunning && ClashicVpnService.sessionId <= 0L) {
            return false
        }
        val verRes = fetchVersionBlocking()
        if (verRes.body == null) {
            if (reportErrors) {
                val msg = "控制面连接失败 (${apiUrl("/version")}): ${verRes.error}"
                lastError.value = msg
                diagSummary.value = msg
                trace(msg, isError = true)
                return false
            } else {
                diagSummary.value = "等待控制面就绪 (${controllerAddr.value}): ${verRes.error}"
                return false
            }
        }
        // Silently fetch raana translation report without blocking primary control plane state
        fetchRaanaReportBlocking()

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

    private fun httpDeleteDetailed(path: String): HttpResult {
        val url = apiUrl(path)
        return try {
            val c = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "DELETE"
                connectTimeout = 2500
                readTimeout = 4000
                applyAuthHeader(this)
            }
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

    suspend fun testGroupDelay(
        groupName: String,
        url: String = "https://www.gstatic.com/generate_204",
        timeoutMs: Int = 5000
    ): Result<Map<String, Int>> = withContext(Dispatchers.IO) {
        val encName = URLEncoder.encode(groupName, "UTF-8").replace("+", "%20")
        val encUrl = URLEncoder.encode(url, "UTF-8")
        val res = httpGetDetailed("/group/$encName/delay?url=$encUrl&timeout=$timeoutMs")
        if (res.code !in 200..299 || res.body == null) {
            return@withContext Result.failure(IllegalStateException(res.error.ifBlank { "HTTP ${res.code}" }))
        }
        runCatching {
            val obj = JSONObject(res.body)
            val map = LinkedHashMap<String, Int>()
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val v = obj.optInt(k, -1)
                if (v > 0) map[k] = v
            }
            if (map.isNotEmpty()) {
                nodeDelays.value = nodeDelays.value + map
                testGeneration.value = testGeneration.value + 1
            }
            map.toMap()
        }
    }

    suspend fun fetchConnections(): Result<ConnectionsSnapshot> = withContext(Dispatchers.IO) {
        val res = httpGetDetailed("/connections")
        if (res.code !in 200..299 || res.body == null) {
            return@withContext Result.failure(IllegalStateException(res.error.ifBlank { "HTTP ${res.code}" }))
        }
        runCatching {
            val root = JSONObject(res.body)
            val list = mutableListOf<ConnectionItem>()
            val arr = root.optJSONArray("connections")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val md = o.optJSONObject("metadata")
                    val chains = mutableListOf<String>()
                    val cArr = o.optJSONArray("chains")
                    if (cArr != null) {
                        for (j in 0 until cArr.length()) {
                            chains.add(cArr.optString(j, ""))
                        }
                    }
                    list.add(
                        ConnectionItem(
                            id = o.optString("id", ""),
                            host = md?.optString("host", "").orEmpty(),
                            destinationIp = md?.optString("destinationIP", "").orEmpty(),
                            destinationPort = md?.optString("destinationPort", "").orEmpty(),
                            network = md?.optString("network", "").orEmpty(),
                            type = md?.optString("type", "").orEmpty(),
                            chains = chains,
                            rule = o.optString("rule", ""),
                            rulePayload = o.optString("rulePayload", ""),
                            upload = o.optLong("upload", 0L),
                            download = o.optLong("download", 0L),
                            start = o.optString("start", "")
                        )
                    )
                }
            }
            ConnectionsSnapshot(
                downloadTotal = root.optLong("downloadTotal", 0L),
                uploadTotal = root.optLong("uploadTotal", 0L),
                connections = list
            )
        }
    }

    suspend fun closeConnection(id: String): Result<Unit> = withContext(Dispatchers.IO) {
        val enc = URLEncoder.encode(id, "UTF-8").replace("+", "%20")
        val res = httpDeleteDetailed("/connections/$enc")
        if (res.code in 200..299) Result.success(Unit)
        else Result.failure(IllegalStateException(res.error.ifBlank { "HTTP ${res.code}" }))
    }

    suspend fun closeAllConnections(): Result<Unit> = withContext(Dispatchers.IO) {
        val res = httpDeleteDetailed("/connections")
        if (res.code in 200..299) Result.success(Unit)
        else Result.failure(IllegalStateException(res.error.ifBlank { "HTTP ${res.code}" }))
    }

    suspend fun fetchLogs(
        level: String = "info",
        maxLines: Int = 100,
        readTimeoutMs: Int = 1500
    ): Result<LogsSnapshot> = withContext(Dispatchers.IO) {
        val cappedLines = maxLines.coerceIn(1, 500)
        val encLevel = URLEncoder.encode(level, "UTF-8")
        var conn: HttpURLConnection? = null
        try {
            conn = (URL(apiUrl("/logs?level=$encLevel&format=structured")).openConnection() as HttpURLConnection).apply {
                connectTimeout = 2500
                readTimeout = readTimeoutMs.coerceIn(300, 10000)
                applyAuthHeader(this)
            }
            val code = conn.responseCode
            if (code !in 200..299) {
                val errBody = runCatching { conn.errorStream?.bufferedReader()?.use { it.readText() } }.getOrNull().orEmpty().take(160)
                return@withContext Result.failure(IllegalStateException("HTTP $code${if (errBody.isNotEmpty()) " $errBody" else ""}"))
            }
            val entries = mutableListOf<KernelLogEntry>()
            val deadline = System.currentTimeMillis() + readTimeoutMs.coerceIn(300, 10000)
            try {
                conn.inputStream.bufferedReader().use { reader ->
                    while (entries.size < cappedLines && System.currentTimeMillis() < deadline) {
                        val line = reader.readLine() ?: break
                        val trimmed = line.trim()
                        if (trimmed.isEmpty()) continue
                        runCatching {
                            val o = JSONObject(trimmed)
                            entries.add(
                                KernelLogEntry(
                                    level = o.optString("type", level),
                                    payload = o.optString("payload", ""),
                                    time = o.optString("time", "")
                                )
                            )
                        }
                    }
                }
            } catch (_: java.net.SocketTimeoutException) {
                // Empty or quiet window after HTTP 200 headers is valid.
            }
            Result.success(LogsSnapshot(entries = entries, windowOnly = true))
        } catch (e: Throwable) {
            Result.failure(e)
        } finally {
            runCatching { conn?.disconnect() }
        }
    }

    suspend fun matchRule(
        host: String,
        dstIp: String = "",
        dstPort: Int = 443,
        network: String = "tcp"
    ): Result<RuleMatchResult> = withContext(Dispatchers.IO) {
        val h = host.trim()
        val ip = dstIp.trim()
        val net = network.trim().lowercase()
        if (h.isEmpty() && ip.isEmpty()) {
            return@withContext Result.failure(IllegalArgumentException("host 或 dst_ip 至少填一个"))
        }
        if (net != "tcp" && net != "udp") {
            return@withContext Result.failure(IllegalArgumentException("network 仅支持 tcp 或 udp"))
        }
        if (dstPort !in 0..65535) {
            return@withContext Result.failure(IllegalArgumentException("dst_port 须在 0..65535"))
        }
        val body = JSONObject().apply {
            if (h.isNotEmpty()) put("host", h)
            if (ip.isNotEmpty()) put("dst_ip", ip)
            put("dst_port", dstPort)
            put("network", net)
        }.toString()
        val res = httpRequestDetailed("POST", "/rules/match", body)
        if (res.code !in 200..299 || res.body == null) {
            return@withContext Result.failure(IllegalStateException(res.error.ifBlank { "HTTP ${res.code}" }))
        }
        runCatching {
            val o = JSONObject(res.body)
            val chain = mutableListOf<String>()
            val cArr = o.optJSONArray("chain")
            if (cArr != null) {
                for (i in 0 until cArr.length()) {
                    chain.add(cArr.optString(i, ""))
                }
            }
            RuleMatchResult(
                mode = o.optString("mode", ""),
                matched = o.optBoolean("matched", false),
                ruleType = o.optString("rule_type", ""),
                rulePayload = o.optString("rule_payload", ""),
                adapter = o.optString("adapter", ""),
                chain = chain
            )
        }
    }

    suspend fun updateGeoDatabases(): Result<Unit> = withContext(Dispatchers.IO) {
        val res = httpRequestDetailed("POST", "/configs/geo", "{}")
        if (res.code in 200..299) {
            Result.success(Unit)
        } else {
            Result.failure(IllegalStateException(res.error.ifBlank { "HTTP ${res.code}" }))
        }
    }
}

data class ConnectionItem(
    val id: String,
    val host: String,
    val destinationIp: String,
    val destinationPort: String,
    val network: String,
    val type: String,
    val chains: List<String>,
    val rule: String,
    val rulePayload: String,
    val upload: Long,
    val download: Long,
    val start: String
)

data class ConnectionsSnapshot(
    val downloadTotal: Long,
    val uploadTotal: Long,
    val connections: List<ConnectionItem>
)

data class KernelLogEntry(
    val level: String,
    val payload: String,
    val time: String
)

data class LogsSnapshot(
    val entries: List<KernelLogEntry>,
    val windowOnly: Boolean
)

data class RuleMatchResult(
    val mode: String,
    val matched: Boolean,
    val ruleType: String,
    val rulePayload: String,
    val adapter: String,
    val chain: List<String>
)
