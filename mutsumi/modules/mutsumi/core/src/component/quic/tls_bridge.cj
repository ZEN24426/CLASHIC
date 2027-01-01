package mutsumi_core.component.quic

// OpenSSL QUIC-TLS 外部栈桥（third_party/quictls/quic_tls_bridge.c）。
// TLS 1.3 由 OpenSSL 完成；QUIC 报文/帧/流由本包实现。

import std.collection.ArrayList
import std.sync.Mutex
import mutsumi_base.common.pool.{RawSlab, TinySlabPool, SmallSlabPool, LargeSlabPool,
    SmallSlabSize, LargeSlabSize, CopyArrayToRaw, CopyRawToArray}

@C
foreign func qh_tls_new_client(serverName: CString, alpn: CString, verify: Int32): CPointer<Unit>

@C
foreign func qh_tls_new_client_with_ca(serverName: CString, alpn: CString, verify: Int32,
    caPem: CPointer<UInt8>, caPemLen: UIntNative): CPointer<Unit>

@C
foreign func qh_tls_new_server(certFile: CString, keyFile: CString, alpn: CString,
    clientCaFile: CString, requireClientCert: Int32): CPointer<Unit>

@C
foreign func qh_tls_new_server_pem(certPem: CString, keyPem: CString, alpn: CString,
    clientCaPem: CString, requireClientCert: Int32): CPointer<Unit>

@C
foreign func qh_tls_set_transport_params(handle: CPointer<Unit>, params: CPointer<UInt8>, len: UIntNative): Int32

@C
foreign func qh_tls_export_keying_material(handle: CPointer<Unit>, label: CPointer<UInt8>,
    labelLen: UIntNative, context: CPointer<UInt8>, contextLen: UIntNative, useContext: Int32,
    out: CPointer<UInt8>, outLen: UIntNative): Int32

@C
foreign func qh_tls_handshake(handle: CPointer<Unit>): Int32

@C
foreign func qh_tls_feed(handle: CPointer<Unit>, data: CPointer<UInt8>, len: UIntNative): Int32

@C
foreign func qh_tls_take_crypto(handle: CPointer<Unit>, out: CPointer<CPointer<UInt8>>, outLen: CPointer<UIntNative>): Int32

@C
foreign func qh_tls_take_secret(handle: CPointer<Unit>, level: CPointer<UInt32>, dir: CPointer<UInt32>,
    secret: CPointer<UInt8>, cap: UIntNative, secretLen: CPointer<UIntNative>): Int32

@C
foreign func qh_tls_take_peer_params(handle: CPointer<Unit>, out: CPointer<CPointer<UInt8>>, outLen: CPointer<UIntNative>): Int32

@C
foreign func qh_tls_is_done(handle: CPointer<Unit>): Int32

@C
foreign func qh_tls_alert_code(handle: CPointer<Unit>): Int32

@C
foreign func qh_tls_free_crypto(p: CPointer<UInt8>): Unit

@C
foreign func qh_tls_free(handle: CPointer<Unit>): Unit

@C
foreign func qh_tls_last_error(): CString

@C
foreign func free(p: CString): Unit

func quicPinned<R>(arr: Array<Byte>, body: (CPointer<UInt8>) -> R): R {
    let n = Int64(arr.size)
    if (n > LargeSlabSize) {
        throw Exception("quic tls: pinned buffer too large")
    }
    let small = n <= SmallSlabSize
    let slab = if (small) { SmallSlabPool.Borrow() } else { LargeSlabPool.Borrow() }
    try {
        if (n > 0) {
            CopyArrayToRaw(arr, 0, slab.ptr, n)
        }
        return body(slab.ptr)
    } finally {
        if (small) { SmallSlabPool.Release(slab) } else { LargeSlabPool.Release(slab) }
    }
}

public class TlsSecret {
    public let level: UInt32
    public let direction: UInt32
    public let data: Array<Byte>

    public init(level: UInt32, direction: UInt32, data: Array<Byte>) {
        this.level = level
        this.direction = direction
        this.data = data
    }
}

public open class QuicTlsSession {
    private let mu: Mutex = Mutex()
    private var closed: Bool = false
    protected var handle: CPointer<Unit> = CPointer<Unit>()

    protected init() {
    }

