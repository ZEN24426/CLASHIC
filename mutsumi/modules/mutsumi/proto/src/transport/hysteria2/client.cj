package mutsumi_proto.transport.hysteria2

// Hysteria2 客户端：QUIC 握手 + HTTP/3 认证 + TCP 流/UDP datagram。
// 当前限制：无 BBR/带宽探测、无端口跳变、无 UDP 分片重组、无 gecko。

import std.collection.{ArrayList, HashMap}
import std.convert.*
import std.sync.Mutex
import std.time.DateTime

import mutsumi_core.component.quic.*
import std.net.{IPAddress, IPSocketAddress}

public class Hysteria2Options {
    public var server: String = ""
    public var port: UInt16 = 443
    public var sni: String = ""
    public var password: String = ""
    public var skipVerify: Bool = true
    public var alpn: String = "h3"
    public var udpEnabled: Bool = true
    public var obfsPassword: String = ""
    public var obfsType: String = "salamander"
    public var geckoMinPacket: Int64 = 512
    public var geckoMaxPacket: Int64 = 1200
    public var upMbps: UInt64 = 0
    public var downMbps: UInt64 = 0
    public var handshakeTimeoutMs: Int64 = 10000
    public var ports: ArrayList<UInt16> = ArrayList<UInt16>()
    public var hopIntervalMs: Int64 = 0

    public init() {
    }
}

public class Hysteria2TCPConn {
    private let client: Hysteria2Client
    private let streamId: Int64
    var buffer: ByteQueue = ByteQueue()
    private let readBuf: Array<Byte> = Array<Byte>(65536, repeat: 0)
    var responseParsed: Bool = false
    private var fin: Bool = false
    private let lock: Mutex = Mutex()
    private let writeMux: Mutex = Mutex()
    private var closed: Bool = false
    private var writeFinSent: Bool = false

    init(client: Hysteria2Client, streamId: Int64) {
        this.client = client
        this.streamId = streamId
    }

    private func isClosed(): Bool {
        lock.lock()
        try {
            return closed
        } finally {
            lock.unlock()
        }
    }

    // 调用方须持有 lock。
    private func fillLocked(): Unit {
        let qOpt = client.TryQuic()
        if (qOpt.isNone()) {
            return
        }
        let q = qOpt.getOrThrow()
        q.Poll()
        var guard: Int64 = 0
        while (guard < 64) {
            guard += 1
            match (q.ReadStream(streamId)) {
                case Some(chunk) =>
                    if (chunk.size == 0) {
                        fin = true
                        break
                    }
                    buffer.Add(chunk)
                case None => break
            }
        }
    }

    // 首个服务器数据前有 TCPResponse 头；解析后返回剩余载荷。
    // 返回的数组一律是独立拷贝，不暴露复用 readBuf 的切片别名。
    // 状态检查与收包缓冲读取在 lock 内完成；WaitRecv 睡眠一律在锁外，避免 Close 被读侧卡住。
    public func Read(): Option<Array<Byte>> {
        while (true) {
            lock.lock()
            try {
                if (closed) {
                    if (responseParsed && buffer.Size() > 0) {
                        return Some(buffer.ReadAll())
                    }
                    return Some(Array<Byte>(0, repeat: 0))
                }
                if (responseParsed && buffer.Size() > 0) {
                    return Some(buffer.ReadAll())
                }
                if (responseParsed && buffer.Size() == 0) {
                    if (let Some(q) <- client.TryQuic()) {
                        if (let Some(n) <- q.ReadStreamInto(streamId, readBuf)) {
                            if (n > 0) {
                                let out = Array<Byte>(n, repeat: 0)
                                out[0..n] = readBuf[0..n]
                                return Some(out)
                            }
                            fin = true
                        }
                    }
                } else {
                    fillLocked()
                    if (!responseParsed && buffer.Size() > 0) {
                        let flat = buffer.ReadAll()
                        if (let Some(parsed) <- parseResponsePrefix(flat)) {
                            let (ok, msg, payload) = parsed
                            if (!ok) {
                                client.setError("tcp request rejected: ${msg}")
                                closed = true
                                return Some(Array<Byte>(0, repeat: 0))
                            }
                            buffer.Add(payload)
                            responseParsed = true
                        } else {
                            buffer.Add(flat)
                        }
                    }
                    if (responseParsed && buffer.Size() > 0) {
                        return Some(buffer.ReadAll())
                    }
                }
                if (fin) {
                    if (responseParsed && buffer.Size() > 0) {
                        return Some(buffer.ReadAll())
                    }
                    return Some(Array<Byte>(0, repeat: 0))
                }
                match (client.TryQuic()) {
                    case Some(q) =>
                        if (q.IsClosed()) {
                            fin = true
                            return Some(Array<Byte>(0, repeat: 0))
                        }
                    case None =>
                        fin = true
                        return Some(Array<Byte>(0, repeat: 0))
                }
            } finally {
                lock.unlock()
            }
            client.WaitRecv(Duration.millisecond * 2)
        }
        return Some(Array<Byte>(0, repeat: 0))
    }

