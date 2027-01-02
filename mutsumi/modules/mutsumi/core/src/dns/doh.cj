// DNS over HTTPS 客户端（对照 mihomo dns/doh.go，第三十四批复活）。
//
// 实现要点：
//   - RFC 8484：HTTP GET + "?dns=" base64url(RawURLEncoding 无填充) 查询参数；
//     wire 层 DNS ID 置 0（缓存友好），应答 Id 校验后恢复原值
//   - 手写 HTTP/1.1 客户端（Connection: close，单次连接不复用）
//   - TLS：mutsumi_core.component.tls.Client（批 32 上线），SNI=URL hostname
//
// 差异（[-]）：
//   - 上游 net/http + HTTP/2 连接复用/HTTP/3(QUIC) 未移植：本实现固定
//     HTTP/1.1 + Connection: close，preferH3/h3 参数解析后忽略
//   - ca.GetTLSConfig 未移植：直接构造 TLSConfig（含批 106 name-cert-verify）
//   - 上游 dialTimeout=10s 同时喂给拨号 ctx 与 http.Transport.TLSHandshakeTimeout；
//     本端拨号 ctx 侧沿用调用方，握手侧用同名常量 DoHDialTimeoutMs（批 153）
package mutsumi_core.dns

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.io
import mutsumi_base.common.net
import mutsumi_base.common.pool
import mutsumi_base.common.singleflight
import mutsumi_base.common.url
import mutsumi_base.common.base64
import mutsumi_core.component.resolver
import mutsumi_core.component.http2
import mutsumi_core.component.quic
import mutsumi_core.component.tls
import mutsumi_base.common.netip
import mutsumi_contract.constant
import mutsumi_core.tunnel
import std.collection.{ArrayList, HashMap}
import std.net.{IPAddress, IPSocketAddress}
import std.sync.Mutex
import std.convert.*

// 对齐上游 dns/doh.go:39 dialTimeout = 10 * time.Second（同文件 :396 用作
// TLSHandshakeTimeout）。对端只 accept 不回 TLS 记录时，没有这个截止会让
// DNS 解析协程永久挂住。
let DoHDialTimeoutMs: Int64 = 10000
let dohMaxHeaderBytes: Int64 = 8192
let dohReadChunkSize: Int64 = 4096

// remainingTimeoutMs 计算 ctx 剩余超时时间（上限 capMs）；已取消/已过期返回 0。
func remainingTimeoutMs(ctx: context.Context, capMs: Int64): Int64 {
    if (ctx.Done()) {
        return 0
    }
    if (let Some(dl) <- ctx.Deadline()) {
        let left = dl.toMilliseconds() - nowMs()
        if (left <= 0) {
            return 0
        }
        if (left < capMs) {
            return left
        }
    }
    return capMs
}

// isH2StreamOnlyError：判断是否为单流级错误（如 RST_STREAM），此类错误不代表
// 底层 H2 会话已坏，不应连带关闭正在并发复用的健康会话。
func isH2StreamOnlyError(err: Option<Exception>): Bool {
    match (err) {
        case Some(e) =>
            return e.message == "h2: stream reset by peer"
        case None =>
            return false
    }
}

let maxOldH1DoHConns = 4
let dohH1IdleTtlMs: Int64 = 30_000

// readDoHHttp1Response：保留 3 元组签名供既有测试与调用方使用。
public func readDoHHttp1Response(conn: net.Conn, addr: String): (Int64, Array<Byte>, Option<Exception>) {
    let (code, body, _, err) = readDoHHttp1ResponseEx(conn, addr)
    return (code, body, err)
}

