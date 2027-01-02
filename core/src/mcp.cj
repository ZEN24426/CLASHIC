package clashiccore

// CLASHIC core 的 stdio MCP 子命令（工单 C-31b）：
//   clashic-core mcp [--controller <url>] [--secret <token>] [--allow-reload]
// 形态：stdin 逐行吃 JSON-RPC 2.0（MCP 2024-11-05），对**仅回环**的 external-controller 发
// REST，出帧前全量脱敏。三条不变式：
//   1. stdout 只允许合法单行 JSON-RPC 帧（mutsumi_log 直写 stdout ⇒ 进门即 SILENT；本文件不使用任何标准输出直打助手）；
//   2. controller 必须是字面回环 IP 或字面 localhost，绝不做 DNS（防 rebinding）；
//   3. 28 个敏感键 + 内嵌 UUID/公网 IP + 配置 secret 字面量，一律不回显。

import std.collection.{ArrayList, HashMap}
import std.env
import std.net.{IPAddress, IPSocketAddress, SocketTimeoutException, TcpSocket}
import std.time.DateTime
import std.convert.*

import mutsumi_base.common.netip
import mutsumi_base.common.url
import mutsumi_base.common.utils
import mutsumi_schema.common.json
import mortis_ctl.config
import mutsumi_log.log
import raana_clash

// ============================ 段 0：常量 ============================

let mcpProtocolVersion = "2024-11-05"
let mcpServerName = "clashic-core-mcp"
let mcpMaxBodyBytes: Int64 = 2 * 1024 * 1024
let mcpMaxHeadBytes: Int64 = 64 * 1024
let mcpMaxConfigBytes: Int64 = 4 * 1024 * 1024
let mcpMaxLineBytes: Int64 = 8 * 1024
let mcpRedacted = "[REDACTED]"
let mcpDefaultController = "http://127.0.0.1:9090"
let mcpDefaultTimeoutMs: Int64 = 5000
let mcpConnectTimeoutMs: Int64 = 3000
let mcpDefaultDelayUrl = "https://www.gstatic.com/generate_204"
let mcpHexBytes: Array<Byte> = "0123456789ABCDEF".toArray()
let mcpUnreserved: Array<Byte> =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".toArray()
let mcpProxyFields: Array<String> = ["type", "udp", "now", "extra", "delay", "history"]
let mcpDiagnoseDefaultHost = "www.gstatic.com"
let mcpDiagnoseMemoryWarnBytes: Int64 = 512 * 1024 * 1024
let mcpDiagnoseConnWarn: Int64 = 1000
let mcpDiagnoseMaxGroups: Int64 = 100

// 工单 C-31b 的 28 键（= raana diagnostics 的 23 键 + authentication / certificate /
// auth-str / client-fingerprint / fingerprint），大小写不敏感，命中即整值替换。
let mcpSecretKeys: Array<String> = [
    "password", "uuid", "public-key", "short-id", "token", "private-key", "psk",
    "auth", "secret", "obfs-password", "protocol-param", "obfs-param",
    "private-key-passphrase", "authorization", "proxy-authorization", "cookie",
    "set-cookie", "x-api-key", "x-auth-token", "x-token", "x-access-token",
    "api-key", "x-secret", "authentication", "certificate", "auth-str",
    "client-fingerprint", "fingerprint"
]

// ============================ 段 1：诊断输出与参数解析 ============================

func mcpIsSpace(b: Byte): Bool {
    return b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
}

func mcpTrimStr(s: String): String {
    let bytes = s.toArray()
    var start: Int64 = 0
    var end: Int64 = bytes.size
    while (start < end && mcpIsSpace(bytes[start])) {
        start += 1
    }
    while (end > start && mcpIsSpace(bytes[end - 1])) {
        end -= 1
    }
    if (start == 0 && end == bytes.size) {
        return s
    }
    return String.fromUtf8(bytes[start..end])
}

func mcpNowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

func mcpErr(msg: String): Unit {
    env.getStdErr().writeln(msg)
    env.getStdErr().flush()
}

// 出帧唯一通道：单行 + '\n' + 立即 flush。
func mcpWriteFrame(line: String): Unit {
    let out = env.getStdOut()
    out.write(mcpTrimStr(line))
    out.writeln("")
    out.flush()
}

public class McpOptions {
    public let controller: String
    public let secret: String
    public let allowReload: Bool
    public init(controller!: String, secret!: String, allowReload!: Bool) {
        this.controller = controller
        this.secret = secret
        this.allowReload = allowReload
    }
}

// 支持 `--k v` 与 `--k=v` 两形；优先级 CLI > 环境变量 > 默认值。
public func parseMcpArgs(args: Array<String>): (Option<McpOptions>, Option<String>) {
    var controller = ""
    var secret = ""
    var allowReload = false
    var i: Int64 = 1
    while (i < args.size) {
        let a = args[i]
        if (a == "--allow-reload") {
            allowReload = true
        } else if (a == "--controller" || a == "--secret") {
            if (i + 1 >= args.size) {
                return (None, "missing value for ${a}")
            }
            let v = args[i + 1]
            if (a == "--controller") {
                controller = v
            } else {
                secret = v
            }
            i += 1
        } else if (a.startsWith("--controller=")) {
            controller = a["--controller=".size..a.size]
        } else if (a.startsWith("--secret=")) {
            secret = a["--secret=".size..a.size]
        } else {
            return (None, "unknown argument: ${a}")
        }
        i += 1
    }
    if (controller == "") {
        if (let Some(v) <- env.getVariable("CLASHIC_MCP_CONTROLLER")) {
            controller = v
        }
    }
    if (secret == "") {
        if (let Some(v) <- env.getVariable("CLASHIC_MCP_SECRET")) {
            secret = v
        }
    }
    if (controller == "") {
        controller = mcpDefaultController
    }
    let (targetOpt, gateErr) = validateLoopbackController(controller)
    if (gateErr != "") {
        return (None, gateErr)
    }
    if (targetOpt.isNone()) {
        return (None, "controller rejected by loopback gate")
    }
    return (Some(McpOptions(controller: controller, secret: secret, allowReload: allowReload)), None)
}

// ============================ 段 2a：loopback 闸门与百分号编码 ============================

public class LoopbackTarget {
    public let ip: String
    public let port: Int64
    public let hostHeader: String
    public init(ip: String, port: Int64) {
        this.ip = ip
        this.port = port
        this.hostHeader = if (ip.contains(":")) { "[${ip}]:${port}" } else { "${ip}:${port}" }
    }
}

// 拒因只回显 hostname，绝不回显整串 URL（免把 userinfo 内的凭据带进 stderr）。
public func validateLoopbackController(rawUrl: String): (Option<LoopbackTarget>, String) {
    let s = mcpTrimStr(rawUrl)
    if (s == "") {
        return (None, "controller is empty")
    }
    let withScheme = if (s.contains("://")) { s } else { "http://${s}" }
    var parsed: Option<url.URL> = None
    try {
        parsed = Some(url.Parse(withScheme))
    } catch (_: Exception) {
        return (None, "controller is not a parseable url")
    }
    if (parsed.isNone()) {
        return (None, "controller is not a parseable url")
    }
    let u = parsed.getOrThrow()
    if (u.scheme != "http") {
        return (None, "controller scheme must be http, got ${u.scheme}")
    }
    let host = mcpTrimStr(u.Hostname())
    if (host == "") {
        return (None, "controller has no host")
    }
    let portText = mcpTrimStr(u.Port())
    var port: Int64 = 80
    if (portText != "") {
        if (let Some(p) <- Int64.tryParse(portText)) {
            port = p
        } else {
            return (None, "controller port ${portText} is not numeric")
        }
    }
    if (port <= 0 || port > 65535) {
        return (None, "controller port ${port} out of range")
    }
    if (utils.ToLower(host) == "localhost") {
        return (Some(LoopbackTarget("127.0.0.1", port)), "")
    }
    match (netip.ParseAddr(host)) {
        case Some(addr) =>
            if (!addr.IsLoopback()) {
                return (None, "controller host ${host} is not loopback")
            }
            let clean = if (addr.Is4In6()) { addr.Unmap().toString() } else { addr.toString() }
            return (Some(LoopbackTarget(clean, port)), "")
        case None =>
            return (None, "controller host ${host} must be an IP literal or localhost (no DNS allowed)")
    }
}

func mcpIsUnreserved(b: Byte): Bool {
    for (u in mcpUnreserved) {
        if (u == b) {
            return true
        }
    }
    return false
}

// 中文/空格/emoji 策略组与节点名在 URL 路径与 query 中的合法传输面。
func mcpPercentEncode(s: String, keepSlash!: Bool): String {
    let bytes = s.toArray()
    let out = ArrayList<Byte>()
    for (b in bytes) {
        if (mcpIsUnreserved(b) || (keepSlash && b == 0x2F)) {
            out.add(b)
        } else {
            let v = Int64(b)
            out.add(0x25)
            out.add(mcpHexBytes[(v >> 4) & 0x0F])
            out.add(mcpHexBytes[v & 0x0F])
        }
    }
    return utils.SafeFromUtf8(out.toArray())
}

public func percentEncodeSegment(s: String): String {
    return mcpPercentEncode(s, keepSlash: false)
}

public func percentEncodeQuery(s: String): String {
    return mcpPercentEncode(s, keepSlash: true)
}

// ============================ 段 2b：轻量 HTTP/1.1 客户端 ============================

public class McpHttpResponse {
    public let status: Int64
    public let body: String
    public let truncated: Bool
    public let error: String
    public init(status!: Int64, body!: String, truncated!: Bool, error!: String) {
        this.status = status
        this.body = body
        this.truncated = truncated
        this.error = error
    }
    public func ok(): Bool {
        return error == "" && status >= 200 && status < 300
    }
    public func failText(): String {
        if (error != "") {
            return error
        }
        return "unexpected http status ${status}"
    }
}

