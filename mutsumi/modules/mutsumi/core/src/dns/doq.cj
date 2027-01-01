// DNS over QUIC 客户端（RFC 9250，DoQ）。
//
// 复用单条底层 QUIC 会话（单飞握手防并发重复建连），每次查询在既有会话上
// 新开轻量双向流，消息帧为 2 字节大端长度前缀 + DNS wire。
// 零后台常驻协程：仅在查询活跃循环内驱动 QuicClient.Poll()/WaitRecv()；
// 底层会话异常/关闭自动驱逐并透明重建重试 1 次；ResetConnection/Close 立即关闭会话。
package mutsumi_core.dns

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.singleflight
import mutsumi_core.component.quic
import mutsumi_core.component.resolver
import mutsumi_contract.constant
import std.collection.{ArrayList, HashMap}
import std.convert.*
import std.net.{IPAddress, IPSocketAddress}
import std.sync.Mutex

// dnsOverQUIC RFC 9250 DNS over QUIC 客户端。
public class dnsOverQUIC <: DnsClient {
    let host: String
    let port: String
    let sniHost: String
    var skipCertVerify: Bool = false

    let qLock: Mutex = Mutex()
    var qSession: Option<quic.QuicClient> = None
    var qGen: Int64 = 0
    let qDialGroup: singleflight.Group<Option<quic.QuicClient>> = singleflight.Group<Option<quic.QuicClient>>()

    init(host!: String, port!: String) {
        this.host = host
        this.port = port
        this.sniHost = host
    }

    public func Address(): String {
        return "quic://" + net.JoinHostPort(host, port)
    }

    private func dialQuicSession(ctx: context.Context, genBefore: Int64): (Option<quic.QuicClient>, Option<Exception>) {
        var ipText = host
        match (netip.ParseAddr(host)) {
            case Some(ip) => ipText = ip.toString()
            case None =>
                let (ip, err) = resolver.ResolveIPWithResolver(ctx, host, None)
                if (err.isSome() || !ip.IsValid()) {
                    return (None, err ?? Some(Exception("doq: failed to resolve server address")))
                }
                ipText = ip.toString()
        }
        let portOpt = Int64.tryParse(port)
        if (portOpt.isNone() || portOpt.getOrThrow() < 1 || portOpt.getOrThrow() > 65535) {
            return (None, Some(Exception("doq: invalid port ${port}")))
        }
        let hsTimeout = remainingTimeoutMs(ctx, 10000)
        if (hsTimeout <= 0) {
            return (None, ctx.Err() ?? context.DeadlineExceededError)
        }
        let qopts = quic.QuicClientOptions()
        qopts.serverName = sniHost
        qopts.alpn = "doq"
        qopts.verify = !skipCertVerify
        qopts.handshakeTimeoutMs = hsTimeout
        qopts.idleTimeoutMs = UInt64(30_000)
        let q = quic.QuicClient(qopts)
        let derr = q.Dial(IPSocketAddress(IPAddress.parse(ipText), UInt16(portOpt.getOrThrow())))
        if (derr.isSome()) {
            q.Close()
            return (None, derr)
        }
        qLock.lock()
        if (qGen != genBefore) {
            qLock.unlock()
            q.Close()
            return (None, Some(Exception("doq: session reset during handshake")))
        }
        let old = qSession
        qSession = Some(q)
        qGen += 1
        qLock.unlock()
        if (let Some(prev) <- old) {
            prev.Close()
        }
        return (Some(q), None)
    }

    private func getSession(ctx: context.Context): (Option<quic.QuicClient>, Int64, Option<Exception>) {
        if (ctx.Done()) {
            return (None, 0, ctx.Err())
        }
        qLock.lock()
        if (let Some(cur) <- qSession) {
            if (!cur.IsClosed()) {
                let g = qGen
                qLock.unlock()
                return (Some(cur), g, None)
            }
            qSession = None
        }
        qLock.unlock()

        let self = this
        let (resOpt, errOpt, _) = qDialGroup.Do("doq", { =>
            self.qLock.lock()
            if (let Some(cur) <- self.qSession) {
                if (!cur.IsClosed()) {
                    self.qLock.unlock()
                    return (Some(cur), None)
                }
            }
            let curGen = self.qGen
            self.qLock.unlock()
            return self.dialQuicSession(ctx, curGen)
        })
        if (errOpt.isSome()) {
            return (None, 0, errOpt)
        }
        match (resOpt) {
            case Some(Some(q)) =>
                qLock.lock()
                let g = qGen
                qLock.unlock()
                return (Some(q), g, None)
            case _ =>
                return (None, 0, Some(Exception("doq: empty dial result")))
        }
    }

