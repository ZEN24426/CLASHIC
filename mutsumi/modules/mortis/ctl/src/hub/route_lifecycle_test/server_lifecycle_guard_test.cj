package mortis_ctl.hub.route_lifecycle_test

import std.sync.AtomicInt64
import std.time.DateTime
import std.net.TcpSocket
import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

import mortis_ctl.hub.route.{Config, ReCreateServer, CloseServers}

private func canConnect(port: UInt16): Bool {
    let sock = TcpSocket("127.0.0.1", port)
    try {
        sock.connect(timeout: Duration.millisecond * 200)
        return true
    } catch (_: Exception) {
        return false
    } finally {
        try { sock.close() } catch (_: Exception) {}
    }
}

private func findFreePort(): UInt16 {
    for (p in 23100..23180) {
        if (!canConnect(UInt16(p))) {
            return UInt16(p)
        }
    }
    return UInt16(23180)
}

@Test
class RouteServerLifecycleGuardTests {
    @TestCase
    func closeServersInvalidatesQueuedAndConcurrentRecreateTasks() {
        CloseServers()
        let port = findFreePort()
        let cfg = Config()
        cfg.Addr = "127.0.0.1:${port}"

        for (_ in 0..20) {
            ReCreateServer(cfg)
            CloseServers()
        }

        let done = AtomicInt64(0)
        for (_ in 0..4) {
            spawn {
                for (_ in 0..30) {
                    ReCreateServer(cfg)
                }
                let _ = done.fetchAdd(1)
            }
        }
        for (_ in 0..4) {
            spawn {
                for (_ in 0..30) {
                    CloseServers()
                }
                let _ = done.fetchAdd(1)
            }
        }
        let start = DateTime.now()
        while (done.load() < 8 && (DateTime.now() - start).toMilliseconds() < 15000) {
            sleep(Duration.millisecond * 5)
        }
        @Expect(done.load(), 8)
        CloseServers()
        sleep(Duration.millisecond * 200)
        @Expect(canConnect(port), false)

        ReCreateServer(cfg)
        var bound = false
        let t1 = DateTime.now()
        while ((DateTime.now() - t1).toMilliseconds() < 5000) {
            if (canConnect(port)) {
                bound = true
                break
            }
            sleep(Duration.millisecond * 10)
        }
        @Expect(bound, true)
        CloseServers()

        var cleared = !canConnect(port)
        let t2 = DateTime.now()
        while (!cleared && (DateTime.now() - t2).toMilliseconds() < 3000) {
            sleep(Duration.millisecond * 10)
            cleared = !canConnect(port)
        }
        @Expect(cleared, true)
    }
}
