package mutsumi_core.component.resource

// 最小 HTTP/1.1 GET 客户端（对齐上游 component/http 的必要子集，用于 HTTPVehicle）。
//
// 范围：http/https（component/tls 客户端，系统 CA + SNI）、重定向（最多 10 跳）、
// Content-Length / chunked / EOF 三种 body、超时（连接 deadline）、sizeLimit 截断、
// 可选 proxy 名（component/proxydialer → constant.Dialer）。
// [-]：ETag/If-None-Match 缓存（cachefile 未承载 ETagWithHash）、HTTP/2、gzip、
// 连接复用（Connection: close 一次性请求）、mTLS/指纹伪装。

import std.collection.{ArrayList, HashMap}
import std.convert.*
import std.time.DateTime

import mutsumi_base.common.context
import mutsumi_base.common.io
import mutsumi_base.common.net
import mutsumi_base.common.url
import mutsumi_core.component.dialer
import mutsumi_core.component.proxydialer
import mutsumi_core.component.tls
import mutsumi_contract.constant
import mutsumi_core.tunnel

let maxRedirects: Int64 = 10
let maxHeaderBytes: Int64 = 64 * 1024
public let DEFAULT_MAX_HTTP_RESPONSE_BYTES: Int64 = 64 * 1024 * 1024

func effectiveSizeLimit(sizeLimit: Int64): Int64 {
    if (sizeLimit > 0) {
        return sizeLimit
    }
    return DEFAULT_MAX_HTTP_RESPONSE_BYTES
}

// 对齐上游 component/http/http.go:75：资源下载用的 http.Transport 带
// TLSHandshakeTimeout=10s。本端握手原先只继承 dialFor 里那条请求级 deadline
// （:97/:106），即请求预算多大握手就能挂多久——provider/ruleset 传的是分钟级，
// 实测"只 accept 不回 TLS 记录"的服务端能把一次下载挂满 60s 预算（上游 10s 断），
// 超时配得再大就是永久挂住。所以这里给握手单独钉 10s。
let tlsHandshakeTimeoutMs: Int64 = 10000

// HttpResponse：状态码/原因短语/小写头名/原始 body。
public class HttpResponse {
    public let StatusCode: Int64
    public let StatusText: String
    public let Headers: HashMap<String, String>
    public let Body: Array<Byte>

    public init(statusCode: Int64, statusText: String, headers: HashMap<String, String>, body: Array<Byte>) {
        this.StatusCode = statusCode
        this.StatusText = statusText
        this.Headers = headers
        this.Body = body
    }
}

func nowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

// readHttpLine：读 CRLF 结尾的一行（不含 CRLF）；超 64KB 头预算报错。
func readHttpLine(r: io.Reader, budget: ArrayList<Int64>): (String, Option<Exception>) {
    let out = ArrayList<Byte>()
    let one = Array<Byte>(1, repeat: 0)
    while (true) {
        let (n, err) = r.Read(one, 0, 1)
        if (err.isSome()) {
            return ("", err)
        }
        if (n == 0) {
            return ("", Some(Exception("http: unexpected EOF in header")))
        }
        budget[0] += 1
        if (budget[0] > maxHeaderBytes) {
            return ("", Some(Exception("http: header too large")))
        }
        if (one[0] == 13) {
            let (n2, e2) = r.Read(one, 0, 1)
            if (e2.isSome() || n2 == 0) {
                return ("", Some(Exception("http: malformed header line")))
            }
            if (one[0] == 10) {
                return (String.fromUtf8(out.toArray()), None)
            }
            out.add(13)
            out.add(one[0])
            continue
        }
        out.add(one[0])
    }
    return ("", Some(Exception("http: unreachable")))
}

// dialFor：proxy 为空 → dialer 直连；否则 proxydialer.NewByName（Proxy 名）。
func dialFor(proxyName: String, network: String, address: String,
    timeoutMs: Int64, ctx: context.Context): (Option<net.Conn>, Option<Exception>) {
    if (ctx.Done()) {
        return (None, Some(ctx.Err() ?? context.CanceledError))
    }
    if (proxyName != "") {
        let d: constant.Dialer = proxydialer.NewByName(proxyName, tunnel.Tunnel)
        let c = try {
            d.DialContext(ctx, network, address)
        } catch (e: Exception) {
            return (None, Some(e))
        }
        c.SetDeadline(nowMs() + timeoutMs)
        return (Some(c), None)
    }
    let d = dialer.NewDialer(Array<dialer.DialOption>())
    let (c, err) = d.DialContext(ctx, network, address)
    if (err.isSome() || c.isNone()) {
        return (None, err)
    }
    let conn = c.getOrThrow()
    conn.SetDeadline(nowMs() + timeoutMs)
    return (Some(conn), None)
}

