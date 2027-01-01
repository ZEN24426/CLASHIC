package mutsumi_outbound.adapter.outbound

// Hysteria2 出站（QUIC/H3/TCP 流；UDP 数据报后续批）。
// 客户端实现见 mutsumi_proto.transport.hysteria2。

import std.collection.ArrayList
import std.convert.*
import std.net as snet
import std.time.DateTime
import std.sync.Mutex

import mutsumi_base.common.context
import mutsumi_schema.common.json.Tag
import mutsumi_base.common.net
import mutsumi_core.component.resolver
import mutsumi_contract.constant
import mutsumi_log.log.Warnln
import mutsumi_proto.transport.hysteria2 as hy

class Hy2Addr <: net.ProxyAddr {
    private let text: String

    init(text: String) {
        this.text = text
    }

    public func Network(): String {
        return "hysteria2"
    }

    public func ProxyKind(): String {
        return "hysteria2"
    }

    public override func toString(): String {
        return text
    }
}

class Hy2NetConn <: net.Conn & net.WriteCloser {
    private let inner: hy.Hysteria2TCPConn
    private let local: net.Addr
    private let remote: net.Addr

    init(inner: hy.Hysteria2TCPConn, local: String, remote: String) {
        this.inner = inner
        this.local = Hy2Addr(local)
        this.remote = Hy2Addr(remote)
    }

    // 由 Hysteria2TCPConn.ReadInto 直接写调用方缓冲，去除中间数组分配与二次拷贝。
    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let n = inner.ReadInto(buffer, offset, length)
        if (n > 0) {
            return (n, None)
        }
        return (0, Some(net.EOFException()))
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        // WriteStream 在返回前已把数据复制进待发帧，直接传只读视图省一次整块复制。
        if (inner.Write(buffer[offset..offset + length])) {
            return (length, None)
        }
        return (0, Some(Exception("hysteria2 write failed")))
    }

    public func Close(): Unit {
        inner.Close()
    }

    // 透传流级半关闭：本地上行结束只发 FIN，不把整条流 Close 掉导致对端回包被丢弃。
    public func CloseWrite(): Unit {
        inner.CloseWrite()
    }

    public func LocalAddr(): net.Addr {
        return local
    }

    public func RemoteAddr(): net.Addr {
        return remote
    }

    public func SetDeadline(_: Int64): Unit {
    }

    public func SetReadDeadline(_: Int64): Unit {
    }

    public func SetWriteDeadline(_: Int64): Unit {
    }
}

class Hy2PacketConn <: net.PacketConn {
    private let inner: hy.Hysteria2UDPConn
    private let local: net.Addr

    init(inner: hy.Hysteria2UDPConn) {
        this.inner = inner
        this.local = Hy2Addr("")
    }

    public func ReadFrom(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, net.Addr, Option<Exception>) {
        // 旧写法每轮固定 sleep 10ms：一个回包就要吃掉一个 10ms 量子，实测 hy2 UDP
        // p50 被钉在 23.8~26.2ms（同一隧道形态的 ss 只有 1.59ms），w256 突发下排空
        // 不及时还被计入丢包。改为等 QUIC 收包事件、2ms 兜底，整体仍保持 5s 读超时。
        let deadline = DateTime.now().toUnixTimeStamp().toMilliseconds() + 5000
        while (DateTime.now().toUnixTimeStamp().toMilliseconds() < deadline) {
            if (let Some(packet) <- inner.Receive()) {
                let (addr, data) = packet
                let n = min(Int64(data.size), length)
                for (i in 0..n) {
                    buffer[offset + i] = data[i]
                }
                return (n, Hy2Addr(addr), None)
            }
            inner.WaitRecv(Duration.millisecond * 2)
        }
        return (0, local, Some(net.NetTimeoutException("hysteria2 udp timeout")))
    }

    public func WriteTo(buffer: Array<Byte>, offset: Int64, length: Int64, addr: net.Addr): (Int64, Option<Exception>) {
        let data = buffer[offset..offset + length].toArray()
        if (inner.SendTo(addr.toString(), data)) {
            return (length, None)
        }
        return (0, Some(Exception("hysteria2 udp write failed")))
    }

    public func LocalAddr(): net.Addr {
        return local
    }

    public func SetDeadline(_: Int64): Unit {
    }

