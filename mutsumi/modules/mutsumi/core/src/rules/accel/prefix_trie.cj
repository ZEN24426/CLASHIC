package mutsumi_core.rules.accel

// 压缩位前缀树（path-compressed radix / Patricia）：IPv4 走 32 位、IPv6 走 128 位，
// 节点只落在"有规则值"或"分叉"处，单链全部压掉。
//
// 语义与 netip.Prefix.Contains 逐字对齐：命中条件是"前 bits 位逐位相同"，且
// 族必须一致（Contains 要求 BitLen 相等）⇒ v4/v6 分树，查询按查询地址的族选树。
//
// 与域名树同理，节点保存**全部**规则序号而非仅最小值：候选集是真实命中集的
// 超集，上层逐条用原 rule.Match() 复核。
import std.collection.ArrayList

// U64Ones：全 1 的 64 位值。整字面量超出 Int64 值域、常量减法又被编译器按
// 溢出拒绝，故由两个 32 位半段拼出（结果仍在 UInt64 值域内）。
let U64Ones: UInt64 = (UInt64(0xffffffff) << 32) | UInt64(0xffffffff)


public class PrefixTrieNode {
    public var hi: UInt64
    public var lo: UInt64
    public var bitLen: Int64
    public var left: Int64
    public var right: Int64
    // 稀疏布局：首值内联、多值才懒建 ArrayList，避免每节点无条件分配一个列表。
    public var firstVal: Int64 = -1
    public var moreVals: Option<ArrayList<Int64>> = None

    public init(hi: UInt64, lo: UInt64, bitLen: Int64) {
        this.hi = hi
        this.lo = lo
        this.bitLen = bitLen
        this.left = -1
        this.right = -1
    }
}

public class PrefixTrie {
    private let nodes: ArrayList<PrefixTrieNode>
    private let isV4: Bool
    private let maxBits: Int64
    private var inserted: Int64 = 0

    public init(isV4: Bool) {
        this.isV4 = isV4
        this.maxBits = if (isV4) { 32 } else { 128 }
        this.nodes = ArrayList<PrefixTrieNode>()
        this.nodes.add(PrefixTrieNode(0, 0, 0))
    }

    public func nodeCount(): Int64 {
        return nodes.size
    }

    public func insertedCount(): Int64 {
        return inserted
    }

    // insert：插入前缀 (hi, lo)/bits。地址无需预先掩码，内部按 bits 掩。
    public func insert(hi: UInt64, lo: UInt64, bits: Int64, ruleIdx: Int64): Unit {
        let (mh, ml) = maskTo(hi, lo, bits)
        var parent: Int64 = -1
        var parentSide: Int64 = 0
        var cur: Int64 = 0
        while (true) {
            let n = nodes[cur]
            let lim = if (n.bitLen < bits) { n.bitLen } else { bits }
            let lcp = lcpLen(n.hi, n.lo, mh, ml, lim)
            if (lcp < lim) {
                // 在 lcp 处分叉：cur 挂到新中间节点下，另一侧挂新叶子
                let (ih, il) = maskTo(n.hi, n.lo, lcp)
                let mid = newNode(ih, il, lcp)
                linkChild(mid, bitAt(n.hi, n.lo, lcp), cur)
                let leaf = newNode(mh, ml, bits)
                addValue(leaf, ruleIdx)
                linkChild(mid, bitAt(mh, ml, lcp), leaf)
                linkFromParent(parent, parentSide, mid)
                inserted += 1
                return
            }
            if (n.bitLen == bits) {
                addValue(cur, ruleIdx)
                inserted += 1
                return
            }
            if (n.bitLen > bits) {
                // 目标前缀是 cur 的严格前缀 → 在 bits 处分裂，值落在中间节点
                let mid = newNode(mh, ml, bits)
                addValue(mid, ruleIdx)
                linkChild(mid, bitAt(n.hi, n.lo, bits), cur)
                linkFromParent(parent, parentSide, mid)
                inserted += 1
                return
            }
            let b = bitAt(mh, ml, n.bitLen)
            parent = cur
            parentSide = b
            let child = if (b == 0) { n.left } else { n.right }
            if (child < 0) {
                let leaf = newNode(mh, ml, bits)
                addValue(leaf, ruleIdx)
                linkChild(cur, b, leaf)
                inserted += 1
                return
            }
            cur = child
        }
    }

