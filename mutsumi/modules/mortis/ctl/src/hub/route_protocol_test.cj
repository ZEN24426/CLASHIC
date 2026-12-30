package mortis_ctl.hub

import mortis_ctl.hub.route
import mutsumi_base.common.utils
import mutsumi_contract.constant
import mutsumi_core.tunnel.statistic
import mutsumi_log.log
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

class RouteTestStubTracker <: statistic.ClosableTracker {
    private let idV: String
    private let infoV: statistic.TrackerInfo
    public var closed: Bool = false

    init(id: String) {
        this.idV = id
        this.infoV = statistic.TrackerInfo(
            utils.NewUUIDV4(), constant.Metadata(), 0, 0, DateTime.now(),
            constant.Chain(), constant.Chain())
    }

    public func ID(): String {
        return idV
    }

    public func Info(): statistic.TrackerInfo {
        return infoV
    }

    public func Close(): Unit {
        closed = true
        statistic.DefaultManager.Leave(this)
    }
}

@Test
class RouteProtocolHardeningTests {
    @TestCase
    func isWebSocketUpgradeHandlesMixedCase() {
        @Expect(route.IsWebSocketUpgradeHeader("websocket"), true)
        @Expect(route.IsWebSocketUpgradeHeader("WebSocket"), true)
        @Expect(route.IsWebSocketUpgradeHeader("  WEBSOCKET "), true)
        @Expect(route.IsWebSocketUpgradeHeader("h2c"), false)
        @Expect(route.IsWebSocketUpgradeHeader(""), false)
    }

    @TestCase
    func connectionWSIntervalValidationAndClamp() {
        @Expect(route.NormalizeConnectionWSInterval(""), Some(1000))
        @Expect(route.NormalizeConnectionWSInterval("500"), Some(500))
        @Expect(route.NormalizeConnectionWSInterval("1"), Some(route.MIN_CONN_WS_INTERVAL_MS))
        @Expect(route.NormalizeConnectionWSInterval("99"), Some(route.MIN_CONN_WS_INTERVAL_MS))
        @Expect(route.NormalizeConnectionWSInterval("120000"), Some(route.MAX_CONN_WS_INTERVAL_MS))
        @Expect(route.NormalizeConnectionWSInterval("0").isNone(), true)
        @Expect(route.NormalizeConnectionWSInterval("-5").isNone(), true)
        @Expect(route.NormalizeConnectionWSInterval("abc").isNone(), true)
    }

    @TestCase
    func resolveEffectiveLogLevelFollowsGlobalLevelAndRejectsInvalid() {
        let prev = log.Level()
        try {
            log.SetLevel(log.LogLevel.DEBUG)
            @Expect(route.ResolveEffectiveLogLevel("").getOrThrow() == log.LogLevel.DEBUG, true)
            log.SetLevel(log.LogLevel.WARNING)
            @Expect(route.ResolveEffectiveLogLevel("").getOrThrow() == log.LogLevel.WARNING, true)
            @Expect(route.ResolveEffectiveLogLevel("error").getOrThrow() == log.LogLevel.ERROR, true)
            @Expect(route.ResolveEffectiveLogLevel("invalid").isNone(), true)
        } finally {
            log.SetLevel(prev)
        }
    }

    @TestCase
    func ensureNDJSONLineAppendsSingleNewline() {
        @Expect(route.EnsureNDJSONLine("{\"a\":1}"), "{\"a\":1}\n")
        @Expect(route.EnsureNDJSONLine("{\"a\":1}\n"), "{\"a\":1}\n")
    }

    @TestCase
    func closeAllActiveConnectionsClosesAndRemovesTrackers() {
        let t1 = RouteTestStubTracker("route-test-1")
        let t2 = RouteTestStubTracker("route-test-2")
        statistic.DefaultManager.Join(t1)
        statistic.DefaultManager.Join(t2)

        let closed = route.CloseAllActiveConnections()
        @Expect(closed >= 2, true)
        @Expect(t1.closed, true)
        @Expect(t2.closed, true)
        @Expect(statistic.DefaultManager.Get("route-test-1").isNone(), true)
        @Expect(statistic.DefaultManager.Get("route-test-2").isNone(), true)
    }
}
