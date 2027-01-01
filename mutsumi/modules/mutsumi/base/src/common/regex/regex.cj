package mutsumi_base.common.regex

import std.collection.ArrayList

const MAX_PATTERN_RUNES: Int64 = 8192
const MAX_STATES: Int64 = 16384
const MAX_REPEAT: Int64 = 1000
const MAX_PARSE_DEPTH: Int64 = 128
const MAX_GROUPS: Int64 = 64
const MAX_RUNE_CODE: Int64 = 0x10ffff

const OP_NOP: Int64 = 0
const OP_CHAR: Int64 = 1
const OP_DOT: Int64 = 2
const OP_CLASS: Int64 = 3
const OP_SPLIT: Int64 = 4
const OP_ASSERT: Int64 = 5
const OP_SAVE: Int64 = 6
const OP_MATCH: Int64 = 7

const AS_BOL: Int64 = 1
const AS_EOL: Int64 = 2
const AS_BOW: Int64 = 3
const AS_NWB: Int64 = 4
const AS_BOS: Int64 = 5
const AS_EOS: Int64 = 6

const A_EMPTY: Int64 = 0
const A_CHAR: Int64 = 1
const A_DOT: Int64 = 2
const A_CLASS: Int64 = 3
const A_ASSERT: Int64 = 4
const A_SEQ: Int64 = 5
const A_ALT: Int64 = 6
const A_REPEAT: Int64 = 7
const A_GROUP: Int64 = 8

private func foldLowerRune(r: Int64): Int64 {
    if (r >= 65 && r <= 90) {
        return r + 32
    }
    if (r >= 192 && r <= 222 && r != 215) {
        return r + 32
    }
    if (r >= 913 && r <= 937) {
        return r + 32
    }
    if (r >= 1040 && r <= 1071) {
        return r + 32
    }
    if (r == 1025) {
        return 1105
    }
    return r
}

private func isAsciiDigit(c: Int64): Bool {
    return c >= 48 && c <= 57
}

private func isHexDigit(c: Int64): Bool {
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
}

private func hexValue(c: Int64): Int64 {
    if (c >= 48 && c <= 57) {
        return c - 48
    }
    if (c >= 65 && c <= 70) {
        return c - 65 + 10
    }
    return c - 97 + 10
}

private func isWordRune(r: Int64): Bool {
    return (r >= 48 && r <= 57) || (r >= 65 && r <= 90) || (r >= 97 && r <= 122) || r == 95
}

private func appendDigitRanges(out: ArrayList<Int64>): Unit {
    out.add(48)
    out.add(57)
}

private func appendWordRanges(out: ArrayList<Int64>): Unit {
    out.add(48)
    out.add(57)
    out.add(65)
    out.add(90)
    out.add(95)
    out.add(95)
    out.add(97)
    out.add(122)
}

private func appendSpaceRanges(out: ArrayList<Int64>): Unit {
    out.add(9)
    out.add(13)
    out.add(32)
    out.add(32)
}

private func appendNonDigitRanges(out: ArrayList<Int64>): Unit {
    out.add(0)
    out.add(47)
    out.add(58)
    out.add(MAX_RUNE_CODE)
}

private func appendNonWordRanges(out: ArrayList<Int64>): Unit {
    out.add(0)
    out.add(47)
    out.add(58)
    out.add(64)
    out.add(91)
    out.add(94)
    out.add(96)
    out.add(96)
    out.add(123)
    out.add(MAX_RUNE_CODE)
}

private func appendNonSpaceRanges(out: ArrayList<Int64>): Unit {
    out.add(0)
    out.add(8)
    out.add(14)
    out.add(31)
    out.add(33)
    out.add(MAX_RUNE_CODE)
}

private func appendEscapeClass(c: Int64, out: ArrayList<Int64>): Bool {
    match (c) {
        case 100 => appendDigitRanges(out)
        return true
        case 68 => appendNonDigitRanges(out)
        return true
        case 119 => appendWordRanges(out)
        return true
        case 87 => appendNonWordRanges(out)
        return true
        case 115 => appendSpaceRanges(out)
        return true
        case 83 => appendNonSpaceRanges(out)
        return true
        case _ => return false
    }
}

