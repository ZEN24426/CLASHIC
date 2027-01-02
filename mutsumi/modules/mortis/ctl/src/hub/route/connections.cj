package mortis_ctl.hub.route

// 对齐 mihomo hub/route/connections.go（87 行）。
// 覆盖：GET/DELETE /connections、DELETE /connections/{id}。
// 差异：
//   1. Snapshot/TrackerInfo/Metadata 手工渲染 JSON（TrackerInfo 含 AtomicInt64
//      字段无法反射序列化；Metadata 无 @Tag）；
//   2. Tracker 接口无 Close，经 constant.Conn/PacketConn 侧转型关闭。

import std.collection.ArrayList
import std.convert.*/* tryParse 等扩展 */
import std.collection.HashMap
import std.sync.AtomicBool

import mutsumi_base.common.net
import mutsumi_schema.common.json
import mutsumi_contract.constant
import mutsumi_log.log
import mutsumi_core.tunnel.statistic

func connectionRouter(): Router {
    let r = Router()
    r.Get("/", getConnections)
    r.Delete("/", closeAllConnections)
    r.Delete("/{id}", closeConnection)
    return r
}

// metadataToMap：手工构建 Metadata JSON（对齐上游 tag 契约）。
func metadataToMap(m: constant.Metadata): HashMap<String, Any> {
    let out = HashMap<String, Any>()
    out.add("network", m.NetWork.toString())
    out.add("type", m.Type.toString())
    out.add("sourceIP", m.SrcIP.toString())
    out.add("destinationIP", m.DstIP.toString())
    match (m.SrcGeoIP) {
        case Some(arr) =>
            // Array<String> → ArrayList<String>（json.Marshal 仅支持集合类型）
            let geo = ArrayList<String>()
            for (x in arr) {
                geo.add(x)
            }
            out.add("sourceGeoIP", geo)
        case None =>
            out.add("sourceGeoIP", json.Null)
    }
    match (m.DstGeoIP) {
        case Some(arr) =>
            let geo = ArrayList<String>()
            for (x in arr) {
                geo.add(x)
            }
            out.add("destinationGeoIP", geo)
        case None =>
            out.add("destinationGeoIP", json.Null)
    }
    out.add("sourceIPASN", m.SrcIPASN)
    out.add("destinationIPASN", m.DstIPASN)
    out.add("sourcePort", "${m.SrcPort}")
    out.add("destinationPort", "${m.DstPort}")
    out.add("inboundIP", m.InIP.toString())
    out.add("inboundPort", "${m.InPort}")
    out.add("inboundName", m.InName)
    out.add("inboundUser", m.InUser)
    out.add("rematchName", m.RematchName)
    out.add("host", m.Host)
    out.add("dnsMode", m.DNSMode.toString())
    out.add("uid", m.Uid)
    out.add("process", m.Process)
    out.add("processPath", m.ProcessPath)
    out.add("specialProxy", m.SpecialProxy)
    out.add("specialRules", m.SpecialRules)
    out.add("remoteDestination", m.RemoteDst)
    out.add("dscp", m.DSCP)
    out.add("sniffHost", m.SniffHost)
    return out
}

// trackerInfoToMap：手工构建 TrackerInfo JSON。
func trackerInfoToMap(info: statistic.TrackerInfo): HashMap<String, Any> {
    let out = HashMap<String, Any>()
    out.add("id", info.UUID.toString())
    out.add("metadata", metadataToMap(info.Metadata))
    out.add("upload", info.UploadTotal.load())
    out.add("download", info.DownloadTotal.load())
    out.add("start", log.FormatLogTimestamp(info.Start))
    let chains = ArrayList<String>()
    for (x in info.Chain.Items()) {
        chains.add(x)
    }
    let providerChains = ArrayList<String>()
    for (x in info.ProviderChain.Items()) {
        providerChains.add(x)
    }
    out.add("chains", chains)
    out.add("providerChains", providerChains)
    out.add("rule", info.Rule)
    out.add("rulePayload", info.RulePayload)
    return out
}

// snapshotToMap：手工构建 Snapshot JSON。
func snapshotToMap(s: statistic.Snapshot): HashMap<String, Any> {
    let conns = ArrayList<HashMap<String, Any>>()
    for (info in s.Connections) {
        conns.add(trackerInfoToMap(info))
    }
    let out = HashMap<String, Any>()
    out.add("downloadTotal", s.DownloadTotal)
    out.add("uploadTotal", s.UploadTotal)
    out.add("connections", conns)
    out.add("memory", s.Memory)
    return out
}

// SnapshotJSONMap：对外导出连接快照 JSON 结构（harbor IPC 复用）。
public func SnapshotJSONMap(s: statistic.Snapshot): HashMap<String, Any> {
    return snapshotToMap(s)
}

