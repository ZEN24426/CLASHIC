package mutsumi_core.rules.accel

// 紧凑域名基数树：按"反序字节"建路径压缩树（单子节点链合并成一条边标签），
// 避免深层链式节点造成的内存膨胀。
//
// 语义与 rules/common/domain.cj 逐字对齐：
//   - exact（DOMAIN）：host == payload；
//   - suffix（DOMAIN-SUFFIX）：host == payload 或 host 以 "." + payload 结尾。
//
// 每个节点保存落在该节点上的**全部**规则原始序号（不只最小值）：候选集必须
// 是真实命中集的超集，上层再逐条用原 rule.Match() 复核 ⇒ 优先级与逐条线性
// 扫描逐字等价（"adapter 缺失 → continue"、"Pass → continue" 这类后续判定
// 全部由上层照旧执行）。
import std.collection.ArrayList

public class DomainTrieNode {
    public var label: Array<UInt8>
    public let childFirst: ArrayList<UInt8>
    public let childIdx: ArrayList<Int64>
    public let exact: ArrayList<Int64>
    public let suffix: ArrayList<Int64>

    public init(label: Array<UInt8>) {
        this.label = label
        this.childFirst = ArrayList<UInt8>()
        this.childIdx = ArrayList<Int64>()
        this.exact = ArrayList<Int64>()
        this.suffix = ArrayList<Int64>()
    }
}

public class DomainTrie {
    private let nodes: ArrayList<DomainTrieNode>
    private var inserted: Int64 = 0

    public init() {
        this.nodes = ArrayList<DomainTrieNode>()
        this.nodes.add(DomainTrieNode(Array<UInt8>(0, repeat: 0)))
    }

    public func nodeCount(): Int64 {
        return nodes.size
    }

    public func insertedCount(): Int64 {
        return inserted
    }

    // insert：把一条规则模式挂到树上。pattern 必须已是小写（Domain/DomainSuffix
    // 构造时已 ToLower，Payload() 返回的就是小写串）。
    public func insert(pattern: String, ruleIdx: Int64, asSuffix: Bool): Unit {
        let rev = reverseBytes(pattern.toArray())
        var cur: Int64 = 0
        var pos: Int64 = 0
        while (pos < rev.size) {
            let c = rev[pos]
            let child = findChild(cur, c)
            if (child < 0) {
                let leaf = newNode(rev[pos..rev.size])
                addValue(leaf, ruleIdx, asSuffix)
                attachChild(cur, c, leaf)
                inserted += 1
                return
            }
            let lab = nodes[child].label
            var k: Int64 = 0
            while (k < lab.size && pos + k < rev.size && rev[pos + k] == lab[k]) {
                k += 1
            }
            if (k == lab.size) {
                pos += k
                cur = child
                continue
            }
            // k >= 1（findChild 已保证首字节相同），在 k 处分裂
            let mid = newNode(lab[0..k])
            nodes[mid].childFirst.add(lab[k])
            nodes[mid].childIdx.add(child)
            nodes[child].label = lab[k..lab.size]
            if (pos + k == rev.size) {
                addValue(mid, ruleIdx, asSuffix)
            } else {
                let leaf = newNode(rev[pos + k..rev.size])
                addValue(leaf, ruleIdx, asSuffix)
                attachChild(mid, rev[pos + k], leaf)
            }
            replaceChild(cur, c, mid)
            inserted += 1
            return
        }
        addValue(cur, ruleIdx, asSuffix)
        inserted += 1
    }

    // collect：把 host（小写）在本树上的全部候选规则序号追加到 out（未排序）。
    public func collect(host: String, out: ArrayList<Int64>): Unit {
        let rb = host.toArray()
        let n = rb.size
        if (n == 0) {
            return
        }
        var cur: Int64 = 0
        var pos: Int64 = 0
        while (pos < n) {
            let c = rb[n - 1 - pos]
            let child = findChild(cur, c)
            if (child < 0) {
                return
            }
            let lab = nodes[child].label
            if (pos + lab.size > n) {
                return
            }
            var k: Int64 = 0
            while (k < lab.size && rb[n - 1 - (pos + k)] == lab[k]) {
                k += 1
            }
            if (k < lab.size) {
                return
            }
            pos += lab.size
            cur = child
            if (pos == n) {
                for (v in nodes[cur].exact) {
                    out.add(v)
                }
                for (v in nodes[cur].suffix) {
                    out.add(v)
                }
            } else if (rb[n - 1 - pos] == 46) { // '.'：host 以 "." + 模式结尾
                for (v in nodes[cur].suffix) {
                    out.add(v)
                }
            }
        }
    }

    private func addValue(nodeIdx: Int64, ruleIdx: Int64, asSuffix: Bool): Unit {
        if (asSuffix) {
            nodes[nodeIdx].suffix.add(ruleIdx)
        } else {
            nodes[nodeIdx].exact.add(ruleIdx)
        }
    }

    private func newNode(label: Array<UInt8>): Int64 {
        nodes.add(DomainTrieNode(label))
        return nodes.size - 1
    }

    // findChild：按首字节查子节点。扇出由该层不同字节数决定（实测几十量级），
    // 线性扫描既能在建树期（子表尚未有序）工作，也省掉插入期的保序搬移。
    private func findChild(nodeIdx: Int64, c: UInt8): Int64 {
        let firsts = nodes[nodeIdx].childFirst
        let idxs = nodes[nodeIdx].childIdx
        var i: Int64 = 0
        while (i < firsts.size) {
            if (firsts[i] == c) {
                return idxs[i]
            }
            i += 1
        }
        return -1
    }

    private func attachChild(nodeIdx: Int64, c: UInt8, child: Int64): Unit {
        nodes[nodeIdx].childFirst.add(c)
        nodes[nodeIdx].childIdx.add(child)
    }

    private func replaceChild(nodeIdx: Int64, c: UInt8, child: Int64): Unit {
        let firsts = nodes[nodeIdx].childFirst
        let idxs = nodes[nodeIdx].childIdx
        var i: Int64 = 0
        while (i < firsts.size) {
            if (firsts[i] == c) {
                idxs[i] = child
                return
            }
            i += 1
        }
    }
}

func reverseBytes(src: Array<UInt8>): Array<UInt8> {
    let n = src.size
    let out = Array<UInt8>(n, repeat: 0)
    var i: Int64 = 0
    while (i < n) {
        out[i] = src[n - 1 - i]
        i += 1
    }
    return out
}