    // 直接把流字节读入调用方缓冲，不再经共享 readBuf 中转也不在堆上新分配 out 数组。
    // 返回值 >0 为读到的字节数，0 表示 EOF/关闭/空缓冲且已关闭；不暴露 readBuf 别名。
    public func ReadInto(dst: Array<Byte>, offset: Int64, length: Int64): Int64 {
        if (length <= 0 || offset < 0 || offset + length > Int64(dst.size)) {
            return 0
        }
        while (true) {
            lock.lock()
            try {
                if (closed) {
                    if (responseParsed && buffer.Size() > 0) {
                        return buffer.ReadInto(dst, offset, length)
                    }
                    return 0
                }
                if (responseParsed && buffer.Size() > 0) {
                    return buffer.ReadInto(dst, offset, length)
                }
                if (responseParsed && buffer.Size() == 0) {
                    if (let Some(q) <- client.TryQuic()) {
                        if (let Some(n) <- q.ReadStreamInto(streamId, dst, offset, length)) {
                            if (n > 0) {
                                return n
                            }
                            fin = true
                        }
                    }
                } else {
                    fillLocked()
                    if (!responseParsed && buffer.Size() > 0) {
                        let flat = buffer.ReadAll()
                        if (let Some(parsed) <- parseResponsePrefix(flat)) {
                            let (ok, msg, payload) = parsed
                            if (!ok) {
                                client.setError("tcp request rejected: ${msg}")
                                closed = true
                                return 0
                            }
                            buffer.Add(payload)
                            responseParsed = true
                        } else {
                            buffer.Add(flat)
                        }
                    }
                    if (responseParsed && buffer.Size() > 0) {
                        return buffer.ReadInto(dst, offset, length)
                    }
                }
                if (fin) {
                    if (responseParsed && buffer.Size() > 0) {
                        return buffer.ReadInto(dst, offset, length)
                    }
                    return 0
                }
                match (client.TryQuic()) {
                    case Some(q) =>
                        if (q.IsClosed()) {
                            fin = true
                            return 0
                        }
                    case None =>
                        fin = true
                        return 0
                }
            } finally {
                lock.unlock()
            }
            client.WaitRecv(Duration.millisecond * 2)
        }
        return 0
    }

    public func Write(data: Array<Byte>): Bool {
        writeMux.lock()
        try {
            if (isClosed() || writeFinSent) {
                return false
            }
            if (let Some(q) <- client.TryQuic()) {
                return q.WriteStream(streamId, data, false)
            }
            return false
        } finally {
            writeMux.unlock()
        }
    }

    // 流级半关闭：只发送一次 FIN，不置 closed、不清接收缓冲，服务端后续回包照常可读。
    public func CloseWrite(): Unit {
        writeMux.lock()
        try {
            lock.lock()
            if (writeFinSent) {
                lock.unlock()
                return
            }
            writeFinSent = true
            lock.unlock()
            if (let Some(q) <- client.TryQuic()) {
                let _ = q.WriteStream(streamId, Array<Byte>(0, repeat: 0), true)
            }
        } finally {
            writeMux.unlock()
        }
    }

