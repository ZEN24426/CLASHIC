package mutsumi_core.tunnel

import std.collection.{ArrayList, HashMap, HashSet}
import std.convert.*

import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_core.component.iface
import mutsumi_contract.constant
import mutsumi_core.engine.EngineInstance

// 系统级代理回环防护（无后台线程，仅在配置写侧拿一次短锁更新表，数据面查询只做集合 contains）。
// 表项按 source 分组：proxy（mixed/port/socks/redir/tproxy）、explicit（显式 inbound listeners）、
// controller-tcp/controller-tls（external-controller）。热重载用同名 source 整体替换，
// 关闭时 Clear。命中条件同时要求：
//   1) 目标端口在当前活跃入站/控制器端口表内；
//   2) 目标主机是 localhost / 回环 / 0.0.0.0 / :: / 本机已绑定地址 / 本机接口地址。
// 本机其他非入站业务/测试端口因端口不在表内而 100% 放行。

class antiLoopBinding {
    let ports: HashSet<UInt16> = HashSet<UInt16>()
    let addrs: HashSet<netip.Addr> = HashSet<netip.Addr>()
}

let antiLoopErrorPrefix: String = "proxy loop detected: "

func alTrim(s: String): String {
    return s.trimAscii()
}

func alNormalizeHost(raw: String): String {
    let s = alTrim(raw)
    if (s.size >= 2 && s.startsWith("[") && s.endsWith("]")) {
        return s[1..s.size - 1]
    }
    return s
}

func alParseHostAddr(raw: String): Option<netip.Addr> {
    var s = alNormalizeHost(raw)
    if (s == "" || s == "*") {
        return None
    }
    // bindAddrs 可能带端口：先尝试 host:port，再按裸 IP
    try {
        let hp = net.SplitHostPort(s)
        s = alNormalizeHost(hp.Host)
    } catch (_: Exception) {
        ()
    }
    if (s == "" || s == "*") {
        return None
    }
    return netip.ParseAddr(s)
}

func alParsePort(text: String): Option<UInt16> {
    let t = alTrim(text)
    if (t == "") {
        return None
    }
    match (Int64.tryParse(t)) {
        case Some(v) =>
            if (v > 0 && v <= 65535) {
                return Some(UInt16(v))
            }
            return None
        case None =>
            return None
    }
}

// UpdateAntiLoopEndpoints：整体替换某个 source 的绑定表。
// endpoints 形如 "127.0.0.1:7890"、"[::1]:7891"、":8080"（也接受逗号分隔串）；
// bindAddrs 形如 "0.0.0.0" / "192.168.1.5" / "[::]" / "192.168.1.5:123"。
public func UpdateAntiLoopEndpoints(source: String, endpoints: Array<String>, bindAddrs: Array<String>): Unit {
    let nb = antiLoopBinding()
    for (ep in endpoints) {
        for (piece in ep.split(",")) {
            let item = alTrim(piece)
            if (item == "") {
                continue
            }
            let (host, portText) = try {
                let hp = net.SplitHostPort(item)
                (hp.Host, hp.Port)
            } catch (_: Exception) {
                ("", "")
            }
            if (portText == "") {
                continue
            }
            match (alParsePort(portText)) {
                case Some(p) =>
                    nb.ports.add(p)
                case None => ()
            }
            match (alParseHostAddr(host)) {
                case Some(a) =>
                    nb.addrs.add(a.Unmap())
                case None => ()
            }
        }
    }
    for (raw in bindAddrs) {
        match (alParseHostAddr(raw)) {
            case Some(a) =>
                nb.addrs.add(a.Unmap())
            case None => ()
        }
    }
    EngineInstance.Default().AntiLoop().Update(source, nb.ports, nb.addrs)
}

// UpdateAntiLoopListeners：收集显式 inbound listeners 的 RawAddress（逗号分隔多地址）并同步。
public func UpdateAntiLoopListeners(source: String, listeners: HashMap<String, constant.InboundListener>): Unit {
    let endpoints = ArrayList<String>()
    for ((_, l) in listeners) {
        let raw = alTrim(l.RawAddress())
        if (raw != "") {
            endpoints.add(raw)
        }
    }
    UpdateAntiLoopEndpoints(source, endpoints.toArray(), Array<String>())
}

public func ClearAntiLoopSource(source: String): Unit {
    EngineInstance.Default().AntiLoop().ClearSource(source)
}

public func ClearAllAntiLoopBindings(): Unit {
    EngineInstance.Default().AntiLoop().ClearAll()
}

public func AntiLoopActivePorts(): Array<UInt16> {
    return EngineInstance.Default().AntiLoop().ActivePorts()
}

func alAddrIsLocalLocked(ip: netip.Addr, portAddrs: HashSet<netip.Addr>): Bool {
    let u = ip.Unmap()
    if (!u.IsValid()) {
        return false
    }
    if (u.IsLoopback() || u.IsUnspecified()) {
        return true
    }
    if (portAddrs.contains(u) || portAddrs.contains(ip)) {
        return true
    }
    let (local, _) = iface.IsLocalIp(u)
    return local
}

public func CheckProxyLoop(host: String, dstIP: netip.Addr, dstPort: UInt16): Option<Exception> {
    if (dstPort == 0) {
        return None
    }
    let (active, allAddrs) = EngineInstance.Default().AntiLoop().FindActivePortAndAddrs(dstPort)
    if (!active) {
        return None
    }

    let hostTrim = alNormalizeHost(host)
    let hostLower = hostTrim.toAsciiLower()
    var label = hostTrim
    var isLocal = false
    if (hostLower == "localhost") {
        isLocal = true
        label = "localhost"
    } else if (hostTrim != "") {
        match (netip.ParseAddr(hostTrim)) {
            case Some(ip) =>
                if (alAddrIsLocalLocked(ip, allAddrs)) {
                    isLocal = true
                    label = ip.Unmap().toString()
                }
            case None => ()
        }
    }
    if (!isLocal && dstIP.IsValid()) {
        let u = dstIP.Unmap()
        if (alAddrIsLocalLocked(u, allAddrs)) {
            isLocal = true
            if (label == "") {
                label = u.toString()
            }
        }
    }
    if (isLocal) {
        let target = if (label == "") { "local" } else { label }
        return Some(Exception("${antiLoopErrorPrefix}${target}:${dstPort} targets local inbound listener"))
    }
    return None
}

public func CheckProxyLoopMetadata(metadata: constant.Metadata): Option<Exception> {
    return CheckProxyLoop(metadata.Host, metadata.DstIP, metadata.DstPort)
}