private func appendPosixClass(name: String, out: ArrayList<Int64>): Bool {
    match (name) {
        case "alpha" => out.add(65)
        out.add(90)
        out.add(97)
        out.add(122)
        case "lower" => out.add(97)
        out.add(122)
        case "upper" => out.add(65)
        out.add(90)
        case "digit" => appendDigitRanges(out)
        case "alnum" => out.add(48)
        out.add(57)
        out.add(65)
        out.add(90)
        out.add(97)
        out.add(122)
        case "xdigit" => out.add(48)
        out.add(57)
        out.add(65)
        out.add(70)
        out.add(97)
        out.add(102)
        case "word" => appendWordRanges(out)
        case "space" => appendSpaceRanges(out)
        case "ascii" => out.add(0)
        out.add(127)
        case "blank" => out.add(9)
        out.add(9)
        out.add(32)
        out.add(32)
        case "cntrl" => out.add(0)
        out.add(31)
        out.add(127)
        out.add(127)
        case "print" => out.add(32)
        out.add(126)
        case "graph" => out.add(33)
        out.add(126)
        case "punct" =>
            out.add(33)
            out.add(47)
            out.add(58)
            out.add(64)
            out.add(91)
            out.add(96)
            out.add(123)
            out.add(126)
        case _ => return false
    }
    return true
}

private class AstNode {
    let kind: Int64
    var b: Int64
    var flag: Bool
    var neg: Bool
    var minRep: Int64
    var maxRep: Int64
    var lazy: Bool
    var ranges: ArrayList<Int64>
    var kids: ArrayList<AstNode>

    init(kind: Int64) {
        this.kind = kind
        this.b = 0
        this.flag = false
        this.neg = false
        this.minRep = 0
        this.maxRep = 0
        this.lazy = false
        this.ranges = ArrayList<Int64>()
        this.kids = ArrayList<AstNode>()
    }
}

private class NfaClass {
    let ranges: Array<Int64>
    let neg: Bool
    let ignoreCase: Bool

    init(ranges: ArrayList<Int64>, neg: Bool, ignoreCase: Bool) {
        this.ranges = ranges.toArray()
        this.neg = neg
        this.ignoreCase = ignoreCase
    }

    private func rawContains(r: Int64): Bool {
        var i: Int64 = 0
        while (i + 1 < ranges.size) {
            if (r >= ranges[i] && r <= ranges[i + 1]) {
                return true
            }
            i += 2
        }
        return false
    }

    func matches(r: Int64): Bool {
        var m = rawContains(r)
        if (ignoreCase && !m) {
            let lo = foldLowerRune(r)
            m = rawContains(lo) || rawContains(lo - 32) || rawContains(lo + 32)
        }
        if (neg) {
            return !m
        }
        return m
    }
}

private class RegexParser {
    private let src: Array<Int64>
    private var pos: Int64 = 0
    private var ignoreCase: Bool
    private var groupCount: Int64 = 0

    init(pattern: String, ignoreCase: Bool) {
        let runes = pattern.toRuneArray()
        if (Int64(runes.size) > MAX_PATTERN_RUNES) {
            throw IllegalArgumentException("regex: pattern exceeds max length ${MAX_PATTERN_RUNES} runes")
        }
        let arr = Array<Int64>(Int64(runes.size), repeat: 0)
        var i: Int64 = 0
        while (i < arr.size) {
            arr[i] = Int64(UInt32(runes[i]))
            i += 1
        }
        this.src = arr
        this.ignoreCase = ignoreCase
    }

    func totalGroups(): Int64 {
        return groupCount
    }

    private func peek(): Int64 {
        if (pos >= src.size) {
            return -1
        }
        return src[pos]
    }

    private func peekAt(offset: Int64): Int64 {
        if (pos + offset >= src.size) {
            return -1
        }
        return src[pos + offset]
    }

    private func fail(msg: String): Unit {
        throw IllegalArgumentException("regex: ${msg} at rune offset ${pos}")
    }

    func parseAll(): AstNode {
        let root = parseAlt(0)
        if (pos < src.size) {
            fail("unmatched closing parenthesis")
        }
        return root
    }

    private func parseAlt(depth: Int64): AstNode {
        if (depth > MAX_PARSE_DEPTH) {
            fail("nesting depth limit exceeded")
        }
        let branches = ArrayList<AstNode>()
        branches.add(parseSeq(depth))
        while (peek() == 124) {
            pos += 1
            branches.add(parseSeq(depth))
        }
        if (branches.size == 1) {
            return branches[0]
        }
        let node = AstNode(A_ALT)
        node.kids = branches
        return node
    }

    private func parseSeq(depth: Int64): AstNode {
        let items = ArrayList<AstNode>()
        while (pos < src.size && peek() != 124 && peek() != 41) {
            items.add(parseRepeat(depth))
        }
        if (items.isEmpty()) {
            return AstNode(A_EMPTY)
        }
        if (items.size == 1) {
            return items[0]
        }
        let node = AstNode(A_SEQ)
        node.kids = items
        return node
    }

