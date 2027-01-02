// UDP/TCP DNS 客户端（对照 mihomo dns/client.go）
package mutsumi_core.dns

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.io
import mutsumi_base.common.net
import mutsumi_core.component.resolver
import mutsumi_contract.constant
import mutsumi_log.log
import mutsumi_core.tunnel
import std.collection.HashMap
import std.sync.{AtomicBool, Mutex}

// 对照 Go dns/dialer.go：RespectRules 常量转发 tunnel.DnsRespectRules
// （保持 config.cj / verify 对 dns.DnsRespectRules 的引用不变）
public const DnsRespectRules: String = tunnel.DnsRespectRules

// DnsCancelGuard：跨线程追踪当前正在阻塞 I/O 的 DNS 连接。
// 当 ctx 取消或超时时立即关闭活跃连接唤醒阻塞读写，避免 fd 与协程泄漏；
// 并通过 isCanceled() 防止已取消的 DoT 连接被误放回复用池。
class DnsCancelGuard {
    private let mu: Mutex = Mutex()
    private let canceled: AtomicBool = AtomicBool(false)
    private var primaryConn: Option<net.Conn> = None
    private var secondaryConn: Option<net.Conn> = None

    func setPrimary(conn: net.Conn): Bool {
        mu.lock()
        if (canceled.load()) {
            mu.unlock()
            conn.Close()
            return false
        }
        primaryConn = Some(conn)
        mu.unlock()
        return true
    }

    func setSecondary(conn: net.Conn): Bool {
        mu.lock()
        if (canceled.load()) {
            mu.unlock()
            conn.Close()
            return false
        }
        secondaryConn = Some(conn)
        mu.unlock()
        return true
    }

    // 归还连接池前在锁内解绑，防止并发 cancel 误关已回池的健康连接。
    func tryClearPrimaryIfNotCanceled(): Bool {
        mu.lock()
        if (canceled.load()) {
            mu.unlock()
            return false
        }
        primaryConn = None
        mu.unlock()
        return true
    }

    func clearPrimary(): Unit {
        mu.lock()
        primaryConn = None
        mu.unlock()
    }

    func isCanceled(): Bool {
        return canceled.load()
    }

    func cancelAndClose(): Unit {
        mu.lock()
        canceled.store(true)
        let c1 = primaryConn
        let c2 = secondaryConn
        primaryConn = None
        secondaryConn = None
        mu.unlock()
        if (let Some(c) <- c1) {
            try { c.Close() } catch (_: Exception) {}
        }
        if (let Some(c) <- c2) {
            try { c.Close() } catch (_: Exception) {}
        }
    }
}

func nextCtxPollWaitMs(ctx: context.Context, maxPollMs: Int64): Int64 {
    if (let Some(dl) <- ctx.Deadline()) {
        let left = dl.toMilliseconds() - nowMs()
        if (left <= 1) {
            return 1
        }
        if (left < maxPollMs) {
            return left
        }
    }
    return maxPollMs
}

// PooledDnsConn 连接池空闲条目（id 代际内唯一，idleSinceMs 用于惰性空闲 TTL 淘汰）。
class PooledDnsConn {
    let id: Int64
    let conn: net.Conn
    var idleSinceMs: Int64

    init(id: Int64, conn: net.Conn) {
        this.id = id
        this.conn = conn
        this.idleSinceMs = 0
    }
}

func closeConnQuietly(c: net.Conn): Unit {
    try {
        c.Close()
    } catch (_: Exception) {}
}

func writeAllBytes(conn: net.Conn, buf: Array<Byte>): Option<Exception> {
    return writeAllBytesN(conn, buf, buf.size)
}

// writeAllBytesN：只写前 length 字节（池化缓冲长度大于有效长度时必须走这条）。
func writeAllBytesN(conn: net.Conn, buf: Array<Byte>, length: Int64): Option<Exception> {
    var off: Int64 = 0
    while (off < length) {
        let (n, werr) = conn.Write(buf, off, length - off)
        if (werr.isSome()) {
            return werr
        }
        if (n <= 0) {
            return Some(Exception("dns: short write"))
        }
        off += n
    }
    return None
}

// Client 裸 UDP/TCP 传输客户端
public class Client <: DnsClient {
    let port: String
    let host: String
    let dialer: tunnel.DNSDialer
    let schema: String

    public init(host!: String, port!: String, dialer!: tunnel.DNSDialer, schema!: String) {
        this.port = port
        this.host = host
        this.dialer = dialer
        this.schema = schema
    }

    // Address implements DnsClient
    public func Address(): String {
        return "${schema}://" + net.JoinHostPort(host, port)
    }

    public func ExchangeContext(ctx: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        var network = "udp"
        if (schema != "udp") {
            network = "tcp"
        }

        let addr = net.JoinHostPort(host, port)
        let (connOpt, derr) = dialer.DialContext(ctx, network, addr)
        if (derr.isSome()) {
            return (None, derr)
        }
        let conn = connOpt.getOrThrow()
        return exchangeConnWithCancel(ctx, conn, m, network, addr)
    }

