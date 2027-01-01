package mutsumi_base.common.regex

import std.unittest.*
import std.unittest.testmacro.*
import std.time.DateTime

@Test
func testBasicSearchAndEntire(): Unit {
    @Expect(NfaRegex("b+").matches("abc"), true)
    @Expect(NfaRegex("b+").matchesEntire("abc"), false)
    @Expect(NfaRegex("b+").matchesEntire("bb"), true)
    @Expect(NfaRegex("b*").matches("xyz"), true)
    @Expect(NfaRegex("b*").matchesEntire("xyz"), false)
    @Expect(NfaRegex("b*").matchesEntire(""), true)
    @Expect(NfaRegex("").matches(""), true)
    @Expect(NfaRegex("").matches("anything"), true)
    @Expect(NfaRegex("^abc$").matches("abc"), true)
    @Expect(NfaRegex("^abc$").matches("xabcy"), false)
    @Expect(NfaRegex("\\Aabc\\z").matches("abc"), true)
    @Expect(NfaRegex("\\Aabc\\z").matches("abc\n"), false)
    @Expect(NfaRegex("a$").matches("a\n"), true)
    @Expect(NfaRegex("\\d+$").matches("abc123"), true)
    @Expect(NfaRegex("\\d+$").matchesEntire("123"), true)
    @Expect(NfaRegex("\\d+$").matchesEntire("a123"), false)
}

@Test
func testClashDomainRegexAndProcess(): Unit {
    let re = NfaRegex("^.*\\.google\\.com$", ignoreCase: true)
    @Expect(re.matches("www.google.com"), true)
    @Expect(re.matches("a.b.google.com"), true)
    @Expect(re.matches("WWW.GOOGLE.COM"), true)
    @Expect(re.matches("google.com"), false)
    @Expect(re.matches("evilgoogle.com"), false)
    @Expect(re.matches("www.google.com.evil.org"), false)

    let alt = NfaRegex("(?i)^.*\\.(baidu|google)\\.(com|cn)$")
    @Expect(alt.matches("m.baidu.com"), true)
    @Expect(alt.matches("m.baidu.cn"), true)
    @Expect(alt.matches("www.google.com"), true)
    @Expect(alt.matches("www.google.org"), false)

    let procRe = NfaRegex("(?i)^.*(chrome|firefox|Telegram).*$")
    @Expect(procRe.matches("/usr/lib/chrome/chrome"), true)
    @Expect(procRe.matches("/opt/Telegram/Telegram"), true)
    @Expect(procRe.matches("/usr/bin/curl"), false)

    let anchorDomain = NfaRegex("^(www\\.)?example\\.(com|net)$")
    @Expect(anchorDomain.matches("example.com"), true)
    @Expect(anchorDomain.matches("www.example.net"), true)
    @Expect(anchorDomain.matches("sub.example.com"), false)

    let hyphen = NfaRegex("my-[a-z]+\\.exe$", ignoreCase: true)
    @Expect(hyphen.matches("My-Tool.exe"), true)
    @Expect(hyphen.matches("mytool.exe"), false)
}

@Test
func testClassesEscapesAndQuantifiers(): Unit {
    let digits = NfaRegex("^[0-9a-fA-F]{2,4}$")
    @Expect(digits.matches("a1"), true)
    @Expect(digits.matches("12345"), false)
    @Expect(digits.matches("0g"), false)
    @Expect(digits.matches("f"), false)

    let neg = NfaRegex("[^abc]+")
    @Expect(neg.matchesEntire("xyz"), true)
    @Expect(neg.matchesEntire("ab"), false)
    @Expect(neg.matches("zzczz"), true)

    let posix = NfaRegex("^[[:digit:]]+$")
    @Expect(posix.matches("12345"), true)
    @Expect(posix.matches("12a"), false)
    let posixNeg = NfaRegex("[[:^alpha:]]+")
    @Expect(posixNeg.matchesEntire("123 "), true)
    @Expect(posixNeg.matchesEntire("a1"), false)

    let esc = NfaRegex("^[\\d\\w\\s]+$")
    @Expect(esc.matchesEntire("12 a"), true)
    @Expect(esc.matchesEntire("!"), false)

    @Expect(NfaRegex("\\D+").matchesEntire("abc!"), true)
    @Expect(NfaRegex("\\W+").matchesEntire("!!!"), true)
    @Expect(NfaRegex("\\S+").matchesEntire("abc"), true)
    @Expect(NfaRegex("\\S+").matchesEntire("a b"), false)

    @Expect(NfaRegex("a{2}b{0,2}c?").matchesEntire("aab"), true)
    @Expect(NfaRegex("a{2}b{0,2}c?").matchesEntire("aa"), true)
    @Expect(NfaRegex("a{2}b{0,2}c?").matchesEntire("aaaa"), false)
    @Expect(NfaRegex("a{0}b").matchesEntire("b"), true)

    @Expect(NfaRegex("\\x41\\u0042\\x{43}").matchesEntire("ABC"), true)
    @Expect(NfaRegex("\\t\\n").matchesEntire("\t\n"), true)
    @Expect(NfaRegex("\\.\\*\\+\\?\\(\\)\\[\\]\\{\\}\\^\\$\\|\\-\\\\").matchesEntire(".*+?()[]{}^$|-\\"), true)
}

