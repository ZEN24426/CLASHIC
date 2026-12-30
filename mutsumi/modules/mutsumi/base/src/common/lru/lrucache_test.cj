package mutsumi_base.common.lru

import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

@Test
class LruCacheCloneDeepCopyTests {
    @TestCase
    func cloneToDeepCopiesEntriesWithoutSharedMutation() {
        let src = LruCache<String, String>([WithSize<String, String>(16)])
        let dst = LruCache<String, String>([WithSize<String, String>(16)])
        let exp1 = DateTime.fromUnixTimeStamp(Duration.second * (DateTime.now().toUnixTimeStamp().toSeconds() + 300))
        let exp2 = DateTime.fromUnixTimeStamp(Duration.second * (DateTime.now().toUnixTimeStamp().toSeconds() + 900))

        src.SetWithExpire("a.example.", "old-value", exp1)
        src.CloneTo(dst)

        // 修改原表值和过期时间，不得污染克隆后的目标表
        src.SetWithExpire("a.example.", "new-value", exp2)
        src.SetWithExpire("b.example.", "only-in-src", exp2)

        let (srcVal, _) = src.GetWithExpire("a.example.")
        let (dstVal, dstExp) = dst.GetWithExpire("a.example.")
        @Expect(srcVal, Some("new-value"))
        @Expect(dstVal, Some("old-value"))
        @Expect(dstExp.getOrThrow().toUnixTimeStamp().toSeconds(), exp1.toUnixTimeStamp().toSeconds())
        @Expect(dst.Get("b.example.").isNone(), true)
    }
}
