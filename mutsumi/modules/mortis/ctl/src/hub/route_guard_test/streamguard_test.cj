package mortis_ctl.hub.route_guard_test

import std.collection.ArrayList
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

import mortis_ctl.hub.route.*

import mutsumi_base.common.context
import mutsumi_base.common.net
import mutsumi_base.common.observable
import mutsumi_log.log

class RouteMockAddr <: net.Addr {
    public func Network(): String {
        return "tcp"
    }

    public func toString(): String {
        return "127.0.0.1:10086"
    }
}

func routeNowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

class RouteFakeConn <: net.Conn {
    public let data: ArrayList<Byte> = ArrayList<Byte>()
    public var writes: Int64 = 0
    public let blockAfterWrites: Int64
    public var writeDeadlineMs: Int64 = 0
    public var deadlineCalls: Int64 = 0
    public var closed: Bool = false

    public init(blockAfterWrites!: Int64 = 1000000000) {
        this.blockAfterWrites = blockAfterWrites
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let _ = buffer
        let _ = offset
        let _ = length
        return (0, Some(Exception("eof")))
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (writes >= blockAfterWrites) {
            let deadline = writeDeadlineMs
            if (deadline > 0) {
                while (routeNowMs() < deadline) {
                    sleep(Duration.millisecond * 2)
                }
            }
            return (0, Some(Exception("i/o timeout")))
        }
        writes += 1
        var i: Int64 = 0
        while (i < length) {
            data.add(buffer[offset + i])
            i += 1
        }
        return (length, None)
    }

    public func Close(): Unit {
        closed = true
    }

    public func LocalAddr(): net.Addr {
        return RouteMockAddr()
    }

    public func RemoteAddr(): net.Addr {
        return RouteMockAddr()
    }

    public func SetDeadline(t: Int64): Unit {
        let _ = t
    }

    public func SetReadDeadline(t: Int64): Unit {
        let _ = t
    }

    public func SetWriteDeadline(t: Int64): Unit {
        deadlineCalls += 1
        writeDeadlineMs = t
    }
}

func routeConnText(c: RouteFakeConn): String {
    let sb = StringBuilder()
    for (b in c.data) {
        if (b >= 32 && b < 127) {
            sb.append(String.fromUtf8([b]))
        } else {
            sb.append(".")
        }
    }
    return sb.toString()
}

func routePollEvent(sub: observable.Subscription<log.Event>, timeoutMs: Int64): Option<log.Event> {
    var waited: Int64 = 0
    while (waited < timeoutMs) {
        let ev = sub.Poll()
        if (ev.isSome()) {
            return ev
        }
        sleep(Duration.millisecond * 5)
        waited += 5
    }
    return sub.Poll()
}

func routePlainRequest(): Request {
    let req = Request()
    req.Method = "GET"
    return req
}