    // 调用方须持有 mu。
    private func releaseHandleLocked(): Unit {
        if (!handle.isNull()) {
            unsafe { qh_tls_free(handle) }
            handle = CPointer<Unit>()
        }
    }

    protected func installHandle(h: CPointer<Unit>): Unit {
        mu.lock()
        try {
            releaseHandleLocked()
            handle = h
            closed = false
        } finally {
            mu.unlock()
        }
    }

    public func Valid(): Bool {
        mu.lock()
        try {
            return !closed && !handle.isNull()
        } finally {
            mu.unlock()
        }
    }

    public func SetTransportParams(params: Array<Byte>): Bool {
        mu.lock()
        try {
            if (closed || handle.isNull()) {
                return false
            }
            let r = quicPinned(params, { p => unsafe {
                qh_tls_set_transport_params(handle, p, UIntNative(params.size))
            } })
            return r == 1
        } finally {
            mu.unlock()
        }
    }

    public func Handshake(): Int32 {
        mu.lock()
        try {
            if (closed || handle.isNull()) {
                return -1
            }
            return unsafe { qh_tls_handshake(handle) }
        } finally {
            mu.unlock()
        }
    }

    public func Feed(data: Array<Byte>): Int32 {
        mu.lock()
        try {
            if (closed || handle.isNull()) {
                return -1
            }
            return quicPinned(data, { p => unsafe {
                qh_tls_feed(handle, p, UIntNative(data.size))
            } })
        } finally {
            mu.unlock()
        }
    }

    // RFC 5705 / TLS 1.3 exporter（TUIC v5 token 用）。
    public func ExportKeyingMaterial(label: Array<Byte>, context: Array<Byte>, length: Int64): Option<Array<Byte>> {
        mu.lock()
        try {
            if (closed || handle.isNull() || length <= 0 || length > LargeSlabSize) {
                return None
            }
            let out = Array<Byte>(length, repeat: 0)
            let ctx = if (context.size > 0) { context } else { Array<Byte>(1, repeat: 0) }
            let smallOut = length <= SmallSlabSize
            let outSlab = if (smallOut) { SmallSlabPool.Borrow() } else { LargeSlabPool.Borrow() }
            try {
                let r = quicPinned(label, { lp =>
                    quicPinned(ctx, { cp => unsafe {
                        qh_tls_export_keying_material(handle, lp, UIntNative(label.size),
                            cp, UIntNative(context.size), 1, outSlab.ptr, UIntNative(length))
                    } })
                })
                if (r == 0) {
                    return None
                }
                CopyRawToArray(outSlab.ptr, out, 0, length)
                return Some(out)
            } finally {
                if (smallOut) { SmallSlabPool.Release(outSlab) } else { LargeSlabPool.Release(outSlab) }
            }
        } finally {
            mu.unlock()
        }
    }

    public func TakeCrypto(): Array<Byte> {
        mu.lock()
        try {
            if (closed || handle.isNull()) {
                return Array<Byte>(0, repeat: 0)
            }
            var out = Array<Byte>(0, repeat: 0)
            let slab = TinySlabPool.Borrow()
            var ptr = CPointer<UInt8>()
            var len: Int64 = 0
            var ok: Int32 = 0
            try {
                let pOut = CPointer<CPointer<UInt8>>(slab.ptr)
                let pLen = unsafe { CPointer<UIntNative>(slab.ptr + 8) }
                unsafe {
                    pOut.write(CPointer<UInt8>())
                    pLen.write(UIntNative(0))
                }
                ok = unsafe { qh_tls_take_crypto(handle, pOut, pLen) }
                ptr = unsafe { pOut.read() }
                len = Int64(unsafe { pLen.read() })
                if (ok != 0 && !ptr.isNull() && len > 0) {
                    out = Array<Byte>(len, repeat: 0)
                    for (i in 0..len) {
                        out[i] = unsafe { ptr.read(i) }
                    }
                }
            } finally {
                TinySlabPool.Release(slab)
                if (!ptr.isNull()) {
                    unsafe { qh_tls_free_crypto(ptr) }
                    ptr = CPointer<UInt8>()
                }
            }
            return out
        } finally {
            mu.unlock()
        }
    }

