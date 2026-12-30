package mutsumi_proto.transport.tuic

// TUIC v5 客户端（对齐 mihomo transport/tuic/v5/client.go）：
// QUIC(h3) + 单向流认证（TLS exporter token）+ Connect 流（TCP）+ DATAGRAM（UDP）。

import std.collection.{ArrayList, HashMap}
import std.net.{IPAddress, IPSocketAddress}
import std.sync.Mutex
import std.time.DateTime

import mutsumi_base.common.context
import mutsumi_base.common.net as cnet
import mutsumi_base.common.netip
import mutsumi_core.component.quic
import mutsumi_core.component.resolver

public class TuicClientOptions {
    public var server: String = ""
    public var port: UInt16 = 443
    public var uuid: String = ""
    public var password: String = ""
    public var sni: String = ""
    public var alpn: String = "h3"
    public var skipVerify: Bool = true
    public var requestTimeoutMs: Int64 = 5000
    public var heartbeatMs: Int64 = 10000
    // native（DATAGRAM）或 quic（Packet over uni stream）
    public var udpRelayMode: String = "native"
    public var maxDatagramPayload: Int64 = 1000

    public init() {
    }
}

let MaxTuicPacketStreamBytes: Int64 = 65536

class TuicUdpInbox {
    private let lock: Mutex = Mutex()
    private var items: ArrayList<Array<Byte>> = ArrayList<Array<Byte>>()
    private var head: Int64 = 0
    private var totalBytes: Int64 = 0
    private let maxItems: Int64
    private let maxBytes: Int64

    init() {
        this.maxItems = 8192
        this.maxBytes = 8 * 1024 * 1024
    }

    init(maxItems: Int64, maxBytes: Int64) {
        this.maxItems = if (maxItems > 0) { maxItems } else { 8192 }
        this.maxBytes = if (maxBytes > 0) { maxBytes } else { 8 * 1024 * 1024 }
    }

    private func compactIfNeeded(): Unit {
        if (head <= 0) {
            return
        }
        if (head >= Int64(items.size)) {
            items.clear()
            head = 0
            return
        }
        if (head >= 64 && head * 2 >= Int64(items.size)) {
            let rest = ArrayList<Array<Byte>>()
            var i = head
            while (i < Int64(items.size)) {
                rest.add(items[i])
                i += 1
            }
            items = rest
            head = 0
        }
    }

    func Push(data: Array<Byte>): Unit {
        lock.lock()
        try {
            let copy = Array<Byte>(data.size, repeat: 0)
            for (i in 0..data.size) { copy[i] = data[i] }
            items.add(copy)
            totalBytes += Int64(copy.size)
            while (Int64(items.size) - head > maxItems || totalBytes > maxBytes) {
                if (head >= Int64(items.size)) {
                    break
                }
                let old = items[head]
                totalBytes -= Int64(old.size)
                head += 1
            }
            if (totalBytes < 0) { totalBytes = 0 }
            compactIfNeeded()
        } finally {
            lock.unlock()
        }
    }

    func Pop(): Option<Array<Byte>> {
        lock.lock()
        try {
            if (head >= Int64(items.size)) {
                items.clear()
                head = 0
                totalBytes = 0
                return None
            }
            let out = items[head]
            head += 1
            totalBytes -= Int64(out.size)
            if (totalBytes < 0) { totalBytes = 0 }
            compactIfNeeded()
            return Some(out)
        } finally {
            lock.unlock()
        }
    }
}

public class TuicTCPConn <: cnet.Conn {
    private let qc: quic.QuicClient
    private let id: Int64
    private var pending: Array<Byte> = Array<Byte>(0, repeat: 0)
    private let lock: Mutex = Mutex()
    private var closed: Bool = false
    private let localV: cnet.Addr
    private let remoteV: cnet.Addr

