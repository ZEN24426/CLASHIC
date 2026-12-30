package mutsumi_core.rules.provider

import mutsumi_contract.constant.provider as P
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

@Test
class YamlFastParseTests {
    @TestCase
    func fastExtractHandlesCommonFormsAndFallsBackOnEscapes() {
        @Expect(fastExtractYamlListItem("  - example.com"), Some("example.com"))
        @Expect(fastExtractYamlListItem("  - 'single.example.com'"), Some("single.example.com"))
        @Expect(fastExtractYamlListItem("  - \"double.example.com\""), Some("double.example.com"))
        @Expect(fastExtractYamlListItem("  - plain.example.com # trailing comment"), Some("plain.example.com"))
        @Expect(fastExtractYamlListItem("  - 'quoted.example.com' # trailing comment"), Some("quoted.example.com"))
        @Expect(fastExtractYamlListItem("  - DOMAIN-SUFFIX,google.com,DIRECT"), Some("DOMAIN-SUFFIX,google.com,DIRECT"))
        @Expect(fastExtractYamlListItem("  - ''"), Some(""))
        @Expect(fastExtractYamlListItem("  - \"escaped\\\"quote.com\"").isNone(), true)
        @Expect(fastExtractYamlListItem("  - 'escaped''quote.com'").isNone(), true)
        @Expect(fastExtractYamlListItem("  - |").isNone(), true)
        @Expect(fastExtractYamlListItem("payload:").isNone(), true)
    }

    @TestCase
    func yamlRuleParse10000LinesIsFastAndAccurate() {
        let sb = StringBuilder()
        sb.append("payload:\n")
        sb.append("  - 'single.example.com' # comment\n")
        sb.append("  - \"double.example.com\"\n")
        sb.append("  - \"escaped-line.example.com\"\n")
        sb.append("\n")
        sb.append("  # pure comment line\n")
        for (i in 0..9997) {
            sb.append("  - +.d${i}.example.org\n")
        }
        let buf = sb.toString().toArray()
        let strategy = DomainStrategy()
        let t0 = DateTime.now().toUnixTimeStamp().toMilliseconds()
        let parsed = RulesParse(buf, strategy, P.RuleFormat.YamlRule)
        let elapsedMs = DateTime.now().toUnixTimeStamp().toMilliseconds() - t0
        println("YAML_RULE_10K_PARSE_MS=${elapsedMs} COUNT=${parsed.Count()}")

        @Expect(parsed.Count(), 10000)
        @Expect(elapsedMs < 5000, true)
    }
}