func routeWSRequest(): Request {
    let req = Request()
    req.Method = "GET"
    req.Host = "localhost"
    req.Header.Set("Upgrade", "websocket")
    req.Header.Set("Connection", "Upgrade")
    req.Header.Set("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
    req.Header.Set("Sec-WebSocket-Version", "13")
    let (cc, _) = context.WithCancel(context.Background())
    req.AttachCancel(cc)
    return req
}

@Test
class StreamAndAuthGuardTests {
    @TestCase
    func quotaEnforcesPerEndpointAndGlobalLimits() {
        @Expect(StreamQuotaPerEndpointLimit, 16)
        @Expect(StreamQuotaGlobalLimit, 32)
        let q = StreamQuota(2, 3)
        @Expect(q.TryAcquire("/a"), true)
        @Expect(q.TryAcquire("/a"), true)
        @Expect(q.TryAcquire("/a"), false)
        @Expect(q.TryAcquire("/b"), true)
        @Expect(q.TryAcquire("/c"), false)
        @Expect(q.Active("/a"), 2)
        @Expect(q.ActiveTotal(), 3)
        q.Release("/a")
        @Expect(q.Active("/a"), 1)
        @Expect(q.ActiveTotal(), 2)
        q.Release("/a")
        @Expect(q.Active("/a"), 0)
        @Expect(q.ActiveTotal(), 1)
        q.Release("/a")
        @Expect(q.ActiveTotal(), 1)
        @Expect(q.TryAcquire("/c"), true)
        @Expect(q.ActiveTotal(), 2)
        q.Release("/b")
        q.Release("/c")
        @Expect(q.ActiveTotal(), 0)
        // 反复占用/归还不泄漏配额
        var i: Int64 = 0
        while (i < 64) {
            @Expect(q.TryAcquire("/x"), true)
            q.Release("/x")
            i += 1
        }
        @Expect(q.ActiveTotal(), 0)
        q.Reset()
    }

    @TestCase
    func allStreamEndpointsReturn429WhenQuotaFull() {
        GlobalStreamQuota.Reset()
        try {
            let endpoints: Array<String> = ["/logs", "/traffic", "/memory", "/connections"]
            for (ep in endpoints) {
                GlobalStreamQuota.Reset()
                var i: Int64 = 0
                while (i < StreamQuotaPerEndpointLimit) {
                    @Expect(GlobalStreamQuota.TryAcquire(ep), true)
                    i += 1
                }
                let conn = RouteFakeConn()
                let w = ResponseWriter(conn)
                let req = if (ep == "/connections") { routeWSRequest() } else { routePlainRequest() }
                match (ep) {
                    case "/logs" => getLogs(w, req)
                    case "/traffic" => traffic(w, req)
                    case "/memory" => memoryHandler(w, req)
                    case _ => getConnections(w, req)
                }
                @Expect(w.Status(), 429)
                w.Flush()
                let text = routeConnText(conn)
                @Expect(text.contains("HTTP/1.1 429 Too Many Requests"), true)
                @Expect(text.contains("Too Many Requests"), true)
                @Expect(GlobalStreamQuota.Active(ep), StreamQuotaPerEndpointLimit)
            }
        } finally {
            GlobalStreamQuota.Reset()
        }
    }

    @TestCase
    func connectionsQuotaReturns429AndRecoversAfterDisconnect() {
        GlobalStreamQuota.Reset()
        try {
            var i: Int64 = 0
            while (i < StreamQuotaPerEndpointLimit) {
                @Expect(GlobalStreamQuota.TryAcquire("/connections"), true)
                i += 1
            }
            @Expect(GlobalStreamQuota.TryAcquire("/connections"), false)

            let conn429 = RouteFakeConn()
            let w429 = ResponseWriter(conn429)
            let req429 = routeWSRequest()
            getConnections(w429, req429)
            @Expect(w429.Status(), 429)
            w429.Flush()
            let text429 = routeConnText(conn429)
            @Expect(text429.contains("HTTP/1.1 429 Too Many Requests"), true)
            @Expect(text429.contains("Too Many Requests"), true)
            @Expect(GlobalStreamQuota.Active("/connections"), 16)

            // 一条旧连接断开释放后，新长连接可建立且退出时归还配额
            GlobalStreamQuota.Release("/connections")
            @Expect(GlobalStreamQuota.Active("/connections"), 15)
            let connOK = RouteFakeConn()
            let wOK = ResponseWriter(connOK)
            let reqOK = routeWSRequest()
            getConnections(wOK, reqOK)
            let textOK = routeConnText(connOK)
            @Expect(textOK.contains("HTTP/1.1 101 Switching Protocols"), true)
            @Expect(connOK.closed, true)
            @Expect(GlobalStreamQuota.Active("/connections"), 15)

            var j: Int64 = 0
            while (j < 15) {
                GlobalStreamQuota.Release("/connections")
                j += 1
            }
            @Expect(GlobalStreamQuota.Active("/connections"), 0)
            @Expect(GlobalStreamQuota.ActiveTotal(), 0)
        } finally {
            GlobalStreamQuota.Reset()
        }
    }

    @TestCase
    func logsStreamReleasesQuotaAndSubscriptionOnExit() {
        GlobalStreamQuota.Reset()
        let before = log.SubscriberCount()
        try {
            let conn = RouteFakeConn()
            let w = ResponseWriter(conn)
            let req = Request()
            req.Method = "GET"
            let (cc, _) = context.WithCancel(context.Background())
            req.AttachCancel(cc)
            cc.Cancel()
            getLogs(w, req)
            @Expect(w.Status(), 200)
            @Expect(GlobalStreamQuota.Active("/logs"), 0)
            @Expect(GlobalStreamQuota.ActiveTotal(), 0)
            @Expect(log.SubscriberCount(), before)
        } finally {
            GlobalStreamQuota.Reset()
        }
    }

    @TestCase
    func slowConsumerWriteTimeoutIsBoundedAndDeadlineCleared() {
        let conn = RouteFakeConn(blockAfterWrites: 0)
        let wsW = WsWriter(conn, 60)
        let t0 = routeNowMs()
        let err = wsW.Text("hello".toArray())
        let elapsed = routeNowMs() - t0
        @Expect(err.isSome(), true)
        @Expect(elapsed >= 30, true)
        @Expect(elapsed < 1500, true)
        @Expect(conn.deadlineCalls >= 2, true)
        @Expect(conn.writeDeadlineMs, 0)

        let conn2 = RouteFakeConn(blockAfterWrites: 0)
        let w = ResponseWriter(conn2)
        w.SetWriteTimeout(60)
        w.WriteString("hello")
        var writeErr = false
        let t1 = routeNowMs()
        try {
            w.Flush()
        } catch (e: WriteError) {
            writeErr = true
            let _ = e
        }
        let elapsed2 = routeNowMs() - t1
        @Expect(writeErr, true)
        @Expect(elapsed2 >= 30, true)
        @Expect(elapsed2 < 1500, true)
        @Expect(conn2.deadlineCalls >= 2, true)
        @Expect(conn2.writeDeadlineMs, 0)
    }

    @TestCase
    func slowLogsConsumerIsDisconnectedAndQuotaReleased() {
        GlobalStreamQuota.Reset()
        let before = log.SubscriberCount()
        let prevLevel = log.Level()
        log.SetLevel(log.LogLevel.SILENT)
        try {
            let conn = RouteFakeConn(blockAfterWrites: 1)
            let w = ResponseWriter(conn)
            let req = Request()
            req.Method = "GET"
            req.RawQuery = "level=debug"
            spawn {
                var waited: Int64 = 0
                while (log.SubscriberCount() <= before && waited < 3000) {
                    sleep(Duration.millisecond * 10)
                    waited += 10
                }
                log.Infoln("slow-consumer-probe token=slowtok")
            }
            let t0 = routeNowMs()
            var caught = false
            try {
                getLogs(w, req)
            } catch (e: WriteError) {
                caught = true
                let _ = e
            } catch (_: Exception) {
                caught = true
            }
            let elapsed = routeNowMs() - t0
            @Expect(caught, true)
            @Expect(elapsed >= 1500, true)
            @Expect(elapsed < 6000, true)
            @Expect(GlobalStreamQuota.Active("/logs"), 0)
            @Expect(GlobalStreamQuota.ActiveTotal(), 0)
            @Expect(log.SubscriberCount(), before)
            @Expect(conn.writeDeadlineMs, 0)
        } finally {
            log.SetLevel(prevLevel)
            GlobalStreamQuota.Reset()
        }
    }

    @TestCase
    func controllerAuthLoopbackAndSecretMatrix() {
        // loopback × 无 secret：允许
        let lbNo = Config()
        lbNo.Addr = "127.0.0.1:9090"
        @Expect(ValidateControllerAuth(lbNo).isNone(), true)
        // loopback × 有 secret：允许
        let lbYes = Config()
        lbYes.Addr = "127.0.0.1:9090"
        lbYes.Secret = "s3cret"
        @Expect(ValidateControllerAuth(lbYes).isNone(), true)
        // ::1 / localhost 属于 loopback
        let v6 = Config()
        v6.Addr = "[::1]:9090"
        v6.TLSAddr = "localhost:9443"
        @Expect(ValidateControllerAuth(v6).isNone(), true)

        // 非 loopback × 无 secret：默认拒绝并输出安全告警
        let before = log.SubscriberCount()
        let prevLevel = log.Level()
        log.SetLevel(log.LogLevel.SILENT)
        let sub = log.Subscribe()
        try {
            let nonlbNo = Config()
            nonlbNo.Addr = "0.0.0.0:9090"
            let res = ValidateControllerAuth(nonlbNo)
            @Expect(res.isSome(), true)
            let ev = routePollEvent(sub, 2000)
            @Expect(ev.isSome(), true)
            let warning = ev.getOrThrow().Payload
            @Expect(warning.contains("SECURITY WARNING"), true)
            @Expect(warning.contains("refusing to start"), true)
        } finally {
            log.UnSubscribe(sub)
            log.SetLevel(prevLevel)
        }
        @Expect(log.SubscriberCount(), before)

        // 非 loopback × 有 secret：允许
        let nonlbYes = Config()
        nonlbYes.Addr = "192.168.1.10:9090"
        nonlbYes.Secret = "s3cret"
        @Expect(ValidateControllerAuth(nonlbYes).isNone(), true)

        // 仅 127.0.0.1 是 loopback；127.0.0.2 / [::] / 域名 均视为非 loopback
        let others: Array<String> = ["127.0.0.2:9090", "[::]:9090", "10.0.0.1:9090", "controller.example:9090"]
        for (addr in others) {
            let c = Config()
            c.Addr = addr
            @Expect(ValidateControllerAuth(c).isSome(), true)
            c.Secret = "k"
            @Expect(ValidateControllerAuth(c).isNone(), true)
        }
        let tlsOnly = Config()
        tlsOnly.TLSAddr = "0.0.0.0:9443"
        @Expect(ValidateControllerAuth(tlsOnly).isSome(), true)

        // 显式开关放行：仍输出明确安全告警
        log.SetLevel(log.LogLevel.SILENT)
        let sub2 = log.Subscribe()
        try {
            let allowed = Config()
            allowed.Addr = "0.0.0.0:9090"
            allowed.AllowInsecureNonLoopback = true
            let res = ValidateControllerAuth(allowed)
            @Expect(res.isNone(), true)
            let ev = routePollEvent(sub2, 2000)
            @Expect(ev.isSome(), true)
            let warning = ev.getOrThrow().Payload
            @Expect(warning.contains("SECURITY WARNING"), true)
            @Expect(warning.contains("allowed explicitly"), true)
        } finally {
            log.UnSubscribe(sub2)
            log.SetLevel(prevLevel)
        }
    }
}
