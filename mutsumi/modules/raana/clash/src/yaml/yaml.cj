package raana_clash.yaml

import std.collection.{ArrayList, HashMap}
import mutsumi_schema.common.json.{JsonNull, ParseFloatText}
import mutsumi_base.common.utils.{NewAnyMap, AnyMapSet, AnyMapContains, AnyMapPairs, AnyMapLen, IsAnyMap}

// maxYamlNestingDepth：块级与 flow 级解析共用的嵌套上限。真实配置最深不过十几层，
// 256 远高于任何合法文档；而缺了这把闸，`[[[[…`（每层 1 字节）、`- - - - …`、
// `&a &b &c …`（每层 2~3 字节）这类输入能把递归一路推到爆栈——栈溢出不是异常，
// catch 不住，整个进程直接死。
let maxYamlNestingDepth: Int64 = 256

// FastExtractRules：顶层 `rules:` 块序列的单次流式快解析。
// 仅在块结构极简（每项都是单行 plain scalar、无 flow/引号/锚点/块标量/嵌套/注释等）
// 时命中：把规则逐条经字节切片直接收集进 ArrayList<String>，并把原项行替换为等长空白行
// （保持行号不变），随后交给 YParser 只解析其余配置；未命中返回 None，由调用方无缝回退
// 通用解析器。语义与 YParser+appendStringList 逐字等价：仅接受 safe plain scalar，其余
// （含数值/布尔/null/keyword/带注释行）一律回退。
public func FastExtractRules(text: String): Option<(String, ArrayList<String>)> {
    let b = text.toArray()
    let n = b.size
    var rulesLineStart: Int64 = -1
    var rulesLineEnd: Int64 = -1
    var bal: Int64 = 0
    var inS = false
    var inD = false
    var ls: Int64 = 0
    while (ls <= n) {
        var le = ls
        while (le < n && b[le] != 0x0A) {
            le += 1
        }
        var ce = le
        if (ce > ls && b[ce - 1] == 0x0D) {
            ce -= 1
        }
        let top = bal == 0 && !inS && !inD
        if (top) {
            var ind: Int64 = 0
            while (ls + ind < ce && b[ls + ind] == 0x20) {
                ind += 1
            }
            let cs = ls + ind
            if (cs < ce) {
                let first = b[cs]
                let blankOrComment = first == 0x23 // '#'
                let seqEntry = first == 0x2D && (cs + 1 == ce || b[cs + 1] == 0x20 || b[cs + 1] == 0x09)
                if (!blankOrComment) {
                    // 顶层 key 行（缩进 0、非序列项、非引号/flow key）
                    var isTopKey = ind == 0 && !seqEntry
                    if (isTopKey && (first == 0x22 || first == 0x27 || first == 0x5B || first == 0x7B)) {
                        // 引号/flow 顶层 key 可能解码为 rules 或 Rule：保守回退
                        return None
                    }
                    if (isTopKey) {
                        // 精确匹配 `rules:` 且冒号后只有空白/CR
                        if (ce - cs >= 6 && b[cs] == 0x72 && b[cs + 1] == 0x75 &&
                            b[cs + 2] == 0x6C && b[cs + 3] == 0x65 &&
                            b[cs + 4] == 0x73 && b[cs + 5] == 0x3A) {
                            var onlyWs = true
                            var k = cs + 6
                            while (k < ce) {
                                if (b[k] != 0x20 && b[k] != 0x09) {
                                    onlyWs = false
                                    break
                                }
                                k += 1
                            }
                            if (!onlyWs || rulesLineStart >= 0) {
                                return None
                            }
                            rulesLineStart = ls
                            rulesLineEnd = ce
                        } else {
                            // 找 top-level key 冒号（后跟空白或行尾）；判断是否映射到 rules 的别名
                            var colon: Int64 = -1
                            var i = cs
                            while (i < ce) {
                                if (b[i] == 0x3A) {
                                    if (i + 1 == ce || b[i + 1] == 0x20 || b[i + 1] == 0x09) {
                                        colon = i
                                        break
                                    }
                                }
                                i += 1
                            }
                            if (colon >= cs) {
                                var ks = cs
                                var ke = colon
                                while (ks < ke && (b[ks] == 0x20 || b[ks] == 0x09)) { ks += 1 }
                                while (ke > ks && (b[ke - 1] == 0x20 || b[ke - 1] == 0x09)) { ke -= 1 }
                                if (ke - ks == 5 && b[ks] == 0x72 && b[ks + 1] == 0x75 &&
                                    b[ks + 2] == 0x6C && b[ks + 3] == 0x65 && b[ks + 4] == 0x73) {
                                    // key 恰为小写 rules 但不是简单 `rules:` 行 ⇒ 回退
                                    return None
                                }
                                if (ke - ks == 4) {
                                    var lowerRule = true
                                    for (j in 0..4) {
                                        var c = b[ks + j]
                                        if (c >= 0x41 && c <= 0x5A) { c = c + 0x20 }
                                        let want: Byte = if (j == 0) { 0x72 } else if (j == 1) { 0x75 } else if (j == 2) { 0x6C } else { 0x65 }
                                        if (c != want) { lowerRule = false; break }
                                    }
                                    if (lowerRule) {
                                        // Rule/rule/RULE 别名 ⇒ 可能与前缀 rules 叠加，回退
                                        return None
                                    }
                                }
                            }
                            // 文档结束标记/多文档分隔：保守回退
                            var tEnd = ce
                            while (tEnd > cs && (b[tEnd - 1] == 0x20 || b[tEnd - 1] == 0x09)) { tEnd -= 1 }
                            if (tEnd - cs == 3 && b[cs] == 0x2E && b[cs + 1] == 0x2E && b[cs + 2] == 0x2E) {
                                return None
                            }
                            if (tEnd - cs == 3 && b[cs] == 0x2D && b[cs + 1] == 0x2D && b[cs + 2] == 0x2D && rulesLineStart >= 0) {
                                return None
                            }
                        }
                    }
                }
            }
        }
        // 更新跨行 flow/quote 状态（与 YParser.flowScanAdvance 同口径）
        var i2 = ls
        while (i2 < ce) {
            let c = b[i2]
            if (inS) {
                if (c == 0x27) {
                    if (i2 + 1 < ce && b[i2 + 1] == 0x27) { i2 += 2; continue }
                    inS = false
                }
                i2 += 1
                continue
            }
            if (inD) {
                if (c == 0x5C) { i2 += 2; continue }
                if (c == 0x22) { inD = false }
                i2 += 1
                continue
            }
            if (c == 0x27) { inS = true; i2 += 1; continue }
            if (c == 0x22) { inD = true; i2 += 1; continue }
            if (c == 0x5B || c == 0x7B) { bal += 1 }
            else if (c == 0x5D || c == 0x7D) { bal -= 1 }
            i2 += 1
        }
        if (le >= n) { break }
        ls = le + 1
    }
    if (rulesLineStart < 0) {
        return None
    }
    let rules = ArrayList<String>()
    let blankRanges = ArrayList<(Int64, Int64)>()
    var itemIndent: Int64 = -1
    var cur = rulesLineEnd
    if (cur < n && b[cur] == 0x0D) { cur += 1 }
    if (cur < n && b[cur] == 0x0A) { cur += 1 } else { cur = n }
    var ended = false
    while (cur < n && !ended) {
        var le = cur
        while (le < n && b[le] != 0x0A) { le += 1 }
        var ce = le
        if (ce > cur && b[ce - 1] == 0x0D) { ce -= 1 }
        var ind: Int64 = 0
        while (cur + ind < ce && b[cur + ind] == 0x20) { ind += 1 }
        let cs = cur + ind
        var isEmpty = true
        for (j in cs..ce) {
            if (b[j] != 0x20 && b[j] != 0x09) { isEmpty = false; break }
        }
        if (isEmpty || (cs < ce && b[cs] == 0x23)) {
            // 空行/整行注释：保留原样
        } else if (cs < ce && b[cs] == 0x09) {
            return None
        } else if (cs < ce && b[cs] == 0x2D && (cs + 1 == ce || b[cs + 1] == 0x20)) {
            if (itemIndent < 0) { itemIndent = ind }
            if (ind != itemIndent) { return None }
            // 标量区：dash 后跳空白、去尾部空白
            var ss = cs + 1
            while (ss < ce && (b[ss] == 0x20 || b[ss] == 0x09)) { ss += 1 }
            var se = ce
            while (se > ss && (b[se - 1] == 0x20 || b[se - 1] == 0x09)) { se -= 1 }
            if (ss >= se) { return None }
            let c0 = b[ss]
            if (!((c0 >= 0x41 && c0 <= 0x5A) || (c0 >= 0x61 && c0 <= 0x7A))) {
                return None
            }
            var ok = true
            var j = ss
            while (j < se) {
                let c = b[j]
                if (c < 0x20 || c == 0x7F ||
                    c == 0x5B || c == 0x5D || c == 0x7B || c == 0x7D ||
                    c == 0x22 || c == 0x27 || c == 0x26 || c == 0x2A ||
                    c == 0x7C || c == 0x3E || c == 0x23) {
                    ok = false
                    break
                }
                if (c == 0x3A && (j + 1 == se || b[j + 1] == 0x20 || b[j + 1] == 0x09)) {
                    ok = false
                    break
                }
                j += 1
            }
            if (!ok) { return None }
            // 排除解析成 bool/null 的关键字（忽略大小写）；其余纯字母 scalar 落 String
            let wlen = se - ss
            if (wlen == 4 || wlen == 5) {
                var lc0 = b[ss]
                var lc1 = b[ss + 1]
                var lc2 = b[ss + 2]
                var lc3 = b[ss + 3]
                if (lc0 >= 0x41 && lc0 <= 0x5A) { lc0 = lc0 + 0x20 }
                if (lc1 >= 0x41 && lc1 <= 0x5A) { lc1 = lc1 + 0x20 }
                if (lc2 >= 0x41 && lc2 <= 0x5A) { lc2 = lc2 + 0x20 }
                if (lc3 >= 0x41 && lc3 <= 0x5A) { lc3 = lc3 + 0x20 }
                if (wlen == 4) {
                    if ((lc0 == 0x74 && lc1 == 0x72 && lc2 == 0x75 && lc3 == 0x65) ||
                        (lc0 == 0x6E && lc1 == 0x75 && lc2 == 0x6C && lc3 == 0x6C)) {
                        return None
                    }
                } else {
                    var lc4 = b[ss + 4]
                    if (lc4 >= 0x41 && lc4 <= 0x5A) { lc4 = lc4 + 0x20 }
                    if (lc0 == 0x66 && lc1 == 0x61 && lc2 == 0x6C && lc3 == 0x73 && lc4 == 0x65) {
                        return None
                    }
                }
            }
            rules.add(String.fromUtf8(b[ss..se]))
            blankRanges.add((cur, le))
        } else {
            if (itemIndent < 0) {
                // rules: 后紧跟非序列项：只有顶层键才等同于 null rules
                if (ind == 0) {
                    ended = true
                } else {
                    return None
                }
            } else if (ind > itemIndent) {
                return None
            } else if (ind == itemIndent) {
                // 同缩进但不是 '-' 项：块结束（顶层映射场景）
                if (ind == 0) {
                    ended = true
                } else {
                    return None
                }
            } else {
                if (ind == 0) {
                    ended = true
                } else {
                    return None
                }
            }
        }
        if (le >= n) { break }
        cur = le + 1
    }
    if (rules.size == 0) {
        return None
    }
    let out = b.clone()
    for ((a, z) in blankRanges) {
        for (i in a..z) {
            out[i] = 0x20
        }
    }
    return Some((String.fromUtf8(out), rules))
}

