package mutsumi_core.component.quic

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

// 固定种子 xorshift64：畸形输入逐字节可复现（不依赖时间/熵源）。
// 只做移位与异或，全程无乘法/加法 ⇒ 不存在整数溢出语义歧义。
class FzPrng {
    private var state: UInt64

    init(seed: UInt64) {
        this.state = seed
    }

    func nextU64(): UInt64 {
        var x = state
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        state = x
        return x
    }

    func nextByte(): Byte {
        return UInt8(nextU64() & UInt64(0xFF))
    }

    func below(n: Int64): Int64 {
        if (n <= 0) {
            return 0
        }
        return Int64(nextU64() % UInt64(n))
    }
}

func fzB(vals: Array<Int64>): Array<Byte> {
    let out = ArrayList<Byte>()
    for (v in vals) {
        out.add(UInt8(v))
    }
    return out.toArray()
}

func fzCat(a: Array<Byte>, b: Array<Byte>): Array<Byte> {
    let out = ArrayList<Byte>()
    var i: Int64 = 0
    while (i < a.size) {
        out.add(a[i])
        i += 1
    }
    i = 0
    while (i < b.size) {
        out.add(b[i])
        i += 1
    }
    return out.toArray()
}

// 8 字节 varint 的最大值 2^62-1：任何"按对端长度分配"的路径都会被它引爆。
func fzMaxVarint(): Array<Byte> {
    return fzB([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
}

func fzCorpus(): Array<Array<Byte>> {
    let maxV = fzMaxVarint()
    let out = ArrayList<Array<Byte>>()
    out.add(Array<Byte>(0, repeat: 0)) // 空包
    out.add(fzB([0xC0])) // 截断 varint：8B 前缀只给 1B
    out.add(fzB([0x40])) // 截断 2B varint
    out.add(fzB([0x80])) // 截断 4B varint
    out.add(fzCat(fzB([0x06, 0x00]), maxV)) // CRYPTO len = 2^62-1（OOM 炸弹）
    out.add(fzCat(fzB([0x0A, 0x00]), maxV)) // STREAM(+LEN) len = 2^62-1
    out.add(fzCat(fzB([0x31]), maxV)) // DATAGRAM_LEN len = 2^62-1
    out.add(fzCat(fzB([0x07]), maxV)) // NEW_TOKEN len = 2^62-1
    out.add(fzCat(fzB([0x02, 0x3F, 0x00]), fzCat(maxV, fzB([0x00])))) // ACK rangeCount = 2^62-1
    out.add(fzB([0x1D, 0x00, 0x04, 0xC0, 0x80, 0xFF, 0xFE])) // app close：非法 UTF-8 reason
    out.add(fzB([0x1C, 0x00, 0x00, 0x03, 0xED, 0xA0, 0x80])) // 带 frame type：非法 UTF-8 reason
    out.add(fzB([0x18, 0x00, 0x00, 0x00])) // NEW_CONNECTION_ID cidLen = 0
    out.add(fzB([0x18, 0x00, 0x00, 0x15])) // cidLen = 21（超 RFC 上限 20）
    out.add(fzB([0x18, 0x00, 0x00, 0xFF])) // cidLen = 255
    out.add(fzB([0x1A, 0x01, 0x02, 0x03])) // PATH_CHALLENGE 定长 8B 被截断
    out.add(Array<Byte>(1024, repeat: 0)) // PADDING 风暴
    return out.toArray()
}

// 解码器契约：畸形输入只允许返回 Option<Exception>，抛异常即违约。
func fzDecodeOk(payload: Array<Byte>): Bool {
    try {
        let _ = DecodeFrames(payload)
        return true
    } catch (_: Exception) {
        return false
    }
}

func fzTryParseOk(payload: Array<Byte>): Bool {
    try {
        let ids = Array<Int64>(8, repeat: 0)
        let offsets = Array<Int64>(8, repeat: 0)
        let dataOffs = Array<Int64>(8, repeat: 0)
        let lens = Array<Int64>(8, repeat: 0)
        let fins = Array<Bool>(8, repeat: false)
        let tmp = Array<Int64>(2, repeat: 0)
        let _ = TryParseStreamFrames(payload, payload.size, ids, offsets, dataOffs, lens, fins, tmp)
        return true
    } catch (_: Exception) {
        return false
    }
}

// 零超额分配：任何字段都不可能比整包还长。
func fzFramesBounded(frames: ArrayList<QuicFrame>, payloadSize: Int64): Bool {
    for (f in frames) {
        if (f.data.size > payloadSize || f.token.size > payloadSize) {
            return false
        }
        if (f.connectionId.size > 20 || f.statelessResetToken.size > 16) {
            return false
        }
        if (f.ackRanges.size > payloadSize) {
            return false
        }
    }
    return true
}

func fzIsValidUtf8(s: String): Bool {
    try {
        let _ = String.fromUtf8(s.toArray())
        return true
    } catch (_: Exception) {
        return false
    }
}

func fzMutate(p: FzPrng, src: Array<Byte>): Array<Byte> {
    if (src.size == 0) {
        return fzB([p.below(256)])
    }
    let n = src.size
    let mode = p.below(4)
    var out = Array<Byte>(n, { i => src[i] })
    if (mode == 0) {
        let keep = p.below(n + 1)
        out = Array<Byte>(keep, { i => src[i] })
    } else if (mode == 1) {
        out[p.below(n)] = p.nextByte()
    } else if (mode == 2) {
        let tmp = ArrayList<Byte>()
        var i: Int64 = 0
        while (i < n) {
            tmp.add(src[i])
            i += 1
        }
        let extra = 1 + p.below(8)
        i = 0
        while (i < extra) {
            tmp.add(p.nextByte())
            i += 1
        }
        out = tmp.toArray()
    } else {
        var k: Int64 = 0
        while (k < 4) {
            out[p.below(n)] = p.nextByte()
            k += 1
        }
    }
    return out
}

// 同一 seed 必须产出逐字节相同的畸形序列（确定性回归的锚）。
func fzCorpusDigest(seed: UInt64, rounds: Int64): Int64 {
    let prng = FzPrng(seed)
    let corpus = fzCorpus()
    var acc: Int64 = 1
    var r: Int64 = 0
    while (r < rounds) {
        let payload = fzMutate(prng, corpus[prng.below(corpus.size)])
        acc = (acc * 31 + payload.size) & 0x7FFFFFFF
        var i: Int64 = 0
        while (i < payload.size) {
            acc = (acc * 131 + Int64(payload[i])) & 0x7FFFFFFF
            i += 1
        }
        r += 1
    }
    return acc
}

@Test
class QuicFramesFuzzTests {
    @TestCase
    func handCraftedAdversarialPayloadsNeverThrowOrOverAllocate() {
        let corpus = fzCorpus()
        @Assert(corpus.size == 16)
        for (payload in corpus) {
            @Assert(fzDecodeOk(payload))
            @Assert(fzTryParseOk(payload))
            let (frames, _) = DecodeFrames(payload)
            @Assert(fzFramesBounded(frames, payload.size))
        }

        // 空包：零帧零错
        let (ef, eerr) = DecodeFrames(Array<Byte>(0, repeat: 0))
        @Assert(ef.size == 0 && eerr.isNone())

        // 2^62-1 长度：只报错、不分配、不产出帧
        let (cf, cerr) = DecodeFrames(fzCat(fzB([0x06, 0x00]), fzMaxVarint()))
        @Assert(cerr.isSome() && cf.size == 0)
        let (sf, serr) = DecodeFrames(fzCat(fzB([0x0A, 0x00]), fzMaxVarint()))
        @Assert(serr.isSome() && sf.size == 0)
        let (df, derr) = DecodeFrames(fzCat(fzB([0x31]), fzMaxVarint()))
        @Assert(derr.isSome() && df.size == 0)
        let (tf, terr) = DecodeFrames(fzCat(fzB([0x07]), fzMaxVarint()))
        @Assert(terr.isSome() && tf.size == 0)

        // ACK rangeCount = 2^62-1：每轮至少吃 2 字节，区间数被包长钉死
        let ackBomb = fzCat(fzB([0x02, 0x3F, 0x00]), fzCat(fzMaxVarint(), fzB([0x00])))
        let (af, aerr) = DecodeFrames(ackBomb)
        @Assert(aerr.isSome() && af.size == 0)
    }

    @TestCase
    func connectionCloseReasonIsTolerantOfInvalidUtf8() {
        // 违规 UTF-8 reason：不得抛异常，且落地的字符串必须是合法 UTF-8
        let bad = DecodeFrames(fzB([0x1D, 0x00, 0x04, 0xC0, 0x80, 0xFF, 0xFE]))
        @Assert(bad[1].isNone())
        @Assert(bad[0].size == 1)
        @Assert(bad[0][0].kind == FrameConnectionCloseApp)
        @Assert(bad[0][0].reason.size > 0)
        @Assert(fzIsValidUtf8(bad[0][0].reason))

        let bad2 = DecodeFrames(fzB([0x1C, 0x00, 0x00, 0x03, 0xED, 0xA0, 0x80]))
        @Assert(bad2[1].isNone())
        @Assert(bad2[0].size == 1)
        @Assert(fzIsValidUtf8(bad2[0][0].reason))

        // 合法 UTF-8 reason：逐字节不变（脱敏/容错不得污染健康输入）
        let want = String.fromUtf8(fzB([0x68, 0xC3, 0xA9, 0x6C, 0x6C, 0x6F]))
        let good = DecodeFrames(fzB([0x1D, 0x00, 0x06, 0x68, 0xC3, 0xA9, 0x6C, 0x6C, 0x6F]))
        @Assert(good[1].isNone())
        @Assert(good[0].size == 1)
        @Assert(good[0][0].reason == want)
    }

    @TestCase
    func truncatedVarintNeverReadsOutOfBounds() {
        let heads: Array<Int64> = [0x00, 0x40, 0x80, 0xC0]
        for (head in heads) {
            let need: Int64 = 1 << (head >> 6)
            for (n in 0..9) {
                let buf = fzCat(fzB([head]), Array<Byte>(n, repeat: 0xFF))
                let enough = buf.size >= need
                @Assert(ReadVarint(buf, 0).isSome() == enough)
                let out = Array<Int64>(2, repeat: 0)
                @Assert(ReadVarintInto(buf, 0, out) == enough)
                @Assert(ReadVarint(buf, buf.size).isNone())
                @Assert(ReadVarint(buf, -1).isNone())
                @Assert(!ReadVarintInto(buf, buf.size, out))
            }
        }
    }

    @TestCase
    func seededMutationIsDeterministicAndCrashFree() {
        let seed = UInt64(0xC60F0225)
        @Assert(fzCorpusDigest(seed, 256) == fzCorpusDigest(seed, 256))

        let prng = FzPrng(seed)
        let corpus = fzCorpus()
        var rounds: Int64 = 0
        while (rounds < 600) {
            let payload = fzMutate(prng, corpus[prng.below(corpus.size)])
            @Assert(fzDecodeOk(payload))
            @Assert(fzTryParseOk(payload))
            let (frames, _) = DecodeFrames(payload)
            @Assert(fzFramesBounded(frames, payload.size))
            rounds += 1
        }
    }
}
