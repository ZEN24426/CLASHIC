package mutsumi_proto.transport.xhttp

// XHTTP (splithttp) client transport aligned with Xray-core / mihomo wire semantics.
// Reuses mutsumi_core.component.http2.{OpenSession, H2Session, ClientStream} for
// full-duplex multiplexed HTTP/2 (TLS, Reality, or plaintext loopback).
//
// Supported modes:
//   - stream-one: single full-duplex POST stream
//   - packet-up:  GET {base}/{sessionId} downlink + ordered sequential POST {base}/{sessionId}/{seq} uplink
//   - auto:       resolves to "stream-one" when using Reality (no download-settings), else "packet-up"
// Unsupported (rejected explicitly):
//   - stream-up
//   - separate download-settings

import std.collection.ArrayList
import std.random.Random
import std.sync.{Condition, Mutex}
import std.time.DateTime

import mutsumi_base.common.io
import mutsumi_base.common.net
import mutsumi_core.component.http2

public let DefaultScMaxEachPostBytes: Int64 = 1000000
public let DefaultScMinPostsIntervalMs: Int64 = 30
public let DefaultScMaxBufferedPosts: Int64 = 30
public let DefaultStatusTimeoutMs: Int64 = 10000

public class XhttpConfig {
    public var Host: String = ""
    public var Path: String = "/"
    public var Mode: String = "auto"
    public var Headers: ArrayList<(String, String)> = ArrayList<(String, String)>()
    public var NoGrpcHeader: Bool = false
    public var NoSseHeader: Bool = false
    public var XPaddingBytes: String = ""
    public var ScMaxEachPostBytes: Int64 = 0
    public var ScMinPostsIntervalMs: Int64 = 0
    public var ScMaxBufferedPosts: Int64 = 0
    public var HasDownloadSettings: Bool = false
    public var Scheme: String = "https"
    public var StatusTimeoutMs: Int64 = DefaultStatusTimeoutMs
    public var SessionId: String = ""

    public init() {}
}

public func ResolveXhttpMode(mode: String, isReality!: Bool = false): (String, Option<Exception>) {
    let m = mode.trimAscii().toAsciiLower()
    if (m == "" || m == "auto") {
        return (if (isReality) { "stream-one" } else { "packet-up" }, None)
    }
    if (m == "stream-one" || m == "packet-up") {
        return (m, None)
    }
    return ("", Some(Exception("xhttp: mode '${m}' is not supported yet")))
}

public func NormalizeStreamOnePath(raw: String): String {
    let t = raw.trimAscii()
    if (t == "") {
        return "/"
    }
    return if (t.startsWith("/")) { t } else { "/${t}" }
}

public func NormalizeBasePath(raw: String): String {
    var p = NormalizeStreamOnePath(raw)
    while (p.size > 1 && p.endsWith("/")) {
        p = p[0..(p.size - 1)]
    }
    return p
}

func nowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

func randomHex(rng: Random, count: Int64): String {
    let hex = "0123456789abcdef".toArray()
    let out = Array<Byte>(count, repeat: 0)
    var i: Int64 = 0
    while (i < count) {
        let v = Int64(rng.nextUInt8() & 0x0f)
        out[i] = hex[v]
        i += 1
    }
    return String.fromUtf8(out)
}

public func GenerateSessionId(): String {
    let rng = Random()
    let a = randomHex(rng, 8)
    let b = randomHex(rng, 4)
    let c = randomHex(rng, 3)
    let d = randomHex(rng, 3)
    let e = randomHex(rng, 12)
    return "${a}-${b}-4${c}-a${d}-${e}"
}

func parseIntPositive(raw: String): Int64 {
    let t = raw.trimAscii()
    if (t.size == 0) {
        return 0
    }
    var acc: Int64 = 0
    for (b in t.toArray()) {
        if (b < 48 || b > 57) {
            return -1
        }
        acc = acc * 10 + Int64(b - 48)
    }
    return acc
}