// schemeHostPort：URL → (scheme, host, port, pathWithQuery)。
func targetOf(u: url.URL): (String, String, String, String) {
    let scheme = if (u.scheme == "") { "http" } else { u.scheme.toAsciiLower() }
    let host = u.Hostname()
    var port = u.Port()
    if (port == "") {
        port = if (scheme == "https") { "443" } else { "80" }
    }
    var path = u.path
    if (path == "") {
        path = "/"
    }
    if (u.rawQuery != "") {
        path = path + "?" + u.rawQuery
    }
    return (scheme, host, port, path)
}

// resolveRedirect：绝对/协议相对/根相对/相对路径 → 绝对 URL。
func resolveRedirect(base: url.URL, loc: String): String {
    let (scheme, host, port, _) = targetOf(base)
    let hostPort = if ((scheme == "http" && port == "80") || (scheme == "https" && port == "443")) {
        host
    } else {
        "${host}:${port}"
    }
    if (loc.startsWith("http://") || loc.startsWith("https://")) {
        return loc
    }
    if (loc.startsWith("//")) {
        return "${scheme}:${loc}"
    }
    if (loc.startsWith("/")) {
        return "${scheme}://${hostPort}${loc}"
    }
    // 相对 base 目录
    var dir = base.path
    let slash = dir.lastIndexOf("/")
    if (let Some(i) <- slash) {
        dir = dir[0..(i + 1)]
    } else {
        dir = "/"
    }
    return "${scheme}://${hostPort}${dir}${loc}"
}

// readChunked：chunked body 解码；严格执行 limit 上限与 ctx 取消。
func readChunked(r: io.Reader, limit: Int64, budget: ArrayList<Int64>, ctx: context.Context): (Array<Byte>, Option<Exception>) {
    let out = ArrayList<Byte>()
    while (true) {
        if (ctx.Done()) {
            return (Array<Byte>(0, repeat: 0), Some(ctx.Err() ?? context.CanceledError))
        }
        let (sizeLine, lerr) = readHttpLine(r, budget)
        if (lerr.isSome()) {
            return (Array<Byte>(0, repeat: 0), lerr)
        }
        var sizeText = sizeLine
        let semi = sizeText.indexOf(";")
        if (let Some(i) <- semi) {
            sizeText = sizeText[0..i]
        }
        let sizeOpt = Int64.tryParse(sizeText.trimAscii(), radix: 16)
        if (sizeOpt.isNone()) {
            return (Array<Byte>(0, repeat: 0), Some(Exception("http: invalid chunk size")))
        }
        let size = sizeOpt.getOrThrow()
        if (size < 0) {
            return (Array<Byte>(0, repeat: 0), Some(Exception("http: invalid chunk size")))
        }
        if (size == 0) {
            // trailer 至空行
            while (true) {
                let (t, terr) = readHttpLine(r, budget)
                if (terr.isSome() || t == "") {
                    break
                }
            }
            return (out.toArray(), None)
        }
        if (limit > 0 && Int64(out.size) + size > limit) {
            return (Array<Byte>(0, repeat: 0), Some(Exception("http: response body exceeds limit (${Int64(out.size) + size} > ${limit})")))
        }
        let chunk = Array<Byte>(size, repeat: 0)
        let (_, rerr) = io.ReadFull(r, chunk, 0, size)
        if (rerr.isSome()) {
            return (Array<Byte>(0, repeat: 0), rerr)
        }
        for (b in chunk) {
            out.add(b)
        }
        // chunk 尾 CRLF
        let crlf = Array<Byte>(2, repeat: 0)
        let (_, cerr) = io.ReadFull(r, crlf, 0, 2)
        if (cerr.isSome()) {
            return (Array<Byte>(0, repeat: 0), cerr)
        }
    }
    return (Array<Byte>(0, repeat: 0), Some(Exception("http: unreachable")))
}

