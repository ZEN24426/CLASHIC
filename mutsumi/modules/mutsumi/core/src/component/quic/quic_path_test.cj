package mutsumi_core.component.quic

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

@Test
class QuicPathValidationTests {
    // PATH_CHALLENGE / PATH_RESPONSE 的 Data 是定长 8 字节：多读一个 varint 会把
    // 对端 token 与其后的所有帧整体错位。
    @TestCase
    func pathTokenFramesRoundTripAndStayFixedLength() {
        let token = quicTestFromHex("0001020304050607")
        let ch = EncodePathChallengeFrame(token)
        @Assert(ch.size == 9)
        @Assert(Int64(ch[0]) == FramePathChallenge)
        let (fs, err) = DecodeFrames(ch)
        @Assert(err.isNone() && fs.size == 1)
        @Assert(fs[0].kind == FramePathChallenge)
        @Assert(quicTestToHex(fs[0].token) == "0001020304050607")

        let rsp = EncodePathResponseFrame(token)
        @Assert(rsp.size == 9)
        let (fs2, err2) = DecodeFrames(rsp)
        @Assert(err2.isNone() && fs2.size == 1)
        @Assert(fs2[0].kind == FramePathResponse)
        @Assert(quicTestToHex(fs2[0].token) == "0001020304050607")

        // 短 token 补零到 8 字节，不许出现变长编码。
        let shortTok = EncodePathTokenFrame(FramePathResponse, quicTestFromHex("0102"))
        @Assert(shortTok.size == 9)
        let (fs3, err3) = DecodeFrames(shortTok)
        @Assert(err3.isNone() && fs3.size == 1)
        @Assert(quicTestToHex(fs3[0].token) == "0102000000000000")

        // 截断必须报错，而不是把后面的字节当成 token。
        let (_, errTrunc) = DecodeFrames(ch[0..4])
        @Assert(errTrunc.isSome())

        // token 之后的帧不能被错位：challenge + ping + retire 连续解码必须各归其位。
        let joined = ArrayList<Byte>()
        joined.add(all: ch)
        joined.add(all: EncodeEmptyFrame(FramePing))
        joined.add(all: EncodeVarintFrame(FrameRetireConnectionId, UInt64(0x1234)))
        let (fs4, err4) = DecodeFrames(joined.toArray())
        @Assert(err4.isNone() && fs4.size == 3)
        @Assert(fs4[0].kind == FramePathChallenge)
        @Assert(quicTestToHex(fs4[0].token) == "0001020304050607")
        @Assert(fs4[1].kind == FramePing)
        @Assert(fs4[2].kind == FrameRetireConnectionId)
        @Assert(fs4[2].maxValue == 0x1234)
    }

    // 只有「正在等待、长度恰为 8、逐字节相同」的应答才算验证通过。
    @TestCase
    func validatorMatchesOnlyItsOwnToken() {
        let v = PathValidator()
        @Assert(!v.pending && !v.validated)
        let tok = v.Begin(0x0102030405060708)
        @Assert(tok.size == PathValidator.TokenSize)
        @Assert(v.pending && !v.validated)

        @Assert(!v.OnResponse(Array<Byte>(8, repeat: 0)))
        @Assert(!v.OnResponse(tok[0..7]))
        @Assert(!v.OnResponse(Array<Byte>(0, repeat: 0)))
        @Assert(v.pending && !v.validated)

        @Assert(v.OnResponse(tok))
        @Assert(!v.pending && v.validated)
        // 重复应答不再改状态。
        @Assert(!v.OnResponse(tok))
        @Assert(!v.pending && v.validated)
    }

    // 换路径必须换 token：旧路径的应答不能验证新路径。
    @TestCase
    func validatorResetsOnPathChange() {
        let v = PathValidator()
        let t1 = v.Begin(1)
        @Assert(v.OnResponse(t1))
        @Assert(v.validated)

        let t2 = v.Begin(2)
        @Assert(v.pending && !v.validated)
        @Assert(!v.OnResponse(t1))
        @Assert(v.pending && !v.validated)
        @Assert(v.OnResponse(t2))
        @Assert(v.validated)
    }

    // 端到端走一遍帧：challenge 编码 → 解码 → response 编码 → 解码 → 验证通过。
    @TestCase
    func challengeResponseRoundTripValidatesPath() {
        let v = PathValidator()
        let tok = v.Begin(0x1122334455667788)
        let (fs, err) = DecodeFrames(EncodePathChallengeFrame(tok))
        @Assert(err.isNone() && fs.size == 1 && fs[0].kind == FramePathChallenge)
        let (fs2, err2) = DecodeFrames(EncodePathResponseFrame(fs[0].token))
        @Assert(err2.isNone() && fs2.size == 1 && fs2[0].kind == FramePathResponse)
        @Assert(v.OnResponse(fs2[0].token))
        @Assert(v.validated)
    }

    // 没有完成握手就没有 1-RTT 密钥，换本地 socket 必须被拒而不是把连接搞成半残。
    @TestCase
    func migrateBeforeHandshakeIsRefused() {
        let c = QuicClient(QuicClientOptions())
        @Assert(!c.MigrateLocalSocket())
        @Assert(!c.IsPathValidated())
        @Assert(c.LocalPort() == UInt16(0))
    }
}
