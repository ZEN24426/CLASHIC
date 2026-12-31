package com.clashic.android

data class KernelVersionInfo(
    val version: String = "",
    val hostVersion: String = "",
    val meta: Boolean = false,
    val mutsumi: String = "",
    val mortis: String = "",
    val raanaPal: String = "",
    val raanaClash: String = "",
    val raana: String = "",
    val snapshotSchemaVersion: Int? = null,
    val xhttpSupported: Boolean? = null
) {
    val isLoaded: Boolean get() = version.isNotBlank() || hostVersion.isNotBlank()
}

data class SkippedProxyEntry(
    val index: Int,
    val line: Int,
    val name: String,
    val type: String,
    val reason: String
)

data class PrunedGroupEntry(
    val groupName: String,
    val removedProxies: Int,
    val fallbackDirect: Boolean
)

data class RaanaReportInfo(
    val totalProxies: Int = 0,
    val acceptedProxies: Int = 0,
    val skippedProxies: List<SkippedProxyEntry> = emptyList(),
    val prunedGroups: List<PrunedGroupEntry> = emptyList(),
    val warnings: List<String> = emptyList(),
    val parseDurationUs: Long = 0L,
    val diagnosticJson: String = "",
    val loaded: Boolean = false
) {
    val hasIssues: Boolean
        get() = skippedProxies.isNotEmpty() || prunedGroups.isNotEmpty() || warnings.isNotEmpty()
}

/**
 * Pure Kotlin diagnostic formatter and local light redactor.
 * Masks UUIDs, secret key/value fields, sensitive custom headers, WS/xhttp path random segments,
 * host/SNI/server domains, and public IPv4/IPv6 addresses while keeping protocols, ports,
 * line numbers, build tags, Chinese/Emoji UTF-8 text intact.
 */
object DiagnosticFormatter {

    private val UUID_REGEX = Regex(
        "(?i)\\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\b"
    )

    private val SECRET_KEYS = setOf(
        "uuid", "password", "pass", "psk", "token", "secret", "auth", "auth-str",
        "private-key", "public-key", "short-id", "shortid", "key", "encryption",
        "authorization", "proxy-authorization", "cookie", "set-cookie",
        "x-api-key", "x-auth-token", "x-token", "x-access-token", "api-key", "x-secret"
    )

    private val BENIGN_HEADERS = setOf(
        "user-agent", "accept", "accept-language", "accept-encoding",
        "content-type", "cache-control", "pragma"
    )

    private val HOST_KEYS = setOf(
        "server", "servername", "sni", "host", "peer"
    )

    private val PATH_KEYS = setOf(
        "path", "service-name", "servicename"
    )

    private val KV_LINE_REGEX = Regex(
        "^([\\s\"'-]*)([A-Za-z][A-Za-z0-9_-]*)([\"']?\\s*[:=]\\s*)([^\\r\\n]*)$"
    )

    private val BEARER_REGEX = Regex(
        "(?i)\\b(bearer)\\s+[A-Za-z0-9._\\-~+/=]{6,}"
    )

    private val IPV4_REGEX = Regex(
        "\\b(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})\\.(\\d{1,3})\\b"
    )

    private val IPV6_REGEX = Regex(
        "(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{1,4}:){2,7}[0-9A-Fa-f]{0,4}(?![0-9A-Fa-f:])"
    )

    private val DOMAIN_IN_KEY_REGEX = Regex(
        "^(?:\"|')?([A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)+)(?:\"|')?(.*)$"
    )

    private val LONG_HEX_OR_B64_REGEX = Regex(
        "^[A-Za-z0-9+/_=-]{12,}$"
    )

    fun redact(input: String): String {
        if (input.isEmpty()) return ""
        val lines = input.split("\n")
        val sb = StringBuilder(input.length)
        var headersIndent = -1
        for (idx in lines.indices) {
            if (idx > 0) sb.append('\n')
            val line = lines[idx]
            val trimmed = line.trim()
            val indent = leadingWhitespace(line)
            if (headersIndent >= 0 && trimmed.isNotEmpty() && !trimmed.startsWith("#") && indent <= headersIndent) {
                headersIndent = -1
            }
            val inHeadersBlock = headersIndent >= 0 && trimmed.isNotEmpty() && !trimmed.startsWith("#") && indent > headersIndent
            sb.append(redactGlobals(redactLineKv(line, inHeadersBlock)))
            val lt = trimmed.lowercase()
            if (lt == "headers:" || lt.startsWith("headers: #")) {
                headersIndent = indent
            }
        }
        return sb.toString()
    }