    init(qc: quic.QuicClient, id: Int64, local: String, remote: String,
        initial: Array<Byte>) {
        this.qc = qc
        this.id = id
        this.localV = TuicAddrV(local)
        this.remoteV = TuicAddrV(remote)
        this.pending = initial
    }

    private func isClosed(): Bool {
        lock.lock()
        try {
            return closed
        } finally {
            lock.unlock()
        }
    }

    private func markClosed(): Bool {
        lock.lock()
        try {
            if (closed) {
                return false
            }
            closed = true
            return true
        } finally {
            lock.unlock()
        }
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (pending.size > 0) {
            let n = min(pending.size, length)
            for (i in 0..n) { buffer[offset + i] = pending[i] }
            if (n < pending.size) {
                pending = pending[n..pending.size]
            } else {
                pending = Array<Byte>(0, repeat: 0)
            }
            return (n, None)
        }
        while (true) {
            if (isClosed() || qc.IsClosed()) {
                return (0, Some(cnet.EOFException()))
            }
            match (qc.ReadStream(id)) {
                case Some(data) =>
                    if (data.size == 0) {
                        let _ = markClosed()
                        return (0, Some(cnet.EOFException()))
                    }
                    let n = min(Int64(data.size), length)
                    for (i in 0..n) { buffer[offset + i] = data[i] }
                    if (n < data.size) {
                        pending = data[n..data.size]
                    }
                    return (n, None)
                case None =>
                    qc.WaitRecv(Duration.millisecond * 2)
            }
        }
        return (0, None)
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (isClosed()) {
            return (0, Some(Exception("tuic stream closed")))
        }
        let copy = Array<Byte>(length, repeat: 0)
        for (i in 0..length) { copy[i] = buffer[offset + i] }
        if (!qc.WriteStream(id, copy, false)) {
            return (0, Some(Exception("tuic stream write failed")))
        }
        return (length, None)
    }

    public func Close(): Unit {
        if (markClosed()) {
            qc.CloseStream(id)
        }
    }

    public func LocalAddr(): cnet.Addr {
        return localV
    }

    public func RemoteAddr(): cnet.Addr {
        return remoteV
    }

    public func SetDeadline(_: Int64): Unit {
    }

    public func SetReadDeadline(_: Int64): Unit {
    }

    public func SetWriteDeadline(_: Int64): Unit {
    }
}

public class TuicUDPConn {
    private let client: TuicClient
    private let assocId: UInt16
    private let remote: String
    private let inbox: TuicUdpInbox
    private let lock: Mutex = Mutex()
    private var pktId: UInt16 = 0
    private var closed: Bool = false

    init(client: TuicClient, assocId: UInt16, remote: String, inbox: TuicUdpInbox) {
        this.client = client
        this.assocId = assocId
        this.remote = remote
        this.inbox = inbox
    }

    @OverflowWrapping
    public func Send(payload: Array<Byte>): Bool {
        lock.lock()
        var pid: UInt16 = 0
        var alreadyClosed = false
        try {
            if (closed) {
                alreadyClosed = true
            } else {
                pid = pktId
                pktId += 1
            }
        } finally {
            lock.unlock()
        }
        if (alreadyClosed) {
            return false
        }
        let maxPayload = client.MaxDatagramPayload()
        let streamMode = client.RelayMode() == "quic"
        let chunks = Int64((Int64(payload.size) + maxPayload - 1) / maxPayload)
        if (chunks <= 1) {
            let p = TuicPacket()
            p.assocId = assocId
            p.pktId = pid
            p.fragTotal = 1
            p.fragId = 0
            p.addr = remote
            p.data = payload
            if (let Some(raw) <- SerializeTuicPacket(p)) {
                if (streamMode) {
                    return client.SendPacketStream(raw)
                }
                return client.SendDatagram(raw)
            }
            return false
        }
        var i: Int64 = 0
        while (i < chunks) {
            let start = i * maxPayload
            var end = start + maxPayload
            if (end > payload.size) { end = payload.size }
            let frag = Array<Byte>(end - start, repeat: 0)
            for (j in start..end) { frag[j - start] = payload[j] }
            let p = TuicPacket()
            p.assocId = assocId
            p.pktId = pid
            p.fragTotal = chunks
            p.fragId = i
            p.addr = remote
            p.data = frag
            if (let Some(raw) <- SerializeTuicPacket(p)) {
                let ok = if (streamMode) {
                    client.SendPacketStream(raw)
                } else {
                    client.SendDatagram(raw)
                }
                if (!ok) {
                    return false
                }
            } else {
                return false
            }
            i += 1
        }
        return true
    }

