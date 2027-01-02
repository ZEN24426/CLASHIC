package mortis_ctl.config

import std.unittest.*
import std.unittest.testmacro.*

import raana_clash.yaml

// 固定种子 xorshift64：畸形 YAML 语料逐字节可复现。
class YfPrng {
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

    func below(n: Int64): Int64 {
        if (n <= 0) {
            return 0
        }
        return Int64(nextU64() % UInt64(n))
    }
}

func yfRepeat(s: String, n: Int64): String {
    let sb = StringBuilder()
    var i: Int64 = 0
    while (i < n) {
        sb.append(s)
        i += 1
    }
    return sb.toString()
}

// 返回 (是否抛出 IllegalArgumentException, 异常消息)
func yfUnmarshalCatch(text: String): (Bool, String) {
    try {
        let _ = yaml.Unmarshal(text)
        return (false, "")
    } catch (e: IllegalArgumentException) {
        return (true, e.message)
    } catch (e: Exception) {
        return (false, e.message)
    }
}

func yfSafeParse(text: String): Bool {
    try {
        let _ = yaml.Unmarshal(text)
    } catch (_: Exception) {
        ()
    }
    try {
        let _ = yaml.UnmarshalOrdered(text)
    } catch (_: Exception) {
        ()
    }
    try {
        let _ = yaml.UnmarshalMap(text)
    } catch (_: Exception) {
        ()
    }
    return true
}

func yfIndentBlock(depth: Int64): String {
    let sb = StringBuilder()
    var i: Int64 = 0
    while (i < depth) {
        sb.append(yfRepeat(" ", i * 2))
        sb.append("a:\n")
        i += 1
    }
    sb.append(yfRepeat(" ", depth * 2))
    sb.append("1\n")
    return sb.toString()
}

func yfRandomText(prng: YfPrng, len: Int64): String {
    let alphabet = "[]{}-:,#\"'\\\t\n abc123&*!|>?"
    let a = alphabet.toArray()
    let sb = StringBuilder()
    var i: Int64 = 0
    while (i < len) {
        let idx = prng.below(a.size)
        let b = a[idx]
        sb.append(String.fromUtf8([b]))
        i += 1
    }
    return sb.toString()
}

func yfDigest(seed: UInt64, rounds: Int64): Int64 {
    let prng = YfPrng(seed)
    var acc: Int64 = 1
    var r: Int64 = 0
    while (r < rounds) {
        let text = yfRandomText(prng, prng.below(256))
        acc = (acc * 31 + text.size) & 0x7FFFFFFF
        let (threw, msg) = yfUnmarshalCatch(text)
        acc = (acc * 131 + (if (threw) { 1 } else { 0 }) + msg.size) & 0x7FFFFFFF
        r += 1
    }
    return acc
}

@Test
class YamlFuzzTests {
    @TestCase
    func deepNestingOverLimitFailsSafely(): Unit {
        let flowSeq = yfRepeat("[", 600) + "0" + yfRepeat("]", 600)
        let (threwSeq, msgSeq) = yfUnmarshalCatch(flowSeq)
        @Expect(threwSeq, true)
        @Expect(msgSeq.contains("nesting too deep"), true)

        let flowMap = yfRepeat("{a: ", 300) + "1" + yfRepeat("}", 300)
        let (threwMap, msgMap) = yfUnmarshalCatch(flowMap)
        @Expect(threwMap, true)
        @Expect(msgMap.contains("nesting too deep"), true)

        let blockSeq = yfRepeat("- ", 300) + "x"
        let (threwBlockSeq, msgBlockSeq) = yfUnmarshalCatch(blockSeq)
        @Expect(threwBlockSeq, true)
        @Expect(msgBlockSeq.contains("nesting too deep"), true)

        let blockMap = yfIndentBlock(300)
        let (threwBlockMap, msgBlockMap) = yfUnmarshalCatch(blockMap)
        @Expect(threwBlockMap, true)
        @Expect(msgBlockMap.contains("nesting too deep"), true)

        // 远低于上限的嵌套仍应正常解析，证明闸门不是恒红
        let okDepth = yfRepeat("[", 32) + "1" + yfRepeat("]", 32)
        let (threwOk, _) = yfUnmarshalCatch(okDepth)
        @Expect(threwOk, false)
    }

    @TestCase
    func oversizedKeysAndValuesDoNotCrash(): Unit {
        let hugeKey = yfRepeat("k", 65536)
        let mKey = yaml.UnmarshalMap(hugeKey + ": v\n")
        @Expect(mKey.size, 1)
        @Expect(mKey.contains(hugeKey), true)

        let hugeVal = yfRepeat("v", 65536)
        let mVal = yaml.UnmarshalMap("k: " + hugeVal + "\n")
        @Expect(mVal.size, 1)
        let got = mVal.get("k")
        if (let Some(v) <- got) {
            @Expect(v is String, true)
            if (v is String) {
                @Expect((v as String).getOrThrow() == hugeVal, true)
            }
        } else {
            @Expect(false, true)
        }

        let longLine = yfRepeat("a", 32768) + ":" + yfRepeat("b", 32768) + "\n"
        @Expect(yfSafeParse(longLine), true)
    }

    @TestCase
    func malformedIndentationAndSyntaxNeverCrash(): Unit {
        let (threwTab, msgTab) = yfUnmarshalCatch("a:\n\tb: 1\n")
        @Expect(threwTab, true)
        @Expect(msgTab.contains("tab character"), true)

        let bad: Array<String> = [
            "",
            "\n\n\n",
            "a:\n  b: 1\n c: 2\n",
            "a:\n    b: 1\n  c: 2\n",
            "- a\n - b\n",
            "a: [1, 2\n",
            "a: {b: 1\n",
            "a: \"unterminated\n",
            "a: 'unterminated\n",
            "a: &a *a\n",
            "a: *missing\n",
            ":\n",
            "- \n- - - -\n",
            yfRepeat(" ", 4096) + "a: 1\n",
            "a: " + yfRepeat("{", 250) + "1" + yfRepeat("}", 250) + "\n",
            "a: |\n" + yfRepeat("  text\n", 200),
            "a: >\n" + yfRepeat("  folded\n", 200),
            "!!str\n",
            "%YAML 1.2\n---\na: 1\n...\n",
            "\"\\uD800\"\n",
            "a: [\n" + yfRepeat("  1,\n", 200) + "]\n",
        ]
        for (s in bad) {
            @Assert(yfSafeParse(s))
        }
    }

    @TestCase
    func seededRandomDocumentIsDeterministicAndCrashFree(): Unit {
        let seed = UInt64(0xC60F0227)
        @Expect(yfDigest(seed, 24), yfDigest(seed, 24))

        let prng = YfPrng(seed)
        var rounds: Int64 = 0
        while (rounds < 400) {
            let text = yfRandomText(prng, prng.below(256))
            @Assert(yfSafeParse(text))
            rounds += 1
        }
    }
}
