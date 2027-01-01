package mutsumi_core.component.geodata

import std.sync.{Mutex, AtomicInt64}
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.netip
import mutsumi_core.component.geodata.router

class LazyMockLoaderImpl <: LoaderImplementation {
    private let mu: Mutex = Mutex()
    public let siteCalls: AtomicInt64 = AtomicInt64(0)
    public let ipCalls: AtomicInt64 = AtomicInt64(0)
    private var domainText: String = "alpha.example.com"
    private var ipOctet: UInt8 = 1

    public func setData(domain: String, octet: UInt8): Unit {
        mu.lock()
        try {
            domainText = domain
            ipOctet = octet
        } finally {
            mu.unlock()
        }
    }

    private func currentData(): (String, UInt8) {
        mu.lock()
        try {
            return (domainText, ipOctet)
        } finally {
            mu.unlock()
        }
    }

    public func LoadSiteByPath(filename: String, list: String): (Array<router.Domain>, Option<Exception>) {
        siteCalls.fetchAdd(1)
        let (d, _) = currentData()
        let item = router.Domain()
        item.Type = router.Domain_Full
        item.Value = d
        return ([item], None)
    }

    public func LoadSiteByBytes(geositeBytes: Array<UInt8>, list: String): (Array<router.Domain>, Option<Exception>) {
        return LoadSiteByPath("", list)
    }

    public func LoadIPByPath(filename: String, country: String): (Array<router.CIDR>, Option<Exception>) {
        ipCalls.fetchAdd(1)
        let (_, oct) = currentData()
        let c = router.CIDR()
        c.Ip = [10, oct, 0, 0]
        c.Prefix = 16
        return ([c], None)
    }

    public func LoadIPByBytes(geoipBytes: Array<UInt8>, country: String): (Array<router.CIDR>, Option<Exception>) {
        return LoadIPByPath("", country)
    }
}

@Test
class GeodataLazyAndCacheGenerationTests {
    @TestCase
    func loaderIsLazyAndCacheGenerationInvalidates() {
        let mock = LazyMockLoaderImpl()
        RegisterGeoDataLoaderImplementationCreator("mock_lazy_c49", { => mock })
        let prevLoader = LoaderName()
        try {
            SetLoader("mock_lazy_c49")
            @Expect(mock.siteCalls.load(), 0)
            @Expect(mock.ipCalls.load(), 0)

            let (m1, e1) = LoadGeoIPMatcher("c49mock")
            @Expect(e1.isNone(), true)
            @Expect(m1.getOrThrow().Match(netip.MustParseAddr("10.1.2.3")), true)
            @Expect(mock.ipCalls.load(), 1)
            let (_, e1b) = LoadGeoIPMatcher("c49mock")
            @Expect(e1b.isNone(), true)
            @Expect(mock.ipCalls.load(), 1)

            // 数据源已变化但未清理缓存：仍走旧缓存。
            mock.setData("beta.example.com", 2)
            let (mCached, _) = LoadGeoIPMatcher("c49mock")
            @Expect(mCached.getOrThrow().Match(netip.MustParseAddr("10.1.2.3")), true)
            @Expect(mCached.getOrThrow().Match(netip.MustParseAddr("10.2.2.3")), false)

            let gen0 = GeoIPGeneration()
            ClearGeoIPCache()
            @Expect(GeoIPGeneration(), gen0 + 1)
            let (m2, e2) = LoadGeoIPMatcher("c49mock")
            @Expect(e2.isNone(), true)
            @Expect(m2.getOrThrow().Match(netip.MustParseAddr("10.2.2.3")), true)
            @Expect(m2.getOrThrow().Match(netip.MustParseAddr("10.1.2.3")), false)
            @Expect(mock.ipCalls.load(), 2)

            // GEOSITE 侧同理：无规则命中时不读 mock，首次 Load 才读一次。
            let (sm1, se1) = LoadGeoSiteMatcher("c49mock")
            @Expect(se1.isNone(), true)
            @Expect(sm1.getOrThrow().ApplyDomain("beta.example.com"), true)
            @Expect(mock.siteCalls.load(), 1)
            ClearGeoSiteCache()
            mock.setData("gamma.example.com", 3)
            let (sm2, se2) = LoadGeoSiteMatcher("c49mock")
            @Expect(se2.isNone(), true)
            @Expect(sm2.getOrThrow().ApplyDomain("gamma.example.com"), true)
            @Expect(sm2.getOrThrow().ApplyDomain("beta.example.com"), false)
            @Expect(mock.siteCalls.load(), 2)
        } finally {
            SetLoader(prevLoader)
        }
    }
}