    private fun leadingWhitespace(line: String): Int {
        var n = 0
        while (n < line.length && (line[n] == ' ' || line[n] == '\t')) n++
        return n
    }

    private fun redactLineKv(line: String, inHeadersBlock: Boolean): String {
        val m = KV_LINE_REGEX.matchEntire(line) ?: return line
        val prefix = m.groupValues[1]
        val key = m.groupValues[2]
        val sep = m.groupValues[3]
        val rest = m.groupValues[4]
        val lk = key.lowercase()

        // Split trailing comma/brace/comment while keeping structure intact
        val valueTrimmed = rest.trim()
        val trailing = when {
            valueTrimmed.endsWith(",") -> ","
            else -> ""
        }
        val coreVal = valueTrimmed.removeSuffix(",").trim()
        val unquoted = coreVal.trim('"', '\'')

        val isSecret = lk in SECRET_KEYS || (inHeadersBlock && lk !in BENIGN_HEADERS)
        if (isSecret) {
            return if (unquoted.isEmpty() || unquoted == "null" || unquoted == "true" || unquoted == "false") {
                line
            } else {
                "$prefix$key$sep<redacted>$trailing"
            }
        }
        if (lk in HOST_KEYS) {
            if (unquoted.isEmpty() || unquoted == "localhost" || unquoted == "127.0.0.1" || unquoted == "::1") {
                return line
            }
            val dm = DOMAIN_IN_KEY_REGEX.matchEntire(coreVal)
            if (dm != null) {
                return "$prefix$key$sep<redacted-host>${dm.groupValues[2]}"
            }
            if (IPV4_REGEX.matches(unquoted) && !isPrivateOrLoopbackIpv4(unquoted)) {
                return "$prefix$key$sep<redacted-ip>$trailing"
            }
            return "$prefix$key$sep<redacted-host>$trailing"
        }
        if (lk in PATH_KEYS && unquoted.startsWith("/")) {
            val redactedPath = redactPath(unquoted)
            val quote = if (coreVal.startsWith("\"") && coreVal.endsWith("\"")) "\"" else if (coreVal.startsWith("'") && coreVal.endsWith("'")) "'" else ""
            return "$prefix$key$sep$quote$redactedPath$quote$trailing"
        }
        return line
    }

    private fun redactPath(path: String): String {
        val parts = path.split("/")
        return parts.joinToString("/") { seg ->
            when {
                seg.isEmpty() -> ""
                UUID_REGEX.matches(seg) -> "<redacted-id>"
                LONG_HEX_OR_B64_REGEX.matches(seg) && seg.any { it.isDigit() } -> "<redacted-seg>"
                else -> seg
            }
        }
    }

    private fun redactGlobals(text: String): String {
        var out = UUID_REGEX.replace(text, "<redacted-uuid>")
        out = BEARER_REGEX.replace(out) { mr -> "${mr.groupValues[1]} <redacted>" }
        out = IPV4_REGEX.replace(out) { mr ->
            val a = mr.groupValues[1].toIntOrNull() ?: return@replace mr.value
            val b = mr.groupValues[2].toIntOrNull() ?: return@replace mr.value
            val c = mr.groupValues[3].toIntOrNull() ?: return@replace mr.value
            val d = mr.groupValues[4].toIntOrNull() ?: return@replace mr.value
            if (a > 255 || b > 255 || c > 255 || d > 255) return@replace mr.value
            if (isPrivateOrLoopbackIpv4(a, b)) mr.value else "<redacted-ip>"
        }
        out = IPV6_REGEX.replace(out) { mr ->
            val v = mr.value.lowercase()
            if (v == "::1" || v.startsWith("fe80:") || v.startsWith("fc") || v.startsWith("fd") || v.startsWith("::ffff:127.")) {
                mr.value
            } else {
                // Avoid corrupting timestamps like 12:34:56 or plain word:word:word
                val hasHexAlphaOrDoubleColon = v.contains("::") || v.any { it in 'a'..'f' }
                val colonCount = v.count { it == ':' }
                if (hasHexAlphaOrDoubleColon && colonCount >= 2) "<redacted-ip6>" else mr.value
            }
        }
        return out
    }

