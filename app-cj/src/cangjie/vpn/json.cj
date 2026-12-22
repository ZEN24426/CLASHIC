package clashic.vpn

import std.collection.ArrayList
import std.convert.*

/**
 * 最小 JSON 值模型与解析/规范化序列化。
 *
 * 序列化输出与 JS `JSON.stringify` 的规范形式一致：无空白、固定插入序、
 * 布尔小写、整数值输出无小数点、控制字符转义（\b\t\n\f\r 与 \u00XX）、
 * 非转义斜杠、非 ASCII 保留 UTF-8 原文。协议层靠「解析→校验→重序列化
 * 与原文比对」拒绝重复键、变体拼写与越界输入。
 */
public enum JsonValue {
    | JNull
    | JBool(Bool)
    | JNum(Float64)
    | JStr(String)
    | JArr(Array<JsonValue>)
    | JObj(Array<(String, JsonValue)>)
}

/** 取对象成员；无该键返回 None。 */
public func jsonGet(value: JsonValue, key: String): Option<JsonValue> {
    match (value) {
        case JObj(pairs) =>
            for ((k, v) in pairs) {
                if (k == key) {
                    return Some(v)
                }
            }
            return None
        case _ => return None
    }
}

/** 数值是否为可安全表示的整数。 */
func isIntegral(value: Float64): Bool {
    if (value >= 9007199254740992.0 || value <= -9007199254740992.0) {
        return false
    }
    return Float64(Int64(value)) == value
}

func numToString(value: Float64): String {
    if (isIntegral(value)) {
        return "${Int64(value)}"
    }
    return "${value}"
}

func escapeControl(c: UInt8): String {
    if (c == 0x08) {
        return "\\b"
    }
    if (c == 0x09) {
        return "\\t"
    }
    if (c == 0x0A) {
        return "\\n"
    }
    if (c == 0x0C) {
        return "\\f"
    }
    if (c == 0x0D) {
        return "\\r"
    }
    if (c == 0x22) {
        return "\\\""
    }
    if (c == 0x5C) {
        return "\\\\"
    }
    let hex = "0123456789abcdef".toArray()
    let hi = Int64(c / 16)
    let lo = Int64(c % 16)
    return "\\u00" + String.fromUtf8([hex[hi], hex[lo]])
}

/** 规范化序列化（JSON.stringify 语义）。 */
public func jsonSerialize(value: JsonValue): String {
    let sb = StringBuilder()
    serializeInto(value, sb)
    return sb.toString()
}

func serializeInto(value: JsonValue, sb: StringBuilder): Unit {
    match (value) {
        case JNull => sb.append("null")
        case JBool(b) => sb.append(if (b) { "true" } else { "false" })
        case JNum(n) => sb.append(numToString(n))
        case JStr(s) => serializeString(s, sb)
        case JArr(items) => serializeArray(items, sb)
        case JObj(pairs) => serializeObject(pairs, sb)
    }
}

func serializeArray(items: Array<JsonValue>, sb: StringBuilder): Unit {
    sb.append("[")
    var first = true
    for (item in items) {
        if (!first) {
            sb.append(",")
        }
        first = false
        serializeInto(item, sb)
    }
    sb.append("]")
}

func serializeObject(pairs: Array<(String, JsonValue)>, sb: StringBuilder): Unit {
    sb.append("{")
    var first = true
    for ((k, v) in pairs) {
        if (!first) {
            sb.append(",")
        }
        first = false
        serializeString(k, sb)
        sb.append(":")
        serializeInto(v, sb)
    }
    sb.append("}")
}

func serializeString(s: String, sb: StringBuilder): Unit {
    sb.append("\"")
    let bytes = s.toArray()
    var i = 0
    while (i < bytes.size) {
        let c = bytes[i]
        if (c < 0x20 || c == 0x22 || c == 0x5C) {
            sb.append(escapeControl(c))
        } else {
            sb.append(String.fromUtf8([c]))
        }
        i += 1
    }
    sb.append("\"")
}

class JsonParser {
    private let bytes: Array<UInt8>
    private var pos: Int64 = 0

    init(text: String) {
        bytes = text.toArray()
    }

    func parse(): Option<JsonValue> {
        skipSpace()
        let v = parseValue()
        if (v.isNone()) {
            return None
        }
        skipSpace()
        if (pos != Int64(bytes.size)) {
            return None
        }
        return v
    }

