package mutsumi_schema.common.json

// Marshal：对齐 Go encoding/json 的序列化语义（零运行时反射实现）。
// - 自定义类型实现 JsonSerializable（WriteJson 按字段声明顺序显式写出）
// - OptVal<T> 等可选包装实现 OptionalJsonValue（未 set 输出 null）
// - 浮点输出 Go 最短往返表示（'f' / 'e' 规则同 Go json：abs<1e-6 或 >=1e21 用指数）
// - 默认 HTML 转义（<、>、& → \u003c 等），MarshalNoEscapeHTML 关闭
// - HashMap key 排序输出（对齐 Go json.Marshal 的 map 行为）

import std.collection.ArrayList
import std.collection.HashMap
import std.collection.HashSet
import std.convert.*
import std.sort.sort

import std.core.StringBuilder

// JsonSerializable：显式 JSON 序列化接口。实现方须按 Go 目标结构体字段声明序
// 依次写出键值；escapeHTML 透传给 WriteEscapedString / EncodeKey。
public interface JsonSerializable {
    func WriteJson(sb: StringBuilder, escapeHTML: Bool): Unit
}

// OptionalJsonValue：可选包装（如 structure.OptVal<T>）与 json 包解耦的桥接接口。
// 未赋值返回 None（编码为 null），已赋值返回 Some(内部值)。
public interface OptionalJsonValue {
    func OptionalJsonItem(): Option<Any>
}

public func Marshal(v: Any): String {
    let sb = StringBuilder()
    marshalValue(v, sb, true)
    return sb.toString()
}

public func MarshalNoEscapeHTML(v: Any): String {
    let sb = StringBuilder()
    marshalValue(v, sb, false)
    return sb.toString()
}

// MarshalList / MarshalMap：显式泛型容器入口，避免动态 Any 逐元素类型分派。
public func MarshalList<T>(arr: ArrayList<T>, escapeHTML!: Bool = true): String {
    let sb = StringBuilder()
    marshalGenericList(arr, sb, escapeHTML)
    return sb.toString()
}

public func MarshalMap<V>(m: HashMap<String, V>, escapeHTML!: Bool = true): String {
    let sb = StringBuilder()
    marshalGenericMap(m, sb, escapeHTML)
    return sb.toString()
}

// WriteEscapedString：供显式 WriteJson 实现写字符串值（含引号与 HTML 转义口径）。
public func WriteEscapedString(sb: StringBuilder, s: String, escapeHTML: Bool): Unit {
    encodeString(sb, s, escapeHTML)
}

// WriteJSONKey：与 map 序列化一致的键名输出（默认 HTML 转义）。
public func WriteJSONKey(sb: StringBuilder, k: String): Unit {
    encodeString(sb, k, true)
}

// IsJSONEmpty：对齐 omitempty 的空值判定（供显式 WriteJson 判断可选字段是否省略）。
public func IsJSONEmpty(v: Any): Bool {
    if (let Some(s) <- (v as String)) {
        return s == ""
    }
    if (let Some(b) <- (v as Bool)) {
        return !b
    }
    if (let Some(n) <- (v as Int64)) {
        return n == 0
    }
    if (let Some(n) <- (v as Int32)) {
        return n == Int32(0)
    }
    if (let Some(n) <- (v as Int16)) {
        return n == Int16(0)
    }
    if (let Some(n) <- (v as Int8)) {
        return n == Int8(0)
    }
    if (let Some(n) <- (v as UInt64)) {
        return n == UInt64(0)
    }
    if (let Some(n) <- (v as UInt32)) {
        return n == UInt32(0)
    }
    if (let Some(n) <- (v as UInt16)) {
        return n == UInt16(0)
    }
    if (let Some(n) <- (v as UInt8)) {
        return n == UInt8(0)
    }
    if (let Some(f) <- (v as Float64)) {
        return f == 0.0
    }
    if (let Some(f) <- (v as Float32)) {
        return f == Float32(0.0)
    }
    if (v is JsonNull) {
        return true
    }
    if (let Some(arr) <- (v as ArrayList<Any>)) {
        return arr.size == 0
    }
    if (let Some(arr) <- (v as ArrayList<String>)) {
        return arr.size == 0
    }
    if (let Some(o) <- (v as OptionalJsonValue)) {
        return o.OptionalJsonItem().isNone()
    }
    return false
}

