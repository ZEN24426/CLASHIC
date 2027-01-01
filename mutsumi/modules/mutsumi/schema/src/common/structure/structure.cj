package mutsumi_schema.common.structure

import std.collection.{ArrayList, HashMap, HashSet}
import mutsumi_schema.common.json.{JsonNull, ParseFloatText, Parse, OptionalJsonValue}
import mutsumi_base.common.orderedmap.OrderedMap
import mutsumi_base.common.utils.{IsAnyMap, AnyMapPairs, ToLower}
import std.core.Option as CoreOption

private let boolTrueWords: Array<String> = ["y", "Y", "yes", "Yes", "YES", "on", "On", "ON"]
private let boolFalseWords: Array<String> = ["n", "N", "no", "No", "NO", "off", "Off", "OFF"]

private func BoolWordOf(text: String): CoreOption<Bool> {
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
    return CoreOption<Bool>.None
}

public class StringReplacer {
    private let fromStr: String
    private let toStr: String
    private let hasPair: Bool

    public init() {
        fromStr = ""
        toStr = ""
        hasPair = false
    }

    public init(from!: String, to!: String) {
        fromStr = from
        toStr = to
        hasPair = true
    }

    public func replace(input: String): String {
        if (!hasPair) {
            return input
        }
        return input.replace(fromStr, toStr)
    }
}

public let DefaultKeyReplacer: StringReplacer = StringReplacer(from: "_", to: "-")

public class OptVal<T> <: OptionalJsonValue {
    private let box: ArrayList<T> = ArrayList<T>()

    public init() {
    }

    public func set(v: T): Unit {
        box.clear()
        box.add(v)
    }

    public func isSet(): Bool {
        return box.size > 0
    }

    public func get(): T {
        if (box.size == 0) {
            throw IllegalStateException("OptVal is not set")
        }
        return (box.get(0)).getOrThrow()
    }

    public func valueOr(d: T): T {
        if (box.size > 0) {
            return (box.get(0)).getOrThrow()
        }
        return d
    }

    public func OptionalJsonItem(): CoreOption<Any> {
        if (!isSet()) {
            return CoreOption<Any>.None
        }
        return CoreOption<Any>.Some(get())
    }
}

public class DecodeOption {
    public let TagName: String
    public let WeaklyTypedInput: Bool
    public let KeyReplacer: StringReplacer
    // JSONMode：启用 Go encoding/json 语义——
    // 缺失字段不报错（保持零值）、Int64/Float64 数字互转（整数校验）
    public let JSONMode: Bool
    // GoYamlMode：启用 go.yaml.in/yaml/v3 d.scalar 的标量互收口径——
    // String 目标收任何标量（SetString(n.Value)），Bool 目标另认 y/yes/on/n/no/off
    // 这组 YAML 1.1 词。仅在 yaml 解码路径开启，JSON 路径保持严格。
    public let GoYamlMode: Bool

    public init(TagName!: String = "structure", WeaklyTypedInput!: Bool = false,
            KeyReplacer!: StringReplacer = StringReplacer(), JSONMode!: Bool = false,
            GoYamlMode!: Bool = false) {
        this.TagName = TagName
        this.WeaklyTypedInput = WeaklyTypedInput
        this.KeyReplacer = KeyReplacer
        this.JSONMode = JSONMode
        this.GoYamlMode = GoYamlMode
    }
}

public func NewDecoder(option: DecodeOption): Decoder {
    return Decoder(option)
}

// 文本解码器注册表：枚举/自定义文本格式可经 RegisterTextDecoder 注册，
// 解码侧由显式 DecodeText 或 TextField 工厂按键名显式调用（零运行时类型反射）。
private let textDecoderRegistry: HashMap<String, (String) -> Any> = HashMap<String, (String) -> Any>()

public func RegisterTextDecoder(typeQName: String, fn: (String) -> Any): Unit {
    textDecoderRegistry.add(typeQName, fn)
}

// StructureDecodable：类显式声明字段解码规则（Tag 名、类型转换与字段赋值）。
// 实现方在 DecodeStructure 内调用 dec.DecodeFields(data, fields()) 即可。
public interface StructureDecodable {
    func DecodeStructure(data: HashMap<String, Any>, dec: Decoder): Unit
}

class SkipValue {
    init() {
    }
}

// FieldRule：单字段显式解码规则。tag 写法与原注解一致（如 "proxy-name,omitempty"、"-"）。
public class FieldRule {
    let fieldName: String
    let dash: Bool
    let omitempty: Bool
    let squash: Bool
    let remain: Bool
    let subRules: Array<FieldRule>
    let decodeField: (String, Any, Decoder) -> Any
    let assign: (Any) -> Unit

    public init(tag: String, memberName: String, isSquash: Bool, isRemain: Bool,
            subRules: Array<FieldRule>, decodeField: (String, Any, Decoder) -> Any,
            assign: (Any) -> Unit) {
        let parts = if (tag == "") {
            Array<String>(1, repeat: "")
        } else {
            tag.split(",")
        }
        this.fieldName = if (parts[0] == "") {
            memberName
        } else {
            parts[0]
        }
        this.dash = parts[0] == "-"
        var omit = false
        var hasRemain = isRemain
        var pi: Int64 = 1
        while (pi < parts.size) {
            if (parts[pi] == "omitempty") {
                omit = true
            }
            if (parts[pi] == "remain") {
                hasRemain = true
            }
            pi += 1
        }
        this.omitempty = omit
        this.squash = isSquash
        this.remain = hasRemain
        this.subRules = subRules
        this.decodeField = decodeField
        this.assign = assign
    }
}