public class McpNdjsonResponse {
    public let status: Int64
    public let lines: ArrayList<String>
    public let truncated: Bool
    public let error: String
    public init(status!: Int64, lines!: ArrayList<String>, truncated!: Bool, error!: String) {
        this.status = status
        this.lines = lines
        this.truncated = truncated
        this.error = error
    }
    public func ok(): Bool {
        return error == "" && status >= 200 && status < 300
    }
    public func failText(): String {
        if (error != "") {
            return error
        }
        return "unexpected http status ${status}"
    }
}

func mcpDropTrailingCr(buf: ArrayList<Byte>): String {
    var end = buf.size
    if (end > 0 && buf[end - 1] == 0x0D) {
        end -= 1
    }
    let out = Array<Byte>(end, repeat: 0)
    var i: Int64 = 0
    while (i < end) {
        out[i] = buf[i]
        i += 1
    }
    return utils.SafeFromUtf8(out)
}

// 带截止预算的字节流：一次 read 拉 32 KiB，累计越界即停
// （判界先于使用，绝不按对端长度字段分配）。
class McpByteStream {
    let sock: TcpSocket
    let cap: Int64
    let data = ArrayList<Byte>()
    var pos: Int64 = 0
    var eofReached = false
    var timedOut = false
    var readError = ""
    var overCap = false
    var closed = false

    init(sock!: TcpSocket, cap!: Int64) {
        this.sock = sock
        this.cap = cap
    }

    func pump(deadline: Int64): Bool {
        let remain = deadline - mcpNowMs()
        if (remain <= 0) {
            timedOut = true
            return false
        }
        sock.readTimeout = Some(Duration.millisecond * remain)
        let tmp = Array<Byte>(32768, repeat: 0)
        try {
            let n = sock.read(tmp)
            if (n <= 0) {
                eofReached = true
                return false
            }
            var i: Int64 = 0
            while (i < n) {
                if (data.size >= cap) {
                    overCap = true
                    break
                }
                data.add(tmp[i])
                i += 1
            }
            return i > 0
        } catch (_: SocketTimeoutException) {
            timedOut = true
            return false
        } catch (e: Exception) {
            readError = e.message
            return false
        }
    }

    func nextRawByte(deadline: Int64): Option<Byte> {
        var out: Option<Byte> = None
        var more = true
        while (more) {
            if (pos < data.size) {
                let b = data[pos]
                pos += 1
                out = Some(b)
                more = false
            } else if (closed || eofReached || readError != "") {
                more = false
            } else if (!pump(deadline)) {
                more = false
            }
        }
        return out
    }

    // 头部与 chunk 尺寸行专用口径（正文行走 McpBodyReader.nextBodyLine）。
    func nextRawLine(deadline: Int64): Option<String> {
        let buf = ArrayList<Byte>()
        var got = false
        var skipRest = false
        var more = true
        while (more) {
            let b = nextRawByte(deadline)
            if (b.isNone()) {
                more = false
            } else {
                got = true
                let byte = b.getOrThrow()
                if (byte == 0x0A) {
                    more = false
                } else if (!skipRest) {
                    if (buf.size >= mcpMaxHeadBytes) {
                        skipRest = true
                    } else {
                        buf.add(byte)
                    }
                }
            }
        }
        if (!got) {
            return None
        }
        return Some(mcpDropTrailingCr(buf))
    }

    func failText(): String {
        if (readError != "") {
            return "connection error: ${readError}"
        }
        if (timedOut) {
            return "read timeout"
        }
        if (overCap) {
            return "response exceeds size limit"
        }
        return "connection closed before headers completed"
    }

    func close(): Unit {
        if (!closed) {
            closed = true
            try {
                sock.close()
            } catch (_: Exception) {
                eofReached = true
            }
        }
    }
}

// chunked 状态机：0=尺寸行 1=数据 2=尾 CRLF 3=trailer 4=完成
class McpBodyReader {
    let st: McpByteStream
    var status: Int64 = 0
    var chunked = false
    var bodyLimit: Int64 = -1
    var bodyRead: Int64 = 0
    var chunkState: Int64 = 0
    var chunkLeft: Int64 = 0
    var done = false
    var lineTruncated = false
    var headError = ""

    init(st: McpByteStream) {
        this.st = st
    }

    func readHead(deadline: Int64): Bool {
        let lineOpt = st.nextRawLine(deadline)
        if (lineOpt.isNone()) {
            headError = st.failText()
            return false
        }
        let parts = mcpTrimStr(lineOpt.getOrThrow()).split(" ")
        if (parts.size < 2) {
            headError = "malformed status line"
            return false
        }
        if (let Some(c) <- Int64.tryParse(mcpTrimStr(parts[1]))) {
            status = c
        } else {
            headError = "malformed status code"
            return false
        }
        var more = true
        while (more) {
            let hOpt = st.nextRawLine(deadline)
            if (hOpt.isNone()) {
                headError = st.failText()
                return false
            }
            let h = hOpt.getOrThrow()
            if (h == "") {
                more = false
            } else {
                let ci = h.indexOf(":")
                if (ci.isSome()) {
                    let at = ci.getOrThrow()
                    let name = utils.ToLower(mcpTrimStr(h[0..at]))
                    let value = mcpTrimStr(h[(at + 1)..h.size])
                    if (name == "content-length") {
                        if (let Some(n) <- Int64.tryParse(value)) {
                            bodyLimit = n
                        }
                    } else if (name == "transfer-encoding") {
                        if (utils.ToLower(value).contains("chunked")) {
                            chunked = true
                        }
                    }
                }
            }
        }
        return true
    }

    func nextBodyByte(deadline: Int64): Option<Byte> {
        if (done) {
            return None
        }
        while (true) {
            if (!chunked) {
                if (bodyLimit >= 0 && bodyRead >= bodyLimit) {
                    done = true
                    return None
                }
                let b = st.nextRawByte(deadline)
                if (b.isSome()) {
                    bodyRead += 1
                    return b
                }
                done = true
                return None
            }
            if (chunkState == 0) {
                let lineOpt = st.nextRawLine(deadline)
                if (lineOpt.isNone()) {
                    return None
                }
                let line = lineOpt.getOrThrow()
                let semi = line.indexOf(";")
                let sizeText = if (semi.isSome()) { line[0..semi.getOrThrow()] } else { line }
                if (let Some(sz) <- Int64.tryParse(mcpTrimStr(sizeText), radix: 16)) {
                    if (sz <= 0) {
                        chunkState = 3
                    } else {
                        chunkLeft = sz
                        chunkState = 1
                    }
                } else {
                    headError = "malformed chunk size"
                    done = true
                    return None
                }
            } else if (chunkState == 1) {
                if (chunkLeft <= 0) {
                    chunkState = 2
                } else {
                    let b = st.nextRawByte(deadline)
                    if (b.isNone()) {
                        return None
                    }
                    chunkLeft -= 1
                    if (chunkLeft == 0) {
                        chunkState = 2
                    }
                    return b
                }
            } else if (chunkState == 2) {
                let _ = st.nextRawLine(deadline)
                chunkState = 0
            } else if (chunkState == 3) {
                let lineOpt = st.nextRawLine(deadline)
                if (lineOpt.isNone()) {
                    return None
                }
                if (lineOpt.getOrThrow() == "") {
                    done = true
                    return None
                }
            } else {
                done = true
                return None
            }
        }
        return None
    }

    // 整读完正文（非流式响应）：2 MiB 硬上限，超限截断并置标记。
    func readBodyText(deadline: Int64): (String, Bool) {
        let buf = ArrayList<Byte>()
        var truncated = false
        var more = true
        while (more) {
            let b = nextBodyByte(deadline)
            if (b.isNone()) {
                more = false
            } else if (buf.size >= mcpMaxBodyBytes) {
                truncated = true
                more = false
            } else {
                buf.add(b.getOrThrow())
            }
            if (st.overCap) {
                truncated = true
                more = false
            }
        }
        return (utils.SafeFromUtf8(buf.toArray()), truncated)
    }

    // NDJSON 单行（正文口径）。
    func nextBodyLine(deadline: Int64): Option<String> {
        let buf = ArrayList<Byte>()
        var got = false
        var skipRest = false
        var more = true
        while (more) {
            let b = nextBodyByte(deadline)
            if (b.isNone()) {
                more = false
            } else {
                got = true
                let byte = b.getOrThrow()
                if (byte == 0x0A) {
                    more = false
                } else if (!skipRest) {
                    if (buf.size >= mcpMaxLineBytes) {
                        skipRest = true
                        lineTruncated = true
                    } else {
                        buf.add(byte)
                    }
                }
            }
        }
        if (!got) {
            return None
        }
        return Some(mcpDropTrailingCr(buf))
    }

    func failText(): String {
        if (headError != "") {
            return headError
        }
        return st.failText()
    }
}

