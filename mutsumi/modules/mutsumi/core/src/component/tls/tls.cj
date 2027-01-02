// TLS 连接层（mutsumi_core.component.tls）
//
// 对照上游：
//   - component/tls/utls.go：Client(c, config)/Server(c, config)/Config —— utls
//     后端；本移植 OpenSSL 后端，fingerprint/uTLS 指纹伪装 [-]（证书链与
//     ClientHello 为 OpenSSL 默认形态，公网环境可被指纹识别，功能不受影响）。
//   - transport/vmess/tls.go TLSConfig.ToStdConfig：ServerName/
//     InsecureSkipVerify/NameCertVerify/NextProtos 对齐（批 106 补
//     name-cert-verify：sslSetVerifyHost 指定校验名）；FingerPrint/ClientFingerprint
//     [-]（无 utls）；Certificate/PrivateKey 仅服务端（测试）路径消费。
//   - REALITY/ECH/ShadowTLS/Restls/JLS/TLSMirror [-]（依赖 utls/独立协议栈）。
//
// 连接形态：mem BIO 双向泵（对照 Go crypto/tls 的 net.Conn 包装语义）：
//   Read  ← SSL_read ← rbio ←（泵入）← inner.Read
//   Write → SSL_write → wbio →（泵出）→ inner.Write
// WANT_READ/WANT_WRITE 循环驱动握手与记录层；SSL_ERROR_ZERO_RETURN → EOF。
//
// 并发契约（对照 Go tls.Conn）：允许一读一写并发（读锁/写锁分离）；
// 同方向并发由调用方约束（OpenSSL 1.1+ SSL 对象语义）。
package mutsumi_core.component.tls

import std.collection.{ArrayList, HashMap}
import std.env.getVariable
import std.sync.Mutex
import std.time.DateTime

import mutsumi_base.common.crypto.SHA256
import mutsumi_base.common.io
import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.pool
import mutsumi_base.common.pool.{TinySlabPool, SmallSlabPool, LargeSlabPool, RelaySlabPool,
    TinySlabSize, SmallSlabSize, LargeSlabSize, RawSlab, CopyArrayToRaw, CopyRawToArray}
import mutsumi_core.component.ca

// TLSConfig：对照 vmess.TLSConfig.ToStdConfig 的 std 三要素 + 服务端证书对。
public class TLSConfig {
    // SNI + 证书校验主机名（Go tls.Config.ServerName 语义）
    public var ServerName: String = ""

    // 跳过证书校验（Go InsecureSkipVerify 语义；true → SSL_VERIFY_NONE）
    public var InsecureSkipVerify: Bool = false

    // 用该 DNS 名校验证书链（Go ca.NameCertVerify 语义）：非空时忽略
    // InsecureSkipVerify，始终 PEER 校验并用此名做 hostname 校验（SNI 仍用 ServerName）
    public var NameCertVerify: String = ""

    // ALPN 提议列表（wire format 内部构造；协商结果经 TlsConn.NegotiatedProtocol）
    public var NextProtos: ArrayList<String> = ArrayList<String>()

    // 自定义 CA（PEM 文本；非空时附加进 X509_STORE，系统 CA 池仍生效）
    public var CaPem: String = ""

    // 证书/私钥（PEM 文本）：Server() 用作服务端证书；Client() 非空时作为
    // 客户端证书发送（mTLS，对齐 Go tls.Config.GetClientCertificate）
    public var CertificatePem: String = ""

    public var KeyPem: String = ""

    // 服务端要求客户端证书时的 CA（PEM 文本；非空 → 校验并强制客户端提供证书）
    public var ClientCaPem: String = ""

    // 证书 SHA-256 pin（hex，可含 ':'）；非空时忽略系统链校验，握手后比对
    // 对端证书链（对齐 ca.NewFingerprintVerifier）
    public var Fingerprint: String = ""

    // 握手截止（毫秒，0 = 不限）。对齐上游 http.Transport.TLSHandshakeTimeout：
    // 握手期给内层连接挂绝对 deadline，握手结束（无论成败）立刻清回无限，
    // 否则数据面会继承这个短截止。
    public var HandshakeTimeoutMs: Int64 = 0

    // 版本上限（0=不设；771=0x0303=TLS1.2）。对齐 Go tls.Config.MaxVersion：
    // 上游 shadowtls client.go:164-166 在 version==1 时强制 TLS1.2——v1 的服务端
    // 中继按 TLS1.2 记录形状判定握手结束，TLS1.3 的客户端 Finished 混在
    // application_data 记录里会被判成 "unexpected TLS record type: 23"。
    public var MaxVersion: Int64 = 0

    // 关闭 TLS1.3 NewSessionTicket（num_tickets=0）。批 154-F 起 shadow-tls **入站**
    // 已改回上游的中继模型（证书属于 handshake.dest，入站不终止 TLS），因此内核侧
    // 不再需要它——上游中继到 dest 后即关链路，天然不会追加票证。保留给"本端自己
    // 终止 TLS 又要把裸 conn 交给上层"的场景（测试里的伪装站点就是）：票证记录外层
    // 也是 23 号，握手后才到达的票证会直接落在假 TLS 记录数据面上、把首条记录顶掉，
    // 而 Go crypto/tls 只在 Handshake() 内用零 deadline 捞同批票证，捞不到就解析失败。
    public var DisableSessionTickets: Bool = false

    public init() {
    }
}

func tlsSlabCall<R>(n: Int64, body: (CPointer<UInt8>) -> R): R {
    if (n > LargeSlabSize) {
        throw Exception("tls: pinned buffer too large")
    }
    let tier = if (n <= TinySlabSize) {
        0
    } else if (n <= SmallSlabSize) {
        1
    } else {
        2
    }
    let slab = if (tier == 0) {
        TinySlabPool.Borrow()
    } else if (tier == 1) {
        SmallSlabPool.Borrow()
    } else {
        LargeSlabPool.Borrow()
    }
    try {
        return body(slab.ptr)
    } finally {
        if (tier == 0) {
            TinySlabPool.Release(slab)
        } else if (tier == 1) {
            SmallSlabPool.Release(slab)
        } else {
            LargeSlabPool.Release(slab)
        }
    }
}

// TlsConn：TLS 包装后的 net.Conn（对照 Go tls.Conn）。
public class TlsConn <: net.Conn & net.SlabConn & net.WithUpstream {
    private let ctx: CPointer<Unit>
    private let ownsCtx: Bool
    private let ssl: CPointer<Unit>
    private let rbio: CPointer<Unit>
    private let wbio: CPointer<Unit>
    private let inner: net.Conn
    private let slabInner: Option<net.SlabConn>
    private let sessionKey: String
    private var sessionReused: Bool = false
    private var ticketCaptureTries: Int64 = 0
    private var lastSessionRef: CPointer<Unit> = CPointer<Unit>()
    private let readMu: Mutex = Mutex()
    private let writeMu: Mutex = Mutex()
    // OpenSSL 同一 SSL* 不支持 SSL_read/SSL_write 并发（会偶发 bad record）；
    // 仅串行化 SSL_* 调用本身，BIO 泵仍走 readMu/writeMu。
    private let sslMu: Mutex = Mutex()
    private let closeMu: Mutex = Mutex()
    private var closed: Bool = false
    private let inBuf: Array<Byte> = Array<Byte>(16384, repeat: 0)
    private let pumpBuf: Array<Byte> = Array<Byte>(16384, repeat: 0)

    init(ctx: CPointer<Unit>, ownsCtx: Bool, ssl: CPointer<Unit>, rbio: CPointer<Unit>,
        wbio: CPointer<Unit>, inner: net.Conn, sessionKey!: String = "") {
        this.ctx = ctx
        this.ownsCtx = ownsCtx
        this.ssl = ssl
        this.rbio = rbio
        this.wbio = wbio
        this.inner = inner
        this.slabInner = net.SlabChain(inner)
        this.sessionKey = sessionKey
    }

    // ---- 连接状态（对照 Go tls.ConnectionState）----

    // 本连接是否命中了 TLS 会话复用（SSL_session_reused == 1）。
    public func SessionReused(): Bool {
        return sessionReused
    }

    // 返回底层 SSL_CTX 的只读标识地址（供观测/测试核验共享 SSL_CTX 复用）。
    public func ContextId(): UIntNative {
        return ctx.toUIntNative()
    }

    // 捕获可复用的 SSL_SESSION（TLS 1.2 在握手后即可用，TLS 1.3 在首轮 Read
    // 收到 NewSessionTicket 后可用）。返回是否成功捕获到新会话。
    func captureSession(): Bool {
        if (sessionKey == "") {
            return false
        }
        var oldRef = CPointer<Unit>()
        sslMu.lock()
        if (closed) {
            sslMu.unlock()
            return false
        }
        let sess = unsafe { SSL_get1_session(ssl) }
        if (sess.isNull()) {
            sslMu.unlock()
            return false
        }
        if (!lastSessionRef.isNull() && lastSessionRef.toUIntNative() == sess.toUIntNative()) {
            unsafe { SSL_SESSION_free(sess) }
            sslMu.unlock()
            return false
        }
        if (unsafe { SSL_SESSION_is_resumable(sess) } != 1 || unsafe { SSL_SESSION_up_ref(sess) } != 1) {
            unsafe { SSL_SESSION_free(sess) }
            sslMu.unlock()
            return false
        }
        oldRef = lastSessionRef
        lastSessionRef = sess
        sslMu.unlock()
        if (!oldRef.isNull()) {
            unsafe { SSL_SESSION_free(oldRef) }
        }
        storeClientSession(sessionKey, sess)
        return true
    }