    public func TakeSecrets(): ArrayList<TlsSecret> {
        mu.lock()
        try {
            let out = ArrayList<TlsSecret>()
            if (closed || handle.isNull()) {
                return out
            }
            let slab = TinySlabPool.Borrow()
            try {
                let pLevel = unsafe { CPointer<UInt32>(slab.ptr + 64) }
                let pDir = unsafe { CPointer<UInt32>(slab.ptr + 68) }
                let pLen = unsafe { CPointer<UIntNative>(slab.ptr + 72) }
                while (true) {
                    unsafe { pLen.write(UIntNative(0)) }
                    let ok = unsafe {
                        qh_tls_take_secret(handle, pLevel, pDir, slab.ptr, UIntNative(64), pLen)
                    }
                    if (ok == 0) {
                        break
                    }
                    let len = Int64(unsafe { pLen.read() })
                    let level = unsafe { pLevel.read() }
                    let dir = unsafe { pDir.read() }
                    let data = Array<Byte>(len, repeat: 0)
                    if (len > 0) {
                        CopyRawToArray(slab.ptr, data, 0, len)
                    }
                    out.add(TlsSecret(level, dir, data))
                }
            } finally {
                TinySlabPool.Release(slab)
            }
            return out
        } finally {
            mu.unlock()
        }
    }

    public func TakePeerTransportParams(): Option<Array<Byte>> {
        mu.lock()
        try {
            if (closed || handle.isNull()) {
                return None
            }
            var out: Option<Array<Byte>> = None
            let slab = TinySlabPool.Borrow()
            var ptr = CPointer<UInt8>()
            var len: Int64 = 0
            var ok: Int32 = 0
            try {
                let pOut = CPointer<CPointer<UInt8>>(slab.ptr)
                let pLen = unsafe { CPointer<UIntNative>(slab.ptr + 8) }
                unsafe {
                    pOut.write(CPointer<UInt8>())
                    pLen.write(UIntNative(0))
                }
                ok = unsafe { qh_tls_take_peer_params(handle, pOut, pLen) }
                ptr = unsafe { pOut.read() }
                len = Int64(unsafe { pLen.read() })
                if (ok != 0 && !ptr.isNull() && len > 0) {
                    let data = Array<Byte>(len, repeat: 0)
                    for (i in 0..len) {
                        data[i] = unsafe { ptr.read(i) }
                    }
                    out = Some(data)
                }
            } finally {
                TinySlabPool.Release(slab)
                if (!ptr.isNull()) {
                    unsafe { qh_tls_free_crypto(ptr) }
                    ptr = CPointer<UInt8>()
                }
            }
            return out
        } finally {
            mu.unlock()
        }
    }

    public func IsDone(): Bool {
        mu.lock()
        try {
            return !closed && !handle.isNull() && unsafe { qh_tls_is_done(handle) == 1 }
        } finally {
            mu.unlock()
        }
    }

    public func AlertCode(): Int32 {
        mu.lock()
        try {
            if (closed || handle.isNull()) {
                return 0
            }
            return unsafe { qh_tls_alert_code(handle) }
        } finally {
            mu.unlock()
        }
    }

    public func LastError(): String {
        mu.lock()
        try {
            let p = unsafe { qh_tls_last_error() }
            if (p.isNull()) {
                return ""
            }
            return p.toString()
        } finally {
            mu.unlock()
        }
    }

    public func Close(): Unit {
        mu.lock()
        try {
            closed = true
            releaseHandleLocked()
        } finally {
            mu.unlock()
        }
    }
    public static func newClient(serverName: String, alpn: String, verify: Bool): QuicTlsClient {
        return newClientWithCa(serverName, alpn, verify, "")
    }

    public static func newClientWithCa(serverName: String, alpn: String, verify: Bool,
        caPem: String): QuicTlsClient {
        let maxCaBytes: Int64 = 4 * 1024 * 1024
        let caBytes = caPem.toArray()
        if (verify && Int64(caBytes.size) > maxCaBytes) {
            throw Exception("quic tls: CA PEM too large (${caBytes.size} > ${maxCaBytes})")
        }
        let client = QuicTlsClient(serverName, alpn, verify, caPem)
        if (!client.Valid()) {
            throw Exception("quic tls: failed to create client TLS session (invalid CA PEM or OpenSSL error)")
        }
        return client
    }
}