    func skipSpace(): Unit {
        while (pos < Int64(bytes.size)) {
            let c = bytes[pos]
            if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
                pos += 1
            } else {
                break
            }
        }
    }

    func peek(): Option<UInt8> {
        if (pos < Int64(bytes.size)) {
            return Some(bytes[pos])
        }
        return None
    }

    func parseValue(): Option<JsonValue> {
        let p = peek()
        if (p.isNone()) {
            return None
        }
        let c = p.getOrThrow()
        if (c == 0x7B) {
            return parseObject()
        }
        if (c == 0x5B) {
            return parseArray()
        }
        if (c == 0x22) {
            let s = parseString()
            if (s.isSome()) {
                return Some(JStr(s.getOrThrow()))
            }
            return None
        }
        if (c == 0x74 && eat("true")) {
            return Some(JBool(true))
        }
        if (c == 0x66 && eat("false")) {
            return Some(JBool(false))
        }
        if (c == 0x6E && eat("null")) {
            return Some(JNull)
        }
        if (c == 0x2D || (c >= 0x30 && c <= 0x39)) {
            return parseNumber()
        }
        return None
    }

    func eat(word: String): Bool {
        let w = word.toArray()
        if (pos + Int64(w.size) > Int64(bytes.size)) {
            return false
        }
        var i = 0
        while (i < w.size) {
            if (bytes[pos + Int64(i)] != w[i]) {
                return false
            }
            i += 1
        }
        pos += Int64(w.size)
        return true
    }

    func parseObject(): Option<JsonValue> {
        pos += 1
        let pairs = ArrayList<(String, JsonValue)>()
        skipSpace()
        if (peek() == Some(0x7D)) {
            pos += 1
            return Some(JObj(pairs.toArray()))
        }
        while (true) {
            skipSpace()
            if (peek() != Some(0x22)) {
                return None
            }
            let keyOpt = parseString()
            if (keyOpt.isNone()) {
                return None
            }
            skipSpace()
            if (peek() != Some(0x3A)) {
                return None
            }
            pos += 1
            skipSpace()
            let value = parseValue()
            if (value.isNone()) {
                return None
            }
            pairs.add((keyOpt.getOrThrow(), value.getOrThrow()))
            skipSpace()
            let sep = peek()
            if (sep == Some(0x2C)) {
                pos += 1
            } else if (sep == Some(0x7D)) {
                pos += 1
                return Some(JObj(pairs.toArray()))
            } else {
                return None
            }
        }
        return None
    }

    func parseArray(): Option<JsonValue> {
        pos += 1
        let items = ArrayList<JsonValue>()
        skipSpace()
        if (peek() == Some(0x5D)) {
            pos += 1
            return Some(JArr(items.toArray()))
        }
        while (true) {
            skipSpace()
            let value = parseValue()
            if (value.isNone()) {
                return None
            }
            items.add(value.getOrThrow())
            skipSpace()
            let sep = peek()
            if (sep == Some(0x2C)) {
                pos += 1
            } else if (sep == Some(0x5D)) {
                pos += 1
                return Some(JArr(items.toArray()))
            } else {
                return None
            }
        }
        return None
    }

    func parseString(): Option<String> {
        pos += 1
        let out = ArrayList<UInt8>()
        while (pos < Int64(bytes.size)) {
            let c = bytes[pos]
            if (c == 0x22) {
                pos += 1
                return Some(String.fromUtf8(out.toArray()))
            }
            if (c == 0x5C) {
                pos += 1
                if (pos >= Int64(bytes.size)) {
                    return None
                }
                if (!parseEscape(out)) {
                    return None
                }
                // parseEscape 把 pos 留在本次消费的最后一个字符上，
                // 由循环尾部的 pos += 1 前进。
            } else if (c < 0x20) {
                return None
            } else {
                out.add(c)
            }
            pos += 1
        }
        return None
    }

    /**
     * bytes[pos] 为转义指示字符；成功时写入 out 并把 pos 推进到本次
     * 消费的最后一个字符（简单转义不推进，\uXXXX 推进到最后一个十六进制位）。
     */
    func parseEscape(out: ArrayList<UInt8>): Bool {
        let e = bytes[pos]
        if (e == 0x22) {
            out.add(0x22)
            return true
        }
        if (e == 0x5C) {
            out.add(0x5C)
            return true
        }
        if (e == 0x2F) {
            out.add(0x2F)
            return true
        }
        if (e == 0x62) {
            out.add(0x08)
            return true
        }
        if (e == 0x66) {
            out.add(0x0C)
            return true
        }
        if (e == 0x6E) {
            out.add(0x0A)
            return true
        }
        if (e == 0x72) {
            out.add(0x0D)
            return true
        }
        if (e == 0x74) {
            out.add(0x09)
            return true
        }
        if (e == 0x75) {
            let cp = parseUnicodeEscape()
            if (cp.isNone()) {
                return false
            }
            appendCodepoint(out, cp.getOrThrow())
            return true
        }
        return false
    }

    func parseUnicodeEscape(): Option<Int64> {
        // pos 指向 'u'；读 4 位十六进制，必要时合并高位/低位代理对。
        if (pos + 4 >= Int64(bytes.size)) {
            return None
        }
        let hi = hex4(pos + 1)
        if (hi.isNone()) {
            return None
        }
        let value = hi.getOrThrow()
        if (value >= 0xD800 && value <= 0xDBFF) {
            // 高代理：必须跟 \uDC00..\uDFFF
            if (pos + 10 < Int64(bytes.size) && bytes[pos + 5] == 0x5C && bytes[pos + 6] == 0x75) {
                let lo = hex4(pos + 7)
                if (lo.isNone()) {
                    return None
                }
                let low = lo.getOrThrow()
                if (low >= 0xDC00 && low <= 0xDFFF) {
                    let merged = 0x10000 + (value - 0xD800) * 0x400 + (low - 0xDC00)
                    pos += 10
                    return Some(merged)
                }
            }
            return None
        }
        if (value >= 0xDC00 && value <= 0xDFFF) {
            return None
        }
        pos += 4
        return Some(value)
    }

    func hex4(start: Int64): Option<Int64> {
        var value: Int64 = 0
        var i = 0
        while (i < 4) {
            let c = bytes[start + Int64(i)]
            var d: Int64 = -1
            if (c >= 0x30 && c <= 0x39) {
                d = Int64(c - 0x30)
            } else if (c >= 0x61 && c <= 0x66) {
                d = Int64(c - 0x61) + 10
            } else if (c >= 0x41 && c <= 0x46) {
                d = Int64(c - 0x41) + 10
            }
            if (d < 0) {
                return None
            }
            value = value * 16 + d
            i += 1
        }
        return Some(value)
    }

    func appendCodepoint(out: ArrayList<UInt8>, cp: Int64): Unit {
        if (cp < 0x80) {
            out.add(UInt8(cp))
        } else if (cp < 0x800) {
            out.add(UInt8(0xC0 | (cp >> 6)))
            out.add(UInt8(0x80 | (cp & 0x3F)))
        } else if (cp < 0x10000) {
            out.add(UInt8(0xE0 | (cp >> 12)))
            out.add(UInt8(0x80 | ((cp >> 6) & 0x3F)))
            out.add(UInt8(0x80 | (cp & 0x3F)))
        } else {
            out.add(UInt8(0xF0 | (cp >> 18)))
            out.add(UInt8(0x80 | ((cp >> 12) & 0x3F)))
            out.add(UInt8(0x80 | ((cp >> 6) & 0x3F)))
            out.add(UInt8(0x80 | (cp & 0x3F)))
        }
    }

    func parseNumber(): Option<JsonValue> {
        let start = pos
        if (peek() == Some(0x2D)) {
            pos += 1
        }
        // 整数部分：0 单独，或 1-9 开头
        let first = peek()
        if (first == Some(0x30)) {
            pos += 1
        } else if (first.isSome() && first.getOrThrow() >= 0x31 && first.getOrThrow() <= 0x39) {
            skipDigits()
        } else {
            return None
        }
        // 小数部分
        if (peek() == Some(0x2E)) {
            pos += 1
            let before = pos
            skipDigits()
            if (pos == before) {
                return None
            }
        }
        // 指数
        let expMark = peek()
        if (expMark == Some(0x65) || expMark == Some(0x45)) {
            pos += 1
            let sign = peek()
            if (sign == Some(0x2B) || sign == Some(0x2D)) {
                pos += 1
            }
            let before = pos
            skipDigits()
            if (pos == before) {
                return None
            }
        }
        let token = String.fromUtf8(Array<UInt8>(Int64(pos - start), { i => bytes[start + i] }))
        match (Float64.tryParse(token)) {
            case Some(v) => return Some(JNum(v))
            case None => return None
        }
    }

    func skipDigits(): Unit {
        while (pos < Int64(bytes.size)) {
            let c = bytes[pos]
            if (c >= 0x30 && c <= 0x39) {
                pos += 1
            } else {
                break
            }
        }
    }
}

/** 解析 JSON 文本；任何语法错误返回 None。 */
public func jsonParse(text: String): Option<JsonValue> {
    return JsonParser(text).parse()
}