// Field：普通字段规则。tag 留空首段时回落 memberName；tag 首段为 "-" 时跳过。
public func Field(tag: String, memberName: String,
        decodeField: (String, Any, Decoder) -> Any, assign: (Any) -> Unit): FieldRule {
    return FieldRule(tag, memberName, false, false, ArrayList<FieldRule>().toArray(), decodeField, assign)
}

// SquashField：展平子规则到当前层级解码（对应 tag ",squash"）。
public func SquashField(subRules: Array<FieldRule>): FieldRule {
    return FieldRule("", "", true, false, subRules,
        { _, _, _ => SkipValue() }, { _ => () })
}

// RemainField：未匹配键汇总到 map 字段（对应 tag ",remain"；同结构只取首个 remain）。
public func RemainField(tag: String, memberName: String,
        decodeField: (String, Any, Decoder) -> Any, assign: (Any) -> Unit): FieldRule {
    return FieldRule(tag, memberName, false, true, ArrayList<FieldRule>().toArray(), decodeField, assign)
}

// ===== 标准字段解码闭包工厂（处理 JsonNull 的字段级语义） =====

private func fieldScalar(decodeOne: (String, Any, Decoder) -> Any): (String, Any, Decoder) -> Any {
    return { name: String, data: Any, dec: Decoder =>
        if (data is JsonNull) {
            SkipValue()
        } else {
            decodeOne(name, data, dec)
        }
    }
}

public func StrField(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeString(name, data) })
}

public func BoolField(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeBool(name, data) })
}

public func Int64Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeInt64(name, data) })
}

public func Int32Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeInt32(name, data) })
}

public func Int16Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeInt16(name, data) })
}

public func Int8Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeInt8(name, data) })
}

public func UInt64Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeUInt64(name, data) })
}

public func UInt32Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeUInt32(name, data) })
}

public func UInt16Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeUInt16(name, data) })
}

public func UInt8Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeUInt8(name, data) })
}

public func Float64Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeFloat64(name, data) })
}

public func Float32Field(): (String, Any, Decoder) -> Any {
    fieldScalar({ name: String, data: Any, dec: Decoder => dec.DecodeFloat32(name, data) })
}

// ListField：ArrayList<T> 字段；nullElem 传 Some(零值) 时 JsonNull 元素按
// WeaklyTypedInput（或 nullClassElem 类元素）写零值，否则报错。字段值本身为 JsonNull 时给空列表。
public func ListField<T>(elem: (String, Any, Decoder) -> T,
        nullElem!: CoreOption<T> = CoreOption<T>.None, nullClassElem!: Bool = false): (String, Any, Decoder) -> Any {
    return { name: String, data: Any, dec: Decoder =>
        dec.DecodeList<T>(name, data, elem, nullElem: nullElem, nullClassElem: nullClassElem)
    }
}

public func SetField<T>(elem: (String, Any, Decoder) -> T): (String, Any, Decoder) -> Any where T <: Hashable & Equatable<T> {
    return { name: String, data: Any, dec: Decoder => dec.DecodeSet<T>(name, data, elem) }
}

public func MapField<V>(valFn: (String, Any, Decoder) -> V,
        nullValue!: CoreOption<V> = CoreOption<V>.None): (String, Any, Decoder) -> Any {
    return { name: String, data: Any, dec: Decoder =>
        dec.DecodeMap<V>(name, data, valFn, nullValue: nullValue)
    }
}

public func AnyListField(): (String, Any, Decoder) -> Any {
    return { name: String, data: Any, dec: Decoder => dec.DecodeAnyList(name, data) }
}

public func AnyMapField(): (String, Any, Decoder) -> Any {
    return { name: String, data: Any, dec: Decoder => dec.DecodeAnyMap(name, data) }
}

public func OrderedMapField(): (String, Any, Decoder) -> Any {
    return { name: String, data: Any, dec: Decoder => dec.DecodeOrderedMap(name, data) }
}

// OptField：OptVal<T> 字段。字段值为 JsonNull 时不覆盖（返回 SkipValue，与原行为一致）。
public func OptField<T>(inner: (String, Any, Decoder) -> T): (String, Any, Decoder) -> Any {
    return { name: String, data: Any, dec: Decoder =>
        if (data is JsonNull) {
            SkipValue()
        } else {
            dec.DecodeOptVal<T>(name, data, inner)
        }
    }
}

// ObjField：嵌套结构体字段，decodeMap 接收已规范为 HashMap 的对象与当前 Decoder。
public func ObjField<T>(decodeMap: (HashMap<String, Any>, Decoder, String) -> T): (String, Any, Decoder) -> Any {
    return { name: String, data: Any, dec: Decoder =>
        if (data is JsonNull) {
            SkipValue()
        } else if (IsAnyMap(data)) {
            dec.DecodeNested(name, data, { n: String, v: Any, d: Decoder =>
                decodeMap(d.AsMap(v), d, n)
            })
        } else {
            throw IllegalArgumentException("'${name}' expected a map, got '${kindName(data)}'")
        }
    }
}

