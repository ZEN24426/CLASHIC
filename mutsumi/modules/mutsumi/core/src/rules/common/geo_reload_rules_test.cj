package mutsumi_core.rules.common

import std.sync.Mutex
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.netip
import mutsumi_core.component.geodata
import mutsumi_core.component.geodata.router

private class ReloadMockImpl <: geodata.LoaderImplementation {
    private let mu: Mutex = Mutex()
    private var domainV: String = "c49v1.example.com"
    private var ipOctet: UInt8 = 1

    public func setData(domain: String, oct: UInt8): Unit {
        mu.lock()
        try {
            domainV = domain
            ipOctet = oct
        } finally {
            mu.unlock()
        }
    }

    private func snap(): (String, UInt8) {
        mu.lock()
        try {
            return (domainV, ipOctet)
        } finally {
            mu.unlock()
        }
    }

    public func LoadSiteByPath(filename: String, list: String): (Array<router.Domain>, Option<Exception>) {
        let (d, _) = snap()
        let item = router.Domain()
        item.Type = router.Domain_Full
        item.Value = d
        return ([item], None)
    }

    public func LoadSiteByBytes(b: Array<UInt8>, list: String): (Array<router.Domain>, Option<Exception>) {
        return LoadSiteByPath("", list)
    }

    public func LoadIPByPath(filename: String, country: String): (Array<router.CIDR>, Option<Exception>) {
        let (_, oct) = snap()
        let c = router.CIDR()
        c.Ip = [10, oct, 0, 0]
        c.Prefix = 16
        return ([c], None)
    }

    public func LoadIPByBytes(b: Array<UInt8>, country: String): (Array<router.CIDR>, Option<Exception>) {
        return LoadIPByPath("", country)
    }
}

@Test
class GeoRuleHotReloadGenerationTests {
    @TestCase
    func instanceCachedMatcherInvalidatesAfterClearCache() {
        let mock = ReloadMockImpl()
        geodata.RegisterGeoDataLoaderImplementationCreator("mock_rules_c49", { => mock })
        let prevLoader = geodata.LoaderName()
        let prevMode = geodata.GeodataMode()
        let gs = GEOSITE("c49rulesite", "DIRECT")
        let gi = GEOIP("c49ruleip", "DIRECT", false, true)
        try {
            geodata.SetGeodataMode(true)
            geodata.SetLoader("mock_rules_c49")
            @Expect(gs.MatchDomain("c49v1.example.com"), true)
            @Expect(gi.MatchIp(netip.MustParseAddr("10.1.3.4")), true)

            // 全局数据已换但未调 Clear*Cache：实例本地缓存保持旧值（与 mihomo 一致）。
            mock.setData("c49v2.example.com", 2)
            @Expect(gs.MatchDomain("c49v1.example.com"), true)
            @Expect(gs.MatchDomain("c49v2.example.com"), false)
            @Expect(gi.MatchIp(netip.MustParseAddr("10.2.3.4")), false)

            // 清全局缓存后，旧的规则实例也必须能看到新数据（代际失效，防热更新残留旧规则）。
            geodata.ClearGeoSiteCache()
            geodata.ClearGeoIPCache()
            @Expect(gs.MatchDomain("c49v2.example.com"), true)
            @Expect(gs.MatchDomain("c49v1.example.com"), false)
            @Expect(gi.MatchIp(netip.MustParseAddr("10.2.3.4")), true)
            @Expect(gi.MatchIp(netip.MustParseAddr("10.1.3.4")), false)
        } finally {
            geodata.SetGeodataMode(prevMode)
            geodata.SetLoader(prevLoader)
        }
    }
}
