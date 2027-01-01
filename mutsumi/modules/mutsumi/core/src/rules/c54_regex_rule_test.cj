package mutsumi_core.rules

import mutsumi_contract.constant
import mutsumi_core.rules.common as RC
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

@Test
class C54RegexRuleTests {
    @TestCase
    func domainRegexClashPatternsMatch(): Unit {
        let helper = constant.RuleMatchHelper(None, None, None)
        let m = constant.Metadata()

        let r1 = RC.DomainRegex("^.*\\.google\\.com$", "PROXY")
        m.Host = "www.google.com"
        @Expect(r1.Match(m, helper)[0], true)
        m.Host = "WWW.GOOGLE.COM"
        @Expect(r1.Match(m, helper)[0], true)
        m.Host = "google.com"
        @Expect(r1.Match(m, helper)[0], false)
        m.Host = "www.google.com.evil.org"
        @Expect(r1.Match(m, helper)[0], false)

        let r2 = RC.DomainRegex("(?i)^.*\\.(baidu|bing)\\.(com|cn)$", "DIRECT")
        m.Host = "m.baidu.com"
        @Expect(r2.Match(m, helper)[0], true)
        m.Host = "cn.bing.com"
        @Expect(r2.Match(m, helper)[0], true)
        m.Host = "www.example.org"
        @Expect(r2.Match(m, helper)[0], false)

        let r3 = RC.DomainRegex("^example\\.(com|net)$", "PROXY")
        m.Host = "sub.example.com"
        @Expect(r3.Match(m, helper)[0], false)
        m.Host = "example.net"
        @Expect(r3.Match(m, helper)[0], true)
        @Expect(r3.Adapter(), "PROXY")
    }

    @TestCase
    func processRegexRulesMatchNameAndPath(): Unit {
        let helper = constant.RuleMatchHelper(None, None, None)
        let m = constant.Metadata()

        let byName = RC.Process("^(chrome|firefox)$", "PROXY", constant.RuleType.ProcessNameRegex)
        m.Process = "Chrome"
        @Expect(byName.Match(m, helper)[0], true)
        m.Process = "firefox"
        @Expect(byName.Match(m, helper)[0], true)
        m.Process = "chromedriver-helper-extra"
        @Expect(byName.Match(m, helper)[0], false)
        let unanchored = RC.Process("(chrome|firefox)", "PROXY", constant.RuleType.ProcessNameRegex)
        @Expect(unanchored.Match(m, helper)[0], true)

        let byPath = RC.Process("\\.(exe|msi)$", "PROXY", constant.RuleType.ProcessPathRegex)
        m.ProcessPath = "C:\\Apps\\Player.EXE"
        @Expect(byPath.Match(m, helper)[0], true)
        m.ProcessPath = "/usr/bin/curl"
        @Expect(byPath.Match(m, helper)[0], false)
    }

    @TestCase
    func domainRegexRejectsInvalidAndSurvivesReDoS(): Unit {
        var threw = false
        try {
            let _ = RC.DomainRegex("^(unclosed$", "PROXY")
        } catch (_: IllegalArgumentException) {
            threw = true
        }
        @Expect(threw, true)

        let reDoS = RC.DomainRegex("^(a+)+b$", "PROXY")
        let sb = StringBuilder()
        for (_ in 0..20000) {
            sb.append("a")
        }
        let m = constant.Metadata()
        m.Host = sb.toString()
        let helper = constant.RuleMatchHelper(None, None, None)
        let t0 = DateTime.now()
        @Expect(reDoS.Match(m, helper)[0], false)
        let ms = (DateTime.now() - t0).toMilliseconds()
        @Expect(ms < 1000)
    }
}