@Test
func testGroupsAlternationAndFindAll(): Unit {
    let re = NfaRegex("(a+)(b*)")
    let ms = re.findAll("aaab aaabbb")
    @Expect(ms.size, 2)
    @Expect(ms[0].matchString(0), "aaab")
    @Expect(ms[0].matchString(1), "aaa")
    @Expect(ms[0].matchString(2), "b")
    @Expect(ms[1].matchString(0), "aaabbb")
    @Expect(ms[1].matchString(1), "aaa")
    @Expect(ms[1].matchString(2), "bbb")

    let nonCap = NfaRegex("(?:ab|cd)+")
    let ms2 = nonCap.findAll("abcd")
    @Expect(ms2.size, 1)
    @Expect(ms2[0].groupCount(), 0)
    @Expect(ms2[0].matchString(0), "abcd")

    let nameRe = NfaRegex("^(us|hk)-(node)-(\\d+)$")
    let m = nameRe.findAll("hk-node-42")
    @Expect(m.size, 1)
    @Expect(m[0].matchString(1), "hk")
    @Expect(m[0].matchString(2), "node")
    @Expect(m[0].matchString(3), "42")
    let pos = m[0].matchPosition(0)
    @Expect(pos.start, 0)
    @Expect(pos.end, 10)

    let inner = NfaRegex("^(?:hk|us)-(node)-(\\d+)$")
    let mi = inner.findAll("us-node-7")[0]
    @Expect(mi.groupCount(), 2)
    @Expect(mi.matchString(1), "node")
    @Expect(mi.matchString(2), "7")

    let replRe = NfaRegex("(a)(b)?")
    let rm = replRe.findAll("a")
    @Expect(rm[0].groupCount(), 2)
    @Expect(rm[0].matchString(1), "a")
    @Expect(rm[0].matchString(2), "")

    let bnd = NfaRegex("b")
    let ub = bnd.findAll("éabéab")
    @Expect(ub.size, 2)
    @Expect(ub[0].matchPosition(0).start, 3)
    @Expect(ub[0].matchPosition(0).end, 4)
    @Expect(ub[1].matchPosition(0).start, 7)
    @Expect(ub[1].matchPosition(0).end, 8)
}

@Test
func testIgnoreCaseAndWordBoundaryAndDot(): Unit {
    let scoped = NfaRegex("(?i:abc)def")
    @Expect(scoped.matchesEntire("ABCDEF"), false)
    @Expect(scoped.matchesEntire("ABCdef"), true)
    @Expect(scoped.matchesEntire("abcdef"), true)

    let mid = NfaRegex("abc(?i)def")
    @Expect(mid.matchesEntire("abcdef"), true)
    @Expect(mid.matchesEntire("ABCDEF"), false)
    @Expect(mid.matchesEntire("abcDEF"), true)

    let off = NfaRegex("(?i)abc(?-i)def")
    @Expect(off.matchesEntire("ABCDEF"), false)
    @Expect(off.matchesEntire("abcdef"), true)

    @Expect(NfaRegex("(?i)^[^a]+$").matchesEntire("Z"), true)
    @Expect(NfaRegex("(?i)^[^a]+$").matchesEntire("A"), false)
    @Expect(NfaRegex("(?i)^[^a]+$").matchesEntire("B"), true)

    let dot = NfaRegex("^a.b$")
    @Expect(dot.matchesEntire("axb"), true)
    @Expect(dot.matchesEntire("a\nb"), false)

    let wb = NfaRegex("\\bword\\b")
    @Expect(wb.matches("a word here"), true)
    @Expect(wb.matches("swordfish"), false)
    @Expect(NfaRegex("cat|dog").matchesEntire("dog"), true)
    @Expect(NfaRegex("a|ab").findAll("ab")[0].matchString(0), "a")
}

@Test
func testInvalidPatternsAndCaps(): Unit {
    let bad = [
        "(", ")", "a)", "[abc", "[]", "[z-a]", "a{3,2}", "*a", "+a", "?a",
        "a**", "a++", "a*+", "a{1001}", "a{10000}", "\\", "(?=a)", "(?!a)",
        "(?<=a)", "(?P<x>a)", "\\1", "(a)\\1", "\\q", "\\xZZ", "\\uZZZZ", "a)", "(?z)", "*",
        "[a-\\d]", "a{1,2", "a{2,1}"
    ]
    for (pat in bad) {
        var threw = false
        try {
            let _ = NfaRegex(pat)
        } catch (_: Exception) {
            threw = true
        }
        @Expect(threw, true)
    }

    var longPat = StringBuilder()
    for (_ in 0..MAX_PATTERN_RUNES + 1) {
        longPat.append("a")
    }
    var threwLong = false
    try {
        let _ = NfaRegex(longPat.toString())
    } catch (_: Exception) {
        threwLong = true
    }
    @Expect(threwLong, true)

    var threwState = false
    try {
        let _ = NfaRegex("(?:abcdefghijklmno){1000}(?:abcdefghijklmno){1000}(?:abcdefghijklmno){1000}(?:abcdefghijklmno){1000}")
    } catch (_: Exception) {
        threwState = true
    }
    @Expect(threwState, true)
}

@Test
func testReDoSLinearTimeBound(): Unit {
    var sb = StringBuilder()
    for (_ in 0..20000) {
        sb.append("a")
    }
    let payload = sb.toString()
    let patterns = ["(a+)+b", "(a*)*b", "(a|aa)+b"]
    for (pat in patterns) {
        let re = NfaRegex(pat)
        let t0 = DateTime.now()
        let hit = re.matchesEntire(payload)
        let costMs = (DateTime.now() - t0).toMilliseconds()
        @Expect(hit, false)
        @Expect(costMs < 1000)
    }
}
