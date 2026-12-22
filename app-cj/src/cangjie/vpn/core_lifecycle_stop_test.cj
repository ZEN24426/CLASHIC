package clashic.vpn

import std.sync.{AtomicBool, AtomicInt64}
import std.unittest.*
import std.unittest.testmacro.*

@Test
class CoreLifecycleStopTests {
    @TestCase
    func constructorRejectsInvalidTimeout() {
        var threw = false
        try {
            CoreLifecycleStop({ => "1" }, { _, _ => 0 }, 0)
        } catch (_) {
            threw = true
        }
        @Assert(threw)
    }

    @TestCase
    func failedOrInvalidCancellationNeverCallsCheckedStopAndRetryCancelsFirst() {
        let cancels = AtomicInt64(0)
        let stops = AtomicInt64(0)
        // attempt 1 抛异常；attempt 2 返回非法纪元；attempt 3 返回 '7'
        let core = CoreLifecycleStop({ =>
            let attempt = cancels.fetchAdd(1) + 1
            if (attempt == 1) {
                throw Exception("native failure")
            }
            if (attempt == 2) {
                return "18446744073709551616"
            }
            return "7"
        }, { _, _ =>
            stops.fetchAdd(1)
            return 0
        }, 30)
        // 第一次：取消失败 → cancellation unverified
        var threwCancel = false
        try {
            core.stop()
        } catch (e: CoreLifecycleCancellationException) {
            threwCancel = true
        } catch (_) {
            threwCancel = false
        }
        @Assert(threwCancel)
        // 第二次：纪元非法 → invalid core lifecycle epoch
        var threwEpoch = false
        try {
            core.stop()
        } catch (e: CoreLifecycleEpochException) {
            threwEpoch = true
        } catch (_) {
            threwEpoch = false
        }
        @Assert(threwEpoch)
        // 两次失败均未触达受检停止
        @Assert(stops.load(), 0)
        // 第三次成功：先取消（第三次）再受检停止
        core.stop()
        @Assert(cancels.load(), 3)
        @Assert(stops.load(), 1)
    }

    @TestCase
    func requestCancelSwallowsFailureAndLaterStopRetries() {
        let cancels = AtomicInt64(0)
        let stops = AtomicInt64(0)
        let core = CoreLifecycleStop({ =>
            cancels.fetchAdd(1)
            throw Exception("native failure")
        }, { _, _ =>
            stops.fetchAdd(1)
            return 0
        }, 30)
        // 同步取消钩子立即返回且不崩溃
        core.requestCancel()
        sleep(Duration.millisecond * 50)
        @Assert(stops.load(), 0)
        var threw = false
        try {
            core.stop()
        } catch (_) {
            threw = true
        }
        @Assert(threw)
        @Assert(stops.load(), 0)
    }

    @TestCase
    func cancelCoalescesAndCheckedStopWaitsForExactEpoch() {
        let cancelStarted = AtomicBool(false)
        let release = AtomicBool(false)
        let cancels = AtomicInt64(0)
        let stops = AtomicInt64(0)
        let sawEpoch = AtomicBool(false)
        let sawTimeout = AtomicBool(false)
        let stopFailed = AtomicBool(false)
        let core = CoreLifecycleStop({ =>
            cancels.fetchAdd(1)
            cancelStarted.store(true)
            while (!release.load()) {
                sleep(Duration.millisecond)
            }
            return "9007199254740993"
        }, { epoch, timeout =>
            stops.fetchAdd(1)
            sawEpoch.store(epoch == "9007199254740993")
            sawTimeout.store(timeout == 10)
            return 2
        }, 10)
        // 两次同步取消 + 一次在途停止：取消只发生一次
        core.requestCancel()
        core.requestCancel()
        var spins: Int64 = 0
        while (!cancelStarted.load() && spins < 20000) {
            sleep(Duration.millisecond)
            spins += 1
        }
        @Assert(cancelStarted.load())
        let stopper = spawn {
            try {
                core.stop()
            } catch (_) {
                stopFailed.store(true)
            }
        }
        sleep(Duration.millisecond * 20)
        release.store(true)
        stopper.get()
        @Assert(stopFailed.load())
        @Assert(cancels.load(), 1)
        @Assert(stops.load(), 1)
        @Assert(sawEpoch.load())
        @Assert(sawTimeout.load())
        // 重试：取消纪元已缓存，只重新受检停止
        var threw = false
        try {
            core.stop()
        } catch (_) {
            threw = true
        }
        @Assert(threw)
        @Assert(cancels.load(), 1)
        @Assert(stops.load(), 2)
    }
}