    private func evictSessionIfSame(q: quic.QuicClient, gen: Int64): Unit {
        qLock.lock()
        if (qGen == gen) {
            qSession = None
            qGen += 1
        }
        qLock.unlock()
        q.Close()
    }

    private func exchangeOnSession(ctx: context.Context, q: quic.QuicClient, wire: Array<Byte>): (Option<dnsmsg.Msg>, Option<Exception>) {
        let timeoutMs = remainingTimeoutMs(ctx, 5000)
        if (timeoutMs <= 0) {
            return (None, ctx.Err() ?? context.DeadlineExceededError)
        }
        if (wire.size == 0 || wire.size > MaxMsgSize) {
            return (None, Some(Exception("doq: invalid dns wire size ${wire.size}")))
        }
        let l = UInt16(wire.size)
        let frame = Array<UInt8>(wire.size + 2, { i =>
            if (i == 0) {
                UInt8((l >> 8) & 0xFF)
            } else if (i == 1) {
                UInt8(l & 0xFF)
            } else {
                wire[i - 2]
            }
        })

        let sid = q.OpenStream()
        try {
            if (!q.WriteStream(sid, frame, true)) {
                return (None, Some(Exception("doq: stream write failed")))
            }
            let pending = ArrayList<Byte>()
            let deadline = nowMs() + timeoutMs
            while (nowMs() < deadline) {
                if (ctx.Done()) {
                    return (None, ctx.Err())
                }
                if (q.IsClosed()) {
                    return (None, Some(Exception("doq: quic session closed")))
                }
                q.Poll()
                var progressed = false
                if (let Some(chunk) <- q.ReadStream(sid)) {
                    if (chunk.size > 0) {
                        progressed = true
                        for (b in chunk) {
                            pending.add(b)
                        }
                    }
                }
                if (pending.size >= 2) {
                    let msgLen = Int64(pending[0]) * 256 + Int64(pending[1])
                    if (msgLen <= 0 || msgLen > MaxMsgSize) {
                        return (None, Some(Exception("doq: invalid dns frame length ${msgLen}")))
                    }
                    if (pending.size >= msgLen + 2) {
                        let body = Array<Byte>(msgLen, { i => pending[2 + i] })
                        let resp = dnsmsg.Msg()
                        try {
                            resp.Unpack(body)
                        } catch (e: Exception) {
                            return (None, Some(e))
                        }
                        return (Some(resp), None)
                    }
                }
                if (q.StreamFinished(sid)) {
                    return (None, Some(Exception("doq: stream finished before complete dns message")))
                }
                if (!progressed) {
                    q.WaitRecv(Duration.millisecond * 2)
                }
            }
            return (None, Some(Exception("doq: query timeout")))
        } finally {
            q.CloseStream(sid)
        }
    }

    public func ExchangeContext(ctx: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        let wire = m.Pack()
        var lastErr: Option<Exception> = Some(Exception("doq: exchange failed"))
        for (attempt in 0..2) {
            if (ctx.Done()) {
                return (None, ctx.Err())
            }
            let (qOpt, gen, derr) = getSession(ctx)
            if (derr.isSome()) {
                lastErr = derr
                if (ctx.Done()) {
                    return (None, ctx.Err())
                }
                continue
            }
            let q = qOpt.getOrThrow()
            let (resp, rerr) = exchangeOnSession(ctx, q, wire)
            if (rerr.isNone()) {
                return (resp, None)
            }
            if (ctx.Done()) {
                return (None, ctx.Err())
            }
            evictSessionIfSame(q, gen)
            lastErr = rerr
            let _ = attempt
        }
        return (None, lastErr)
    }

    public func ResetConnection(): Unit {
        qLock.lock()
        let cur = qSession
        qSession = None
        qGen += 1
        qLock.unlock()
        qDialGroup.Reset()
        if (let Some(q) <- cur) {
            q.Close()
        }
    }

    public func Close(): Unit {
        ResetConnection()
    }
}

public func NewDoQClient(
    addr: String,
    _: Option<resolver.Resolver>,
    params: HashMap<String, String>,
    _: Option<constant.ProxyAdapter>,
    _: String,
): dnsOverQUIC {
    var hostPart = addr
    var portPart = "853"
    try {
        let hp = net.SplitHostPort(addr)
        hostPart = hp.Host
        portPart = hp.Port
    } catch (_: Exception) {}
    let c = dnsOverQUIC(host: hostPart, port: portPart)
    if (params.get("skip-cert-verify") == "true") {
        c.skipCertVerify = true
    }
    return c
}