extend LoopbackTarget {
    func openStream(method: String, path: String, body: String, secret: String, timeoutMs: Int64): (Option<McpBodyReader>, String) {
        let ipOpt = IPAddress.tryParse(ip)
        if (ipOpt.isNone()) {
            return (None, "controller address is not an IP literal")
        }
        let sock = TcpSocket(IPSocketAddress(ipOpt.getOrThrow(), UInt16(port)))
        let st = McpByteStream(sock: sock, cap: mcpMaxBodyBytes + mcpMaxHeadBytes + 1024)
        let bodyBytes = body.toArray()
        let sb = StringBuilder()
        sb.append("${method} ${path} HTTP/1.1\r\n")
        sb.append("Host: ${hostHeader}\r\n")
        sb.append("Accept: application/json\r\n")
        if (secret != "") {
            sb.append("Authorization: Bearer ${secret}\r\n")
        }
        if (body != "") {
            sb.append("Content-Type: application/json\r\n")
            sb.append("Content-Length: ${bodyBytes.size}\r\n")
        }
        sb.append("Connection: close\r\n\r\n")
        let headBytes = sb.toString().toArray()
        var reqBytes = headBytes
        if (body != "") {
            reqBytes = Array<Byte>(headBytes.size + bodyBytes.size, repeat: 0)
            for (i in 0..headBytes.size) {
                reqBytes[i] = headBytes[i]
            }
            for (i in 0..bodyBytes.size) {
                reqBytes[headBytes.size + i] = bodyBytes[i]
            }
        }
        try {
            sock.connect(timeout: Duration.millisecond * mcpConnectTimeoutMs)
            sock.writeTimeout = Some(Duration.millisecond * timeoutMs)
            sock.write(reqBytes)
        } catch (_: SocketTimeoutException) {
            st.close()
            return (None, "connect timeout after ${mcpConnectTimeoutMs} ms")
        } catch (e: Exception) {
            st.close()
            return (None, "request failed: ${e.message}")
        }
        let reader = McpBodyReader(st)
        if (!reader.readHead(mcpNowMs() + timeoutMs)) {
            let why = reader.failText()
            reader.st.close()
            return (None, why)
        }
        return (Some(reader), "")
    }

    // 单次非流式请求：状态码 + 正文（2 MiB 硬上限）+ 已脱敏错误串。
    public func httpRequest(secret: String, method: String, path: String, body: String, timeoutMs: Int64): McpHttpResponse {
        let (readerOpt, err) = openStream(method, path, body, secret, timeoutMs)
        if (err != "") {
            return McpHttpResponse(status: 0, body: "", truncated: false, error: mcpScrub(err, secret))
        }
        let reader = readerOpt.getOrThrow()
        let (text, truncated) = reader.readBodyText(mcpNowMs() + timeoutMs)
        var failText = ""
        if (reader.st.timedOut && !reader.done) {
            failText = "read timeout after ${timeoutMs} ms"
        }
        let status = reader.status
        reader.st.close()
        return McpHttpResponse(status: status, body: text, truncated: truncated, error: mcpScrub(failText, secret))
    }

    // 有界流式读取：命中 maxLines / maxWaitMs / 服务端关闭 ⇒ 立即主动 close。
    public func httpReadNdjson(secret: String, path: String, maxLines: Int64, maxWaitMs: Int64): McpNdjsonResponse {
        let (readerOpt, err) = openStream("GET", path, "", secret, maxWaitMs)
        if (err != "") {
            return McpNdjsonResponse(status: 0, lines: ArrayList<String>(), truncated: false, error: mcpScrub(err, secret))
        }
        let reader = readerOpt.getOrThrow()
        let status = reader.status
        if (status < 200 || status >= 300) {
            let (text, _) = reader.readBodyText(mcpNowMs() + maxWaitMs)
            reader.st.close()
            let tb = text.toArray()
            let keep = if (tb.size > 200) { 200 } else { tb.size }
            let brief = utils.SafeFromUtf8(tb[0..keep])
            return McpNdjsonResponse(
                status: status,
                lines: ArrayList<String>(),
                truncated: false,
                error: mcpScrub("unexpected http status ${status}: ${brief}", secret)
            )
        }
        let lines = ArrayList<String>()
        let deadline = mcpNowMs() + maxWaitMs
        while (lines.size < maxLines) {
            if (mcpNowMs() >= deadline) {
                break
            }
            let lineOpt = reader.nextBodyLine(deadline)
            if (lineOpt.isNone()) {
                break
            }
            let t = mcpTrimStr(lineOpt.getOrThrow())
            if (t != "") {
                lines.add(t)
            }
        }
        let hitCap = reader.lineTruncated || reader.st.overCap
        reader.st.close()
        return McpNdjsonResponse(status: status, lines: lines, truncated: hitCap, error: "")
    }
}

// ============================ 段 3：全链路脱敏引擎 ============================

public func isMcpSecretKey(key: String): Bool {
    let lk = utils.ToLower(key)
    for (k in mcpSecretKeys) {
        if (k == lk) {
            return true
        }
    }
    return false
}

// 递归脱敏：map 走「取键 → SortKeysAsc → 索引访问」（禁 HashMap for-in 取值），
// 敏感键整值替换，普通字符串再过 redactSensitiveText 消除内嵌 UUID / 公网 IP。
public func redactJsonValue(v: Any): Any {
    if (let Some(m) <- (v as HashMap<String, Any>)) {
        let names = ArrayList<String>()
        for (k in m.keys()) {
            names.add(k)
        }
        let keys = names.toArray()
        json.SortKeysAsc(keys)
        let out = HashMap<String, Any>()
        for (k in keys) {
            if (isMcpSecretKey(k)) {
                out.add(k, mcpRedacted)
            } else {
                out.add(k, redactJsonValue(m.get(k) ?? json.Null))
            }
        }
        return out
    }
    if (let Some(list) <- (v as ArrayList<Any>)) {
        let out = ArrayList<Any>()
        for (item in list) {
            out.add(redactJsonValue(item))
        }
        return out
    }
    if (let Some(s) <- (v as String)) {
        return mcpScrubInlineSecrets(raana_clash.redactSensitiveText(s))
    }
    return v
}

// 值面兜底：文本里以 `key: v` / `key=v` / `"key":"v"` 出现的 28 键，整值打掉。
// raana 的行级 k/v 口径只吃 YAML 行，REST 回显与日志载荷里的内嵌形式由这一层收。
func mcpScrubInlineSecrets(s: String): String {
    if (s == "") {
        return s
    }
    let bytes = s.toArray()
    let lower = utils.ToLower(s).toArray()
    let out = ArrayList<Byte>()
    var i: Int64 = 0
    var changed = false
    while (i < bytes.size) {
        var hitEnd: Int64 = -1
        for (k in mcpSecretKeys) {
            let kb = k.toArray()
            if (i + kb.size >= bytes.size) {
                continue
            }
            var same = true
            for (j in 0..kb.size) {
                if (lower[i + j] != kb[j]) {
                    same = false
                    break
                }
            }
            if (!same) {
                continue
            }
            if (i > 0 && mcpIsWordByte(lower[i - 1])) {
                continue
            }
            let after = i + kb.size
            if (after >= bytes.size || mcpIsWordByte(bytes[after])) {
                continue
            }
            var j = after
            while (j < bytes.size && (mcpIsSpace(bytes[j]) || bytes[j] == 0x22 || bytes[j] == 0x27)) {
                j += 1
            }
            if (j >= bytes.size || (bytes[j] != 0x3A && bytes[j] != 0x3D)) {
                continue
            }
            var v = j + 1
            while (v < bytes.size && (mcpIsSpace(bytes[v]) || bytes[v] == 0x5C)) {
                v += 1
            }
            var quoteByte: Byte = 0
            if (v < bytes.size && (bytes[v] == 0x22 || bytes[v] == 0x27)) {
                quoteByte = bytes[v]
                v += 1
            }
            var e = v
            while (e < bytes.size) {
                let b = bytes[e]
                if (b == 0x0A || b == 0x0D || b == 0x2C || b == 0x3B) {
                    break
                }
                if (quoteByte != 0) {
                    if (b == quoteByte) {
                        break
                    }
                } else if (b == 0x22 || b == 0x27 || b == 0x5C || b == 0x7B || b == 0x7D || b == 0x5D) {
                    break
                }
                e += 1
            }
            if (e > v) {
                // 键名、分隔符与引号原样保留，只打值。
                for (b in bytes[i..v]) {
                    out.add(b)
                }
                for (b in mcpRedacted.toArray()) {
                    out.add(b)
                }
                hitEnd = e
                changed = true
                break
            }
        }
        if (hitEnd < 0) {
            out.add(bytes[i])
            i += 1
        } else {
            i = hitEnd
        }
    }
    return if (changed) { String.fromUtf8(out.toArray()) } else { s }
}

func mcpIsWordByte(b: Byte): Bool {
    return (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39) || b == 0x5F
}

// 兜住「REST 把请求头回显进 body」这类值不含键名的泄漏。
func mcpScrub(s: String, secret: String): String {
    if (s == "") {
        return s
    }
    var out = mcpScrubInlineSecrets(s)
    if (secret != "") {
        out = out.replace(secret, mcpRedacted)
    }
    return raana_clash.redactSensitiveText(out)
}

// 先删后 redact：入站用户与进程路径不属于诊断面。
public func stripConnectionMetadata(v: Any): Any {
    if (let Some(list) <- (v as ArrayList<Any>)) {
        for (item in list) {
            mcpStripMetadataOf(item)
        }
        return list
    }
    mcpStripMetadataOf(v)
    return v
}

func mcpStripMetadataOf(item: Any): Unit {
    if (let Some(conn) <- (item as HashMap<String, Any>)) {
        let mdAny = conn.get("metadata") ?? json.Null
        if (let Some(md) <- (mdAny as HashMap<String, Any>)) {
            let _ = md.remove("inboundUser")
            let _ = md.remove("processPath")
        }
    }
}

// ============================ 段 4：JSON-RPC 2.0 分发 ============================

public class McpContext {
    public let target: LoopbackTarget
    public let secret: String
    public let allowReload: Bool
    public let controllerUrl: String
    public init(target!: LoopbackTarget, secret!: String, allowReload!: Bool, controllerUrl!: String) {
        this.target = target
        this.secret = secret
        this.allowReload = allowReload
        this.controllerUrl = controllerUrl
    }
}

