package clashic.vpn

import std.collection.{ArrayList, HashMap}

/**
 * 节点运行时跨进程协议（原 vpn/NodeRuntimeProtocol.ts）。
 *
 * 只在进程间共享固定索引遥测：延迟数组（-1 未测 / -2 不可达 / -3 禁用 /
 * 0..65535 实测毫秒）与 0/1 可选位串，节点名不出进程边界。
 */

public let NODE_SNAPSHOT: Int64 = 1
public let NODE_PROBE: Int64 = 2
public let NODE_SELECT: Int64 = 3
public let NODE_AUTOMATIC: Int64 = 4
public let NODE_PROBE_ALL: Int64 = 5
public let NODE_UNTESTED: Int64 = -1
public let NODE_UNREACHABLE: Int64 = -2
public let NODE_DISABLED: Int64 = -3
public let NODE_SELECTION_KEY = "Clashic default proxy"
public let MAX_NODE_COUNT: Int64 = 1000
public let NODE_REQUEST_WINDOW_MS: Int64 = 8000
public let NODE_BATCH_RESULT_WINDOW_MS: Int64 = 30000
public let NODE_BATCH_PROBE_TIMEOUT_MS: Int64 = 3000

/** 延迟值合法上限（毫秒）。 */
public let NODE_DELAY_MAX_MS: Int64 = 65535

/** 节点请求。 */
public struct NodeRequest {
    public let session: String
    public let profile: String
    public let id: String
    public let operation: Int64
    public let index: Int64
    public let expires: Int64

    public init(session: String, profile: String, id: String, operation: Int64, index: Int64, expires: Int64) {
        this.session = session
        this.profile = profile
        this.id = id
        this.operation = operation
        this.index = index
        this.expires = expires
    }
}

/** 节点快照（索引遥测）。 */
public struct NodeSnapshot {
    public let effective: Int64
    public let manual: Int64
    public let delays: Array<Int64>
    public let selectable: String
    public let startupPending: Option<Bool>

    public init(effective: Int64, manual: Int64, delays: Array<Int64>, selectable: String,
        startupPending: Option<Bool>) {
        this.effective = effective
        this.manual = manual
        this.delays = delays
        this.selectable = selectable
        this.startupPending = startupPending
    }
}

/** 节点状态（快照 + 会话/请求元数据）。 */
public struct NodeStatus {
    public let session: String
    public let profile: String
    public let request: String
    public let result: Int64
    public let effective: Int64
    public let manual: Int64
    public let delays: Array<Int64>
    public let selectable: String
    public let startupPending: Option<Bool>

    public init(session: String, profile: String, request: String, result: Int64, effective: Int64,
        manual: Int64, delays: Array<Int64>, selectable: String, startupPending: Option<Bool>) {
        this.session = session
        this.profile = profile
        this.request = request
        this.result = result
        this.effective = effective
        this.manual = manual
        this.delays = delays
        this.selectable = selectable
        this.startupPending = startupPending
    }
}

func isPending(pending: Option<Bool>): Bool {
    match (pending) {
        case Some(true) => return true
        case _ => return false
    }
}

func allHexLower(bytes: Array<UInt8>): Bool {
    for (c in bytes) {
        if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
            return false
        }
    }
    return true
}

/** 配置摘要：64 位小写十六进制。 */
public func validNodeProfile(value: String): Bool {
    let bytes = value.toArray()
    if (bytes.size != 64) {
        return false
    }
    return allHexLower(bytes)
}

/** 比较同一 profile 的已校验遥测，独立于确认状态。 */
public func sameNodeTelemetry(previous: NodeSnapshot, next: NodeSnapshot): Bool {
    return previous.effective == next.effective && previous.manual == next.manual &&
        isPending(previous.startupPending) == isPending(next.startupPending) &&
        sameNodeReadings(previous, next)
}