    public func Receive(): Option<Array<Byte>> {
        lock.lock()
        var alreadyClosed = false
        try {
            alreadyClosed = closed
        } finally {
            lock.unlock()
        }
        if (alreadyClosed) {
            return None
        }
        return inbox.Pop()
    }

    public func WaitRecv(timeout: Duration): Unit {
        client.WaitRecv(timeout)
    }

    public func Close(): Unit {
        lock.lock()
        var first = false
        try {
            if (!closed) {
                closed = true
                first = true
            }
        } finally {
            lock.unlock()
        }
        if (first) {
            client.DropAssoc(assocId)
        }
    }
}

public class TuicClient {
    private let options: TuicClientOptions
    private let lock: Mutex = Mutex()
    private var qc: Option<quic.QuicClient> = None
    private var closed: Bool = false
    private var pollStarted: Bool = false
    private var generation: Int64 = 0
    private let inboxes: HashMap<UInt16, TuicUdpInbox> = HashMap<UInt16, TuicUdpInbox>()
    private let defrag: TuicDefrag = TuicDefrag()
    private var nextAssoc: UInt16 = 1
    private var lastDefragMs: Int64 = 0
    private var lastHeartbeatMs: Int64 = 0

    public init(options: TuicClientOptions) {
        this.options = options
    }

    public func Connect(): Option<Exception> {
        let uuidHexOpt = NormalizeUuid(options.uuid)
        if (uuidHexOpt.isNone()) {
            return Some(Exception("tuic: invalid uuid"))
        }
        let uuidBytesOpt = UuidBytes(uuidHexOpt.getOrThrow())
        if (uuidBytesOpt.isNone()) {
            return Some(Exception("tuic: invalid uuid bytes"))
        }
        let uuidBytes = uuidBytesOpt.getOrThrow()

        var ipText = options.server
        match (netip.ParseAddr(options.server)) {
            case Some(ip) => ipText = ip.toString()
            case None =>
                let (ip, err) = resolver.ResolveIPWithResolver(context.Background(), options.server, None)
                if (err.isSome() || !ip.IsValid()) {
                    return Some(Exception("tuic: resolve ${options.server} failed"))
                }
                ipText = ip.toString()
        }
        let qopts = quic.QuicClientOptions()
        qopts.serverName = if (options.sni != "") { options.sni } else { options.server }
        qopts.alpn = options.alpn
        qopts.verify = !options.skipVerify
        qopts.handshakeTimeoutMs = options.requestTimeoutMs
        let q = quic.QuicClient(qopts)
        if (let Some(e) <- q.Dial(IPSocketAddress(IPAddress.parse(ipText), options.port))) {
            q.Close()
            return Some(e)
        }
        // TUIC v5 token：TLS exporter(label=uuid, context=password, 32B)
        let tokenOpt = q.ExportKeyingMaterial(uuidBytes, options.password.toArray(), 32)
        if (tokenOpt.isNone()) {
            q.Close()
            return Some(Exception("tuic: exporter failed"))
        }
        let token = tokenOpt.getOrThrow()
        let frame = ArrayList<Byte>()
        frame.add(TuicVersion)
        frame.add(0x00)
        for (b in uuidBytes) { frame.add(b) }
        for (b in token) { frame.add(b) }
        let sid = q.OpenUniStream()
        if (!q.WriteStream(sid, frame.toArray(), true)) {
            q.Close()
            return Some(Exception("tuic: auth write failed"))
        }
        let gen = installSession(q)
        spawn { pollLoop(q, gen) }
        return None
    }