public func Unmarshal(text: String): Any {
    return YParser(text).parse()
}

// 保序解析：所有映射产出 OrderedMap<String, Any>（其余行为与 Unmarshal 一致）。
// nameserver-policy 等有序优先级表依赖此模式（上游 go.yaml.in/yaml/v3 解码到
// *orderedmap.OrderedMap / yaml.MapSlice 的对应用法）。
public func UnmarshalOrdered(text: String): Any {
    return YParser(text, ordered: true).parse()
}

// UnmarshalOrderedWithPos：与 UnmarshalOrdered 同一次解析，额外返回位置树根，
// 供 config 解码按上游 yaml.v3 语义产出带行号/tag 的类型错文案。
public func UnmarshalOrderedWithPos(text: String): (Any, YPos) {
    return YParser(text, ordered: true).parseWithPos()
}

public func UnmarshalMap(text: String): HashMap<String, Any> {
    let v = YParser(text).parse()
    if (v is HashMap<String, Any>) {
        return (v as HashMap<String, Any>).getOrThrow()
    }
    throw IllegalArgumentException("yaml: expected mapping at document root")
}

public func Marshal(v: Any): String {
    if (v is HashMap<String, Any>) {
        let m = (v as HashMap<String, Any>).getOrThrow()
        if (m.size == 0) {
            return "{}\n"
        }
        let sb = StringBuilder()
        marshalMap(m, 0, sb)
        return sb.toString()
    }
    if (IsAnyMap(v)) { // 保序映射（OrderedMap）：按插入序，见 marshalAnyMap
        if (AnyMapLen(v) == 0) {
            return "{}\n"
        }
        let sb = StringBuilder()
        marshalAnyMap(v, 0, sb)
        return sb.toString()
    }
    if (v is ArrayList<Any>) {
        let a = (v as ArrayList<Any>).getOrThrow()
        if (a.size == 0) {
            return "[]\n"
        }
        let sb = StringBuilder()
        marshalSeq(a, 0, sb)
        return sb.toString()
    }
    return scalarText(v) + "\n"
}

class YLine {
    let raw: String
    let indent: Int64
    let content: String
    let blank: Bool
    let no: Int64

    init(raw: String, indent: Int64, content: String, blank: Bool, no: Int64) {
        this.raw = raw
        this.indent = indent
        this.content = content
        this.blank = blank
        this.no = no
    }
}

class YParser {
    let lines: ArrayList<YLine> = ArrayList<YLine>()
    var pos: Int64 = 0
    let anchors: HashMap<String, Any> = HashMap<String, Any>()
    let ordered: Bool
    // 位置树通道：每个产出值的函数在返回前把该节点写进 lastNode，调用方随即取用
    // （不改各函数的返回类型，避免波及既有 6 个消费方）。锚点名 → 节点另存一份，
    // 别名按上游 d.alias 的语义复用锚点节点。
    var lastNode: YPos = YPos(line: 0, tag: NULL_TAG)
    let anchorNodes: HashMap<String, YPos> = HashMap<String, YPos>()
    // 嵌套深度闸：块解析的每条递归边（parseNode / parseSeqFrom / parseMapFrom /
    // parseFlowOrScalar）进出各记一次，任一环缺记就等于没闸。
    var depth: Int64 = 0

    private func enterDepth(): Unit {
        depth += 1
        if (depth > maxYamlNestingDepth) {
            throw IllegalArgumentException("yaml: nesting too deep (limit ${maxYamlNestingDepth})")
        }
    }

    public init(text: String, ordered!: Bool = false) {
        this.ordered = ordered
        var parts = text.split("\n")
        if (parts.size > 0 && text.endsWith("\n") && parts[parts.size - 1] == "") {
            parts = parts[0..(parts.size - 1)]
        }
        var no: Int64 = 1
        var idx: Int64 = 0
        while (idx < parts.size) {
            var raw = stripCR(parts[idx])
            idx += 1
            // 多行 flow：行内引号外 [ { 未闭合时，向后吸收续行（跳过空行与整行注释），
            // 以空格拼接直至括号平衡（YAML flow 序列/映射允许跨行书写）。
            // 续行判据必须**增量**推进：原实现每吸一行就把整条 raw 重扫两遍
            // （flowBalance + quoteOpen）并重建一次字符串，于是"永远配不平"的输入
            // （每行一个 '['）退化成 O(行数²)——十万行即可把一次配置加载拖成分钟级。
            var scan = flowScanAdvance(raw, (0, false, false))
            var consumed: Int64 = 0
            let acc = StringBuilder()
            acc.append(raw)
            while ((scan[0] > 0 || scan[1] || scan[2]) && idx < parts.size) {
                let nxtRaw = stripCR(parts[idx])
                idx += 1
                consumed += 1
                if (isBlankStr(nxtRaw)) {
                    continue
                }
                // 注意：cjc 1.0.6 内置 String.trimStart() 实测为空操作，须用 trimW
                let nxtTrimmed = trimW(nxtRaw)
                // 引号未闭合时 '#' 是标量正文，不能按整行注释丢弃
                if (nxtTrimmed.startsWith("#") && !(scan[1] || scan[2])) {
                    continue
                }
                acc.append(" ")
                acc.append(nxtTrimmed)
                scan = flowScanAdvance(" " + nxtTrimmed, scan)
            }
            raw = acc.toString()
            let blank = isBlankStr(raw)
            let indent = countIndent(raw)
            let content = if (blank) {
                ""
            } else {
                let b = raw.toArray()
                if (b[indent] == 0x09) {
                    throw IllegalArgumentException("yaml: tab character in indentation at line ${no}")
                }
                String.fromUtf8(b[indent..b.size])
            }
            lines.add(YLine(raw, indent, content, blank, no))
            no += 1 + consumed
        }
    }

    private func stripCR(s: String): String {
        if (s.endsWith("\r")) {
            let b = s.toArray()
            return String.fromUtf8(b[0..(b.size - 1)])
        }
        return s
    }

    // flowScanAdvance：从 st 出发把 s 扫完，返回 (括号深度, 单引号内, 双引号内)。
    // 口径与原 flowBalance/quoteOpen 完全一致：单引号内 '' 为转义，双引号内 \ 为转义；
    // 增量推进使多行 flow 续行吸收从 O(行数²) 降回 O(总字节数)。
    private func flowScanAdvance(s: String, st: (Int64, Bool, Bool)): (Int64, Bool, Bool) {
        var bal = st[0]
        var inS = st[1]
        var inD = st[2]
        let b = s.toArray()
        let n = b.size
        var i: Int64 = 0
        while (i < n) {
            let c = b[i]
            if (inS) {
                if (c == 0x27) {
                    if (i + 1 < n && b[i + 1] == 0x27) {
                        i += 2
                        continue
                    }
                    inS = false
                }
                i += 1
                continue
            }
            if (inD) {
                if (c == 0x5c) {
                    i += 2
                    continue
                }
                if (c == 0x22) {
                    inD = false
                }
                i += 1
                continue
            }
            if (c == 0x27) {
                inS = true
                i += 1
                continue
            }
            if (c == 0x22) {
                inD = true
                i += 1
                continue
            }
            if (c == 0x5b || c == 0x7b) {
                bal += 1
            } else if (c == 0x5d || c == 0x7d) {
                bal -= 1
            }
            i += 1
        }
        return (bal, inS, inD)
    }