    private fun isPrivateOrLoopbackIpv4(ip: String): Boolean {
        val parts = ip.split(".")
        if (parts.size != 4) return false
        val a = parts[0].toIntOrNull() ?: return false
        val b = parts[1].toIntOrNull() ?: return false
        return isPrivateOrLoopbackIpv4(a, b)
    }

    private fun isPrivateOrLoopbackIpv4(a: Int, b: Int): Boolean =
        a == 127 || a == 10 || a == 0 ||
            (a == 172 && b in 16..31) ||
            (a == 192 && b == 168) ||
            (a == 169 && b == 254)

    fun formatBundle(
        appVersion: String,
        buildTag: String,
        running: Boolean,
        sessionId: Long,
        controllerAddr: String,
        mixedPort: Int,
        versionInfo: KernelVersionInfo,
        reportInfo: RaanaReportInfo,
        lastError: String,
        nativeInitError: String,
        lastNativeStage: String,
        lastStartupTrace: String,
        maxTraceLines: Int = 25
    ): String = buildString {
        appendLine("=== CLASHIC Redacted Diagnostic ===")
        appendLine("app_version: $appVersion")
        appendLine("build_tag: $buildTag")
        appendLine("vpn_running: $running (sessionId=$sessionId)")
        appendLine("controller: $controllerAddr | mixed_port: $mixedPort")
        if (versionInfo.isLoaded) {
            val hostVer = versionInfo.hostVersion.ifBlank { versionInfo.version }
            appendLine("kernel_version: ${versionInfo.version} (host_version=$hostVer, meta=${versionInfo.meta})")
            appendLine(
                "components: mutsumi=${versionInfo.mutsumi.ifEmpty { "-" }} " +
                    "mortis=${versionInfo.mortis.ifEmpty { "-" }} " +
                    "raana_pal=${versionInfo.raanaPal.ifEmpty { "-" }} " +
                    "raana_clash=${versionInfo.raanaClash.ifEmpty { versionInfo.raana.ifEmpty { "-" } }}"
            )
            val snap = versionInfo.snapshotSchemaVersion?.toString() ?: "-"
            val xhttp = versionInfo.xhttpSupported?.toString() ?: "-"
            appendLine("capabilities: snapshot_schema_version=$snap xhttp=$xhttp")
        } else {
            appendLine("kernel_version: 内核未运行")
        }

        if (reportInfo.loaded && reportInfo.diagnosticJson.isNotBlank()) {
            appendLine("")
            appendLine("--- raana_diagnostic (GET /raana/report) ---")
            appendLine(redact(reportInfo.diagnosticJson.trim()))
        } else {
            appendLine("")
            appendLine("--- local_fallback (kernel API unavailable) ---")
            if (lastError.isNotBlank()) {
                appendLine("last_error: ${redact(lastError.trim())}")
            }
            if (nativeInitError.isNotBlank()) {
                appendLine("native_init_error: ${redact(nativeInitError.trim())}")
            }
            if (lastNativeStage.isNotBlank()) {
                val tailStage = lastNativeStage.trim().lines().takeLast(20).joinToString("\n")
                appendLine("[last_native_stage.log]")
                appendLine(redact(tailStage))
            }
            if (lastStartupTrace.isNotBlank()) {
                val tailTrace = lastStartupTrace.trim().lines().takeLast(maxTraceLines).joinToString("\n")
                appendLine("[last_startup_trace.log]")
                appendLine(redact(tailTrace))
            }
            if (lastError.isBlank() && nativeInitError.isBlank() && lastNativeStage.isBlank() && lastStartupTrace.isBlank()) {
                appendLine("无报错或启动轨迹记录")
            }
        }
    }.trim()
}