// TextField：注册文本解码器字段（typeQName 优先，simpleName 兜底）。
public func TextField(typeQName: String, simpleName: String): (String, Any, Decoder) -> Any {
    return fieldScalar({ name: String, data: Any, dec: Decoder =>
        dec.DecodeText(typeQName, simpleName, name, data)
    })
}

// Unmarshal：解析 JSON 文本并用显式 decode 闭包构造 T（JSONMode 语义：缺失字段不报错）。
public func Unmarshal<T>(text: String, decode: (Any, Decoder) -> T): T {
    let v = Parse(text)
    let dec = NewDecoder(DecodeOption(JSONMode: true))
    return dec.DecodeNested<T>("", v, { _: String, _: Any, d2: Decoder => decode(v, d2) })
}

// UnmarshalInto：解码到已存在的 StructureDecodable 实例（对象顶层 JSON）。
public func UnmarshalInto(text: String, dst: StructureDecodable): Unit {
    let v = Parse(text)
    if (!(v is HashMap<String, Any>)) {
        throw IllegalArgumentException("UnmarshalInto: top-level JSON must be an object")
    }
    let dec = NewDecoder(DecodeOption(JSONMode: true))
    dec.Decode((v as HashMap<String, Any>).getOrThrow(), dst)
}

// 与 equalFold 等价的归一化键：仅折叠 ASCII 大写，全小写时零分配。
private func foldKey(s: String): String {
    var hit = false
    for (c in s) {
        let u = UInt32(c)
        if (u >= 0x41 && u <= 0x5A) {
            hit = true
            break
        }
    }
    if (!hit) {
        return s
    }
    return ToLower(s)
}

// 反向键索引：把「每个字段全扫 data 键并 replace+equalFold」换成一次建表 + O(1) 查表。
// 建表顺序即 data 迭代顺序，同键保留首次出现，与原先 break 取第一个命中的口径一致。
private func buildKeyIndex(out: HashMap<String, String>, data: HashMap<String, Any>,
        replacer: StringReplacer): Unit {
    for ((mk, _) in data) {
        let k = foldKey(replacer.replace(mk))
        if (!out.contains(k)) {
            out.add(k, mk)
        }
    }
}

public class Decoder {
    private let option: DecodeOption
    private var decodeDepth: Int64 = 0

    public init(option: DecodeOption) {
        this.option = option
    }

    public func Decode(src: Any, dst: StructureDecodable): Unit {
        dst.DecodeStructure(toHashMap(src), this)
    }

    public func AsMap(data: Any): HashMap<String, Any> {
        return toHashMap(data)
    }

    public func IsNull(data: Any): Bool {
        return data is JsonNull
    }

    private let MaxDecodeDepth: Int64 = 64

    // Guarded：所有标量/容器/嵌套入口共用的深度守卫（finally 保证异常后计数恢复）。
    public func Guarded<T>(body: () -> T): T {
        if (this.decodeDepth >= this.MaxDecodeDepth) {
            throw IllegalArgumentException("structure: decode nesting too deep (max ${this.MaxDecodeDepth})")
        }
        this.decodeDepth += 1
        try {
            return body()
        } finally {
            this.decodeDepth -= 1
        }
    }

    public func DecodeNested<T>(name: String, data: Any, fn: (String, Any, Decoder) -> T): T {
        return Guarded<T>({ => fn(name, data, this) })
    }

    // ===== 显式标量入口 =====

    public func DecodeBool(name: String, data: Any): Bool {
        return Guarded<Bool>({ => (decodeBoolValue(name, data) as Bool).getOrThrow() })
    }

    public func DecodeInt64(name: String, data: Any): Int64 {
        return Guarded<Int64>({ => (decodeIntValue(name, data, 64, "Int64") as Int64).getOrThrow() })
    }

    public func DecodeInt32(name: String, data: Any): Int32 {
        return Guarded<Int32>({ => (decodeIntValue(name, data, 32, "Int32") as Int32).getOrThrow() })
    }

    public func DecodeInt16(name: String, data: Any): Int16 {
        return Guarded<Int16>({ => (decodeIntValue(name, data, 16, "Int16") as Int16).getOrThrow() })
    }

    public func DecodeInt8(name: String, data: Any): Int8 {
        return Guarded<Int8>({ => (decodeIntValue(name, data, 8, "Int8") as Int8).getOrThrow() })
    }

    public func DecodeUInt64(name: String, data: Any): UInt64 {
        return Guarded<UInt64>({ => (decodeUintValue(name, data, 64, "UInt64") as UInt64).getOrThrow() })
    }

    public func DecodeUInt32(name: String, data: Any): UInt32 {
        return Guarded<UInt32>({ => (decodeUintValue(name, data, 32, "UInt32") as UInt32).getOrThrow() })
    }

    public func DecodeUInt16(name: String, data: Any): UInt16 {
        return Guarded<UInt16>({ => (decodeUintValue(name, data, 16, "UInt16") as UInt16).getOrThrow() })
    }

