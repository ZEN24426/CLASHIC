package mortis_ctl.config

// 对照 mihomo config/config.go 的结果结构（General/Inbound/.../Config）与全部
// parse* 子解析器。差异说明：
// 1. Go 的 struct 内嵌（General 内嵌 Inbound）在 Cangjie 用显式字段 Inbound 承载，
//    访问路径为 general.Inbound.Tun（上游 general.Tun）。
// 2. parseProxies 已回补（二十一批，adapter/provider/outboundgroup 组件就绪）；
//    parseListeners 仍依赖 listener 组件（未移植 [-]），直接抛异常。
// 3. temporaryUpdateGeneral 为上游 go:linkname hack，此处直接内联（批 158：
//    仅 geodata 7 全局，parse 结束后回滚；UA/ETag 临时项仍未复刻）。
// 4. dns.ParseNameServer wireguard init hook 跳过（wireguard 未移植）。
// 5. 各子解析器失败抛 IllegalArgumentException；顶层 Parse/ParseRawConfig 捕获
//    转为 (Option<Config>, Option<Exception>)。
// 6. AuthUser 内聚于本包（上游 component/auth 未移植，仅 hub 需要）。

import std.collection.{ArrayList, HashMap, HashSet}
import std.sort.sort
import std.time.DateTime

import mutsumi_outbound.adapter.{NewProxy, ParseProxy, ProxyOption}
import mutsumi_outbound.adapter.outbound
import mutsumi_outbound.adapter.outboundgroup
import mutsumi_outbound.adapter.provider
import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.orderedmap.OrderedMap
import mutsumi_base.common.url
import mutsumi_base.common.utils
import mutsumi_core.component.cidr
import mutsumi_core.component.fakeip
import mutsumi_core.component.geodata
import mutsumi_core.component.process
import mutsumi_core.component.resolver
import mutsumi_core.component.sniffer
import mutsumi_core.component.trie
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P
import mutsumi_contract.constant.sniffer as snifferTypes
import mutsumi_core.dns
import mutsumi_inbound.listener.config as LC
import mutsumi_inbound.listener.inbound as IN
import mutsumi_log.log
import raana_clash
import mutsumi_core.rules as R
import mutsumi_core.rules.common as RC
import mutsumi_core.rules.provider as RP
import mutsumi_core.rules.wrapper as RW

// === AuthUser（上游 component/auth/auth.go）===

// AuthUser 内聚于 config 包：MiaoMeng 未建 auth 包（listener/reality 等未移植 [-]）。

func parseListeners(cfg: raana_clash.ClashConfigIR): HashMap<String, constant.InboundListener> {
    let listeners = HashMap<String, constant.InboundListener>()
    var index: Int64 = 0
    for (mapping in cfg.Listeners) {
        let inboundListener = try {
            IN.ParseListener(mapping)
        } catch (e: Exception) {
            throw Exception("listener ${index}: ${e.message}")
        }

        let name = inboundListener.Name()
        if (listeners.contains(name)) {
            throw Exception("listener ${name} is the duplicate name")
        }

        listeners.add(name, inboundListener)
        index += 1
    }
    return listeners
}

// parseRuleProviders 解析 rule-providers。
// 差异：上游先 SetTunnel(T.Tunnel) 注入全局 Tunnel 再解析；MiaoMeng tunnel 包
// 未移植 [-]，跳过注入（provider 内 Tunnel 引用为 Option，缺失时按无 Tunnel 处理）。
func parseRuleProviders(cfg: raana_clash.ClashConfigIR): HashMap<String, P.RuleProvider> {
    let ruleProviders = HashMap<String, P.RuleProvider>()
    // RP.SetTunnel(T.Tunnel)：跳过（tunnel 未移植）
    for ((name, mapping) in cfg.RuleProvider) {
        let rp = RP.ParseRuleProvider(name, mapping, R.ParseRule)
        ruleProviders.add(name, rp)
    }
    return ruleProviders
}

// public：供 verify 向量测试。
public func parseSubRules(cfg: raana_clash.ClashConfigIR, proxies: HashMap<String, constant.Proxy>,
        ruleProviders: HashMap<String, P.RuleProvider>): HashMap<String, Array<constant.Rule>> {
    let subRules = HashMap<String, Array<constant.Rule>>()
    let keys = ArrayList<String>()
    for ((name0, _) in cfg.SubRules) {
        keys.add(name0)
    }
    for (name in keys) {
        subRules.add(name, emptyRules())
    }
    for ((name, rawRules) in cfg.SubRules) {
        if (name.size == 0) {
            throw IllegalArgumentException("sub-rule name is empty")
        }
        let rules = parseRules(rawRules, proxies, ruleProviders, subRules, "sub-rules[${name}]")
        subRules.add(name, rules)
    }
    verifySubRule(subRules)
    return subRules
}

