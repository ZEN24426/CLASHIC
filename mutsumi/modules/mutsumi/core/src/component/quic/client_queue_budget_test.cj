package mutsumi_core.component.quic

import std.unittest.*
import std.unittest.testmacro.*

@Test
class ClientStreamQueueBudgetTests {
    @TestCase
    func queueBudgetConstantsAndByteGuardAreBounded() {
        @Expect(MaxClientQueuedBytes > 0, true)
        @Expect(MaxClientQueuedFrames > 0, true)
        @Expect(MaxSendPacketsPerCall > 0, true)
        @Expect(MaxClientQueuedBytes < 8 * 1024 * 1024, true)
        let client = QuicClient(QuicClientOptions())
        @Expect(client.canQueueFrameBytes(MaxClientQueuedBytes), true)
        @Expect(client.canQueueFrameBytes(MaxClientQueuedBytes + 1), false)
        @Expect(client.canQueueFrameBytes(-1), false)
        // 未完成 QUIC 握手/认证（appWrite 为空）时 WriteStream 直接拒绝且不积压帧。
        @Expect(client.WriteStream(0, Array<Byte>(4096, repeat: 1), false), false)
        @Expect(client.WriteStream(0, Array<Byte>(0, repeat: 0), true), false)
        client.Close()
    }
}