    public func parse(): Any {
        let v = parseDoc()
        return v
    }

    // parseWithPos：解析首个文档并同时返回位置树根（上游 yaml.Unmarshal 同样只解码
    // 第一个 document，行号按整个字节流连续计数）。空文档返回 !!null 根节点。
    public func parseWithPos(): (Any, YPos) {
        let v = parseDoc()
        return (v, lastNode)
    }

    private func parseDoc(): Any {
        skipEmpty()
        if (pos >= lines.size) {
            lastNode = YPos(line: 1, tag: NULL_TAG)
            return JsonNull()
        }
        let first = lines[pos]
        if (first.content == "---") {
            pos += 1
        }
        if (pos >= lines.size) {
            lastNode = YPos(line: first.no, tag: NULL_TAG)
            return JsonNull()
        }
        return parseNode(0)
    }

    private func skipEmpty(): Unit {
        while (pos < lines.size) {
            let ln = lines[pos]
            if (ln.content == "...") {
                pos = lines.size
                return
            }
            if (ln.blank || ln.content.startsWith("#")) {
                pos += 1
                continue
            }
            return
        }
    }

    private func parseNode(minIndent: Int64): Any {
        enterDepth()
        try {
            skipEmpty()
            if (pos >= lines.size) {
                lastNode = YPos(line: 0, tag: NULL_TAG)
                return JsonNull()
            }
            let ln = lines[pos]
            if (ln.indent < minIndent) {
                lastNode = YPos(line: ln.no, tag: NULL_TAG)
                return JsonNull()
            }
            if (isSeqEntry(ln.content)) {
                return parseSeq(ln.indent)
            }
            if (findKeyColon(ln.content).isSome()) {
                return parseMap(ln.indent)
            }
            pos += 1
            return parseFlowOrScalar(ln.content, ln.no)
        } finally {
            depth -= 1
        }
    }

    // parseBlockAfterKey：键后无行内值时取块值；空值按上游语义产 !!null 节点，
    // 行号取键行（start_mark 落在冒号后的空标量位置）。
    private func parseBlockAfterKey(keyIndent: Int64, keyLine: Int64): Any {
        skipEmpty()
        if (pos >= lines.size) {
            lastNode = YPos(line: keyLine, tag: NULL_TAG)
            return JsonNull()
        }
        let ln = lines[pos]
        if (ln.indent > keyIndent) {
            return parseNode(ln.indent)
        }
        if (ln.indent == keyIndent && isSeqEntry(ln.content)) {
            return parseSeq(ln.indent)
        }
        lastNode = YPos(line: keyLine, tag: NULL_TAG)
        return JsonNull()
    }

    // 块序列节点行号 = 第一个 '-' 所在行（上游 BLOCK_SEQUENCE_START 的 start_mark
    // 由 roll_indent 打在首个 '-' 处，不是键行）。
    private func parseSeq(indent: Int64): ArrayList<Any> {
        let arr = ArrayList<Any>()
        let sn = YPos(line: lines[pos].no, tag: SEQ_TAG)
        while (true) {
            skipEmpty()
            if (pos >= lines.size) {
                break
            }
            let ln = lines[pos]
            if (ln.indent != indent || !isSeqEntry(ln.content)) {
                break
            }
            pos += 1
            processSeqEntry(ln.content, indent, arr, sn, ln.no)
        }
        lastNode = sn
        return arr
    }

    private func parseSeqFrom(firstCol: Int64, firstContent: String, lineNo: Int64): ArrayList<Any> {
        enterDepth()
        try {
            let arr = ArrayList<Any>()
            let sn = YPos(line: lineNo, tag: SEQ_TAG)
            processSeqEntry(firstContent, firstCol, arr, sn, lineNo)
            while (true) {
                skipEmpty()
                if (pos >= lines.size) {
                    break
                }
                let ln = lines[pos]
                if (ln.indent != firstCol || !isSeqEntry(ln.content)) {
                    break
                }
                pos += 1
                processSeqEntry(ln.content, firstCol, arr, sn, ln.no)
            }
            lastNode = sn
            return arr
        } finally {
            depth -= 1
        }
    }

    private func processSeqEntry(content: String, indent: Int64, arr: ArrayList<Any>,
            sn: YPos, lineNo: Int64): Unit {
        let after = subRuneStr(content, 1, content.size)
        let trimmedAfter = trimW(after)
        if (trimmedAfter == "" || trimmedAfter.startsWith("#")) {
            skipEmpty()
            if (pos < lines.size && lines[pos].indent > indent) {
                arr.add(parseNode(lines[pos].indent))
            } else {
                arr.add(JsonNull())
                lastNode = YPos(line: lineNo, tag: NULL_TAG)
            }
            sn.addItem(lastNode)
            return
        }
        if (trimmedAfter.startsWith("|") || trimmedAfter.startsWith(">")) {
            arr.add(parseBlockScalar(trimmedAfter, indent, lineNo))
            sn.addItem(lastNode)
            return
        }
        let restCol = indent + 1 + countLeadWs(after)
        if (findKeyColon(trimmedAfter).isSome()) {
            arr.add(parseMapFrom(restCol, trimmedAfter, lineNo))
            sn.addItem(lastNode)
            return
        }
        if (isSeqEntry(trimmedAfter)) {
            arr.add(parseSeqFrom(restCol, trimmedAfter, lineNo))
            sn.addItem(lastNode)
            return
        }
        arr.add(parseFlowOrScalar(trimmedAfter, lineNo))
        sn.addItem(lastNode)
    }

    // 块映射节点行号 = 第一个键所在行（上游 fetch_key 用 simple_key.mark）。
    private func parseMap(indent: Int64): Any {
        let ln = lines[pos]
        let firstContent = ln.content
        pos += 1
        return parseMapFrom(indent, firstContent, ln.no)
    }

    private func parseMapFrom(firstCol: Int64, firstContent: String, lineNo: Int64): Any {
        enterDepth()
        try {
            let entries = NewAnyMap(ordered)
            let merges = ArrayList<Any>()
            let mn = YPos(line: lineNo, tag: MAP_TAG)
            processKeyVal(firstContent, firstCol, entries, merges, mn, lineNo)
            while (true) {
                skipEmpty()
                if (pos >= lines.size) {
                    break
                }
                let ln = lines[pos]
                if (ln.indent != firstCol) {
                    break
                }
                if (isSeqEntry(ln.content)) {
                    break
                }
                if (findKeyColon(ln.content).isNone()) {
                    break
                }
                pos += 1
                processKeyVal(ln.content, firstCol, entries, merges, mn, ln.no)
            }
            applyMerges(entries, merges)
            lastNode = mn
            return entries
        } finally {
            depth -= 1
        }
    }

    private func processKeyVal(content: String, keyIndent: Int64, entries: Any,
            merges: ArrayList<Any>, mn: YPos, lineNo: Int64): Unit {
        let colonOpt = findKeyColon(content)
        if (colonOpt.isNone()) {
            throw IllegalArgumentException("yaml: bad mapping entry at line ${lines[pos - 1].no}: ${content}")
        }
        let ci = colonOpt.getOrThrow()
        let keyPart = trimW(subRuneStr(content, 0, ci))
        let key = parseKeyText(keyPart)
        let rest = trimW(subRuneStr(content, ci + 1, content.size))
        var anchorName = ""
        var rr = rest
        if (rr.startsWith("&")) {
            let sp = firstSpaceIdx(rr)
            if (sp.isNone()) {
                anchorName = subRuneStr(rr, 1, rr.size)
                rr = ""
            } else {
                anchorName = subRuneStr(rr, 1, sp.getOrThrow())
                rr = trimW(subRuneStr(rr, sp.getOrThrow(), rr.size))
            }
        }
        // 键节点：raw 取去引号后的键文本（上游 Node.Key.Value，%#v 打印时再补引号）
        var kn = YPos(line: lineNo, tag: keyTagOf(keyPart, key), raw: key)
        kn.quoted = keyPart.startsWith("\"") || keyPart.startsWith("'")
        if (keyPart.startsWith("[") || keyPart.startsWith("{")) {
            // flow 集合做键：键节点是 seq/map（raw 恒空），报错按 !!seq/!!map 进文案
            let fk = FlowParser(keyPart, anchors, ordered: ordered, lineNo: lineNo, nodes: anchorNodes)
            let _ = fk.parseRoot()
            kn = fk.lastNode
        }
        var v: Any
        if (rr.startsWith("*")) {
            let aliasName = trimW(subRuneStr(rr, 1, rr.size))
            v = lookupAnchor(anchors, aliasName)
            lastNode = aliasNode(aliasName, lineNo)
        } else if (rr.startsWith("|") || rr.startsWith(">")) {
            v = parseBlockScalar(rr, keyIndent, lineNo)
        } else if (rr == "" || rr.startsWith("#")) {
            v = parseBlockAfterKey(keyIndent, lineNo)
        } else {
            v = parseFlowOrScalar(rr, lineNo)
        }
        if (anchorName != "") {
            anchors.add(anchorName, v)
            anchorNodes.add(anchorName, lastNode)
        }
        if (key == "<<") {
            merges.add(v)
        } else {
            AnyMapSet(entries, key, v)
        }
        mn.addPair(kn, lastNode)
    }