    private func installSession(q: quic.QuicClient): Int64 {
        lock.lock()
        try {
            generation += 1
            qc = Some(q)
            closed = false
            pollStarted = true
            return generation
        } finally {
            lock.unlock()
        }
    }

    public func MaxDatagramPayload(): Int64 {
        return options.maxDatagramPayload
    }

    public func RelayMode(): String {
        return options.udpRelayMode
    }

    public func SendPacketStream(raw: Array<Byte>): Bool {
        lock.lock()
        var qOpt: Option<quic.QuicClient> = None
        try {
            qOpt = qc
        } finally {
            lock.unlock()
        }
        match (qOpt) {
            case Some(q) =>
                let sid = q.OpenUniStream()
                return q.WriteStream(sid, raw, true)
            case None =>
                return false
        }
    }

    public func SendDatagram(raw: Array<Byte>): Bool {
        lock.lock()
        var qOpt: Option<quic.QuicClient> = None
        try {
            qOpt = qc
        } finally {
            lock.unlock()
        }
        match (qOpt) {
            case Some(q) => return q.SendDatagram(raw)
            case None => return false
        }
    }

    public func IsAlive(): Bool {
        lock.lock()
        var qOpt: Option<quic.QuicClient> = None
        var done = false
        try {
            qOpt = qc
            done = closed
        } finally {
            lock.unlock()
        }
        if (done) { return false }
        match (qOpt) {
            case Some(q) => return !q.IsClosed()
            case None => return false
        }
    }

    private func finishPoll(gen: Int64, q: quic.QuicClient): Unit {
        lock.lock()
        try {
            if (generation == gen) {
                closed = true
                qc = None
                try { inboxes.clear() } catch (_: Exception) {}
            }
        } finally {
            lock.unlock()
        }
        q.Close()
    }

    private func pollLoop(q: quic.QuicClient, gen: Int64): Unit {
        lastHeartbeatMs = DateTime.now().toUnixTimeStamp().toMilliseconds()
        try {
            while (true) {
                lock.lock()
                var done = false
                try {
                    done = closed
                } finally {
                    lock.unlock()
                }
                if (done || q.IsClosed()) {
                    break
                }
                q.PollBlocking()
                for (dg in q.TakeDatagrams()) {
                    handleDatagram(dg)
                }
                var uniCount: Int64 = 0
                while (uniCount < 64) {
                    let uniOpt = q.AcceptUniStream()
                    if (uniOpt.isNone()) { break }
                    uniCount += 1
                    readPacketStream(q, uniOpt.getOrThrow())
                }
                let now = DateTime.now().toUnixTimeStamp().toMilliseconds()
                if (now - lastDefragMs > 2000) {
                    lastDefragMs = now
                    defrag.DropOld()
                }
                if (options.heartbeatMs > 0 && now - lastHeartbeatMs >= options.heartbeatMs) {
                    lastHeartbeatMs = now
                    let _ = q.SendDatagram([UInt8(TuicVersion), UInt8(0x04)])
                }
            }
        } catch (_: Exception) {
            finishPoll(gen, q)
            return
        } catch (_: Error) {
            finishPoll(gen, q)
            return
        }
        finishPoll(gen, q)
    }