// readExactChunked：按 Content-Length 分块增量读取，避免一次性预分配大数组，并响应 ctx 取消。
func readExactChunked(r: io.Reader, totalLen: Int64, ctx: context.Context): (Array<Byte>, Option<Exception>) {
    let out = ArrayList<Byte>()
    let buf = Array<Byte>(8192, repeat: 0)
    var rem = totalLen
    while (rem > 0) {
        if (ctx.Done()) {
            return (Array<Byte>(0, repeat: 0), Some(ctx.Err() ?? context.CanceledError))
        }
        let want = if (rem > Int64(buf.size)) { Int64(buf.size) } else { rem }
        let (n, err) = r.Read(buf, 0, want)
        if (n > 0) {
            for (i in 0..n) {
                out.add(buf[i])
            }
            rem -= n
        }
        if (err.isSome()) {
            if (rem == 0 && err.getOrThrow() is io.EOFException) {
                return (out.toArray(), None)
            }
            return (Array<Byte>(0, repeat: 0), err)
        }
        if (n == 0 && rem > 0) {
            return (Array<Byte>(0, repeat: 0), Some(io.EOFException()))
        }
    }
    return (out.toArray(), None)
}

// readToEOF：无长度 body（读到 EOF），严格执行 limit 上限与 ctx 取消。
func readToEOF(r: io.Reader, limit: Int64, ctx: context.Context): (Array<Byte>, Option<Exception>) {
    let out = ArrayList<Byte>()
    let buf = Array<Byte>(8192, repeat: 0)
    while (true) {
        if (ctx.Done()) {
            return (Array<Byte>(0, repeat: 0), Some(ctx.Err() ?? context.CanceledError))
        }
        let (n, err) = r.Read(buf, 0, buf.size)
        if (n > 0) {
            if (limit > 0 && Int64(out.size) + n > limit) {
                return (Array<Byte>(0, repeat: 0), Some(Exception("http: response body exceeds limit (${Int64(out.size) + n} > ${limit})")))
            }
            for (i in 0..n) {
                out.add(buf[i])
            }
        }
        if (err.isSome()) {
            if (err.getOrThrow() is io.EOFException) {
                return (out.toArray(), None)
            }
            return (Array<Byte>(0, repeat: 0), err)
        }
        if (n == 0) {
            return (out.toArray(), None)
        }
    }
    return (Array<Byte>(0, repeat: 0), Some(Exception("http: unreachable")))
}

// writeAllConn：整块写出（循环处理短写）。
func writeAllConn(conn: net.Conn, data: Array<Byte>): Option<Exception> {
    var off: Int64 = 0
    while (off < data.size) {
        let (n, err) = conn.Write(data, off, data.size - off)
        if (err.isSome()) {
            return err
        }
        if (n <= 0) {
            return Some(Exception("http: short write"))
        }
        off += n
    }
    return None
}