    public func DecodeUInt8(name: String, data: Any): UInt8 {
        return Guarded<UInt8>({ => (decodeUintValue(name, data, 8, "UInt8") as UInt8).getOrThrow() })
    }

    public func DecodeFloat64(name: String, data: Any): Float64 {
        return Guarded<Float64>({ => (decodeFloatValue(name, data, "Float64") as Float64).getOrThrow() })
    }

    public func DecodeFloat32(name: String, data: Any): Float32 {
        return Guarded<Float32>({ => (decodeFloatValue(name, data, "Float32") as Float32).getOrThrow() })
    }

    public func DecodeString(name: String, data: Any): String {
        return Guarded<String>({ => (decodeStringValue(name, data) as String).getOrThrow() })
    }

    public func DecodeAny(_: String, data: Any): Any {
        return data
    }

    public func DecodeOptVal<T>(name: String, data: Any, inner: (String, Any, Decoder) -> T): OptVal<T> {
        let o = OptVal<T>()
        if (data is JsonNull) {
            return o
        }
        o.set(DecodeNested<T>(name, data, inner))
        return o
    }

    public func DecodeText(typeQName: String, simpleName: String, name: String, data: Any): Any {
        let fnOpt: CoreOption<(String) -> Any> = if (textDecoderRegistry.contains(typeQName)) {
            textDecoderRegistry.get(typeQName)
        } else if (textDecoderRegistry.contains(simpleName)) {
            textDecoderRegistry.get(simpleName)
        } else {
            CoreOption<(String) -> Any>.None
        }
        match (fnOpt) {
            case Some(fn) =>
                let str = DecodeString(name, data)
                return Guarded<Any>({ => fn(str) })
            case None =>
                throw IllegalArgumentException("structure: no text decoder registered for ${typeQName}")
        }
    }

    // ===== 显式容器入口 =====

    public func DecodeList<T>(name: String, data: Any, elem: (String, Any, Decoder) -> T,
            nullElem!: CoreOption<T> = CoreOption<T>.None, nullClassElem!: Bool = false): ArrayList<T> {
        return Guarded<ArrayList<T>>({
            => if (data is JsonNull) {
                ArrayList<T>()
            } else {
                if (!(data is ArrayList<Any>)) {
                    throw IllegalArgumentException("'${name}' is not a slice")
                }
                let src = (data as ArrayList<Any>).getOrThrow()
                let out = ArrayList<T>()
                var i: Int64 = 0
                while (i < src.size) {
                    let e = (src.get(i)).getOrThrow()
                    let fieldName = "${name}[${i}]"
                    if (e is JsonNull) {
                        if (option.WeaklyTypedInput || nullClassElem) {
                            match (nullElem) {
                                case Some(z) => out.add(z)
                                case None => ()
                            }
                        } else {
                            throw IllegalArgumentException("'${fieldName}' can not be null")
                        }
                    } else {
                        out.add(Guarded<T>({ => elem(fieldName, e, this) }))
                    }
                    i += 1
                }
                out
            }
        })
    }

    public func DecodeAnyList(name: String, data: Any): ArrayList<Any> {
        return Guarded<ArrayList<Any>>({
            => if (data is JsonNull) {
                ArrayList<Any>()
            } else {
                if (!(data is ArrayList<Any>)) {
                    throw IllegalArgumentException("'${name}' is not a slice")
                }
                let src = (data as ArrayList<Any>).getOrThrow()
                let out = ArrayList<Any>()
                var k: Int64 = 0
                while (k < src.size) {
                    let e = (src.get(k)).getOrThrow()
                    if (e is JsonNull) {
                        if (!option.WeaklyTypedInput) {
                            throw IllegalArgumentException("'${name}[${k}]' can not be null")
                        }
                    } else {
                        out.add(e)
                    }
                    k += 1
                }
                out
            }
        })
    }

    public func DecodeSet<T>(name: String, data: Any, elem: (String, Any, Decoder) -> T): HashSet<T> where T <: Hashable & Equatable<T> {
        return Guarded<HashSet<T>>({
            => if (data is JsonNull) {
                HashSet<T>()
            } else {
                if (!(data is ArrayList<Any>)) {
                    throw IllegalArgumentException("'${name}' is not a slice")
                }
                let src = (data as ArrayList<Any>).getOrThrow()
                let out = HashSet<T>()
                var i: Int64 = 0
                while (i < src.size) {
                    let e = (src.get(i)).getOrThrow()
                    if (!(e is JsonNull)) {
                        let fieldName = "${name}[${i}]"
                        out.add(Guarded<T>({ => elem(fieldName, e, this) }))
                    }
                    i += 1
                }
                out
            }
        })
    }

    public func DecodeMap<V>(name: String, data: Any, valFn: (String, Any, Decoder) -> V,
            nullValue!: CoreOption<V> = CoreOption<V>.None): HashMap<String, V> {
        return Guarded<HashMap<String, V>>({
            => if (data is JsonNull) {
                HashMap<String, V>()
            } else {
                if (!IsAnyMap(data)) {
                    throw IllegalArgumentException("'${name}' expected a map, got '${kindName(data)}'")
                }
                let src = toHashMap(data)
                let inst = HashMap<String, V>()
                let errors = ArrayList<String>()
                for ((k, v) in src) {
                    let fieldName = "${name}[${k}]"
                    if (v is JsonNull) {
                        match (nullValue) {
                            case Some(z) => inst.add(k, z)
                            case None => ()
                        }
                        continue
                    }
                    try {
                        let dv = Guarded<V>({ => valFn(fieldName, v, this) })
                        inst.add(k, dv)
                    } catch (e: Exception) {
                        errors.add(e.message)
                    }
                }
                if (errors.size > 0) {
                    throw IllegalArgumentException(joinAll(errors, ","))
                }
                inst
            }
        })
    }