    func exchangeConnWithCancel(ctx: context.Context, conn: net.Conn, m: dnsmsg.Msg,
        network: String, addr: String): (Option<dnsmsg.Msg>, Option<Exception>) {
        // miekg/dns ExchangeContext 不响应 ctx cancel；对照 Go 用 AsyncResult 模拟 chan + select
        let ch = AsyncResult<ExchangeResult>()
        let guard = DnsCancelGuard()
        if (!guard.setPrimary(conn)) {
            return (None, ctx.Err())
        }
        let c = this
        let net0 = network
        spawn {
            // D.Client{UDPSize: 4096, Timeout: 5s}
            let (msg0, err0) = c.exchangeOnce(conn, m, net0, 4096, 5000)

            // Resolvers MUST resend queries over TCP if they receive a truncated
            // UDP response (with TC=1 set)!
            var finalMsg = msg0
            var finalErr = err0
            if (!guard.isCanceled()) {
                match (msg0) {
                    case Some(mm) =>
                        if (mm.Truncated && net0 == "udp") {
                            log.Debugln("[DNS] Truncated reply from ${c.host}:${c.port} for ${m.Question[0].toString()} over UDP, retrying over TCP")
                            let (tcpConnOpt, terr) = c.dialer.DialContext(ctx, "tcp", addr)
                            match (tcpConnOpt) {
                                case Some(tcpConn) =>
                                    if (guard.setSecondary(tcpConn)) {
                                        let (mm2, err2) = c.exchangeOnce(tcpConn, m, "tcp", 4096, 5000)
                                        try { tcpConn.Close() } catch (_: Exception) {}
                                        finalMsg = mm2
                                        finalErr = err2
                                    } else {
                                        finalErr = ctx.Err()
                                    }
                                case None =>
                                    finalErr = terr
                            }
                        }
                    case None =>
                        ()
                }
            }
            guard.clearPrimary()
            try { conn.Close() } catch (_: Exception) {}
            ch.set(ExchangeResult(finalMsg, finalErr))
        }

        // 对照 Go select{<-ctx.Done(), <-ch}；取消时立即关闭底层 conn 唤醒阻塞读/写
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

    public func ResetConnection(): Unit {}

    // exchangeOnce 对照 miekg D.Client.ExchangeWithConn（UDPSize/Timeout 语义）
    func exchangeOnce(conn: net.Conn, m: dnsmsg.Msg, network: String, udpSize: Int64, timeoutMs: Int64): (Option<dnsmsg.Msg>, Option<Exception>) {
        let out = m.Pack()
        var buf = out
        if (network != "udp") {
            // TCP：2 字节长度前缀
            let l = UInt16(out.size)
            buf = Array<UInt8>(out.size + 2, { i =>
                if (i == 0) {
                    UInt8((l >> 8) & 0xFF)
                } else if (i == 1) {
                    UInt8(l & 0xFF)
                } else {
                    out[i - 2]
                }
            })
        }
        let (_, werr) = conn.Write(buf, 0, buf.size)
        if (werr.isSome()) {
            return (None, werr)
        }

        conn.SetReadDeadline(nowMs() + timeoutMs)
        if (network == "udp") {
            // UDP：裸读 udpSize；ID 不匹配继续读（对照 miekg readTimeout 循环）
            let rbuf = Array<UInt8>(udpSize, repeat: 0)
            while (true) {
                let (n, rerr) = conn.Read(rbuf, 0, udpSize)
                if (rerr.isSome()) {
                    return (None, rerr)
                }
                let resp = dnsmsg.Msg()
                var unpackErr: Option<Exception> = None
                try {
                    resp.Unpack(rbuf[0..n])
                } catch (e: Exception) {
                    unpackErr = Some(e)
                }
                match (unpackErr) {
                    case Some(e) =>
                        return (None, Some(e))
                    case None =>
                        ()
                }
                if (resp.Id == m.Id) {
                    return (Some(resp), None)
                }
                // ID 不匹配：可能是迟到响应，丢弃后继续读
            }
        } else {
            return exchangeTcpStreamRead(conn, m)
        }
        return (None, None) // 不可达：UDP 分支为无限读循环
    }
}

// exchangeTcpStreamRead TCP 侧读回半程（帧已写出后）：2 字节长度帧 + Unpack。
// Client（tcp schema）与 dnsOverTLS（连接复用）共用（第三十四批提取）。
func exchangeTcpStreamRead(conn: net.Conn, _: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
    // TCP：2 字节长度帧
    let lbuf = Array<UInt8>(2, repeat: 0)
    let (_, ferr) = io.ReadFull(conn, lbuf, 0, 2)
    if (ferr.isSome()) {
        return (None, ferr)
    }
    let length = Int64(lbuf[0]) * 256 + Int64(lbuf[1])
    if (length <= 0) {
        return (None, Some(Exception("dns: invalid tcp frame length")))
    }
    let mbuf = Array<UInt8>(length, repeat: 0)
    let (_, merr) = io.ReadFull(conn, mbuf, 0, length)
    if (merr.isSome()) {
        return (None, merr)
    }
    let resp = dnsmsg.Msg()
    try {
        resp.Unpack(mbuf)
    } catch (e: Exception) {
        return (None, Some(e))
    }
    return (Some(resp), None)
}

// NewClient 对照 Go newClient（netType tcp* → schema tcp，其余 udp）
public func NewClient(
    addr: String,
    r: Option<resolver.Resolver>,
    netType: String,
    _: HashMap<String, String>,
    proxyAdapter: Option<constant.ProxyAdapter>,
    proxyName: String,
): Client {
    let hp = net.SplitHostPort(addr)
    let schema = if (netType.startsWith("tcp")) {
        "tcp"
    } else {
        "udp"
    }
    return Client(host: hp.Host, port: hp.Port, dialer: tunnel.NewDNSDialer(r, proxyAdapter, proxyName), schema: schema)
}
