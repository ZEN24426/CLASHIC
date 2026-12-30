package mutsumi_base.common.picker

import mutsumi_base.common.context
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

@Test
class PickerEarlyReturnTests {
    @TestCase
    func fastWinnerReturnsEarlyAndCancelsCtx() {
        let (p, pctx) = WithTimeout<String>(context.Background(), Duration.second * 5)
        p.Go({ =>
            sleep(Duration.millisecond * 10)
            return ("fast-ok", None)
        })
        p.Go({ =>
            sleep(Duration.millisecond * 2000)
            return ("slow-ok", None)
        })

        let t0 = DateTime.now().toUnixTimeStamp().toMilliseconds()
        let res = p.Wait()
        let elapsedMs = DateTime.now().toUnixTimeStamp().toMilliseconds() - t0
        p.Close()

        @Expect(res.isSome(), true)
        @Expect(res.getOrThrow(), "fast-ok")
        @Expect(elapsedMs < 300, true)
        @Expect(pctx.Done(), true)
    }

    @TestCase
    func allFailuresReturnNoneAndError() {
        let (p, _) = WithTimeout<String>(context.Background(), Duration.second * 2)
        p.Go({ =>
            sleep(Duration.millisecond * 5)
            return ("", Some(Exception("err-1")))
        })
        p.Go({ =>
            sleep(Duration.millisecond * 10)
            return ("", Some(Exception("err-2")))
        })

        let res = p.Wait()
        p.Close()

        @Expect(res.isNone(), true)
        @Expect(p.Error().isSome(), true)
    }
}
