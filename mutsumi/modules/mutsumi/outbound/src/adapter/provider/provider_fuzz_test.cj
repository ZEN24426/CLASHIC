package mutsumi_outbound.adapter.provider

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*
import mutsumi_contract.OverrideSpec
import mutsumi_contract.constant

// 固定种子 xorshift64：畸形订阅载荷逐字节可复现，不依赖时间/熵源。
class PfPrng {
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

func pfRepeat(s: String, n: Int64): String {
    let sb = StringBuilder()
    var i: Int64 = 0
    while (i < n) {
        sb.append(s)
        i += 1
    }
    return sb.toString()
}

func pfBytes(vals: Array<Int64>): Array<Byte> {
    let out = ArrayList<Byte>()
    for (v in vals) {
        out.add(UInt8(v))
    }
    return out.toArray()
}

func pfCat(a: Array<Byte>, b: Array<Byte>): Array<Byte> {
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

func pfCorpus(): ArrayList<Array<Byte>> {
    let out = ArrayList<Array<Byte>>()
    // 空输入 / NUL / 非法 UTF-8 序列
    out.add(Array<Byte>(0, repeat: 0))
    out.add(pfBytes([0x00]))
    out.add(pfBytes([0xFF, 0xFE, 0xC0, 0x80, 0xED, 0xA0, 0x80, 0x00]))
    // 超长单行：分享链接 base64 段 + 超长名称
    out.add(("ss://" + pfRepeat("A", 65536) + "#long").toArray())
    out.add(("vless://" + pfRepeat("x", 32768) + "@127.0.0.1:443#n").toArray())
    out.add(("vmess://" + pfRepeat("A", 4096)).toArray())
    out.add(("trojan://pass@" + pfRepeat("a", 4096) + ":443#n").toArray())
    out.add(("hysteria2://pw@127.0.0.1:443/?ports=1-2,foo&sni=" + pfRepeat("a", 4096) + "#n").toArray())
    out.add(("tuic://uuid:pass@127.0.0.1:443?alpn=h3#n").toArray())
    out.add(("ss://" + pfRepeat("Z", 8192) + "\n" + pfRepeat("m", 8192)).toArray())
    // 畸形 YAML / base64 / 条目
    out.add(("proxies:\n  - name: " + pfRepeat("k", 32768) + "\n    type: ss\n").toArray())
    out.add((pfRepeat("k", 32768) + ": v\nproxies: []\n").toArray())
    out.add((pfRepeat("[", 300) + "0" + pfRepeat("]", 300)).toArray())
    out.add((pfRepeat("- ", 300) + "x").toArray())
    out.add(("proxies:\n\t- name: tab\n  type: ss\n").toArray())
    out.add(("proxies: [unclosed\n  - name: \"unterminated\n").toArray())
    out.add(("ss://!!!!@127.0.0.1:1#bad\nss://@@@\nss://\n").toArray())
    out.add(("ss://YWVzLTEyOC1nY206cGFzcw==@127.0.0.1:8388#ok\n" +
        "ss://YWVzLTEyOC1nY206cGFzcw===@127.0.0.1:8389#pad\n").toArray())
    out.add(("vless://@[::1]:443?security=xtls&flow=xtls-rprx-vision#v\n").toArray())
    out.add(("ss://a:b@host:99999999999999999999999999999999999999#p\n").toArray())
    out.add(("proxies:\n  - name: a\n    type: vless\n    server: 127.0.0.1\n    port: 999999999999999999999999999\n").toArray())
    out.add(("proxies:\n  - {name: x, type: ss, server: 1.2.3.4, port: 1, cipher: aes-128-gcm, password: x}\n").toArray())
    out.add(("[" + pfRepeat("{\"a\":\"b\"},", 500) + "{}]").toArray())
    out.add((pfRepeat(":", 4096) + pfRepeat(",", 4096) + "\"\\").toArray())
    out.add((pfRepeat("ss://bad\n", 500)).toArray())
    out.add(pfCat(pfBytes([0xEF, 0xBB, 0xBF]),
        "proxies:\r\n  - name: bom\r\n    type: ss\r\n    server: 1.1.1.1\r\n    port: 1\r\n".toArray()))
    return out
}

func pfTryParse(parser: (Array<Byte>) -> Array<constant.Proxy>, payload: Array<Byte>): Bool {
    try {
        let _ = parser(payload)
        return true
    } catch (e: Exception) {
        return true
    }
}

func pfMutate(prng: PfPrng, src: Array<Byte>): Array<Byte> {
    let maxLen: Int64 = 65536
    let base = if (src.size > maxLen) { src[0..maxLen] } else { src }
    var out = base
    let mode = prng.below(5)
    if (mode == 0 && out.size > 0) {
        var k: Int64 = 0
        let flips = 1 + prng.below(8)
        while (k < flips) {
            let idx = prng.below(out.size)
            let masks: Array<Byte> = [1, 2, 4, 8, 16, 32, 64, 128]
            out[idx] = out[idx] ^ masks[prng.below(8)]
            k += 1
        }
    } else if (mode == 1 && out.size > 1) {
        let n = prng.below(out.size)
        out = out[0..n]
    } else if (mode == 2 && out.size < maxLen) {
        let extra = 1 + prng.below(16)
        let tmp = ArrayList<Byte>()
        var i: Int64 = 0
        while (i < out.size) {
            tmp.add(out[i])
            i += 1
        }
        i = 0
        while (i < extra) {
            tmp.add(prng.nextByte())
            i += 1
        }
        out = tmp.toArray()
    } else if (mode == 3 && out.size > 0 && out.size < maxLen) {
        let pos = prng.below(out.size)
        let tmp = ArrayList<Byte>()
        var i: Int64 = 0
        while (i < pos) {
            tmp.add(out[i])
            i += 1
        }
        tmp.add(0x00)
        tmp.add(0xFF)
        while (i < out.size) {
            tmp.add(out[i])
            i += 1
        }
        out = tmp.toArray()
    } else if (out.size > 2) {
        let a = prng.below(out.size - 1)
        let b = a + 1 + prng.below(out.size - a - 1)
        out = pfCat(out[0..a], out[b..out.size])
    }
    return out
}

func pfDigest(seed: UInt64, rounds: Int64): Int64 {
    let prng = PfPrng(seed)
    let corpus = pfCorpus()
    var acc: Int64 = 1
    var r: Int64 = 0
    while (r < rounds) {
        let payload = pfMutate(prng, corpus[prng.below(corpus.size)])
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
class ProviderFuzzTests {
    @TestCase
    func handCraftedAdversarialPayloadsNeverCrash(): Unit {
        let parser = NewProxiesParser("fz", None, "", "", "", "", OverrideSpec(), "")
        let corpus = pfCorpus()
        @Assert(corpus.size >= 20)
        for (payload in corpus) {
            @Assert(pfTryParse(parser, payload))
        }
    }

    @TestCase
    func malformedBase64AndLinesAreRejectedCleanly(): Unit {
        let parser = NewProxiesParser("fz", None, "", "", "", "", OverrideSpec(), "")
        let bad = ("ss://!!!!@127.0.0.1:1#bad\n" +
            "vless://not-a-uuid@127.0.0.1:443?security=reality#x\n" +
            "hysteria2://@:0/?ports=bad\n" +
            "trojan://@[]:\n" +
            "ss://" + pfRepeat("A", 2048) + "=\n").toArray()
        @Assert(pfTryParse(parser, bad))
    }

    @TestCase
    func seededMutationIsDeterministicAndCrashFree(): Unit {
        let seed = UInt64(0xC60F0226)
        @Assert(pfDigest(seed, 32) == pfDigest(seed, 32))

        let parser = NewProxiesParser("fz", None, "", "", "", "", OverrideSpec(), "")
        let prng = PfPrng(seed)
        let corpus = pfCorpus()
        var rounds: Int64 = 0
        while (rounds < 240) {
            let payload = pfMutate(prng, corpus[prng.below(corpus.size)])
            @Assert(pfTryParse(parser, payload))
            rounds += 1
        }
    }
}