    private func aliasNode(name: String, lineNo: Int64): YPos {
        match (anchorNodes.get(name)) {
            case Some(n) => n
            case None => YPos(line: lineNo, tag: NULL_TAG)
        }
    }

    // 块标量（| / >）：节点行号取 '|' 头所在行，值即折叠/拼接后的文本，tag 恒为 !!str。
    private func parseBlockScalar(header: String, keyIndent: Int64, lineNo: Int64): String {
        let h = header.toRuneArray()
        let style = h[0]
        var chomp: Int64 = 0
        var explicit: Int64 = 0
        var i: Int64 = 1
        while (i < h.size) {
            let c = h[i]
            if (c == r'-') {
                chomp = -1
            } else if (c == r'+') {
                chomp = 1
            } else if (c >= r'1' && c <= r'9') {
                explicit = Int64(UInt32(c) - UInt32(r'0'))
            } else {
                break
            }
            i += 1
        }
        var blockIndent: Int64 = -1
        if (explicit > 0) {
            blockIndent = keyIndent + explicit
        }
        var end = pos
        while (end < lines.size) {
            let ln = lines[end]
            if (ln.blank) {
                end += 1
                continue
            }
            if (blockIndent < 0) {
                if (ln.indent <= keyIndent) {
                    break
                }
                blockIndent = ln.indent
            }
            if (ln.indent < blockIndent) {
                break
            }
            end += 1
        }
        let bodyLines = ArrayList<String>()
        var lastNonBlank: Int64 = -1
        var j = pos
        while (j < end) {
            let ln = lines[j]
            let text = stripToIndent(ln.raw, blockIndent)
            bodyLines.add(text)
            if (text != "") {
                lastNonBlank = j - pos
            }
            j += 1
        }
        let trailing = end - pos - (lastNonBlank + 1)
        pos = end
        if (lastNonBlank < 0) {
            let emptyOut = if (chomp == 1) {
                repeatN("\n", trailing)
            } else {
                ""
            }
            let bq = YPos(line: lineNo, tag: STR_TAG, raw: emptyOut)
            bq.quoted = true
            lastNode = bq
            return emptyOut
        }
        let body = if (style == r'|') {
            literalJoin(bodyLines, lastNonBlank)
        } else {
            foldLines(bodyLines, lastNonBlank)
        }
        let out = if (chomp == -1) {
            body
        } else if (chomp == 1) {
            body + repeatN("\n", trailing + 1)
        } else {
            body + "\n"
        }
        let bs = YPos(line: lineNo, tag: STR_TAG, raw: out)
        bs.quoted = true
        lastNode = bs
        return out
    }

    private func parseFlowOrScalar(s: String, lineNo: Int64): Any {
        enterDepth()
        try {
            return parseFlowOrScalarInner(s, lineNo)
        } finally {
            depth -= 1
        }
    }

    private func parseFlowOrScalarInner(s: String, lineNo: Int64): Any {
        if (s.startsWith("&")) {
            let sp = firstSpaceIdx(s)
            var name = ""
            var rest = ""
            if (sp.isNone()) {
                name = subRuneStr(s, 1, s.size)
            } else {
                name = subRuneStr(s, 1, sp.getOrThrow())
                rest = trimW(subRuneStr(s, sp.getOrThrow(), s.size))
            }
            var v: Any = JsonNull()
            if (rest != "") {
                v = parseFlowOrScalar(rest, lineNo)
            } else {
                lastNode = YPos(line: lineNo, tag: NULL_TAG)
            }
            anchors.add(name, v)
            anchorNodes.add(name, lastNode)
            return v
        }
        if (s.startsWith("*")) {
            let aliasName = trimW(subRuneStr(s, 1, s.size))
            let av = lookupAnchor(anchors, aliasName)
            lastNode = aliasNode(aliasName, lineNo)
            return av
        }
        if (s.startsWith("[") || s.startsWith("{")) {
            let fp = FlowParser(s, anchors, ordered: ordered, lineNo: lineNo, nodes: anchorNodes)
            let fv = fp.parseRoot()
            lastNode = fp.lastNode
            return fv
        }
        if (s.startsWith("\"") || s.startsWith("'")) {
            let (v, _) = scanQuoted(s.toRuneArray(), 0)
            let qs = YPos(line: lineNo, tag: STR_TAG, raw: v)
            qs.quoted = true
            lastNode = qs
            return v
        }
        let plain = stripPlainComment(s)
        let v = resolveScalar(plain)
        lastNode = YPos(line: lineNo, tag: ScalarTagOf(plain), raw: plain)
        return v
    }
}

class FlowParser {
    let r: Array<Rune>
    var i: Int64 = 0
    let anchors: HashMap<String, Any>
    let ordered: Bool
    // 多行 flow 在 YParser 里已被合并成一条 YLine（no = 首行），因此本节所有节点共用
    // lineNo：与 [ / { 的实际行一致，但 flow 内部换行的子节点只能近似到同一行。
    let lineNo: Int64
    let nodes: HashMap<String, YPos>
    var lastNode: YPos = YPos(line: 0, tag: NULL_TAG)
    // 嵌套深度闸：parseValue ↔ parseSeq/parseMap 是一圈没有天然上界的递归
    // （`[[[[…` 每层只吃 1 字节），必须显式记账。
    var depth: Int64 = 0

    init(text: String, anchors: HashMap<String, Any>, ordered!: Bool = false,
            lineNo!: Int64 = 0, nodes!: HashMap<String, YPos> = HashMap<String, YPos>()) {
        r = text.toRuneArray()
        this.anchors = anchors
        this.ordered = ordered
        this.lineNo = lineNo
        this.nodes = nodes
    }

    public func parseRoot(): Any {
        skipWs()
        let v = parseValue()
        skipWs()
        if (i < r.size && r[i] != r'#') {
            throw IllegalArgumentException("yaml: trailing characters in flow node")
        }
        return v
    }

    private func skipWs(): Unit {
        while (i < r.size && (r[i] == r' ' || r[i] == r'\t')) {
            i += 1
        }
    }

    private func parseValue(): Any {
        skipWs()
        if (i >= r.size) {
            lastNode = YPos(line: lineNo, tag: NULL_TAG)
            return JsonNull()
        }
        depth += 1
        if (depth > maxYamlNestingDepth) {
            throw IllegalArgumentException("yaml: nesting too deep (limit ${maxYamlNestingDepth})")
        }
        try {
            return parseValueInner()
        } finally {
            depth -= 1
        }
    }

    private func parseValueInner(): Any {
        let c = r[i]
        if (c == r'[') {
            return parseSeq()
        }
        if (c == r'{') {
            return parseMap()
        }
        if (c == r'"') {
            let (v, n) = scanQuoted(r, i)
            i = n
            let qv = YPos(line: lineNo, tag: STR_TAG, raw: v)
            qv.quoted = true
            lastNode = qv
            return v
        }
        if (c == r'\'') {
            let (v, n) = scanQuoted(r, i)
            i = n
            let qs2 = YPos(line: lineNo, tag: STR_TAG, raw: v)
            qs2.quoted = true
            lastNode = qs2
            return v
        }
        if (c == r'*') {
            i += 1
            let name = readPlainWord()
            let av = lookupAnchor(anchors, name)
            lastNode = match (nodes.get(name)) {
                case Some(n) => n
                case None => YPos(line: lineNo, tag: NULL_TAG)
            }
            return av
        }
        if (c == r'&') {
            i += 1
            let name = readPlainWord()
            skipWs()
            let v = parseValue()
            anchors.add(name, v)
            nodes.add(name, lastNode)
            return v
        }
        let plain = readPlain()
        let v = resolveScalar(plain)
        lastNode = YPos(line: lineNo, tag: ScalarTagOf(plain), raw: plain)
        return v
    }

    private func parseSeq(): ArrayList<Any> {
        i += 1
        let arr = ArrayList<Any>()
        let sn = YPos(line: lineNo, tag: SEQ_TAG)
        skipWs()
        if (i < r.size && r[i] == r']') {
            i += 1
            lastNode = sn
            return arr
        }
        while (true) {
            skipWs()
            if (i >= r.size) {
                throw IllegalArgumentException("yaml: unterminated flow sequence")
            }
            arr.add(parseValue())
            sn.addItem(lastNode)
            skipWs()
            if (i >= r.size) {
                throw IllegalArgumentException("yaml: unterminated flow sequence")
            }
            if (r[i] == r',') {
                i += 1
                skipWs()
                if (i < r.size && r[i] == r']') {
                    i += 1
                    break
                }
                continue
            }
            if (r[i] == r']') {
                i += 1
                break
            }
            throw IllegalArgumentException("yaml: bad flow sequence at offset ${i}")
        }
        lastNode = sn
        return arr
    }

