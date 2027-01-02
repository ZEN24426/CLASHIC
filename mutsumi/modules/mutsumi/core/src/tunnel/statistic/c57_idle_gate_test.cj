package mutsumi_core.tunnel.statistic

import std.unittest.*
import std.unittest.testmacro.*

@Test
class IdleGateTests {
    // 空载零空转：ticker 挂上门闸后计数不再增长（无周期唤醒）；
    // 流量到达按需唤醒、结算进 blip 后重新挂起。
    @TestCase
    func tickerParksWithZeroPeriodicWakeupsAndWakesOnDemand() {
        let m = Manager()
        spawn {
            m.handle()
        }
        sleep(Duration.millisecond * 500)
        let w0 = m.IdleGateWaits()
        @Assert(w0 >= 1)
        @Assert(m.IsIdle())

        // 空载 2.5s：若 ticker 仍是每秒轮询，这里会多出 2 次挂起计数。
        sleep(Duration.millisecond * 2500)
        @Assert(m.IdleGateWaits() == w0)
        @Assert(m.uploadBlip.load() == 0)

        m.PushUploaded(100)
        sleep(Duration.millisecond * 2500)
        @Assert(m.uploadBlip.load() == 100)
        @Assert(m.IdleGateWaits() == w0 + 1)
        @Assert(m.IsIdle())
    }

    // 订阅者窗口：Now() 被读即视为活跃订阅者，30s 内不判定为空载。
    @TestCase
    func nowCallMarksDemandSoTickerStaysActive() {
        let m = Manager()
        @Assert(m.IsIdle())
        let (up, down) = m.Now()
        @Assert(up == 0 && down == 0)
        @Assert(!m.IsIdle())
    }
}
