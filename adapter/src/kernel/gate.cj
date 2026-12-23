package clashic_adapter.kernel

import std.collection.ArrayList

// 配置硬闸：fail-closed，只拒绝、不静默改写。
// 依据 docs/mutsumi-ohos-gaps.md：B-5（内核 iptablesFailed 走 env.exit(2)，会杀死宿主进程）、
// P-1（OHOS 应用沙箱无 iptables / iproute2 / NET_ADMIN）、G-2（TUN fd 只允许一条注入路径）。

public enum FindingKind {
    | Reject
    | Warn
}

public class GateFinding {
    public let Kind: FindingKind
    public let Key: String
    public let LineNo: Int64
    public let Reason: String

    init(kind: FindingKind, key: String, line: Int64, reason: String) {
        Kind = kind
        Key = key
        LineNo = line
        Reason = reason
    }
}

public class GateReport {
    public let Findings: ArrayList<GateFinding> = ArrayList<GateFinding>()

    public func rejected(): Bool {
        for (f in Findings) {
            match (f.Kind) {
                case FindingKind.Reject => return true
                case _ => ()
            }
        }
        return false
    }

    public func summary(): String {
        var rejects = 0
        var warns = 0
        for (f in Findings) {
            match (f.Kind) {
                case FindingKind.Reject => rejects += 1
                case _ => warns += 1
            }
        }
        return "硬闸：拒绝 ${rejects} 项，告警 ${warns} 项"
    }
}

// GatePolicy：Linux 宿主允许自建 /dev/net/tun；OHOS 只接受外部 fd。
public class GatePolicy {
    public let OnDevice: Bool
    // ForceTunDisable：宿主会在 Start 的 options 里把 tun.enable 强制改写为 false
    // （OHOS 侧由适配层显式关闭，避免 ApplyConfig 打开 /dev/net/tun）。
    public let ForceTunDisable: Bool

    public init(onDevice!: Bool = true, forceTunDisable!: Bool = false) {
        OnDevice = onDevice
        ForceTunDisable = forceTunDisable
    }
}

func leadingSpaces(s: String): Int64 {
    var n: Int64 = 0
    let b = s.toArray()
    while (n < b.size) {
        if (b[n] == UInt8(32)) {
            n += 1
        } else {
            break
        }
    }
    return n
}

// 取 "key: value" 的键与值（去行尾注释、去引号），非键值行返回 None。
func keyValue(line: String): Option<(String, String)> {
    let t = if (line.startsWith("- ")) { line[2..] } else { line }
    if (let Some(idx) <- t.indexOf(":")) {
        let key = t[0..idx].trimAscii()
        var val = t[idx + 1..].trimAscii()
        if (let Some(hash) <- val.indexOf(" #")) {
            val = val[0..hash].trimAscii()
        }
        if (val.startsWith("\"") && val.endsWith("\"") && val.size >= 2) {
            val = val[1..val.size - 1]
        } else if (val.startsWith("'") && val.endsWith("'") && val.size >= 2) {
            val = val[1..val.size - 1]
        }
        if (key == "") {
            return None
        }
        return Some((key, val))
    }
    return None
}

func portSet(v: String): Bool {
    if (v == "" || v == "0" || v == "false" || v == "~") {
        return false
    }
    return true
}

// gateConfig：在把配置交给内核之前跑一遍。返回的报告里有任何 Reject 都不得继续。
public func gateConfig(text: String, policy: GatePolicy): GateReport {
    let report = GateReport()
    var topKey = ""
    var lineNo: Int64 = 0
    for (line in text.split("\n")) {
        lineNo += 1
        if (leadingSpaces(line) == 0 && !line.startsWith(" ") && !line.startsWith("\t")) {
            if (let Some((k, _)) <- keyValue(line)) {
                topKey = k
            }
        }
        if (let Some((k, v)) <- keyValue(line)) {
            // 一律先拒"让内核起外部进程 / 动 netfilter"的项：B-5 + P-1。
            if (k == "post-up" || k == "post-down") {
                if (v != "") {
                    report.Findings.add(GateFinding(FindingKind.Reject, k, lineNo,
                        "会让内核执行外部命令；OHOS 沙箱与嵌入宿主都不允许（P-1）"))
                }
            }
            if (k == "tproxy-port" && portSet(v)) {
                report.Findings.add(GateFinding(FindingKind.Reject, k, lineNo,
                    "TPROXY 需要 iptables + NET_ADMIN，触发内核 env.exit(2) 会杀死宿主（B-5/P-1）"))
            }
            if (topKey == "tun") {
                if (k == "file-descriptor" && portSet(v)) {
                    report.Findings.add(GateFinding(FindingKind.Reject, k, lineNo,
                        "TUN fd 由适配层独占注入（attachTun），配置里再给一份会造成两条路径互相覆盖（G-2）"))
                }
                if (k == "enable" && v == "true" && policy.OnDevice) {
                    if (policy.ForceTunDisable) {
                        report.Findings.add(GateFinding(FindingKind.Warn, k, lineNo,
                            "tun.enable=true 将在启动 options 中被强制改写为 false；fd 只走 attachTun（§1.1）"))
                    } else {
                        report.Findings.add(GateFinding(FindingKind.Reject, k, lineNo,
                            "设备侧 tun.enable=true 会让 ApplyConfig 去 open /dev/net/tun；必须置 false，fd 走 attachTun（§1.1）"))
                    }
                }
                if ((k == "mtu" || k == "address" || k == "dns") && v != "") {
                    report.Findings.add(GateFinding(FindingKind.Warn, k, lineNo,
                        "地址/MTU/路由由 VpnExtension 决定，内核侧同名字段不生效（G-5）"))
                }
            }
            if (topKey == "dns" && k == "system-dns" && v == "true") {
                report.Findings.add(GateFinding(FindingKind.Warn, k, lineNo,
                    "沙箱读不到 /etc/resolv.conf，内核会静默退到硬编码公网 DNS；应由扩展交接 DnsServers（P-2）"))
            }
            if (k == "interface-name" || k == "default-interface") {
                if (v != "") {
                    report.Findings.add(GateFinding(FindingKind.Warn, k, lineNo,
                        "SO_BINDTODEVICE / SO_MARK 在沙箱不可用，绑卡类规则会静默降级（P-1/G-5）"))
                }
            }
        }
    }
    return report
}
