package mutsumi_core.component.dialer

import std.time.MonoTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.context
import mutsumi_base.common.net
import mutsumi_base.common.netip

class DialerMockAddr <: net.Addr {
    private let s: String
    init(s: String) {
        this.s = s
    }
    public func Network(): String { return "tcp" }
    public func toString(): String { return s }
}

class DialerMockConn <: net.Conn {
    public let tag: String
    public var closed: Bool = false
    init(tag: String) {
        this.tag = tag
    }
    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let _ = buffer; let _ = offset; let _ = length
        return (0, Some(Exception("mock eof")))
    }
    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let _ = buffer; let _ = offset
        return (length, None)
    }
    public func Close(): Unit { closed = true }
    public func LocalAddr(): net.Addr { return DialerMockAddr("127.0.0.1:0") }
    public func RemoteAddr(): net.Addr { return DialerMockAddr(tag) }
    public func SetDeadline(t: Int64): Unit { let _ = t }
    public func SetReadDeadline(t: Int64): Unit { let _ = t }
    public func SetWriteDeadline(t: Int64): Unit { let _ = t }
}

@Test
class DialerDualStackOptTests {
    @TestCase
    func defaultFallbackTimeoutIs150AndConfigurable() {
        let orig = GetDualStackFallbackTimeoutMs()
        @Assert(orig == 150)
        try {
            SetDualStackFallbackTimeoutMs(90)
            @Assert(GetDualStackFallbackTimeoutMs() == 90)
            // 非正值忽略
            SetDualStackFallbackTimeoutMs(0)
            @Assert(GetDualStackFallbackTimeoutMs() == 90)
        } finally {
            SetDualStackFallbackTimeoutMs(orig)
        }
        @Assert(GetDualStackFallbackTimeoutMs() == 150)
    }

    @TestCase
    func dualStackSlowPrimaryReleasesFallbackAround150Ms() {
        let v4 = netip.MustParseAddr("192.0.2.1")
        let v6 = netip.MustParseAddr("2001:db8::1")
        let ips: Array<netip.Addr> = [v4, v6]
        let opt = DialerOption()
        opt.prefer = 4 // v4 为主栈，v6 为备栈

        let fakeDial: DialFunc = { _: context.Context, _: String, addrs: Array<netip.Addr>, _: String, _: DialerOption =>
            if (addrs[0].Is4()) {
                // 模拟主栈黑洞延迟 450ms
                sleep(Duration.millisecond * 450)
                return (Some(DialerMockConn("v4-slow")), None)
            }
            // 备栈秒连
            return (Some(DialerMockConn("v6-fast")), None)
        }

        let t0 = MonoTime.now()
        let (connOpt, err) = dualStackDialContext(context.Background(), fakeDial, "tcp", ips, "443", opt)
        let elapsedMs = (MonoTime.now() - t0).toMilliseconds()
        println("[BENCH Dialer] dualStack slow-primary fallback elapsed=${elapsedMs}ms (old=300ms, new=150ms)")

        @Assert(err.isNone())
        @Assert(connOpt.isSome())
        let c = connOpt.getOrThrow()
        @Assert(c.RemoteAddr().toString() == "v6-fast")
        @Assert(elapsedMs >= 130 && elapsedMs < 280)
        c.Close()
    }

    @TestCase
    func dualStackFastPrimaryErrorReleasesFallbackImmediately() {
        let v4 = netip.MustParseAddr("192.0.2.2")
        let v6 = netip.MustParseAddr("2001:db8::2")
        let ips: Array<netip.Addr> = [v4, v6]
        let opt = DialerOption()
        opt.prefer = 4

        let fakeDial: DialFunc = { _: context.Context, _: String, addrs: Array<netip.Addr>, _: String, _: DialerOption =>
            if (addrs[0].Is4()) {
                // 主栈秒拒
                sleep(Duration.millisecond * 10)
                return (None, Some(Exception("connection refused")))
            }
            // 备栈快速连通
            sleep(Duration.millisecond * 2)
            return (Some(DialerMockConn("v6-ok")), None)
        }

        let t0 = MonoTime.now()
        let (connOpt, err) = dualStackDialContext(context.Background(), fakeDial, "tcp", ips, "443", opt)
        let elapsedMs = (MonoTime.now() - t0).toMilliseconds()
        println("[BENCH Dialer] dualStack fast-reject fallback elapsed=${elapsedMs}ms")

        @Assert(err.isNone())
        @Assert(connOpt.isSome())
        let c = connOpt.getOrThrow()
        @Assert(c.RemoteAddr().toString() == "v6-ok")
        @Assert(elapsedMs < 80)
        c.Close()
    }
}
