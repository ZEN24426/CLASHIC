package mutsumi_base.common.arc

import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

@Test
class ArcExpiryAndBoundsTests {
    @TestCase
    func expiredEntryDroppedWithoutStaleMode() {
        let cache = ARC<String, String>([WithSize<String, String>(8)])
        let past = DateTime.fromUnixTimeStamp(Duration.second * (DateTime.now().toUnixTimeStamp().toSeconds() - 10))
        cache.SetWithExpire("expired.example.", "v1", past)

        let (val, exp) = cache.GetWithExpire("expired.example.")
        @Expect(val.isNone(), true)
        @Expect(exp.isNone(), true)
        @Expect(cache.Get("expired.example.").isNone(), true)
        @Expect(cache.Len(), 0)
    }

    @TestCase
    func staleModeReturnsExpiredEntryWithExpireTime() {
        let cache = ARC<String, String>([
            WithSize<String, String>(8),
            WithStale<String, String>(true),
        ])
        let pastSec = DateTime.now().toUnixTimeStamp().toSeconds() - 10
        let past = DateTime.fromUnixTimeStamp(Duration.second * pastSec)
        cache.SetWithExpire("stale.example.", "v-stale", past)

        let (val, exp) = cache.GetWithExpire("stale.example.")
        @Expect(val, Some("v-stale"))
        @Expect(exp.isSome(), true)
        @Expect(exp.getOrThrow().toUnixTimeStamp().toSeconds(), pastSec)
    }

    @TestCase
    func nonPositiveMaxSizeIsSafelyIgnored() {
        let zeroCache = ARC<String, String>([WithSize<String, String>(0)])
        zeroCache.Set("k1", "v1")
        @Expect(zeroCache.Len(), 0)
        @Expect(zeroCache.Get("k1").isNone(), true)

        let negCache = ARC<String, String>([WithSize<String, String>(-5)])
        negCache.Set("k2", "v2")
        @Expect(negCache.Len(), 0)
        @Expect(negCache.Get("k2").isNone(), true)
    }
}