    public func Close(): Unit {
        lock.lock()
        let needFin = !writeFinSent
        closed = true
        writeFinSent = true
        lock.unlock()
        if (let Some(q) <- client.TryQuic()) {
            if (needFin) {
                let _ = q.WriteStream(streamId, Array<Byte>(0, repeat: 0), true)
            }
            q.CloseStream(streamId)
        }
    }
}

// Hy2UdpInbox：单个 UDP 会话的收件箱。同一条 QUIC 连接的 datagram 队列被所有会话共用，
// 必须按 sessionId 分发到各自这里——谁都不许抽干整条队列，否则先到的 Receive 会把
// 别的会话的回包一并销毁（并发串话/丢包的根因之一）。
class Hy2UdpInbox {
    private let lock: Mutex = Mutex()
    private let items: ArrayList<UDPMessage> = ArrayList<UDPMessage>()
    private var bytes: Int64 = 0
    // 收件箱内存上限：超限丢最旧未取走的报文，防止无界突发把客户端堆爆。
    private let maxItems: Int64 = 8192
    private let maxBytes: Int64 = 8 * 1024 * 1024

    func Push(msg: UDPMessage): Unit {
        lock.lock()
        try {
            while (items.size > 0 && (Int64(items.size) >= maxItems ||
                bytes + Int64(msg.data.size) > maxBytes)) {
                let old = items.remove(at: 0)
                bytes -= Int64(old.data.size)
            }
            items.add(msg)
            bytes += Int64(msg.data.size)
        } finally {
            lock.unlock()
        }
    }

    func Pop(): Option<UDPMessage> {
        lock.lock()
        try {
            if (items.size == 0) {
                return None
            }
            let msg = items.remove(at: 0)
            bytes -= Int64(msg.data.size)
            if (bytes < 0) { bytes = 0 }
            return Some(msg)
        } finally {
            lock.unlock()
        }
    }
}

public class Hysteria2UDPConn {
    private let client: Hysteria2Client
    public let sessionId: UInt32
    private let inbox: Hy2UdpInbox
    private var packetId: UInt16 = 0
    private let reassembler: UDPReassembler = UDPReassembler()

    init(client: Hysteria2Client, sessionId: UInt32, inbox: Hy2UdpInbox) {
        this.client = client
        this.sessionId = sessionId
        this.inbox = inbox
    }

    public func SendTo(address: String, payload: Array<Byte>): Bool {
        client.maybeHopPublic()
        if (payload.size == 0) {
            return false
        }
        let msg = UDPMessage()
        msg.sessionId = sessionId
        msg.packetId = packetId
        packetId += 1
        msg.fragmentId = 0
        msg.fragmentCount = 1
        msg.address = address
        msg.data = payload
        // frameCeiling 取对端通告的 max_datagram_frame_size（0＝对端没带，只受本端包络约束）。
        let maxFrag = MaxFragmentPayload(Int64(msg.address.toArray().size),
            client.Quic().PeerMaxDatagramFrameSize())
        for (frag in FragmentUDPMessage(msg, maxFrag)) {
            if (!client.Quic().SendDatagram(SerializeUDPMessage(frag))) {
                return false
            }
        }
        return true
    }

    // Receive 返回 (address, payload)；无数据返回 None。
    public func Receive(): Option<(String, Array<Byte>)> {
        client.Poll()
        client.pumpUDP()
        let now = DateTime.now().toUnixTimeStamp().toMilliseconds()
        var guard: Int64 = 0
        while (guard < 64) {
            guard += 1
            let msgOpt = inbox.Pop()
            if (msgOpt.isNone()) {
                return None
            }
            if (let Some(full) <- reassembler.Accept(msgOpt.getOrThrow(), now)) {
                return Some(full)
            }
        }
        return None
    }

