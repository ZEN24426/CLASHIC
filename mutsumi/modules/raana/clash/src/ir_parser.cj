package raana_clash

import std.collection.{ArrayList, HashMap, HashSet}
import std.time.MonoTime
import mutsumi_schema.common.json.JsonNull
import mutsumi_schema.common.yaml
import mutsumi_log.log

func isYamlNull(v: Any): Bool {
    if (v is JsonNull) {
        return true
    }
    return false
}

func asString(v: Any): Option<String> {
    if (isYamlNull(v)) {
        return None
    }
    if (v is String) {
        return Some((v as String).getOrThrow())
    }
    if (v is Int64) {
        return Some("${(v as Int64).getOrThrow()}")
    }
    if (v is Bool) {
        return Some("${(v as Bool).getOrThrow()}")
    }
    if (v is Float64) {
        return Some("${(v as Float64).getOrThrow()}")
    }
    return None
}

func asInt64(v: Any, fallback: Int64): Int64 {
    if (isYamlNull(v)) {
        return fallback
    }
    if (v is Int64) {
        return (v as Int64).getOrThrow()
    }
    if (v is Float64) {
        return Int64((v as Float64).getOrThrow())
    }
    if (v is String) {
        return parseIntScalar((v as String).getOrThrow(), fallback)
    }
    return fallback
}

func asBool(v: Any, fallback: Bool): Bool {
    if (isYamlNull(v)) {
        return fallback
    }
    if (v is Bool) {
        return (v as Bool).getOrThrow()
    }
    if (v is Int64) {
        return (v as Int64).getOrThrow() != 0
    }
    if (v is String) {
        return parseBoolScalar((v as String).getOrThrow(), fallback)
    }
    return fallback
}

func parseIntScalar(raw: String, fallback: Int64): Int64 {
    let s = raw.trimAscii()
    if (s.size == 0) {
        return fallback
    }
    let bytes = s.toArray()
    var i: Int64 = 0
    var neg = false
    if (bytes[0] == 45) {
        neg = true
        i = 1
    }
    if (i >= bytes.size) {
        return fallback
    }
    var acc: Int64 = 0
    while (i < bytes.size) {
        let c = bytes[i]
        if (c >= 48 && c <= 57) {
            acc = acc * 10 + Int64(c - 48)
        } else {
            return fallback
        }
        i += 1
    }
    return if (neg) { -acc } else { acc }
}

func parseBoolScalar(raw: String, fallback: Bool): Bool {
    let s = lowerAscii(raw.trimAscii())
    if (s == "true" || s == "yes" || s == "on" || s == "1") {
        return true
    }
    if (s == "false" || s == "no" || s == "off" || s == "0") {
        return false
    }
    return fallback
}

func appendStringList(target: ArrayList<String>, v: Any): Unit {
    if (v is ArrayList<Any>) {
        for (item in (v as ArrayList<Any>).getOrThrow()) {
            if (let Some(s) <- asString(item)) {
                let t = s.trimAscii()
                if (t != "") {
                    target.add(t)
                }
            }
        }
    }
}

