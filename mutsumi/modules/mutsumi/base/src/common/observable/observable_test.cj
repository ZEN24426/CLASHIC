package mutsumi_base.common.observable

import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

@Test
class ObservableBoundedQueueTests {
    @TestCase
    func boundedQueueDropsOldestAndPreservesOrder() {
        let sub = Subscriber<Int64>()
        for (i in 0..2500) {
            sub.Emit(i)
        }
        @Expect(sub.Len(), DEFAULT_MAX_OBSERVABLE_QUEUE)

        let expectedStart: Int64 = 2500 - DEFAULT_MAX_OBSERVABLE_QUEUE
        var got: Int64 = 0
        while (sub.Len() > 0) {
            let item = sub.Take()
            @Expect(item.isSome(), true)
            @Expect(item.getOrThrow(), expectedStart + got)
            got += 1
        }
        @Expect(got, DEFAULT_MAX_OBSERVABLE_QUEUE)
    }

    @TestCase
    func interruptUnblocksTake() {
        let s = Subscriber<String>()
        let sub = Subscription<String>(s)
        let exited = AtomicBool(false)
        spawn {
            let v = sub.Take()
            @Expect(v.isNone(), true)
            exited.store(true)
        }
        sleep(Duration.millisecond * 10)
        sub.Interrupt()
        var waited = 0
        while (!exited.load() && waited < 1000) {
            sleep(Duration.millisecond * 5)
            waited += 5
        }
        @Expect(exited.load(), true)
    }
}