    // WaitRecv：等下一个 QUIC 收包事件，取代读侧的固定睡眠轮询。
    // 只等不取——取包仍走 Receive()，故不会把别的会话的回包抽干。
    public func WaitRecv(timeout: Duration): Unit {
        client.WaitRecv(timeout)
    }

    // Close：注销会话收件箱，之后的迟到回包直接丢弃。
    public func Close(): Unit {
        client.dropUDP(sessionId)
    }
}

// 单次拨号 + 鉴权的结果；失败时 socket 留给调用方决定何时关（见 Connect 的换端口重试）。
class Hy2Handshake {
    public var qc: Option<QuicClient> = None
    public var h3: Option<H3Client> = None
    public var response: Option<H3Response> = None
    public var err: Option<Exception> = None
    public var error: String = ""
    public var retryable: Bool = false
    public var localPort: UInt16 = 0
}

public class Hysteria2Client {
    private let options: Hysteria2Options
    // quic 由 Connect 写、Close 置 None、Connect 里 spawn 的收包循环与各 tunnel 线程读；
    // 无锁时 worker 线程可能读到半发布的 QuicClient（同 anytls paddingFactory 一类，坑 429）。
    // 对照 Go transport/tuic/v5/client.go:40 的 connMutex：锁内取快照、锁外调 QUIC，
    // 锁序恒为 connMux → QuicClient.lock（QuicClient 永不回调本类，故不成环）。
    private let connMux: Mutex = Mutex()
    private var quic: Option<QuicClient> = None
    private var auth: Option<H3Client> = None
    private var generation: Int64 = 0
    private var serverUdpEnabled: Bool = false
    private var lastError: String = ""
    private var portIndex: Int64 = 0
    private var lastHopMs: Int64 = 0
    private var serverIp: String = ""
    // UDP 会话注册表：sessionId → 收件箱。锁序恒为 connMux → udpMux（pumpUDP 先取 quic 快照再分发）。
    private let udpMux: Mutex = Mutex()
    private let udpInboxes: HashMap<UInt32, Hy2UdpInbox> = HashMap<UInt32, Hy2UdpInbox>()
    private var nextSessionId: UInt32 = 1

    public init(options: Hysteria2Options) {
        this.options = options
    }

    public func LastError(): String {
        return lastError
    }

    private func getQuic(): Option<QuicClient> {
        connMux.lock()
        let cur = quic
        connMux.unlock()
        return cur
    }

    public func setError(msg: String): Unit {
        lastError = msg
    }