public func GeneratePaddingValue(spec: String): String {
    let t = spec.trimAscii()
    if (t == "" || t == "0") {
        return ""
    }
    var minLen: Int64 = 0
    var maxLen: Int64 = 0
    if (let Some(dash) <- t.indexOf("-")) {
        let lo = parseIntPositive(t[0..dash])
        let hi = parseIntPositive(t[(dash + 1)..t.size])
        if (lo < 0 || hi < 0 || hi == 0) {
            return ""
        }
        minLen = if (lo <= hi) { lo } else { hi }
        maxLen = if (lo <= hi) { hi } else { lo }
    } else {
        let n = parseIntPositive(t)
        if (n <= 0) {
            return ""
        }
        minLen = n
        maxLen = n
    }
    if (maxLen > 8192) { maxLen = 8192 }
    if (minLen > maxLen) { minLen = maxLen }
    let rng = Random()
    let span = maxLen - minLen + 1
    let targetLen = minLen + (Int64(rng.nextUInt64() % UInt64(span)))
    let out = Array<Byte>(targetLen, repeat: 88) // 'X'
    return String.fromUtf8(out)
}

func buildRequestHeaders(cfg: XhttpConfig, includeAcceptSse: Bool): (String, String, ArrayList<(String, String)>) {
    var contentType = if (!cfg.NoGrpcHeader) { "application/grpc" } else { "application/octet-stream" }
    var userAgent = ""
    let extra = ArrayList<(String, String)>()
    for ((k, v) in cfg.Headers) {
        let lk = k.trimAscii().toAsciiLower()
        if (lk == "" || lk == "host" || lk.startsWith(":")) {
            continue
        }
        if (lk == "content-type") {
            contentType = v
        } else if (lk == "user-agent") {
            userAgent = v
        } else {
            extra.add((lk, v))
        }
    }
    if (includeAcceptSse && !cfg.NoSseHeader) {
        var hasAccept = false
        for ((k, _) in extra) {
            if (k == "accept") { hasAccept = true; break }
        }
        if (!hasAccept) {
            extra.add(("accept", "text/event-stream"))
        }
    }
    let pad = GeneratePaddingValue(cfg.XPaddingBytes)
    if (pad != "") {
        extra.add(("x-padding", pad))
    }
    return (contentType, userAgent, extra)
}

// Single full-duplex HTTP/2 POST stream wrapper for xhttp stream-one mode.
// Defers :status validation until first Read() so VLESS header write never deadlocks
// servers that wait for request bytes before replying with response HEADERS.
public class XhttpStreamOneConn <: net.Conn {
    private let stream: http2.ClientStream
    private let sess: http2.H2Session
    private let ownSession: Bool
    private let statusTimeoutMs: Int64
    private let statusMu = Mutex()
    private var statusChecked = false
    private var statusErr: Option<Exception> = None
    private var closed = false

    init(stream: http2.ClientStream, sess: http2.H2Session, ownSession: Bool, statusTimeoutMs: Int64) {
        this.stream = stream
        this.sess = sess
        this.ownSession = ownSession
        this.statusTimeoutMs = if (statusTimeoutMs > 0) { statusTimeoutMs } else { DefaultStatusTimeoutMs }
    }

    private func ensureStatus(): Option<Exception> {
        statusMu.lock()
        if (statusChecked) {
            let e = statusErr
            statusMu.unlock()
            return e
        }
        statusMu.unlock()

        let stOpt = stream.WaitStatus(statusTimeoutMs)
        let err: Option<Exception> = match (stOpt) {
            case Some(code) =>
                if (code == 200) {
                    None
                } else {
                    Some(Exception("xhttp stream-one: unexpected HTTP status ${code}"))
                }
            case None =>
                Some(Exception("xhttp stream-one: missing or timed out response status"))
        }

        statusMu.lock()
        statusChecked = true
        statusErr = err
        statusMu.unlock()
        if (err.isSome()) {
            this.Close()
        }
        return err
    }

    public func Read(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (let Some(e) <- ensureStatus()) {
            return (0, Some(e))
        }
        return stream.Read(b, offset, length)
    }

    public func Write(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        return stream.Write(b, offset, length)
    }