func applyGeneralField(gen: GeneralIR, key: String, val: Any): Unit {
    if (isYamlNull(val)) {
        return
    }
    if (key == "port") { gen.port = asInt64(val, gen.port) }
    else if (key == "socks-port") { gen.socksPort = asInt64(val, gen.socksPort) }
    else if (key == "redir-port") { gen.redirPort = asInt64(val, gen.redirPort) }
    else if (key == "tproxy-port") { gen.tproxyPort = asInt64(val, gen.tproxyPort) }
    else if (key == "mixed-port") { gen.mixedPort = asInt64(val, gen.mixedPort) }
    else if (key == "allow-lan") { gen.allowLan = asBool(val, gen.allowLan) }
    else if (key == "bind-address") { if (let Some(s) <- asString(val)) { gen.bindAddress = s } }
    else if (key == "mode") { if (let Some(s) <- asString(val)) { gen.mode = lowerAscii(s) } }
    else if (key == "log-level") { if (let Some(s) <- asString(val)) { gen.logLevel = lowerAscii(s) } }
    else if (key == "ipv6") { gen.ipv6 = asBool(val, gen.ipv6) }
    else if (key == "unified-delay") { gen.unifiedDelay = asBool(val, gen.unifiedDelay) }
    else if (key == "tcp-concurrent") { gen.tcpConcurrent = asBool(val, gen.tcpConcurrent) }
    else if (key == "find-process-mode") { if (let Some(s) <- asString(val)) { gen.findProcessMode = lowerAscii(s) } }
    else if (key == "external-controller") { if (let Some(s) <- asString(val)) { gen.externalController = s } }
    else if (key == "external-controller-tls") { if (let Some(s) <- asString(val)) { gen.externalControllerTls = s } }
    else if (key == "external-controller-unix") { if (let Some(s) <- asString(val)) { gen.externalControllerUnix = s } }
    else if (key == "secret") { if (let Some(s) <- asString(val)) { gen.secret = s } }
    else if (key == "interface-name") { if (let Some(s) <- asString(val)) { gen.interfaceName = s } }
    else if (key == "routing-mark") { gen.routingMark = asInt64(val, gen.routingMark) }
}

func parseProxyNode(m: HashMap<String, Any>): ProxyIR {
    let p = ProxyIR()
    for ((k, v) in m) {
        if (k == "<<" || isYamlNull(v)) {
            continue
        }
        let lk = lowerAscii(k)
        if (lk == "name") { if (let Some(s) <- asString(v)) { p.name = s.trimAscii() } }
        else if (lk == "type") { if (let Some(s) <- asString(v)) { p.proxyType = lowerAscii(s.trimAscii()) } }
        else if (lk == "server") { if (let Some(s) <- asString(v)) { p.server = s.trimAscii() } }
        else if (lk == "port") { p.port = asInt64(v, p.port) }
        else if (lk == "network") { if (let Some(s) <- asString(v)) { p.network = lowerAscii(s.trimAscii()) } }
        else if (lk == "tls") { p.tls = asBool(v, p.tls) }
        else if (lk == "udp") { p.udp = asBool(v, p.udp) }
        else if (lk == "sni" || lk == "servername") { if (let Some(s) <- asString(v)) { p.sni = s.trimAscii() } }
        else if (lk == "skip-cert-verify") { p.skipCertVerify = asBool(v, p.skipCertVerify) }
        else if (lk == "uuid") { if (let Some(s) <- asString(v)) { p.uuid = s.trimAscii() } }
        else if (lk == "password") { if (let Some(s) <- asString(v)) { p.password = s } }
        else if (lk == "cipher") { if (let Some(s) <- asString(v)) { p.cipher = s.trimAscii() } }
        else {
            p.extras.add(k, v)
        }
    }
    return p
}

func parseProxyGroupNode(m: HashMap<String, Any>): ProxyGroupIR {
    let g = ProxyGroupIR()
    for ((k, v) in m) {
        if (k == "<<" || isYamlNull(v)) {
            continue
        }
        let lk = lowerAscii(k)
        if (lk == "name") { if (let Some(s) <- asString(v)) { g.name = s.trimAscii() } }
        else if (lk == "type") { if (let Some(s) <- asString(v)) { g.groupType = lowerAscii(s.trimAscii()) } }
        else if (lk == "url") { if (let Some(s) <- asString(v)) { g.url = s.trimAscii() } }
        else if (lk == "interval") { g.interval = asInt64(v, g.interval) }
        else if (lk == "tolerance") { g.tolerance = asInt64(v, g.tolerance) }
        else if (lk == "lazy") { g.lazy = asBool(v, g.lazy) }
        else if (lk == "strategy") { if (let Some(s) <- asString(v)) { g.strategy = s.trimAscii() } }
        else if (lk == "hidden") { g.hidden = asBool(v, g.hidden) }
        else if (lk == "proxies") { appendStringList(g.proxies, v) }
        else if (lk == "use") { appendStringList(g.use, v) }
    }
    return g
}