public class QuicTlsClient <: QuicTlsSession {
    public init(serverName: String, alpn: String, verify: Bool) {
        this(serverName, alpn, verify, "")
    }

    public init(serverName: String, alpn: String, verify: Bool, caPem: String) {
        super()
        let verifyFlag: Int32 = if (verify) { 1 } else { 0 }
        let caBytes = if (verify && caPem.size > 0) { caPem.toArray() } else { Array<Byte>(0, repeat: 0) }
        let maxCaBytes: Int64 = 4 * 1024 * 1024
        if (Int64(caBytes.size) > maxCaBytes) {
            this.handle = CPointer<Unit>()
            return
        }
        let sn = unsafe { LibC.mallocCString(serverName) }
        try {
            let ap = unsafe { LibC.mallocCString(alpn) }
            try {
                if (caBytes.size > 0) {
                    let raw = unsafe { acquireArrayRawData(caBytes) }
                    try {
                        this.handle = unsafe {
                            qh_tls_new_client_with_ca(sn, ap, verifyFlag, raw.pointer, UIntNative(caBytes.size))
                        }
                    } finally {
                        unsafe { releaseArrayRawData(raw) }
                    }
                } else {
                    this.handle = unsafe {
                        qh_tls_new_client_with_ca(sn, ap, verifyFlag, CPointer<UInt8>(), UIntNative(0))
                    }
                }
            } finally {
                unsafe { free(ap) }
            }
        } finally {
            unsafe { free(sn) }
        }
    }
}

public class QuicTlsServer <: QuicTlsSession {
    public static func FromPem(certPem: String, keyPem: String, alpn: String,
        clientCaPem: String, requireClientCert: Bool): QuicTlsServer {
        let t = QuicTlsServer("", "", alpn, "", requireClientCert)
        t.InitPem(certPem, keyPem, alpn, clientCaPem, requireClientCert)
        return t
    }

    private func InitPem(certPem: String, keyPem: String, alpn: String,
        clientCaPem: String, requireClientCert: Bool): Unit {
        var h = CPointer<Unit>()
        let cert = unsafe { LibC.mallocCString(certPem) }
        try {
            let key = unsafe { LibC.mallocCString(keyPem) }
            try {
                let ap = unsafe { LibC.mallocCString(alpn) }
                try {
                    let ca = unsafe { LibC.mallocCString(clientCaPem) }
                    try {
                        h = unsafe {
                            qh_tls_new_server_pem(cert, key, ap, ca, if (requireClientCert) { 1 } else { 0 })
                        }
                    } finally {
                        unsafe { free(ca) }
                    }
                } finally {
                    unsafe { free(ap) }
                }
            } finally {
                unsafe { free(key) }
            }
        } finally {
            unsafe { free(cert) }
        }
        installHandle(h)
    }

    public init(certFile: String, keyFile: String, alpn: String, clientCaFile: String,
        requireClientCert: Bool) {
        super()
        var h = CPointer<Unit>()
        let cert = unsafe { LibC.mallocCString(certFile) }
        try {
            let key = unsafe { LibC.mallocCString(keyFile) }
            try {
                let ap = unsafe { LibC.mallocCString(alpn) }
                try {
                    let ca = unsafe { LibC.mallocCString(clientCaFile) }
                    try {
                        h = unsafe {
                            qh_tls_new_server(cert, key, ap, ca, if (requireClientCert) { 1 } else { 0 })
                        }
                    } finally {
                        unsafe { free(ca) }
                    }
                } finally {
                    unsafe { free(ap) }
                }
            } finally {
                unsafe { free(key) }
            }
        } finally {
            unsafe { free(cert) }
        }
        this.handle = h
    }

    // RequireValid 校验服务端 TLS 句柄可用；桥桩返回 NULL 时立即抛明确错误而非进入半残监听。
    public func RequireValid(): Unit {
        if (!Valid()) {
            let errText = LastError()
            if (errText.size > 0) {
                throw IllegalStateException("quic tls server unavailable: ${errText}")
            }
            throw IllegalStateException(
                "quic tls server unavailable: null server TLS handle (server TLS unsupported or invalid cert/key)")
        }
    }
}
