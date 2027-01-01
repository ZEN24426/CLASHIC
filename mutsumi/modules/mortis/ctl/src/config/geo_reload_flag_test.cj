package mortis_ctl.config

import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

import mutsumi_base.common.observable
import mutsumi_core.component.geodata
import mutsumi_log.log

private func noGeoYaml(): Array<Byte> {
    return ("mixed-port: 12345\n" +
        "external-controller: \"\"\n" +
        "allow-lan: false\n" +
        "mode: rule\n" +
        "log-level: info\n" +
        "proxies: []\n" +
        "proxy-groups: []\n" +
        "rules:\n" +
        "  - DOMAIN-SUFFIX,example.com,DIRECT\n" +
        "  - MATCH,DIRECT\n").toArray()
}

private func drainGeoLoaderLogs(sub: observable.Subscription<log.Event>): Int64 {
    var count: Int64 = 0
    while (true) {
        let next = sub.Poll()
        if (next.isNone()) {
            break
        }
        let msg = next.getOrThrow().Payload
        if (msg.contains("Geodata Loader mode:") || msg.contains("Geosite Matcher implementation:")) {
            count += 1
        }
    }
    return count
}

private func parseNoGeoGeoLogCount(): (Bool, Int64) {
    let sub = log.Subscribe()
    var ok = false
    var count: Int64 = 0
    try {
        let (cfg, err) = Parse(noGeoYaml())
        ok = cfg.isSome() && err.isNone()
        count = drainGeoLoaderLogs(sub)
    } finally {
        log.UnSubscribe(sub)
    }
    return (ok, count)
}

@Test
class GeoReloadFlagTests {
    @TestCase
    func geoLogFlagReversesAcrossStickyReloadsAndRestoresOuterState() {
        let oldIp = geodata.GeoIpEnable()
        let oldSite = geodata.GeoSiteEnable()
        try {
            geodata.SetGeoEnableFlags(false, false)
            let (ok1, n1) = parseNoGeoGeoLogCount()
            @Expect(ok1, true)
            @Expect(n1, 0)

            // 模拟上一批 Geo 配置残留的粘性 true（旧实现只 store(true) 不复位 ⇒ 必打印）。
            geodata.SetGeoEnableFlags(true, true)
            let (ok2, n2) = parseNoGeoGeoLogCount()
            @Expect(ok2, true)
            @Expect(n2, 0)
            @Expect(geodata.GeoIpEnable(), true)
            @Expect(geodata.GeoSiteEnable(), true)

            geodata.SetGeoEnableFlags(false, false)
            let (ok3, n3) = parseNoGeoGeoLogCount()
            @Expect(ok3, true)
            @Expect(n3, 0)
            @Expect(geodata.GeoIpEnable(), false)
            @Expect(geodata.GeoSiteEnable(), false)
        } finally {
            geodata.SetGeoEnableFlags(oldIp, oldSite)
        }
    }

    @TestCase
    func setGeoEnableFlagsRoundTrip() {
        let oldIp = geodata.GeoIpEnable()
        let oldSite = geodata.GeoSiteEnable()
        try {
            geodata.SetGeoEnableFlags(false, false)
            @Expect(geodata.GeoIpEnable() || geodata.GeoSiteEnable(), false)
            geodata.SetGeoEnableFlags(true, true)
            @Expect(geodata.GeoIpEnable() && geodata.GeoSiteEnable(), true)
            geodata.SetGeoEnableFlags(false, false)
            @Expect(geodata.GeoIpEnable() || geodata.GeoSiteEnable(), false)
        } finally {
            geodata.SetGeoEnableFlags(oldIp, oldSite)
        }
    }
}
