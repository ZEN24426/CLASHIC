package raana_clash

import std.collection.{ArrayList, HashMap, HashSet}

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

func getStringField(m: HashMap<String, Any>, key: String): String {
    match (m.get(key)) {
        case Some(v) =>
            if (v is String) {
                return (v as String).getOrThrow()
            }
        case None => ()
    }
    return ""
}

// Remove skipped node references from a proxy-group HashMap while preserving container type.
// Falls back to ["DIRECT"] if the group would otherwise become empty.
public func filterSkippedFromGroup(mapping: HashMap<String, Any>, skippedNames: HashSet<String>, groupIdx: Int64): (HashMap<String, Any>, Option<String>) {
    if (skippedNames.size == 0) {
        return (mapping, None)
    }
    let rawList = mapping.get("proxies")
    if (rawList.isNone()) {
        return (mapping, None)
    }
    let groupName = { =>
        let n = getStringField(mapping, "name")
        if (n == "") { "<unnamed>" } else { n }
    }()
    let kept = ArrayList<Any>()
    var originalCount: Int64 = 0
    var removedCount: Int64 = 0
    match (rawList.getOrThrow()) {
        case arr: Array<Any> =>
            originalCount = arr.size
            for (elem in arr) {
                if (elem is String && skippedNames.contains((elem as String).getOrThrow())) {
                    removedCount += 1
                } else {
                    kept.add(elem)
                }
            }
        case list: ArrayList<Any> =>
            originalCount = list.size
            for (elem in list) {
                if (elem is String && skippedNames.contains((elem as String).getOrThrow())) {
                    removedCount += 1
                } else {
                    kept.add(elem)
                }
            }
        case sarr: Array<String> =>
            originalCount = sarr.size
            for (s in sarr) {
                if (skippedNames.contains(s)) {
                    removedCount += 1
                } else {
                    kept.add(s)
                }
            }
        case _ =>
            return (mapping, None)
    }
    if (removedCount == 0) {
        return (mapping, None)
    }
    let out = HashMap<String, Any>()
    for ((k, v) in mapping) {
        out.add(k, v)
    }
    let warnMsg = if (kept.size == 0 && originalCount > 0) {
        kept.add("DIRECT")
        "[raana_clash] proxy group[${groupIdx}] (${groupName}) became empty after skipping ${removedCount} unsupported node(s), falling back to DIRECT"
    } else {
        "[raana_clash] proxy group[${groupIdx}] (${groupName}) pruned ${removedCount} skipped node reference(s)"
    }
    match (rawList.getOrThrow()) {
        case _: ArrayList<Any> =>
            out.add("proxies", kept)
        case _: Array<String> =>
            let sList = ArrayList<String>()
            for (elem in kept) {
                if (elem is String) {
                    sList.add((elem as String).getOrThrow())
                }
            }
            out.add("proxies", sList.toArray())
        case _ =>
            out.add("proxies", kept.toArray())
    }
    return (out, Some(warnMsg))
}