    private func looksLikeBraceRepeat(): Bool {
        return peek() == 123 && isAsciiDigit(peekAt(1))
    }

    private func isQuantifierAhead(): Bool {
        let c = peek()
        if (c == 42 || c == 43 || c == 63) {
            return true
        }
        return looksLikeBraceRepeat()
    }

    private func parseRepeat(depth: Int64): AstNode {
        let atom = parseAtom(depth)
        let c = peek()
        var minR: Int64 = 1
        var maxR: Int64 = 1
        var hasQuant = false
        if (c == 42) {
            minR = 0
            maxR = -1
            pos += 1
            hasQuant = true
        } else if (c == 43) {
            minR = 1
            maxR = -1
            pos += 1
            hasQuant = true
        } else if (c == 63) {
            minR = 0
            maxR = 1
            pos += 1
            hasQuant = true
        } else if (looksLikeBraceRepeat()) {
            pos += 1
            var m: Int64 = 0
            while (isAsciiDigit(peek())) {
                m = m * 10 + (peek() - 48)
                if (m > MAX_REPEAT) {
                    fail("repeat count exceeds limit ${MAX_REPEAT}")
                }
                pos += 1
            }
            minR = m
            maxR = m
            if (peek() == 44) {
                pos += 1
                if (peek() == 125) {
                    maxR = -1
                } else {
                    if (!isAsciiDigit(peek())) {
                        fail("invalid repeat range")
                    }
                    var n: Int64 = 0
                    while (isAsciiDigit(peek())) {
                        n = n * 10 + (peek() - 48)
                        if (n > MAX_REPEAT) {
                            fail("repeat count exceeds limit ${MAX_REPEAT}")
                        }
                        pos += 1
                    }
                    maxR = n
                }
            }
            if (peek() != 125) {
                fail("unclosed or malformed repeat brace")
            }
            pos += 1
            hasQuant = true
            if (maxR >= 0 && minR > maxR) {
                fail("repeat min exceeds max")
            }
        }
        if (!hasQuant) {
            return atom
        }
        if (atom.kind == A_ASSERT || atom.kind == A_EMPTY) {
            fail("quantifier cannot apply to assertion or empty group")
        }
        var lazyFlag = false
        if (peek() == 63) {
            lazyFlag = true
            pos += 1
        }
        if (isQuantifierAhead()) {
            fail("multiple consecutive quantifiers")
        }
        let rep = AstNode(A_REPEAT)
        rep.minRep = minR
        rep.maxRep = maxR
        rep.lazy = lazyFlag
        rep.kids.add(atom)
        return rep
    }

    private func parseHexEscape(maxDigits: Int64): Int64 {
        if (peek() == 123) {
            pos += 1
            var v: Int64 = 0
            var count: Int64 = 0
            while (pos < src.size && peek() != 125) {
                if (!isHexDigit(peek()) || count >= 6) {
                    fail("invalid braced hex escape")
                }
                v = v * 16 + hexValue(peek())
                count += 1
                pos += 1
            }
            if (count == 0 || peek() != 125 || v > MAX_RUNE_CODE) {
                fail("invalid braced hex escape value")
            }
            pos += 1
            return v
        }
        var v: Int64 = 0
        var count: Int64 = 0
        while (count < maxDigits && isHexDigit(peek())) {
            v = v * 16 + hexValue(peek())
            count += 1
            pos += 1
        }
        if (count == 0) {
            fail("hex escape requires hex digits")
        }
        return v
    }

    private func parseClassItem(ranges: ArrayList<Int64>): (Int64, Bool) {
        let c = peek()
        pos += 1
        if (c != 92) {
            return (c, false)
        }
        let e = peek()
        if (e < 0) {
            fail("trailing backslash in character class")
        }
        if (appendEscapeClass(e, ranges)) {
            pos += 1
            return (0, true)
        }
        pos += 1
        match (e) {
            case 110 => return (10, false)
            case 114 => return (13, false)
            case 116 => return (9, false)
            case 102 => return (12, false)
            case 118 => return (11, false)
            case 48 => return (0, false)
            case 120 => return (parseHexEscape(2), false)
            case 117 => return (parseHexEscape(4), false)
            case 98 => return (8, false)
            case _ =>
                if ((e >= 65 && e <= 90) || (e >= 97 && e <= 122) || isAsciiDigit(e)) {
                    fail("unsupported escape in character class")
                }
                return (e, false)
        }
    }