// 单测入口：喂一行 JSON-RPC，拿回一串响应帧（notification ⇒ None）。
public func handleRpcLine(line: String, ctx: McpContext): Option<String> {
    let text = mcpTrimStr(line)
    if (text == "") {
        return None
    }
    var parsed: Option<Any> = None
    try {
        parsed = Some(json.Parse(text))
    } catch (_: Exception) {
        return Some(rpcErrorFrame(json.Null, -32700, "parse error"))
    }
    if (parsed.isNone()) {
        return Some(rpcErrorFrame(json.Null, -32700, "parse error"))
    }
    let reqOpt = (parsed.getOrThrow() as HashMap<String, Any>)
    if (reqOpt.isNone()) {
        return Some(rpcErrorFrame(json.Null, -32700, "invalid request: object expected"))
    }
    let req = reqOpt.getOrThrow()
    let idPresent = req.get("id").isSome()
    let idAny = req.get("id") ?? json.Null
    let methodOpt = (req.get("method") ?? json.Null) as String
    let method = methodOpt ?? ""
    // 无 id ⇒ notification（含 notifications/initialized），按 JSON-RPC 2.0 静默消费不回包。
    if (!idPresent) {
        if (method == "") {
            return None
        }
        return None
    }
    if (method == "") {
        return Some(rpcErrorFrame(idAny, -32600, "invalid request: method required"))
    }
    if (method == "initialize") {
        let info = HashMap<String, Any>()
        info.add("name", mcpServerName)
        info.add("version", CLASHIC_CORE_VERSION)
        let caps = HashMap<String, Any>()
        caps.add("tools", HashMap<String, Any>())
        let res = HashMap<String, Any>()
        res.add("protocolVersion", mcpProtocolVersion)
        res.add("capabilities", caps)
        res.add("serverInfo", info)
        return Some(rpcResultFrame(idAny, res))
    }
    if (method == "ping") {
        return Some(rpcResultFrame(idAny, HashMap<String, Any>()))
    }
    if (method == "tools/list") {
        return Some(rpcResultFrame(idAny, toolListPayload()))
    }
    if (method == "tools/call") {
        let paramsAny = req.get("params") ?? json.Null
        let p = (paramsAny as HashMap<String, Any>) ?? HashMap<String, Any>()
        let name = (p.get("name") ?? json.Null) as String ?? ""
        if (name == "") {
            return Some(rpcErrorFrame(idAny, -32602, "invalid params: tool name required"))
        }
        let argsAny = p.get("arguments") ?? json.Null
        let args = argsAny as HashMap<String, Any> ?? HashMap<String, Any>()
        return Some(rpcToolFrame(idAny, name, args, ctx))
    }
    return Some(rpcErrorFrame(idAny, -32601, "method not found: ${method}"))
}

func rpcEnvelope(idAny: Any): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    m.add("jsonrpc", "2.0")
    // id 原样回显（Int64 或 String），绝不重新编码成别的类型。
    m.add("id", idAny)
    return m
}

func rpcResultFrame(idAny: Any, result: Any): String {
    let m = rpcEnvelope(idAny)
    m.add("result", result)
    return mcpFrameText(m)
}

func rpcErrorFrame(idAny: Any, code: Int64, message: String): String {
    let e = HashMap<String, Any>()
    e.add("code", code)
    e.add("message", message)
    let m = rpcEnvelope(idAny)
    m.add("error", e)
    return mcpFrameText(m)
}

func mcpFrameText(m: HashMap<String, Any>): String {
    let redacted = (redactJsonValue(m) as HashMap<String, Any>) ?? m
    try {
        return json.MarshalNoEscapeHTML(redacted)
    } catch (_: Exception) {
        return "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"encode error\"}}"
    }
}

// 工具出帧：{"content":[{"type":"text","text":"<脱敏后 JSON>"}],"isError":b}
func rpcToolFrame(idAny: Any, name: String, args: HashMap<String, Any>, ctx: McpContext): String {
    var payload: Any = mcpErrorObject("tool ${name} did not run")
    var isErr = true
    try {
        let (r, b) = callTool(name, args, ctx)
        payload = r
        isErr = b
    } catch (e: Exception) {
        payload = mcpErrorObject("tool ${name} aborted: ${e.message}")
        isErr = true
    }
    let item = HashMap<String, Any>()
    item.add("type", "text")
    item.add("text", mcpToolText(payload, ctx.secret))
    let content = ArrayList<Any>()
    content.add(item)
    let res = HashMap<String, Any>()
    res.add("content", content)
    res.add("isError", isErr)
    return rpcResultFrame(idAny, res)
}

func mcpErrorObject(msg: String): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    m.add("ok", false)
    m.add("error", msg)
    return m
}

func mcpOkObject(): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    m.add("ok", true)
    return m
}

// 结果面统一「递归脱敏 → 序列化 → secret 字面量兜底」。
func mcpToolText(payload: Any, secret: String): String {
    let fallback = "{\"ok\":false,\"error\":\"encode error\"}"
    var text = fallback
    try {
        text = json.MarshalNoEscapeHTML(redactJsonValue(payload))
    } catch (_: Exception) {
        text = fallback
    }
    return mcpScrub(text, secret)
}

// ============================ 段 5：14 个工具 ============================

func callTool(name: String, args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    match (name) {
        case "clashic_get_status" => return toolGetStatus(ctx)
        case "clashic_list_proxies" => return toolListProxies(args, ctx)
        case "clashic_delay_test" => return toolDelayTest(args, ctx)
        case "clashic_list_connections" => return toolListConnections(args, ctx)
        case "clashic_tail_logs" => return toolTailLogs(args, ctx)
        case "clashic_get_raana_report" => return toolRaanaReport(ctx)
        case "clashic_validate_config" => return toolValidateConfig(args)
        case "clashic_select_proxy" => return toolSelectProxy(args, ctx)
        case "clashic_set_mode" => return toolSetMode(args, ctx)
        case "clashic_close_connections" => return toolCloseConnections(args, ctx)
        case "clashic_reload_config" => return toolReloadConfig(args, ctx)
        case "clashic_match_rule" => return toolMatchRule(args, ctx)
        case "clashic_group_delay_test" => return toolGroupDelayTest(args, ctx)
        case "clashic_diagnose" => return toolDiagnose(args, ctx)
        case _ => return (mcpErrorObject("unknown tool: ${name}"), true)
    }
}

func mcpArgString(args: HashMap<String, Any>, key: String): String {
    let v = args.get(key) ?? json.Null
    return (v as String) ?? ""
}

func mcpArgInt(args: HashMap<String, Any>, key: String, def: Int64): Int64 {
    let v = args.get(key) ?? json.Null
    if (let Some(n) <- (v as Int64)) {
        return n
    }
    if (let Some(f) <- (v as Float64)) {
        return Int64(f)
    }
    if (let Some(s) <- (v as String)) {
        return Int64.tryParse(mcpTrimStr(s)) ?? def
    }
    return def
}

func mcpArgBool(args: HashMap<String, Any>, key: String, def: Bool): Bool {
    let v = args.get(key) ?? json.Null
    if (let Some(b) <- (v as Bool)) {
        return b
    }
    if (let Some(s) <- (v as String)) {
        let l = utils.ToLower(s)
        if (l == "true" || l == "1" || l == "yes") {
            return true
        }
        if (l == "false" || l == "0" || l == "no") {
            return false
        }
    }
    return def
}

func mcpClamp(v: Int64, lo: Int64, hi: Int64): Int64 {
    if (v < lo) {
        return lo
    }
    if (v > hi) {
        return hi
    }
    return v
}

func mcpParseJson(text: String): Option<Any> {
    let t = mcpTrimStr(text)
    if (t == "") {
        return None
    }
    try {
        return Some(json.Parse(t))
    } catch (_: Exception) {
        return None
    }
}

func mcpJsonOrText(text: String): Any {
    if (let Some(v) <- mcpParseJson(text)) {
        return v
    }
    return text
}

func mcpAsObject(v: Any): HashMap<String, Any> {
    return (v as HashMap<String, Any>) ?? HashMap<String, Any>()
}

func mcpMarshal(v: Any): String {
    try {
        return json.MarshalNoEscapeHTML(v)
    } catch (_: Exception) {
        return "{}"
    }
}

// history 里每项都带 url 与延迟，只留最近 3 条足够定位。
func mcpTrimHistory(v: Any): Any {
    if (let Some(list) <- (v as ArrayList<Any>)) {
        let out = ArrayList<Any>()
        let n = list.size
        var i: Int64 = if (n > 3) { n - 3 } else { 0 }
        while (i < n) {
            out.add(list[i])
            i += 1
        }
        return out
    }
    return v
}

// ---- clashic_diagnose 的纯聚合层（可单测，不触碰网络） ----

class McpDiagPart {
    let ok: Bool
    let body: String
    let err: String
    let lines: ArrayList<String>
    init(ok: Bool, body: String, err: String, lines: ArrayList<String>) {
        this.ok = ok
        this.body = body
        this.err = err
        this.lines = lines
    }
}

func mcpDiagFromHttp(res: McpHttpResponse): McpDiagPart {
    let ok = res.ok()
    return McpDiagPart(ok, if (ok) { res.body } else { "" }, if (ok) { "" } else { res.failText() }, ArrayList<String>())
}

func mcpDiagFromNdjson(res: McpNdjsonResponse): McpDiagPart {
    let ok = res.ok()
    return McpDiagPart(ok, "", if (ok) { "" } else { res.failText() }, res.lines)
}

func mcpDiagNumeric(v: Any): Int64 {
    if (let Some(n) <- (v as Int64)) {
        return n
    }
    if (let Some(n) <- (v as UInt64)) {
        return Int64(n)
    }
    if (let Some(f) <- (v as Float64)) {
        return Int64(f)
    }
    if (let Some(s) <- (v as String)) {
        return Int64.tryParse(mcpTrimStr(s)) ?? 0
    }
    return 0
}

