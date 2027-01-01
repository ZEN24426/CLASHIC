package mutsumi_outbound.adapter.provider

import std.unittest.*
import std.unittest.testmacro.*

@Test
class C54RegexOverrideTests {
    @TestCase
    func regexReplaceAllExpandsGroupsAndUtf8(): Unit {
        @Expect(regexReplaceAll("^(us|hk)-(\\w+)$", "hk-premium", "$2-$1"), "premium-hk")
        @Expect(regexReplaceAll("(a)(b)?", "ab a", "<$0:$1:$2>"), "<ab:a:b> <a:a:>")
        @Expect(regexReplaceAll("节点(\\d+)", "香港节点12-日本节点34", "[$1]"), "香港[12]-日本[34]")
        @Expect(regexReplaceAll("nomatch", "plain-name", "x"), "plain-name")
        @Expect(regexReplaceAll("\\d+", "p1p22", "#"), "p#p#")
    }

    @TestCase
    func regexReplaceAllRejectsBadPattern(): Unit {
        var threw = false
        try {
            let _ = regexReplaceAll("([a-z]", "node-a", "x")
        } catch (e: IllegalArgumentException) {
            threw = true
        }
        @Expect(threw, true)
    }
}
