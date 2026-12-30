package mutsumi_core.component.geodata.router

import std.unittest.*
import std.unittest.testmacro.*

@Test
class V2rayLowerFastPathTests {
    @TestCase
    func isAllAsciiLowerAndApplyDomainHandleMixedCase() {
        @Expect(isAllAsciiLower("example.com"), true)
        @Expect(isAllAsciiLower("sub-1.a2z.org"), true)
        @Expect(isAllAsciiLower("Example.COM"), false)
        @Expect(isAllAsciiLower("a.B.com"), false)

        let d1 = Domain()
        d1.Type = Domain_Domain
        d1.Value = "example.com"
        let (matcher, err) = NewMphMatcherGroup([d1])
        @Expect(err.isNone(), true)
        @Expect(matcher.ApplyDomain("api.example.com"), true)
        @Expect(matcher.ApplyDomain("API.Example.COM"), true)
        @Expect(matcher.ApplyDomain("other.net"), false)
    }
}