// trackerClose：关闭 Tracker（经 Conn/PacketConn 接口转型）。
func trackerClose(c: statistic.Tracker): Unit {
    if (c is constant.Conn) {
        (c as constant.Conn).getOrThrow().Close()
        return
    }
    if (c is constant.PacketConn) {
        (c as constant.PacketConn).getOrThrow().Close()
    }
}

// sendSnapshotOnce：向 ws 连接发送一帧统计快照（走 WsWriter，与读腿的回写串行）。
func sendSnapshotOnce(w: WsWriter): Option<Exception> {
    let snapshot = statistic.DefaultManager.MakeSnapshot()
    return w.Text(json.Marshal(snapshotToMap(snapshot)).toArray())
}

public let MIN_CONN_WS_INTERVAL_MS: Int64 = 100
public let MAX_CONN_WS_INTERVAL_MS: Int64 = 60000

public func IsWebSocketUpgradeHeader(upgrade: String): Bool {
    return lowerASCII(trimSpace(upgrade)) == "websocket"
}

func isWebSocketUpgrade(req: Request): Bool {
    return IsWebSocketUpgradeHeader(req.Header.Get("Upgrade"))
}

// NormalizeConnectionWSInterval：校验并钳位 WS /connections?interval= 参数至 [100, 60000]ms。
public func NormalizeConnectionWSInterval(intervalStr: String): Option<Int64> {
    if (intervalStr == "") {
        return Some(1000)
    }
    let t = Int64.tryParse(intervalStr)
    if (t.isNone()) {
        return None
    }
    var v = t.getOrThrow()
    if (v <= 0) {
        return None
    }
    if (v < MIN_CONN_WS_INTERVAL_MS) {
        v = MIN_CONN_WS_INTERVAL_MS
    } else if (v > MAX_CONN_WS_INTERVAL_MS) {
        v = MAX_CONN_WS_INTERVAL_MS
    }
    return Some(v)
}

func sleepCancelable(req: Request, totalMs: Int64): Bool {
    var rem = totalMs
    while (rem > 0) {
        if (req.IsCancelled()) {
            return false
        }
        let step = if (rem > 50) { 50 } else { rem }
        sleep(Duration.millisecond * step)
        rem -= step
    }
    return !req.IsCancelled()
}

public func getConnections(w: ResponseWriter, r: Request): Unit {
    if (!isWebSocketUpgrade(r)) {
        let snapshot = statistic.DefaultManager.MakeSnapshot()
        renderJSON(w, r, snapshotToMap(snapshot))
        return
    }

    // interval 校验必须在 wsUpgrade 之前：101 之后响应已交给裸连接，再写 400 既写不出去，
    // 也会把接管来的连接与读腿一起漏在手里。
    let intervalOpt = NormalizeConnectionWSInterval(r.Query().Get("interval"))
    if (intervalOpt.isNone()) {
        w.WriteHeader(400)
        renderJSON(w, r, ErrBadRequest)
        return
    }
    let interval = intervalOpt.getOrThrow()
    let endpoint = "/connections"
    if (!GlobalStreamQuota.TryAcquire(endpoint)) {
        WriteTooManyRequests(w, r)
        return
    }

    var upgraded: Option<net.Conn> = None
    var wsStop: AtomicBool = AtomicBool(false)
    try {
        let conn = wsUpgrade(r, w)
        if (conn.isNone()) {
            return
        }
        let c = conn.getOrThrow()
        upgraded = Some(c)
        let wsW = WsWriter(c)
        wsStop = wsWatchDisconnect(r, wsW)

        if (sendSnapshotOnce(wsW).isSome()) {
            return
        }

        while (true) {
            // 取消位检查放在发送之前：sendSnapshotOnce 失败本身也会 break，这条查的是
            // "别的来源已判定本请求该结束"（如 wsWatchDisconnect 读到对端 FIN/RST）。
            if (r.IsCancelled()) {
                break
            }
            if (!sleepCancelable(r, interval)) {
                break
            }
            if (sendSnapshotOnce(wsW).isSome()) {
                break
            }
        }
    } finally {
        if (upgraded.isSome()) {
            wsStop.store(true)
            try {
                upgraded.getOrThrow().Close()
            } catch (_: Exception) {
                ()
            }
        }
        GlobalStreamQuota.Release(endpoint)
    }
}

func closeConnection(w: ResponseWriter, r: Request): Unit {
    let id = r.URLParam("id")
    let c = statistic.DefaultManager.Get(id)
    if (c.isSome()) {
        trackerClose(c.getOrThrow())
    }
    renderNoContent(w, r)
}

public func CloseAllActiveConnections(): Int64 {
    return statistic.DefaultManager.CloseAll()
}

func closeAllConnections(w: ResponseWriter, r: Request): Unit {
    let _ = CloseAllActiveConnections()
    renderNoContent(w, r)
}
