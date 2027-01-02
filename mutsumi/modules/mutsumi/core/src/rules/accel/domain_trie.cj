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
    // 稀疏布局：绝大多数节点只有一个值/没有子节点，线圈/列表按需懒建，
    // 避免每节点无条件分配 4 个 ArrayList（万级规则下是主要 RSS 来源）。
    public var childFirst: Option<ArrayList<UInt8>> = None
    public var childIdx: Option<ArrayList<Int64>> = None
    public var exactOne: Int64 = -1
    public var exactMore: Option<ArrayList<Int64>> = None
    public var suffixOne: Int64 = -1
    public var suffixMore: Option<ArrayList<Int64>> = None

    public init(label: Array<UInt8>) {
        this.label = label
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
        let src = pattern.toArray()
        let len = src.size
        var cur: Int64 = 0
        var pos: Int64 = 0
        while (pos < len) {
            let c = src[len - 1 - pos]
            let child = findChild(cur, c)
            if (child < 0) {
                let leaf = newNode(revSlice(src, pos, len))
                addValue(leaf, ruleIdx, asSuffix)
                attachChild(cur, c, leaf)
                inserted += 1
                return
            }
            let lab = nodes[child].label
            var k: Int64 = 0
            while (k < lab.size && pos + k < len && src[len - 1 - (pos + k)] == lab[k]) {
                k += 1
            }
            if (k == lab.size) {
                pos += k
                cur = child
                continue
            }
            // k >= 1（findChild 已保证首字节相同），在 k 处分裂
            let mid = newNode(lab[0..k])
            nodes[mid].childFirst = Some(ArrayList<UInt8>())
            let mf = nodes[mid].childFirst.getOrThrow()
            let mi = ArrayList<Int64>()
            mf.add(lab[k])
            mi.add(child)
            nodes[mid].childIdx = Some(mi)
            nodes[child].label = lab[k..lab.size]
            if (pos + k == len) {
                addValue(mid, ruleIdx, asSuffix)
            } else {
                let leaf = newNode(revSlice(src, pos + k, len))
                addValue(leaf, ruleIdx, asSuffix)
                attachChild(mid, src[len - 1 - (pos + k)], leaf)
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
                emitExact(nodes[cur], out)
                emitSuffix(nodes[cur], out)
            } else if (rb[n - 1 - pos] == 46) { // '.'：host 以 "." + 模式结尾
                emitSuffix(nodes[cur], out)
            }
        }
    }

    private func addValue(nodeIdx: Int64, ruleIdx: Int64, asSuffix: Bool): Unit {
        let n = nodes[nodeIdx]
        if (asSuffix) {
            if (n.suffixOne < 0) {
                n.suffixOne = ruleIdx
            } else if (let Some(a) <- n.suffixMore) {
                a.add(ruleIdx)
            } else {
                let a = ArrayList<Int64>()
                a.add(n.suffixOne)
                a.add(ruleIdx)
                n.suffixMore = Some(a)
            }
        } else {
            if (n.exactOne < 0) {
                n.exactOne = ruleIdx
            } else if (let Some(a) <- n.exactMore) {
                a.add(ruleIdx)
            } else {
                let a = ArrayList<Int64>()
                a.add(n.exactOne)
                a.add(ruleIdx)
                n.exactMore = Some(a)
            }
        }
    }

    private func emitExact(n: DomainTrieNode, out: ArrayList<Int64>): Unit {
        if (n.exactOne >= 0) {
            out.add(n.exactOne)
        }
        if (let Some(a) <- n.exactMore) {
            for (v in a) {
                out.add(v)
            }
        }
    }

    private func emitSuffix(n: DomainTrieNode, out: ArrayList<Int64>): Unit {
        if (n.suffixOne >= 0) {
            out.add(n.suffixOne)
        }
        if (let Some(a) <- n.suffixMore) {
            for (v in a) {
                out.add(v)
            }
        }
    }

    private func newNode(label: Array<UInt8>): Int64 {
        nodes.add(DomainTrieNode(label))
        return nodes.size - 1
    }

    private func revSlice(src: Array<UInt8>, from: Int64, to: Int64): Array<UInt8> {
        let cnt = to - from
        let out = Array<UInt8>(cnt, repeat: 0)
        let last = src.size - 1
        var i: Int64 = 0
        while (i < cnt) {
            out[i] = src[last - (from + i)]
            i += 1
        }
        return out
    }

    // findChild：按首字节查子节点。扇出由该层不同字节数决定（实测几十量级），
    // 线性扫描既能在建树期（子表尚未有序）工作，也省掉插入期的保序搬移。
    private func findChild(nodeIdx: Int64, c: UInt8): Int64 {
        let n = nodes[nodeIdx]
        if (let Some(firsts) <- n.childFirst) {
            if (let Some(idxs) <- n.childIdx) {
                var i: Int64 = 0
                while (i < firsts.size) {
                    if (firsts[i] == c) {
                        return idxs[i]
                    }
                    i += 1
                }
            }
        }
        return -1
    }

    private func attachChild(nodeIdx: Int64, c: UInt8, child: Int64): Unit {
        let n = nodes[nodeIdx]
        if (let Some(firsts) <- n.childFirst) {
            if (let Some(idxs) <- n.childIdx) {
                firsts.add(c)
                idxs.add(child)
                return
            }
        }
        let firsts = ArrayList<UInt8>()
        let idxs = ArrayList<Int64>()
        firsts.add(c)
        idxs.add(child)
        n.childFirst = Some(firsts)
        n.childIdx = Some(idxs)
    }

    private func replaceChild(nodeIdx: Int64, c: UInt8, child: Int64): Unit {
        let n = nodes[nodeIdx]
        if (let Some(firsts) <- n.childFirst) {
            if (let Some(idxs) <- n.childIdx) {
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
    }
}