    func maybeCapturePostReadTicket(): Unit {
        if (sessionKey == "" || ticketCaptureTries >= 32) {
            return
        }
        ticketCaptureTries += 1
        let _ = captureSession()
    }

    func onHandshakeVerified(): Unit {
        sessionReused = (unsafe { SSL_session_reused(ssl) } == 1)
        let _ = captureSession()
    }

    // 协商 TLS 版本（如 "TLSv1.3"）
    public func Version(): String {
        let cs = unsafe { SSL_get_version(ssl) }
        if (cs.isNull()) {
            return ""
        }
        return cs.toString()
    }

    // 协商密码套件名（如 "TLS_AES_256_GCM_SHA384"）
    public func Cipher(): String {
        let c = unsafe { SSL_get_current_cipher(ssl) }
        if (c.isNull()) {
            return ""
        }
        let n = unsafe { SSL_CIPHER_get_name(c) }
        if (n.isNull()) {
            return ""
        }
        return n.toString()
    }

    // ALPN 协商结果（未协商为 ""；对照 Go ConnectionState.NegotiatedProtocol）。
    public func NegotiatedProtocol(): String {
        let slab = TinySlabPool.Borrow()
        try {
            let pData = CPointer<CPointer<UInt8>>(slab.ptr)
            let pLen = unsafe { CPointer<UInt32>(slab.ptr + 8) }
            unsafe {
                pData.write(CPointer<UInt8>())
                pLen.write(UInt32(0))
                SSL_get0_alpn_selected(ssl, pData, pLen)
            }
            let data = unsafe { pData.read() }
            let l = unsafe { pLen.read() }
            if (data.isNull() || l == 0) {
                return ""
            }
            return cptrToString(data, Int64(l))
        } finally {
            TinySlabPool.Release(slab)
        }
    }

    // 握手后把 TLS 层"已读进内存但没解析"的字节交还给调用方：shadow-tls 这类
    // 握手完就回到内层裸 conn 继续读协议的用法必须排空它，否则与客户端 Finished
    // 同批到达的首条记录会永久留在 mem BIO 里。mem BIO 的 BIO_read 只返回现有
    // 字节、不阻塞，因此读到 <=0 即视为排空。
    public func DrainPending(): Array<Byte> {
        var out = Array<Byte>(0, repeat: 0)
        readMu.lock()
        try {
            if (closed) {
                return out
            }
            var go = true
            while (go) {
                // 中转缓冲走分级 SlabPool（4096 精确档）；合并出的 out 是独立数组，
                // 归还后再无任何路径读 tmp。
                let tmp = pool.AcquireSlab(4096)
                var n: Int32 = 0
                var merged = out
                try {
                    sslMu.lock()
                    try {
                        n = tlsSlabCall(Int64(tmp.size), { p =>
                            let r = unsafe { BIO_read(rbio, p, Int32(tmp.size)) }
                            if (r > 0) {
                                CopyRawToArray(p, tmp, 0, Int64(r))
                            }
                            r
                        })
                    } finally {
                        sslMu.unlock()
                    }
                    if (n > 0) {
                        let m = Array<Byte>(out.size + Int64(n), repeat: 0)
                        m[0..out.size] = out[0..out.size]
                        m[out.size..m.size] = tmp[0..Int64(n)]
                        merged = m
                    }
                } finally {
                    pool.ReleaseSlab(tmp)
                }
                out = merged
                if (n <= 0) {
                    go = false
                }
            }
        } finally {
            readMu.unlock()
        }
        return out
    }

    // TLS1.3 服务端在 Finished 之后紧跟 0~N 条 NewSessionTicket，外层记录号也是 23
    // （application_data）。shadow-tls 的数据面回到裸 conn 后按明文假 TLS 记录解析，
    // 撞上这些密文记录就会把票证当成首条数据（v2 读出乱码、v1 连 5 字节头都是
    // `17 03 03 xx xx`）。Go crypto/tls 在 Handshake() 收尾处用零 deadline 先把票证
    // 读完（所以上游回到裸 conn 时看不到票证），本端必须等价排干：mem BIO 上
    // SSL_read 缺记录时立刻返回 WANT_READ 而不阻塞，因此这里不增加拨号时延。
    // 读出的 >0 字节只可能是票证/重协商数据——真 shadow-tls 服务端在收到我们的
    // HMAC 前缀之前不会发任何假 TLS 记录，故可安全丢弃。
    public func DrainTickets(): Unit {
        readMu.lock()
        try {
            if (closed) {
                return
            }
            var i: Int64 = 0
            while (i < 8) {
                i += 1
                // tmp 只用来取档位长度（真正的读缓冲是 tlsSlabCall 的堆外块），故可安全池化。
                let tmp = pool.AcquireSlab(4096)
                let rc = try {
                    sslMu.lock()
                    try {
                        tlsSlabCall(Int64(tmp.size), { p =>
                            unsafe { SSL_read(ssl, p, Int32(tmp.size)) }
                        })
                    } finally {
                        sslMu.unlock()
                    }
                } finally {
                    pool.ReleaseSlab(tmp)
                }
                if (rc <= 0) {
                    return
                }
            }
        } finally {
            readMu.unlock()
        }
    }

    // 交接用释放：只回收 OpenSSL 资源，**不关内层连接**（Close() 会把内层一起关掉，
    // 而 shadow-tls 数据面还要继续用那条裸 conn）。调用方保证此后不再并发读写本对象。
    public func ReleaseKeepInner(): Unit {
        readMu.lock()
        try {
            destroy()
        } finally {
            readMu.unlock()
        }
    }