func mcpPickMemoryLine(lines: ArrayList<String>): String {
    var i = lines.size - 1
    while (i >= 0) {
        let t = mcpTrimStr(lines[i])
        if (t != "") {
            let parsed = mcpAsObject(mcpParseJson(t) ?? json.Null)
            if (parsed.get("inuse").isSome()) {
                return t
            }
        }
        i -= 1
    }
    i = lines.size - 1
    while (i >= 0) {
        let t = mcpTrimStr(lines[i])
        if (t != "") {
            return t
        }
        i -= 1
    }
    return ""
}

func mcpLatestHistoryDelay(entry: HashMap<String, Any>): Int64 {
    let histAny = entry.get("history") ?? json.Null
    if (let Some(list) <- (histAny as ArrayList<Any>)) {
        var i = list.size - 1
        while (i >= 0) {
            let h = mcpAsObject(list[i])
            if (h.get("delay").isSome()) {
                return mcpDiagNumeric(h.get("delay") ?? json.Null)
            }
            i -= 1
        }
    }
    return -1
}

func mcpRecentHistoryDelays(entry: HashMap<String, Any>, max: Int64): ArrayList<Any> {
    let out = ArrayList<Any>()
    let histAny = entry.get("history") ?? json.Null
    if (let Some(list) <- (histAny as ArrayList<Any>)) {
        var start = list.size - max
        if (start < 0) {
            start = 0
        }
        var i = start
        while (i < list.size) {
            let h = mcpAsObject(list[i])
            if (h.get("delay").isSome()) {
                out.add(mcpDiagNumeric(h.get("delay") ?? json.Null))
            }
            i += 1
        }
    }
    return out
}

func buildDiagnoseSummary(version: McpDiagPart, memory: McpDiagPart, proxies: McpDiagPart,
    connections: McpDiagPart, rule: McpDiagPart, ruleTarget: HashMap<String, Any>): HashMap<String, Any> {
    let out = HashMap<String, Any>()
    let errors = ArrayList<Any>()
    let flags = ArrayList<Any>()

    if (version.ok) {
        out.add("version", mcpJsonOrText(version.body))
    } else {
        errors.add("version: ${version.err}")
        flags.add("version_unavailable")
    }

    if (memory.ok) {
        let picked = mcpPickMemoryLine(memory.lines)
        if (picked == "") {
            errors.add("memory: empty stream")
            flags.add("memory_unavailable")
        } else {
            let memVal = mcpJsonOrText(picked)
            out.add("memory", memVal)
            out.add("memory_lines", memory.lines.size)
            let memObj = mcpAsObject(memVal)
            let inuse = mcpDiagNumeric(memObj.get("inuse") ?? json.Null)
            out.add("memory_inuse_bytes", inuse)
            if (inuse > mcpDiagnoseMemoryWarnBytes) {
                flags.add("high_memory")
            }
        }
    } else {
        errors.add("memory: ${memory.err}")
        flags.add("memory_unavailable")
    }

    if (proxies.ok) {
        let parsedOpt = mcpParseJson(proxies.body)
        if (parsedOpt.isNone()) {
            errors.add("proxies: response is not json")
            flags.add("proxies_unavailable")
        } else {
            let root = mcpAsObject(parsedOpt.getOrThrow())
            let pmap = mcpAsObject(root.get("proxies") ?? json.Null)
            let names = ArrayList<String>()
            for (k in pmap.keys()) {
                names.add(k)
            }
            let sorted = names.toArray()
            json.SortKeysAsc(sorted)
            let groups = ArrayList<Any>()
            var gcount: Int64 = 0
            for (name in sorted) {
                let entry = mcpAsObject(pmap.get(name) ?? json.Null)
                let isGroup = entry.get("all").isSome() || entry.get("now").isSome()
                if (!isGroup) {
                    continue
                }
                gcount += 1
                if (groups.size >= mcpDiagnoseMaxGroups) {
                    continue
                }
                let row = HashMap<String, Any>()
                row.add("name", name)
                row.add("type", (entry.get("type") ?? json.Null) as String ?? "")
                let nowName = (entry.get("now") ?? json.Null) as String ?? ""
                row.add("now", nowName)
                var sel = entry
                if (nowName != "") {
                    if (let Some(selAny) <- pmap.get(nowName)) {
                        let selObj = mcpAsObject(selAny)
                        if (selObj.get("history").isSome()) {
                            sel = selObj
                        }
                    }
                }
                var lastDelay = mcpLatestHistoryDelay(sel)
                if (lastDelay < 0 && nowName != "") {
                    lastDelay = mcpLatestHistoryDelay(entry)
                }
                row.add("now_delay", lastDelay)
                row.add("delays", mcpRecentHistoryDelays(sel, 3))
                groups.add(row)
            }
            let psec = HashMap<String, Any>()
            psec.add("total", sorted.size)
            psec.add("group_count", gcount)
            psec.add("groups", groups)
            psec.add("truncated", gcount > mcpDiagnoseMaxGroups)
            out.add("proxies", psec)
            if (sorted.size == 0) {
                flags.add("no_proxies")
            }
        }
    } else {
        errors.add("proxies: ${proxies.err}")
        flags.add("proxies_unavailable")
    }

    if (connections.ok) {
        let parsedOpt = mcpParseJson(connections.body)
        if (parsedOpt.isNone()) {
            errors.add("connections: response is not json")
            flags.add("connections_unavailable")
        } else {
            let root = mcpAsObject(parsedOpt.getOrThrow())
            let conns = (root.get("connections") ?? json.Null) as ArrayList<Any> ?? ArrayList<Any>()
            var down = mcpDiagNumeric(root.get("downloadTotal") ?? json.Null)
            if (down == 0 && root.get("download").isSome()) {
                down = mcpDiagNumeric(root.get("download") ?? json.Null)
            }
            var up = mcpDiagNumeric(root.get("uploadTotal") ?? json.Null)
            if (up == 0 && root.get("upload").isSome()) {
                up = mcpDiagNumeric(root.get("upload") ?? json.Null)
            }
            let csec = HashMap<String, Any>()
            csec.add("active", conns.size)
            csec.add("download_total", down)
            csec.add("upload_total", up)
            out.add("connections", csec)
            if (conns.size > mcpDiagnoseConnWarn) {
                flags.add("connection_pileup")
            }
        }
    } else {
        errors.add("connections: ${connections.err}")
        flags.add("connections_unavailable")
    }

    out.add("rule_target", ruleTarget)
    if (rule.ok) {
        let parsedOpt = mcpParseJson(rule.body)
        if (parsedOpt.isNone()) {
            errors.add("rule_match: response is not json")
            flags.add("rule_match_unavailable")
        } else {
            out.add("rule_match", parsedOpt.getOrThrow())
        }
    } else {
        errors.add("rule_match: ${rule.err}")
        flags.add("rule_match_unavailable")
    }

    let health = HashMap<String, Any>()
    if (errors.size > 0) {
        health.add("status", "degraded")
    } else if (flags.size > 0) {
        health.add("status", "warn")
    } else {
        health.add("status", "ok")
    }
    health.add("flags", flags)
    out.add("health", health)
    out.add("ok", errors.size == 0)
    if (errors.size > 0) {
        out.add("errors", errors)
    }
    return out
}

// 14. clashic_diagnose：单次只读诊断，串行聚合 /version、/memory、/proxies、/connections 与规则干跑。
func toolDiagnose(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    var host = mcpTrimStr(mcpArgString(args, "host"))
    let dstIp = mcpTrimStr(mcpArgString(args, "dst_ip"))
    let srcIp = mcpTrimStr(mcpArgString(args, "src_ip"))
    let process = mcpTrimStr(mcpArgString(args, "process"))
    if (host == "" && dstIp == "") {
        host = mcpDiagnoseDefaultHost
    }
    let dstPort = mcpArgInt(args, "dst_port", 443)
    if (dstPort < 0 || dstPort > 65535) {
        return (mcpErrorObject("invalid dst_port: ${dstPort} (must be 0..65535)"), true)
    }
    var network = utils.ToLower(mcpTrimStr(mcpArgString(args, "network")))
    if (network == "") {
        network = "tcp"
    }
    if (network != "tcp" && network != "udp") {
        return (mcpErrorObject("invalid network: ${network} (use tcp or udp)"), true)
    }
    let ruleBody = HashMap<String, Any>()
    let ruleTarget = HashMap<String, Any>()
    if (host != "") {
        ruleBody.add("host", host)
        ruleTarget.add("host", host)
    }
    if (dstIp != "") {
        ruleBody.add("dst_ip", dstIp)
        ruleTarget.add("dst_ip", dstIp)
    }
    if (srcIp != "") {
        ruleBody.add("src_ip", srcIp)
        ruleTarget.add("src_ip", srcIp)
    }
    if (process != "") {
        ruleBody.add("process", process)
        ruleTarget.add("process", process)
    }
    ruleBody.add("dst_port", dstPort)
    ruleBody.add("network", network)
    ruleTarget.add("dst_port", dstPort)
    ruleTarget.add("network", network)

    let vres = ctx.target.httpRequest(ctx.secret, "GET", "/version", "", mcpDefaultTimeoutMs)
    let mres = ctx.target.httpReadNdjson(ctx.secret, "/memory", 2, 2200)
    let pres = ctx.target.httpRequest(ctx.secret, "GET", "/proxies", "", mcpDefaultTimeoutMs)
    let cres = ctx.target.httpRequest(ctx.secret, "GET", "/connections", "", mcpDefaultTimeoutMs)
    let rres = ctx.target.httpRequest(ctx.secret, "POST", "/rules/match", json.MarshalNoEscapeHTML(ruleBody), mcpDefaultTimeoutMs)
    let summary = buildDiagnoseSummary(
        mcpDiagFromHttp(vres),
        mcpDiagFromNdjson(mres),
        mcpDiagFromHttp(pres),
        mcpDiagFromHttp(cres),
        mcpDiagFromHttp(rres),
        ruleTarget
    )
    let allOk = ((summary.get("ok") ?? json.Null) as Bool) ?? false
    return (summary, !allOk)
}

