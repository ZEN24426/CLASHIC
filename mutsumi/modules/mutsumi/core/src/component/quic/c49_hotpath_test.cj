package mutsumi_core.component.quic

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

@Test
class C49QuicHotpathTests {
    @TestCase
    func sentAckReclaimsPayloadAndMaintainsSentBytes() {
        let sp = PacketNumberSpace()
        let p1 = SentPacket(1, 1000, true, 1180, Array<Byte>(1150, repeat: 1))
        let p2 = SentPacket(2, 1010, true, 1180, Array<Byte>(1150, repeat: 2))
        let p3 = SentPacket(3, 1020, true, 1180, Array<Byte>(1150, repeat: 3))
        sp.TrackSent(1, p1)
        sp.TrackSent(2, p2)
        sp.TrackSent(3, p3)
        @Expect(sp.sentBytes, 3 * 1180)
        @Expect(sp.sent.size, 3)

        let ranges = ArrayList<AckRange>()
        ranges.add(AckRange(1, 2))
        let (acked, _, hit) = sp.AckInFlight(ranges, 5000)
        @Expect(acked, 2 * 1180)
        @Expect(hit.size, 2)
        @Expect(sp.sent.size, 1)
        @Expect(sp.sentBytes, 1180)
        @Expect(p1.payload.size, 0)
        @Expect(p1.hasPayload, false)
        @Expect(p2.payload.size, 0)
        @Expect(p3.payload.size, 1150)
        @Expect(p3.hasPayload, true)

        let tail = ArrayList<AckRange>()
        tail.add(AckRange(3, 3))
        let _ = sp.AckInFlight(tail, 6000)
        @Expect(sp.sentBytes, 0)
        @Expect(sp.sent.size, 0)
        @Expect(p3.payload.size, 0)
        @Expect(p3.hasPayload, false)
        @Expect(sp.RemoveSent(99).isNone(), true)
        @Expect(sp.sentBytes, 0)
    }

    @TestCase
    func retransmitExpiredReclaimsMapRefAndKeepsReturnedPayload() {
        let sp = PacketNumberSpace()
        let lostFrame = Array<Byte>(1150, repeat: 7)
        let p = SentPacket(1, 1000, true, 1180, lostFrame)
        sp.TrackSent(1, p)
        sp.largestAcked = 5
        let out = sp.RetransmitExpired(100000, 1000, 3)
        @Expect(out.size, 1)
        @Expect(out[0].size, 1150)
        @Expect(sp.sent.size, 0)
        @Expect(sp.sentBytes, 0)
        @Expect(p.payload.size, 0)
        @Expect(p.hasPayload, false)
    }

    @TestCase
    func streamFrameFitsBudgetAndPartEncodeDoesNotAlias() {
        let data = Array<Byte>(1300, { i => UInt8(i % 251) })
        let frame = EncodeStreamFramePart(100000, 1 << 30, data, 17, QuicMaxFrameBytes, true, true)
        @Expect(QuicMaxFrameBytes <= 1160, true)
        @Expect(Int64(frame.size) <= QuicMaxPacketBytes, true)
        // 短头线上包长：1 字节标志 + 20 字节 CID 上界 + 4 字节包号 + 16 字节 AEAD tag。
        @Expect(1 + 20 + 4 + Int64(frame.size) + 16 < 1280, true)

        let expected = EncodeStreamFrame(100000, 1 << 30, data[17..(17 + QuicMaxFrameBytes)], true, true)
        @Expect(Int64(expected.size), Int64(frame.size))
        for (i in 0..Int64(frame.size)) {
            @Expect(frame[i], expected[i])
        }

        // 深拷贝验证：改动源数组不得改变已编码帧的字节。
        let firstPayload = frame[frame.size - Int64(QuicMaxFrameBytes)]
        for (i in 17..(17 + QuicMaxFrameBytes)) {
            data[i] = 0
        }
        @Expect(frame[frame.size - Int64(QuicMaxFrameBytes)], firstPayload)
        @Expect(firstPayload != 0, true)
    }

    @TestCase
    func writeBackpressureIncludesInflightBound() {
        @Expect(MaxClientQueuedBytes < 8 * 1024 * 1024, true)
        @Expect(MaxClientQueuedFrames < 65536, true)
        @Expect(clientWriteBackpressured(MaxClientQueuedBytes - 1, MaxClientQueuedFrames - 1,
            MaxClientInflightBytes - 1), false)
        @Expect(clientWriteBackpressured(MaxClientQueuedBytes, 0, 0), true)
        @Expect(clientWriteBackpressured(0, MaxClientQueuedFrames, 0), true)
        @Expect(clientWriteBackpressured(0, 0, MaxClientInflightBytes), true)
    }
}