    private func parseClass(): AstNode {
        let node = AstNode(A_CLASS)
        node.flag = ignoreCase
        if (peek() == 94) {
            node.neg = true
            pos += 1
        }
        var first = true
        while (pos < src.size) {
            let c = peek()
            if (c == 93 && !first) {
                pos += 1
                if (node.ranges.size == 0 && !node.neg) {
                    fail("empty character class")
                }
                return node
            }
            first = false
            if (c == 91 && peekAt(1) == 58) {
                pos += 2
                var posixNeg = false
                if (peek() == 94) {
                    posixNeg = true
                    pos += 1
                }
                let nameBytes = ArrayList<Byte>()
                while (pos < src.size && peek() != 58) {
                    let ch = peek()
                    if (ch > 127) {
                        fail("non-ascii posix class name")
                    }
                    nameBytes.add(UInt8(ch))
                    pos += 1
                }
                if (peek() != 58 || peekAt(1) != 93) {
                    fail("unclosed posix character class")
                }
                pos += 2
                if (!posixNeg) {
                    if (!appendPosixClass(String.fromUtf8(nameBytes.toArray()), node.ranges)) {
                        fail("unknown posix character class")
                    }
                } else {
                    let posRanges = ArrayList<Int64>()
                    if (!appendPosixClass(String.fromUtf8(nameBytes.toArray()), posRanges)) {
                        fail("unknown posix character class")
                    }
                    var cur: Int64 = 0
                    var ri: Int64 = 0
                    while (ri + 1 < posRanges.size) {
                        let lo = posRanges[ri]
                        let hi = posRanges[ri + 1]
                        if (lo > cur) {
                            node.ranges.add(cur)
                            node.ranges.add(lo - 1)
                        }
                        cur = hi + 1
                        ri += 2
                    }
                    if (cur <= 0x10ffff) {
                        node.ranges.add(cur)
                        node.ranges.add(0x10ffff)
                    }
                }
                continue
            }
            let (v1, isSet1) = parseClassItem(node.ranges)
            if (isSet1) {
                if (peek() == 45 && peekAt(1) != 93 && peekAt(1) != -1) {
                    fail("character class escape cannot be range endpoint")
                }
                continue
            }
            if (peek() == 45 && peekAt(1) != 93 && peekAt(1) != -1) {
                pos += 1
                let (v2, isSet2) = parseClassItem(node.ranges)
                if (isSet2 || v1 > v2) {
                    fail("invalid character class range")
                }
                node.ranges.add(v1)
                node.ranges.add(v2)
            } else {
                node.ranges.add(v1)
                node.ranges.add(v1)
            }
        }
        fail("unclosed character class")
        return node
    }

    private func assertNode(kind: Int64): AstNode {
        let n = AstNode(A_ASSERT)
        n.b = kind
        return n
    }

    private func literalNode(code: Int64): AstNode {
        let n = AstNode(A_CHAR)
        n.b = code
        n.flag = ignoreCase
        return n
    }

    private func escapeClassNode(kindCode: Int64): AstNode {
        let n = AstNode(A_CLASS)
        let _ = appendEscapeClass(kindCode, n.ranges)
        n.flag = ignoreCase
        return n
    }

    private func parseQuoted(): AstNode {
        let seq = ArrayList<AstNode>()
        while (pos < src.size) {
            if (peek() == 92 && peekAt(1) == 69) {
                pos += 2
                break
            }
            seq.add(literalNode(peek()))
            pos += 1
        }
        if (seq.isEmpty()) {
            return AstNode(A_EMPTY)
        }
        if (seq.size == 1) {
            return seq[0]
        }
        let node = AstNode(A_SEQ)
        node.kids = seq
        return node
    }

    private func parseAtom(depth: Int64): AstNode {
        let c = peek()
        if (c < 0) {
            fail("unexpected end of pattern")
        }
        if (c == 42 || c == 43 || c == 63) {
            fail("quantifier has no preceding atom")
        }
        pos += 1
        match (c) {
            case 46 => return AstNode(A_DOT)
            case 94 => return assertNode(AS_BOL)
            case 36 => return assertNode(AS_EOL)
            case 40 => return parseGroup(depth)
            case 91 => return parseClass()
            case 92 =>
                let e = peek()
                if (e < 0) {
                    fail("trailing backslash")
                }
                pos += 1
                if (appendEscapeClass(e, ArrayList<Int64>())) {
                    return escapeClassNode(e)
                }
                match (e) {
                    case 98 => return assertNode(AS_BOW)
                    case 66 => return assertNode(AS_NWB)
                    case 65 => return assertNode(AS_BOS)
                    case 122 => return assertNode(AS_EOS)
                    case 110 => return literalNode(10)
                    case 114 => return literalNode(13)
                    case 116 => return literalNode(9)
                    case 102 => return literalNode(12)
                    case 118 => return literalNode(11)
                    case 48 => return literalNode(0)
                    case 97 => return literalNode(7)
                    case 120 => return literalNode(parseHexEscape(2))
                    case 117 => return literalNode(parseHexEscape(4))
                    case 81 => return parseQuoted()
                    case _ =>
                        if ((e >= 65 && e <= 90) || (e >= 97 && e <= 122) || isAsciiDigit(e)) {
                            fail("unsupported or backreference escape")
                        }
                        return literalNode(e)
                }
            case _ => return literalNode(c)
        }
    }