// 1. clashic_get_status：GET /version + GET /memory（最多 2 行、2200 ms 窗口后即断连）。
func toolGetStatus(ctx: McpContext): (Any, Bool) {
    let out = mcpOkObject()
    let errors = ArrayList<Any>()
    let ver = ctx.target.httpRequest(ctx.secret, "GET", "/version", "", mcpDefaultTimeoutMs)
    if (ver.ok()) {
        out.add("version", mcpJsonOrText(ver.body))
    } else {
        errors.add("version: ${ver.failText()}")
    }
    let mem = ctx.target.httpReadNdjson(ctx.secret, "/memory", 2, 2200)
    if (mem.ok()) {
        // /memory 现首帧即实时 VmRSS；仍优先取第 2 行（最新采样），单行流则取第 1 行。
        var picked = ""
        var lineNo: Int64 = 0
        if (mem.lines.size >= 2) {
            picked = mem.lines[1]
            lineNo = 2
        } else if (mem.lines.size == 1) {
            picked = mem.lines[0]
            lineNo = 1
        }
        if (picked != "") {
            out.add("memory", mcpJsonOrText(picked))
            out.add("memory_line", lineNo)
            out.add("memory_lines", mem.lines.size)
            if (mem.truncated) {
                out.add("memory_truncated", true)
            }
        } else {
            errors.add("memory: empty stream")
        }
    } else {
        errors.add("memory: ${mem.failText()}")
    }
    if (errors.size > 0) {
        out.add("ok", false)
        out.add("errors", errors)
        return (out, true)
    }
    return (out, false)
}

// 2. clashic_list_proxies：键升序截断（默认 200，上限 500）。
func toolListProxies(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let limit = mcpClamp(mcpArgInt(args, "limit", 200), 1, 500)
    let res = ctx.target.httpRequest(ctx.secret, "GET", "/proxies", "", mcpDefaultTimeoutMs)
    if (!res.ok()) {
        return (mcpErrorObject("list proxies failed: ${res.failText()}"), true)
    }
    let parsedOpt = mcpParseJson(res.body)
    if (parsedOpt.isNone()) {
        return (mcpErrorObject("list proxies failed: response is not json"), true)
    }
    let root = mcpAsObject(parsedOpt.getOrThrow())
    let proxies = mcpAsObject(root.get("proxies") ?? json.Null)
    let nameList = ArrayList<String>()
    for (k in proxies.keys()) {
        nameList.add(k)
    }
    let names = nameList.toArray()
    json.SortKeysAsc(names)
    let total = names.size
    let items = ArrayList<Any>()
    var i: Int64 = 0
    while (i < total && i < limit) {
        let n = names[i]
        let entry = mcpAsObject(proxies.get(n) ?? json.Null)
        let row = HashMap<String, Any>()
        row.add("name", n)
        for (field in mcpProxyFields) {
            let fvOpt = entry.get(field)
            if (fvOpt.isSome()) {
                let fv = fvOpt.getOrThrow()
                if (field == "history") {
                    row.add(field, mcpTrimHistory(fv))
                } else {
                    row.add(field, fv)
                }
            }
        }
        items.add(row)
        i += 1
    }
    let out = mcpOkObject()
    out.add("total", total)
    out.add("count", items.size)
    out.add("truncated", total > limit)
    out.add("proxies", items)
    return (out, false)
}

// 3. clashic_delay_test：timeout 单位毫秒（proxies.cj:172），读超时 = timeout + 3000。
func toolDelayTest(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let name = mcpArgString(args, "name")
    if (name == "") {
        return (mcpErrorObject("parameter name is required"), true)
    }
    let urlArg = mcpArgString(args, "url")
    let testUrl = if (urlArg == "") { mcpDefaultDelayUrl } else { urlArg }
    let timeoutMs = mcpClamp(mcpArgInt(args, "timeout_ms", 5000), 500, 30000)
    let restPath = "/proxies/${percentEncodeSegment(name)}/delay?url=${percentEncodeQuery(testUrl)}&timeout=${timeoutMs}"
    let res = ctx.target.httpRequest(ctx.secret, "GET", restPath, "", timeoutMs + 3000)
    let out = HashMap<String, Any>()
    out.add("name", name)
    out.add("status", res.status)
    if (!res.ok()) {
        out.add("ok", false)
        out.add("error", "delay test failed: ${res.failText()}")
        return (out, true)
    }
    let parsed = mcpAsObject(mcpParseJson(res.body) ?? json.Null)
    let delayOpt = (parsed.get("delay") ?? json.Null) as Int64
    if (delayOpt.isSome()) {
        out.add("ok", true)
        out.add("delay", delayOpt.getOrThrow())
        return (out, false)
    }
    out.add("ok", false)
    out.add("error", "delay field missing in response")
    return (out, true)
}

// 4. clashic_list_connections：limit 默认 100 上限 500，host_filter 大小写不敏感子串。
func toolListConnections(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let limit = mcpClamp(mcpArgInt(args, "limit", 100), 1, 500)
    let filter = utils.ToLower(mcpArgString(args, "host_filter"))
    let res = ctx.target.httpRequest(ctx.secret, "GET", "/connections", "", mcpDefaultTimeoutMs)
    if (!res.ok()) {
        return (mcpErrorObject("list connections failed: ${res.failText()}"), true)
    }
    let parsedOpt = mcpParseJson(res.body)
    if (parsedOpt.isNone()) {
        return (mcpErrorObject("list connections failed: response is not json"), true)
    }
    let root = mcpAsObject(parsedOpt.getOrThrow())
    let conns = (root.get("connections") ?? json.Null) as ArrayList<Any> ?? ArrayList<Any>()
    stripConnectionMetadata(conns)
    let kept = ArrayList<Any>()
    for (c in conns) {
        if (kept.size >= limit) {
            break
        }
        if (filter != "" && !mcpConnectionMatchesHost(c, filter)) {
            continue
        }
        kept.add(c)
    }
    let out = mcpOkObject()
    out.add("total", conns.size)
    out.add("downloadTotal", root.get("download") ?? Int64(0))
    out.add("uploadTotal", root.get("upload") ?? Int64(0))
    out.add("count", kept.size)
    out.add("truncated", conns.size > kept.size)
    out.add("connections", kept)
    return (out, false)
}

func mcpConnectionMatchesHost(conn: Any, filter: String): Bool {
    let m = mcpAsObject(conn)
    let md = mcpAsObject(m.get("metadata") ?? json.Null)
    let host = utils.ToLower((md.get("host") ?? json.Null) as String ?? "")
    let destinationIp = utils.ToLower((md.get("destinationIP") ?? json.Null) as String ?? "")
    return host.contains(filter) || destinationIp.contains(filter)
}

// 5. clashic_tail_logs：短窗口有界抓行后即断连。
func toolTailLogs(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let maxLines = mcpClamp(mcpArgInt(args, "max_lines", 50), 1, 200)
    let waitMs = mcpClamp(mcpArgInt(args, "wait_ms", 3000), 200, 10000)
    var restPath = "/logs?format=structured"
    let levelArg = mcpArgString(args, "level")
    if (levelArg != "") {
        let normalized = mcpNormalizeLogLevel(levelArg)
        if (normalized == "") {
            return (mcpErrorObject("invalid level: ${levelArg} (use debug|info|warning|error|silent)"), true)
        }
        restPath = "${restPath}&level=${percentEncodeQuery(normalized)}"
    }
    let res = ctx.target.httpReadNdjson(ctx.secret, restPath, maxLines, waitMs)
    if (!res.ok()) {
        return (mcpErrorObject("tail logs failed: ${res.failText()}"), true)
    }
    let lines = ArrayList<Any>()
    for (l in res.lines) {
        lines.add(mcpJsonOrText(l))
    }
    let out = mcpOkObject()
    out.add("count", lines.size)
    out.add("window_only", true)
    out.add("truncated", res.truncated)
    out.add("logs", lines)
    return (out, false)
}

// ParseLogLevel 只吃 debug|info|warning|error|silent（不认 warn）。
public func mcpNormalizeLogLevel(raw: String): String {
    let l = utils.ToLower(mcpTrimStr(raw))
    if (l == "warn") {
        return "warning"
    }
    if (l == "fatal" || l == "panic") {
        return "error"
    }
    if (l == "trace") {
        return "debug"
    }
    if (l == "debug" || l == "info" || l == "warning" || l == "error" || l == "silent") {
        return l
    }
    return ""
}

// 6. clashic_get_raana_report
func toolRaanaReport(ctx: McpContext): (Any, Bool) {
    let res = ctx.target.httpRequest(ctx.secret, "GET", "/raana/report", "", mcpDefaultTimeoutMs)
    if (!res.ok()) {
        return (mcpErrorObject("raana report failed: ${res.failText()}"), true)
    }
    let out = mcpOkObject()
    out.add("status", res.status)
    out.add("truncated", res.truncated)
    out.add("report", mcpJsonOrText(res.body))
    return (out, false)
}

