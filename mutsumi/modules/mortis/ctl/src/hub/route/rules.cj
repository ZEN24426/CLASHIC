package mortis_ctl.hub.route

// 对齐 mihomo hub/route/rules.go（99 行）。
// 覆盖：GET /rules、PATCH /rules/disable。
// 差异：Rule/RuleExtra 手工构建 JSON（HitAt/MissAt 为 unix 毫秒 Int64，
// 需转 RFC3339；0 → "0001-01-01T00:00:00Z"）。

import std.collection.ArrayList
import std.convert.*/* tryParse 等扩展 */
import std.collection.HashMap
import std.time.DateTime

import mutsumi_base.common.netip
import mutsumi_base.common.utils
import mutsumi_contract.constant
import mutsumi_log.log
import mutsumi_core.tunnel
import mutsumi_outbound.adapter.outboundgroup

func ruleRouter(): Router {
    let r = Router()
    r.Get("/", getRules)
    r.Post("/match", matchRule)
    if (!embedMode) { // disallow update/patch rules in embed mode
        r.Patch("/disable", disableRules)
    }
    return r
}

// unixMilliToRFC3339：unix 毫秒 → RFC3339 字符串（0 → Go 零时刻）。
func unixMilliToRFC3339(ms: Int64): String {
    if (ms == 0) {
        return "0001-01-01T00:00:00Z"
    }
    return log.FormatLogTimestamp(DateTime.fromUnixTimeStamp(Duration.millisecond * ms))
}

func getRules(w: ResponseWriter, r: Request): Unit {
    let rawRules = tunnel.Rules()
    let rules = ArrayList<HashMap<String, Any>>()
    var index: Int64 = 0
    for (rule in rawRules) {
        let m = HashMap<String, Any>()
        m.add("index", index)
        m.add("type", rule.RuleType().toString())
        m.add("payload", rule.Payload())
        m.add("proxy", rule.Adapter())
        m.add("size", -1)
        var cur = rule
        if (cur is constant.RuleWrapper) {
            let ruleWrapper = (cur as constant.RuleWrapper).getOrThrow()
            let extra = HashMap<String, Any>()
            extra.add("disabled", ruleWrapper.IsDisabled())
            extra.add("hitCount", ruleWrapper.HitCount())
            extra.add("hitAt", unixMilliToRFC3339(ruleWrapper.HitAt()))
            extra.add("missCount", ruleWrapper.MissCount())
            extra.add("missAt", unixMilliToRFC3339(ruleWrapper.MissAt()))
            m.add("extra", extra)
            cur = ruleWrapper.Unwrap() // unwrap RuleWrapper
        }
        if (cur.RuleType() == constant.RuleType.GEOIP || cur.RuleType() == constant.RuleType.GEOSITE) {
            if (cur is constant.RuleGroup) {
                m.add("size", (cur as constant.RuleGroup).getOrThrow().GetRecodeSize())
            }
        }
        rules.add(m)
        index += 1
    }

    let out = HashMap<String, Any>()
    out.add("rules", rules)
    renderJSON(w, r, out)
}

// disableRules disable or enable rules by their indexes.
func disableRules(w: ResponseWriter, r: Request): Unit {
    // key: rule index, value: disabled
    let bodyOpt = decodeJSONBody(r)
    let payload: HashMap<String, Any> = match (bodyOpt) {
        case Some(v) =>
            if (v is HashMap<String, Any>) {
                (v as HashMap<String, Any>).getOrThrow()
            } else {
                w.WriteHeader(400)
                renderJSON(w, r, ErrBadRequest)
                return
            }
        case None =>
            // 空 body / 非法 JSON：对齐上游 DecodeJSON 失败语义（400）
            w.WriteHeader(400)
            renderJSON(w, r, ErrBadRequest)
            return
    }

    // 对齐上游 map[int]bool 解码：键必须为整数、值必须为布尔，否则 400
    for (key in payload.keys()) {
        if (Int64.tryParse(key).isNone()) {
            w.WriteHeader(400)
            renderJSON(w, r, ErrBadRequest)
            return
        }
        let value = payload.get(key)
        if (value.isNone() || !(value.getOrThrow() is Bool)) {
            w.WriteHeader(400)
            renderJSON(w, r, ErrBadRequest)
            return
        }
    }

    if (payload.size != 0) {
        let rules = tunnel.Rules()
        for (key in payload.keys()) {
            let indexOpt = Int64.tryParse(key)
            if (indexOpt.isNone()) {
                continue
            }
            let index = indexOpt.getOrThrow()
            if (index < 0 || index >= rules.size) {
                continue
            }
            let rule = rules[index]
            let disabledOpt = payload.get(key)
            if (disabledOpt.isNone()) {
                continue
            }
            let disabled = disabledOpt.getOrThrow()
            let rw = rule as constant.RuleWrapper
            let db = disabled as Bool
            if (rw.isSome() && db.isSome()) {
                rw.getOrThrow().SetDisabled(db.getOrThrow())
            }
        }
    }

    renderNoContent(w, r)
}

