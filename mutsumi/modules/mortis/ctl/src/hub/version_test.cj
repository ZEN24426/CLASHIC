package mortis_ctl.hub

import std.collection.HashMap
import std.unittest.*
import std.unittest.testmacro.*
import mortis_ctl.hub.route
import mutsumi_contract.constant

// GET /version 载荷真源与特性开关单测：验证既有键全保留、新增增量键齐全，
// xhttp 实时跟随 FeatureXhttp，构建元数据可注入。所有用例结束恢复默认，绝不污染后续测试。
// 置于 mortis_ctl.hub 包（与 route 包隔离），避免 testmacro 的 @Tag 遮蔽 route.cj 的 JSON @Tag。
@Test
public class VersionPayloadHubTests {
    @TestCase
    public func payloadKeepsAllKeysAndAddsHostMetadata() {
        let v = route.VersionPayloadMap()
        @Expect(v.contains("meta"), true)
        @Expect(v.contains("version"), true)
        @Expect(v.contains("raana"), true)
        @Expect(v.contains("snapshot_schema_version"), true)
        @Expect(v.contains("xhttp"), true)
        @Expect(v.contains("components"), true)
        // 新增增量键
        @Expect(v.contains("build_time"), true)
        @Expect(v.contains("build_commit"), true)
        @Expect(v.contains("host_version"), true)
        let comps = (v.get("components").getOrThrow() as HashMap<String, Any>).getOrThrow()
        @Expect(comps.contains("mutsumi"), true)
        @Expect(comps.contains("mortis"), true)
        @Expect(comps.contains("raana_pal"), true)
        @Expect(comps.contains("raana_clash"), true)
        @Expect(comps.contains("clashic_core"), true)
        @Expect((comps.get("clashic_core").getOrThrow() as String).getOrThrow(), constant.HostVersion)
        @Expect((v.get("host_version").getOrThrow() as String).getOrThrow(), constant.HostVersion)
    }

    @TestCase
    public func xhttpFlagFollowsFeatureSwitchLive() {
        let before = (route.VersionPayloadMap().get("xhttp").getOrThrow() as Bool).getOrThrow()
        constant.SetFeatureXhttp(false)
        let off = (route.VersionPayloadMap().get("xhttp").getOrThrow() as Bool).getOrThrow()
        constant.SetFeatureXhttp(true)
        let on = (route.VersionPayloadMap().get("xhttp").getOrThrow() as Bool).getOrThrow()
        @Expect(off, false)
        @Expect(on, true)
        constant.SetFeatureXhttp(before) // 恢复初始值
    }

    @TestCase
    public func hostBuildInfoInjectionReflectsLive() {
        let oldHost = constant.HostVersion
        let oldTime = constant.BuildTime
        let oldCommit = constant.BuildCommit
        constant.SetHostBuildInfo("2.0.0-test", buildTime: "2026-12-29", buildCommit: "abc1234")
        let v = route.VersionPayloadMap()
        @Expect((v.get("host_version").getOrThrow() as String).getOrThrow(), "2.0.0-test")
        @Expect((v.get("build_time").getOrThrow() as String).getOrThrow(), "2026-12-29")
        @Expect((v.get("build_commit").getOrThrow() as String).getOrThrow(), "abc1234")
        // 空串不应覆盖：保留当前值
        constant.SetHostBuildInfo("", buildTime: "", buildCommit: "")
        let v2 = route.VersionPayloadMap()
        @Expect((v2.get("host_version").getOrThrow() as String).getOrThrow(), "2.0.0-test")
        // 恢复，绝不污染后续测试
        constant.SetHostBuildInfo(oldHost, buildTime: oldTime, buildCommit: oldCommit)
        @Expect((route.VersionPayloadMap().get("host_version").getOrThrow() as String).getOrThrow(), oldHost)
    }
}
