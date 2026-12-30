package mutsumi_core.component.trie

import std.unittest.*
import std.unittest.testmacro.*

@Test
class DomainSetLazyStackTests {
    @TestCase
    func exactWildcardAndMissCasesMatchWithLazyStack() {
        let builder = DomainSetBuilder()
        @Expect(builder.Insert("exact.example.com").isNone(), true)
        @Expect(builder.Insert("+.suffix.example.org").isNone(), true)
        @Expect(builder.Insert("*.star.example.net").isNone(), true)
        let ds = builder.Build()

        @Expect(ds.Has("exact.example.com"), true)
        @Expect(ds.Has("sub.exact.example.com"), false)
        @Expect(ds.Has("suffix.example.org"), true)
        @Expect(ds.Has("a.b.suffix.example.org"), true)
        @Expect(ds.Has("star.example.net"), false)
        @Expect(ds.Has("api.star.example.net"), true)
        @Expect(ds.Has("a.b.star.example.net"), false)
        @Expect(ds.Has("miss.example.com"), false)
    }
}
