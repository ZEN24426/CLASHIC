package mutsumi_core.dns

@When[os != "Windows"]
import mutsumi_base.common.netip
@When[os != "Windows"]
import raana_pal as raana
@When[os != "Windows"]
import std.collection.ArrayList
@When[os != "Windows"]
import std.fs

@When[os != "Windows"]
const resolvConf: String = "/etc/resolv.conf"

// dnsReadConfig 优先读取宿主注入 DNS（Android 无 /etc/resolv.conf）；
// 未注入时读取 /etc/resolv.conf 的 nameserver（对照 Go system_posix.go）。
@When[os != "Windows"]
func dnsReadConfig(): (Array<String>, Option<Exception>) {
    let injected = raana.getSystemDnsServers()
    if (injected.size > 0) {
        return (injected, None)
    }
    let content: String
    try {
        let raw = fs.File.readFrom(resolvConf)
        content = String.fromUtf8(raw)
    } catch (_: Exception) {
        return (Array<String>(), None)
    }

    let servers = ArrayList<String>()
    for (rawLine in content.split("\n")) {
        let line = rawLine
        let lb = line.toArray()
        if (lb.size > 0 && (lb[0] == 59 || lb[0] == 35)) {
            // ';' 或 '#' 开头：注释
            continue
        }
        let f = fields(line)
        if (f.size < 1) {
            continue
        }
        if (f[0] == "nameserver") { // add one name server
            if (f.size > 1) {
                match (netip.ParseAddr(f[1])) {
                    case Some(addr) =>
                        servers.add(addr.toString())
                    case None =>
                        ()
                }
            }
        }
    }
    return (servers.toArray(), None)
}