// resolveProxyChain：沿策略组 Now() 递归展开策略链，防环上限 maxDepth=16。
func resolveProxyChain(startAdapter: String): ArrayList<String> {
    let chain = ArrayList<String>()
    let proxies = tunnel.Proxies()
    var current = startAdapter
    var depth: Int64 = 0
    while (current != "" && depth < 16) {
        if (chain.contains(current)) {
            break
        }
        chain.add(current)
        let pOpt = proxies.get(current)
        if (pOpt.isNone()) {
            break
        }
        let adapter = pOpt.getOrThrow().Adapter()
        if (adapter is outboundgroup.ProxyGroup) {
            let next = (adapter as outboundgroup.ProxyGroup).getOrThrow().Now()
            if (next == "" || next == current) {
                break
            }
            current = next
            depth += 1
        } else {
            break
        }
    }
    return chain
}

func jsonStringField(m: HashMap<String, Any>, key: String): String {
    match (m.get(key)) {
        case Some(v) =>
            if (v is String) {
                return (v as String).getOrThrow()
            }
            return ""
        case None => return ""
    }
}

func parsePortField(m: HashMap<String, Any>): (UInt16, Bool) {
    match (m.get("dst_port")) {
        case None => return (UInt16(443), true)
        case Some(v) =>
            var raw: Int64 = -1
            if (v is Int64) {
                raw = (v as Int64).getOrThrow()
            } else if (v is Float64) {
                raw = Int64((v as Float64).getOrThrow())
            } else if (v is UInt64) {
                raw = Int64((v as UInt64).getOrThrow())
            } else {
                return (UInt16(0), false)
            }
            if (raw < 0 || raw > 65535) {
                return (UInt16(0), false)
            }
            return (UInt16(raw), true)
    }
}

// matchRule：POST /rules/match 纯只读规则干跑诊断（零拨号、零统计污染、无外部 DNS）。
func matchRule(w: ResponseWriter, r: Request): Unit {
    let bodyOpt = decodeJSONBody(r)
    let payload: HashMap<String, Any> = match (bodyOpt) {
        case Some(v) =>
            if (v is HashMap<String, Any>) {
                (v as HashMap<String, Any>).getOrThrow()
            } else {
                w.WriteHeader(400)
                renderJSON(w, r, ErrBadRequest)
                return
            }
        case None =>
            w.WriteHeader(400)
            renderJSON(w, r, ErrBadRequest)
            return
    }

    let host = jsonStringField(payload, "host")
    let dstIpStr = jsonStringField(payload, "dst_ip")
    let srcIpStr = jsonStringField(payload, "src_ip")
    let process = jsonStringField(payload, "process")
    var netStr = utils.ToLower(jsonStringField(payload, "network"))
    if (netStr == "") {
        netStr = "tcp"
    }
    if (netStr != "tcp" && netStr != "udp") {
        w.WriteHeader(400)
        renderJSON(w, r, newError("invalid network: must be tcp or udp"))
        return
    }
    if (host == "" && dstIpStr == "") {
        w.WriteHeader(400)
        renderJSON(w, r, newError("host or dst_ip is required"))
        return
    }
    let (dstPort, portOk) = parsePortField(payload)
    if (!portOk) {
        w.WriteHeader(400)
        renderJSON(w, r, newError("invalid dst_port: must be 0..65535"))
        return
    }

    let meta = constant.Metadata()
    meta.Host = host
    meta.DstPort = dstPort
    meta.Process = process
    meta.NetWork = if (netStr == "udp") { constant.NetWork.UDP } else { constant.NetWork.TCP }
    if (dstIpStr != "") {
        match (netip.ParseAddr(dstIpStr)) {
            case Some(addr) =>
                if (!addr.IsValid()) {
                    w.WriteHeader(400)
                    renderJSON(w, r, newError("invalid dst_ip"))
                    return
                }
                meta.DstIP = addr
            case None =>
                w.WriteHeader(400)
                renderJSON(w, r, newError("invalid dst_ip"))
                return
        }
    }
    if (srcIpStr != "") {
        match (netip.ParseAddr(srcIpStr)) {
            case Some(addr) =>
                if (!addr.IsValid()) {
                    w.WriteHeader(400)
                    renderJSON(w, r, newError("invalid src_ip"))
                    return
                }
                meta.SrcIP = addr
            case None =>
                w.WriteHeader(400)
                renderJSON(w, r, newError("invalid src_ip"))
                return
        }
    }

    let mode = tunnel.Mode()
    let modeStr = mode.toString()
    var matched = false
    var ruleType = ""
    var rulePayload = ""
    var adapter = "DIRECT"

    if (mode == constant.TunnelMode.Direct) {
        matched = true
        ruleType = "Mode"
        rulePayload = "direct"
        adapter = "DIRECT"
    } else if (mode == constant.TunnelMode.Global) {
        matched = true
        ruleType = "Mode"
        rulePayload = "global"
        adapter = "GLOBAL"
    } else {
        let helper = constant.RuleMatchHelper(None, None, None)
        for (rule in tunnel.Rules()) {
            if (rule is constant.RuleWrapper) {
                if ((rule as constant.RuleWrapper).getOrThrow().IsDisabled()) {
                    continue
                }
            }
            let (hit, hitAdapter) = rule.Match(meta, helper)
            if (hit) {
                matched = true
                ruleType = rule.RuleType().toString()
                rulePayload = rule.Payload()
                adapter = if (hitAdapter != "") { hitAdapter } else { rule.Adapter() }
                break
            }
        }
    }

    let chain = resolveProxyChain(adapter)
    let out = HashMap<String, Any>()
    out.add("mode", modeStr)
    out.add("matched", matched)
    out.add("rule_type", ruleType)
    out.add("rule_payload", rulePayload)
    out.add("adapter", adapter)
    out.add("chain", chain)
    renderJSON(w, r, out)
}
