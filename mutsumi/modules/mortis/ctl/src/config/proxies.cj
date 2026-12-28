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

func filterSkippedFromGroup(mapping: HashMap<String, Any>, skippedNames: HashSet<String>, groupIdx: Int64): HashMap<String, Any> {
    let (out, warnOpt) = raana_clash.filterSkippedFromGroup(mapping, skippedNames, groupIdx)
    if (let Some(msg) <- warnOpt) {
        log.Warnln(msg)
    }
    return out
}

func parseProxies(cfg: raana_clash.ClashConfigIR): (HashMap<String, constant.Proxy>, HashMap<String, P.ProxyProvider>) {
    let proxies = HashMap<String, constant.Proxy>()
    let providersMap = HashMap<String, P.ProxyProvider>()
    let proxiesConfig = cfg.Proxy
    let groupsConfig = cfg.ProxyGroup
    let providersConfig = cfg.ProxyProvider

    let proxyList = ArrayList<String>()
    let allProxies = ArrayList<String>()
    var hasGlobal = false

    proxies.add("DIRECT", NewProxy(outbound.NewDirect()))
    proxies.add("REJECT", NewProxy(outbound.NewReject()))
    proxies.add("REJECT-DROP", NewProxy(outbound.NewRejectDrop()))
    proxies.add("COMPATIBLE", NewProxy(outbound.NewCompatible()))
    proxies.add("PASS", NewProxy(outbound.NewPass()))
    proxies.add("PASS-RULE", NewProxy(outbound.NewPassRule()))
    proxyList.add("DIRECT")
    proxyList.add("REJECT")

    // parse proxy (skip unsupported individual nodes instead of aborting the whole config)
    var idx: Int64 = 0
    let noOpts = Array<ProxyOption>(0, repeat: ProxyOption())
    let skippedNames = HashSet<String>()
    let report = GetLatestReport()
    var reportDirty = false
    for (mapping in proxiesConfig) {
        let (proxyOpt, errOpt) = try {
            ParseProxy(mapping, noOpts)
        } catch (e: Exception) {
            (Option<constant.Proxy>.None, Some(e))
        }
        if (errOpt.isSome()) {
            let rawName = match (mapping.get("name")) {
                case Some(v) =>
                    if (v is String) { (v as String).getOrThrow() } else { "<unnamed>" }
                case None => "<unnamed>"
            }
            let rawType = match (mapping.get("type")) {
                case Some(v) =>
                    if (v is String) { (v as String).getOrThrow() } else { "unknown" }
                case None => "unknown"
            }
            let reason = (errOpt.getOrThrow()).message
            if (rawName != "<unnamed>" && rawName != "") {
                skippedNames.add(rawName)
            }
            let w = "[Config] skip unsupported proxy ${idx} (${rawName}): ${reason}"
            log.Warnln(w)
            report.skippedProxies.add(raana_clash.SkippedProxyReport(idx, rawName, rawType, reason))
            report.warnings.add(w)
            if (report.acceptedProxies > 0) {
                report.acceptedProxies -= 1
            }
            reportDirty = true
            idx += 1
            continue
        }
        let proxy = proxyOpt.getOrThrow()

        if (proxies.contains(proxy.Name())) {
            let w = "[Config] skip duplicate proxy ${idx} (${proxy.Name()})"
            log.Warnln(w)
            report.warnings.add(w)
            reportDirty = true
            idx += 1
            continue
        }
        proxies.add(proxy.Name(), proxy)
        proxyList.add(proxy.Name())
        allProxies.add(proxy.Name())
        idx += 1
    }
    if (reportDirty) {
        SetLatestReport(report)
    }

    // keep the original order of ProxyGroups in config file
    let validSymbols = HashSet<String>()
    for ((pk, _) in proxies) {
        validSymbols.add(pk)
    }
    idx = 0
    for (mapping in groupsConfig) {
        let nameRaw = mapping.get("name")
        if (nameRaw.isNone() || !(nameRaw.getOrThrow() is String)) {
            throw IllegalArgumentException("proxy group ${idx}: missing name")
        }
        let groupName = (nameRaw.getOrThrow() as String).getOrThrow()
        if (groupName == "GLOBAL") {
            hasGlobal = true
        }
        proxyList.add(groupName)
        validSymbols.add(groupName)
        idx += 1
    }

    // check if any loop exists and sort the ProxyGroups
    if (let Some(e) <- proxyGroupsDagSort(groupsConfig)) {
        throw e
    }

    let allProviders = ArrayList<String>()
    // parse and initial providers
    for ((name, mapping) in providersConfig) {
        if (name == provider.ReservedName) {
            throw IllegalArgumentException("can not defined a provider called `${provider.ReservedName}`")
        }

        let pd = try {
            provider.ParseProxyProvider(name, mapping, None)
        } catch (e: Exception) {
            throw IllegalArgumentException("parse proxy provider ${name} error: ${e.message}")
        }

        providersMap.add(name, pd)
        allProviders.add(name)
    }

    let allProxiesArr = allProxies.toArray()
    let allProvidersArr = allProviders.toArray()
    sort(allProxiesArr)
    sort(allProvidersArr)

    // parse proxy group (filter skipped & dangling refs against actual built proxies ∪ group names ∪ builtins)
    idx = 0
    for (mapping in groupsConfig) {
        let groupMapping = if (skippedNames.size > 0) {
            filterSkippedFromGroup(mapping, skippedNames, idx)
        } else {
            mapping
        }
        let hasUse = groupMapping.contains("use")
        let finalMapping = if (!hasUse) {
            if (let Some(pVal) <- groupMapping.get("proxies")) {
                if (pVal is ArrayList<Any>) {
                    let kept = ArrayList<Any>()
                    var pruned: Int64 = 0
                    for (item in (pVal as ArrayList<Any>).getOrThrow()) {
                        if (item is String && validSymbols.contains((item as String).getOrThrow())) {
                            kept.add(item)
                        } else {
                            pruned += 1
                        }
                    }
                    if (pruned > 0) {
                        var fb = false
                        if (kept.size == 0) {
                            kept.add("DIRECT")
                            fb = true
                        }
                        let gm = HashMap<String, Any>()
                        for ((k, v) in groupMapping) {
                            gm.add(k, v)
                        }
                        gm.add("proxies", kept)
                        let gName = match (groupMapping.get("name")) {
                            case Some(v) => if (v is String) { (v as String).getOrThrow() } else { "<unnamed>" }
                            case None => "<unnamed>"
                        }
                        let w = "[Config] proxy group[${idx}] (${gName}) pruned ${pruned} dangling node reference(s)" + (if (fb) { ", fallback DIRECT" } else { "" })
                        log.Warnln(w)
                        let rep = GetLatestReport()
                        rep.prunedGroups.add(raana_clash.PrunedGroupReport(gName, pruned, fb))
                        rep.warnings.add(w)
                        SetLatestReport(rep)
                        gm
                    } else {
                        groupMapping
                    }
                } else {
                    groupMapping
                }
            } else {
                groupMapping
            }
        } else {
            groupMapping
        }
        let group = try {
            outboundgroup.ParseProxyGroup(finalMapping, proxies, providersMap, allProxiesArr, allProvidersArr)
        } catch (e: Exception) {
            throw IllegalArgumentException("proxy group[${idx}]: ${e.message}")
        }

        let groupName = group.Name()
        if (proxies.contains(groupName)) {
            throw IllegalArgumentException("proxy group ${groupName}: the duplicate name")
        }

        proxies.add(groupName, NewProxy(group))
        idx += 1
    }

    let ps = ArrayList<constant.Proxy>()
    for (v in proxyList) {
        let p = (proxies.get(v)).getOrThrow()
        if (p.Type() == constant.AdapterType.Pass || p.Type() == constant.AdapterType.PassRule) {
            continue
        }
        ps.add(p)
    }
    let hc = provider.NewHealthCheck(ps.toArray(), "", UInt64(5000), UInt64(0), true, utils.NewUInt16Ranges(""))
    let pd = provider.NewCompatibleProvider(provider.ReservedName, ps.toArray(), hc)
    providersMap.add(provider.ReservedName, pd)

    if (!hasGlobal) {
        let gco = outboundgroup.GroupCommonOption()
        gco.Name = "GLOBAL"
        let global = outboundgroup.NewSelector(gco, outboundgroup.SelectorOption(),
            (proxies.get("COMPATIBLE")).getOrThrow(), [pd])
        proxies.add("GLOBAL", NewProxy(global))
    }

    // validate dialer-proxy references
    if (let Some(e) <- validateDialerProxies(proxies)) {
        throw e
    }

    return (proxies, providersMap)
}

// parseListeners 解析 listeners 配置段。