    private func parseMap(): Any {
        i += 1
        let m = NewAnyMap(ordered)
        let mn = YPos(line: lineNo, tag: MAP_TAG)
        skipWs()
        if (i < r.size && r[i] == r'}') {
            i += 1
            lastNode = mn
            return m
        }
        while (true) {
            skipWs()
            if (i >= r.size) {
                throw IllegalArgumentException("yaml: unterminated flow mapping")
            }
            var key = ""
            var keyQuoted = false
            if (r[i] == r'"' || r[i] == r'\'') {
                let (k, n) = scanQuoted(r, i)
                key = k
                keyQuoted = true
                i = n
            } else {
                let rawKey = readPlainKey()
                key = trimW(rawKey)
            }
            skipWs()
            var v: Any = JsonNull()
            if (i < r.size && r[i] == r':') {
                i += 1
                skipWs()
                if (i < r.size && r[i] != r',' && r[i] != r'}') {
                    v = parseValue()
                } else {
                    lastNode = YPos(line: lineNo, tag: NULL_TAG)
                }
            } else {
                lastNode = YPos(line: lineNo, tag: NULL_TAG)
            }
            let ktag = if (keyQuoted) { STR_TAG } else { ScalarTagOf(key) }
            let kn = YPos(line: lineNo, tag: ktag, raw: key)
            kn.quoted = keyQuoted
            mn.addPair(kn, lastNode)
            AnyMapSet(m, key, v)
            skipWs()
            if (i >= r.size) {
                throw IllegalArgumentException("yaml: unterminated flow mapping")
            }
            if (r[i] == r',') {
                i += 1
                skipWs()
                if (i < r.size && r[i] == r'}') {
                    i += 1
                    break
                }
                continue
            }
            if (r[i] == r'}') {
                i += 1
                break
            }
            throw IllegalArgumentException("yaml: bad flow mapping at offset ${i}")
        }
        lastNode = mn
        return m
    }

    private func readPlain(): String {
        let start = i
        while (i < r.size) {
            let c = r[i]
            if (c == r',' || c == r']' || c == r'}') {
                break
            }
            if (c == r'#' && i > start && (r[i - 1] == r' ' || r[i - 1] == r'\t')) {
                break
            }
            i += 1
        }
        return trimW(String(r[start..i]))
    }

    private func readPlainKey(): String {
        let start = i
        while (i < r.size) {
            let c = r[i]
            if (c == r':' || c == r',' || c == r'}' || c == r']') {
                break
            }
            i += 1
        }
        return String(r[start..i])
    }

    private func readPlainWord(): String {
        let start = i
        while (i < r.size) {
            let c = r[i]
            if (c == r' ' || c == r'\t' || c == r',' || c == r']' || c == r'}') {
                break
            }
            i += 1
        }
        return String(r[start..i])
    }
}

private func isSeqEntry(content: String): Bool {
    if (content == "-") {
        return true
    }
    if (content.startsWith("- ")) {
        return true
    }
    if (content.startsWith("-\t")) {
        return true
    }
    return false
}

private func findKeyColon(content: String): Option<Int64> {
    let r = content.toRuneArray()
    if (r.size == 0) {
        return None
    }
    if (r[0] == r'[' || r[0] == r'{') {
        // flow 集合直接做键（`{a: 1}: x`）：跳过配对括号后若紧跟 ": "，该冒号才是键值分隔
        let closeOpt = matchCloseBracket(r, 0)
        if (closeOpt.isNone()) {
            return None
        }
        var j = closeOpt.getOrThrow() + 1
        while (j < r.size && (r[j] == r' ' || r[j] == r'\t')) {
            j += 1
        }
        if (j < r.size && r[j] == r':' &&
            (j + 1 >= r.size || r[j + 1] == r' ' || r[j + 1] == r'\t')) {
            return Some(j)
        }
        return None
    }
    var i: Int64 = 0
    var inQ = false
    var q: Rune = r' '
    while (i < r.size) {
        let c = r[i]
        if (inQ) {
            if (q == r'\'') {
                if (c == r'\'') {
                    if (i + 1 < r.size && r[i + 1] == r'\'') {
                        i += 2
                        continue
                    }
                    inQ = false
                }
            } else {
                if (c == r'\\') {
                    i += 2
                    continue
                }
                if (c == r'"') {
                    inQ = false
                }
            }
        } else {
            if (c == r'"' || c == r'\'') {
                inQ = true
                q = c
            } else if (c == r'[' || c == r'{') {
                return None
            } else if (c == r':') {
                if (i + 1 >= r.size || r[i + 1] == r' ' || r[i + 1] == r'\t') {
                    return Some(i)
                }
            } else if (c == r'#' && i > 0 && (r[i - 1] == r' ' || r[i - 1] == r'\t')) {
                return None
            }
        }
        i += 1
    }
    return None
}