    // ---- io.Reader ----

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        readMu.lock()
        try {
            if (closed) {
                return (0, Some(net.ErrClosedException()))
            }
            if (length < 0 || offset < 0 || offset > buffer.size || length > buffer.size - offset) {
                return (0, Some(IllegalArgumentException("tls: read buffer out of range")))
            }
            if (length == 0) {
                return (0, None)
            }
            while (true) {
                var rc: Int32 = 0
                var err: Int32 = 0
                sslMu.lock()
                try {
                    rc = tlsSlabCall(length, { p =>
                        let r = unsafe { SSL_read(ssl, p, Int32(length)) }
                        if (r > 0) {
                            CopyRawToArray(p, buffer, offset, Int64(r))
                        }
                        r
                    })
                    err = unsafe { SSL_get_error(ssl, rc) }
                } finally {
                    sslMu.unlock()
                }
                if (rc > 0) {
                    maybeCapturePostReadTicket()
                    return (Int64(rc), None)
                }
                if (err == SSL_ERROR_WANT_READ) {
                    let (_, re) = pumpIn()
                    if (re.isSome()) {
                        return (0, re)
                    }
                    continue
                }
                if (err == SSL_ERROR_WANT_WRITE) {
                    writeMu.lock()
                    let (_, we) = pumpOut()
                    writeMu.unlock()
                    if (we.isSome()) {
                        return (0, we)
                    }
                    continue
                }
                if (err == SSL_ERROR_ZERO_RETURN) {
                    maybeCapturePostReadTicket()
                    return (0, Some(io.EOFException()))
                }
                return (0, Some(tlsReadError(err)))
            }
            // 不可达兜底（Cangjie 不做 while(true) 可达性分析）
            return (0, Some(io.EOFException()))
        } finally {
            readMu.unlock()
        }
    }

    // ---- io.Writer ----

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        writeMu.lock()
        try {
            if (closed) {
                return (0, Some(net.ErrClosedException()))
            }
            if (length < 0 || offset < 0 || offset > buffer.size || length > buffer.size - offset) {
                return (0, Some(IllegalArgumentException("tls: write buffer out of range")))
            }
            if (length == 0) {
                return (0, None)
            }
            var rc: Int32 = 0
            var werr: Int32 = 0
            sslMu.lock()
            try {
                rc = tlsSlabCall(length, { p =>
                    CopyArrayToRaw(buffer, offset, p, length)
                    unsafe { SSL_write(ssl, p, Int32(length)) }
                })
                if (rc <= 0) {
                    werr = unsafe { SSL_get_error(ssl, rc) }
                }
            } finally {
                sslMu.unlock()
            }
            if (rc <= 0) {
                return (0, Some(tlsWriteError(werr)))
            }
            // 默认模式 SSL_write 全量写出；泵出发送
            let (_, we) = pumpOut()
            if (we.isSome()) {
                return (0, we)
            }
            return (length, None)
        } finally {
            writeMu.unlock()
        }
    }

    // ---- SlabConn（堆外直通：SSL_* 直接读写调用方 RawSlab）----

    public func ReadSlab(slab: RawSlab): (Int64, Option<Exception>) {
        readMu.lock()
        try {
            if (closed) {
                return (0, Some(net.ErrClosedException()))
            }
            if (slab.size <= 0) {
                return (0, None)
            }
            let cap = Int32(slab.size)
            while (true) {
                var rc: Int32 = 0
                var err: Int32 = 0
                sslMu.lock()
                try {
                    rc = unsafe { SSL_read(ssl, slab.ptr, cap) }
                    err = unsafe { SSL_get_error(ssl, rc) }
                } finally {
                    sslMu.unlock()
                }
                if (rc > 0) {
                    maybeCapturePostReadTicket()
                    return (Int64(rc), None)
                }
                if (err == SSL_ERROR_WANT_READ) {
                    let (_, re) = pumpIn()
                    if (re.isSome()) {
                        return (0, re)
                    }
                    continue
                }
                if (err == SSL_ERROR_WANT_WRITE) {
                    writeMu.lock()
                    let (_, we) = pumpOut()
                    writeMu.unlock()
                    if (we.isSome()) {
                        return (0, we)
                    }
                    continue
                }
                if (err == SSL_ERROR_ZERO_RETURN) {
                    maybeCapturePostReadTicket()
                    return (0, Some(io.EOFException()))
                }
                return (0, Some(tlsReadError(err)))
            }
            return (0, Some(io.EOFException()))
        } finally {
            readMu.unlock()
        }
    }

    public func WriteSlab(slab: RawSlab, length: Int64): Option<Exception> {
        if (length < 0 || length > slab.size) {
            return Some(IllegalArgumentException("tls: invalid slab write length ${length}"))
        }
        writeMu.lock()
        try {
            if (closed) {
                return Some(net.ErrClosedException())
            }
            if (length == 0) {
                return None
            }
            var rc: Int32 = 0
            var werr: Int32 = 0
            sslMu.lock()
            try {
                rc = unsafe { SSL_write(ssl, slab.ptr, Int32(length)) }
                if (rc <= 0) {
                    werr = unsafe { SSL_get_error(ssl, rc) }
                }
            } finally {
                sslMu.unlock()
            }
            if (rc <= 0) {
                return Some(tlsWriteError(werr))
            }
            let (_, we) = pumpOut()
            return we
        } finally {
            writeMu.unlock()
        }
    }

    public func PendingSlab(slab: RawSlab): (Int64, Option<Exception>) {
        let _ = slab
        return (0, None)
    }

    public func OnSpliced(n: Int64, asRead: Bool): Unit {
        let _ = n
        let _ = asRead
    }

    public func NativePeer(): Option<net.NativeTcpConn> {
        return None
    }

    public func Upstream(): Any {
        return inner
    }

    // ---- Closer ----

    public func Close(): Unit {
        closeMu.lock()
        var alreadyClosed = closed
        closed = true
        closeMu.unlock()
        if (alreadyClosed) {
            return
        }
        // 先关内层以唤醒阻塞中的读线程，再等读/写/SSL 全部退出后释放（防 use-after-free）
        inner.Close()
        writeMu.lock()
        sslMu.lock()
        let _ = unsafe { SSL_shutdown(ssl) }
        sslMu.unlock()
        let _ = pumpOut()
        writeMu.unlock()
        readMu.lock()
        sslMu.lock()
        if (!lastSessionRef.isNull()) {
            unsafe { SSL_SESSION_free(lastSessionRef) }
            lastSessionRef = CPointer<Unit>()
        }
        unsafe {
            SSL_free(ssl) // SSL_set_bio 后 SSL 拥有并释放两个 BIO；SSL 持有的 ctx 引用同步递减
            if (ownsCtx) {
                SSL_CTX_free(ctx)
            }
        }
        sslMu.unlock()
        readMu.unlock()
    }

    // 内部销毁（握手失败路径）：仅释放 OpenSSL 资源，不动内层连接
    func destroy(): Unit {
        closeMu.lock()
        var alreadyClosed = closed
        closed = true
        closeMu.unlock()
        if (alreadyClosed) {
            return
        }
        sslMu.lock()
        if (!lastSessionRef.isNull()) {
            unsafe { SSL_SESSION_free(lastSessionRef) }
            lastSessionRef = CPointer<Unit>()
        }
        unsafe {
            SSL_free(ssl)
            if (ownsCtx) {
                SSL_CTX_free(ctx)
            }
        }
        sslMu.unlock()
    }

    // ---- net.Conn 元数据（代理 inner）----

    public func LocalAddr(): net.Addr {
        return inner.LocalAddr()
    }

    public func RemoteAddr(): net.Addr {
        return inner.RemoteAddr()
    }

    public func SetDeadline(t: Int64): Unit {
        inner.SetDeadline(t)
    }

    public func SetReadDeadline(t: Int64): Unit {
        inner.SetReadDeadline(t)
    }

    public func SetWriteDeadline(t: Int64): Unit {
        inner.SetWriteDeadline(t)
    }

    // ---- 内部泵 ----

    // inner → rbio：阻塞读一块网络数据喂给 SSL 读 BIO。
    // 内层整链支持堆外时直接读写 RawSlab，省掉 16KB 托管中转。
    func pumpIn(): (Int64, Option<Exception>) {
        match (slabInner) {
            case Some(si) =>
                let scratch = RelaySlabPool.Borrow()
                try {
                    let (n, e) = si.ReadSlab(scratch)
                    if (e.isSome()) {
                        return (n, e)
                    }
                    if (n <= 0) {
                        return (0, Some(io.EOFException()))
                    }
                    sslMu.lock()
                    let rc = try {
                        unsafe { BIO_write(rbio, scratch.ptr, Int32(n)) }
                    } finally {
                        sslMu.unlock()
                    }
                    if (rc <= 0) {
                        return (0, Some(Exception("tls: BIO_write failed")))
                    }
                    return (Int64(rc), None)
                } finally {
                    RelaySlabPool.Release(scratch)
                }
            case None =>
                let (n, e) = inner.Read(inBuf, 0, 16384)
                if (e.isSome()) {
                    return (n, e)
                }
                if (n <= 0) {
                    return (0, Some(io.EOFException()))
                }
                sslMu.lock()
                let rc = try {
                    tlsSlabCall(n, { p =>
                        CopyArrayToRaw(inBuf, 0, p, n)
                        unsafe { BIO_write(rbio, p, Int32(n)) }
                    })
                } finally {
                    sslMu.unlock()
                }
                if (rc <= 0) {
                    return (0, Some(Exception("tls: BIO_write failed")))
                }
                return (Int64(rc), None)
        }
    }

    // wbio → inner：取出 SSL 待发数据全部写出（调用方持 writeMu）
    func pumpOut(): (Int64, Option<Exception>) {
        match (slabInner) {
            case Some(si) =>
                let scratch = RelaySlabPool.Borrow()
                try {
                    var total: Int64 = 0
                    while (true) {
                        sslMu.lock()
                        let n = try {
                            unsafe { BIO_read(wbio, scratch.ptr, Int32(scratch.size)) }
                        } finally {
                            sslMu.unlock()
                        }
                        if (n <= 0) {
                            break
                        }
                        let we = si.WriteSlab(scratch, Int64(n))
                        if (we.isSome()) {
                            return (total, we)
                        }
                        total += Int64(n)
                    }
                    return (total, None)
                } finally {
                    RelaySlabPool.Release(scratch)
                }
            case None =>
                var total: Int64 = 0
                while (true) {
                    sslMu.lock()
                    let n = try {
                        tlsSlabCall(Int64(pumpBuf.size), { p =>
                            let r = unsafe { BIO_read(wbio, p, Int32(pumpBuf.size)) }
                            if (r > 0) {
                                CopyRawToArray(p, pumpBuf, 0, Int64(r))
                            }
                            r
                        })
                    } finally {
                        sslMu.unlock()
                    }
                    if (n <= 0) {
                        break
                    }
                    let (wn, we) = inner.Write(pumpBuf, 0, Int64(n))
                    if (we.isSome()) {
                        return (total, we)
                    }
                    total += wn
                }
                return (total, None)
        }
    }

    // 握手循环（isServer 区分 SSL_connect/SSL_accept）
    func handshake(isServer: Bool): Option<Exception> {
        unsafe { ERR_clear_error() }
        while (true) {
            let rc = if (isServer) {
                unsafe { SSL_accept(ssl) }
            } else {
                unsafe { SSL_connect(ssl) }
            }
            if (rc == 1) {
                // TLS 1.3 客户端 Finished 可能仍在 wbio：泵出
                let (_, we) = pumpOut()
                if (we.isSome()) {
                    return we
                }
                return None
            }
            let err = unsafe { SSL_get_error(ssl, rc) }
            if (err == SSL_ERROR_WANT_READ) {
                let (_, we) = pumpOut()
                if (we.isSome()) {
                    return we
                }
                let (_, re) = pumpIn()
                if (re.isSome()) {
                    return re
                }
                continue
            }
            if (err == SSL_ERROR_WANT_WRITE) {
                let (_, we) = pumpOut()
                if (we.isSome()) {
                    return we
                }
                continue
            }
            return Some(tlsHandshakeError(ssl, err, isServer))
        }
        // 不可达兜底
        return None
    }
}

// ===== 构造入口（对照 component/tls.Client/Server）=====

// shadow-tls 客户端交接：TLS 只用于握手，握手完就把会话丢弃、数据面回到内层裸连接。
// 顺序必须是"先排票证、再释放"（释放后 SSL* 已失效）。非本包连接（理论上不会发生）
// 直接跳过，保证调用方拿到的裸 conn 语义不变。
public func HandoffPlainClient(conn: net.Conn): Unit {
    match (conn) {
        case tc: TlsConn =>
            tc.DrainTickets()
            tc.ReleaseKeepInner()
        case _ => ()
    }
}