    public func Connect(serverAddr: IPSocketAddress): Option<Exception> {
        let qopts = QuicClientOptions()
        qopts.serverName = if (options.sni != "") { options.sni } else { options.server }
        qopts.alpn = options.alpn
        qopts.verify = !options.skipVerify
        qopts.handshakeTimeoutMs = options.handshakeTimeoutMs
        if (options.upMbps > 0) {
            qopts.brutalRateBps = Int64(options.upMbps) * 125000
        }
        if (options.obfsPassword != "") {
            qopts.obfsType = options.obfsType
            qopts.geckoMinPacket = options.geckoMinPacket
            qopts.geckoMaxPacket = options.geckoMaxPacket
            qopts.obfsPassword = options.obfsPassword.toArray()
        }
        connMux.lock()
        serverIp = serverAddr.address.toString()
        lastHopMs = DateTime.now().toUnixTimeStamp().toMilliseconds()
        connMux.unlock()

        // 5 元组黑洞（C-53b-diag 实测）：同一个本地源端口重拨仍会命中同一条被丢弃的流。
        // 握手/鉴权超时类失败允许换源端口再试一次；鉴权被拒是凭证问题，重试只会翻倍请求。
        // 预算闸门：只允许在「再花一倍握手预算」之内重试，超出即直接失败。
        let startedMs = DateTime.now().toUnixTimeStamp().toMilliseconds()
        let retryDeadlineMs = startedMs + options.handshakeTimeoutMs * 2
        var hs = dialAndAuth(serverAddr, qopts)
        if (hs.err.isSome() && hs.retryable &&
            DateTime.now().toUnixTimeStamp().toMilliseconds() < retryDeadlineMs) {
            // 旧 socket 先不关：内核只有在端口仍被占用时才必然给出不同的临时端口。
            let firstPort = hs.localPort
            let stale = hs.qc
            hs = dialAndAuth(serverAddr, qopts)
            if (let Some(f) <- stale) {
                f.Close()
            }
            if (hs.err.isNone()) {
                lastError = "hy2 handshake retried with new local udp port ${firstPort} -> ${hs.localPort}"
            }
        }
        if (hs.err.isSome()) {
            lastError = hs.error
            if (let Some(q) <- hs.qc) {
                q.Close()
            }
            return hs.err
        }
        let qc = hs.qc.getOrThrow()
        let h3 = hs.h3.getOrThrow()
        let r = hs.response.getOrThrow()
        var respRx: Int64 = 0
        var rxAuto = false
        for (h in r.headers) {
            if (h.name == "hysteria-udp") {
                serverUdpEnabled = h.value == "true"
            }
            if (h.name == "hysteria-cc-rx") {
                if (h.value == "auto") {
                    rxAuto = true
                } else if (let Some(v) <- Int64.tryParse(h.value)) {
                    respRx = v
                }
            }
        }
        // 对齐 sing-quic：客户端发送速率 = min(服务端声明的 rx, 本端 up)；auto 走自适应。
        let clientTx = Int64(options.upMbps) * 125000
        var actualTx = respRx
        if (actualTx == 0 || (clientTx > 0 && actualTx > clientTx)) {
            actualTx = clientTx
        }
        if (rxAuto) {
            qc.SetBrutalRate(0)
        } else if (actualTx > 0) {
            qc.SetBrutalRate(actualTx)
        }
        let gen = installSession(qc, h3)
        // 后台收包/ACK：空闲时也持续驱动 QUIC，避免 ACK 饥饿导致 PTO/RTT 膨胀。
        // 这里用阻塞式驱动而不是 Poll()+固定 2ms sleep：阻塞期间线程停在 socket 的
        // receiveTimeout 上（不持状态锁、不空转抢锁），有包时立刻处理，没包时让出 CPU。
        // 旧写法必须靠 2ms sleep 是因为 Poll() 抢不到 recvMux 就立刻返回，
        // 去掉 sleep 会变成 tryLock 自旋并和出站线程争锁（实测吞吐崩到 0.4-8 MB/s）。
        spawn {
            while (!qc.IsClosed()) {
                try {
                    qc.PollBlocking()
                } catch (_: Exception) {
                    qc.Close()
                } catch (_: Error) {
                    qc.Close()
                }
            }
            cleanupQuic(gen, qc)
        }
        return None
    }

    // 单次拨号 + 鉴权。失败时**不关** socket：调用方要靠「旧端口仍被占用」逼内核换源端口。
    private func dialAndAuth(serverAddr: IPSocketAddress, qopts: QuicClientOptions): Hy2Handshake {
        let hs = Hy2Handshake()
        qopts.keepSocketOnDialFailure = true
        let qc = QuicClient(qopts)
        hs.qc = Some(qc)
        let derr = qc.Dial(serverAddr)
        hs.localPort = qc.LocalPort()
        if (derr.isSome()) {
            hs.error = qc.LastError()
            hs.retryable = true
            hs.err = derr
            return hs
        }
        let h3 = H3Client(qc)
        hs.h3 = Some(h3)
        let headers = [
            H3Header(":method", "POST"),
            H3Header(":scheme", "https"),
            H3Header(":authority", AuthURLHost),
            H3Header(":path", AuthURLPath),
            H3Header("hysteria-auth", options.password),
            // cc-rx 的单位是字节/秒（StringToBps 对 Mbps 已除以 8）；0 表示交给服务端 BBR。
            H3Header("hysteria-cc-rx", (options.downMbps * 125000).toString()),
            H3Header("hysteria-padding", "0")
        ]
        let idOpt = h3.Request(headers)
        if (idOpt.isNone()) {
            hs.error = "auth request failed"
            hs.retryable = true
            hs.err = Some(Exception(hs.error))
            return hs
        }
        let resp = h3.ReadResponse(idOpt.getOrThrow(), Int64(5000))
        if (resp.isNone()) {
            hs.error = "auth timeout"
            hs.retryable = true
            hs.err = Some(Exception(hs.error))
            return hs
        }
        let r = resp.getOrThrow()
        if (r.status != StatusAuthOK) {
            hs.error = "auth rejected: ${r.status}"
            hs.retryable = false
            hs.err = Some(Exception(hs.error))
            return hs
        }
        hs.response = Some(r)
        return hs
    }