// matchCloseBracket：从 open（指向 '[' 或 '{'）扫到与之配对的闭合括号，返回其下标。
// 引号内的括号不计（双引号用 \ 转义，单引号用 '' 转义）。
private func matchCloseBracket(r: Array<Rune>, open: Int64): Option<Int64> {
    let want = if (r[open] == r'[') { r']' } else { r'}' }
    var depth: Int64 = 0
    var i = open
    while (i < r.size) {
        let c = r[i]
        if (c == r'"' || c == r'\'') {
            let q = c
            i += 1
            while (i < r.size) {
                if (q == r'\'') {
                    if (r[i] == r'\'') {
                        if (i + 1 < r.size && r[i + 1] == r'\'') {
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                    continue
                }
                if (r[i] == r'\\') {
                    i += 2
                    continue
                }
                if (r[i] == r'"') {
                    i += 1
                    break
                }
                i += 1
            }
            continue
        }
        if (c == r'[' || c == r'{') {
            depth += 1
        } else if (c == r']' || c == r'}') {
            depth -= 1
            if (depth == 0) {
                return if (c == want) { Some(i) } else { None }
            }
        }
        i += 1
    }
    return None
}

private func parseKeyText(keyPart: String): String {
    if (keyPart.startsWith("\"") || keyPart.startsWith("'")) {
        let (s, _) = scanQuoted(keyPart.toRuneArray(), 0)
        return s
    }
    return keyPart
}

// keyTagOf：键节点 tag——<< 为 !!merge，引号键恒为 !!str，其余按隐式解析。
private func keyTagOf(keyPart: String, key: String): String {
    if (key == "<<") {
        return MERGE_TAG
    }
    if (keyPart.startsWith("\"") || keyPart.startsWith("'")) {
        return STR_TAG
    }
    return ScalarTagOf(key)
}

private func lookupAnchor(anchors: HashMap<String, Any>, name: String): Any {
    if (!anchors.contains(name)) {
        throw IllegalArgumentException("yaml: unknown anchor '${name}'")
    }
    return (anchors.get(name)).getOrThrow()
}

private func applyMerges(entries: Any, merges: ArrayList<Any>): Unit {
    for (src in merges) {
        applyOneMerge(entries, src)
    }
}

private func applyOneMerge(entries: Any, src: Any): Unit {
    // 合并源与目标均可为 HashMap 或 OrderedMap；仅目标未含的键生效（YAML merge 语义）
    if (IsAnyMap(src)) {
        for ((k, v) in AnyMapPairs(src)) {
            if (!AnyMapContains(entries, k)) {
                AnyMapSet(entries, k, v)
            }
        }
        return
    }
    if (src is ArrayList<Any>) {
        let a = (src as ArrayList<Any>).getOrThrow()
        for (e in a) {
            applyOneMerge(entries, e)
        }
        return
    }
    throw IllegalArgumentException("yaml: merge key requires a mapping or list of mappings")
}

private func scanQuoted(r: Array<Rune>, start: Int64): (String, Int64) {
    if (r[start] == r'\'') {
        return scanSQ(r, start)
    }
    return scanDQ(r, start)
}

private func scanSQ(r: Array<Rune>, start: Int64): (String, Int64) {
    let out = ArrayList<Rune>()
    var i: Int64 = start + 1
    while (i < r.size) {
        if (r[i] == r'\'') {
            if (i + 1 < r.size && r[i + 1] == r'\'') {
                out.add(r'\'')
                i += 2
                continue
            }
            return (String(out.toArray()), i + 1)
        }
        out.add(r[i])
        i += 1
    }
    throw IllegalArgumentException("yaml: unterminated single-quoted scalar")
}

private func scanDQ(r: Array<Rune>, start: Int64): (String, Int64) {
    let out = ArrayList<Rune>()
    var i: Int64 = start + 1
    while (i < r.size) {
        let c = r[i]
        if (c == r'"') {
            return (String(out.toArray()), i + 1)
        }
        if (c != r'\\') {
            out.add(c)
            i += 1
            continue
        }
        i += 1
        if (i >= r.size) {
            break
        }
        let e = r[i]
        if (e == r'n') {
            out.add(r'\n')
        } else if (e == r't') {
            out.add(r'\t')
        } else if (e == r'r') {
            out.add(r'\r')
        } else if (e == r'"') {
            out.add(r'"')
        } else if (e == r'\\') {
            out.add(r'\\')
        } else if (e == r'a') {
            out.add(Rune(7))
        } else if (e == r'b') {
            out.add(Rune(8))
        } else if (e == r'f') {
            out.add(Rune(12))
        } else if (e == r'v') {
            out.add(Rune(11))
        } else if (e == r'e') {
            out.add(Rune(27))
        } else if (e == r'0') {
            out.add(Rune(0))
        } else if (e == r'x' || e == r'u' || e == r'U') {
            let n = if (e == r'x') {
                2
            } else if (e == r'u') {
                4
            } else {
                8
            }
            var code: UInt32 = 0
            var d: Int64 = 0
            while (d < n) {
                if (i + 1 >= r.size) {
                    throw IllegalArgumentException("yaml: bad escape in double-quoted scalar")
                }
                i += 1
                let hv = digitValBase(r[i], 16)
                if (hv < 0) {
                    throw IllegalArgumentException("yaml: bad escape in double-quoted scalar")
                }
                code = code * 16 + UInt32(hv)
                d += 1
            }
            if (code >= 0xD800 && code <= 0xDFFF) {
                if (code <= 0xDBFF && i + 6 < r.size && r[i + 1] == r'\\' && r[i + 2] == r'u') {
                    var code2: UInt32 = 0
                    var d2: Int64 = 0
                    while (d2 < 4) {
                        let hv = digitValBase(r[i + 3 + d2], 16)
                        if (hv < 0) {
                            throw IllegalArgumentException("yaml: bad surrogate escape")
                        }
                        code2 = code2 * 16 + UInt32(hv)
                        d2 += 1
                    }
                    i += 6
                    let cp = 0x10000 + ((code - 0xD800) * 0x400) + (code2 - 0xDC00)
                    out.add(Rune(cp))
                } else {
                    out.add(Rune(0xFFFD))
                }
            } else {
                out.add(Rune(code))
            }
        } else {
            out.add(e)
        }
        i += 1
    }
    throw IllegalArgumentException("yaml: unterminated double-quoted scalar")
}

private func stripPlainComment(s: String): String {
    let r = s.toRuneArray()
    var i: Int64 = 0
    while (i < r.size) {
        if (r[i] == r'#') {
            if (i == 0 || r[i - 1] == r' ' || r[i - 1] == r'\t') {
                return trimW(String(r[0..i]))
            }
        }
        i += 1
    }
    return s
}

private func resolveScalar(text: String): Any {
    if (text == "") {
        return JsonNull()
    }
    if (text == "~" || text == "null" || text == "Null" || text == "NULL") {
        return JsonNull()
    }
    if (text == "true" || text == "True" || text == "TRUE") {
        return true
    }
    if (text == "false" || text == "False" || text == "FALSE") {
        return false
    }
    let iv = parseYamlInt(text)
    if (iv.isSome()) {
        return iv.getOrThrow()
    }
    if (looksLikeFloat(text)) {
        var norm = text
        if (norm.startsWith("+")) {
            norm = subRuneStr(norm, 1, norm.size)
        }
        if (norm.startsWith(".")) {
            norm = "0" + norm
        }
        if (norm.endsWith(".")) {
            norm = norm + "0"
        }
        try {
            return ParseFloatText(norm)
        } catch (e: Exception) {
            return text
        }
    }
    return text
}

// ScalarInfo：上游 resolve() 的完整落值口径——tag 决定报错文案，kind 决定
// 目标类型的接受矩阵（对应 Go resolved 的动态类型 int/uint64/float64/bool/string）。
// 位置树只需要 tag，structure/config 侧的类型判定需要 kind，故一并给出。
public let SK_NULL: Int64 = 0
public let SK_BOOL: Int64 = 1
public let SK_INT: Int64 = 2
public let SK_UINT: Int64 = 3
public let SK_FLOAT: Int64 = 4
public let SK_STR: Int64 = 5
public let SK_TIMESTAMP: Int64 = 6
public let SK_BINARY: Int64 = 7
public let SK_MERGE: Int64 = 8

// BoolWordOf：上游 d.scalar 在 reflect.Bool 目标上追加接受的 YAML 1.1 词表
// （resolve 只认真/假六种写法，y/yes/on/n/no/off 落值是字符串，由这里补）。
// 报错预检与 structure 的 GoYamlMode 解码共用，两处口径必须一致。
private let boolTrueWords: Array<String> = ["y", "Y", "yes", "Yes", "YES", "on", "On", "ON"]
private let boolFalseWords: Array<String> = ["n", "N", "no", "No", "NO", "off", "Off", "OFF"]

public func BoolWordOf(text: String): Option<Bool> {
    for (w in boolTrueWords) {
        if (text == w) {
            return Some(true)
        }
    }
    for (w in boolFalseWords) {
        if (text == w) {
            return Some(false)
        }
    }
    return None
}

public class ScalarInfo {
    public let tag: String
    public let kind: Int64
    // num：整数/浮点落值（SK_INT 为 Int64，SK_UINT 为 UInt64 的 Int64 近似，
    // SK_FLOAT 为 Float64）；溢出信息另由 uintMax 标记
    public var i64: Int64 = 0
    public var u64: UInt64 = UInt64(0)
    public var f64: Float64 = 0.0
    // special：非有限浮点的标记（1=+inf、2=-inf、3=nan）。本端拿不到 Inf/NaN
    // 字面量，而整型目标要按「超出范围」拒绝它们，故单列而不是塞进 f64。
    public var special: Int64 = 0

    public init(tag!: String, kind!: Int64) {
        this.tag = tag
        this.kind = kind
    }
}

public func ScalarTagOf(text: String): String {
    return ScalarResolve(text).tag
}

// ScalarResolve：上游 go.yaml.in/yaml/v3 resolve() 的移植（位置树/类型判定用）。
// 刻意不复用 resolveScalar 的落值结果——本端落值语义是既有行为（含 JSON 兼容面），
// 而上游 resolve 还认 `_` 分隔、0x/0o/0b、0 前缀八进制、.inf/.nan、时间戳等，
// 报错文案里的 !!tag 与接受矩阵必须按上游口径。引号标量由调用方直接给 !!str。
public func ScalarResolve(text: String): ScalarInfo {
    if (text == "" || text == "~" || text == "null" || text == "Null" || text == "NULL") {
        return ScalarInfo(tag: NULL_TAG, kind: SK_NULL)
    }
    if (text == "true" || text == "True" || text == "TRUE" ||
        text == "false" || text == "False" || text == "FALSE") {
        return ScalarInfo(tag: BOOL_TAG, kind: SK_BOOL)
    }
    if (text == "<<") {
        return ScalarInfo(tag: MERGE_TAG, kind: SK_MERGE)
    }
    if (isInfNanLiteral(text)) {
        let si = ScalarInfo(tag: FLOAT_TAG, kind: SK_FLOAT)
        let t = if (text.startsWith("-")) {
            subRuneStr(text, 1, text.size)
        } else {
            text
        }
        si.special = if (t == ".nan" || t == ".NaN" || t == ".NAN") {
            3
        } else if (text.startsWith("-")) {
            2
        } else {
            1
        }
        return si
    }
    // resolveTable 首字节提示：非 {+,-,数字,yYnNtTfFoO~,.} 开头一律 !!str
    let c0 = text.toRuneArray()[0]
    let isSign = c0 == r'+' || c0 == r'-'
    let isDigit = c0 >= r'0' && c0 <= r'9'
    let isMapChar = c0 == r'y' || c0 == r'Y' || c0 == r'n' || c0 == r'N' ||
        c0 == r't' || c0 == r'T' || c0 == r'f' || c0 == r'F' ||
        c0 == r'o' || c0 == r'O' || c0 == r'~'
    if (!isSign && !isDigit && !isMapChar && c0 != r'.') {
        return ScalarInfo(tag: STR_TAG, kind: SK_STR)
    }
    if (isMapChar) {
        // 已在 resolveMap 查过（true/false/null 族），其余按 !!str
        return ScalarInfo(tag: STR_TAG, kind: SK_STR)
    }
    if (c0 == r'.') {
        // '.' 开头：不在 map 里就只可能是普通浮点（.5 / .1e3）
        if (let Some(f) <- parseResolveFloat(text)) {
            let si = ScalarInfo(tag: FLOAT_TAG, kind: SK_FLOAT)
            si.f64 = f
            return si
        }
        return ScalarInfo(tag: STR_TAG, kind: SK_STR)
    }
    // 数字/符号开头：先时间戳，再整型（含下划线/多进制），再 yaml 风格浮点
    if (looksLikeTimestamp(text)) {
        return ScalarInfo(tag: TIMESTAMP_TAG, kind: SK_TIMESTAMP)
    }
    let plain = text.replace("_", "")
    if (let Some(iv) <- parseResolveInt(plain)) {
        let si = ScalarInfo(tag: INT_TAG, kind: SK_INT)
        si.i64 = iv
        return si
    }
    if (let Some(uv) <- parseResolveUint(plain)) {
        let si = ScalarInfo(tag: INT_TAG, kind: SK_UINT)
        si.u64 = uv
        return si
    }
    if (yamlStyleFloatMatch(plain)) {
        if (let Some(f) <- parseResolveFloat(plain)) {
            let si = ScalarInfo(tag: FLOAT_TAG, kind: SK_FLOAT)
            si.f64 = f
            return si
        }
    }
    return ScalarInfo(tag: STR_TAG, kind: SK_STR)
}

private func isInfNanLiteral(text: String): Bool {
    let t = if (text.startsWith("+") || text.startsWith("-")) {
        subRuneStr(text, 1, text.size)
    } else {
        text
    }
    return t == ".inf" || t == ".Inf" || t == ".INF" || t == ".nan" || t == ".NaN" || t == ".NAN"
}

// looksLikeTimestamp：对齐 parseTimestamp 的快筛（必须恰好 4 位数字后接 '-'）
// 加四种允许格式：日期、日期+T/t+RFC3339 时间、日期+空格+无时区时间。
private func looksLikeTimestamp(text: String): Bool {
    let r = text.toRuneArray()
    if (r.size < 5) {
        return false
    }
    var i: Int64 = 0
    while (i < 4) {
        if (r[i] < r'0' || r[i] > r'9') {
            return false
        }
        i += 1
    }
    if (r[4] != r'-') {
        return false
    }
    // 日期段：M-D（1~2 位月/日）
    var p: Int64 = 5
    let d1 = scanDigits(r, p)
    if (d1.n <= 0 || d1.n > 2) {
        return false
    }
    p = d1.pos
    if (p >= r.size || r[p] != r'-') {
        return false
    }
    p += 1
    let d2 = scanDigits(r, p)
    if (d2.n <= 0 || d2.n > 2) {
        return false
    }
    p = d2.pos
    if (p == r.size) {
        return true
    }
    let sep = r[p]
    if (sep != r'T' && sep != r't' && sep != r' ') {
        return false
    }
    p += 1
    let hh = scanDigits(r, p)
    if (hh.n < 1 || hh.n > 2 || p >= r.size) {
        return false
    }
    p = hh.pos
    if (p >= r.size || r[p] != r':') {
        return false
    }
    p += 1
    let mm = scanDigits(r, p)
    if (mm.n < 1 || mm.n > 2) {
        return false
    }
    p = mm.pos
    if (p < r.size && r[p] == r':') {
        p += 1
        let ss = scanDigits(r, p)
        if (ss.n < 1 || ss.n > 2) {
            return false
        }
        p = ss.pos
        if (p < r.size && r[p] == r'.') {
            p += 1
            let frac = scanDigits(r, p)
            if (frac.n <= 0) {
                return false
            }
            p = frac.pos
        }
    }
    if (p == r.size) {
        // "2006-1-2 15:4:5" 形式（无时区）仅允许空格分隔
        return sep == r' '
    }
    if (sep != r'T' && sep != r't') {
        return false
    }
    // 剩余为时区：Z/z 或 ±hh:mm
    let z = r[p]
    if (z == r'Z' || z == r'z') {
        return p + 1 == r.size
    }
    if (z != r'+' && z != r'-') {
        return false
    }
    p += 1
    let oh = scanDigits(r, p)
    if (oh.n < 1 || oh.n > 2) {
        return false
    }
    p = oh.pos
    if (p >= r.size) {
        return true
    }
    if (r[p] != r':') {
        return false
    }
    p += 1
    let om = scanDigits(r, p)
    return om.n >= 1 && om.n <= 2 && om.pos == r.size
}

class DigitScan {
    var n: Int64 = 0
    var pos: Int64 = 0
}

private func scanDigits(r: Array<Rune>, from: Int64): DigitScan {
    let d = DigitScan()
    var i = from
    while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
        i += 1
    }
    d.n = i - from
    d.pos = i
    return d
}

// yamlStyleFloatMatch：^[-+]?(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?$
private func yamlStyleFloatMatch(text: String): Bool {
    let r = text.toRuneArray()
    var i: Int64 = 0
    if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
        i += 1
    }
    let digits = scanDigits(r, i)
    if (digits.n == 0) {
        if (i >= r.size || r[i] != r'.') {
            return false
        }
        let frac = scanDigits(r, i + 1)
        if (frac.n == 0) {
            return false
        }
        i = frac.pos
    } else {
        i = digits.pos
        if (i < r.size && r[i] == r'.') {
            let frac = scanDigits(r, i + 1)
            i = frac.pos
        }
    }
    if (i < r.size && (r[i] == r'e' || r[i] == r'E')) {
        i += 1
        if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
            i += 1
        }
        let ed = scanDigits(r, i)
        if (ed.n == 0) {
            return false
        }
        i = ed.pos
    }
    return i == r.size
}