func applyDnsMap(dns: DnsIR, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { dns.enable = asBool(v, dns.enable) }
        else if (lk == "ipv6") { dns.ipv6 = asBool(v, dns.ipv6) }
        else if (lk == "listen") { if (let Some(s) <- asString(v)) { dns.listen = s } }
        else if (lk == "enhanced-mode") { if (let Some(s) <- asString(v)) { dns.enhancedMode = lowerAscii(s) } }
        else if (lk == "fake-ip-range") { if (let Some(s) <- asString(v)) { dns.fakeIpRange = s } }
        else if (lk == "fake-ip-range6") { if (let Some(s) <- asString(v)) { dns.fakeIpRange6 = s } }
        else if (lk == "respect-rules") { dns.respectRules = asBool(v, dns.respectRules) }
        else if (lk == "use-hosts") { dns.useHosts = asBool(v, dns.useHosts) }
        else if (lk == "use-system-hosts") { dns.useSystemHosts = asBool(v, dns.useSystemHosts) }
        else if (lk == "ipv6-timeout") { dns.ipv6Timeout = asInt64(v, dns.ipv6Timeout) }
        else if (lk == "nameserver") { appendStringList(dns.nameserver, v) }
        else if (lk == "fallback") { appendStringList(dns.fallback, v) }
        else if (lk == "default-nameserver") { appendStringList(dns.defaultNameserver, v) }
        else if (lk == "fake-ip-filter") { appendStringList(dns.fakeIpFilter, v) }
    }
}

func applyTunMap(tun: TunIR, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { tun.enable = asBool(v, tun.enable) }
        else if (lk == "stack") { if (let Some(s) <- asString(v)) { tun.stack = lowerAscii(s) } }
        else if (lk == "device") { if (let Some(s) <- asString(v)) { tun.device = s } }
        else if (lk == "auto-route") { tun.autoRoute = asBool(v, tun.autoRoute) }
        else if (lk == "auto-redirect") { tun.autoRedirect = asBool(v, tun.autoRedirect) }
        else if (lk == "auto-detect-interface") { tun.autoDetectInterface = asBool(v, tun.autoDetectInterface) }
        else if (lk == "mtu") { tun.mtu = asInt64(v, tun.mtu) }
        else if (lk == "strict-route") { tun.strictRoute = asBool(v, tun.strictRoute) }
        else if (lk == "dns-hijack") { appendStringList(tun.dnsHijack, v) }
    }
}

func applySnifferMap(sn: SnifferIR, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { sn.enable = asBool(v, sn.enable) }
        else if (lk == "force-dns-mapping") { sn.forceDnsMapping = asBool(v, sn.forceDnsMapping) }
        else if (lk == "parse-pure-ip") { sn.parsePureIp = asBool(v, sn.parsePureIp) }
        else if (lk == "override-destination") { sn.overrideDestination = asBool(v, sn.overrideDestination) }
        else if (lk == "force-domain") { appendStringList(sn.forceDomain, v) }
        else if (lk == "skip-domain") { appendStringList(sn.skipDomain, v) }
    }
}

func finalizeProxy(node: ProxyIR, ir: ClashIR, proxyIdx: Int64): Int64 {
    ir.report.totalProxies += 1
    let dispName = if (node.name == "") { "<unnamed>" } else { node.name }
    if (node.proxyType == "vless" && (node.network == "xhttp" || node.network == "splithttp")) {
        if (node.name != "") {
            ir.skippedProxyNames.add(node.name)
        }
        let reason = "vless outbound network ${node.network} is not supported"
        let w = "[raana_clash] skip unsupported proxy ${proxyIdx} (${dispName}): ${reason}"
        ir.warnings.add(w)
        ir.report.warnings.add(w)
        ir.report.skippedProxies.add(SkippedProxyReport(proxyIdx, dispName, node.proxyType, reason))
        log.Warnln(w)
    } else {
        ir.proxies.add(node)
        ir.report.acceptedProxies += 1
    }
    return proxyIdx + 1
}

