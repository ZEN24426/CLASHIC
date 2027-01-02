package mutsumi_core.component.quic

import std.net.{IPAddress, IPSocketAddress}
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.pool.{SmallSlabPool, LargeSlabPool, CopyRawToArray}

@When[os == "Linux" && (env == "gnu" || env == "android")]
func quicBatchPayload(seq: Int64, size: Int64): Array<Byte> {
    let out = Array<Byte>(size, repeat: 0)
    var k: Int64 = 0
    while (k < 8 && k < size) {
        out[k] = UInt8((seq >> (8 * k)) & 0xff)
        k += 1
    }
    while (k < size) {
        out[k] = UInt8((seq * 7 + k) & 0xff)
        k += 1
    }
    return out
}

// 批量收发判据：顺序、载荷逐字节、包数三者同时成立；GSO 关掉后同一判据必须仍然成立。
@When[os == "Linux" && (env == "gnu" || env == "android")]
@Test
class QuicUdpBatchTests {
    private func recvAndVerify(b: PosixUdp, expect: Array<Array<Byte>>, stride: Int64): Unit {
        let count = Int64(expect.size)
        let slab = LargeSlabPool.Borrow()
        try {
            let lens = Array<Int64>(count, repeat: 0)
            var got: Int64 = 0
            var rounds: Int64 = 0
            while (got < count && rounds < 8) {
                let k = b.ReceiveBatchRaw(slab.ptr, stride, count, lens, 1000)
                if (k <= 0) {
                    break
                }
                var j: Int64 = 0
                while (j < k) {
                    let want = expect[got + j]
                    @Assert(lens[j] == Int64(want.size))
                    let buf = Array<Byte>(want.size, repeat: 0)
                    unsafe { CopyRawToArray(slab.ptr + j * stride, buf, 0, Int64(want.size)) }
                    @Assert(quicTestToHex(buf) == quicTestToHex(want))
                    j += 1
                }
                got += k
                rounds += 1
            }
            @Assert(got == count)
        } finally {
            LargeSlabPool.Release(slab)
        }
    }

    @TestCase
    func batchSendSixteenSameSizeRoundTripInOrder() {
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let (aOpt, aErr) = PosixUdp.Bind(IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0)))
        @Assert(aErr.isNone() && aOpt.isSome())
        let (bOpt, bErr) = PosixUdp.Bind(IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0)))
        @Assert(bErr.isNone() && bOpt.isSome())
        let a = aOpt.getOrThrow()
        let b = bOpt.getOrThrow()
        let target = IPSocketAddress(IPAddress.parse("127.0.0.1"), b.Port())

        let count: Int64 = 16
        let pkts = Array<Array<Byte>>(count, repeat: Array<Byte>(0, repeat: 0))
        var i: Int64 = 0
        while (i < count) {
            pkts[i] = quicBatchPayload(i, 1200)
            i += 1
        }
        @Assert(a.SendBatch(target, pkts, count) == count)
        @Assert(a.GsoEnabled())
        // stride < 65535 ⇒ 不开 GRO，每条按独立数据报收。
        @Assert(!b.GroEnabled())
        recvAndVerify(b, pkts, 2048)
        @Assert(!b.GroEnabled())

        a.Close()
        b.Close()
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
    }

    @TestCase
    func batchSendDegradedGsoStillLossless() {
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let (aOpt, aErr) = PosixUdp.Bind(IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0)))
        @Assert(aErr.isNone() && aOpt.isSome())
        let (bOpt, bErr) = PosixUdp.Bind(IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0)))
        @Assert(bErr.isNone() && bOpt.isSome())
        let a = aOpt.getOrThrow()
        let b = bOpt.getOrThrow()
        let target = IPSocketAddress(IPAddress.parse("127.0.0.1"), b.Port())

        a.ForceDisableGso()
        @Assert(!a.GsoEnabled())
        let count: Int64 = 16
        let pkts = Array<Array<Byte>>(count, repeat: Array<Byte>(0, repeat: 0))
        var i: Int64 = 0
        while (i < count) {
            pkts[i] = quicBatchPayload(i, 1200)
            i += 1
        }
        @Assert(a.SendBatch(target, pkts, count) == count)
        recvAndVerify(b, pkts, 2048)

        a.Close()
        b.Close()
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
    }

    @TestCase
    func batchSendMixedSizesRoundTrip() {
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let (aOpt, aErr) = PosixUdp.Bind(IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0)))
        @Assert(aErr.isNone() && aOpt.isSome())
        let (bOpt, bErr) = PosixUdp.Bind(IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0)))
        @Assert(bErr.isNone() && bOpt.isSome())
        let a = aOpt.getOrThrow()
        let b = bOpt.getOrThrow()
        let target = IPSocketAddress(IPAddress.parse("127.0.0.1"), b.Port())

        // 长度不等 ⇒ 走逐条 sendmmsg，不能合帧。
        let sizes: Array<Int64> = [1200, 800, 1400, 64, 1201, 900, 1300, 111]
        let count = Int64(sizes.size)
        let pkts = Array<Array<Byte>>(count, repeat: Array<Byte>(0, repeat: 0))
        var i: Int64 = 0
        while (i < count) {
            pkts[i] = quicBatchPayload(i, sizes[i])
            i += 1
        }
        @Assert(a.SendBatch(target, pkts, count) == count)
        recvAndVerify(b, pkts, 2048)

        a.Close()
        b.Close()
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
    }

    @TestCase
    func batchArgumentGuardsRejectWithoutSideEffects() {
        let (aOpt, aErr) = PosixUdp.Bind(IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0)))
        @Assert(aErr.isNone() && aOpt.isSome())
        let a = aOpt.getOrThrow()
        let target = IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(9))
        let one = Array<Array<Byte>>(1, repeat: quicBatchPayload(0, 64))
        @Assert(a.SendBatch(target, one, 0) == 0)
        @Assert(a.SendBatch(target, one, 2) == 0)
        let empty = Array<Array<Byte>>(1, repeat: Array<Byte>(0, repeat: 0))
        @Assert(a.SendBatch(target, empty, 1) == 0)
        let lens = Array<Int64>(4, repeat: 0)
        let slab = LargeSlabPool.Borrow()
        try {
            @Assert(a.ReceiveBatchRaw(slab.ptr, 0, 4, lens, 0) == 0)
            @Assert(a.ReceiveBatchRaw(slab.ptr, 2048, 8, lens, 0) == 0)
        } finally {
            LargeSlabPool.Release(slab)
        }
        a.Close()
    }
}