/** 比较读数（可选位串 + 延迟数组逐位）。 */
public func sameNodeReadings(previous: NodeSnapshot, next: NodeSnapshot): Bool {
    return previous.selectable == next.selectable && previous.delays.size == next.delays.size &&
        sameDelays(previous.delays, next.delays)
}

func sameDelays(previous: Array<Int64>, next: Array<Int64>): Bool {
    for (i in 0..previous.size) {
        if (previous[i] != next[i]) {
            return false
        }
    }
    return true
}

func validIndex(index: Int64, count: Int64, allowNone: Bool): Bool {
    let low = if (allowNone) {
        -1
    } else {
        0
    }
    return index >= low && index < count
}

func validOperationAndIndex(operation: Int64, index: Int64): Bool {
    if ((operation == NODE_AUTOMATIC || operation == NODE_PROBE_ALL) && index == -1) {
        return true
    }
    if ((operation == NODE_SELECT || operation == NODE_PROBE) && validIndex(index, MAX_NODE_COUNT, false)) {
        return true
    }
    return false
}

/** 请求域校验（字段已类型化，等价于原 validNodeRequest 的运行时检查）。 */
public func validNodeRequest(value: NodeRequest): Bool {
    return validVpnRequestId(value.session) && validNodeProfile(value.profile) &&
        validVpnRequestId(value.id) && value.expires > 0 &&
        validOperationAndIndex(value.operation, value.index)
}

/** 状态域校验。 */
public func validNodeStatus(value: NodeStatus): Bool {
    if (!validVpnRequestId(value.session) || !validNodeProfile(value.profile)) {
        return false
    }
    if (value.request == "") {
        if (value.result != 0) {
            return false
        }
    } else {
        if (!validVpnRequestId(value.request)) {
            return false
        }
        if (value.result != 1 && value.result != 2 && value.result != 3) {
            return false
        }
    }
    if (value.delays.size == 0 || value.delays.size > MAX_NODE_COUNT) {
        return false
    }
    for (delay in value.delays) {
        if (delay < NODE_DISABLED || delay > NODE_DELAY_MAX_MS) {
            return false
        }
    }
    let selectableBytes = value.selectable.toArray()
    if (selectableBytes.size != value.delays.size) {
        return false
    }
    for (c in selectableBytes) {
        if (c != 0x30 && c != 0x31) {
            return false
        }
    }
    if (!validIndex(value.effective, value.delays.size, true) ||
        !validIndex(value.manual, value.delays.size, true)) {
        return false
    }
    return true
}

func intField(value: Option<JsonValue>): Option<Int64> {
    match (value) {
        case Some(JNum(n)) =>
            if (n >= 9007199254740992.0 || n <= -9007199254740992.0) {
                return None
            }
            if (Float64(Int64(n)) != n) {
                return None
            }
            return Some(Int64(n))
        case _ => return None
    }
}

/** 解析节点请求日志（六键规范）。 */
public func parseNodeRequest(text: String): Option<NodeRequest> {
    if (text.size == 0 || text.size > 256) {
        return None
    }
    let rootOpt = jsonParse(text)
    if (rootOpt.isNone()) {
        return None
    }
    let root = rootOpt.getOrThrow()
    let pairs = match (root) {
        case JObj(p) => p
        case _ => return None
    }
    if (pairs.size != 6) {
        return None
    }
    let session = strField(jsonGet(root, "session"))
    let profile = strField(jsonGet(root, "profile"))
    let id = strField(jsonGet(root, "id"))
    let operation = intField(jsonGet(root, "operation"))
    let index = intField(jsonGet(root, "index"))
    let expires = intField(jsonGet(root, "expires"))
    if (session.isNone() || profile.isNone() || id.isNone() ||
        operation.isNone() || index.isNone() || expires.isNone()) {
        return None
    }
    let request = NodeRequest(session.getOrThrow(), profile.getOrThrow(), id.getOrThrow(),
        operation.getOrThrow(), index.getOrThrow(), expires.getOrThrow())
    if (!validNodeRequest(request)) {
        return None
    }
    return Some(request)
}