    private func parseGroup(depth: Int64): AstNode {
        if (peek() == 63) {
            pos += 1
            let gc = peek()
            if (gc == 58) {
                pos += 1
                let inner = parseAlt(depth + 1)
                if (peek() != 41) {
                    fail("unclosed non-capturing group")
                }
                pos += 1
                return inner
            }
            if (gc == 105 || gc == 45) {
                var val = true
                if (gc == 45) {
                    val = false
                    pos += 1
                    if (peek() != 105) {
                        fail("unsupported inline flag")
                    }
                }
                pos += 1
                if (peek() == 41) {
                    pos += 1
                    ignoreCase = val
                    return AstNode(A_EMPTY)
                }
                if (peek() == 58) {
                    pos += 1
                    let savedIc = ignoreCase
                    ignoreCase = val
                    let inner = parseAlt(depth + 1)
                    if (peek() != 41) {
                        fail("unclosed scoped flag group")
                    }
                    pos += 1
                    ignoreCase = savedIc
                    return inner
                }
                fail("malformed inline flag group")
            }
            fail("unsupported group construct (?...); linear NFA supports () and (?:) only")
        }
        groupCount += 1
        if (groupCount > MAX_GROUPS) {
            fail("capture group count exceeds limit ${MAX_GROUPS}")
        }
        let g = groupCount
        let inner = parseAlt(depth + 1)
        if (peek() != 41) {
            fail("missing closing parenthesis")
        }
        pos += 1
        let node = AstNode(A_GROUP)
        node.b = g
        node.kids.add(inner)
        return node
    }
}

private class NfaFrag {
    let start: Int64
    let outs: ArrayList<Int64>

    init(start: Int64, outs: ArrayList<Int64>) {
        this.start = start
        this.outs = outs
    }
}

private func singleOut(pc: Int64, slot: Int64): ArrayList<Int64> {
    let l = ArrayList<Int64>()
    l.add(pc * 2 + slot)
    return l
}

private class NfaCompiler {
    let ops: ArrayList<Int64> = ArrayList<Int64>()
    let a: ArrayList<Int64> = ArrayList<Int64>()
    let b: ArrayList<Int64> = ArrayList<Int64>()
    let c: ArrayList<Int64> = ArrayList<Int64>()
    let classes: ArrayList<NfaClass> = ArrayList<NfaClass>()

    private func emit(op: Int64, bVal: Int64, cVal: Int64): Int64 {
        if (Int64(ops.size) >= MAX_STATES) {
            throw IllegalArgumentException("regex: NFA state count exceeds limit ${MAX_STATES}")
        }
        let pc = Int64(ops.size)
        ops.add(op)
        a.add(0)
        b.add(bVal)
        c.add(cVal)
        return pc
    }

    private func patch(outs: ArrayList<Int64>, target: Int64): Unit {
        for (ref in outs) {
            let pc = ref / 2
            if (ref % 2 == 0) {
                a[pc] = target
            } else {
                b[pc] = target
            }
        }
    }

    private func nopFrag(): NfaFrag {
        let pc = emit(OP_NOP, 0, 0)
        return NfaFrag(pc, singleOut(pc, 0))
    }

    private func concat(l: NfaFrag, r: NfaFrag): NfaFrag {
        patch(l.outs, r.start)
        return NfaFrag(l.start, r.outs)
    }

    private func compileStar(node: AstNode, lazyFlag: Bool): NfaFrag {
        let body = compileNode(node)
        let sp = emit(OP_SPLIT, 0, 0)
        patch(body.outs, sp)
        if (lazyFlag) {
            b[sp] = body.start
            return NfaFrag(sp, singleOut(sp, 0))
        } else {
            a[sp] = body.start
            return NfaFrag(sp, singleOut(sp, 1))
        }
    }

    private func compileOpt(node: AstNode, lazyFlag: Bool): NfaFrag {
        let body = compileNode(node)
        let sp = emit(OP_SPLIT, 0, 0)
        let outs = ArrayList<Int64>()
        for (r in body.outs) {
            outs.add(r)
        }
        if (lazyFlag) {
            b[sp] = body.start
            outs.add(sp * 2)
        } else {
            a[sp] = body.start
            outs.add(sp * 2 + 1)
        }
        return NfaFrag(sp, outs)
    }