    public func Close(): Unit {
        statusMu.lock()
        if (closed) {
            statusMu.unlock()
            return
        }
        closed = true
        statusMu.unlock()
        stream.Close()
        if (ownSession) {
            sess.Close()
        }
    }

    public func LocalAddr(): net.Addr { return stream.LocalAddr() }
    public func RemoteAddr(): net.Addr { return stream.RemoteAddr() }
    public func SetDeadline(t: Int64): Unit { stream.SetDeadline(t) }
    public func SetReadDeadline(t: Int64): Unit { stream.SetReadDeadline(t) }
    public func SetWriteDeadline(t: Int64): Unit { stream.SetWriteDeadline(t) }
}

// Split full-duplex connection for xhttp packet-up mode:
//   - Downlink: GET {base}/{sessionId} streaming response body
//   - Uplink:   ordered sequential POST {base}/{sessionId}/{seq} chunks bounded by
//               scMaxEachPostBytes, scMinPostsIntervalMs, and scMaxBufferedPosts
public class XhttpPacketUpConn <: net.Conn {
    private let sess: http2.H2Session
    private let ownSession: Bool
    private let downStream: http2.ClientStream
    private let cfg: XhttpConfig
    private let basePath: String
    private let sessionId: String
    private let maxEachPost: Int64
    private let minIntervalMs: Int64
    private let maxBuffered: Int64
    private let statusTimeoutMs: Int64

    private let mon = Mutex()
    private let cid: Condition
    private var queue = ArrayList<Array<Byte>>()
    private var closed = false
    private var fatalErr: Option<Exception> = None
    private var activeUpStream: Option<http2.ClientStream> = None
    private var writeDeadline: Int64 = 0
    private var nextSeq: Int64 = 0

    private let statusMu = Mutex()
    private var downStatusChecked = false
    private var downStatusErr: Option<Exception> = None

    init(sess: http2.H2Session, ownSession: Bool, downStream: http2.ClientStream,
        cfg: XhttpConfig, basePath: String, sessionId: String) {
        this.sess = sess
        this.ownSession = ownSession
        this.downStream = downStream
        this.cfg = cfg
        this.basePath = basePath
        this.sessionId = sessionId
        this.maxEachPost = if (cfg.ScMaxEachPostBytes > 0) { cfg.ScMaxEachPostBytes } else { DefaultScMaxEachPostBytes }
        this.minIntervalMs = if (cfg.ScMinPostsIntervalMs > 0) {
            cfg.ScMinPostsIntervalMs
        } else if (cfg.ScMinPostsIntervalMs < 0) {
            0
        } else {
            DefaultScMinPostsIntervalMs
        }
        this.maxBuffered = if (cfg.ScMaxBufferedPosts > 0) { cfg.ScMaxBufferedPosts } else { DefaultScMaxBufferedPosts }
        this.statusTimeoutMs = if (cfg.StatusTimeoutMs > 0) { cfg.StatusTimeoutMs } else { DefaultStatusTimeoutMs }
        mon.lock()
        this.cid = mon.condition()
        mon.unlock()
        spawn {
            uploadLoop()
        }
    }

    public func GetSessionId(): String {
        return sessionId
    }

    private func fail(err: Exception): Unit {
        mon.lock()
        if (fatalErr.isNone()) {
            fatalErr = Some(err)
        }
        let upOpt = activeUpStream
        activeUpStream = None
        queue.clear()
        cid.notifyAll()
        mon.unlock()
        if (let Some(up) <- upOpt) {
            up.Close()
        }
        downStream.Close()
        if (ownSession) {
            sess.Close()
        }
    }

