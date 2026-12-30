package raana_clash

import std.collection.{ArrayList, HashSet}
import mutsumi_contract.ProxyGroupSpec

public let AgeArmorHeader: String = "-----BEGIN AGE ENCRYPTED FILE-----"

// Strip UTF-8 BOM (if present) and normalize CRLF line endings to LF.
public func stripUtf8BomAndNormalizeEol(buf: Array<Byte>): String {
    let cleanBuf = if (buf.size >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF) {
        buf[3..buf.size]
    } else {
        buf
    }
    return String.fromUtf8(cleanBuf).replace("\r\n", "\n")
}

func lowerAscii(s: String): String {
    let bytes = s.toArray()
    let out = Array<Byte>(bytes.size, repeat: 0)
    var i: Int64 = 0
    while (i < bytes.size) {
        let b = bytes[i]
        out[i] = if (b >= 65 && b <= 90) { b + 32 } else { b }
        i += 1
    }
    return String.fromUtf8(out)
}

func mapLegacyTopLevelKey(key: String): (String, Bool) {
    let lk = lowerAscii(key.trimAscii())
    if (key == "Proxy" || lk == "proxy") {
        return ("proxies", key != "proxies")
    }
    if (key == "Proxy Group" || lk == "proxy group" || lk == "proxy_groups") {
        return ("proxy-groups", key != "proxy-groups")
    }
    if (key == "Rule" || lk == "rule") {
        return ("rules", key != "rules")
    }
    if (lk == "mixed_port") {
        return ("mixed-port", key != "mixed-port")
    }
    if (lk == "external_controller") {
        return ("external-controller", key != "external-controller")
    }
    if (lk == "allow_lan") {
        return ("allow-lan", key != "allow-lan")
    }
    if (lk == "log_level") {
        return ("log-level", key != "log-level")
    }
    return (key, false)
}

// Remove skipped node references from a strongly-typed ProxyGroupSpec.
// Falls back to ["DIRECT"] if the group would otherwise become empty.
public func filterSkippedFromGroup(group: ProxyGroupSpec, skippedNames: HashSet<String>, groupIdx: Int64): Option<String> {
    if (skippedNames.size == 0 || group.proxies.size == 0) {
        return None
    }
    let groupName = if (group.name == "") { "<unnamed>" } else { group.name }
    let kept = ArrayList<String>()
    let originalCount = group.proxies.size
    var removedCount: Int64 = 0
    for (s in group.proxies) {
        if (skippedNames.contains(s)) {
            removedCount += 1
        } else {
            kept.add(s)
        }
    }
    if (removedCount == 0) {
        return None
    }
    let warnMsg = if (kept.size == 0 && originalCount > 0) {
        kept.add("DIRECT")
        "[raana_clash] proxy group[${groupIdx}] (${groupName}) became empty after skipping ${removedCount} unsupported node(s), falling back to DIRECT"
    } else {
        "[raana_clash] proxy group[${groupIdx}] (${groupName}) pruned ${removedCount} skipped node reference(s)"
    }
    group.proxies = kept
    return Some(warnMsg)
}