    func compileNode(node: AstNode): NfaFrag {
        if (node.kind == A_EMPTY) {
                return nopFrag()
        }
        else if (node.kind == A_CHAR) {
            let icFlag: Int64 = if (node.flag) { 1 } else { 0 }
            let pc = emit(OP_CHAR, node.b, icFlag)
            return NfaFrag(pc, singleOut(pc, 0))
        }
        else if (node.kind == A_DOT) {
            let pc = emit(OP_DOT, 0, 0)
            return NfaFrag(pc, singleOut(pc, 0))
        }
        else if (node.kind == A_CLASS) {
            let cls = NfaClass(node.ranges, node.neg, node.flag)
            classes.add(cls)
            let pc = emit(OP_CLASS, Int64(classes.size - 1), 0)
            return NfaFrag(pc, singleOut(pc, 0))
        }
        else if (node.kind == A_ASSERT) {
            let pc = emit(OP_ASSERT, node.b, 0)
            return NfaFrag(pc, singleOut(pc, 0))
        }
        else if (node.kind == A_GROUP) {
            let s0 = emit(OP_SAVE, node.b * 2, 0)
            let sub = compileNode(node.kids[0])
            patch(singleOut(s0, 0), sub.start)
            let s1 = emit(OP_SAVE, node.b * 2 + 1, 0)
            patch(sub.outs, s1)
            return NfaFrag(s0, singleOut(s1, 0))
        }
        else if (node.kind == A_SEQ) {
            var acc = nopFrag()
            for (k in node.kids) {
                acc = concat(acc, compileNode(k))
            }
            return acc
        }
        else if (node.kind == A_ALT) {
            let branches = node.kids
            let n = Int64(branches.size)
            let first = compileNode(branches[0])
            if (n == 1) {
                return first
            }
            let merged = ArrayList<Int64>()
            for (r in first.outs) {
                merged.add(r)
            }
            let splits = ArrayList<Int64>()
            var j: Int64 = 0
            while (j < n - 1) {
                splits.add(emit(OP_SPLIT, 0, 0))
                j += 1
            }
            a[splits[0]] = first.start
            j = 1
            while (j < n - 1) {
                b[splits[j - 1]] = splits[j]
                let sub = compileNode(branches[j])
                a[splits[j]] = sub.start
                for (r in sub.outs) {
                    merged.add(r)
                }
                j += 1
            }
            let last = compileNode(branches[n - 1])
            b[splits[n - 2]] = last.start
            for (r in last.outs) {
                merged.add(r)
            }
            return NfaFrag(splits[0], merged)
        }
        else if (node.kind == A_REPEAT) {
            let minR = node.minRep
            let maxR = node.maxRep
            if (maxR == 0) {
                return nopFrag()
            }
            let pieces = ArrayList<NfaFrag>()
            var i: Int64 = 0
            while (i < minR) {
                pieces.add(compileNode(node.kids[0]))
                i += 1
            }
            if (maxR < 0) {
                pieces.add(compileStar(node.kids[0], node.lazy))
            } else {
                i = minR
                while (i < maxR) {
                    pieces.add(compileOpt(node.kids[0], node.lazy))
                    i += 1
                }
            }
            if (pieces.size == 0) {
                return nopFrag()
            }
            var acc = pieces[0]
            var k: Int64 = 1
            while (k < pieces.size) {
                acc = concat(acc, pieces[k])
                k += 1
            }
            return acc
        }
        else {
                return nopFrag()
        }
    }

    func finish(root: AstNode): Int64 {
        let s0 = emit(OP_SAVE, 0, 0)
        let body = compileNode(root)
        patch(singleOut(s0, 0), body.start)
        let s1 = emit(OP_SAVE, 1, 0)
        patch(body.outs, s1)
        let m = emit(OP_MATCH, 0, 0)
        patch(singleOut(s1, 0), m)
        return s0
    }
}

public class NfaMatchPosition {
    public let start: Int64
    public let end: Int64

    public init(start: Int64, end: Int64) {
        this.start = start
        this.end = end
    }
}

public class NfaMatchData {
    private let inputBytes: Array<Byte>
    private let byteOffsets: Array<Int64>
    private let spans: Array<Int64>
    private let groups: Int64

    init(inputBytes: Array<Byte>, byteOffsets: Array<Int64>, spans: Array<Int64>, groups: Int64) {
        this.inputBytes = inputBytes
        this.byteOffsets = byteOffsets
        this.spans = spans
        this.groups = groups
    }