    private func installSession(q: QuicClient, h3: H3Client): Int64 {
        connMux.lock()
        try {
            generation += 1
            quic = Some(q)
            auth = Some(h3)
            return generation
        } finally {
            connMux.unlock()
        }
    }

    private func cleanupQuic(gen: Int64, q: QuicClient): Unit {
        connMux.lock()
        var current = false
        try {
            current = generation == gen
            if (current) {
                quic = None
                auth = None
            }
        } finally {
            connMux.unlock()
        }
        if (current) {
            udpMux.lock()
            try {
                udpInboxes.clear()
            } finally {
                udpMux.unlock()
            }
        }
        q.Close()
    }

    public func Quic(): QuicClient {
        return getQuic().getOrThrow()
    }

    // 连接已回收时安全返回 None，不抛 getOrThrow 异常。
    public func TryQuic(): Option<QuicClient> {
        return getQuic()
    }

    // 连接失效后适配层应重建，而不是永久复用已关闭的客户端。
    public func IsAlive(): Bool {
        if (let Some(q) <- getQuic()) {
            return !q.IsClosed()
        }
        return false
    }

    private func maybeHop(): Unit {
        if (options.ports.size <= 1 || options.hopIntervalMs <= 0) {
            return
        }
        let now = DateTime.now().toUnixTimeStamp().toMilliseconds()
        connMux.lock()
        if (now - lastHopMs < options.hopIntervalMs) {
            connMux.unlock()
            return
        }
        portIndex = (portIndex + 1) % Int64(options.ports.size)
        lastHopMs = now
        let ip = serverIp
        let idx = portIndex
        connMux.unlock()
        if (let Some(q) <- getQuic()) {
            q.SetServer(IPSocketAddress(IPAddress.parse(ip), options.ports[idx]))
        }
    }

    public func Poll(): Unit {
        if (let Some(q) <- getQuic()) {
            q.Poll()
        }
    }

    // WaitRecv：让读侧阻塞到下一个收包事件，最多睡 timeout。
    // 连接已回收时没有事件可等，退化为睡满 timeout——否则会退化成不睡眠的空转。
    public func WaitRecv(timeout: Duration): Unit {
        if (let Some(q) <- getQuic()) {
            q.WaitRecv(timeout)
        } else {
            sleep(timeout)
        }
    }

    public func maybeHopPublic(): Unit {
        maybeHop()
    }

    public func ServerUdpEnabled(): Bool {
        return serverUdpEnabled
    }

    public func DialTCP(host: String, port: UInt16): Option<Hysteria2TCPConn> {
        maybeHop()
        if (let Some(q) <- getQuic()) {
            let id = q.OpenStream()
            let addr = "${host}:${port}"
            let req = WriteTCPRequest(addr, Array<Byte>(0, repeat: 0), Array<Byte>(0, repeat: 0))
            if (!q.WriteStream(id, req, false)) {
                lastError = "tcp request write failed"
                return None
            }
            // TCPResponse 与首块服务器数据一起到达，由连接首次 Read 解析。
            return Some(Hysteria2TCPConn(this, id))
        }
        return None
    }