// readDoHHttp1ResponseEx：按 4KB 分块读取 HTTP/1.1 DoH 响应头并精准切分 \r\n\r\n；
// 额外返回 keepAlive（对端未声明 Connection: close、HTTP/1.1 帧完整且未丢弃多余字节）。
func readDoHHttp1ResponseEx(conn: net.Conn, addr: String): (Int64, Array<Byte>, Bool, Option<Exception>) {
    let acc = ArrayList<Byte>()
    var headerEndIdx: Int64 = -1
    // 头部分块读缓冲走分级 SlabPool（4096 档）；只在头部扫描期间借用，出循环即归还。
    let chunk = pool.AcquireSlab(dohReadChunkSize)
    try {
        while (headerEndIdx < 0) {
            let (n, rerr) = conn.Read(chunk, 0, dohReadChunkSize)
            if (n > 0) {
                let prevSize = acc.size
                for (i in 0..n) {
                    acc.add(chunk[i])
                }
                var scan = if (prevSize >= 3) { prevSize - 3 } else { 0 }
                let limit = acc.size - 3
                while (scan < limit) {
                    if (acc[scan] == 13 && acc[scan + 1] == 10 && acc[scan + 2] == 13 && acc[scan + 3] == 10) {
                        headerEndIdx = scan + 4
                        break
                    }
                    scan += 1
                }
                if (headerEndIdx >= 0) {
                    break
                }
                if (acc.size >= dohMaxHeaderBytes) {
                    break
                }
            }
            if (rerr.isSome() || n <= 0) {
                break
            }
        }
    } finally {
        pool.ReleaseSlab(chunk)
    }

    if (headerEndIdx < 0 || headerEndIdx > dohMaxHeaderBytes) {
        return (-1, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: malformed http response from ${addr}")))
    }

    let headBytes = Array<Byte>(headerEndIdx, { i => acc[i] })
    let head = String.fromUtf8(headBytes)
    let lines = head.split("\r\n")
    if (lines.size < 1) {
        return (-1, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: empty http response from ${addr}")))
    }

    let statusParts = lines[0].split(" ")
    if (statusParts.size < 2 || !statusParts[0].startsWith("HTTP/")) {
        return (-1, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: malformed http status line from ${addr}: ${lines[0]}")))
    }
    var code: Int64 = -1
    try {
        code = Int64.parse(statusParts[1])
    } catch (_: Exception) {
        return (-1, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: invalid http status code from ${addr}: ${statusParts[1]}")))
    }

    var keepAliveHeader = statusParts[0] == "HTTP/1.1"
    var contentLength: Int64 = -1
    for (i in 1..lines.size) {
        let idx = lines[i].indexOf(":")
        if (idx.isNone()) {
            continue
        }
        let name = lines[i][0..idx.getOrThrow()].toAsciiLower()
        let val = lines[i][(idx.getOrThrow() + 1)..lines[i].size].trimAscii()
        if (name == "content-length") {
            try {
                contentLength = Int64.parse(val)
                if (contentLength < 0 || contentLength > MaxMsgSize) {
                    return (code, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: invalid content-length from ${addr}")))
                }
            } catch (_: Exception) {
                return (code, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: invalid content-length from ${addr}")))
            }
        } else if (name == "connection") {
            let v = val.toAsciiLower()
            if (v.contains("close")) {
                keepAliveHeader = false
            } else if (v.contains("keep-alive")) {
                keepAliveHeader = true
            }
        } else if (name == "transfer-encoding" && val != "" && val.toAsciiLower() != "identity") {
            return (code, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: unsupported transfer-encoding from ${addr}")))
        }
    }

    if (code != 200) {
        return (code, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: expected status 200, got ${code} from ${addr}")))
    }
    if (contentLength < 0) {
        return (code, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: missing content-length from ${addr}")))
    }

    var body = Array<Byte>(0, repeat: 0)
    let extraLen = acc.size - headerEndIdx
    let reusable = keepAliveHeader && extraLen <= contentLength
    if (contentLength > 0) {
        body = Array<Byte>(contentLength, repeat: 0)
        let copyLen = if (extraLen > contentLength) { contentLength } else { extraLen }
        for (i in 0..copyLen) {
            body[i] = acc[headerEndIdx + i]
        }
        if (copyLen < contentLength) {
            let (_, berr) = io.ReadFull(conn, body, copyLen, contentLength - copyLen)
            if (berr.isSome()) {
                return (code, Array<Byte>(0, repeat: 0), false, Some(Exception("doh: short body from ${addr}: ${berr.getOrThrow().message}")))
            }
        }
    }

    return (code, body, reusable, None)
}

// dnsOverHTTPS RFC 8484 DNS over HTTPS 客户端（优先 H3/H2 连接复用，回退 HTTP/1.1）。
public class dnsOverHTTPS <: DnsClient {
    // 完整 URL（Address() 返回；对照 Go doh.addr = u.String()）
    let addr: String
    // 拨号目标 host:port（http 默认 80 / https 默认 443）
    let dialHost: String
    // 请求路径（空 → "/"）
    let urlPath: String
    // SNI（hostname，无端口）
    let sniHost: String
    let useTLS: Bool
    let dialer: tunnel.DNSDialer
    var skipCertVerify: Bool = false
    var nameCertVerify: String = ""
    // HTTP/2 连接复用（DoH h2）+ 冷启动单飞防并发重复握手
    var h2Session: Option<http2.H2Client> = None
    var h2Gen: Int64 = 0
    var h2Unsupported: Bool = false
    var pendingHttp1Conn: Option<net.Conn> = None
    let h2Lock: Mutex = Mutex()
    let h2DialGroup: singleflight.Group<Option<http2.H2Client>> = singleflight.Group<Option<http2.H2Client>>()
    // HTTP/3（QUIC）连接复用
    var preferH3: Bool = false
    var h3Session: Option<quic.QuicClient> = None
    var h3Client: Option<quic.H3Client> = None
    let h3Lock: Mutex = Mutex()
    // HTTP/1.1 keep-alive 有界连接池（最多 4 条 + 30s 空闲 TTL，代际防旧连接回池）
    var disableH1Reuse: Bool = false
    let h1Lock: Mutex = Mutex()
    let h1Idle: ArrayList<PooledDnsConn> = ArrayList<PooledDnsConn>()
    let h1Active: HashMap<Int64, net.Conn> = HashMap<Int64, net.Conn>()
    var h1Gen: Int64 = 0
    var h1NextId: Int64 = 0

    init(addr!: String, dialHost!: String, urlPath!: String, sniHost!: String,
        useTLS!: Bool, dialer!: tunnel.DNSDialer) {
        this.addr = addr
        this.dialHost = dialHost
        this.urlPath = urlPath
        this.sniHost = sniHost
        this.useTLS = useTLS
        this.dialer = dialer
    }

    // Address implements DnsClient
    public func Address(): String {
        return addr
    }

    private func ensureH3Locked(ctx: context.Context): Option<quic.H3Client> {
        match (this.h3Session) {
            case Some(q) =>
                if (!q.IsClosed()) {
                    return this.h3Client
                }
            case None => ()
        }
        this.h3Session = None
        this.h3Client = None
        let hp = net.SplitHostPort(this.dialHost)
        var ipText = hp.Host
        match (netip.ParseAddr(hp.Host)) {
            case Some(ip) => ipText = ip.toString()
            case None =>
                let (ip, err) = resolver.ResolveIPWithResolver(ctx, hp.Host, None)
                if (err.isSome() || !ip.IsValid()) {
                    return None
                }
                ipText = ip.toString()
        }
        let portOpt = Int64.tryParse(hp.Port)
        if (portOpt.isNone()) {
            return None
        }
        let qopts = quic.QuicClientOptions()
        qopts.serverName = this.sniHost
        qopts.alpn = "h3"
        qopts.verify = !this.skipCertVerify
        let q = quic.QuicClient(qopts)
        if (let Some(_) <- q.Dial(IPSocketAddress(IPAddress.parse(ipText),
            UInt16(portOpt.getOrThrow())))) {
            return None
        }
        let client = quic.H3Client(q)
        this.h3Client = Some(client)
        this.h3Session = Some(q)
        return Some(client)
    }

    private func acquireH3Client(ctx: context.Context): Option<quic.H3Client> {
        this.h3Lock.lock()
        try {
            return ensureH3Locked(ctx)
        } finally {
            this.h3Lock.unlock()
        }
    }

    // H3Client 内部仅持有不可变 quic 引用；QuicClient 的 OpenStream/WriteStream/ReadStream
    // 均受其内部 lock 保护，Poll 通过 recvMux.tryLock 安全并发，故请求与读回在 h3Lock 外并发执行。
    private func exchangeH3(ctx: context.Context, wire: Array<UInt8>,
        id: UInt16): Option<dnsmsg.Msg> {
        let clientOpt = acquireH3Client(ctx)
        if (clientOpt.isNone()) {
            return None
        }
        let client = clientOpt.getOrThrow()
        let q = base64.RawURLEncoding.encode(wire)
        let path = if (urlPath == "") { "/" } else { urlPath }
        let reqPath = "${path}?dns=${q}"
        let hs = [
            quic.H3Header(":method", "GET"),
            quic.H3Header(":scheme", "https"),
            quic.H3Header(":authority", this.dialHost),
            quic.H3Header(":path", reqPath),
            quic.H3Header("accept", "application/dns-message")
        ]
        if (ctx.Done()) {
            return None
        }
        let readTimeout = remainingTimeoutMs(ctx, 5000)
        if (readTimeout <= 0) {
            return None
        }
        match (client.Request(hs)) {
            case Some(sid) =>
                match (client.ReadResponse(sid, readTimeout)) {
                    case Some(r) =>
                        if (r.status != 200) {
                            return None
                        }
                        let resp = dnsmsg.Msg()
                        try {
                            resp.Unpack(r.body)
                        } catch (_: Exception) {
                            return None
                        }
                        resp.Id = id
                        return Some(resp)
                    case None =>
                        return None
                }
            case None =>
                return None
        }
    }

    private func evictH2SessionIfSame(sess: http2.H2Client, gen: Int64): Unit {
        var shouldClose = false
        h2Lock.lock()
        if (let Some(cur) <- h2Session) {
            if (h2Gen == gen || cur.IsClosed()) {
                h2Session = None
                shouldClose = true
            }
        } else {
            shouldClose = true
        }
        h2Lock.unlock()
        if (shouldClose) {
            sess.Close()
        }
    }

    private func dialTLSConn(ctx: context.Context): (Option<net.Conn>, Option<Exception>) {
        let (dialCtx, dialCancel) = context.WithTimeout(ctx, Duration.millisecond * DoHDialTimeoutMs)
        let (connOpt, derr) = dialer.DialContext(dialCtx, "tcp", dialHost)
        dialCancel()
        if (derr.isSome()) {
            return (None, derr)
        }
        let raw = connOpt.getOrThrow()
        if (!useTLS) {
            return (Some(raw), None)
        }
        let cfg = tls.TLSConfig()
        cfg.HandshakeTimeoutMs = DoHDialTimeoutMs
        cfg.ServerName = sniHost
        cfg.InsecureSkipVerify = skipCertVerify
        cfg.NameCertVerify = nameCertVerify
        cfg.NextProtos.add("h2")
        cfg.NextProtos.add("http/1.1")
        let (tlsOpt, terr) = tls.Client(raw, cfg)
        if (terr.isSome()) {
            raw.Close()
            return (None, terr)
        }
        return (Some(tlsOpt.getOrThrow()), None)
    }

    // getOrDialH2Session：冷启动单飞建立共享 H2 会话，并发突发只做一次 TCP+TLS 握手。
    // 若对端仅协商 http/1.1，则记录 h2Unsupported=true 并把已建连交回首调用方复用。
    private func getOrDialH2Session(ctx: context.Context): (Option<http2.H2Client>, Int64, Option<Exception>) {
        if (ctx.Done()) {
            return (None, 0, ctx.Err())
        }
        let self = this
        let (resOpt, errOpt, _) = h2DialGroup.Do("h2", { =>
            self.h2Lock.lock()
            let existing = self.h2Session
            let unsupported = self.h2Unsupported
            self.h2Lock.unlock()
            if (let Some(s) <- existing) {
                if (!s.IsClosed()) {
                    return (Some(s), None)
                }
            }
            if (unsupported) {
                return (None, None)
            }
            let (connOpt, derr) = self.dialTLSConn(ctx)
            if (derr.isSome()) {
                return (None, derr)
            }
            let conn = connOpt.getOrThrow()
            var proto = ""
            if (let Some(tc) <- (conn as tls.TlsConn)) {
                proto = tc.NegotiatedProtocol()
            }
            if (proto == "h2") {
                let sess = http2.H2Client(conn)
                var oldSess: Option<http2.H2Client> = None
                self.h2Lock.lock()
                oldSess = self.h2Session
                self.h2Session = Some(sess)
                self.h2Gen += 1
                self.h2Lock.unlock()
                if (let Some(old) <- oldSess) {
                    old.Close()
                }
                return (Some(sess), None)
            }
            var staleConn: Option<net.Conn> = None
            self.h2Lock.lock()
            self.h2Unsupported = true
            staleConn = self.pendingHttp1Conn
            self.pendingHttp1Conn = Some(conn)
            self.h2Lock.unlock()
            if (let Some(sc) <- staleConn) {
                sc.Close()
            }
            return (None, None)
        })
        if (errOpt.isSome()) {
            return (None, 0, errOpt)
        }
        match (resOpt) {
            case Some(Some(sess)) =>
                h2Lock.lock()
                let gen = h2Gen
                h2Lock.unlock()
                return (Some(sess), gen, None)
            case _ =>
                return (None, 0, None)
        }
    }

    private func takePendingHttp1Conn(): Option<net.Conn> {
        h2Lock.lock()
        let c = pendingHttp1Conn
        pendingHttp1Conn = None
        h2Lock.unlock()
        return c
    }

    public func ExchangeContext(ctx: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        if (ctx.Done()) {
            return (None, ctx.Err())
        }
        // RFC 8484：DNS ID 置 0 最大化 HTTP 缓存友好；用副本避免并发改调用方消息
        let id = m.Id
        let cm = m.Copy()
        cm.Id = 0
        let wire = cm.Pack()

        if (preferH3) {
            if (let Some(resp) <- exchangeH3(ctx, wire, id)) {
                return (Some(resp), None)
            }
        }

        let q = base64.RawURLEncoding.encode(wire)
        let path = if (urlPath == "") { "/" } else { urlPath }
        let reqPath = "${path}?dns=${q}"
        let reqLine = "GET ${reqPath} HTTP/1.1\r\n" +
            "Host: ${dialHost}\r\n" +
            "Accept: application/dns-message\r\n" +
            "User-Agent: \r\n" +
            "Connection: keep-alive\r\n" +
            "\r\n"

        // h2 连接复用：优先使用既有会话（多流）；单流 RST 不误杀共享会话，
        // 仅在会话已关闭或连接级错误时按代际安全驱逐并通过单飞重建。
        if (useTLS) {
            h2Lock.lock()
            let sessOpt = h2Session
            let sessGen = h2Gen
            let unsupported = h2Unsupported
            h2Lock.unlock()

            if (let Some(sess) <- sessOpt) {
                if (!sess.IsClosed()) {
                    let reqTimeout = remainingTimeoutMs(ctx, 5000)
                    if (reqTimeout <= 0) {
                        return (None, ctx.Err() ?? context.DeadlineExceededError)
                    }
                    let (stOpt, body, herr) = sess.Request(dialHost, reqPath, reqTimeout)
                    if (herr.isNone()) {
                        let st = stOpt.getOrThrow()
                        if (st != 200) {
                            return (None, Some(Exception("doh: expected status 200, got ${st} from ${addr}")))
                        }
                        return unpackDoHResponse(body, id, addr)
                    }
                    if (!sess.IsClosed() && isH2StreamOnlyError(herr)) {
                        return (None, herr)
                    }
                }
                evictH2SessionIfSame(sess, sessGen)
            }

            if (!unsupported) {
                let (dialSessOpt, dialGen, dialErr) = getOrDialH2Session(ctx)
                if (dialErr.isSome()) {
                    return (None, dialErr)
                }
                if (let Some(sess) <- dialSessOpt) {
                    let reqTimeout = remainingTimeoutMs(ctx, 5000)
                    if (reqTimeout <= 0) {
                        return (None, ctx.Err() ?? context.DeadlineExceededError)
                    }
                    let (stOpt, body, herr) = sess.Request(dialHost, reqPath, reqTimeout)
                    if (herr.isSome()) {
                        if (sess.IsClosed() || !isH2StreamOnlyError(herr)) {
                            evictH2SessionIfSame(sess, dialGen)
                        }
                        return (None, herr)
                    }
                    let st = stOpt.getOrThrow()
                    if (st != 200) {
                        return (None, Some(Exception("doh: expected status 200, got ${st} from ${addr}")))
                    }
                    return unpackDoHResponse(body, id, addr)
                }
            }
        }

        return exchangeHttp1(ctx, reqLine.toArray(), id)
    }

    private func untrackH1(id: Int64): Unit {
        h1Lock.lock()
        h1Active.remove(id)
        h1Lock.unlock()
    }

    private func exchangeHttp1(ctx: context.Context, reqBytes: Array<Byte>, id: UInt16): (Option<dnsmsg.Msg>, Option<Exception>) {
        let ch = AsyncResult<ExchangeResult>()
        let guard = DnsCancelGuard()
        let self = this
        spawn {
            var msg: Option<dnsmsg.Msg> = None
            var err: Option<Exception> = None
            var retried = false
            var firstAttempt = true
            while (true) {
                if (ctx.Done() || guard.isCanceled()) {
                    err = ctx.Err()
                    break
                }

                let expiredIdle = ArrayList<net.Conn>()
                var entryOpt: Option<PooledDnsConn> = None
                var isOldConn = true
                h1Lock.lock()
                let genAtBorrow = h1Gen
                if (!disableH1Reuse) {
                    while (h1Idle.size > 0) {
                        let cand = h1Idle.remove(at: h1Idle.size - 1)
                        if (nowMs() - cand.idleSinceMs <= dohH1IdleTtlMs) {
                            entryOpt = Some(cand)
                            h1Active[cand.id] = cand.conn
                            break
                        }
                        expiredIdle.add(cand.conn)
                    }
                }
                h1Lock.unlock()
                for (old in expiredIdle) {
                    closeConnQuietly(old)
                }

                var entry: PooledDnsConn
                match (entryOpt) {
                    case Some(e) =>
                        entry = e
                    case None =>
                        var pendingOpt: Option<net.Conn> = None
                        if (useTLS && firstAttempt) {
                            pendingOpt = takePendingHttp1Conn()
                        }
                        firstAttempt = false
                        match (pendingOpt) {
                            case Some(pc) =>
                                h1Lock.lock()
                                h1NextId += 1
                                entry = PooledDnsConn(h1NextId, pc)
                                h1Active[entry.id] = pc
                                h1Lock.unlock()
                            case None =>
                                let (dialed, derr) = dialTLSConn(ctx)
                                if (derr.isSome()) {
                                    msg = None
                                    err = if (ctx.Done()) { ctx.Err() } else { derr }
                                    break
                                }
                                let nc = dialed.getOrThrow()
                                h1Lock.lock()
                                if (h1Gen != genAtBorrow) {
                                    h1Lock.unlock()
                                    closeConnQuietly(nc)
                                    msg = None
                                    err = Some(Exception("doh: http/1.1 connection reset during dial"))
                                    break
                                }
                                h1NextId += 1
                                entry = PooledDnsConn(h1NextId, nc)
                                h1Active[entry.id] = nc
                                h1Lock.unlock()
                                isOldConn = false
                        }
                }
                firstAttempt = false

                let conn = entry.conn
                if (!guard.setPrimary(conn)) {
                    untrackH1(entry.id)
                    closeConnQuietly(conn)
                    msg = None
                    err = ctx.Err()
                    break
                }

                var ioErr: Option<Exception> = None
                var keepAlive = false
                let rwTimeout = remainingTimeoutMs(ctx, 5000)
                if (rwTimeout <= 0) {
                    ioErr = ctx.Err() ?? context.DeadlineExceededError
                } else {
                    conn.SetWriteDeadline(nowMs() + rwTimeout)
                    let werr = writeAllBytes(conn, reqBytes)
                    if (werr.isSome()) {
                        ioErr = werr
                    } else {
                        conn.SetReadDeadline(nowMs() + remainingTimeoutMs(ctx, rwTimeout))
                        let (_, body, ka, rerr) = readDoHHttp1ResponseEx(conn, addr)
                        if (rerr.isSome()) {
                            ioErr = rerr
                        } else {
                            let (um, uerr) = unpackDoHResponse(body, id, addr)
                            if (uerr.isSome()) {
                                ioErr = uerr
                            } else {
                                msg = um
                                keepAlive = ka
                            }
                        }
                    }
                }

                if (ioErr.isSome()) {
                    guard.clearPrimary()
                    untrackH1(entry.id)
                    closeConnQuietly(conn)
                    msg = None
                    if (isOldConn && !retried && !guard.isCanceled() && !ctx.Done()) {
                        retried = true
                        continue
                    }
                    if (guard.isCanceled() || ctx.Done()) {
                        err = ctx.Err() ?? Exception("doh: request canceled")
                    } else {
                        err = ioErr
                    }
                    break
                }

                var pooled = false
                if (!disableH1Reuse && keepAlive && guard.tryClearPrimaryIfNotCanceled() && !ctx.Done()) {
                    h1Lock.lock()
                    if (h1Gen == genAtBorrow && h1Idle.size < maxOldH1DoHConns) {
                        entry.idleSinceMs = nowMs()
                        h1Idle.add(entry)
                        pooled = true
                    }
                    h1Active.remove(entry.id)
                    h1Lock.unlock()
                }
                if (!pooled) {
                    guard.clearPrimary()
                    untrackH1(entry.id)
                    closeConnQuietly(conn)
                }
                break
            }
            ch.set(ExchangeResult(msg, err))
        }

        while (true) {
            if (ctx.Done()) {
                guard.cancelAndClose()
                return (None, ctx.Err())
            }
            let waitMs = nextCtxPollWaitMs(ctx, 20)
            let (v, ended) = ch.waitTimeout(Duration.millisecond * waitMs)
            if (ended) {
                match (v) {
                    case Some(ret) =>
                        return (ret.Msg, ret.Err)
                    case None =>
                        return (None, None)
                }
            }
        }
        return (None, None)
    }

    public func ResetConnection(): Unit {
        h1Lock.lock()
        h1Gen += 1
        let h1ToClose = ArrayList<net.Conn>()
        for (p in h1Idle) {
            h1ToClose.add(p.conn)
        }
        h1Idle.clear()
        for ((_, c) in h1Active) {
            h1ToClose.add(c)
        }
        h1Active.clear()
        h1Lock.unlock()
        for (c in h1ToClose) {
            closeConnQuietly(c)
        }
        h2Lock.lock()
        let sess = h2Session
        let pending = pendingHttp1Conn
        h2Session = None
        h2Gen += 1
        h2Unsupported = false
        pendingHttp1Conn = None
        h2Lock.unlock()
        h2DialGroup.Reset()
        if (let Some(s) <- sess) {
            s.Close()
        }
        if (let Some(c) <- pending) {
            c.Close()
        }
        h3Lock.lock()
        let q = h3Session
        h3Session = None
        h3Client = None
        h3Lock.unlock()
        if (let Some(qc) <- q) {
            qc.Close()
        }
    }

    public func Close(): Unit {
        ResetConnection()
    }
}

// unpackDoHResponse：wire Id 必须为 0，成功后恢复原 Id。
func unpackDoHResponse(body: Array<Byte>, id: UInt16,
    addr: String): (Option<dnsmsg.Msg>, Option<Exception>) {
    let resp = dnsmsg.Msg()
    try {
        resp.Unpack(body)
    } catch (e: Exception) {
        return (None, Some(Exception("doh: unpacking response from ${addr}: ${e.message}")))
    }
    if (resp.Id != 0) {
        return (None, Some(Exception("doh: response id mismatch from ${addr}")))
    }
    resp.Id = id
    return (Some(resp), None)
}

// NewDoHClient 对照 Go newDoHClient（params：skip-cert-verify；preferH3/h3 解析后忽略 [-]）。
public func NewDoHClient(
    addr: String,
    r: Option<resolver.Resolver>,
    preferH3: Bool,
    params: HashMap<String, String>,
    proxyAdapter: Option<constant.ProxyAdapter>,
    proxyName: String,
): dnsOverHTTPS {
    let u = url.Parse(addr)
    var port = "443"
    if (u.scheme == "http") {
        port = "80"
    }
    // host 默认端口补全（Go url.Parse 不补，http.Transport 按 scheme 补）
    var dialHost = u.host
    if (!u.host.contains(":") || (u.host.startsWith("[") && !u.host.contains("]:"))) {
        dialHost = net.JoinHostPort(u.Hostname(), port)
    }
    let sni = u.Hostname()
    let useTLS = u.scheme != "http"
    let c = dnsOverHTTPS(
        addr: addr,
        dialHost: dialHost,
        urlPath: u.path,
        sniHost: sni,
        useTLS: useTLS,
        dialer: tunnel.NewDNSDialer(r, proxyAdapter, proxyName),
    )
    c.preferH3 = preferH3 || params.get("h3") == "true"
    if (params.get("disable-reuse") == "true") {
        c.disableH1Reuse = true
    }
    if (params.get("skip-cert-verify") == "true") {
        c.skipCertVerify = true
    }
    if (let Some(ncv) <- params.get("name-cert-verify")) {
        c.nameCertVerify = ncv
    }
    return c
}
