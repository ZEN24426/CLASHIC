package mutsumi_core.engine

import std.collection.HashSet
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.netip

@Test
class EngineInstanceIsolationTests {
    @TestCase
    func twoInstancesHaveIsolatedStateAndCloseIsIdempotent() {
        let a = EngineInstance.Create("c61-a")
        let b = EngineInstance.Create("c61-b")
        let def = EngineInstance.Default()

        // 统计账本互不串扰
        a.StatisticLedger().PushUploaded(100)
        a.StatisticLedger().PushDownloaded(200)
        b.StatisticLedger().PushUploaded(7)
        def.StatisticLedger().PushUploaded(55)
        let (defUpBefore, defDownBefore) = def.StatisticLedger().Totals()
        let (aUp, aDown) = a.StatisticLedger().Totals()
        let (bUp, bDown) = b.StatisticLedger().Totals()
        @Expect(aUp, 100)
        @Expect(aDown, 200)
        @Expect(bUp, 7)
        @Expect(bDown, 0)
        let (defUpStart, defDownStart) = def.StatisticLedger().Totals()
        @Expect(defUpStart, defUpBefore)
        @Expect(defDownStart, defDownBefore)

        // CA 代际与 PEM 池互不串扰
        let defCaGen0 = def.CaPool().Generation()
        let r1 = a.CaPool().AddPem("-----BEGIN CERTIFICATE-----\nA\n", 1024 * 1024)
        @Expect(r1.isNone(), true)
        @Expect(a.CaPool().Generation(), 1)
        @Expect(a.CaPool().Pem().contains("BEGIN CERTIFICATE"), true)
        @Expect(b.CaPool().Generation(), 0)
        @Expect(b.CaPool().Pem(), "")
        @Expect(def.CaPool().Generation(), defCaGen0)
        @Expect(def.CaPool().Pem(), "")

        // Anti-Loop 端口表与地址表互不串扰
        let ap = HashSet<UInt16>()
        ap.add(7890)
        let aa = HashSet<netip.Addr>()
        aa.add(netip.MustParseAddr("127.0.0.1"))
        a.AntiLoop().Update("mixed", ap, aa)
        let bp = HashSet<UInt16>()
        bp.add(7891)
        b.AntiLoop().Update("mixed", bp, HashSet<netip.Addr>())
        let (aActive, _) = a.AntiLoop().FindActivePortAndAddrs(7890)
        let (aWrong, _) = a.AntiLoop().FindActivePortAndAddrs(7891)
        let (bActive, _) = b.AntiLoop().FindActivePortAndAddrs(7891)
        let (bWrong, _) = b.AntiLoop().FindActivePortAndAddrs(7890)
        let (defActive, _) = def.AntiLoop().FindActivePortAndAddrs(7890)
        @Expect(defActive, false)
        @Expect(aActive, true)
        @Expect(aWrong, false)
        @Expect(bActive, true)
        @Expect(bWrong, false)
        @Expect(a.AntiLoop().ActivePorts().size, 1)
        @Expect(b.AntiLoop().ActivePorts().size, 1)

        // Geo/规则代际各实例独立递增
        @Expect(a.GeoState().GeoSiteGeneration(), 0)
        a.GeoState().BumpGeoSiteGeneration()
        a.GeoState().BumpRuleGeneration()
        a.GeoState().BumpProviderGeneration()
        @Expect(a.GeoState().GeoSiteGeneration(), 1)
        @Expect(b.GeoState().GeoSiteGeneration(), 0)
        @Expect(a.GeoState().RuleGeneration(), 1)
        @Expect(b.GeoState().RuleGeneration(), 0)
        @Expect(a.GeoState().ProviderGeneration(), 1)
        @Expect(b.GeoState().ProviderGeneration(), 0)

        // DNS 状态独立
        let servers = ["1.1.1.1", "8.8.8.8"]
        a.DnsState().SetServers(servers)
        @Expect(a.DnsState().Servers().size, 2)
        @Expect(b.DnsState().Servers().size, 0)
        a.DnsState().RecordClearCache()
        @Expect(a.DnsState().ClearCacheGeneration(), 1)
        @Expect(a.DnsState().ResetConnectionGeneration(), 0)

        // Shrink 钩子各实例独立，Close 只清自身
        a.RegisterShrinkHook("h1", { aggressive: Bool => if (aggressive) { 3 } else { 1 } })
        a.RegisterShrinkHook("h1", { aggressive: Bool => if (aggressive) { 4 } else { 2 } })
        @Expect(a.ShrinkHookCount(), 1)
        @Expect(a.ShrinkMemoryHooks(false), 2)
        @Expect(a.ShrinkMemoryHooks(true), 4)
        b.RegisterShrinkHook("hb", { _: Bool => 9 })
        @Expect(b.ShrinkHookCount(), 1)

        // 销毁 A（幂等）
        a.Close()
        @Expect(a.IsClosed(), true)
        a.Close()
        @Expect(a.IsClosed(), true)
        @Expect(a.CaPool().Pem(), "")
        @Expect(a.AntiLoop().ActivePorts().size, 0)
        let (aUpAfter, aDownAfter) = a.StatisticLedger().Totals()
        @Expect(aUpAfter, 0)
        @Expect(aDownAfter, 0)
        @Expect(a.ShrinkHookCount(), 0)

        // B 与默认实例不受 A 销毁影响
        @Expect(b.IsClosed(), false)
        let (bUpAfter, bDownAfter) = b.StatisticLedger().Totals()
        @Expect(bUpAfter, 7)
        @Expect(bDownAfter, 0)
        @Expect(b.CaPool().Generation(), 0)
        @Expect(b.AntiLoop().ActivePorts().size, 1)
        @Expect(b.ShrinkMemoryHooks(false), 9)
        @Expect(def.IsClosed(), false)
        @Expect(def.CaPool().Pem(), "")
        let (defUpEnd, defDownEnd) = def.StatisticLedger().Totals()
        @Expect(defUpEnd, defUpBefore)
        @Expect(defDownEnd, defDownBefore)
        @Expect(EngineInstance.Default().id, "default")
        @Expect(EngineInstance.Default().CaPool().Generation() >= defCaGen0, true)

        b.Close()
        @Expect(b.IsClosed(), true)
        selfCleanupDefaultHook()
    }

    private func selfCleanupDefaultHook(): Unit {
        let def = EngineInstance.Default()
        let before = def.ShrinkHookCount()
        def.RegisterShrinkHook("c61-cleanup", { _: Bool => 0 })
        @Expect(def.ShrinkHookCount(), before + 1)
        def.UnregisterShrinkHook("c61-cleanup")
        @Expect(def.ShrinkHookCount(), before)
        @Expect(EngineInstance.Default().id, "default")
    }
}