    public func OpenUDP(): Option<Hysteria2UDPConn> {
        if (let Some(_) <- getQuic()) {
            // sessionId 必须是本客户端内单调唯一的分诊键：旧写法由 now_ms 派生，
            // 同毫秒并发的两个会话拿到同一个号，回包互相认领（并发串话的根因之一）。
            udpMux.lock()
            try {
                var id = nextSessionId
                while (udpInboxes.contains(id)) {
                    id += 1
                }
                nextSessionId = id + 1
                let inbox = Hy2UdpInbox()
                udpInboxes.add(id, inbox)
                return Some(Hysteria2UDPConn(this, id, inbox))
            } finally {
                udpMux.unlock()
            }
        }
        return None
    }

    // pumpUDP：把共用的 datagram 队列按 sessionId 分发到各会话收件箱。
    // 任何一条会话调用都只会把别人的包**归位**而不是销毁，故谁先到都不丢包。
    public func pumpUDP(): Unit {
        let qOpt = getQuic()
        if (qOpt.isNone()) {
            return
        }
        let raws = qOpt.getOrThrow().TakeDatagrams()
        for (raw in raws) {
            if (let Some(msg) <- ParseUDPMessage(raw)) {
                udpMux.lock()
                let box = udpInboxes.get(msg.sessionId)
                udpMux.unlock()
                if (let Some(b) <- box) {
                    b.Push(msg)
                }
            }
        }
    }

    // dropUDP：注销会话收件箱。
    func dropUDP(sessionId: UInt32): Unit {
        udpMux.lock()
        udpInboxes.remove(sessionId)
        udpMux.unlock()
    }

    public func Close(): Unit {
        // 先下线再关：避免 worker 线程拿到一个正在关闭的连接继续收发。
        connMux.lock()
        let qOpt = quic
        quic = None
        auth = None
        connMux.unlock()
        udpMux.lock()
        udpInboxes.clear()
        udpMux.unlock()
        if (let Some(q) <- qOpt) {
            q.Close()
        }
    }
}

// 尝试解析 TCPResponse 头；数据不足返回 None。
func parseResponsePrefix(data: Array<Byte>): Option<(Bool, String, Array<Byte>)> {
    if (data.size < 2) {
        return None
    }
    let ok = data[0] == 0
    let lenOpt = ReadVarint(data, 1)
    if (lenOpt.isNone()) {
        return None
    }
    let (msgLen, p1) = lenOpt.getOrThrow()
    if (Int64(msgLen) > MaxMessageLength || p1 + Int64(msgLen) > data.size) {
        return None
    }
    let msg = String.fromUtf8(data[p1..p1 + Int64(msgLen)])
    var pos = p1 + Int64(msgLen)
    let padOpt = ReadVarint(data, pos)
    if (padOpt.isNone()) {
        return None
    }
    let (padLen, p2) = padOpt.getOrThrow()
    if (Int64(padLen) > MaxPaddingLength || p2 + Int64(padLen) > data.size) {
        return None
    }
    pos = p2 + Int64(padLen)
    return Some((ok, msg, data[pos..data.size]))
}

public func ParsePorts(spec: String): ArrayList<UInt16> {
    let out = ArrayList<UInt16>()
    for (part in spec.split(",")) {
        let text = part.trimAscii()
        if (text == "") {
            continue
        }
        let dash = text.indexOf("-")
        if (dash.isSome()) {
            let d = dash.getOrThrow()
            let a = Int64.tryParse(text[0..d])
            let b = Int64.tryParse(text[d + 1..text.size])
            if (a.isSome() && b.isSome()) {
                var p = a.getOrThrow()
                let end = b.getOrThrow()
                while (p <= end && out.size < 256) {
                    if (p > 0 && p < 65536) {
                        out.add(UInt16(p))
                    }
                    p += 1
                }
            }
        } else {
            let v = Int64.tryParse(text)
            if (v.isSome() && v.getOrThrow() > 0 && v.getOrThrow() < 65536) {
                out.add(UInt16(v.getOrThrow()))
            }
        }
    }
    return out
}
