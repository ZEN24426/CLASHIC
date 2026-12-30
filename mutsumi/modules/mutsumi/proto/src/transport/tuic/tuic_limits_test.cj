package mutsumi_proto.transport.tuic

import std.unittest.*
import std.unittest.testmacro.*

@Test
class TuicLimitsTests {
    @TestCase
    func udpInboxDropsOldestOnItemLimitAndKeepsFifoOrder() {
        let inbox = TuicUdpInbox(3, 1024)
        inbox.Push([UInt8(1)])
        inbox.Push([UInt8(2)])
        inbox.Push([UInt8(3)])
        inbox.Push([UInt8(4)])
        @Expect(inbox.Pop().getOrThrow()[0], 2)
        @Expect(inbox.Pop().getOrThrow()[0], 3)
        @Expect(inbox.Pop().getOrThrow()[0], 4)
        @Expect(inbox.Pop().isNone(), true)
    }

    @TestCase
    func udpInboxDropsOldestOnByteLimitAndRejectsOversizedItem() {
        let inbox = TuicUdpInbox(100, 10)
        inbox.Push(Array<Byte>(4, repeat: 1))
        inbox.Push(Array<Byte>(4, repeat: 2))
        inbox.Push(Array<Byte>(4, repeat: 3))
        @Expect(inbox.Pop().getOrThrow()[0], 2)
        @Expect(inbox.Pop().getOrThrow()[0], 3)
        @Expect(inbox.Pop().isNone(), true)

        let tiny = TuicUdpInbox(10, 4)
        tiny.Push(Array<Byte>(5, repeat: 9))
        @Expect(tiny.Pop().isNone(), true)
    }

    @TestCase
    func udpInboxHeadCursorPreservesOrderAcrossCompaction() {
        let inbox = TuicUdpInbox(1000, 1_000_000)
        var pushed: Int64 = 0
        var popped: Int64 = 0
        var round = 0
        while (round < 50) {
            var i = 0
            while (i < 10) {
                let v = pushed
                inbox.Push([UInt8(v & 0xff), UInt8((v >> 8) & 0xff)])
                pushed += 1
                i += 1
            }
            var j = 0
            while (j < 7) {
                let got = inbox.Pop().getOrThrow()
                let value = Int64(got[0]) | (Int64(got[1]) << 8)
                @Expect(value, popped)
                popped += 1
                j += 1
            }
            round += 1
        }
        var remaining: Int64 = 0
        while (true) {
            match (inbox.Pop()) {
                case Some(got) =>
                    let value = Int64(got[0]) | (Int64(got[1]) << 8)
                    @Expect(value, popped)
                    popped += 1
                    remaining += 1
                case None => break
            }
        }
        @Expect(remaining, 150)
        @Expect(popped, 500)
        @Expect(inbox.Pop().isNone(), true)
    }

    @TestCase
    func defragMapRejectsNewFragmentsAtCapacityAndFreesCompletedKeys() {
        let map = TuicDefragMap(2)
        @Expect(map.Size(), 0)
        let a0 = TuicPacket()
        a0.assocId = 1
        a0.pktId = 1
        a0.fragTotal = 2
        a0.fragId = 0
        a0.addr = "127.0.0.1:1000"
        a0.data = [UInt8(10)]
        let b0 = TuicPacket()
        b0.assocId = 1
        b0.pktId = 2
        b0.fragTotal = 2
        b0.fragId = 0
        b0.addr = "127.0.0.1:1001"
        b0.data = [UInt8(11)]
        @Expect(map.Feed("a", a0).isNone(), true)
        @Expect(map.Feed("b", b0).isNone(), true)
        @Expect(map.Size(), 2)

        let c0 = TuicPacket()
        c0.assocId = 1
        c0.pktId = 3
        c0.fragTotal = 2
        c0.fragId = 0
        c0.addr = "127.0.0.1:1002"
        c0.data = [UInt8(12)]
        @Expect(map.Feed("c", c0).isNone(), true)
        @Expect(map.Size(), 2)

        let b1 = TuicPacket()
        b1.assocId = 1
        b1.pktId = 2
        b1.fragTotal = 2
        b1.fragId = 1
        b1.addr = "127.0.0.1:1001"
        b1.data = [UInt8(21)]
        let bFull = map.Feed("b", b1)
        @Expect(bFull.isSome(), true)
        @Expect(bFull.getOrThrow().data[0], 11)
        @Expect(bFull.getOrThrow().data[1], 21)
        @Expect(map.Size(), 1)

        @Expect(map.Feed("c", c0).isNone(), true)
        @Expect(map.Size(), 2)
        let c1 = TuicPacket()
        c1.assocId = 1
        c1.pktId = 3
        c1.fragTotal = 2
        c1.fragId = 1
        c1.addr = "127.0.0.1:1002"
        c1.data = [UInt8(22)]
        let cFull = map.Feed("c", c1)
        @Expect(cFull.isSome(), true)
        @Expect(map.Size(), 1)
    }
}
