package mutsumi_core.dns

import std.sync.{AtomicBool, Condition, Mutex}
import std.time.MonoTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.net
import mutsumi_core.tunnel

class DnsMockAddr <: net.Addr {
    public func Network(): String { return "udp" }
    public func toString(): String { return "127.0.0.1:53" }
}

class DnsBlockingMockConn <: net.Conn {
    private let mu: Mutex = Mutex()
    private let cid: Condition
    public let closed: AtomicBool = AtomicBool(false)

    init() {
        this.cid = synchronized(this.mu) { this.mu.condition() }
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let _ = buffer; let _ = offset; let _ = length
        mu.lock()
        while (!closed.load()) {
            cid.wait(timeout: Duration.second * 5)
        }
        mu.unlock()
        return (0, Some(Exception("connection closed")))
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let _ = buffer; let _ = offset
        return (length, None)
    }

    public func Close(): Unit {
        mu.lock()
        closed.store(true)
        cid.notifyAll()
        mu.unlock()
    }

    public func LocalAddr(): net.Addr { return DnsMockAddr() }
    public func RemoteAddr(): net.Addr { return DnsMockAddr() }
    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
}

@Test
class DnsCancelCloseTests {
    @TestCase
    func clientCancelClosesBlockedConnAndReturnsQuickly() {
        let (ctx, cancel) = context.WithCancel(context.Background())
        let mock = DnsBlockingMockConn()
        let cli = Client(host: "127.0.0.1", port: "53",
            dialer: tunnel.NewDNSDialer(None, None, ""), schema: "udp")
        let q = dnsmsg.Msg()
        q.SetQuestion("example.com.", dnsmsg.TypeA)

        spawn {
            sleep(Duration.millisecond * 20)
            cancel()
        }

        let t0 = MonoTime.now()
        let (resp, err) = cli.exchangeConnWithCancel(ctx, mock, q, "udp", "127.0.0.1:53")
        let elapsedMs = (MonoTime.now() - t0).toMilliseconds()
        println("[BENCH DNS Cancel] client canceled & closed conn in ${elapsedMs}ms")

        @Assert(resp.isNone())
        @Assert(err.isSome())
        @Assert(mock.closed.load())
        @Assert(elapsedMs < 100)
    }

    @TestCase
    func cancelGuardPreventsDirtyConnRepooling() {
        let guard = DnsCancelGuard()
        let active = DnsBlockingMockConn()
        @Assert(guard.setPrimary(active))
        @Assert(!guard.isCanceled())

        // 模拟调用方在 I/O 期间取消 ctx
        guard.cancelAndClose()
        @Assert(guard.isCanceled())
        @Assert(active.closed.load())

        // worker 返回后试图放回连接池：必须被拦截
        @Assert(!guard.tryClearPrimaryIfNotCanceled())

        // 取消后新拨出的连接在注册时应被立即关闭，绝不泄漏 fd
        let late = DnsBlockingMockConn()
        @Assert(!guard.setPrimary(late))
        @Assert(late.closed.load())
    }
}
