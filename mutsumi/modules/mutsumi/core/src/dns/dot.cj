// DNS over TLS 客户端（对照 mihomo dns/dot.go，第三十四批复活）。
//
// 实现要点：
//   - RFC 7858：TCP 2 字节长度帧 + TLS 包装；有界持久连接池（上限 4 条 + 30s 空闲 TTL 惰性淘汰），
//     池化旧连接交换失败透明重拨重试 1 次
//   - ctx 取消语义：AsyncResult + DnsCancelGuard 立即关闭当前 socket 唤醒阻塞读写
//   - ResetConnection/Close：递增池代际并同步关闭全部 idle + active 连接，旧代际连接不再回池
package mutsumi_core.dns

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.net
import mutsumi_base.common.pool
import mutsumi_core.component.resolver
import mutsumi_core.component.tls
import mutsumi_contract.constant
import mutsumi_core.tunnel
import std.collection.{ArrayList, HashMap}
import std.sync.Mutex

const maxOldDotConns = 4
const dotIdleTtlMs: Int64 = 30_000

// dnsOverTLS RFC 7858 DNS over TLS 客户端。
public class dnsOverTLS <: DnsClient {
    let port: String
    let host: String
    let dialer: tunnel.DNSDialer
    var skipCertVerify: Bool = false
    var nameCertVerify: String = ""
    var disableReuse: Bool = false

    let access: Mutex
    let connections: ArrayList<PooledDnsConn> // 空闲 LIFO 复用池
    let activeConns: HashMap<Int64, net.Conn>
    var poolGen: Int64 = 0
    var nextConnId: Int64 = 0

    init(host!: String, port!: String, dialer!: tunnel.DNSDialer) {
        this.host = host
        this.port = port
        this.dialer = dialer
        this.access = Mutex()
        this.connections = ArrayList<PooledDnsConn>()
        this.activeConns = HashMap<Int64, net.Conn>()
    }

    // Address implements DnsClient
    public func Address(): String {
        return "tls://" + net.JoinHostPort(host, port)
    }

    private func untrackConn(id: Int64): Unit {
        access.lock()
        activeConns.remove(id)
        access.unlock()
    }

