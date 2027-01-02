package mortis_ctl.hub.route_guard_test

import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

import mortis_ctl.hub.route.*

import mutsumi_base.common.context

func memFirstFrameParseInuse(text: String): Int64 {
    let anchor = "\"inuse\":"
    let startOpt = text.indexOf(anchor)
    if (startOpt.isNone()) {
        return -1
    }
    let from = startOpt.getOrThrow() + anchor.size
    var end = from
    let bytes = text.toArray()
    while (end < bytes.size && bytes[end] >= 0x30 && bytes[end] <= 0x39) {
        end += 1
    }
    if (end == from) {
        return -1
    }
    var value: Int64 = 0
    var i = from
    while (i < end) {
        value = value * 10 + (Int64(bytes[i]) - 48)
        i += 1
    }
    return value
}

@Test
class MemoryFirstFrameTests {
    @TestCase
    func memoryFirstFrameReturnsLiveRssImmediately() {
        GlobalStreamQuota.Reset()
        try {
            let conn = RouteFakeConn()
            let w = ResponseWriter(conn)
            let req = routePlainRequest()
            let (cc, _) = context.WithCancel(context.Background())
            req.AttachCancel(cc)
            let t0 = routeNowMs()
            spawn {
                memoryHandler(w, req)
            }
            var text = ""
            var elapsed: Int64 = -1
            var waited: Int64 = 0
            while (waited < 2200) {
                text = routeConnText(conn)
                if (text.contains("\"inuse\":")) {
                    elapsed = routeNowMs() - t0
                    break
                }
                sleep(Duration.millisecond * 5)
                waited += 5
            }
            cc.Cancel()
            @Expect(elapsed >= 0, true)
            // 旧实现先 sleep(1s) 再推首帧（且首帧恒 0）；实时采样必须在 1 秒前就发出真值。
            @Expect(elapsed < 900, true)
            let inuse = memFirstFrameParseInuse(text)
            @Expect(inuse > 0, true)
            var waitedExit: Int64 = 0
            while (GlobalStreamQuota.Active("/memory") > 0 && waitedExit < 3000) {
                sleep(Duration.millisecond * 10)
                waitedExit += 10
            }
            @Expect(GlobalStreamQuota.Active("/memory"), 0)
        } finally {
            GlobalStreamQuota.Reset()
        }
    }
}