// ===== 共享 SSL_CTX 池与 SSL_SESSION 复用缓存 =====

let defaultCtxPoolMaxSize: Int64 = 64
let defaultSessionPoolMaxSize: Int64 = 256

class PtrLruNode {
    let key: String
    var ptr: CPointer<Unit>
    var expiresAtMs: Int64 = 0
    var prev: Option<PtrLruNode> = None
    var next: Option<PtrLruNode> = None

    init(key: String, ptr: CPointer<Unit>) {
        this.key = key
        this.ptr = ptr
    }
}

// SslCtxPool：按不可变配置指纹缓存共享 SSL_CTX（有界 LRU）。
// 并发与引用计数契约：
//   - 池内每条目持有 1 份 SSL_CTX 引用（淘汰/清空时在锁外 SSL_CTX_free）；
//   - acquire 在持有 mu 期间调用 SSL_CTX_up_ref 返回 1 份调用方临时引用，
//     调用方在 SSL_new(ctx) 后的 finally 中 SSL_CTX_free(ctx) 释放该临时引用；
//   - 如此即使 acquire 返回后该条目立即被 LRU 淘汰，也绝不会触发 UAF。
class SslCtxPool {
    private let maxSize: Int64
    private let mu: Mutex = Mutex()
    private var map: HashMap<String, PtrLruNode> = HashMap<String, PtrLruNode>()
    // head = 最旧（LRU），tail = 最新（MRU）
    private var head: Option<PtrLruNode> = None
    private var tail: Option<PtrLruNode> = None

    init(maxSize: Int64) {
        this.maxSize = maxSize
    }

    func unlink(node: PtrLruNode): Unit {
        match (node.prev) {
            case Some(p) => p.next = node.next
            case None => head = node.next
        }
        match (node.next) {
            case Some(n) => n.prev = node.prev
            case None => tail = node.prev
        }
        node.prev = None
        node.next = None
    }

    func pushBack(node: PtrLruNode): Unit {
        node.prev = tail
        node.next = None
        match (tail) {
            case Some(t) => t.next = Some(node)
            case None => head = Some(node)
        }
        tail = Some(node)
    }

    func moveToBack(node: PtrLruNode): Unit {
        unlink(node)
        pushBack(node)
    }

    func popFront(): Option<PtrLruNode> {
        match (head) {
            case None => return None
            case Some(h) =>
                unlink(h)
                let _ = map.remove(h.key)
                return Some(h)
        }
    }

    func acquire(key: String, builder: () -> (CPointer<Unit>, Option<Exception>)): (CPointer<Unit>, Option<Exception>) {
        mu.lock()
        let hitOpt = map.get(key)
        match (hitOpt) {
            case Some(node) =>
                moveToBack(node)
                let ctx = node.ptr
                let ok = unsafe { SSL_CTX_up_ref(ctx) }
                mu.unlock()
                if (ok != 1) {
                    return (CPointer<Unit>(), Some(Exception("tls: SSL_CTX_up_ref failed")))
                }
                return (ctx, None)
            case None =>
                mu.unlock()
        }

        // 在锁外构建（含默认 CA 池加载 / PEM 解析），避免阻塞其它连接命中缓存
        let (built, err) = builder()
        if (err.isSome() || built.isNull()) {
            if (!built.isNull()) {
                unsafe { SSL_CTX_free(built) }
            }
            return (CPointer<Unit>(), err)
        }

        var redundant = CPointer<Unit>()
        var evicted = CPointer<Unit>()
        var chosen = CPointer<Unit>()
        var upOk: Int32 = 0
        mu.lock()
        match (map.get(key)) {
            case Some(existing) =>
                // 竞态 miss：复用先行者创建的 CTX，锁外释放本次冗余构建的 CTX
                moveToBack(existing)
                chosen = existing.ptr
                upOk = unsafe { SSL_CTX_up_ref(chosen) }
                redundant = built
            case None =>
                let node = PtrLruNode(key, built)
                map.add(key, node)
                pushBack(node)
                if (Int64(map.size) > maxSize) {
                    if (let Some(old) <- popFront()) {
                        evicted = old.ptr
                    }
                }
                chosen = built
                upOk = unsafe { SSL_CTX_up_ref(chosen) }
        }
        mu.unlock()

        if (!redundant.isNull()) {
            unsafe { SSL_CTX_free(redundant) }
        }
        if (!evicted.isNull()) {
            unsafe { SSL_CTX_free(evicted) }
        }
        if (upOk != 1) {
            return (CPointer<Unit>(), Some(Exception("tls: SSL_CTX_up_ref failed")))
        }
        return (chosen, None)
    }

    func size(): Int64 {
        mu.lock()
        let n = Int64(map.size)
        mu.unlock()
        return n
    }

    func clear(): Unit {
        let toFree = ArrayList<CPointer<Unit>>()
        mu.lock()
        var cur = head
        while (true) {
            match (cur) {
                case None => break
                case Some(node) =>
                    toFree.add(node.ptr)
                    cur = node.next
            }
        }
        map = HashMap<String, PtrLruNode>()
        head = None
        tail = None
        mu.unlock()
        for (p in toFree) {
            if (!p.isNull()) {
                unsafe { SSL_CTX_free(p) }
            }
        }
    }
}

// SslSessionPool：按 (SNI + RemoteAddr + 校验策略指纹) 缓存可复用 SSL_SESSION（有界 LRU）。
// 并发与引用计数契约：
//   - putOwned 接管来自 SSL_get1_session 的 +1 引用计数，覆盖/淘汰旧项时在锁外 SSL_SESSION_free；
//   - getUpRef 在持有 mu 期间调用 SSL_SESSION_up_ref 返回调用方独立引用，
//     调用方在 SSL_set_session 后的 finally 中 SSL_SESSION_free。
class SslSessionPool {
    private let maxSize: Int64
    private let mu: Mutex = Mutex()
    private var map: HashMap<String, PtrLruNode> = HashMap<String, PtrLruNode>()
    private var head: Option<PtrLruNode> = None
    private var tail: Option<PtrLruNode> = None
    private var lastCaGen: Int64 = -1

    init(maxSize: Int64) {
        this.maxSize = maxSize
    }

    func unlink(node: PtrLruNode): Unit {
        match (node.prev) {
            case Some(p) => p.next = node.next
            case None => head = node.next
        }
        match (node.next) {
            case Some(n) => n.prev = node.prev
            case None => tail = node.prev
        }
        node.prev = None
        node.next = None
    }

    func pushBack(node: PtrLruNode): Unit {
        node.prev = tail
        node.next = None
        match (tail) {
            case Some(t) => t.next = Some(node)
            case None => head = Some(node)
        }
        tail = Some(node)
    }

    func moveToBack(node: PtrLruNode): Unit {
        unlink(node)
        pushBack(node)
    }

    func popFront(): Option<PtrLruNode> {
        match (head) {
            case None => return None
            case Some(h) =>
                unlink(h)
                let _ = map.remove(h.key)
                return Some(h)
        }
    }

    func checkCaGeneration(gen: Int64): Unit {
        let toFree = ArrayList<CPointer<Unit>>()
        mu.lock()
        let changed = (lastCaGen >= 0 && lastCaGen != gen)
        lastCaGen = gen
        if (changed) {
            var cur = head
            while (true) {
                match (cur) {
                    case None => break
                    case Some(node) =>
                        toFree.add(node.ptr)
                        cur = node.next
                }
            }
            map = HashMap<String, PtrLruNode>()
            head = None
            tail = None
        }
        mu.unlock()
        for (p in toFree) {
            if (!p.isNull()) {
                unsafe { SSL_SESSION_free(p) }
            }
        }
    }

    func getUpRef(key: String): CPointer<Unit> {
        var stale = CPointer<Unit>()
        var out = CPointer<Unit>()
        mu.lock()
        match (map.get(key)) {
            case Some(node) =>
                if (node.expiresAtMs <= nowMs() || unsafe { SSL_SESSION_is_resumable(node.ptr) } != 1) {
                    unlink(node)
                    let _ = map.remove(key)
                    stale = node.ptr
                } else {
                    moveToBack(node)
                    if (unsafe { SSL_SESSION_up_ref(node.ptr) } == 1) {
                        out = node.ptr
                    }
                }
            case None => ()
        }
        mu.unlock()
        if (!stale.isNull()) {
            unsafe { SSL_SESSION_free(stale) }
        }
        return out
    }

    func putOwned(key: String, sess: CPointer<Unit>, ttlMs: Int64): Unit {
        if (sess.isNull()) {
            return
        }
        let timeoutSec = Int64(unsafe { SSL_SESSION_get_timeout(sess) })
        let lifeMs = if (ttlMs > 0) {
            ttlMs
        } else if (timeoutSec > 0) {
            timeoutSec * 1000
        } else {
            300000
        }
        let expiry = nowMs() + lifeMs
        var old = CPointer<Unit>()
        var evicted = CPointer<Unit>()
        mu.lock()
        match (map.get(key)) {
            case Some(node) =>
                old = node.ptr
                node.ptr = sess
                node.expiresAtMs = expiry
                moveToBack(node)
            case None =>
                let node = PtrLruNode(key, sess)
                node.expiresAtMs = expiry
                map.add(key, node)
                pushBack(node)
                if (Int64(map.size) > maxSize) {
                    if (let Some(lru) <- popFront()) {
                        evicted = lru.ptr
                    }
                }
        }
        mu.unlock()
        if (!old.isNull()) {
            unsafe { SSL_SESSION_free(old) }
        }
        if (!evicted.isNull()) {
            unsafe { SSL_SESSION_free(evicted) }
        }
    }