    public func ExchangeContext(ctx: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        let ch = AsyncResult<ExchangeResult>()
        let guard = DnsCancelGuard()
        let c = this
        spawn {
            var msg: Option<dnsmsg.Msg> = None
            var err: Option<Exception> = None
            var retriedOld = false
            var dialGenMisses = 0
            while (true) {
                if (ctx.Done() || guard.isCanceled()) {
                    err = ctx.Err()
                    break
                }

                let expiredIdle = ArrayList<net.Conn>()
                var entryOpt: Option<PooledDnsConn> = None
                c.access.lock()
                let genAtBorrow = c.poolGen
                if (!c.disableReuse) {
                    while (c.connections.size > 0) {
                        let cand = c.connections.remove(at: c.connections.size - 1)
                        if (nowMs() - cand.idleSinceMs <= dotIdleTtlMs) {
                            entryOpt = Some(cand)
                            c.activeConns[cand.id] = cand.conn
                            break
                        }
                        expiredIdle.add(cand.conn)
                    }
                }
                c.access.unlock()
                for (old in expiredIdle) {
                    closeConnQuietly(old)
                }

                var entry: PooledDnsConn
                var isOldConn = false
                match (entryOpt) {
                    case Some(e) =>
                        entry = e
                        isOldConn = true
                    case None =>
                        let (dc, de) = c.dialTLS(ctx)
                        if (de.isSome()) {
                            err = if (ctx.Done()) { ctx.Err() } else { de }
                            break
                        }
                        let conn = dc.getOrThrow()
                        c.access.lock()
                        let genNow = c.poolGen
                        c.nextConnId += 1
                        entry = PooledDnsConn(c.nextConnId, conn)
                        if (genNow != genAtBorrow) {
                            c.access.unlock()
                            closeConnQuietly(conn)
                            dialGenMisses += 1
                            if (dialGenMisses <= 2 && !ctx.Done() && !guard.isCanceled()) {
                                continue
                            }
                            err = Some(Exception("dot: connection reset during dial"))
                            break
                        }
                        c.activeConns[entry.id] = conn
                        c.access.unlock()
                }

                let conn = entry.conn
                if (!guard.setPrimary(conn)) {
                    c.untrackConn(entry.id)
                    closeConnQuietly(conn)
                    err = ctx.Err()
                    break
                }

                let rwTimeout = remainingTimeoutMs(ctx, 5000)
                if (rwTimeout <= 0) {
                    guard.clearPrimary()
                    c.untrackConn(entry.id)
                    closeConnQuietly(conn)
                    err = ctx.Err() ?? context.DeadlineExceededError
                    break
                }
                let (m0, e0) = c.exchangeConn(conn, m, rwTimeout)
                match (e0) {
                    case Some(e) =>
                        guard.clearPrimary()
                        c.untrackConn(entry.id)
                        closeConnQuietly(conn)
                        if (isOldConn && !retriedOld && !guard.isCanceled() && !ctx.Done()) {
                            retriedOld = true
                            continue
                        }
                        msg = None
                        if (guard.isCanceled() || ctx.Done()) {
                            err = ctx.Err() ?? e
                        } else {
                            err = e
                        }
                        break
                    case None =>
                        if (guard.isCanceled() || ctx.Done()) {
                            guard.clearPrimary()
                            c.untrackConn(entry.id)
                            closeConnQuietly(conn)
                            msg = None
                            err = ctx.Err()
                            break
                        }
                        msg = m0
                        var pooled = false
                        if (!c.disableReuse && guard.tryClearPrimaryIfNotCanceled()) {
                            c.access.lock()
                            if (c.poolGen == genAtBorrow && c.connections.size < maxOldDotConns) {
                                entry.idleSinceMs = nowMs()
                                c.connections.add(entry)
                                pooled = true
                            }
                            c.activeConns.remove(entry.id)
                            c.access.unlock()
                        }
                        if (!pooled) {
                            guard.clearPrimary()
                            c.untrackConn(entry.id)
                            closeConnQuietly(conn)
                        }
                        break
                }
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

    // exchangeConn 单次 RFC 7858 帧交换（2 字节大端长度前缀写全 + 按帧读回）
    func exchangeConn(conn: net.Conn, m: dnsmsg.Msg, timeoutMs: Int64): (Option<dnsmsg.Msg>, Option<Exception>) {
        let out = m.Pack()
        if (out.size == 0 || out.size > MaxMsgSize) {
            return (None, Some(Exception("dot: invalid dns wire size ${out.size}")))
        }
        let l = UInt16(out.size)
        let total = out.size + 2
        // 帧缓冲走分级 SlabPool：只写前 total 字节，写完即归还（writeAllBytesN 按有效长度写）。
        let buf = pool.AcquireSlab(total)
        var werr: Option<Exception> = None
        try {
            buf[0] = UInt8((l >> 8) & 0xFF)
            buf[1] = UInt8(l & 0xFF)
            for (i in 0..out.size) {
                buf[i + 2] = out[i]
            }
            conn.SetWriteDeadline(nowMs() + timeoutMs)
            werr = writeAllBytesN(conn, buf, total)
        } finally {
            pool.ReleaseSlab(buf)
        }
        if (werr.isSome()) {
            return (None, werr)
        }
        conn.SetReadDeadline(nowMs() + timeoutMs)
        return exchangeTcpStreamRead(conn, m)
    }

    // dialTLS TCP 拨号 + TLS 包装（tls.Client 内完成握手）
    func dialTLS(ctx: context.Context): (Option<net.Conn>, Option<Exception>) {
        let (connOpt, derr) = dialer.DialContext(ctx, "tcp", net.JoinHostPort(host, port))
        if (derr.isSome()) {
            return (None, derr)
        }
        let conn = connOpt.getOrThrow()
        let cfg = tls.TLSConfig()
        if (let Some(dl) <- ctx.Deadline()) {
            let left = dl.toMilliseconds() - nowMs()
            if (left > 0) {
                cfg.HandshakeTimeoutMs = left
            }
        }
        cfg.ServerName = host
        cfg.InsecureSkipVerify = skipCertVerify
        cfg.NameCertVerify = nameCertVerify
        let (tlsOpt, terr) = tls.Client(conn, cfg)
        if (terr.isSome()) {
            conn.Close()
            return (None, terr)
        }
        return (Some(tlsOpt.getOrThrow()), None)
    }

    public func ResetConnection(): Unit {
        access.lock()
        poolGen += 1
        let toClose = ArrayList<net.Conn>()
        for (p in connections) {
            toClose.add(p.conn)
        }
        connections.clear()
        for ((_, c) in activeConns) {
            toClose.add(c)
        }
        activeConns.clear()
        access.unlock()
        for (c in toClose) {
            closeConnQuietly(c)
        }
    }

    public func Close(): Unit {
        ResetConnection()
    }
}

// NewDoTClient 对照 Go newDoTClient（params：skip-cert-verify/disable-reuse）。
public func NewDoTClient(
    addr: String,
    r: Option<resolver.Resolver>,
    params: HashMap<String, String>,
    proxyAdapter: Option<constant.ProxyAdapter>,
    proxyName: String,
): dnsOverTLS {
    let hp = net.SplitHostPort(addr)
    let c = dnsOverTLS(host: hp.Host, port: hp.Port, dialer: tunnel.NewDNSDialer(r, proxyAdapter, proxyName))
    if (params.get("skip-cert-verify") == "true") {
        c.skipCertVerify = true
    }
    if (let Some(ncv) <- params.get("name-cert-verify")) {
        c.nameCertVerify = ncv
    }
    if (params.get("disable-reuse") == "true") {
        c.disableReuse = true
    }
    return c
}
