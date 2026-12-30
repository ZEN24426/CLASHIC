package mortis_ctl.hub.executor

import std.collection.HashMap
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.context
import mutsumi_base.common.utils
import mutsumi_contract.constant
import mutsumi_core.tunnel.statistic

// 最小 ProxyAdapter/Proxy stub：只关心 Close 是否被调用，其余方法为占位。
class StubProxy <: constant.Proxy {
    let name: String
    var closeCount: Int64 = 0

    init(name: String) {
        this.name = name
    }

    public func Name(): String {
        return name
    }

    public func Type(): constant.AdapterType {
        return constant.AdapterType.Direct
    }

    public func Addr(): String {
        return ""
    }

    public func SupportUDP(): Bool {
        return false
    }

    public func ProxyInfo(): constant.ProxyInfo {
        return constant.ProxyInfo()
    }

    public func MarshalJSON(): Array<Byte> {
        return Array<Byte>(0, repeat: 0)
    }

    public func DialContext(_: context.Context, _: constant.Metadata): constant.Conn {
        throw Exception("stub proxy")
    }

    public func ListenPacketContext(_: context.Context, _: constant.Metadata): constant.PacketConn {
        throw Exception("stub proxy")
    }

    public func SupportUOT(): Bool {
        return false
    }

    public func IsL3Protocol(_: constant.Metadata): Bool {
        return false
    }

    public func Unwrap(_: constant.Metadata, _: Bool): Option<constant.Proxy> {
        return None
    }

    public func Close(): Unit {
        closeCount += 1
    }

    public func Adapter(): constant.ProxyAdapter {
        return this
    }

    public func AliveForTestUrl(_: String): Bool {
        return false
    }

    public func DelayHistory(): Array<constant.DelayHistory> {
        return Array<constant.DelayHistory>(0, repeat: constant.DelayHistory(0, 0))
    }

    public func ExtraDelayHistories(): HashMap<String, constant.ProxyState> {
        return HashMap<String, constant.ProxyState>()
    }

    public func LastDelayForTestUrl(_: String): UInt16 {
        return 0
    }

    public func URLTest(_: context.Context, _: String, _: utils.IntRanges<UInt16>): UInt16 {
        return 0
    }
}

class StubRule <: constant.Rule {
    let tp: constant.RuleType
    let adapter: String
    let payload: String

    init(tp: constant.RuleType, adapter: String, payload: String) {
        this.tp = tp
        this.adapter = adapter
        this.payload = payload
    }

    public func RuleType(): constant.RuleTypeT {
        return tp
    }

    public func Match(_: constant.Metadata, _: constant.RuleMatchHelper): (Bool, String) {
        return (false, "")
    }

    public func Adapter(): String {
        return adapter
    }

    public func Payload(): String {
        return payload
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }
}

class ExecStubTracker <: statistic.ClosableTracker {
    let id: String
    let info: statistic.TrackerInfo
    let mgr: statistic.Manager
    var closed: Bool = false

    init(mgr: statistic.Manager, id: String, chainNames: Array<String>) {
        this.mgr = mgr
        this.id = id
        let chain = constant.Chain()
        var i = 0
        while (i < chainNames.size) {
            chain.Append(chainNames[i])
            i += 1
        }
        this.info = statistic.TrackerInfo(utils.NewUUIDV4(), constant.Metadata(), 0, 0,
            DateTime.now(), chain, constant.Chain())
    }

    public func ID(): String {
        return id
    }

    public func Info(): statistic.TrackerInfo {
        return info
    }

    public func Close(): Unit {
        if (!closed) {
            closed = true
            mgr.Leave(this)
        }
    }
}

@Test
class ReloadRecycleTests {
    @TestCase
    func closeStaleProxiesClosesOldNonBuiltinAdapters() {
        let stale = HashMap<String, constant.Proxy>()
        let oldDirect = StubProxy("DIRECT")
        let oldNode = StubProxy("nodeA")
        let oldRemoved = StubProxy("removedNode")
        stale.add("DIRECT", oldDirect)
        stale.add("nodeA", oldNode)
        stale.add("removedNode", oldRemoved)
        let cur = HashMap<String, constant.Proxy>()
        let newDirect = StubProxy("DIRECT")
        let newNode = StubProxy("nodeA")
        cur.add("DIRECT", newDirect)
        cur.add("nodeA", newNode)

        closeStaleProxies(stale, cur)

        @Expect(oldDirect.closeCount, 0)
        @Expect(oldNode.closeCount, 1)
        @Expect(oldRemoved.closeCount, 1)
        @Expect(newDirect.closeCount, 0)
        @Expect(newNode.closeCount, 0)
    }

    @TestCase
    func rulesChangedClosesAllConnections() {
        let mgr = statistic.Manager()
        let tDirect = ExecStubTracker(mgr, "t1", ["DIRECT"])
        let tNode = ExecStubTracker(mgr, "t2", ["nodeA"])
        mgr.Join(tDirect)
        mgr.Join(tNode)

        let staleRules: Array<constant.Rule> = [StubRule(constant.RuleType.Domain, "nodeA", "a.com")]
        let newRules: Array<constant.Rule> = [StubRule(constant.RuleType.Domain, "nodeA", "b.com")]
        let stale = HashMap<String, constant.Proxy>()
        stale.add("DIRECT", StubProxy("DIRECT"))
        stale.add("nodeA", StubProxy("nodeA"))
        let cur = HashMap<String, constant.Proxy>()
        cur.add("DIRECT", StubProxy("DIRECT"))
        cur.add("nodeA", StubProxy("nodeA"))

        governReloadedConnections(staleRules, newRules, stale, cur, mgr)

        @Expect(tDirect.closed, true)
        @Expect(tNode.closed, true)
        @Expect(mgr.Get("t1").isNone(), true)
        @Expect(mgr.Get("t2").isNone(), true)
    }

    @TestCase
    func rulesUnchangedClosesOnlyAffectedProxyConnections() {
        let mgr = statistic.Manager()
        let tDirect = ExecStubTracker(mgr, "t1", ["DIRECT"])
        let tNode = ExecStubTracker(mgr, "t2", ["nodeA"])
        let tRemoved = ExecStubTracker(mgr, "t3", ["oldNode"])
        mgr.Join(tDirect)
        mgr.Join(tNode)
        mgr.Join(tRemoved)

        let staleRules: Array<constant.Rule> = [StubRule(constant.RuleType.Domain, "nodeA", "a.com")]
        let newRules: Array<constant.Rule> = [StubRule(constant.RuleType.Domain, "nodeA", "a.com")]
        let stale = HashMap<String, constant.Proxy>()
        stale.add("DIRECT", StubProxy("DIRECT"))
        stale.add("nodeA", StubProxy("nodeA"))
        stale.add("oldNode", StubProxy("oldNode"))
        let cur = HashMap<String, constant.Proxy>()
        cur.add("DIRECT", StubProxy("DIRECT"))
        cur.add("nodeA", StubProxy("nodeA"))

        governReloadedConnections(staleRules, newRules, stale, cur, mgr)

        @Expect(tDirect.closed, false)
        @Expect(tNode.closed, true)
        @Expect(tRemoved.closed, true)
        @Expect(mgr.Get("t1").isSome(), true)
        @Expect(mgr.Get("t2").isNone(), true)
        @Expect(mgr.Get("t3").isNone(), true)
    }
}