// httpGet：执行一次 GET（含重定向）；失败抛异常。
public func httpGet(urlStr: String, headers: HashMap<String, String>, timeout: Duration,
    sizeLimit: Int64, proxyName: String, allowNotModified!: Bool = false,
    ctx!: context.Context = context.Background()): HttpResponse {
    var current = urlStr
    let timeoutMs = timeout.toMilliseconds()
    let effectiveLimit = effectiveSizeLimit(sizeLimit)
    for (_ in 0..(maxRedirects + 1)) {
        if (ctx.Done()) {
            throw ctx.Err() ?? context.CanceledError
        }
        let u = url.Parse(current)
        let (scheme, host, port, path) = targetOf(u)
        if (scheme != "http" && scheme != "https") {
            throw Exception("http: unsupported scheme: ${scheme}")
        }
        let (cOpt, derr) = dialFor(proxyName, "tcp", "${host}:${port}", timeoutMs, ctx)
        if (derr.isSome() || cOpt.isNone()) {
            if (derr.isSome()) {
                throw derr.getOrThrow()
            }
            throw Exception("http: dial failed")
        }
        var conn: net.Conn = cOpt.getOrThrow()
        try {
            if (scheme == "https") {
                let cfg = tls.TLSConfig()
                cfg.ServerName = host
                cfg.HandshakeTimeoutMs = tlsHandshakeTimeoutMs
                let (t, terr) = tls.Client(conn, cfg)
                if (terr.isSome() || t.isNone()) {
                    if (terr.isSome()) {
                        throw terr.getOrThrow()
                    }
                    throw Exception("http: tls handshake failed")
                }
                conn = t.getOrThrow()
                conn.SetDeadline(nowMs() + timeoutMs)
            }
            let sb = StringBuilder()
            sb.append("GET ${path} HTTP/1.1\r\n")
            let hostHeader = if (port == "80" || port == "443") { host } else { "${host}:${port}" }
            sb.append("Host: ${hostHeader}\r\n")
            sb.append("User-Agent: mihomo/1.19.34\r\n")
            sb.append("Accept: */*\r\n")
            sb.append("Connection: close\r\n")
            for (k in headers.keys()) {
                sb.append("${k}: ${headers.get(k).getOrThrow()}\r\n")
            }
            sb.append("\r\n")
            let reqBytes = sb.toString().toArray()
            let werr = writeAllConn(conn, reqBytes)
            if (werr.isSome()) {
                throw werr.getOrThrow()
            }

            let budget = ArrayList<Int64>([0])
            let (statusLine, sErr) = readHttpLine(conn, budget)
            if (sErr.isSome()) {
                throw sErr.getOrThrow()
            }
            let parts = statusLine.split(" ")
            if (parts.size < 2) {
                throw Exception("http: malformed status line")
            }
            let codeOpt = Int64.tryParse(parts[1])
            if (codeOpt.isNone()) {
                throw Exception("http: malformed status code")
            }
            let code = codeOpt.getOrThrow()
            var reason = ""
            if (parts.size >= 3) {
                reason = String.join(parts[2..parts.size], delimiter: " ")
            }
            let respHeaders = HashMap<String, String>()
            while (true) {
                let (line, herr) = readHttpLine(conn, budget)
                if (herr.isSome()) {
                    throw herr.getOrThrow()
                }
                if (line == "") {
                    break
                }
                let ci = line.indexOf(":")
                if (let Some(i) <- ci) {
                    let k = line[0..i].trimAscii().toAsciiLower()
                    let v = line[(i + 1)..line.size].trimAscii()
                    respHeaders.add(k, v)
                }
            }
            // 重定向
            if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
                match (respHeaders.get("location")) {
                    case Some(loc) =>
                        current = resolveRedirect(u, loc)
                        continue
                    case None =>
                        throw Exception("http: redirect without location")
                }
            }
            if (code == 304 && allowNotModified) {
                // 条件请求未修改：body 为空，调用方用旧 hash/缓存
                return HttpResponse(304, reason, respHeaders, Array<Byte>(0, repeat: 0))
            }
            if (code < 200 || code > 299) {
                throw Exception("http: ${code} ${reason}")
            }
            var body: Array<Byte> = Array<Byte>(0, repeat: 0)
            match (respHeaders.get("transfer-encoding")) {
                case Some(te) =>
                    if (te.toAsciiLower().contains("chunked")) {
                        let (b, berr) = readChunked(conn, effectiveLimit, budget, ctx)
                        if (berr.isSome()) {
                            throw berr.getOrThrow()
                        }
                        body = b
                    } else {
                        let (b, berr) = readToEOF(conn, effectiveLimit, ctx)
                        if (berr.isSome()) {
                            throw berr.getOrThrow()
                        }
                        body = b
                    }
                case None =>
                    match (respHeaders.get("content-length")) {
                        case Some(cl) =>
                            let clOpt = Int64.tryParse(cl)
                            if (clOpt.isNone() || clOpt.getOrThrow() < 0) {
                                throw Exception("http: invalid content-length")
                            }
                            let len = clOpt.getOrThrow()
                            if (len > effectiveLimit) {
                                throw Exception("http: response body exceeds limit (${len} > ${effectiveLimit})")
                            }
                            let (b, rerr) = readExactChunked(conn, len, ctx)
                            if (rerr.isSome()) {
                                throw rerr.getOrThrow()
                            }
                            body = b
                        case None =>
                            let (b, berr) = readToEOF(conn, effectiveLimit, ctx)
                            if (berr.isSome()) {
                                throw berr.getOrThrow()
                            }
                            body = b
                    }
            }
            return HttpResponse(code, reason, respHeaders, body)
        } finally {
            // 重定向/成功/异常都关闭本次连接（不缓存）
            try {
                conn.Close()
            } catch (_: Exception) {
                ()
            }
        }
    }
    throw Exception("http: too many redirects")
}