    func size(): Int64 {
        mu.lock()
        let n = Int64(map.size)
        mu.unlock()
        return n
    }

    func clear(): Unit {
        let toFree = ArrayList<CPointer<Unit>>()
        mu.lock()
        var cur = head
        while (true) {
            match (cur) {
                case None => break
                case Some(node) =>
                    toFree.add(node.ptr)
                    cur = node.next
            }
        }
        map = HashMap<String, PtrLruNode>()
        head = None
        tail = None
        lastCaGen = -1
        mu.unlock()
        for (p in toFree) {
            if (!p.isNull()) {
                unsafe { SSL_SESSION_free(p) }
            }
        }
    }

    // purgeExpired：只丢已过期项，锁内摘链 + 出表，锁外 SSL_SESSION_free。
    func purgeExpired(now: Int64): Int64 {
        let toFree = ArrayList<CPointer<Unit>>()
        var dropped: Int64 = 0
        mu.lock()
        var cur = head
        while (true) {
            match (cur) {
                case None => break
                case Some(node) =>
                    let nxt = node.next
                    if (node.expiresAtMs <= now) {
                        unlink(node)
                        let _ = map.remove(node.key)
                        toFree.add(node.ptr)
                        dropped += 1
                    }
                    cur = nxt
            }
        }
        mu.unlock()
        for (p in toFree) {
            if (!p.isNull()) {
                unsafe { SSL_SESSION_free(p) }
            }
        }
        return dropped
    }
}

let clientCtxPool: SslCtxPool = SslCtxPool(defaultCtxPoolMaxSize)
let serverCtxPool: SslCtxPool = SslCtxPool(defaultCtxPoolMaxSize)
let clientSessionPool: SslSessionPool = SslSessionPool(defaultSessionPoolMaxSize)

func storeClientSession(key: String, sess: CPointer<Unit>): Unit {
    clientSessionPool.checkCaGeneration(ca.CaPoolGeneration())
    clientSessionPool.putOwned(key, sess, -1)
}

// 池状态清理与规模观测（配置热重载 / 测试核验用）。
public func ResetTlsPools(): Unit {
    clientSessionPool.clear()
    clientCtxPool.clear()
    serverCtxPool.clear()
}

// ClearTlsSessionCache：仅清空客户端会话票证缓存（CA 池变更 / 热重载时显式作废会话，
// 不影响共享 SSL_CTX 池）。
public func ClearTlsSessionCache(): Unit {
    clientSessionPool.clear()
}

// PurgeExpiredTlsSessions：只丢已过期的客户端会话票证（退后台收缩钩子用），
// 不动共享 SSL_CTX 池，也不影响仍在有效期内的复用。
public func PurgeExpiredTlsSessions(): Int64 {
    return clientSessionPool.purgeExpired(nowMs())
}

public func ClientCtxPoolSize(): Int64 {
    return clientCtxPool.size()
}

public func ClientSessionPoolSize(): Int64 {
    return clientSessionPool.size()
}

func sha256Hex(s: String): String {
    if (s == "") {
        return ""
    }
    let d = SHA256()
    d.write(s.toArray())
    let hash = d.finish()
    let digits = "0123456789abcdef".toArray()
    let out = Array<Byte>(hash.size * 2, repeat: 0)
    for (i in 0..hash.size) {
        let v = Int64(hash[i])
        out[2 * i] = digits[(v >> 4) & 0x0f]
        out[2 * i + 1] = digits[v & 0x0f]
    }
    return String.fromUtf8(out)
}

func buildAlpnKey(protos: ArrayList<String>): String {
    if (protos.size == 0) {
        return ""
    }
    var out = ""
    for (p in protos) {
        out += "${p.size}:${p},"
    }
    return out
}

func effectiveCaPem(localCaPem: String): String {
    let globalPem = ca.GetGlobalCaPem()
    if (globalPem == "") {
        return localCaPem
    }
    if (localCaPem == "") {
        return globalPem
    }
    if (globalPem.endsWith("\n")) {
        return globalPem + localCaPem
    }
    return globalPem + "\n" + localCaPem
}

func buildClientCtxKey(config: TLSConfig, hasFpPin: Bool): String {
    let verifyMode = if (hasFpPin) {
        "fp"
    } else if (config.NameCertVerify != "") {
        "ncv"
    } else if (config.InsecureSkipVerify) {
        "skip"
    } else {
        "peer"
    }
    let caHash = if (verifyMode == "ncv" || verifyMode == "peer") {
        sha256Hex(effectiveCaPem(config.CaPem))
    } else {
        ""
    }
    let envCaFile = if (verifyMode == "ncv" || verifyMode == "peer") {
        getEnvSslCertFile()
    } else {
        ""
    }
    let certHash = sha256Hex(config.CertificatePem)
    let keyHash = sha256Hex(config.KeyPem)
    let alpnKey = buildAlpnKey(config.NextProtos)
    return "c|${verifyMode}|${config.MaxVersion}|${caHash}|${envCaFile}|${certHash}|${keyHash}|${alpnKey}"
}

func buildServerCtxKey(config: TLSConfig): String {
    let certHash = sha256Hex(config.CertificatePem)
    let keyHash = sha256Hex(config.KeyPem)
    let clientCaHash = sha256Hex(config.ClientCaPem)
    let hasAlpn = if (config.NextProtos.size > 0) { "1" } else { "0" }
    let noTick = if (config.DisableSessionTickets) { "1" } else { "0" }
    return "s|${config.MaxVersion}|${hasAlpn}|${noTick}|${certHash}|${keyHash}|${clientCaHash}"
}

// 严格隔离键：(host, port, serverName, alpnList, skipVerify, caGeneration) + 证书策略/MaxVersion。
// 同一缓存池跨代际显式清空由 SslSessionPool.checkCaGeneration 兜底双保险。
func buildClientSessionKey(config: TLSConfig, conn: net.Conn, ctxKey: String): String {
    let remote = conn.RemoteAddr().toString()
    var host = remote
    var port = "0"
    try {
        let hp = net.SplitHostPort(remote)
        host = hp.Host
        port = hp.Port
    } catch (_: Exception) {
        host = remote
        port = "0"
    }
    let alpnKey = buildAlpnKey(config.NextProtos)
    return "v2|${host}|${port}|${config.ServerName}|${alpnKey}|${config.InsecureSkipVerify}|" +
        "${ca.CaPoolGeneration()}|${config.NameCertVerify}|${ctxKey}"
}

func buildClientCtx(config: TLSConfig, hasFpPin: Bool): (CPointer<Unit>, Option<Exception>) {
    let ctx = unsafe { SSL_CTX_new(TLS_client_method()) }
    if (ctx.isNull()) {
        return (CPointer<Unit>(), Some(Exception("tls: SSL_CTX_new failed")))
    }
    // 最低版本 TLS 1.2（对齐 Go 客户端默认 + 上游 MinVersion: VersionTLS12）
    let _ = unsafe {
        SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION_HEX, CPointer<Unit>())
    }
    if (config.MaxVersion > 0) {
        let _ = unsafe {
            SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MAX_PROTO_VERSION, IntNative(config.MaxVersion),
                CPointer<Unit>())
        }
    }
    // 开启客户端会话跟踪（TLS 1.3 NewSessionTicket 会更新到 ssl->session），同时禁用
    // OpenSSL 内部无界哈希表，由外层有界 clientSessionPool 统一管理生命周期与引用计数。
    let sessMode = SSL_SESS_CACHE_CLIENT | SSL_SESS_CACHE_NO_INTERNAL_LOOKUP | SSL_SESS_CACHE_NO_INTERNAL_STORE
    let _ = unsafe {
        SSL_CTX_ctrl(ctx, SSL_CTRL_SET_SESS_CACHE_MODE, sessMode, CPointer<Unit>())
    }
    // 证书校验策略：name-cert-verify 优先且强制 PEER（对齐 ca.GetTLSConfig：
    // 设置 NameCertVerify 时 Go 侧固定 InsecureSkipVerify=true + VerifyConnection）
    if (hasFpPin) {
        // fingerprint 模式：跳过内置链校验，握手后自行比对（对齐上游）
        unsafe { SSL_CTX_set_verify(ctx, SSL_VERIFY_NONE, CPointer<Unit>()) }
    } else if (config.NameCertVerify != "") {
        unsafe { SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, CPointer<Unit>()) }
        let effCa = effectiveCaPem(config.CaPem)
        if (effCa != "") {
            let caErr = loadCaPem(ctx, effCa)
            if (caErr.isSome()) {
                unsafe { SSL_CTX_free(ctx) }
                return (CPointer<Unit>(), caErr)
            }
        }
        let mobileRoot = ca.MobileExtraRootCaPem()
        if (mobileRoot != "") {
            let _ = loadCaPem(ctx, mobileRoot)
        }
        let _ = unsafe { SSL_CTX_set_default_verify_paths(ctx) }
        let _ = loadEnvCaFile(ctx)
    } else if (config.InsecureSkipVerify) {
        unsafe { SSL_CTX_set_verify(ctx, SSL_VERIFY_NONE, CPointer<Unit>()) }
    } else {
        unsafe { SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, CPointer<Unit>()) }
        let effCa = effectiveCaPem(config.CaPem)
        if (effCa != "") {
            let caErr = loadCaPem(ctx, effCa)
            if (caErr.isSome()) {
                unsafe { SSL_CTX_free(ctx) }
                return (CPointer<Unit>(), caErr)
            }
        }
        let mobileRoot = ca.MobileExtraRootCaPem()
        if (mobileRoot != "") {
            let _ = loadCaPem(ctx, mobileRoot)
        }
        let _ = unsafe { SSL_CTX_set_default_verify_paths(ctx) }
        let _ = loadEnvCaFile(ctx)
    }
    // 客户端证书（mTLS）：对齐 ca.GetTLSConfig 的 Certificate/PrivateKey
    if (config.CertificatePem != "" || config.KeyPem != "") {
        let ckErr = useCertKey(ctx, config.CertificatePem, config.KeyPem)
        if (ckErr.isSome()) {
            unsafe { SSL_CTX_free(ctx) }
            return (CPointer<Unit>(), ckErr)
        }
    }
    // ALPN
    if (config.NextProtos.size > 0) {
        setAlpn(ctx, config.NextProtos)
    }
    return (ctx, None)
}