func verifySubRule(subRules: HashMap<String, Array<constant.Rule>>): Unit {
    let keys = ArrayList<String>()
    for ((name0, _) in subRules) {
        keys.add(name0)
    }
    for (name in keys) {
        verifySubRuleCircularReferences(name, subRules, Array<String>(0, repeat: ""))
    }
}

func verifySubRuleCircularReferences(n: String, subRules: HashMap<String, Array<constant.Rule>>,
        arr0: Array<String>): Unit {
    var arr = ArrayList<String>()
    for (e in arr0) {
        arr.add(e)
    }
    arr.add(n)
    let rulesOpt = subRules.get(n)
    if (rulesOpt.isNone()) {
        return
    }
    let rules = rulesOpt.getOrThrow()
    var i: Int64 = 0
    for (rule in rules) {
        if (rule.RuleType() == constant.RuleType.SubRules) {
            if (!subRules.contains(rule.Adapter())) {
                throw IllegalArgumentException("sub-rule[${i}:${n}] error: [${rule.Adapter()}] not found")
            }
            if (containsStr(arr, rule.Adapter())) {
                arr.add(rule.Adapter())
                throw IllegalArgumentException("sub-rule error: circular references [${joinStr(arr, "->")}]")
            }
            verifySubRuleCircularReferences(rule.Adapter(), subRules, arr.toArray())
        }
        i += 1
    }
}

func containsStr(arr: ArrayList<String>, v: String): Bool {
    for (c in arr) {
        if (v == c) {
            return true
        }
    }
    return false
}

// public：供 verify 向量测试。
public func parseRules(rulesConfig: ArrayList<String>, proxies: HashMap<String, constant.Proxy>,
        ruleProviders: HashMap<String, P.RuleProvider>, subRules: HashMap<String, Array<constant.Rule>>,
        format: String): Array<constant.Rule> {
    let rules = ArrayList<constant.Rule>()

    // parse rules
    var idx: Int64 = 0
    for (line in rulesConfig) {
        let parsedPayload = RC.ParseRulePayload(line, true)
        let tp = parsedPayload.tp
        let payload = parsedPayload.payload
        let target = parsedPayload.target
        let params = parsedPayload.params
        if (target == "") {
            throw IllegalArgumentException("${format}[${idx}] [${line}] error: format invalid")
        }
        if (!proxies.contains(target)) {
            if (tp != "SUB-RULE") {
                throw IllegalArgumentException(
                    "${format}[${idx}] [${line}] error: proxy [${target}] not found")
            } else if (!subRules.contains(target)) {
                throw IllegalArgumentException(
                    "${format}[${idx}] [${line}] error: sub-rule [${target}] not found")
            }
        }
        // 上游 NewRule 失败同样走 rules[i] [line] error: 包装（oracle：
        // "rules[0] [GEOIP,CN,p1] error: can't download GeoIP.dat: ..."）
        var parsed: constant.Rule
        try {
            parsed = R.ParseRule(tp, payload, target, params, subRules)
        } catch (e: Exception) {
            throw IllegalArgumentException(
                "${format}[${idx}] [${line}] error: ${e.message}")
        }
        for (name in parsed.ProviderNames()) {
            if (!ruleProviders.contains(name)) {
                throw IllegalArgumentException(
                    "${format}[${idx}] [${line}] error: rule set [${name}] not found")
            }
        }
        if (format == "rules") { // only wrap top level rules
            parsed = RW.NewRuleWrapper(parsed)
        }
        rules.add(parsed)
        idx += 1
    }
    return rules.toArray()
}

// anyToDisplay 近似 Go fmt %v：Any 不实现 ToString，按常见 YAML 类型展开。
func anyToDisplay(v: Any): String {
    match (v) {
        case s: String =>
            s
        case i: Int64 =>
            "${i}"
        case b: Bool =>
            "${b}"
        case f: Float64 =>
            "${f}"
        case arr: ArrayList<Any> =>
            let parts = ArrayList<String>()
            for (e in arr) {
                parts.add(anyToDisplay(e))
            }
            "[" + joinAnyList(parts) + "]"
        case arr: Array<Any> =>
            let parts = ArrayList<String>()
            for (e in arr) {
                parts.add(anyToDisplay(e))
            }
            "[" + joinAnyList(parts) + "]"
        case _ =>
            "<value>"
    }
}

func joinAnyList(parts: ArrayList<String>): String {
    var s = ""
    var first = true
    for (p in parts) {
        if (!first) {
            s += " "
        }
        s += p
        first = false
    }
    return s
}

// public：供 verify 向量测试。
