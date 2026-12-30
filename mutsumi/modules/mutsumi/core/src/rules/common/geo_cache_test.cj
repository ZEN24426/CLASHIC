package mutsumi_core.rules.common

import mutsumi_base.common.netip
import mutsumi_core.component.geodata.router
import std.sync.AtomicInt64
import std.unittest.*
import std.unittest.testmacro.*

class DummyDomainMatcher <: router.DomainMatcher {
    public func ApplyDomain(domain: String): Bool {
        return domain == "hit.example.com"
    }

    public func Count(): Int64 {
        return 1
    }
}

class DummyIPMatcher <: router.IPMatcher {
    public func Match(ip: netip.Addr): Bool {
        return ip.toString() == "1.2.3.4"
    }

    public func Count(): Int64 {
        return 1
    }
}

@Test
class GeoMatcherInstanceCacheTests {
    @TestCase
    func cachedDomainAndIPMatcherAreSafeUnderConcurrency() {
        let gs = GEOSITE("cn", "DIRECT")
        gs.cachedMatcher.store(Some(CachedDomainMatcher(DummyDomainMatcher())))
        let done = AtomicInt64(0)
        for (_ in 0..4) {
            spawn {
                for (_ in 0..200) {
                    @Expect(gs.MatchDomain("hit.example.com"), true)
                    @Expect(gs.MatchDomain("miss.example.com"), false)
                }
                let _ = done.fetchAdd(1)
            }
        }
        while (done.load() < 4) {
            sleep(Duration.millisecond * 2)
        }

        let gi = GEOIP("cn", "DIRECT", false, true)
        gi.cachedIPMatcher.store(Some(CachedIPMatcher(DummyIPMatcher())))
        let (m, err) = gi.getIPMatcher()
        @Expect(err.isNone(), true)
        @Expect(m.getOrThrow().Match(netip.MustParseAddr("1.2.3.4")), true)
        @Expect(m.getOrThrow().Match(netip.MustParseAddr("8.8.8.8")), false)
    }
}
