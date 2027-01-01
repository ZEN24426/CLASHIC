package mortis_ctl.embed

import std.sync.AtomicInt64
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

import raana_pal as raana
import mutsumi_outbound.adapter.outbound.{Hysteria2Option, TuicOption, NewHysteria2, NewTuic}

private func waitCounter(counter: AtomicInt64, want: Int64): Bool {
    let start = DateTime.now()
    while (counter.load() < want) {
        if ((DateTime.now() - start).toMilliseconds() > 15000) {
            return false
        }
        sleep(Duration.millisecond * 2)
    }
    return true
}

@Test
class NetworkSwitchTests {
    @TestCase
    func concurrentOnNetworkChangedNoDeadlockAndNotifiesListeners() {
        raana.clearNetworkChangeListeners()
        let notified = AtomicInt64(0)
        let done = AtomicInt64(0)
        let badRc = AtomicInt64(0)
        raana.registerNetworkChangeListener({ _ =>
            let _ = notified.fetchAdd(1)
        })
        try {
            let s = createSession()
            let threads: Int64 = 6
            let perThread: Int64 = 25
            for (_ in 0..threads) {
                spawn {
                    for (_ in 0..perThread) {
                        if (s.onNetworkChanged() != 0) {
                            let _ = badRc.fetchAdd(1)
                        }
                    }
                    let _ = done.fetchAdd(1)
                }
            }
            @Expect(waitCounter(done, threads), true)
            @Expect(badRc.load(), 0)
            @Expect(notified.load(), threads * perThread)
        } finally {
            raana.clearNetworkChangeListeners()
        }
    }

    @TestCase
    func quicAdaptersConcurrentResetSessionNonDestructiveAndIdempotent() {
        let hopts = Hysteria2Option()
        hopts.Server = "127.0.0.1"
        hopts.Port = 19991
        hopts.Password = "test-pass"
        let (h, herr) = NewHysteria2(hopts)
        @Expect(herr.isNone(), true)

        let topts = TuicOption()
        topts.Server = "127.0.0.1"
        topts.Port = 19992
        topts.UUID = "00000000-0000-0000-0000-000000000001"
        topts.Password = "test-pass"
        let (t, terr) = NewTuic(topts)
        @Expect(terr.isNone(), true)

        let done = AtomicInt64(0)
        for (_ in 0..8) {
            spawn {
                for (_ in 0..100) {
                    h.ResetSession()
                    t.ResetSession()
                }
                let _ = done.fetchAdd(1)
            }
        }
        @Expect(waitCounter(done, 8), true)
        // 非销毁式重置：适配器自身未被 Close，后续可继续重连。
        @Expect(h.IsClosed(), false)
        @Expect(t.IsClosed(), false)

        // 与正式 Close 交叉：Close 后 ResetSession 不复活已关闭适配器且幂等安全。
        h.Close()
        t.Close()
        for (_ in 0..10) {
            h.ResetSession()
            t.ResetSession()
        }
        @Expect(h.IsClosed(), true)
        @Expect(t.IsClosed(), true)
    }
}