// path（≤4 MiB）或 yaml 二选一；BOM 与 runStandalone 同口径剥掉。
func mcpReadYamlBytes(args: HashMap<String, Any>): (Option<Array<Byte>>, String) {
    let path = mcpArgString(args, "path")
    let yaml = mcpArgString(args, "yaml")
    if (path != "" && yaml != "") {
        return (None, "parameters path and yaml are mutually exclusive")
    }
    if (path == "" && yaml == "") {
        return (None, "either path or yaml is required")
    }
    if (yaml != "") {
        return (Some(yaml.toArray()), "")
    }
    if (!path.startsWith("/")) {
        return (None, "path must be absolute")
    }
    let (raw, re) = readConfigBytes(path)
    if (re.isSome()) {
        return (None, "read config failed")
    }
    if (raw.size > mcpMaxConfigBytes) {
        return (None, "config file exceeds ${mcpMaxConfigBytes} bytes")
    }
    let cleanRaw = if (raw.size >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF) {
        raw[3..raw.size]
    } else {
        raw
    }
    return (Some(cleanRaw), "")
}

// 进程内预检：config.Parse 本体也会 throw（它只收了 UnmarshalClashConfig 的元组）⇒ 两层都收。
func mcpPreflight(buf: Array<Byte>): (Bool, String) {
    var failed = false
    var errText = ""
    try {
        let (cfgOpt, err) = config.Parse(buf)
        if (err.isSome()) {
            failed = true
            errText = err.getOrThrow().message
        } else if (cfgOpt.isNone()) {
            failed = true
            errText = "parser returned no config"
        }
    } catch (e: Exception) {
        failed = true
        errText = e.message
    }
    return (!failed, errText)
}

// 7. clashic_validate_config（零网络）：失败也是 isError:false 的结构化结果。
func toolValidateConfig(args: HashMap<String, Any>): (Any, Bool) {
    let (bytesOpt, readErr) = mcpReadYamlBytes(args)
    let out = HashMap<String, Any>()
    if (readErr != "") {
        out.add("valid", false)
        out.add("error", readErr)
        return (out, false)
    }
    let (passed, why) = mcpPreflight(bytesOpt.getOrThrow())
    if (!passed) {
        out.add("valid", false)
        out.add("error", why)
        return (out, false)
    }
    out.add("valid", true)
    out.add("report", mcpJsonOrText(config.GetLatestReportJson()))
    return (out, false)
}

// 8. clashic_select_proxy
func toolSelectProxy(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let group = mcpArgString(args, "group")
    let node = mcpArgString(args, "node")
    if (group == "" || node == "") {
        return (mcpErrorObject("parameters group and node are required"), true)
    }
    let bodyMap = HashMap<String, Any>()
    bodyMap.add("name", node)
    let res = ctx.target.httpRequest(
        ctx.secret,
        "PUT",
        "/proxies/${percentEncodeSegment(group)}",
        mcpMarshal(bodyMap),
        mcpDefaultTimeoutMs
    )
    if (!res.ok()) {
        return (mcpErrorObject("select proxy failed: ${res.failText()}"), true)
    }
    let out = mcpOkObject()
    out.add("group", group)
    out.add("node", node)
    out.add("status", res.status)
    return (out, false)
}

// 9. clashic_set_mode：严格三值，非法则本地拒绝且零请求。
func toolSetMode(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let mode = mcpArgString(args, "mode")
    if (mode != "rule" && mode != "global" && mode != "direct") {
        return (mcpErrorObject("invalid mode: ${mode} (only rule|global|direct are accepted)"), true)
    }
    let bodyMap = HashMap<String, Any>()
    bodyMap.add("mode", mode)
    let res = ctx.target.httpRequest(
        ctx.secret,
        "PATCH",
        "/configs",
        mcpMarshal(bodyMap),
        mcpDefaultTimeoutMs
    )
    if (!res.ok()) {
        return (mcpErrorObject("set mode failed: ${res.failText()}"), true)
    }
    let out = mcpOkObject()
    out.add("mode", mode)
    out.add("status", res.status)
    return (out, false)
}

// 10. clashic_close_connections：无 id 全清，有 id 单删。
func toolCloseConnections(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let id = mcpArgString(args, "id")
    var restPath = "/connections"
    var label = "all"
    if (id != "") {
        restPath = "/connections/${percentEncodeSegment(id)}"
        label = id
    }
    let res = ctx.target.httpRequest(ctx.secret, "DELETE", restPath, "", mcpDefaultTimeoutMs)
    if (!res.ok()) {
        return (mcpErrorObject("close connections failed: ${res.failText()}"), true)
    }
    let out = mcpOkObject()
    out.add("closed", label)
    out.add("status", res.status)
    return (out, false)
}

// 11. clashic_reload_config：第一闸 --allow-reload，第二闸进程内预检，双过才 PUT /configs。
func toolReloadConfig(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    if (!ctx.allowReload) {
        return (mcpErrorObject("reload disabled: start clashic-core mcp with --allow-reload"), true)
    }
    let pathArg = mcpArgString(args, "path")
    let yamlArg = mcpArgString(args, "yaml")
    let (bytesOpt, readErr) = mcpReadYamlBytes(args)
    if (readErr != "") {
        return (mcpErrorObject(readErr), true)
    }
    let buf = bytesOpt.getOrThrow()
    let (passed, why) = mcpPreflight(buf)
    if (!passed) {
        let out = mcpErrorObject("preflight failed: ${why}")
        out.add("applied", false)
        return (out, true)
    }
    let bodyMap = HashMap<String, Any>()
    if (pathArg != "") {
        bodyMap.add("path", pathArg)
    } else {
        bodyMap.add("payload", String.fromUtf8(buf))
    }
    var restPath = "/configs"
    if (mcpArgBool(args, "force", false)) {
        restPath = "/configs?force=true"
    }
    let res = ctx.target.httpRequest(ctx.secret, "PUT", restPath, mcpMarshal(bodyMap), mcpDefaultTimeoutMs)
    if (!res.ok()) {
        return (mcpErrorObject("reload failed: ${res.failText()}"), true)
    }
    let out = mcpOkObject()
    out.add("applied", true)
    out.add("preflight", "passed")
    out.add("payload_bytes", buf.size)
    out.add("source", if (yamlArg != "") { "yaml" } else { "path" })
    if (pathArg != "") {
        out.add("path", pathArg)
    }
    out.add("status", res.status)
    return (out, false)
}

// ---- tools/list 定义面（顺序即工单顺序） ----

func mcpStrProp(desc: String): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    m.add("type", "string")
    m.add("description", desc)
    return m
}

func mcpIntProp(desc: String, minimum: Int64, maximum: Int64, def: Int64): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    m.add("type", "integer")
    m.add("description", desc)
    m.add("minimum", minimum)
    m.add("maximum", maximum)
    m.add("default", def)
    return m
}

func mcpBoolProp(desc: String): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    m.add("type", "boolean")
    m.add("description", desc)
    return m
}

func mcpEnumProp(desc: String, values: ArrayList<String>): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    m.add("type", "string")
    m.add("description", desc)
    let enumList = ArrayList<Any>()
    for (v in values) {
        enumList.add(v)
    }
    m.add("enum", enumList)
    return m
}

func mcpStrList(joined: String): ArrayList<String> {
    let l = ArrayList<String>()
    if (joined != "") {
        for (n in joined.split(",")) {
            let t = mcpTrimStr(n)
            if (t != "") {
                l.add(t)
            }
        }
    }
    return l
}

func mcpToolDef(name: String, desc: String, props: HashMap<String, Any>, required: ArrayList<String>): HashMap<String, Any> {
    let reqList = ArrayList<Any>()
    for (r in required) {
        reqList.add(r)
    }
    let schema = HashMap<String, Any>()
    schema.add("type", "object")
    schema.add("properties", props)
    schema.add("required", reqList)
    schema.add("additionalProperties", false)
    let t = HashMap<String, Any>()
    t.add("name", name)
    t.add("description", desc)
    t.add("inputSchema", schema)
    return t
}