func buildServerCtx(config: TLSConfig): (CPointer<Unit>, Option<Exception>) {
    let ctx = unsafe { SSL_CTX_new(TLS_server_method()) }
    if (ctx.isNull()) {
        return (CPointer<Unit>(), Some(Exception("tls: SSL_CTX_new(server) failed")))
    }
    if (config.MaxVersion > 0) {
        let _ = unsafe {
            SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MAX_PROTO_VERSION, IntNative(config.MaxVersion),
                CPointer<Unit>())
        }
    }
    let certErr = useCertKey(ctx, config.CertificatePem, config.KeyPem)
    if (certErr.isSome()) {
        unsafe { SSL_CTX_free(ctx) }
        return (CPointer<Unit>(), certErr)
    }
    // 可选客户端证书校验（mTLS 服务端；非空 CA → 强制客户端证书）
    if (config.ClientCaPem != "") {
        let caErr = loadCaPem(ctx, config.ClientCaPem)
        if (caErr.isSome()) {
            unsafe { SSL_CTX_free(ctx) }
            return (CPointer<Unit>(), caErr)
        }
        unsafe { SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER + 2, CPointer<Unit>()) }
    }
    if (config.NextProtos.size > 0) {
        setServerAlpn(ctx)
    }
    // num_tickets 必须在 SSL_new 之前设（SSL_new 会拷贝到 SSL*）
    if (config.DisableSessionTickets) {
        let _ = unsafe { SSL_CTX_set_num_tickets(ctx, UIntNative(0)) }
    }
    return (ctx, None)
}

// Client：在已建立的内层连接上发起 TLS 握手（阻塞）。
// 成功返回包装后的 TlsConn；失败返回异常并释放 OpenSSL 资源（内层连接
// 归调用方处置——对照 Go Client 失败语义）。
public func Client(conn: net.Conn, config: TLSConfig): (Option<TlsConn>, Option<Exception>) {
    var fpPin: Option<FingerprintPin> = None
    if (config.Fingerprint != "") {
        let fpOpt = parseFingerprint(config.Fingerprint)
        if (fpOpt.isNone()) {
            return (None, Some(Exception("tls: fingerprint string length/decode error, need sha256 fingerprint")))
        }
        var dnsName = config.ServerName
        if (config.NameCertVerify != "") {
            dnsName = config.NameCertVerify
        }
        fpPin = Some(FingerprintPin(fpOpt.getOrThrow(), dnsName))
    }
    if ((config.CertificatePem != "" || config.KeyPem != "") &&
        (config.CertificatePem == "" || config.KeyPem == "")) {
        return (None, Some(Exception("tls: both certificate and private key are required")))
    }

    let hasFpPin = fpPin.isSome()
    let ctxKey = buildClientCtxKey(config, hasFpPin)
    let (ctx, ctxErr) = clientCtxPool.acquire(ctxKey, { => buildClientCtx(config, hasFpPin) })
    if (ctxErr.isSome() || ctx.isNull()) {
        return (None, ctxErr)
    }
    let ssl = try {
        unsafe { SSL_new(ctx) }
    } finally {
        // SSL_new 内部已持有 ctx 引用；释放 acquire 带来的调用方临时引用
        unsafe { SSL_CTX_free(ctx) }
    }
    if (ssl.isNull()) {
        return (None, Some(Exception("tls: SSL_new failed")))
    }

    // SNI + 校验主机名 / IP SAN
    let sniIp = extractIpLiteral(config.ServerName)
    if (config.ServerName != "" && sniIp == "") {
        let sni = toCString(config.ServerName)
        try {
            let _ = unsafe { SSL_ctrl(ssl, SSL_CTRL_SET_TLSEXT_HOSTNAME, TLSEXT_NAMETYPE_host_name, sni) }
        } finally {
            freeCString(sni)
        }
    }
    if (fpPin.isSome()) {
        // 指纹模式不做 hostname/IP 预校验（握手后按链验证）
    } else if (config.NameCertVerify != "") {
        let verifyIp = extractIpLiteral(config.NameCertVerify)
        if (verifyIp != "") {
            let ipC = toCString(verifyIp)
            try {
                let param = unsafe { SSL_get0_param(ssl) }
                if (!param.isNull()) {
                    let _ = unsafe { X509_VERIFY_PARAM_set1_ip_asc(param, ipC) }
                }
            } finally {
                freeCString(ipC)
            }
        } else {
            let host = toCString(config.NameCertVerify)
            let rc = try {
                sslSetVerifyHost(ssl, host)
            } finally {
                freeCString(host)
            }
            if (rc != 1) {
                unsafe { SSL_free(ssl) }
                return (None, Some(Exception("tls: failed to set NameCertVerify")))
            }
        }
    } else if (config.ServerName != "" && !config.InsecureSkipVerify) {
        if (sniIp != "") {
            let ipC = toCString(sniIp)
            try {
                let param = unsafe { SSL_get0_param(ssl) }
                if (!param.isNull()) {
                    let _ = unsafe { X509_VERIFY_PARAM_set1_ip_asc(param, ipC) }
                }
            } finally {
                freeCString(ipC)
            }
        } else {
            let host = toCString(config.ServerName)
            let rc = try {
                sslSetVerifyHost(ssl, host)
            } finally {
                freeCString(host)
            }
            if (rc != 1) {
                unsafe { SSL_free(ssl) }
                return (None, Some(Exception("tls: failed to set verify host")))
            }
        }
    }

    // TLS 会话复用注入（禁用票证或证书链指纹 pin 场景跳过复用以保持原有链校验语义）
    let sessionKey = if (config.DisableSessionTickets || hasFpPin) {
        ""
    } else {
        buildClientSessionKey(config, conn, ctxKey)
    }
    if (sessionKey != "") {
        clientSessionPool.checkCaGeneration(ca.CaPoolGeneration())
        let cachedSess = clientSessionPool.getUpRef(sessionKey)
        if (!cachedSess.isNull()) {
            try {
                if (unsafe { SSL_set_session(ssl, cachedSess) } != 1) {
                    unsafe { ERR_clear_error() }
                }
            } finally {
                unsafe { SSL_SESSION_free(cachedSess) }
            }
        }
    }

    return finishSetup(ctx, false, ssl, conn, false, verifyFp: fpPin,
        handshakeTimeoutMs: config.HandshakeTimeoutMs, sessionKey: sessionKey)
}

// Server：在已接受的连接上进行服务端 TLS 握手（阻塞；测试/入站路径用）。
public func Server(conn: net.Conn, config: TLSConfig): (Option<TlsConn>, Option<Exception>) {
    if (config.CertificatePem == "" || config.KeyPem == "") {
        return (None, Some(Exception("tls: server requires certificate and key")))
    }
    let ctxKey = buildServerCtxKey(config)
    let (ctx, ctxErr) = serverCtxPool.acquire(ctxKey, { => buildServerCtx(config) })
    if (ctxErr.isSome() || ctx.isNull()) {
        return (None, ctxErr)
    }
    let ssl = try {
        unsafe { SSL_new(ctx) }
    } finally {
        unsafe { SSL_CTX_free(ctx) }
    }
    if (ssl.isNull()) {
        return (None, Some(Exception("tls: SSL_new(server) failed")))
    }
    return finishSetup(ctx, false, ssl, conn, true, handshakeTimeoutMs: config.HandshakeTimeoutMs)
}

// ===== 内部构造 =====

// ===== 证书指纹 pin（批 108，对齐 ca.NewFingerprintVerifier）=====

class FingerprintPin {
    let bytes: Array<Byte>
    let dnsName: String

