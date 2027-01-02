package mutsumi_core.component.sniffer

import mutsumi_contract.constant.sniffer.SniffResult
import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

// ── 构造器：与 sniffer_sni_test.cj 同包，复用其 buildRawClientHello / wrapTlsRecord ──

func sfzB(vals: Array<Int64>): Array<Byte> {
    let out = ArrayList<Byte>()
    for (v in vals) {
        out.add(UInt8(v))
    }
    return out.toArray()
}

func sfzCat(a: Array<Byte>, b: Array<Byte>): Array<Byte> {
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

func sfzCopy(a: Array<Byte>): Array<Byte> {
    return Array<Byte>(a.size, { i => a[i] })
}

// 逐条 record 手工拼包：头部声明 len，载荷只给 avail 字节（avail < len 即"对端报大长度"）。
func sfzRecord(payload: Array<Byte>, declaredLen: Int64): Array<Byte> {
    let hdr = ArrayList<Byte>()
    hdr.add(UInt8(0x16))
    hdr.add(UInt8(3))
    hdr.add(UInt8(1))
    hdr.add(UInt8((declaredLen >> 8) & 0xFF))
    hdr.add(UInt8(declaredLen & 0xFF))
    var i: Int64 = 0
    while (i < payload.size) {
        hdr.add(payload[i])
        i += 1
    }
    return hdr.toArray()
}

func sfzNoThrow(payload: Array<Byte>): Bool {
    try {
        let _ = SniffTLS(payload)
        return true
    } catch (_: Exception) {
        return false
    }
}

func sfzNoThrowViaSniffer(payload: Array<Byte>): Bool {
    try {
        let _ = TLSSniffer(SnifferConfig()).SniffData(payload)
        return true
    } catch (_: Exception) {
        return false
    }
}

// NeedMore(n) 的 n 必须为正且不超过"已声明的整包上界"，否则调用方会死等或越界。
func sfzNeedMoreSane(r: SniffResult, bufSize: Int64): Bool {
    match (r) {
        case SniffResult.NeedMore(n) => return n > 0 && n <= bufSize + tlsMaxPlaintext + tlsRecordHeaderLen
        case _ => return true
    }
}

func sfzIsHost(r: SniffResult): Bool {
    match (r) {
        case SniffResult.Host(_) => return true
        case _ => return false
    }
}

func sfzIsFail(r: SniffResult): Bool {
    match (r) {
        case SniffResult.Fail => return true
        case _ => return false
    }
}

func sfzIsNeedMore(r: SniffResult): Bool {
    match (r) {
        case SniffResult.NeedMore(_) => return true
        case _ => return false
    }
}

// 固定种子 xorshift64（只移位/异或，无乘加 ⇒ 无溢出语义歧义）。
class SfzPrng {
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

func sfzMutate(p: SfzPrng, src: Array<Byte>): Array<Byte> {
    if (src.size == 0) {
        return sfzB([p.below(256)])
    }
    let n = src.size
    let mode = p.below(3)
    var out = Array<Byte>(n, { i => src[i] })
    if (mode == 0) {
        let keep = p.below(n + 1)
        out = Array<Byte>(keep, { i => src[i] })
    } else if (mode == 1) {
        out[p.below(n)] = p.nextByte()
    } else {
        var k: Int64 = 0
        while (k < 3) {
            out[p.below(n)] = p.nextByte()
            k += 1
        }
    }
    return out
}

@Test
class SnifferFuzzTests {
    // 封堵点：第二条 record 起 chBuf 已 Some，"原地解析"那段整体被跳过，
    // recordEnd 与 b.size 的关系不再有人核 ⇒ 按 recordEnd 取值直接越界。
    @TestCase
    func multiRecordTruncatedTailNeverReadsOutOfBounds() {
        let ch = buildRawClientHello("loop.example.com".toArray())
        let cut = 23
        let head = sfzRecord(ch[0..cut], cut)
        let tailLen = ch.size - cut

        // 第二条 record 声明完整长度，实际只给 avail 字节
        for (avail in 0..tailLen) {
            let payload = sfzCat(head, sfzRecord(ch[cut..(cut + avail)], tailLen))
            let orig = sfzCopy(payload)
            @Assert(sfzNoThrow(payload))
            @Assert(sfzNoThrowViaSniffer(payload))
            let r = SniffTLS(payload)
            @Assert(sfzNeedMoreSane(r, payload.size))
            @Assert(sniBytesEq(payload, orig))
        }

        // 三条 record：前两条完整、第三条截断
        let cut2 = 40
        let three = sfzCat(
            sfzCat(sfzRecord(ch[0..cut], cut), sfzRecord(ch[cut..cut2], cut2 - cut)),
            sfzRecord(ch[cut2..(cut2 + 3)], ch.size - cut2)
        )
        @Assert(sfzNoThrow(three))
        @Assert(sfzIsNeedMore(SniffTLS(three)))

        // 完整两条 record 仍必须出域名（封堵不得伤及健康路径）
        let full = sfzCat(head, sfzRecord(ch[cut..ch.size], tailLen))
        @Assert(sfzIsHost(SniffTLS(full)))
    }

    // 封堵点：跨 record 拼装缓冲必须被 tlsMaxClientHelloSize 钉死，不能按对端声明无限增长。
    @TestCase
    func reassemblyBufferIsCappedAtMaxClientHello() {
        // 构造一个 helloSize = 64 KiB（上限）、解析需求卡在 offset 65535 的 ClientHello 前缀：
        // 前四条 record（各 16383B）只够 NeedMore(65535)，第五条把缓冲顶过 64 KiB ⇒ 必须 Fail。
        let seg: Int64 = 16383
        let body = Array<Byte>(seg, repeat: 0)
        let seg1 = Array<Byte>(seg, { i => body[i] })
        seg1[0] = UInt8(0x01) // handshake type ClientHello
        seg1[1] = UInt8(0x00)
        seg1[2] = UInt8(0xFF)
        seg1[3] = UInt8(0xFC) // bodyLen = 65532 ⇒ helloSize = 65536
        seg1[38] = UInt8(0) // sessionIDLen = 0
        seg1[39] = UInt8(0xFF)
        seg1[40] = UInt8(0xD6) // cipherSuiteLen = 65494（偶数、非 0）

        var buf = ArrayList<Byte>()
        var i: Int64 = 0
        while (i < 5) {
            let part = if (i == 0) { seg1 } else { body }
            let rec = sfzRecord(part, seg)
            var k: Int64 = 0
            while (k < rec.size) {
                buf.add(rec[k])
                k += 1
            }
            i += 1
        }
        let payload = buf.toArray()
        @Assert(payload.size == 5 * (seg + tlsRecordHeaderLen))
        @Assert(sfzNoThrow(payload))
        let r = SniffTLS(payload)
        @Assert(sfzIsFail(r))
    }

    @TestCase
    func recordAndHandshakeHeaderBoundariesFailFast() {
        // record 类型 / 版本 / 长度边界
        @Assert(sfzIsFail(SniffTLS(sfzB([0x17, 0x03, 0x01, 0x00, 0x01, 0x00]))))
        @Assert(sfzIsFail(SniffTLS(sfzB([0x16, 0x02, 0x01, 0x00, 0x01, 0x00]))))
        @Assert(sfzIsFail(SniffTLS(sfzB([0x16, 0x03, 0x01, 0x00, 0x00]))))
        @Assert(sfzIsFail(SniffTLS(sfzB([0x16, 0x03, 0x01, 0x40, 0x01, 0x01]))))
        @Assert(sfzIsNeedMore(SniffTLS(Array<Byte>(0, repeat: 0))))
        @Assert(sfzIsNeedMore(SniffTLS(sfzB([0x16, 0x03, 0x01]))))

        // handshake 类型不是 ClientHello
        @Assert(sfzIsFail(SniffTLS(sfzRecord(sfzB([0x02, 0x00, 0x00, 0x04, 1, 2, 3, 4]), 8))))
        // 24bit 握手长度超过 64 KiB 上限：立刻 Fail，不无限等包
        @Assert(sfzIsFail(SniffTLS(sfzRecord(sfzB([0x01, 0xFF, 0xFF, 0xFF]), 4))))
        // sessionIDLen > 32（handshake 偏移 38）
        let badSid = buildRawClientHello("sid.example".toArray())
        badSid[38] = UInt8(33)
        @Assert(sfzIsFail(SniffTLS(sfzRecord(badSid, badSid.size))))
        // cipherSuiteLen 为奇数（handshake 偏移 39..40）
        let badCipher = buildRawClientHello("cipher.example".toArray())
        badCipher[39] = UInt8(0x00)
        badCipher[40] = UInt8(0x03)
        @Assert(sfzIsFail(SniffTLS(sfzRecord(badCipher, badCipher.size))))
        // extensionsLength 与 helloSize 不符（handshake 偏移 45..46）
        let badExt = buildRawClientHello("ext.example".toArray())
        badExt[45] = UInt8(0xFF)
        @Assert(sfzIsFail(SniffTLS(sfzRecord(badExt, badExt.size))))
    }

    @TestCase
    func sniBytesValidationRejectsInjectionPayloads() {
        let bad: Array<Array<Byte>> = [
            Array<Byte>(0, repeat: 0), // 空
            sfzB([0x2E, 0x61, 0x62]), // 首点
            sfzB([0x61, 0x62, 0x2E]), // 尾点
            sfzB([0x61, 0x00, 0x62]), // 内嵌 NUL
            sfzB([0xFF, 0xFE, 0x41]), // 非法 UTF-8
            sfzB([0x61, 0x20, 0x62]), // 空格
            sfzB([0x61, 0x7F, 0x62]), // DEL
            Array<Byte>(254, repeat: 97) // 超 253 上限
        ]
        for (sni in bad) {
            let ch = buildRawClientHello(sni)
            @Assert(sfzIsFail(SniffTLS(sfzRecord(ch, ch.size))))
        }
        // 253 字节合法主机名仍必须通过（边界不得被误伤）
        let maxName = Array<Byte>(253, repeat: 97)
        let maxCh = buildRawClientHello(maxName)
        @Assert(sfzIsHost(SniffTLS(sfzRecord(maxCh, maxCh.size))))
    }

    @TestCase
    func everyTruncationPrefixIsSafe() {
        let rec = wrapTlsRecord(buildRawClientHello("trunc-fuzz.example.org".toArray()))
        let orig = sfzCopy(rec)
        var k: Int64 = 0
        while (k <= rec.size) {
            let part = rec[0..k]
            @Assert(sfzNoThrow(part))
            @Assert(sfzNoThrowViaSniffer(part))
            @Assert(sfzNeedMoreSane(SniffTLS(part), part.size))
            k += 1
        }
        @Assert(sniBytesEq(rec, orig))
    }

    @TestCase
    func seededMutationOverValidClientHelloIsCrashFree() {
        let prng = SfzPrng(UInt64(0xC60F0225))
        let rec = wrapTlsRecord(buildRawClientHello("mutate.example.net".toArray()))
        var rounds: Int64 = 0
        while (rounds < 800) {
            let payload = sfzMutate(prng, rec)
            @Assert(sfzNoThrow(payload))
            @Assert(sfzNeedMoreSane(SniffTLS(payload), payload.size))
            rounds += 1
        }
    }
}