public func mcpToolDefs(): ArrayList<Any> {
    let tools = ArrayList<Any>()

    tools.add(mcpToolDef("clashic_get_status",
        "Read-only kernel liveness: aggregates GET /version and the bounded GET /memory NDJSON stream (real RSS is stream line 2).",
        HashMap<String, Any>(), mcpStrList("")))

    let pProxies = HashMap<String, Any>()
    pProxies.add("limit", mcpIntProp("Max proxy entries to return", 1, 500, 200))
    tools.add(mcpToolDef("clashic_list_proxies",
        "Read-only GET /proxies with deterministic (key-sorted) truncation.",
        pProxies, mcpStrList("")))

    let pDelay = HashMap<String, Any>()
    pDelay.add("name", mcpStrProp("Proxy or proxy-group name"))
    pDelay.add("url", mcpStrProp("Test url, defaults to ${mcpDefaultDelayUrl}"))
    pDelay.add("timeout_ms", mcpIntProp("Delay timeout in milliseconds", 500, 30000, 5000))
    tools.add(mcpToolDef("clashic_delay_test",
        "Read-only reachability probe: GET /proxies/{name}/delay?url=&timeout= (timeout unit is ms).",
        pDelay, mcpStrList("name")))

    let pConns = HashMap<String, Any>()
    pConns.add("limit", mcpIntProp("Max connections to return", 1, 500, 100))
    pConns.add("host_filter", mcpStrProp("Case-insensitive substring filter on metadata.host"))
    tools.add(mcpToolDef("clashic_list_connections",
        "Read-only GET /connections; metadata.inboundUser and metadata.processPath are stripped before redaction.",
        pConns, mcpStrList("")))

    let pLogs = HashMap<String, Any>()
    pLogs.add("level", mcpEnumProp("Minimum log level", mcpStrList("debug,info,warning,error,silent")))
    pLogs.add("max_lines", mcpIntProp("Max log lines to capture", 1, 200, 50))
    pLogs.add("wait_ms", mcpIntProp("Max capture window in ms", 200, 10000, 3000))
    tools.add(mcpToolDef("clashic_tail_logs",
        "Read-only bounded window of GET /logs?format=structured; the reply only covers that window (window_only=true).",
        pLogs, mcpStrList("")))

    tools.add(mcpToolDef("clashic_get_raana_report",
        "Read-only GET /raana/report (configuration translation report).",
        HashMap<String, Any>(), mcpStrList("")))

    let pValidate = HashMap<String, Any>()
    pValidate.add("path", mcpStrProp("Absolute path to a config file (max 4 MiB)"))
    pValidate.add("yaml", mcpStrProp("Inline config yaml"))
    tools.add(mcpToolDef("clashic_validate_config",
        "Zero-network preflight: parse a yaml string or a file path in-process and report the translation result.",
        pValidate, mcpStrList("")))

    let pSelect = HashMap<String, Any>()
    pSelect.add("group", mcpStrProp("Proxy group name"))
    pSelect.add("node", mcpStrProp("Target node name"))
    tools.add(mcpToolDef("clashic_select_proxy",
        "Controlled write: PUT /proxies/{group} with body {\"name\": node}.",
        pSelect, mcpStrList("group,node")))

    let pMode = HashMap<String, Any>()
    pMode.add("mode", mcpEnumProp("Operating mode", mcpStrList("rule,global,direct")))
    tools.add(mcpToolDef("clashic_set_mode",
        "Controlled write: PATCH /configs with {\"mode\": mode}; mode must be exactly rule, global or direct.",
        pMode, mcpStrList("mode")))

    let pClose = HashMap<String, Any>()
    pClose.add("id", mcpStrProp("Connection id; omit to close every connection"))
    tools.add(mcpToolDef("clashic_close_connections",
        "Controlled write: DELETE /connections/{id}, or DELETE /connections when id is omitted.",
        pClose, mcpStrList("")))

    let pReload = HashMap<String, Any>()
    pReload.add("path", mcpStrProp("Absolute path to a config file (max 4 MiB)"))
    pReload.add("yaml", mcpStrProp("Inline config yaml"))
    pReload.add("force", mcpBoolProp("Append force=true to the reload request"))
    tools.add(mcpToolDef("clashic_reload_config",
        "Gated write: requires --allow-reload AND a passing in-process config.Parse preflight before PUT /configs[?force=true].",
        pReload, mcpStrList("")))

    let pMatch = HashMap<String, Any>()
    pMatch.add("host", mcpStrProp("Target hostname (host or dst_ip is required)"))
    pMatch.add("dst_ip", mcpStrProp("Target IP address (host or dst_ip is required)"))
    pMatch.add("dst_port", mcpIntProp("Target port", 0, 65535, 443))
    pMatch.add("network", mcpEnumProp("Network protocol (default tcp)", mcpStrList("tcp,udp")))
    pMatch.add("src_ip", mcpStrProp("Optional source IP address"))
    pMatch.add("process", mcpStrProp("Optional process name for PROCESS-NAME rules"))
    tools.add(mcpToolDef("clashic_match_rule",
        "Read-only dry-run POST /rules/match: returns matched rule and expanded proxy chain without dialing.",
        pMatch, mcpStrList("")))

    let pGroupDelay = HashMap<String, Any>()
    pGroupDelay.add("name", mcpStrProp("Proxy group name"))
    pGroupDelay.add("url", mcpStrProp("Test url, defaults to ${mcpDefaultDelayUrl}"))
    pGroupDelay.add("timeout_ms", mcpIntProp("Delay timeout in milliseconds", 500, 30000, 5000))
    pGroupDelay.add("expected", mcpStrProp("Optional expected HTTP status expression, e.g. 204"))
    tools.add(mcpToolDef("clashic_group_delay_test",
        "Read-only batch reachability probe: GET /group/{name}/delay?url=&timeout=[&expected=].",
        pGroupDelay, mcpStrList("name")))

    let pDiag = HashMap<String, Any>()
    pDiag.add("host", mcpStrProp("Optional rule dry-run hostname (defaults to ${mcpDiagnoseDefaultHost})"))
    pDiag.add("dst_ip", mcpStrProp("Optional rule dry-run destination IP"))
    pDiag.add("dst_port", mcpIntProp("Rule dry-run target port", 0, 65535, 443))
    pDiag.add("network", mcpEnumProp("Rule dry-run network protocol (default tcp)", mcpStrList("tcp,udp")))
    pDiag.add("src_ip", mcpStrProp("Optional source IP for the rule dry-run"))
    pDiag.add("process", mcpStrProp("Optional process name for the rule dry-run"))
    tools.add(mcpToolDef("clashic_diagnose",
        "Read-only one-shot diagnostics: serially aggregates GET /version, /memory, /proxies (group current node + recent delays), /connections totals and POST /rules/match dry-run into a structured health summary with anomaly flags.",
        pDiag, mcpStrList("")))

    return tools
}

// 12. clashic_match_rule：只读干跑 POST /rules/match。
func toolMatchRule(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let host = mcpTrimStr(mcpArgString(args, "host"))
    let dstIp = mcpTrimStr(mcpArgString(args, "dst_ip"))
    let srcIp = mcpTrimStr(mcpArgString(args, "src_ip"))
    let process = mcpTrimStr(mcpArgString(args, "process"))
    if (host == "" && dstIp == "") {
        return (mcpErrorObject("host or dst_ip is required"), true)
    }
    let dstPort = mcpArgInt(args, "dst_port", 443)
    if (dstPort < 0 || dstPort > 65535) {
        return (mcpErrorObject("invalid dst_port: ${dstPort} (must be 0..65535)"), true)
    }
    var network = utils.ToLower(mcpTrimStr(mcpArgString(args, "network")))
    if (network == "") {
        network = "tcp"
    }
    if (network != "tcp" && network != "udp") {
        return (mcpErrorObject("invalid network: ${network} (use tcp or udp)"), true)
    }
    let body = HashMap<String, Any>()
    if (host != "") { body.add("host", host) }
    if (dstIp != "") { body.add("dst_ip", dstIp) }
    if (srcIp != "") { body.add("src_ip", srcIp) }
    if (process != "") { body.add("process", process) }
    body.add("dst_port", dstPort)
    body.add("network", network)
    let res = ctx.target.httpRequest(ctx.secret, "POST", "/rules/match", json.MarshalNoEscapeHTML(body), mcpDefaultTimeoutMs)
    if (!res.ok()) {
        return (mcpErrorObject("match rule failed: ${res.failText()}"), true)
    }
    return (mcpJsonOrText(res.body), false)
}

// 13. clashic_group_delay_test：批量测速 GET /group/{name}/delay。
func toolGroupDelayTest(args: HashMap<String, Any>, ctx: McpContext): (Any, Bool) {
    let name = mcpTrimStr(mcpArgString(args, "name"))
    if (name == "") {
        return (mcpErrorObject("missing required argument: name"), true)
    }
    let urlArg = mcpTrimStr(mcpArgString(args, "url"))
    let testUrl = if (urlArg == "") { mcpDefaultDelayUrl } else { urlArg }
    let timeoutMs = mcpClamp(mcpArgInt(args, "timeout_ms", 5000), 500, 30000)
    let expected = mcpTrimStr(mcpArgString(args, "expected"))
    var path = "/group/${percentEncodeSegment(name)}/delay?url=${percentEncodeQuery(testUrl)}&timeout=${timeoutMs}"
    if (expected != "") {
        path = "${path}&expected=${percentEncodeQuery(expected)}"
    }
    let res = ctx.target.httpRequest(ctx.secret, "GET", path, "", timeoutMs + 2000)
    if (!res.ok()) {
        return (mcpErrorObject("group delay test failed: ${res.failText()}"), true)
    }
    return (mcpJsonOrText(res.body), false)
}

func toolListPayload(): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    m.add("tools", mcpToolDefs())
    return m
}

// ============================ 段 6：stdio 主循环 ============================

public func newMcpContext(controller: String, secret: String, allowReload: Bool): (Option<McpContext>, String) {
    let (targetOpt, gateErr) = validateLoopbackController(controller)
    if (gateErr != "") {
        return (None, gateErr)
    }
    if (targetOpt.isNone()) {
        return (None, "controller rejected by loopback gate")
    }
    let ctx = McpContext(
        target: targetOpt.getOrThrow(),
        secret: secret,
        allowReload: allowReload,
        controllerUrl: controller
    )
    return (Some(ctx), "")
}

public func runMcp(args: Array<String>): Unit {
    // 第一道守卫：mutsumi_log 的 printLog 直写 stdout，进程内预检会打日志 ⇒ 早于任何 Parse 静默。
    log.SetLevel(log.LogLevel.SILENT)
    let (optsOpt, argErr) = parseMcpArgs(args)
    if (let Some(msg) <- argErr) {
        mcpErr("clashic-core mcp: ${msg}")
        env.exit(2)
    }
    if (optsOpt.isNone()) {
        mcpErr("clashic-core mcp: no usable options")
        env.exit(2)
    }
    let opts = optsOpt.getOrThrow()
    let (ctxOpt, gateErr) = newMcpContext(opts.controller, opts.secret, opts.allowReload)
    if (gateErr != "" || ctxOpt.isNone()) {
        mcpErr("clashic-core mcp: ${gateErr}")
        env.exit(2)
    }
    let ctx = ctxOpt.getOrThrow()
    let reloadText = if (ctx.allowReload) { "enabled" } else { "disabled" }
    mcpErr("clashic-core mcp: stdio loop bound to ${ctx.target.hostHeader}, reload ${reloadText}")
    let reader = env.getStdIn()
    var atEof = false
    while (!atEof) {
        let lineOpt = reader.readln()
        if (lineOpt.isNone()) {
            atEof = true
        } else {
            let frame = handleRpcLine(lineOpt.getOrThrow(), ctx)
            if (let Some(f) <- frame) {
                mcpWriteFrame(f)
            }
        }
    }
    env.exit(0)
}