    public func SetReadDeadline(_: Int64): Unit {
    }

    public func SetWriteDeadline(_: Int64): Unit {
    }

    public func Close(): Unit {
        inner.Close()
    }
}

public class Hysteria2Option {
    @Tag[",squash"]
    public var Basic: BasicOption = BasicOption()
    @Tag["name"]
    public var Name: String = ""
    @Tag["server"]
    public var Server: String = ""
    @Tag["port"]
    public var Port: Int64 = 443
    @Tag["ports,omitempty"]
    public var Ports: String = ""
    @Tag["hop-interval,omitempty"]
    public var HopInterval: String = ""
    @Tag["password,omitempty"]
    public var Password: String = ""
    @Tag["obfs,omitempty"]
    public var Obfs: String = ""
    @Tag["obfs-password,omitempty"]
    public var ObfsPassword: String = ""
    @Tag["obfs-min-packet-size,omitempty"]
    public var ObfsMinPacketSize: Int64 = 512
    @Tag["obfs-max-packet-size,omitempty"]
    public var ObfsMaxPacketSize: Int64 = 1200
    @Tag["sni,omitempty"]
    public var SNI: String = ""
    @Tag["skip-cert-verify,omitempty"]
    public var SkipCertVerify: Bool = false
    @Tag["alpn,omitempty"]
    public var ALPN: ArrayList<String> = ArrayList<String>()
    @Tag["up,omitempty"]
    public var Up: String = ""
    @Tag["down,omitempty"]
    public var Down: String = ""
    @Tag["udp,omitempty"]
    public var UDP: Bool = true

    public init() {
    }
}

public class Hysteria2 <: Base {
    private let option: Hysteria2Option
    private let mu: Mutex = Mutex()
    private var client: Option<hy.Hysteria2Client> = None
    private var closed: Bool = false

    init(baseOpt: BaseOption, option: Hysteria2Option) {
        super(baseOpt)
        this.option = option
    }

    private func ensureClient(): hy.Hysteria2Client {
        mu.lock()
        try {
            if (closed) {
                throw Exception("hysteria2 adapter closed")
            }
            if (let Some(c) <- client) {
                if (c.IsAlive()) {
                    return c
                }
                c.Close()
                client = None
            }
            let opts = hy.Hysteria2Options()
            opts.server = option.Server
            opts.port = UInt16(option.Port)
            opts.sni = option.SNI
            opts.password = option.Password
            opts.skipVerify = option.SkipCertVerify
            if (option.ALPN.size > 0) {
                opts.alpn = option.ALPN[0]
            }
            if (option.Obfs == "salamander") {
                opts.obfsType = "salamander"
                opts.obfsPassword = option.ObfsPassword
            } else if (option.Obfs == "gecko") {
                opts.obfsType = "gecko"
                opts.obfsPassword = option.ObfsPassword
                opts.geckoMinPacket = option.ObfsMinPacketSize
                opts.geckoMaxPacket = option.ObfsMaxPacketSize
            } else {
                opts.obfsPassword = ""
            }
            opts.downMbps = parseBandwidth(option.Down)
            opts.upMbps = parseBandwidth(option.Up)
            if (option.Ports != "") {
                opts.ports = hy.ParsePorts(option.Ports)
                if (opts.ports.size == 0) {
                    opts.ports.add(UInt16(option.Port))
                }
            }
            opts.hopIntervalMs = parseHopInterval(option.HopInterval)
            let c = hy.Hysteria2Client(opts)
            var ipText = option.Server
            var literal = true
            try {
                let ip = snet.IPAddress.parse(option.Server)
                ipText = ip.toString()
            } catch (_: Exception) {
                literal = false
            }
            if (!literal) {
                let (ip, rerr) = resolver.ResolveIP(context.Background(), option.Server)
                if (rerr.isSome()) {
                    c.Close()
                    throw Exception("hysteria2 resolve ${option.Server}: ${rerr.getOrThrow().message}")
                }
                ipText = ip.toString()
            }
            let addr = snet.IPSocketAddress(snet.IPAddress.parse(ipText), UInt16(option.Port))
            let cerr = c.Connect(addr)
            if (cerr.isSome()) {
                c.Close()
                Warnln("hysteria2 connect: ${c.LastError()}")
                throw Exception("hysteria2 connect: ${c.LastError()}")
            }
            client = Some(c)
            return c
        } finally {
            mu.unlock()
        }
    }