    public func groupCount(): Int64 {
        return groups
    }

    public func matchPosition(group: Int64): NfaMatchPosition {
        if (group < 0 || group > groups) {
            throw IllegalArgumentException("regex: invalid group index ${group}")
        }
        let s = spans[group * 2]
        let e = spans[group * 2 + 1]
        if (s < 0 || e < 0) {
            return NfaMatchPosition(-1, -1)
        }
        return NfaMatchPosition(byteOffsets[s], byteOffsets[e])
    }

    public func matchString(group: Int64): String {
        let p = matchPosition(group)
        if (p.start < 0 || p.end < 0 || p.end < p.start) {
            return ""
        }
        return String.fromUtf8(inputBytes[p.start..p.end])
    }
}

private func pushWork(pc: Int64, slots: Array<Int64>, wp: ArrayList<Int64>, ws: ArrayList<Array<Int64>>): Unit {
    wp.add(pc)
    ws.add(slots)
}

public class NfaRegex {
    private let codeOp: Array<Int64>
    private let codeA: Array<Int64>
    private let codeB: Array<Int64>
    private let codeC: Array<Int64>
    private let classTable: Array<NfaClass>
    private let entryPc: Int64
    private let groupNum: Int64

    public init(pattern: String, ignoreCase!: Bool = false) {
        let parser = RegexParser(pattern, ignoreCase)
        let ast = parser.parseAll()
        this.groupNum = parser.totalGroups()
        let compiler = NfaCompiler()
        let entry = compiler.finish(ast)
        this.entryPc = entry
        this.codeOp = compiler.ops.toArray()
        this.codeA = compiler.a.toArray()
        this.codeB = compiler.b.toArray()
        this.codeC = compiler.c.toArray()
        this.classTable = compiler.classes.toArray()
    }

    public func stateCount(): Int64 {
        return Int64(codeOp.size)
    }

    public func groupCount(): Int64 {
        return groupNum
    }

    private func assertOk(kind: Int64, pos: Int64, runes: Array<Rune>, len: Int64): Bool {
        if (kind == AS_BOL || kind == AS_BOS) {
            return pos == 0
        }
        if (kind == AS_EOS) {
            return pos == len
        }
        if (kind == AS_EOL) {
            return pos == len || (pos == len - 1 && Int64(UInt32(runes[pos])) == 10)
        }
        let leftWord = if (pos > 0) { isWordRune(Int64(UInt32(runes[pos - 1]))) } else { false }
        let rightWord = if (pos < len) { isWordRune(Int64(UInt32(runes[pos]))) } else { false }
        let boundary = leftWord != rightWord
        if (kind == AS_BOW) {
            return boundary
        }
        return !boundary
    }

    private func consumingMatches(pc: Int64, r: Int64): Bool {
        let op = codeOp[pc]
        if (op == OP_CHAR) {
            if (codeC[pc] == 1) {
                let f = foldLowerRune(r)
                let lit = foldLowerRune(codeB[pc])
                return f == lit || r == codeB[pc]
            }
            return r == codeB[pc]
        }
        if (op == OP_DOT) {
            return r != 10
        }
        return classTable[Int64(codeB[pc])].matches(r)
    }

    private func copySlots(src: Array<Int64>): Array<Int64> {
        return Array<Int64>(src.size, { i => src[i] })
    }

