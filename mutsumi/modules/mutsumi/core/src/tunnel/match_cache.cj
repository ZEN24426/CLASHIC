package mutsumi_core.tunnel

// 代际 Rule Match LRU 热缓存：零后台线程、有界、线程安全。
//
// 缓存的是"这一代规则表下，这份 metadata 的扫描定案"，不含代理对象——
// 代理表可以随时被 UpdateProxies 换掉，命中时按 adapter 名重新查当前快照。
//
// 正确性三件套：
//   ① 键覆盖影响路由结果的**全部**维度（归一化 host、目的/源 IP 与端口、网络、
//      入站名/类型/用户、进程名/路径/uid、DSCP、rematch 名、子表名），并带
//      ruleGen 与 GeoDB 两代代号；
//   ② 命中时先把扫描期发生过的副作用（ResolveIP / FindProcess）重放一遍，再把
//      metadata 的落点与入缓存时记录的落点逐项比对——不一致（例如 DNS 这次解析
//      出了别的 IP）即视为未命中并整表重扫，绝不返回陈旧路由；
//   ③ 命中后仍按当前快照重跑 adapter 查表 + Pass/Rematch 展开 + UDP 支持判定，
//      任何一项与入缓存时不同即回退整表重扫。
import std.collection.HashMap
import std.sync.Mutex

import mutsumi_base.common.netip
import mutsumi_contract.constant

public class MatchCacheEntry {
    public let miss: Bool
    public let rule: Option<constant.Rule>
    public let adapterName: String
    public let didResolve: Bool
    public let didFindProcess: Bool
    public let dstIP: netip.Addr
    public let process: String
    public let processPath: String
    public let uid: UInt32

    public init(miss: Bool, rule: Option<constant.Rule>, adapterName: String, didResolve: Bool,
        didFindProcess: Bool, dstIP: netip.Addr, process: String, processPath: String, uid: UInt32) {
        this.miss = miss
        this.rule = rule
        this.adapterName = adapterName
        this.didResolve = didResolve
        this.didFindProcess = didFindProcess
        this.dstIP = dstIP
        this.process = process
        this.processPath = processPath
        this.uid = uid
    }

    // sameLanding：重放副作用后，metadata 落点是否与入缓存时一致。
    public func sameLanding(metadata: constant.Metadata): Bool {
        if (metadata.DstIP != dstIP) {
            return false
        }
        if (metadata.Process != process) {
            return false
        }
        if (metadata.ProcessPath != processPath) {
            return false
        }
        return metadata.Uid == uid
    }
}

public class MatchCache {
    private let cap: Int64
    private let mu: Mutex
    private let map: HashMap<String, Int64>
    private let keys: Array<String>
    private let slots: Array<Option<MatchCacheEntry>>
    private let prev: Array<Int64>
    private let next: Array<Int64>
    private var head: Int64
    private var tail: Int64
    private var filled: Int64

    public init(capacity: Int64) {
        this.cap = capacity
        this.mu = Mutex()
        this.map = HashMap<String, Int64>()
        this.keys = Array<String>(capacity, repeat: "")
        this.slots = Array<Option<MatchCacheEntry>>(capacity, repeat: None)
        this.prev = Array<Int64>(capacity, repeat: -1)
        this.next = Array<Int64>(capacity, repeat: -1)
        this.head = -1
        this.tail = -1
        this.filled = 0
    }

    public func capacity(): Int64 {
        return cap
    }

    public func size(): Int64 {
        mu.lock()
        let n = map.size
        mu.unlock()
        return n
    }

    public func clear(): Unit {
        mu.lock()
        map.clear()
        var i: Int64 = 0
        while (i < cap) {
            slots[i] = None
            prev[i] = -1
            next[i] = -1
            i += 1
        }
        head = -1
        tail = -1
        filled = 0
        mu.unlock()
    }

    public func get(key: String): Option<MatchCacheEntry> {
        mu.lock()
        var out: Option<MatchCacheEntry> = None
        match (map.get(key)) {
            case Some(slot) =>
                touch(slot)
                out = slots[slot]
            case None => ()
        }
        mu.unlock()
        return out
    }

    public func put(key: String, entry: MatchCacheEntry): Unit {
        mu.lock()
        match (map.get(key)) {
            case Some(slot) =>
                slots[slot] = Some(entry)
                touch(slot)
            case None =>
                var slot: Int64 = 0
                if (filled < cap) {
                    slot = filled
                    filled += 1
                } else {
                    slot = tail // 淘汰最久未用
                    map.remove(keys[slot])
                    unlink(slot)
                }
                keys[slot] = key
                slots[slot] = Some(entry)
                map.add(key, slot)
                pushFront(slot)
        }
        mu.unlock()
    }

    private func touch(slot: Int64): Unit {
        if (head == slot) {
            return
        }
        unlink(slot)
        pushFront(slot)
    }

    private func unlink(slot: Int64): Unit {
        let p = prev[slot]
        let n = next[slot]
        if (p >= 0) {
            next[p] = n
        } else if (head == slot) {
            head = n
        }
        if (n >= 0) {
            prev[n] = p
        } else if (tail == slot) {
            tail = p
        }
        prev[slot] = -1
        next[slot] = -1
    }

    private func pushFront(slot: Int64): Unit {
        prev[slot] = -1
        next[slot] = head
        if (head >= 0) {
            prev[head] = slot
        }
        head = slot
        if (tail < 0) {
            tail = slot
        }
    }
}

func appendField(sb: StringBuilder, s: String): Unit {
    sb.append("${s.size}:")
    sb.append(s)
}

func appendAddr(sb: StringBuilder, a: netip.Addr): Unit {
    if (!a.IsValid()) {
        sb.append("-;")
        return
    }
    if (a.Is4()) {
        sb.append("4;")
    } else {
        sb.append("6;")
    }
    sb.append("${a.RawHi()};${a.RawLo()};")
}

// buildMatchCacheKey：把影响路由结果的全部维度压成一条无歧义键（字符串字段带长度前缀）。
public func buildMatchCacheKey(metadata: constant.Metadata, ruleGen: Int64, providerGen: Int64,
    geoSiteGen: Int64, geoIPGen: Int64): String {
    let sb = StringBuilder()
    sb.append("${ruleGen};${providerGen};${geoSiteGen};${geoIPGen};")
    appendField(sb, metadata.SpecialRules)
    appendField(sb, metadata.RuleHostLower())
    appendAddr(sb, metadata.DstIP)
    appendAddr(sb, metadata.SrcIP)
    sb.append("${metadata.DstPort};${metadata.SrcPort};${metadata.InPort};")
    sb.append("${metadata.NetWork.toString()};${metadata.Type.toString()};")
    appendField(sb, metadata.InName)
    appendField(sb, metadata.InUser)
    appendField(sb, metadata.Process)
    appendField(sb, metadata.ProcessPath)
    sb.append("${metadata.Uid};${metadata.DSCP};")
    appendField(sb, metadata.RematchName)
    return sb.toString()
}