    private func readPacketStream(q: quic.QuicClient, id: Int64): Unit {
        let buf = ArrayList<Byte>()
        let deadline = DateTime.now().toUnixTimeStamp().toMilliseconds() + 2000
        while (DateTime.now().toUnixTimeStamp().toMilliseconds() < deadline && !q.IsClosed()) {
            if (let Some(d) <- q.ReadStream(id)) {
                if (d.size == 0) { break }
                let remaining = MaxTuicPacketStreamBytes - Int64(buf.size)
                if (remaining <= 0) { break }
                if (Int64(d.size) > remaining) {
                    var i: Int64 = 0
                    while (i < remaining) {
                        buf.add(d[i])
                        i += 1
                    }
                    break
                }
                for (b in d) { buf.add(b) }
                if (Int64(buf.size) >= MaxTuicPacketStreamBytes) { break }
            } else {
                q.WaitRecv(Duration.millisecond * 2)
            }
        }
        if (buf.size >= 2) {
            handleDatagram(buf.toArray())
        }
    }

    private func handleDatagram(raw: Array<Byte>): Unit {
        match (ParseTuicPacket(raw)) {
            case Some(p0) =>
                let pOpt = defrag.Accept(p0)
                if (pOpt.isNone()) { return }
                let p = pOpt.getOrThrow()
                lock.lock()
                let inbox = inboxes.get(p.assocId)
                lock.unlock()
                if (let Some(box) <- inbox) {
                    box.Push(p.data)
                }
            case None => ()
        }
    }

    public func WaitRecv(timeout: Duration): Unit {
        lock.lock()
        var qOpt: Option<quic.QuicClient> = None
        try {
            qOpt = qc
        } finally {
            lock.unlock()
        }
        if (let Some(q) <- qOpt) {
            q.WaitRecv(timeout)
        }
    }

    public func DialTCP(host: String, port: UInt16): Option<cnet.Conn> {
        lock.lock()
        var qOpt: Option<quic.QuicClient> = None
        try {
            qOpt = qc
        } finally {
            lock.unlock()
        }
        let q = match (qOpt) {
            case Some(v) => v
            case None => return None
        }
        let id = q.OpenStream()
        let frame = ArrayList<Byte>()
        frame.add(TuicVersion)
        frame.add(0x01)
        if (!WriteTuicAddress(frame, cnet.JoinHostPort(host, "${Int64(port)}"))) {
            q.CloseStream(id)
            return None
        }
        if (!q.WriteStream(id, frame.toArray(), false)) {
            q.CloseStream(id)
            return None
        }
        let conn = TuicTCPConn(q, id, "tuic", cnet.JoinHostPort(host, "${Int64(port)}"),
            Array<Byte>(0, repeat: 0))
        return Some(conn)
    }

    @OverflowWrapping
    public func OpenUDP(remote: String): Option<TuicUDPConn> {
        lock.lock()
        try {
            if (closed || qc.isNone()) {
                return None
            }
            var id = nextAssoc
            var attempts: Int64 = 0
            while (inboxes.contains(id) && attempts < 65536) {
                id += 1
                attempts += 1
            }
            if (inboxes.contains(id)) {
                return None
            }
            nextAssoc = id + 1
            let inbox = TuicUdpInbox()
            inboxes.add(id, inbox)
            return Some(TuicUDPConn(this, id, remote, inbox))
        } finally {
            lock.unlock()
        }
    }

    func DropAssoc(assocId: UInt16): Unit {
        lock.lock()
        var qOpt: Option<quic.QuicClient> = None
        try {
            qOpt = qc
            inboxes.remove(assocId)
        } finally {
            lock.unlock()
        }
        if (let Some(q) <- qOpt) {
            let frame = ArrayList<Byte>()
            frame.add(TuicVersion)
            frame.add(0x03)
            frame.add(UInt8((Int64(assocId) >> 8) & 0xff))
            frame.add(UInt8(Int64(assocId) & 0xff))
            let sid = q.OpenUniStream()
            let _ = q.WriteStream(sid, frame.toArray(), true)
        }
    }

    public func Close(): Unit {
        lock.lock()
        var qOpt: Option<quic.QuicClient> = None
        try {
            qOpt = qc
            closed = true
            qc = None
            try { inboxes.clear() } catch (_: Exception) {}
        } finally {
            lock.unlock()
        }
        if (let Some(q) <- qOpt) {
            q.Close()
        }
    }
}