    private func runSearch(runes: Array<Rune>, fromRune: Int64, unanchored: Bool,
            requireFull: Bool, wantCaps: Bool): Option<Array<Int64>> {
        let len = Int64(runes.size)
        let nStates = Int64(codeOp.size)
        let visited = Array<Int64>(nStates, repeat: -1)
        let slotLen = 2 * (groupNum + 1)
        let freshSlots = Array<Int64>(slotLen, repeat: -1)
        var gen: Int64 = 0
        let workPc = ArrayList<Int64>()
        let workSlots = ArrayList<Array<Int64>>()
        var seedsPc = ArrayList<Int64>()
        var seedsSlots = ArrayList<Array<Int64>>()
        seedsPc.add(entryPc)
        seedsSlots.add(freshSlots)
        var hasBest = false
        var bestSlots = freshSlots
        let curPc = ArrayList<Int64>()
        let curSlots = ArrayList<Array<Int64>>()
        var nextPc = ArrayList<Int64>()
        var nextSlots = ArrayList<Array<Int64>>()

        var pos: Int64 = fromRune
        while (pos <= len) {
            gen += 1
            curPc.clear()
            curSlots.clear()
            workPc.clear()
            workSlots.clear()
            var si = Int64(seedsPc.size) - 1
            while (si >= 0) {
                workPc.add(seedsPc[si])
                workSlots.add(seedsSlots[si])
                si -= 1
            }
            var stopClosure = false
            while (workPc.size > 0) {
                let lastIdx = workPc.size - 1
                let pc = workPc[lastIdx]
                let sl = workSlots[lastIdx]
                workPc.remove(at: lastIdx)
                workSlots.remove(at: lastIdx)
                if (visited[pc] == gen) {
                    continue
                }
                visited[pc] = gen
                if (codeOp[pc] == OP_NOP) {
                        pushWork(codeA[pc], sl, workPc, workSlots)
                }
                else if (codeOp[pc] == OP_SAVE) {
                    if (wantCaps) {
                        let nsl = copySlots(sl)
                        nsl[codeB[pc]] = pos
                        pushWork(codeA[pc], nsl, workPc, workSlots)
                    } else {
                        pushWork(codeA[pc], sl, workPc, workSlots)
                    }
                }
                else if (codeOp[pc] == OP_ASSERT) {
                    if (assertOk(codeB[pc], pos, runes, len)) {
                        pushWork(codeA[pc], sl, workPc, workSlots)
                    }
                }
                else if (codeOp[pc] == OP_SPLIT) {
                    pushWork(codeB[pc], sl, workPc, workSlots)
                    pushWork(codeA[pc], sl, workPc, workSlots)
                }
                else if (codeOp[pc] == OP_MATCH) {
                    if (!requireFull || pos == len) {
                        bestSlots = sl
                        hasBest = true
                        stopClosure = true
                    }
                }
                else {
                    curPc.add(pc)
                    curSlots.add(sl)
                }
                if (stopClosure) {
                    break
                }
            }
            if (pos == len) {
                break
            }
            nextPc.clear()
            nextSlots.clear()
            let r = Int64(UInt32(runes[pos]))
            var ci: Int64 = 0
            while (ci < Int64(curPc.size)) {
                let cpc = curPc[ci]
                if (consumingMatches(cpc, r)) {
                    nextPc.add(codeA[cpc])
                    nextSlots.add(curSlots[ci])
                }
                ci += 1
            }
            if (!hasBest && unanchored) {
                nextPc.add(entryPc)
                nextSlots.add(freshSlots)
            }
            if (nextPc.size == 0) {
                break
            }
            let tmpPc = seedsPc
            let tmpSlots = seedsSlots
            seedsPc = nextPc
            seedsSlots = nextSlots
            nextPc = tmpPc
            nextSlots = tmpSlots
            pos += 1
        }
        if (hasBest) {
            return Some(bestSlots)
        }
        return None
    }

    private func computeByteOffsets(runes: Array<Rune>): Array<Int64> {
        let offsets = Array<Int64>(Int64(runes.size) + 1, repeat: 0)
        var bytePos: Int64 = 0
        var i: Int64 = 0
        while (i < Int64(runes.size)) {
            offsets[i] = bytePos
            let r = Int64(UInt32(runes[i]))
            if (r < 0x80) {
                bytePos += 1
            } else if (r < 0x800) {
                bytePos += 2
            } else if (r < 0x10000) {
                bytePos += 3
            } else {
                bytePos += 4
            }
            i += 1
        }
        offsets[i] = bytePos
        return offsets
    }

    // 子串搜索匹配：目标串中任意子串命中即返回 true。
    public func matches(s: String): Bool {
        let runes = s.toRuneArray()
        return runSearch(runes, 0, true, false, false).isSome()
    }

    // 整串精确匹配：要求从位置 0 开始且消费完整个字符串。
    public func matchesEntire(s: String): Bool {
        let runes = s.toRuneArray()
        return runSearch(runes, 0, false, true, false).isSome()
    }

    // 非重叠左most优先匹配列表，matchPosition 返回 UTF-8 字节偏移，供替换展开使用。
    public func findAll(s: String, group!: Bool = true): ArrayList<NfaMatchData> {
        let _ = group
        let out = ArrayList<NfaMatchData>()
        let runes = s.toRuneArray()
        let len = Int64(runes.size)
        let bytes = s.toArray()
        let byteOffsets = computeByteOffsets(runes)
        var searchFrom: Int64 = 0
        while (searchFrom <= len) {
            let res = runSearch(runes, searchFrom, true, false, true)
            match (res) {
                case Some(sp) =>
                    out.add(NfaMatchData(bytes, byteOffsets, sp, groupNum))
                    let s0 = sp[0]
                    let e0 = sp[1]
                    if (e0 <= s0) {
                        searchFrom = s0 + 1
                    } else {
                        searchFrom = e0
                    }
                case None => break
            }
        }
        return out
    }
}