    public func DecodeAnyMap(name: String, data: Any): HashMap<String, Any> {
        return Guarded<HashMap<String, Any>>({
            => if (data is JsonNull) {
                HashMap<String, Any>()
            } else {
                if (!IsAnyMap(data)) {
                    throw IllegalArgumentException("'${name}' expected a map, got '${kindName(data)}'")
                }
                let out = HashMap<String, Any>()
                for ((k, v) in toHashMap(data)) {
                    out.add(k, v)
                }
                out
            }
        })
    }

    // OrderedMap<String, Any> 目标：保序接收 map 数据（HashMap 数据按其内部序，OrderedMap
    // 数据按插入序）。
    public func DecodeOrderedMap(name: String, data: Any): OrderedMap<String, Any> {
        return Guarded<OrderedMap<String, Any>>({
            => if (data is JsonNull) {
                OrderedMap<String, Any>()
            } else {
                if (!IsAnyMap(data)) {
                    throw IllegalArgumentException("'${name}' expected a map, got '${kindName(data)}'")
                }
                let typed = OrderedMap<String, Any>()
                for ((k, v) in AnyMapPairs(data)) {
                    let _ = typed.Set(k, v)
                }
                typed
            }
        })
    }

    // ===== 显式字段映射 =====

    public func DecodeFields(data: HashMap<String, Any>, rules: Array<FieldRule>, name!: String = ""): Unit {
        decodeFieldsInner(name, data, rules)
    }

    private func flattenRules(rules: Array<FieldRule>, entries: ArrayList<FieldRule>,
            remainList: ArrayList<FieldRule>): Unit {
        for (r in rules) {
            if (r.squash) {
                flattenRules(r.subRules, entries, remainList)
            } else if (r.remain) {
                remainList.add(r)
            } else {
                entries.add(r)
            }
        }
    }

    private func decodeFieldsInner(name: String, data: HashMap<String, Any>, rules: Array<FieldRule>): Unit {
        let planEntries = ArrayList<FieldRule>()
        let remainBox = ArrayList<FieldRule>()
        flattenRules(rules, planEntries, remainBox)
        let remainList = remainBox.toArray()

        let errors = ArrayList<String>()
        let keyIndex = HashMap<String, String>()
        var keyIndexBuilt = false
        let targetUnused = ArrayList<String>()
        // 未匹配键清单只有 remain 字段会用；没有 remain 时不再建表、不再逐个线性删。
        let wantRemain = remainList.size > 0
        let dataKeysUnused = ArrayList<String>()
        if (wantRemain) {
            for ((k0, _) in data) {
                dataKeysUnused.add(k0)
            }
        }
        for (f in planEntries) {
            let fieldName = f.fieldName
            if (f.dash) {
                continue
            }
            var found = ""
            var replacedField = fieldName
            if (data.contains(fieldName)) {
                found = fieldName
            } else {
                replacedField = option.KeyReplacer.replace(fieldName)
                if (!keyIndexBuilt) {
                    buildKeyIndex(keyIndex, data, option.KeyReplacer)
                    keyIndexBuilt = true
                }
                let hit = keyIndex.get(foldKey(replacedField))
                if (hit.isNone()) {
                    if (!f.omitempty) {
                        targetUnused.add(replacedField)
                    }
                    continue
                }
                found = hit.getOrThrow()
            }
            if (wantRemain) {
                var idx: Int64 = 0
                while (idx < dataKeysUnused.size) {
                    if (dataKeysUnused.get(idx) == found) {
                        dataKeysUnused.remove(at: idx)
                        break
                    }
                    idx += 1
                }
            }
            let childName = if (name == "") {
                fieldName
            } else {
                "${name}.${fieldName}"
            }
            let rawVal = (data.get(found)).getOrThrow()
            try {
                let v = (f.decodeField)(childName, rawVal, this)
                if (!(v is SkipValue)) {
                    (f.assign)(v)
                }
            } catch (e: Exception) {
                errors.add(e.message)
            }
        }
        if (wantRemain && dataKeysUnused.size > 0) {
            let rv = (remainList.get(0)).getOrThrow()
            let remainMap = HashMap<String, Any>()
            for (k in dataKeysUnused) {
                remainMap.add(k, (data.get(k)).getOrThrow())
            }
            try {
                let v = (rv.decodeField)(name, remainMap, this)
                if (!(v is SkipValue)) {
                    (rv.assign)(v)
                }
            } catch (e: Exception) {
                errors.add(e.message)
            }
        }
        if (targetUnused.size > 0 && !option.JSONMode) {
            errors.add("'${name}' has unset fields: ${sortedJoin(targetUnused, ", ")}")
        }
        if (errors.size > 0) {
            throw IllegalArgumentException(joinAll(errors, ","))
        }
    }