private func parseResolveInt(text: String): Option<Int64> {
    return parseYamlInt(text)
}

// parseResolveUint：Go strconv.ParseUint(plain, 0, 64)——仅接受非负、≤2^64-1
private func parseResolveUint(text: String): Option<UInt64> {
    if (text.startsWith("-") || text.startsWith("+")) {
        return None
    }
    let r = text.toRuneArray()
    var i: Int64 = 0
    var base: Int64 = 10
    if (r.size > 1 && r[0] == r'0') {
        let c = r[1]
        if (c == r'x' || c == r'X') {
            base = 16
            i = 2
        } else if (c == r'o' || c == r'O') {
            base = 8
            i = 2
        } else if (c == r'b' || c == r'B') {
            base = 2
            i = 2
        } else {
            base = 8
            i = 1
        }
    }
    if (i >= r.size) {
        return None
    }
    var v: UInt64 = UInt64(0)
    while (i < r.size) {
        let d = digitValBase(r[i], base)
        if (d < 0) {
            return None
        }
        let dv = UInt64(d)
        if (v > (UInt64(9223372036854775807) * UInt64(2) + UInt64(1) - dv) / UInt64(base)) {
            return None
        }
        v = v * UInt64(base) + dv
        i += 1
    }
    return Some(v)
}

private func parseResolveFloat(text: String): Option<Float64> {
    var norm = text
    if (norm.startsWith("+")) {
        norm = subRuneStr(norm, 1, norm.size)
    }
    if (norm.startsWith(".")) {
        norm = "0" + norm
    }
    if (norm.endsWith(".")) {
        norm = norm + "0"
    }
    try {
        return Some(ParseFloatText(norm))
    } catch (e: Exception) {
        return None
    }
}

private func parseYamlInt(text: String): Option<Int64> {
    let r = text.toRuneArray()
    var i: Int64 = 0
    var neg = false
    if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
        neg = r[i] == r'-'
        i += 1
    }
    if (i >= r.size) {
        return None
    }
    var base: Int64 = 10
    if (r[i] == r'0' && i + 1 < r.size) {
        let c = r[i + 1]
        if (c == r'x' || c == r'X') {
            base = 16
            i += 2
        } else if (c == r'o' || c == r'O') {
            base = 8
            i += 2
        } else if (c == r'b' || c == r'B') {
            base = 2
            i += 2
        }
    }
    if (i >= r.size) {
        return None
    }
    var v: Int64 = 0
    while (i < r.size) {
        let d = digitValBase(r[i], base)
        if (d < 0) {
            return None
        }
        if (v > (9223372036854775807 - d) / base) {
            return None
        }
        v = v * base + d
        i += 1
    }
    if (neg) {
        return Some(-v)
    }
    return Some(v)
}

private func looksLikeFloat(text: String): Bool {
    let r = text.toRuneArray()
    var i: Int64 = 0
    if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
        i += 1
    }
    var digits: Int64 = 0
    while (i < r.size && isDigitRune(r[i])) {
        i += 1
        digits += 1
    }
    if (i < r.size && r[i] == r'.') {
        i += 1
        while (i < r.size && isDigitRune(r[i])) {
            i += 1
            digits += 1
        }
    }
    if (digits == 0) {
        return false
    }
    if (i < r.size && (r[i] == r'e' || r[i] == r'E')) {
        i += 1
        if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
            i += 1
        }
        var ed: Int64 = 0
        while (i < r.size && isDigitRune(r[i])) {
            i += 1
            ed += 1
        }
        if (ed == 0) {
            return false
        }
    }
    return i == r.size
}

private func literalJoin(bodyLines: ArrayList<String>, lastNonBlank: Int64): String {
    let sb = StringBuilder()
    var k: Int64 = 0
    while (k <= lastNonBlank) {
        if (k > 0) {
            sb.append("\n")
        }
        sb.append((bodyLines.get(k)).getOrThrow())
        k += 1
    }
    return sb.toString()
}

private func foldLines(bodyLines: ArrayList<String>, lastNonBlank: Int64): String {
    let sb = StringBuilder()
    var prevMoreIndented = false
    var breakCount: Int64 = 0
    var first = true
    var k: Int64 = 0
    while (k <= lastNonBlank) {
        let ln = (bodyLines.get(k)).getOrThrow()
        if (ln == "") {
            breakCount += 1
            k += 1
            continue
        }
        if (!first) {
            if (breakCount > 0) {
                sb.append(repeatN("\n", breakCount))
            } else {
                if (ln.startsWith(" ") || prevMoreIndented) {
                    sb.append("\n")
                } else {
                    sb.append(" ")
                }
            }
        }
        breakCount = 0
        sb.append(ln)
        prevMoreIndented = ln.startsWith(" ")
        first = false
        k += 1
    }
    return sb.toString()
}

private func stripToIndent(raw: String, blockIndent: Int64): String {
    if (isBlankStr(raw)) {
        return ""
    }
    let b = raw.toArray()
    let n = if (blockIndent < 0) {
        0
    } else {
        blockIndent
    }
    if (n >= b.size) {
        return ""
    }
    return String.fromUtf8(b[n..b.size])
}

private func countIndent(raw: String): Int64 {
    let b = raw.toArray()
    var i: Int64 = 0
    while (i < b.size && b[i] == 0x20) {
        i += 1
    }
    return i
}

private func isBlankStr(raw: String): Bool {
    let b = raw.toArray()
    var i: Int64 = 0
    while (i < b.size) {
        let c = b[i]
        if (c != 0x20 && c != 0x09) {
            return false
        }
        i += 1
    }
    return true
}

private func countLeadWs(s: String): Int64 {
    let r = s.toRuneArray()
    var i: Int64 = 0
    while (i < r.size && (r[i] == r' ' || r[i] == r'\t')) {
        i += 1
    }
    return i
}

private func trimW(s: String): String {
    let r = s.toRuneArray()
    var a: Int64 = 0
    var z: Int64 = r.size
    while (a < z && (r[a] == r' ' || r[a] == r'\t' || r[a] == r'\r')) {
        a += 1
    }
    while (z > a && (r[z - 1] == r' ' || r[z - 1] == r'\t' || r[z - 1] == r'\r')) {
        z -= 1
    }
    if (a == 0 && z == r.size) {
        return s
    }
    return String(r[a..z])
}