    private func uploadLoop(): Unit {
        var lastPostMs: Int64 = 0
        while (true) {
            var chunkOpt: Option<Array<Byte>> = None
            var seq: Int64 = 0
            mon.lock()
            while (queue.size == 0 && !closed && fatalErr.isNone()) {
                cid.wait(timeout: Duration.millisecond * 200)
            }
            if (closed || fatalErr.isSome()) {
                mon.unlock()
                return
            }
            chunkOpt = Some(queue[0])
            queue.remove(at: 0)
            seq = nextSeq
            nextSeq += 1
            cid.notifyAll()
            mon.unlock()

            if (minIntervalMs > 0 && lastPostMs > 0) {
                let elapsed = nowMs() - lastPostMs
                if (elapsed < minIntervalMs) {
                    var rem = minIntervalMs - elapsed
                    while (rem > 0) {
                        mon.lock()
                        let stop = closed || fatalErr.isSome()
                        mon.unlock()
                        if (stop) {
                            return
                        }
                        let step = if (rem > 25) { 25 } else { rem }
                        sleep(Duration.millisecond * step)
                        rem -= step
                    }
                }
            }

            let chunk = chunkOpt.getOrThrow()
            let postPath = if (basePath == "/") {
                "/${sessionId}/${seq}"
            } else {
                "${basePath}/${sessionId}/${seq}"
            }
            let (ct, ua, extra) = buildRequestHeaders(cfg, false)
            let (upOpt, oerr) = sess.OpenStreamExtra(cfg.Host, postPath, "POST", ct, ua, extra,
                scheme: cfg.Scheme, endStream: false)
            if (oerr.isSome()) {
                fail(Exception("xhttp packet-up POST seq=${seq} open failed: ${oerr.getOrThrow().message}"))
                return
            }
            let up = upOpt.getOrThrow()
            mon.lock()
            if (closed || fatalErr.isSome()) {
                mon.unlock()
                up.Close()
                return
            }
            activeUpStream = Some(up)
            mon.unlock()

            let (_, werr) = up.Write(chunk, 0, chunk.size)
            if (werr.isSome()) {
                fail(Exception("xhttp packet-up POST seq=${seq} write failed: ${werr.getOrThrow().message}"))
                return
            }
            up.Finish()

            let stOpt = up.WaitStatus(statusTimeoutMs)
            mon.lock()
            activeUpStream = None
            let stopped = closed || fatalErr.isSome()
            mon.unlock()
            up.Close()
            if (stopped) {
                return
            }
            match (stOpt) {
                case Some(code) =>
                    if (code != 200 && code != 204) {
                        fail(Exception("xhttp packet-up POST seq=${seq} unexpected HTTP status ${code}"))
                        return
                    }
                case None =>
                    fail(Exception("xhttp packet-up POST seq=${seq} missing or timed out status"))
                    return
            }
            lastPostMs = nowMs()
        }
    }

    private func ensureDownStatus(): Option<Exception> {
        statusMu.lock()
        if (downStatusChecked) {
            let e = downStatusErr
            statusMu.unlock()
            return e
        }
        statusMu.unlock()

        let stOpt = downStream.WaitStatus(statusTimeoutMs)
        let err: Option<Exception> = match (stOpt) {
            case Some(code) =>
                if (code == 200) {
                    None
                } else {
                    Some(Exception("xhttp packet-up GET unexpected HTTP status ${code}"))
                }
            case None =>
                Some(Exception("xhttp packet-up GET missing or timed out response status"))
        }

        statusMu.lock()
        downStatusChecked = true
        downStatusErr = err
        statusMu.unlock()
        if (err.isSome()) {
            fail(err.getOrThrow())
        }
        return err
    }

    public func Read(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (let Some(e) <- ensureDownStatus()) {
            return (0, Some(e))
        }
        let (n, rerr) = downStream.Read(b, offset, length)
        if (rerr.isSome()) {
            mon.lock()
            let fe = fatalErr
            mon.unlock()
            if (let Some(e) <- fe) {
                return (n, Some(e))
            }
        }
        return (n, rerr)
    }