    private func toHashMap(data: Any): HashMap<String, Any> {
        if (data is HashMap<String, Any>) {
            return (data as HashMap<String, Any>).getOrThrow()
        }
        if (data is OrderedMap<String, Any>) {
            let out = HashMap<String, Any>()
            for ((k, v) in AnyMapPairs(data)) {
                out.add(k, v)
            }
            return out
        }
        throw IllegalArgumentException("expected a map, got '${kindName(data)}'")
    }

    private func decodeIntValue(name: String, data: Any, bits: Int64, targetQn: String): Any {
        if (data is Int64) {
            let v = (data as Int64).getOrThrow()
            if (!intFits(v, bits)) {
                throw IllegalArgumentException("overflow")
            }
            return narrowInt(v, bits)
        }
        if (data is UInt64 && option.WeaklyTypedInput) {
            let u = (data as UInt64).getOrThrow()
            if (u > uintMaxOf(bits)) {
                throw IllegalArgumentException("overflow")
            }
            return narrowInt(Int64(u), bits)
        }
        if (data is Float64 && (option.WeaklyTypedInput || option.JSONMode)) {
            let fv = (data as Float64).getOrThrow()
            if (option.JSONMode && !option.WeaklyTypedInput) {
                // Go json：浮点转整型必须无小数部分
                if (fv != Float64(Int64(fv))) {
                    throw IllegalArgumentException("'${name}' expected type '${targetQn}', got unconvertible type 'float64'")
                }
            }
            var iv: Int64 = 0
            try {
                iv = Int64(fv)
            } catch (e: Exception) {
                throw IllegalArgumentException("'${name}' expected type '${targetQn}', got unconvertible type 'float64'")
            }
            if (!intFits(iv, bits)) {
                throw IllegalArgumentException("overflow")
            }
            return narrowInt(iv, bits)
        }
        if (data is String && option.WeaklyTypedInput) {
            let (v, okParse) = parseIntBase0((data as String).getOrThrow(), bits)
            if (!okParse) {
                throw IllegalArgumentException("cannot parse '${name}' as int: invalid syntax")
            }
            return narrowInt(v, bits)
        }
        throw IllegalArgumentException("'${name}' expected type '${targetQn}', got unconvertible type '${kindName(data)}'")
    }

    private func decodeUintValue(name: String, data: Any, bits: Int64, targetQn: String): Any {
        if (data is UInt64) {
            let u = (data as UInt64).getOrThrow()
            if (u > uintMaxOf(bits)) {
                throw IllegalArgumentException("overflow")
            }
            return narrowUint(u, bits)
        }
        if (data is Int64 && (option.WeaklyTypedInput || option.JSONMode)) {
            let v = (data as Int64).getOrThrow()
            if (v < 0 || UInt64(v) > uintMaxOf(bits)) {
                throw IllegalArgumentException("'${name}' expected type '${targetQn}', got unconvertible type 'int64'")
            }
            return narrowUint(UInt64(v), bits)
        }
        if (data is Float64 && option.WeaklyTypedInput) {
            let fv = (data as Float64).getOrThrow()
            var uv: UInt64 = 0
            try {
                uv = UInt64(fv)
            } catch (e: Exception) {
                throw IllegalArgumentException("'${name}' expected type '${targetQn}', got unconvertible type 'float64'")
            }
            if (uv > uintMaxOf(bits)) {
                throw IllegalArgumentException("overflow")
            }
            return narrowUint(uv, bits)
        }
        if (data is String && option.WeaklyTypedInput) {
            let (u, okParse) = parseUintBase0((data as String).getOrThrow(), bits)
            if (!okParse) {
                throw IllegalArgumentException("cannot parse '${name}' as int: invalid syntax")
            }
            return narrowUint(u, bits)
        }
        throw IllegalArgumentException("'${name}' expected type '${targetQn}', got unconvertible type '${kindName(data)}'")
    }

    private func decodeFloatValue(name: String, data: Any, targetQn: String): Any {
        var f: Float64 = 0.0
        if (data is Float64) {
            f = (data as Float64).getOrThrow()
        } else if (data is UInt64) {
            f = Float64((data as UInt64).getOrThrow())
        } else if (data is Int64 && (option.WeaklyTypedInput || option.JSONMode)) {
            f = Float64((data as Int64).getOrThrow())
        } else if (data is String && option.WeaklyTypedInput) {
            f = parseFloatChecked((data as String).getOrThrow())
        } else {
            throw IllegalArgumentException("'${name}' expected type '${targetQn}', got unconvertible type '${kindName(data)}'")
        }
        if (targetQn == "Float32") {
            return Float32(f)
        }
        return f
    }

    private func decodeStringValue(name: String, data: Any): Any {
        if (data is String) {
            return data
        }
        if (data is Int64 && option.WeaklyTypedInput) {
            return "${(data as Int64).getOrThrow()}"
        }
        if (data is UInt64 && option.WeaklyTypedInput) {
            return "${(data as UInt64).getOrThrow()}"
        }
        if (data is Float64 && option.WeaklyTypedInput) {
            return formatFloatE((data as Float64).getOrThrow())
        }
        if (data is Bool && option.GoYamlMode) {
            // 上游 String 目标对任何标量都 SetString(n.Value)：Bool 只可能来自
            // true/True/TRUE/false/False/FALSE 六种写法（本端统一成小写文本）
            return if ((data as Bool).getOrThrow()) { "true" } else { "false" }
        }
        throw IllegalArgumentException("'${name}' expected type 'String', got unconvertible type '${kindName(data)}'")
    }

