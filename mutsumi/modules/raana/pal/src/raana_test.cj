package raana_pal

import std.sync.AtomicInt64
import std.unittest.*
import std.unittest.testmacro.*

@Test
class RaanaHostTests {
    @TestCase
    func protectFdDefaultAllowAndCustomHook() {
        clearProtectFdHook()
        @Expect(protectFd(42), true)

        setProtectFdHook({ fd => fd != 7 })
        @Expect(protectFd(42), true)
        @Expect(protectFd(7), false)

        clearProtectFdHook()
        @Expect(protectFd(7), true)
    }

    @TestCase
    func protectFdConcurrentSafe() {
        let calls = AtomicInt64(0)
        setProtectFdHook({ fd =>
            let _ = calls.fetchAdd(1)
            return fd >= 0
        })
        let tasks = Array<Future<Unit>>(8, { _ =>
            spawn {
                var i: Int64 = 0
                while (i < 50) {
                    let _ = protectFd(Int32(i))
                    i += 1
                }
            }
        })
        for (f in tasks) {
            f.get()
        }
        clearProtectFdHook()
        @Expect(calls.load(), 400)
    }

    @TestCase
    func epochAndNetworkChangeListener() {
        clearNetworkChangeListeners()
        let seen = AtomicInt64(0)
        registerNetworkChangeListener({ ep =>
            seen.store(Int64(ep))
        })
        let before = currentEpoch()
        let e1 = advanceEpoch()
        @Expect(e1, before + 1)
        let e2 = notifyNetworkChanged()
        @Expect(e2, e1 + 1)
        @Expect(seen.load(), Int64(e2))
        clearNetworkChangeListeners()
    }

    @TestCase
    func logHookSafe() {
        clearLogHook()
        emitLog(1, "noop")
        let got = AtomicInt64(0)
        setLogHook({ level, msg =>
            if (level == 2 && msg == "ok") {
                let _ = got.fetchAdd(1)
            }
        })
        emitLog(2, "ok")
        clearLogHook()
        @Expect(got.load(), 1)
    }

    @TestCase
    func hostDnsServersInjectAndClear() {
        clearSystemDnsServers()
        @Expect(getSystemDnsServers().size, 0)

        setSystemDnsServers([" 223.5.5.5 ", "", "1.1.1.1"])
        let got = getSystemDnsServers()
        @Expect(got.size, 2)
        @Expect(got[0], "223.5.5.5")
        @Expect(got[1], "1.1.1.1")

        clearSystemDnsServers()
        @Expect(getSystemDnsServers().size, 0)
    }
}