// Single-pass strongly-typed ClashIR builder over the repository's standard YAML AST parser
// (zero whole-document structure.Decoder reflection, full YAML 1.2 block/flow/anchor/null support).
public func parseClashIR(buf: Array<Byte>): (Option<ClashIR>, Option<Exception>) {
    let t0 = MonoTime.now()
    if (buf.size == 0) {
        return (None, Some(Exception("empty yaml config")))
    }
    let rawText = stripUtf8BomAndNormalizeEol(buf)
    if (rawText.startsWith(AgeArmorHeader)) {
        return (None, Some(Exception("decrypt config error: age decrypt not supported")))
    }
    // Strip YAML directive lines (e.g. %YAML 1.2) which mutsumi_schema.common.yaml does not consume.
    let cleanedSb = StringBuilder()
    var skippingDirectives = true
    for (ln in rawText.split("\n")) {
        let tr = ln.trimAscii()
        if (skippingDirectives && tr.startsWith("%")) {
            continue
        }
        if (tr.size > 0) {
            skippingDirectives = false
        }
        cleanedSb.append(ln)
        cleanedSb.append("\n")
    }
    let text = cleanedSb.toString()

    let rootAny: Any
    try {
        rootAny = yaml.Unmarshal(text)
    } catch (e: Exception) {
        return (None, Some(Exception("yaml syntax error: ${e.message}")))
    }

    if (isYamlNull(rootAny)) {
        return (Some(ClashIR()), None)
    }
    if (!(rootAny is HashMap<String, Any>)) {
        return (None, Some(Exception("yaml syntax error: expected mapping at document root")))
    }
    let root = (rootAny as HashMap<String, Any>).getOrThrow()

    let ir = ClashIR()
    var proxyIdx: Int64 = 0

    for ((rawKey, val) in root) {
        var onlyColons = (rawKey.size > 0)
        for (kb in rawKey.toArray()) {
            if (kb != 58) {
                onlyColons = false
                break
            }
        }
        if (onlyColons) {
            return (None, Some(Exception("yaml syntax error: invalid top-level key '${rawKey}'")))
        }
        let (key, renamed) = mapLegacyTopLevelKey(rawKey)
        if (renamed) {
            ir.normalizedAliases.add("${rawKey}->${key}")
        }
        if (isYamlNull(val)) {
            continue
        }
        if (key == "rules") {
            appendStringList(ir.rules, val)
        } else if (key == "proxies") {
            if (val is ArrayList<Any>) {
                for (item in (val as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        let node = parseProxyNode((item as HashMap<String, Any>).getOrThrow())
                        proxyIdx = finalizeProxy(node, ir, proxyIdx)
                    }
                }
            }
        } else if (key == "proxy-groups") {
            if (val is ArrayList<Any>) {
                for (item in (val as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        ir.proxyGroups.add(parseProxyGroupNode((item as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        } else if (key == "dns") {
            if (val is HashMap<String, Any>) {
                applyDnsMap(ir.dns, (val as HashMap<String, Any>).getOrThrow())
            }
        } else if (key == "tun") {
            if (val is HashMap<String, Any>) {
                applyTunMap(ir.tun, (val as HashMap<String, Any>).getOrThrow())
            }
        } else if (key == "sniffer") {
            if (val is HashMap<String, Any>) {
                applySnifferMap(ir.sniffer, (val as HashMap<String, Any>).getOrThrow())
            }
        } else if (key == "hosts") {
            if (val is HashMap<String, Any>) {
                for ((hk, hv) in (val as HashMap<String, Any>).getOrThrow()) {
                    if (let Some(s) <- asString(hv)) {
                        ir.hosts.add(HostEntryIR(hk, s))
                    }
                }
            }
        } else {
            applyGeneralField(ir.general, key, val)
        }
    }

    // Prune skipped proxy references, dangling references, self-refs, duplicates, and break cycles.
    sanitizeProxyGroupsAndBreakCycles(ir)

    ir.report.parseDurationUs = (MonoTime.now() - t0).toNanoseconds() / 1000
    return (Some(ir), None)
}

func dfsBreakGroupCycles(
    name: String,
    groupMap: HashMap<String, ProxyGroupIR>,
    state: HashMap<String, Int64>,
    ir: ClashIR
): Unit {
    state.add(name, 1) // visiting
    if (let Some(cur) <- groupMap.get(name)) {
        let kept = ArrayList<String>()
        var removedCount: Int64 = 0
        for (ref in cur.proxies) {
            if (groupMap.contains(ref)) {
                let st = state.get(ref) ?? 0
                if (st == 1) {
                    removedCount += 1
                    let w = "[raana_clash] break ProxyGroup cycle: removed '${ref}' from '${name}'"
                    ir.warnings.add(w)
                    ir.report.warnings.add(w)
                    log.Warnln(w)
                    continue
                }
                if (st == 0) {
                    dfsBreakGroupCycles(ref, groupMap, state, ir)
                }
            }
            kept.add(ref)
        }
        if (removedCount > 0) {
            var fallbackDirect = false
            if (kept.size == 0) {
                kept.add("DIRECT")
                fallbackDirect = true
                let w = "[raana_clash] proxy group '${name}' became empty after cycle breaking, falling back to DIRECT"
                ir.warnings.add(w)
                ir.report.warnings.add(w)
                log.Warnln(w)
            }
            ir.report.prunedGroups.add(PrunedGroupReport(name, removedCount, fallbackDirect))
            cur.proxies = kept
        }
    }
    state.add(name, 2) // done
}

func sanitizeProxyGroupsAndBreakCycles(ir: ClashIR): Unit {
    // 0. Build full valid symbol table: acceptedProxies ∪ allGroupNames ∪ built-in outbounds.
    let validSymbols = HashSet<String>()
    validSymbols.add("DIRECT")
    validSymbols.add("REJECT")
    validSymbols.add("REJECT-DROP")
    validSymbols.add("COMPATIBLE")
    validSymbols.add("PASS")
    validSymbols.add("PASS-RULE")
    for (p in ir.proxies) {
        if (p.name != "") {
            validSymbols.add(p.name)
        }
    }
    let groupMap = HashMap<String, ProxyGroupIR>()
    for (g in ir.proxyGroups) {
        if (g.name != "" && !groupMap.contains(g.name)) {
            groupMap.add(g.name, g)
            validSymbols.add(g.name)
        }
    }

    // 1. Deduplicate, remove self-references, skipped refs, and dangling refs (preserving order).
    for (g in ir.proxyGroups) {
        if (g.proxies.size > 0) {
            let seen = HashSet<String>()
            let kept = ArrayList<String>()
            var removed: Int64 = 0
            let hasProviders = (g.use.size > 0)
            for (ref in g.proxies) {
                if (ref == g.name && g.name != "") {
                    removed += 1
                    let w = "[raana_clash] remove self-reference '${ref}' from ProxyGroup '${g.name}'"
                    ir.warnings.add(w)
                    ir.report.warnings.add(w)
                    log.Warnln(w)
                    continue
                }
                if (ir.skippedProxyNames.contains(ref)) {
                    removed += 1
                    let w = "[raana_clash] prune skipped proxy '${ref}' from ProxyGroup '${g.name}'"
                    ir.warnings.add(w)
                    ir.report.warnings.add(w)
                    log.Warnln(w)
                    continue
                }
                if (!hasProviders && !validSymbols.contains(ref)) {
                    removed += 1
                    let w = "[raana_clash] prune dangling ref '${ref}' from ProxyGroup '${g.name}'"
                    ir.warnings.add(w)
                    ir.report.warnings.add(w)
                    log.Warnln(w)
                    continue
                }
                if (seen.contains(ref)) {
                    continue
                }
                seen.add(ref)
                kept.add(ref)
            }
            if (removed > 0) {
                var fallbackDirect = false
                if (kept.size == 0) {
                    kept.add("DIRECT")
                    fallbackDirect = true
                }
                ir.report.prunedGroups.add(PrunedGroupReport(g.name, removed, fallbackDirect))
            }
            g.proxies = kept
        }
    }

    // 2. Break any remaining directed cycles deterministically using 3-color DFS (diamond-safe).
    let state = HashMap<String, Int64>()
    for (g in ir.proxyGroups) {
        if (g.name != "" && (state.get(g.name) ?? 0) == 0) {
            dfsBreakGroupCycles(g.name, groupMap, state, ir)
        }
    }
}