    public func DialContext(_: context.Context, metadata: constant.Metadata): constant.Conn {
        let c = ensureClient()
        let hp = net.SplitHostPort(metadata.RemoteAddress())
        let connOpt = c.DialTCP(hp.Host, UInt16(Int64.parse(hp.Port)))
        if (connOpt.isNone()) {
            Warnln("hysteria2 dial ${metadata.RemoteAddress()}: ${c.LastError()}")
            throw Exception("hysteria2 dial ${metadata.RemoteAddress()}: ${c.LastError()}")
        }
        let wrapped = Hy2NetConn(connOpt.getOrThrow(), addrV, metadata.RemoteAddress())
        return NewConn(wrapped, this)
    }

    public func ListenPacketContext(_: context.Context, _: constant.Metadata): constant.PacketConn {
        let c = ensureClient()
        let udpOpt = c.OpenUDP()
        if (udpOpt.isNone()) {
            throw Exception("hysteria2 udp unavailable")
        }
        return NewPacketConn(Hy2PacketConn(udpOpt.getOrThrow()), this)
    }

    public func SupportUOT(): Bool {
        return false
    }

    public func ProxyInfo(): constant.ProxyInfo {
        let info = super.ProxyInfo()
        info.DialerProxy = option.Basic.DialerProxy
        return info
    }

    public func Close(): Unit {
        var c: Option<hy.Hysteria2Client> = None
        mu.lock()
        try {
            closed = true
            c = client
            client = None
        } finally {
            mu.unlock()
        }
        if (let Some(h) <- c) {
            h.Close()
        }
        super.Close()
    }

    // ResetSession 切网时非销毁式重置底层 QUIC 会话：摘除并关闭持有旧 UDP socket 的
    // 客户端（其 Close 幂等），下次 Dial 会在新网卡上新建连接；不永久关闭适配器。
    public func ResetSession(): Unit {
        var c: Option<hy.Hysteria2Client> = None
        mu.lock()
        try {
            if (!closed) {
                c = client
                client = None
            }
        } finally {
            mu.unlock()
        }
        if (let Some(h) <- c) {
            try {
                h.Close()
            } catch (_: Exception) {
                ()
            }
        }
    }

    public func IsClosed(): Bool {
        mu.lock()
        try {
            return closed
        } finally {
            mu.unlock()
        }
    }
}

func parseHopInterval(text: String): Int64 {
    if (text == "") {
        return 0
    }
    var num: Int64 = 0
    let lower = text.toAsciiLower()
    for (b in lower.toArray()) {
        if (b >= 0x30 && b <= 0x39) {
            num = num * 10 + Int64(b - 0x30)
        } else {
            break
        }
    }
    if (lower.contains("ms")) {
        return num
    }
    if (lower.contains("m")) {
        return num * 60000
    }
    if (lower.contains("h")) {
        return num * 3600000
    }
    return num * 1000
}

func parseBandwidth(text: String): UInt64 {
    // "100 Mbps" / "1 Gbps" → 数值（Mbps）；空/非法 → 0（自动）
    let parts = text.toArray()
    var num: UInt64 = 0
    var seen = false
    for (b in parts) {
        if (b >= 0x30 && b <= 0x39) {
            num = num * 10 + UInt64(b - 0x30)
            seen = true
        } else if (seen) {
            break
        }
    }
    if (!seen) {
        return 0
    }
    let lower = text.toAsciiLower()
    if (lower.contains("gbps")) {
        return num * 1000
    }
    return num
}

public func NewHysteria2(option: Hysteria2Option): (Hysteria2, Option<Exception>) {
    if (option.Server == "") {
        return (Hysteria2(BaseOption(), option), Some(Exception("hysteria2: missing server")))
    }
    let base = BaseOption()
    base.Name = option.Name
    base.Addr = "${option.Server}:${option.Port}"
    base.Type = constant.AdapterType.Hysteria2
    base.ProviderName = option.Basic.ProviderName
    base.UDP = option.UDP
    base.Interface = option.Basic.Interface
    base.RoutingMark = option.Basic.RoutingMark
    let proxy = Hysteria2(base, option)
    return (proxy, None)
}