    init(bytes: Array<Byte>, dnsName: String) {
        this.bytes = bytes
        this.dnsName = dnsName
    }
}

func hexNibble(b: Byte): Int64 {
    if (b >= 48 && b <= 57) {
        return Int64(b) - 48
    }
    if (b >= 97 && b <= 102) {
        return Int64(b) - 87
    }
    if (b >= 65 && b <= 70) {
        return Int64(b) - 55
    }
    return -1
}

// parseFingerprint：去 ':' 后按 hex 解析 32 字节 SHA-256。
func parseFingerprint(s: String): Option<Array<Byte>> {
    let out = ArrayList<Byte>()
    var hi: Int64 = -1
    for (b in s.toArray()) {
        if (b == 58) {
            continue
        }
        let v = hexNibble(b)
        if (v < 0) {
            return None
        }
        if (hi < 0) {
            hi = v
        } else {
            out.add(UInt8((hi << 4) | v))
            hi = -1
        }
    }
    if (hi >= 0 || out.size != 32) {
        return None
    }
    return Some(out.toArray())
}

func bytesEqual(a: Array<Byte>, b: Array<Byte>): Bool {
    if (a.size != b.size) {
        return false
    }
    for (i in 0..a.size) {
        if (a[i] != b[i]) {
            return false
        }
    }
    return true
}

// certSha256：X509 DER（i2d）→ SHA-256。
func certSha256(x509: CPointer<Unit>): Array<Byte> {
    let slab = TinySlabPool.Borrow()
    var der = Array<Byte>(0, repeat: 0)
    try {
        let pbox = CPointer<CPointer<UInt8>>(slab.ptr)
        unsafe { pbox.write(CPointer<UInt8>()) }
        let n = unsafe { i2d_X509(x509, pbox) }
        let p = unsafe { pbox.read() }
        if (n > 0 && p.isNotNull()) {
            let len = Int64(n)
            der = Array<Byte>(len, { i => unsafe { p.read(i) } })
            unsafe { CRYPTO_free(p, CPointer<Unit>(), 0) }
        }
    } finally {
        TinySlabPool.Release(slab)
    }
    if (der.size == 0) {
        return der
    }
    let d = SHA256()
    d.write(der)
    return d.finish()
}

func skCert(chain: CPointer<Unit>, idx: Int64): CPointer<Unit> {
    return unsafe { OPENSSL_sk_value(chain, Int32(idx)) }
}

// verifyFingerprint：对端证书链逐环比对 SHA-256；命中非叶子时以该证书为根
// 校验 leaf 链（对齐上游 FingerprintVerifier）。
func verifyFingerprint(ssl: CPointer<Unit>, pin: FingerprintPin): Option<Exception> {
    let leaf = unsafe { SSL_get1_peer_certificate(ssl) }
    if (leaf.isNull()) {
        return Some(Exception("tls: no peer certificates"))
    }
    let leafHash = certSha256(leaf)
    if (bytesEqual(leafHash, pin.bytes)) {
        unsafe { X509_free(leaf) }
        return None
    }
    let chain = unsafe { SSL_get_peer_cert_chain(ssl) }
    if (chain.isNull()) {
        unsafe { X509_free(leaf) }
        return Some(Exception("tls: fingerprint does not match any peer certificate"))
    }
    let n = Int64(unsafe { OPENSSL_sk_num(chain) })
    var matched: CPointer<Unit> = CPointer<Unit>()
    var matchedIdx: Int64 = -1
    for (k in 0..n) {
        let c = skCert(chain, k)
        if (!c.isNull() && bytesEqual(certSha256(c), pin.bytes)) {
            matched = c
            matchedIdx = k
            break
        }
    }
    if (matched.isNull()) {
        unsafe { X509_free(leaf) }
        return Some(Exception("tls: fingerprint does not match any peer certificate"))
    }
    // 匹配非叶子证书：以它为信任根验证 leaf（intermediates = chain[0..idx]）
    let store = unsafe { X509_STORE_new() }
    let vctx = unsafe { X509_STORE_CTX_new() }
    let untrusted = unsafe { OPENSSL_sk_new_null() }
    var ok = false
    if (!store.isNull() && !vctx.isNull() && !untrusted.isNull()) {
        let _ = unsafe { X509_STORE_add_cert(store, matched) }
        for (j in 0..(matchedIdx + 1)) {
            let c = skCert(chain, j)
            if (!c.isNull()) {
                let _ = unsafe { OPENSSL_sk_push(untrusted, c) }
            }
        }
        if (unsafe { X509_STORE_CTX_init(vctx, store, leaf, untrusted) } == 1) {
            if (pin.dnsName != "") {
                let param = unsafe { X509_STORE_CTX_get0_param(vctx) }
                if (!param.isNull()) {
                    let name = toCString(pin.dnsName)
                    try {
                        let _ = unsafe { X509_VERIFY_PARAM_set1_host(param, name, 0) }
                    } finally {
                        freeCString(name)
                    }
                }
            }
            ok = unsafe { X509_verify_cert(vctx) } == 1
        }
    }
    if (!vctx.isNull()) {
        unsafe { X509_STORE_CTX_free(vctx) }
    }
    if (!untrusted.isNull()) {
        unsafe { OPENSSL_sk_free(untrusted) }
    }
    if (!store.isNull()) {
        unsafe { X509_STORE_free(store) }
    }
    unsafe { X509_free(leaf) }
    if (!ok) {
        return Some(Exception("tls: certificate chain verification failed for pinned fingerprint"))
    }
    return None
}

func nowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

func finishSetup(ctx: CPointer<Unit>, ownsCtx: Bool, ssl: CPointer<Unit>, conn: net.Conn,
    isServer: Bool, verifyFp!: Option<FingerprintPin> = None,
    handshakeTimeoutMs!: Int64 = 0, sessionKey!: String = ""): (Option<TlsConn>, Option<Exception>) {
    let rbio = unsafe { BIO_new(BIO_s_mem()) }
    let wbio = unsafe { BIO_new(BIO_s_mem()) }
    if (rbio.isNull() || wbio.isNull()) {
        unsafe {
            if (!rbio.isNull()) {
                let _ = BIO_free(rbio)
            }
            if (!wbio.isNull()) {
                let _ = BIO_free(wbio)
            }
            SSL_free(ssl)
            if (ownsCtx) {
                SSL_CTX_free(ctx)
            }
        }
        return (None, Some(Exception("tls: BIO_new failed")))
    }
    unsafe { SSL_set_bio(ssl, rbio, wbio) }
    // 握手截止挂在内层连接上（BIO 是内存 BIO，只有内层读写能被 deadline 打断）
    if (handshakeTimeoutMs > 0) {
        conn.SetDeadline(nowMs() + handshakeTimeoutMs)
    }
    let tc = TlsConn(ctx, ownsCtx, ssl, rbio, wbio, conn, sessionKey: sessionKey)
    let hsErr = tc.handshake(isServer)
    if (handshakeTimeoutMs > 0) {
        conn.SetDeadline(0)
    }
    if (hsErr.isSome()) {
        tc.destroy()
        return (None, hsErr)
    }
    if (let Some(pin) <- verifyFp) {
        let ferr = verifyFingerprint(ssl, pin)
        if (ferr.isSome()) {
            tc.destroy()
            return (None, ferr)
        }
    }
    tc.onHandshakeVerified()
    return (Some(tc), None)
}

// ===== PEM/ALPN 装载 =====

private let OPENSSL_ERR_SYSTEM_FLAG: UIntNative = 0x80000000
private let OPENSSL_ERR_REASON_MASK: UIntNative = 0x7FFFFF
private let OPENSSL_X509_R_CERT_ALREADY_IN_HASH_TABLE: UIntNative = 101

func isCertAlreadyInHashTable(errCode: UIntNative): Bool {
    if (errCode == 0 || (errCode & OPENSSL_ERR_SYSTEM_FLAG) != 0) {
        return false
    }
    return (errCode & OPENSSL_ERR_REASON_MASK) == OPENSSL_X509_R_CERT_ALREADY_IN_HASH_TABLE
}

// 自定义 CA PEM → X509_STORE（支持多证书 PEM 连续装载，容忍重复证书并清理 OpenSSL 错误队列）
func loadCaPem(ctx: CPointer<Unit>, caPem: String): Option<Exception> {
    let bytes = caPem.toArray()
    if (Int64(bytes.size) > LargeSlabSize) {
        return Some(Exception("tls: CA PEM too large (${bytes.size} > ${LargeSlabSize})"))
    }
    if (ctx.isNull()) {
        return Some(Exception("tls: null SSL_CTX for CA PEM"))
    }
    unsafe { ERR_clear_error() }
    let ok = pinned(bytes, { p =>
        let bio = unsafe { BIO_new_mem_buf(p, Int32(bytes.size)) }
        if (bio.isNull()) {
            false
        } else {
            let store = unsafe { SSL_CTX_get_cert_store(ctx) }
            if (store.isNull()) {
                let _ = unsafe { BIO_free(bio) }
                false
            } else {
                var any = false
                while (true) {
                    let x509 = unsafe { PEM_read_bio_X509(bio, CPointer<Unit>(), CPointer<Unit>(), CPointer<Unit>()) }
                    if (x509.isNull()) {
                        break
                    }
                    let r = unsafe { X509_STORE_add_cert(store, x509) }
                    unsafe { X509_free(x509) }
                    if (r == 1) {
                        any = true
                    } else {
                        let e = unsafe { ERR_peek_last_error() }
                        if (isCertAlreadyInHashTable(e)) {
                            any = true
                            unsafe { ERR_clear_error() }
                        }
                    }
                }
                let _ = unsafe { BIO_free(bio) }
                any
            }
        }
    })
    unsafe { ERR_clear_error() }
    if (!ok) {
        return Some(Exception("tls: failed to parse CA PEM"))
    }
    return None
}

