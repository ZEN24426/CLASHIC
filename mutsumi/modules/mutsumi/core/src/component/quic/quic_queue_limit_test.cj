package mutsumi_core.component.quic

import std.net.{IPAddress, IPSocketAddress}
import std.unittest.*
import std.unittest.testmacro.*

@Test
class QuicDatagramQueueBudgetTests {
    @TestCase
    func clientAndServerEnforceQueuedFrameByteBudget() {
        let client = QuicClient(QuicClientOptions())
        @Expect(client.canQueueFrameBytes(1), true)
        @Expect(client.canQueueFrameBytes(MaxClientQueuedBytes), true)
        @Expect(client.canQueueFrameBytes(MaxClientQueuedBytes + 1), false)
        @Expect(client.canQueueFrameBytes(-1), false)

        let opts = QuicServerOptions()
        let bind = IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0))
        let listener = QuicServerListener(bind, opts, QuicTestServerHandler())
        let remote = IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(443))
        let cid = quicTestKey(8, 19)
        let server = QuicServerConn(listener, opts, remote, cid.clone(), cid.clone(), cid.clone())
        @Expect(server.canQueueFrameBytes(1), true)
        @Expect(server.canQueueFrameBytes(MaxClientQueuedBytes), true)
        @Expect(server.canQueueFrameBytes(MaxClientQueuedBytes + 1), false)
        @Expect(server.canQueueFrameBytes(-1), false)
        server.Close()
        listener.Close()
    }
}