/** 规范化序列化节点请求（六键规范）。 */
public func serializeNodeRequest(value: NodeRequest): String {
    return jsonSerialize(JObj([
        ("session", JStr(value.session)),
        ("profile", JStr(value.profile)),
        ("id", JStr(value.id)),
        ("operation", JNum(Float64(value.operation))),
        ("index", JNum(Float64(value.index))),
        ("expires", JNum(Float64(value.expires)))
    ]))
}

/** 解析节点状态日志（八/九键，键序不限）。 */
public func parseNodeStatus(text: String): Option<NodeStatus> {
    if (text.size == 0 || text.size > 7500) {
        return None
    }
    let rootOpt = jsonParse(text)
    if (rootOpt.isNone()) {
        return None
    }
    let root = rootOpt.getOrThrow()
    let pairs = match (root) {
        case JObj(p) => p
        case _ => return None
    }
    if (pairs.size != 8 && pairs.size != 9) {
        return None
    }
    let session = strField(jsonGet(root, "session"))
    let profile = strField(jsonGet(root, "profile"))
    let request = strField(jsonGet(root, "request"))
    let result = intField(jsonGet(root, "result"))
    let effective = intField(jsonGet(root, "effective"))
    let manual = intField(jsonGet(root, "manual"))
    let selectable = strField(jsonGet(root, "selectable"))
    let startupPending = boolField(jsonGet(root, "startupPending"))
    let delays = match (jsonGet(root, "delays")) {
        case Some(JArr(items)) => items
        case _ => return None
    }
    if (session.isNone() || profile.isNone() || request.isNone() || result.isNone() ||
        effective.isNone() || manual.isNone() || selectable.isNone()) {
        return None
    }
    if (pairs.size == 9 && startupPending.isNone()) {
        return None
    }
    let delayValues = ArrayList<Int64>(0)
    for (item in delays) {
        let delay = intField(Some(item))
        if (delay.isNone()) {
            return None
        }
        delayValues.add(delay.getOrThrow())
    }
    let status = NodeStatus(session.getOrThrow(), profile.getOrThrow(), request.getOrThrow(),
        result.getOrThrow(), effective.getOrThrow(), manual.getOrThrow(), delayValues.toArray(),
        selectable.getOrThrow(), startupPending)
    if (!validNodeStatus(status)) {
        return None
    }
    return Some(status)
}

/**
 * 规范化序列化节点状态（原 NodeRuntimeMailbox scopedStatus 的
 * JSON.stringify 键序：session..result + 快照字段，startupPending 仅在
 * Some 时输出）。
 */
public func serializeNodeStatus(value: NodeStatus): String {
    var pairs = ArrayList<(String, JsonValue)>(0)
    pairs.add(("session", JStr(value.session)))
    pairs.add(("profile", JStr(value.profile)))
    pairs.add(("request", JStr(value.request)))
    pairs.add(("result", JNum(Float64(value.result))))
    pairs.add(("effective", JNum(Float64(value.effective))))
    pairs.add(("manual", JNum(Float64(value.manual))))
    let delayValues = ArrayList<JsonValue>(0)
    for (delay in value.delays) {
        delayValues.add(JNum(Float64(delay)))
    }
    pairs.add(("delays", JArr(delayValues.toArray())))
    pairs.add(("selectable", JStr(value.selectable)))
    match (value.startupPending) {
        case Some(pending) => pairs.add(("startupPending", JBool(pending)))
        case None => ()
    }
    return jsonSerialize(JObj(pairs.toArray()))
}

/**
 * 把名字绑定到 profile 的精确顺序（每个扩展会话一次）。
 * 名单为空、超限或含重复名返回 None。
 */