    private func decodeBoolValue(name: String, data: Any): Any {
        if (data is Bool) {
            return data
        }
        if (data is Int64 && option.WeaklyTypedInput) {
            return (data as Int64).getOrThrow() != 0
        }
        if (data is UInt64 && option.WeaklyTypedInput) {
            return (data as UInt64).getOrThrow() != UInt64(0)
        }
        if (data is String && option.GoYamlMode) {
            // 上游 Bool 目标另收 YAML 1.1 词（y/yes/on 与 n/no/off 及其大小写变体）
            if (let Some(b) <- BoolWordOf((data as String).getOrThrow())) {
                return b
            }
        }
        throw IllegalArgumentException("'${name}' expected type 'Bool', got unconvertible type '${kindName(data)}'")
    }
}

private func kindName(data: Any): String {
    if (data is String) {
        return "string"
    }
    if (data is Bool) {
        return "bool"
    }
    if (data is Int64) {
        return "int64"
    }
    if (data is UInt64) {
        return "uint64"
    }
    if (data is Float64) {
        return "float64"
    }
    if (data is ArrayList<Any>) {
        return "slice"
    }
    if (data is HashMap<String, Any>) {
        return "map"
    }
    if (data is JsonNull) {
        return "nil"
    }
    return "unknown"
}

private func joinAll(lst: ArrayList<String>, sep: String): String {
    var out = ""
    var i: Int64 = 0
    while (i < lst.size) {
        if (i > 0) {
            out = out + sep
        }
        out = out + (lst.get(i)).getOrThrow()
        i += 1
    }
    return out
}

private func sortedJoin(lst: ArrayList<String>, sep: String): String {
    let n = lst.size
    let arr = Array<String>(n, repeat: "")
    var i: Int64 = 0
    while (i < n) {
        arr[i] = (lst.get(i)).getOrThrow()
        i += 1
    }
    i = 1
    while (i < n) {
        let x = arr[i]
        var j: Int64 = i - 1
        while (j >= 0 && arr[j] > x) {
            arr[j + 1] = arr[j]
            j -= 1
        }
        arr[j + 1] = x
        i += 1
    }
    var out = ""
    i = 0
    while (i < n) {
        if (i > 0) {
            out = out + sep
        }
        out = out + arr[i]
        i += 1
    }
    return out
}

private func uintMaxOf(bits: Int64): UInt64 {
    if (bits >= 64) {
        return UInt64(9223372036854775807) * 2 + 1
    }
    // 2^bits-1：逐位累加（1<<63 之类在 UInt64 上会溢出）。
    // parseIntBase0 传的是 bits-1（有符号上限），所以 63/31/15/7 也必须给真值——
    // 早先只认 64/32/16，其余一律落到 255，导致 "512"/"1024" 这类字符串整数
    // 在 WeaklyTypedInput 下被当成溢出报 "invalid syntax"。
    var v: UInt64 = UInt64(0)
    var i: Int64 = 0
    while (i < bits) {
        v = v * UInt64(2) + UInt64(1)
        i += 1
    }
    return v
}

private func intFits(v: Int64, bits: Int64): Bool {
    if (bits == 64) {
        return true
    }
    if (bits == 32) {
        return v >= -2147483648 && v <= 2147483647
    }
    if (bits == 16) {
        return v >= -32768 && v <= 32767
    }
    return v >= -128 && v <= 127
}

private func narrowInt(v: Int64, bits: Int64): Any {
    if (bits == 64) {
        return v
    }
    if (bits == 32) {
        return Int32(v)
    }
    if (bits == 16) {
        return Int16(v)
    }
    return Int8(v)
}

private func narrowUint(u: UInt64, bits: Int64): Any {
    if (bits == 64) {
        return u
    }
    if (bits == 32) {
        return UInt32(u)
    }
    if (bits == 16) {
        return UInt16(u)
    }
    return UInt8(u)
}

private func digitVal(c: Rune): Int64 {
    if (c >= r'0' && c <= r'9') {
        return Int64(UInt32(c) - UInt32(r'0'))
    }
    if (c >= r'a' && c <= r'f') {
        return Int64(UInt32(c) - UInt32(r'a')) + 10
    }
    if (c >= r'A' && c <= r'F') {
        return Int64(UInt32(c) - UInt32(r'A')) + 10
    }
    return -1
}

private func parseUintCore(s: String, limit: UInt64): (UInt64, Bool) {
    let r = s.toRuneArray()
    var i: Int64 = 0
    var base: Int64 = 10
    if (i + 1 < r.size && r[i] == r'0') {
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
        } else {
            base = 8
            i += 1
        }
    }
    var v: UInt64 = UInt64(0)
    var digits: Int64 = 0
    let b64: UInt64 = UInt64(base)
    while (i < r.size) {
        let c = r[i]
        if (c == r'_') {
            if (digits == 0) {
                return (UInt64(0), false)
            }
            i += 1
            continue
        }
        let d = digitVal(c)
        if (d < 0 || d >= base) {
            return (UInt64(0), false)
        }
        let ud = UInt64(d)
        if (v > (limit - ud) / b64) {
            return (UInt64(0), false)
        }
        v = v * b64 + ud
        digits += 1
        i += 1
    }
    if (digits == 0) {
        return (UInt64(0), false)
    }
    return (v, true)
}