    public func Write(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        var written: Int64 = 0
        while (written < length) {
            var n = length - written
            if (n > maxEachPost) {
                n = maxEachPost
            }
            let piece = Array<Byte>(n, repeat: 0)
            piece[0..n] = b[(offset + written)..(offset + written + n)]

            mon.lock()
            while (queue.size >= maxBuffered && !closed && fatalErr.isNone()) {
                if (writeDeadline > 0 && nowMs() >= writeDeadline) {
                    mon.unlock()
                    return (written, Some(Exception("i/o timeout")))
                }
                var waitMs: Int64 = 100
                if (writeDeadline > 0) {
                    let left = writeDeadline - nowMs()
                    if (left > 0 && left < waitMs) { waitMs = left }
                }
                cid.wait(timeout: Duration.millisecond * waitMs)
            }
            if (let Some(fe) <- fatalErr) {
                mon.unlock()
                return (written, Some(fe))
            }
            if (closed) {
                mon.unlock()
                return (written, Some(net.ErrClosedException()))
            }
            queue.add(piece)
            cid.notifyAll()
            mon.unlock()
            written += n
        }
        return (written, None)
    }

    public func Close(): Unit {
        mon.lock()
        if (closed) {
            mon.unlock()
            return
        }
        closed = true
        let upOpt = activeUpStream
        activeUpStream = None
        queue.clear()
        cid.notifyAll()
        mon.unlock()

        if (let Some(up) <- upOpt) {
            up.Close()
        }
        downStream.Close()
        if (ownSession) {
            sess.Close()
        }
    }

    public func LocalAddr(): net.Addr { return downStream.LocalAddr() }
    public func RemoteAddr(): net.Addr { return downStream.RemoteAddr() }

    public func SetDeadline(t: Int64): Unit {
        downStream.SetDeadline(t)
        mon.lock()
        writeDeadline = t
        cid.notifyAll()
        mon.unlock()
    }

    public func SetReadDeadline(t: Int64): Unit {
        downStream.SetReadDeadline(t)
    }

    public func SetWriteDeadline(t: Int64): Unit {
        downStream.SetWriteDeadline(t)
        mon.lock()
        writeDeadline = t
        cid.notifyAll()
        mon.unlock()
    }
}

public func StreamXhttpOnSession(sess: http2.H2Session, cfg: XhttpConfig,
    isReality!: Bool = false, ownSession!: Bool = false): (Option<net.Conn>, Option<Exception>) {
    if (cfg.HasDownloadSettings) {
        return (None, Some(Exception("xhttp: download-settings is not supported yet")))
    }
    let (resolvedMode, merr) = ResolveXhttpMode(cfg.Mode, isReality: isReality)
    if (merr.isSome()) {
        return (None, merr)
    }
    if (resolvedMode == "stream-one") {
        let path = NormalizeStreamOnePath(cfg.Path)
        let (ct, ua, extra) = buildRequestHeaders(cfg, false)
        let (stOpt, oerr) = sess.OpenStreamExtra(cfg.Host, path, "POST", ct, ua, extra,
            scheme: cfg.Scheme, endStream: false)
        if (oerr.isSome()) {
            return (None, oerr)
        }
        return (Some(XhttpStreamOneConn(stOpt.getOrThrow(), sess, ownSession, cfg.StatusTimeoutMs)), None)
    }
    let basePath = NormalizeBasePath(cfg.Path)
    let sid = if (cfg.SessionId != "") { cfg.SessionId } else { GenerateSessionId() }
    let getPath = if (basePath == "/") { "/${sid}" } else { "${basePath}/${sid}" }
    let (_, ua, extra) = buildRequestHeaders(cfg, true)
    let (downOpt, oerr) = sess.OpenStreamExtra(cfg.Host, getPath, "GET", "", ua, extra,
        scheme: cfg.Scheme, endStream: true)
    if (oerr.isSome()) {
        return (None, oerr)
    }
    return (Some(XhttpPacketUpConn(sess, ownSession, downOpt.getOrThrow(), cfg, basePath, sid)), None)
}

public func StreamXhttpConn(conn: net.Conn, cfg: XhttpConfig,
    isReality!: Bool = false): (Option<net.Conn>, Option<Exception>) {
    let (sessOpt, serr) = http2.OpenSession(conn)
    if (serr.isSome()) {
        return (None, serr)
    }
    let sess = sessOpt.getOrThrow()
    let (xcOpt, xerr) = StreamXhttpOnSession(sess, cfg, isReality: isReality, ownSession: true)
    if (xerr.isSome()) {
        sess.Close()
        return (None, xerr)
    }
    return (xcOpt, None)
}