public func indexNativeNodeRoster(names: Array<String>): Option<HashMap<String, Int64>> {
    if (names.size == 0 || names.size > MAX_NODE_COUNT) {
        return None
    }
    let indexes = HashMap<String, Int64>()
    for (i in 0..names.size) {
        if (indexes.get(names[i]).isSome()) {
            return None
        }
        indexes.add(names[i], Int64(i))
    }
    return Some(indexes)
}

func nativeDelayOf(status: String, delayMs: Int64): Option<Int64> {
    if (status == "measured") {
        return Some(delayMs)
    }
    if (status == "unreachable") {
        return Some(NODE_UNREACHABLE)
    }
    if (status == "disabled") {
        return Some(NODE_DISABLED)
    }
    if (status == "untested") {
        return Some(NODE_UNTESTED)
    }
    return None
}

/**
 * 把内核原生应答（名字寻址）转成索引寻址的跨进程快照格式。
 * 名字不在花名册、重复出现或字段非法均返回 None。
 */
public func parseNativeNodeSnapshot(text: String, indexes: HashMap<String, Int64>): Option<NodeSnapshot> {
    let count = indexes.size
    if (text.size == 0 || text.size > 1024 * 1024 || count == 0 || count > MAX_NODE_COUNT) {
        return None
    }
    let rootOpt = jsonParse(text)
    if (rootOpt.isNone()) {
        return None
    }
    let root = rootOpt.getOrThrow()
    let rootPairs = match (root) {
        case JObj(p) => p
        case _ => return None
    }
    let effectiveName = strField(jsonGet(root, "effective"))
    let manualName = strField(jsonGet(root, "manual"))
    // startupPending 缺席合法；键存在但值非布尔（含 null）则拒绝。
    var startupPending: Option<Bool> = None
    for ((k, v) in rootPairs) {
        if (k == "startupPending") {
            match (v) {
                case JBool(pending) => startupPending = Some(pending)
                case _ => return None
            }
        }
    }
    let nodes = match (jsonGet(root, "nodes")) {
        case Some(JArr(items)) => items
        case _ => return None
    }
    if (effectiveName.isNone() || manualName.isNone() || nodes.size > count) {
        return None
    }
    let effective = if (effectiveName.getOrThrow() == "") {
        -1
    } else {
        match (indexes.get(effectiveName.getOrThrow())) {
            case Some(i) => i
            case None => return None
        }
    }
    let manual = if (manualName.getOrThrow() == "") {
        -1
    } else {
        match (indexes.get(manualName.getOrThrow())) {
            case Some(i) => i
            case None => return None
        }
    }
    let delays = Array<Int64>(count, repeat: NODE_UNTESTED)
    let selectableBits = Array<UInt8>(count, repeat: 0x30)
    let seen = Array<UInt8>(count, repeat: 0)
    for (nodeValue in nodes) {
        let name = strField(jsonGet(nodeValue, "name"))
        let status = strField(jsonGet(nodeValue, "status"))
        let selectable = boolField(jsonGet(nodeValue, "selectable"))
        let delayMs = intField(jsonGet(nodeValue, "delayMs"))
        if (name.isNone() || status.isNone() || selectable.isNone() || delayMs.isNone() ||
            delayMs.getOrThrow() < 0 || delayMs.getOrThrow() > NODE_DELAY_MAX_MS) {
            return None
        }
        let index = match (indexes.get(name.getOrThrow())) {
            case Some(i) => i
            case None => return None
        }
        if (seen[index] != 0) {
            return None
        }
        seen[index] = 1
        let delay = nativeDelayOf(status.getOrThrow(), delayMs.getOrThrow())
        if (delay.isNone()) {
            return None
        }
        delays[index] = delay.getOrThrow()
        if (selectable.getOrThrow() && status.getOrThrow() != "disabled") {
            selectableBits[index] = 0x31
        }
    }
    return Some(NodeSnapshot(effective, manual, delays, String.fromUtf8(selectableBits), startupPending))
}