private func parseUintBase0(s: String, bits: Int64): (UInt64, Bool) {
    let r = s.toRuneArray()
    if (r.size > 0 && (r[0] == r'+' || r[0] == r'-')) {
        return (UInt64(0), false)
    }
    return parseUintCore(s, uintMaxOf(bits))
}

private func parseIntBase0(s: String, bits: Int64): (Int64, Bool) {
    let r = s.toRuneArray()
    var neg = false
    var body = s
    if (r.size > 0 && (r[0] == r'+' || r[0] == r'-')) {
        neg = (r[0] == r'-')
        if (r.size == 1) {
            return (Int64(0), false)
        }
        let bb = s.toArray()
        body = String.fromUtf8(bb[1..bb.size])
    }
    let lim: UInt64 = if (neg) {
        uintMaxOf(bits - 1) + UInt64(1)
    } else {
        uintMaxOf(bits - 1)
    }
    let (u, okP) = parseUintCore(body, lim)
    if (!okP) {
        return (Int64(0), false)
    }
    if (neg) {
        if (bits == 64 && u == uintMaxOf(63) + UInt64(1)) {
            return (-9223372036854775807 - 1, true)
        }
        return (-Int64(u), true)
    }
    return (Int64(u), true)
}

private func parseFloatChecked(s: String): Float64 {
    let r = s.toRuneArray()
    var i: Int64 = 0
    var hasPlus = false
    if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
        hasPlus = (r[i] == r'+')
        i += 1
    }
    var intD: Int64 = 0
    while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
        i += 1
        intD += 1
    }
    var fracD: Int64 = 0
    if (i < r.size && r[i] == r'.') {
        i += 1
        while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
            i += 1
            fracD += 1
        }
    }
    if (intD + fracD == 0) {
        throw IllegalArgumentException("invalid float syntax")
    }
    if (i < r.size && (r[i] == r'e' || r[i] == r'E')) {
        i += 1
        if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
            i += 1
        }
        var expD: Int64 = 0
        while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
            i += 1
            expD += 1
        }
        if (expD == 0) {
            throw IllegalArgumentException("invalid float syntax")
        }
    }
    if (i != r.size) {
        throw IllegalArgumentException("invalid float syntax")
    }
    var body = s
    if (hasPlus) {
        let bb = s.toArray()
        body = String.fromUtf8(bb[1..bb.size])
    }
    return ParseFloatText(body)
}

private func formatFloatE(f: Float64): String {
    if (f == 0.0) {
        return "0E+00"
    }
    let s = "${f}"
    let r = s.toRuneArray()
    var i: Int64 = 0
    var neg = false
    if (r[0] == r'-') {
        neg = true
        i = 1
    }
    let mant = ArrayList<Rune>()
    var intDigits: Int64 = 0
    var expSci: Int64 = 0
    while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
        mant.add(r[i])
        intDigits += 1
        i += 1
    }
    if (i < r.size && r[i] == r'.') {
        i += 1
        while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
            mant.add(r[i])
            i += 1
        }
    }
    if (i < r.size && (r[i] == r'e' || r[i] == r'E')) {
        i += 1
        var eneg = false
        if (i < r.size && (r[i] == r'+' || r[i] == r'-')) {
            eneg = (r[i] == r'-')
            i += 1
        }
        var ev: Int64 = 0
        while (i < r.size && r[i] >= r'0' && r[i] <= r'9') {
            ev = ev * 10 + Int64(UInt32(r[i]) - UInt32(r'0'))
            i += 1
        }
        if (eneg) {
            ev = -ev
        }
        expSci = ev
    }
    var lz: Int64 = 0
    while (lz < mant.size && mant.get(lz) == r'0') {
        lz += 1
    }
    if (lz >= mant.size) {
        return "0E+00"
    }
    var tz: Int64 = mant.size
    while (tz > lz && mant.get(tz - 1) == r'0') {
        tz -= 1
    }
    if (tz <= lz) {
        return "0E+00"
    }
    let exp10: Int64 = expSci + intDigits - 1 - lz
    let out = ArrayList<Rune>()
    if (neg) {
        out.add(r'-')
    }
    out.add((mant.get(lz)).getOrThrow())
    if (tz - lz > 1) {
        out.add(r'.')
        var k: Int64 = lz + 1
        while (k < tz) {
            out.add((mant.get(k)).getOrThrow())
            k += 1
        }
    }
    out.add(r'E')
    if (exp10 >= 0) {
        out.add(r'+')
    } else {
        out.add(r'-')
    }
    var ea: Int64 = exp10
    if (ea < 0) {
        ea = -ea
    }
    if (ea < 10) {
        out.add(r'0')
    }
    let eStr = "${ea}"
    for (c in eStr.toRuneArray()) {
        out.add(c)
    }
    return String(out.toArray())
}