// ===== 动态值序列化（Parse 产出的动态树 + 显式接口/具体集合） =====

func marshalValue(v: Any, sb: StringBuilder, esc: Bool): Unit {
    // 按实际负载频次排序：String / Int64 / Bool / map / list 占绝大多数。
    if (let Some(x) <- (v as String)) {
        encodeString(sb, x, esc)
        return
    }
    if (let Some(x) <- (v as Int64)) {
        sb.append("${x}")
        return
    }
    if (let Some(x) <- (v as Bool)) {
        sb.append(if (x) {
            "true"
        } else {
            "false"
        })
        return
    }
    if (let Some(m) <- (v as HashMap<String, Any>)) {
        marshalGenericMap(m, sb, esc)
        return
    }
    if (let Some(arr) <- (v as ArrayList<Any>)) {
        marshalGenericList(arr, sb, esc)
        return
    }
    if (let Some(x) <- (v as RawJson)) {
        sb.append(x.raw)
        return
    }
    if (v is JsonNull) {
        sb.append("null")
        return
    }
    if (let Some(x) <- (v as Float64)) {
        sb.append(formatFloatJSON(x))
        return
    }
    if (let Some(x) <- (v as Int32)) {
        sb.append("${x}")
        return
    }
    if (let Some(x) <- (v as Int16)) {
        sb.append("${x}")
        return
    }
    if (let Some(x) <- (v as Int8)) {
        sb.append("${x}")
        return
    }
    if (let Some(x) <- (v as UInt64)) {
        sb.append("${x}")
        return
    }
    if (let Some(x) <- (v as UInt32)) {
        sb.append("${x}")
        return
    }
    if (let Some(x) <- (v as UInt16)) {
        sb.append("${x}")
        return
    }
    if (let Some(x) <- (v as UInt8)) {
        sb.append("${x}")
        return
    }
    if (let Some(x) <- (v as Float32)) {
        sb.append(formatFloatJSON32(x))
        return
    }
    // 显式接口与可选包装（替代类字段遍历与 OptVal 类型名判断）
    if (let Some(j) <- (v as JsonSerializable)) {
        j.WriteJson(sb, esc)
        return
    }
    if (let Some(o) <- (v as OptionalJsonValue)) {
        match (o.OptionalJsonItem()) {
            case Some(iv) => marshalValue(iv, sb, esc)
            case None => sb.append("null")
        }
        return
    }
    // 具体元素类型集合快路：泛型实参不同则 is 不命中上面的 canonical 分支
    if (v is ArrayList<String>) {
        marshalRawList((v as ArrayList<String>).getOrThrow(), sb, esc)
        return
    }
    if (v is ArrayList<Int64>) {
        let arr = (v as ArrayList<Int64>).getOrThrow()
        marshalNumList(arr.size, { x => "${arr[x]}" }, sb)
        return
    }
    if (v is ArrayList<UInt32>) {
        let arr = (v as ArrayList<UInt32>).getOrThrow()
        marshalNumList(arr.size, { x => "${arr[x]}" }, sb)
        return
    }
    if (v is ArrayList<UInt64>) {
        let arr = (v as ArrayList<UInt64>).getOrThrow()
        marshalNumList(arr.size, { x => "${arr[x]}" }, sb)
        return
    }
    if (v is ArrayList<Int32>) {
        let arr = (v as ArrayList<Int32>).getOrThrow()
        marshalNumList(arr.size, { x => "${arr[x]}" }, sb)
        return
    }
    if (v is ArrayList<Bool>) {
        marshalBoolList((v as ArrayList<Bool>).getOrThrow(), sb)
        return
    }
    if (v is ArrayList<HashMap<String, Any>>) {
        marshalGenericList((v as ArrayList<HashMap<String, Any>>).getOrThrow(), sb, esc)
        return
    }
    if (v is ArrayList<HashMap<String, String>>) {
        marshalGenericList((v as ArrayList<HashMap<String, String>>).getOrThrow(), sb, esc)
        return
    }
    if (v is ArrayList<RawJson>) {
        marshalGenericList((v as ArrayList<RawJson>).getOrThrow(), sb, esc)
        return
    }
    if (v is ArrayList<Float64>) {
        marshalGenericList((v as ArrayList<Float64>).getOrThrow(), sb, esc)
        return
    }
    if (v is ArrayList<Float32>) {
        marshalGenericList((v as ArrayList<Float32>).getOrThrow(), sb, esc)
        return
    }
    if (let Some(arr) <- (v as Array<String>)) {
        sb.append("[")
        var i: Int64 = 0
        while (i < arr.size) {
            if (i > 0) {
                sb.append(",")
            }
            encodeString(sb, arr[i], esc)
            i += 1
        }
        sb.append("]")
        return
    }
    if (v is HashMap<String, String>) {
        marshalGenericMap((v as HashMap<String, String>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, RawJson>) {
        marshalGenericMap((v as HashMap<String, RawJson>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, UInt16>) {
        marshalGenericMap((v as HashMap<String, UInt16>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, Int64>) {
        marshalGenericMap((v as HashMap<String, Int64>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, UInt64>) {
        marshalGenericMap((v as HashMap<String, UInt64>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, UInt32>) {
        marshalGenericMap((v as HashMap<String, UInt32>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, Bool>) {
        marshalGenericMap((v as HashMap<String, Bool>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, Float64>) {
        marshalGenericMap((v as HashMap<String, Float64>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, HashMap<String, Any>>) {
        marshalGenericMap((v as HashMap<String, HashMap<String, Any>>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, ArrayList<String>>) {
        marshalGenericMap((v as HashMap<String, ArrayList<String>>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashMap<String, ArrayList<Any>>) {
        marshalGenericMap((v as HashMap<String, ArrayList<Any>>).getOrThrow(), sb, esc)
        return
    }
    if (v is HashSet<String>) {
        marshalRawSet((v as HashSet<String>).getOrThrow(), sb, esc)
        return
    }
    throw IllegalArgumentException("json: unsupported value")
}

// ===== 具体类型集合序列化 =====

func marshalRawList(arr: ArrayList<String>, sb: StringBuilder, esc: Bool): Unit {
    sb.append("[")
    var i: Int64 = 0
    while (i < arr.size) {
        if (i > 0) {
            sb.append(",")
        }
        encodeString(sb, arr[i], esc)
        i += 1
    }
    sb.append("]")
}

func marshalRawSet(set: HashSet<String>, sb: StringBuilder, esc: Bool): Unit {
    sb.append("[")
    var first = true
    for (s in set) {
        if (!first) {
            sb.append(",")
        }
        first = false
        encodeString(sb, s, esc)
    }
    sb.append("]")
}

func marshalNumList(size: Int64, at: (Int64) -> String, sb: StringBuilder): Unit {
    sb.append("[")
    var i: Int64 = 0
    while (i < size) {
        if (i > 0) {
            sb.append(",")
        }
        sb.append(at(i))
        i += 1
    }
    sb.append("]")
}

func marshalBoolList(arr: ArrayList<Bool>, sb: StringBuilder): Unit {
    sb.append("[")
    var i: Int64 = 0
    while (i < arr.size) {
        if (i > 0) {
            sb.append(",")
        }
        sb.append(if (arr[i]) {
            "true"
        } else {
            "false"
        })
        i += 1
    }
    sb.append("]")
}

func marshalGenericList<T>(arr: ArrayList<T>, sb: StringBuilder, esc: Bool): Unit {
    sb.append("[")
    var i: Int64 = 0
    while (i < arr.size) {
        if (i > 0) {
            sb.append(",")
        }
        marshalValue(arr[i], sb, esc)
        i += 1
    }
    sb.append("]")
}

func marshalGenericMap<V>(m: HashMap<String, V>, sb: StringBuilder, esc: Bool): Unit {
    sb.append("{")
    if (m.size > 0) {
        marshalPairs(sortedAnyPairs(m), sb, esc)
    }
    sb.append("}")
}

// jsonPairLess：按键升序（对齐 Go map 序列化排序）。
func jsonPairLess(a: (String, Any), b: (String, Any)): Ordering {
    let (ak, _) = a
    let (bk, _) = b
    if (ak < bk) {
        return Ordering.LT
    }
    if (ak > bk) {
        return Ordering.GT
    }
    return Ordering.EQ
}

// sortedAnyPairs：单次遍历取 (key, value) 后排序。
func sortedAnyPairs<V>(m: HashMap<String, V>): Array<(String, Any)> {
    let items = ArrayList<(String, Any)>()
    for ((k, val) in m) {
        items.add((k, val))
    }
    let arr = items.toArray()
    sort(arr, by: jsonPairLess)
    return arr
}

func marshalPairs(items: Array<(String, Any)>, sb: StringBuilder, esc: Bool): Unit {
    var i: Int64 = 0
    while (i < items.size) {
        if (i > 0) {
            sb.append(",")
        }
        let (k, val) = items[i]
        encodeString(sb, k, esc)
        sb.append(":")
        marshalValue(val, sb, esc)
        i += 1
    }
}

// ===== 字符串转义（对齐 Go encoding/json） =====

func encodeString(sb: StringBuilder, s: String, esc: Bool): Unit {
    // 快路：可见 ASCII 且无需转义时整串直写（避免 toRuneArray 分配 + 逐 rune 分派）。
    var clean = true
    for (c in s) {
        let u = UInt32(c)
        // 0x22 "  0x5C \  0x3C <  0x3E >  0x26 &
        if (u < 0x20 || u > 0x7E || u == 0x22 || u == 0x5C ||
                (esc && (u == 0x3C || u == 0x3E || u == 0x26))) {
            clean = false
            break
        }
    }
    if (clean) {
        sb.append("\"")
        sb.append(s)
        sb.append("\"")
        return
    }
    sb.append("\"")
    let r = s.toRuneArray()
    var i: Int64 = 0
    while (i < r.size) {
        let c = r[i]
        let u = UInt32(c)
        if (c == r'"') {
            sb.append("\\\"")
        } else if (c == r'\\') {
            sb.append("\\\\")
        } else if (c == r'\n') {
            sb.append("\\n")
        } else if (c == r'\r') {
            sb.append("\\r")
        } else if (c == r'\t') {
            sb.append("\\t")
        } else if (u < 0x20) {
            sb.append("\\u")
            sb.append(jsonHex4(u))
        } else if (esc && (c == r'<' || c == r'>' || c == r'&')) {
            sb.append("\\u")
            sb.append(jsonHex4(u))
        } else if (u == 0x2028 || u == 0x2029) {
            sb.append("\\u")
            sb.append(jsonHex4(u))
        } else {
            sb.append(c)
        }
        i += 1
    }
    sb.append("\"")
}

func jsonHex4(u: UInt32): String {
    let digits = "0123456789abcdef".toRuneArray()
    var out = ""
    var v = u
    var i: Int64 = 0
    while (i < 4) {
        out = String(digits[(Int64(v % UInt32(16)))]) + out
        v = v / UInt32(16)
        i += 1
    }
    return out
}

// ===== 浮点格式化：Go json 最短往返表示 =====

func formatFloatJSON(v: Float64): String {
    if (v != v) {
        throw IllegalArgumentException("json: unsupported value: NaN")
    }
    let maxF64 = 1.7976931348623157e308
    if (v > maxF64 || v < -maxF64) {
        throw IllegalArgumentException("json: unsupported value: +Inf")
    }
    if (v == 0.0) {
        if (1.0 / v < 0.0) {
            return "-0"
        }
        return "0"
    }
    var g = v.format(".17g")
    var p: Int64 = 1
    while (p <= 16) {
        let cand = v.format(".${p}g")
        if (Float64.parse(cand) == v) {
            g = cand
            break
        }
        p += 1
    }
    return reformatGoJSON(g, v)
}

func formatFloatJSON32(v: Float32): String {
    if (v != v) {
        throw IllegalArgumentException("json: unsupported value: NaN")
    }
    let maxF32 = Float32(3.4028234663852886e38)
    if (v > maxF32 || v < -maxF32) {
        throw IllegalArgumentException("json: unsupported value: +Inf")
    }
    if (v == Float32(0.0)) {
        if (Float32(1.0) / v < Float32(0.0)) {
            return "-0"
        }
        return "0"
    }
    var g = v.format(".9g")
    var p: Int64 = 1
    while (p <= 8) {
        let cand = v.format(".${p}g")
        if (Float32.parse(cand) == v) {
            g = cand
            break
        }
        p += 1
    }
    return reformatGoJSON(g, Float64(v))
}

// 把 C 风格 %g 输出重排为 Go json 格式（'f'：1e-6 <= abs < 1e21；否则 'e'）
func reformatGoJSON(g: String, v: Float64): String {
    let r = g.toRuneArray()
    var i: Int64 = 0
    var neg = false
    if (i < r.size && r[i] == r'-') {
        neg = true
        i += 1
    }
    var digits = ""
    var intLen: Int64 = 0
    var exp10: Int64 = 0
    while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
        digits = digits + String(r[i])
        intLen += 1
        i += 1
    }
    if (i < r.size && r[i] == r'.') {
        i += 1
        while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
            digits = digits + String(r[i])
            i += 1
        }
    }
    if (i < r.size && (r[i] == r'e' || r[i] == r'E')) {
        i += 1
        var eneg = false
        if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
            if (r[i] == r'-') {
                eneg = true
            }
            i += 1
        }
        var e: Int64 = 0
        while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
            e = e * 10 + Int64(UInt32(r[i]) - UInt32(r'0'))
            i += 1
        }
        exp10 = if (eneg) {
            -e
        } else {
            e
        }
    }
    let e = intLen - 1 + exp10
    let abs = if (neg) {
        -v
    } else {
        v
    }
    var out = ""
    if (neg) {
        out = "-"
    }
    let db = digits.toArray()
    if (abs >= 1e-6 && abs < 1e21) {
        if (e >= 0) {
            let intDigits = e + 1
            if (db.size >= intDigits) {
                out = out + String.fromUtf8(db[0..intDigits])
                if (db.size > intDigits) {
                    out = out + "." + String.fromUtf8(db[intDigits..db.size])
                }
            } else {
                out = out + digits
                var z: Int64 = db.size
                while (z < intDigits) {
                    out = out + "0"
                    z += 1
                }
            }
        } else {
            out = out + "0."
            var z: Int64 = 0
            while (z < -e - 1) {
                out = out + "0"
                z += 1
            }
            out = out + digits
        }
    } else {
        out = out + String.fromUtf8(db[0..1])
        if (db.size > 1) {
            out = out + "." + String.fromUtf8(db[1..db.size])
        }
        if (e >= 0) {
            out = out + "e+${e}"
        } else {
            out = out + "e${e}"
        }
    }
    return out
}

// ===== 流式映射写出（控制面热路径） =====

// EncodeKey：按 Marshal 写 map 键的方式转义输出（含引号，默认 HTML 转义）。
public func EncodeKey(sb: StringBuilder, k: String): Unit {
    encodeString(sb, k, true)
}

func keyAsc(a: String, b: String): Ordering {
    if (a < b) {
        return Ordering.LT
    }
    if (a > b) {
        return Ordering.GT
    }
    return Ordering.EQ
}

// SortKeysAsc：给出与 map 序列化一致的键次序（同 jsonPairLess 的比较口径）。
public func SortKeysAsc(keys: Array<String>): Unit {
    sort(keys, by: keyAsc)
}

// JsonMapping：渲染「内层先写一批键、外层再补一批同名以覆盖」的对象（/proxies 一类）。
// 写出复用 marshalValue + sortedAnyPairs + encodeString，因此与
// json.Marshal(HashMap<String, Any>) 逐字节一致；省掉的是内层「序列化成文本 →
// 再 Parse 回来」这一趟（每个代理一次全文档解析）。
public class JsonMapping {
    let fields = HashMap<String, Any>()

    public init() {
    }

    // Put：写入或覆盖一个键（后者胜，与 HashMap.add 同语义）。
    public func Put(key: String, v: Any): Unit {
        fields.add(key, v)
    }

    // PutAll：并入一棵已解析的动态树（非 Base 适配器的兜底路径用）。
    public func PutAll(src: HashMap<String, Any>): Unit {
        for ((k, v) in src) {
            fields.add(k, v)
        }
    }

    // WriteTo：把对象（含花括号）追加进 sb。
    public func WriteTo(sb: StringBuilder): Unit {
        marshalValue(fields, sb, true)
    }

    public func Bytes(): Array<Byte> {
        let sb = StringBuilder()
        WriteTo(sb)
        return sb.toString().toArray()
    }
}