// CertUseState：useCertKey 循环装载状态（lambda 捕获可变状态用持有类）
class CertUseState {
    var first: Bool = true
    var any: Bool = false
    var ok: Bool = true
}

// 服务端证书 + 私钥 PEM（证书 PEM 可含多张：首张为 leaf，其余为附加链）
func useCertKey(ctx: CPointer<Unit>, certPem: String, keyPem: String): Option<Exception> {
    // 证书
    let cb = certPem.toArray()
    if (Int64(cb.size) > LargeSlabSize) {
        return Some(Exception("tls: certificate PEM too large (${cb.size} > ${LargeSlabSize})"))
    }
    let st = CertUseState()
    let certOk = pinned(cb, { p =>
        let bio = unsafe { BIO_new_mem_buf(p, Int32(cb.size)) }
        if (bio.isNull()) {
            false
        } else {
            while (true) {
                let x509 = unsafe { PEM_read_bio_X509(bio, CPointer<Unit>(), CPointer<Unit>(), CPointer<Unit>()) }
                if (x509.isNull()) {
                    break
                }
                if (st.first) {
                    st.first = false
                    let u = unsafe { SSL_CTX_use_certificate(ctx, x509) }
                    unsafe { X509_free(x509) }
                    st.ok = st.ok && u == 1
                } else {
                    // SSL_CTX_add_extra_chain_cert 宏：ctrl 接管 x509 所有权，勿 free
                    let u = unsafe { SSL_CTX_ctrl(ctx, SSL_CTRL_EXTRA_CHAIN_CERT, 0, x509) }
                    st.ok = st.ok && u == 1
                }
                st.any = true
            }
            let _ = unsafe { BIO_free(bio) }
            st.any && st.ok
        }
    })
    if (!certOk) {
        return Some(Exception("tls: failed to load certificate PEM"))
    }
    // 私钥
    let kb = keyPem.toArray()
    if (Int64(kb.size) > LargeSlabSize) {
        return Some(Exception("tls: key PEM too large (${kb.size} > ${LargeSlabSize})"))
    }
    let keyOk = pinned(kb, { p =>
        let bio = unsafe { BIO_new_mem_buf(p, Int32(kb.size)) }
        if (bio.isNull()) {
            false
        } else {
            let pkey = unsafe { PEM_read_bio_PrivateKey(bio, CPointer<Unit>(), CPointer<Unit>(), CPointer<Unit>()) }
            var r = false
            if (!pkey.isNull()) {
                let u = unsafe { SSL_CTX_use_PrivateKey(ctx, pkey) }
                unsafe { EVP_PKEY_free(pkey) }
                r = u == 1
            }
            let _ = unsafe { BIO_free(bio) }
            r
        }
    })
    if (!keyOk) {
        return Some(Exception("tls: failed to load key PEM"))
    }
    return None
}

// ALPN wire format：[len][proto]…，喂给 SSL_CTX_set_alpn_protos
func setAlpn(ctx: CPointer<Unit>, protos: ArrayList<String>): Unit {
    let wire = ArrayList<Byte>()
    for (proto in protos) {
        let pb = proto.toArray()
        if (pb.size == 0 || pb.size > 255) {
            continue
        }
        wire.add(UInt8(pb.size))
        for (b in pb) {
            wire.add(b)
        }
    }
    if (wire.size == 0) {
        return
    }
    let arr = Array<Byte>(wire.size, repeat: 0)
    var i: Int64 = 0
    for (b in wire) {
        arr[i] = b
        i += 1
    }
    pinned(arr, { p =>
        unsafe {
            let _ = SSL_CTX_set_alpn_protos(ctx, p, UInt32(arr.size))
        }
    })
}

// 服务端 ALPN 选择：h2 优先，其次 http/1.1（供 Go gun/HTTP2 TLS 客户端；
// 未提供时 NOACK）。CFunc 回调不可捕获变量，策略固定。
type AlpnSelectFunc = CFunc<(CPointer<Unit>, CPointer<CPointer<UInt8>>, CPointer<UInt8>, CPointer<UInt8>, UInt32, CPointer<Unit>) -> Int32>

let alpnSelectH2First: AlpnSelectFunc = { ssl: CPointer<Unit>, out: CPointer<CPointer<UInt8>>,
    outlen: CPointer<UInt8>, inp: CPointer<UInt8>, inlen: UInt32, arg: CPointer<Unit> =>
    let _ = ssl
    let _ = arg
    unsafe {
        var off: UInt32 = 0
        var http1Off: Int64 = -1
        while (off < inlen) {
            let l = Int64(inp.read(Int64(off)))
            if (l <= 0 || UInt32(l) + off + 1 > inlen) {
                break
            }
            if (l == 2 && inp.read(Int64(off) + 1) == 104 && inp.read(Int64(off) + 2) == 50) {
                out.write(inp + (Int64(off) + 1))
                outlen.write(UInt8(2))
                return 0
            }
            if (l == 8 && inp.read(Int64(off) + 1) == 104 && inp.read(Int64(off) + 2) == 116 &&
                inp.read(Int64(off) + 3) == 116 && inp.read(Int64(off) + 4) == 112 &&
                inp.read(Int64(off) + 5) == 47 && inp.read(Int64(off) + 6) == 49 &&
                inp.read(Int64(off) + 7) == 46 && inp.read(Int64(off) + 8) == 49) {
                http1Off = Int64(off) + 1
            }
            off += UInt32(l) + 1
        }
        if (http1Off >= 0) {
            out.write(inp + http1Off)
            outlen.write(UInt8(8))
            return 0
        }
    }
    return 3
}

func setServerAlpn(ctx: CPointer<Unit>): Unit {
    unsafe {
        SSL_CTX_set_alpn_select_cb(ctx, alpnSelectH2First, CPointer<Unit>())
    }
}

// ===== 错误包装 =====

func getEnvSslCertFile(): String {
    match (getVariable("SSL_CERT_FILE")) {
        case Some(v) => v.trimAscii()
        case None => ""
    }
}

// 显式按 SSL_CERT_FILE 加载根证书 bundle（不硬编码平台路径；静态内嵌 OpenSSL 场景避免
// SSL_CTX_set_default_verify_paths 隐式路径失效）。
func loadEnvCaFile(ctx: CPointer<Unit>): Int32 {
    let caFile = getEnvSslCertFile()
    if (caFile == "") {
        return 0
    }
    let caFileC = toCString(caFile)
    try {
        return unsafe { SSL_CTX_load_verify_locations(ctx, caFileC, CString(CPointer<UInt8>())) }
    } finally {
        freeCString(caFileC)
    }
}

func extractIpLiteral(raw: String): String {
    var s = raw.trimAscii()
    if (s == "") {
        return ""
    }
    if (s.startsWith("[") && s.endsWith("]") && s.size > 2) {
        s = s[1..(s.size - 1)]
    }
    if (netip.ParseAddr(s).isSome()) {
        return s
    }
    return ""
}

func readOpenSslErrorString(code: UIntNative): String {
    let bufSize: Int64 = 256
    let slab = SmallSlabPool.Borrow()
    try {
        unsafe { ERR_error_string_n(code, slab.ptr, UIntNative(bufSize)) }
        var n: Int64 = 0
        while (n < bufSize - 1) {
            let b = unsafe { slab.ptr.read(n) }
            if (b == 0u8) {
                break
            }
            n += 1
        }
        if (n <= 0) {
            return ""
        }
        let out = Array<Byte>(n, repeat: 0u8)
        CopyRawToArray(slab.ptr, out, 0, n)
        return String.fromUtf8(out)
    } finally {
        SmallSlabPool.Release(slab)
    }
}

func tlsHandshakeError(ssl: CPointer<Unit>, err: Int32, isServer: Bool): Exception {
    let verb = if (isServer) {
        "SSL_accept"
    } else {
        "SSL_connect"
    }
    var msg = "tls: handshake failed: ${verb} error=${err}"
    let verifyCode = unsafe { SSL_get_verify_result(ssl) }
    if (verifyCode != 0) {
        let vStrPtr = unsafe { X509_verify_cert_error_string(verifyCode) }
        let vStr = if (!vStrPtr.isNull()) { vStrPtr.toString() } else { "unknown" }
        msg += " verify=${verifyCode}(${vStr})"
    }
    let sslErr = unsafe { ERR_get_error() }
    if (sslErr != 0) {
        let eStr = readOpenSslErrorString(sslErr)
        if (eStr != "") {
            msg += " err=${eStr}"
        }
    }
    return Exception(msg)
}

func tlsReadError(err: Int32): Exception {
    return Exception("tls: read failed: SSL_read error=${err}")
}

func tlsWriteError(err: Int32): Exception {
    return Exception("tls: write failed: SSL_write error=${err}")
}