private func subRuneStr(s: String, a: Int64, b: Int64): String {
    let r = s.toRuneArray()
    if (a >= b || a >= r.size || a < 0) {
        return ""
    }
    let bb = if (b > r.size) {
        r.size
    } else {
        b
    }
    return String(r[a..bb])
}

private func firstSpaceIdx(s: String): Option<Int64> {
    let r = s.toRuneArray()
    var i: Int64 = 0
    while (i < r.size) {
        if (r[i] == r' ' || r[i] == r'\t') {
            return Some(i)
        }
        i += 1
    }
    return None
}

private func isDigitRune(c: Rune): Bool {
    let u = UInt32(c)
    return u >= UInt32(r'0') && u <= UInt32(r'9')
}

private func digitValBase(c: Rune, base: Int64): Int64 {
    var d: Int64 = -1
    let u = UInt32(c)
    if (u >= UInt32(r'0') && u <= UInt32(r'9')) {
        d = Int64(u - UInt32(r'0'))
    } else if (u >= UInt32(r'a') && u <= UInt32(r'f')) {
        d = Int64(u - UInt32(r'a')) + 10
    } else if (u >= UInt32(r'A') && u <= UInt32(r'F')) {
        d = Int64(u - UInt32(r'A')) + 10
    }
    if (d < 0 || d >= base) {
        return -1
    }
    return d
}

private func repeatN(s: String, n: Int64): String {
    if (n <= 0) {
        return ""
    }
    let sb = StringBuilder()
    var k: Int64 = 0
    while (k < n) {
        sb.append(s)
        k += 1
    }
    return sb.toString()
}

private func marshalMap(m: HashMap<String, Any>, indent: Int64, sb: StringBuilder): Unit {
    let keys = sortKeys(m)
    for (k in keys) {
        appendIndent(sb, indent)
        sb.append(scalarText(k))
        appendMapValue((m.get(k)).getOrThrow(), indent, sb)
    }
}

private func marshalMapInline(m: HashMap<String, Any>, indent: Int64, sb: StringBuilder): Unit {
    let keys = sortKeys(m)
    var first = true
    for (k in keys) {
        if (!first) {
            appendIndent(sb, indent)
        }
        sb.append(scalarText(k))
        appendMapValue((m.get(k)).getOrThrow(), indent, sb)
        first = false
    }
}

private func appendMapValue(v: Any, indent: Int64, sb: StringBuilder): Unit {
    if (v is HashMap<String, Any>) {
        let mv = (v as HashMap<String, Any>).getOrThrow()
        if (mv.size == 0) {
            sb.append(": {}\n")
        } else {
            sb.append(":\n")
            marshalMap(mv, indent + 2, sb)
        }
        return
    }
    if (IsAnyMap(v)) {
        if (AnyMapLen(v) == 0) {
            sb.append(": {}\n")
        } else {
            sb.append(":\n")
            marshalAnyMap(v, indent + 2, sb)
        }
        return
    }
    if (v is ArrayList<Any>) {
        let av = (v as ArrayList<Any>).getOrThrow()
        if (av.size == 0) {
            sb.append(": []\n")
        } else {
            sb.append(":\n")
            marshalSeq(av, indent + 2, sb)
        }
        return
    }
    sb.append(": ")
    sb.append(scalarText(v))
    sb.append("\n")
}

private func marshalSeq(a: ArrayList<Any>, indent: Int64, sb: StringBuilder): Unit {
    for (e in a) {
        appendIndent(sb, indent)
        appendSeqEntry(e, indent, sb)
    }
}

private func marshalSeqInline(a: ArrayList<Any>, indent: Int64, sb: StringBuilder): Unit {
    var first = true
    for (e in a) {
        if (!first) {
            appendIndent(sb, indent)
        }
        appendSeqEntry(e, indent, sb)
        first = false
    }
}

// marshalAnyMap / marshalAnyMapInline：保序映射（OrderedMap）腿——键按插入序输出，其余形状与 HashMap 腿逐字一致。
// 为什么必须按插入序而不是 sortKeys：这类映射是保序解析（UnmarshalOrderedWithPos）的产物，重序列化丢序即语义漂移。
// 未识别时原形状会落 scalarText 抛 `yaml marshal: unsupported type`：adapter/provider 的 yaml.Marshal(schema)
// 因此对任何带嵌套块的 proxy-provider payload 直接失败，毁掉整份配置加载（批 183 realnest185，records/REALNEST-185.md）。
private func marshalAnyMap(m: Any, indent: Int64, sb: StringBuilder): Unit {
    for ((k, v) in AnyMapPairs(m)) {
        appendIndent(sb, indent)
        sb.append(scalarText(k))
        appendMapValue(v, indent, sb)
    }
}

private func marshalAnyMapInline(m: Any, indent: Int64, sb: StringBuilder): Unit {
    var first = true
    for ((k, v) in AnyMapPairs(m)) {
        if (!first) {
            appendIndent(sb, indent)
        }
        sb.append(scalarText(k))
        appendMapValue(v, indent, sb)
        first = false
    }
}

private func appendSeqEntry(e: Any, indent: Int64, sb: StringBuilder): Unit {
    sb.append("-")
    if (e is HashMap<String, Any>) {
        let mv = (e as HashMap<String, Any>).getOrThrow()
        if (mv.size == 0) {
            sb.append(" {}\n")
            return
        }
        sb.append(" ")
        marshalMapInline(mv, indent + 2, sb)
        return
    }
    if (IsAnyMap(e)) {
        if (AnyMapLen(e) == 0) {
            sb.append(" {}\n")
            return
        }
        sb.append(" ")
        marshalAnyMapInline(e, indent + 2, sb)
        return
    }
    if (e is ArrayList<Any>) {
        let av = (e as ArrayList<Any>).getOrThrow()
        if (av.size == 0) {
            sb.append(" []\n")
            return
        }
        sb.append(" ")
        marshalSeqInline(av, indent + 2, sb)
        return
    }
    sb.append(" ")
    sb.append(scalarText(e))
    sb.append("\n")
}

private func appendIndent(sb: StringBuilder, n: Int64): Unit {
    var k: Int64 = 0
    while (k < n) {
        sb.append(" ")
        k += 1
    }
}

private func sortKeys(m: HashMap<String, Any>): Array<String> {
    let arr = ArrayList<String>()
    for ((k, _) in m) {
        arr.add(k)
    }
    let out = arr.toArray()
    let n = out.size
    var i: Int64 = 1
    while (i < n) {
        let x = out[i]
        var j: Int64 = i - 1
        while (j >= 0 && out[j] > x) {
            out[j + 1] = out[j]
            j -= 1
        }
        out[j + 1] = x
        i += 1
    }
    return out
}

private func scalarText(v: Any): String {
    if (v is String) {
        return plainOrQuote((v as String).getOrThrow())
    }
    if (v is Bool) {
        if ((v as Bool).getOrThrow()) {
            return "true"
        }
        return "false"
    }
    if (v is Int64) {
        return "${(v as Int64).getOrThrow()}"
    }
    if (v is UInt64) {
        return "${(v as UInt64).getOrThrow()}"
    }
    if (v is Float64) {
        return "${(v as Float64).getOrThrow()}"
    }
    if (v is JsonNull) {
        return "null"
    }
    throw IllegalArgumentException("yaml marshal: unsupported type")
}

private func plainOrQuote(s: String): String {
    if (needsQuote(s)) {
        return quoteStr(s)
    }
    return s
}

private func needsQuote(s: String): Bool {
    if (s == "") {
        return true
    }
    if (s != trimW(s)) {
        return true
    }
    if (s.contains("\n") || s.contains("\t") || s.contains("\r")) {
        return true
    }
    let resolved = resolveScalar(s)
    if (!(resolved is String)) {
        return true
    }
    let r = s.toRuneArray()
    let c = r[0]
    if (c == r'!' || c == r'&' || c == r'*' || c == r'[' || c == r']' || c == r'{' || c == r'}' ||
        c == r'#' || c == r'|' || c == r'>' || c == r'@' || c == r'`' || c == r'"' || c == r'\'' ||
        c == r'%' || c == r',') {
        return true
    }
    if (c == r'-' || c == r'?' || c == r':') {
        if (r.size == 1 || r[1] == r' ') {
            return true
        }
    }
    if (s.contains(": ") || s.contains(" #")) {
        return true
    }
    if (s.endsWith(":")) {
        return true
    }
    return false
}

private func quoteStr(s: String): String {
    if (s.contains("\n") || s.contains("\t") || s.contains("\r") || s.contains("\"") || s.contains("\\")) {
        let r = s.toRuneArray()
        let out = ArrayList<Rune>()
        out.add(r'"')
        for (c in r) {
            if (c == r'"') {
                out.add(r'\\')
                out.add(r'"')
            } else if (c == r'\\') {
                out.add(r'\\')
                out.add(r'\\')
            } else if (c == r'\n') {
                out.add(r'\\')
                out.add(r'n')
            } else if (c == r'\t') {
                out.add(r'\\')
                out.add(r't')
            } else if (c == r'\r') {
                out.add(r'\\')
                out.add(r'r')
            } else {
                out.add(c)
            }
        }
        out.add(r'"')
        return String(out.toArray())
    }
    return "'" + s.replace("'", "''") + "'"
}