    // collect：把 query 的全部前缀命中（祖先链上所有节点的值）追加到 out（未排序）。
    public func collect(qHi: UInt64, qLo: UInt64, out: ArrayList<Int64>): Unit {
        var cur: Int64 = 0
        while (cur >= 0) {
            let n = nodes[cur]
            let lim = if (n.bitLen < maxBits) { n.bitLen } else { maxBits }
            let lcp = lcpLen(n.hi, n.lo, qHi, qLo, lim)
            if (lcp < lim) {
                return
            }
            if (n.firstVal >= 0) {
                out.add(n.firstVal)
            }
            if (let Some(a) <- n.moreVals) {
                for (v in a) {
                    out.add(v)
                }
            }
            if (n.bitLen >= maxBits) {
                return
            }
            let b = bitAt(qHi, qLo, n.bitLen)
            cur = if (b == 0) { n.left } else { n.right }
        }
    }

    private func addValue(nodeIdx: Int64, ruleIdx: Int64): Unit {
        let n = nodes[nodeIdx]
        if (n.firstVal < 0) {
            n.firstVal = ruleIdx
        } else if (let Some(a) <- n.moreVals) {
            a.add(ruleIdx)
        } else {
            let a = ArrayList<Int64>()
            a.add(n.firstVal)
            a.add(ruleIdx)
            n.moreVals = Some(a)
        }
    }

    private func newNode(hi: UInt64, lo: UInt64, bitLen: Int64): Int64 {
        nodes.add(PrefixTrieNode(hi, lo, bitLen))
        return nodes.size - 1
    }

    private func linkChild(nodeIdx: Int64, bit: Int64, child: Int64): Unit {
        if (bit == 0) {
            nodes[nodeIdx].left = child
        } else {
            nodes[nodeIdx].right = child
        }
    }

    private func linkFromParent(parent: Int64, side: Int64, child: Int64): Unit {
        if (parent < 0) {
            return
        }
        linkChild(parent, side, child)
    }

    // bitAt：第 i 位（0 = 最高位）。v4 的地址落在 lo 的低 32 位。
    private func bitAt(hi: UInt64, lo: UInt64, i: Int64): Int64 {
        if (isV4) {
            return Int64((lo >> UInt64(31 - i)) & UInt64(1))
        }
        if (i < 64) {
            return Int64((hi >> UInt64(63 - i)) & UInt64(1))
        }
        return Int64((lo >> UInt64(127 - i)) & UInt64(1))
    }

    // maskTo：保留前 d 位，其余清零（与 netip.masked128 同口径）。
    private func maskTo(hi: UInt64, lo: UInt64, d: Int64): (UInt64, UInt64) {
        if (d <= 0) {
            return (UInt64(0), UInt64(0))
        }
        if (isV4) {
            if (d >= 32) {
                return (UInt64(0), lo & UInt64(0xffffffff))
            }
            return (UInt64(0), lo & (UInt64(0xffffffff) << UInt64(32 - d)))
        }
        if (d <= 64) {
            if (d >= 64) {
                return (hi, UInt64(0))
            }
            return (hi & (U64Ones << UInt64(64 - d)), UInt64(0))
        }
        if (d >= 128) {
            return (hi, lo)
        }
        return (hi, lo & (U64Ones << UInt64(128 - d)))
    }

    private func lcpLen(aHi: UInt64, aLo: UInt64, bHi: UInt64, bLo: UInt64, lim: Int64): Int64 {
        var lz: Int64 = 0
        if (isV4) {
            lz = lz64((aLo ^ bLo) & UInt64(0xffffffff)) - 32
            if (lz < 0) {
                lz = 0
            }
        } else {
            let xh = aHi ^ bHi
            let xl = aLo ^ bLo
            if (xh != UInt64(0)) {
                lz = lz64(xh)
            } else if (xl != UInt64(0)) {
                lz = 64 + lz64(xl)
            } else {
                lz = 128
            }
        }
        return if (lz < lim) { lz } else { lim }
    }
}

// lz64：64 位值的前导零个数（全零返回 64）。
func lz64(x: UInt64): Int64 {
    if (x == UInt64(0)) {
        return 64
    }
    var n: Int64 = 0
    var v = x
    if ((v & (U64Ones << 32)) == UInt64(0)) {
        n += 32
        v <<= 32
    }
    if ((v & (U64Ones << 48)) == UInt64(0)) {
        n += 16
        v <<= 16
    }
    if ((v & (U64Ones << 56)) == UInt64(0)) {
        n += 8
        v <<= 8
    }
    if ((v & (U64Ones << 60)) == UInt64(0)) {
        n += 4
        v <<= 4
    }
    if ((v & (U64Ones << 62)) == UInt64(0)) {
        n += 2
        v <<= 2
    }
    if ((v & (UInt64(1) << 63)) == UInt64(0)) {
        n += 1
    }
    return n
}
