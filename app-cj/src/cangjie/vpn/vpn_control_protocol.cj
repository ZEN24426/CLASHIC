package clashic.vpn

/**
 * 跨进程 VPN 控制协议（原 vpn/VpnControlProtocol.ts）。
 *
 * 进程间只共享固定分类与请求元数据；不存任何配置、节点名、地址或凭据。
 * 命令日志以规范化 JSON 往返校验拒绝重复键、变体拼写与越界输入。
 */

/** 命令动作。 */
public enum VpnAction {
    | Start
    | Stop
}

extend VpnAction {
    public operator func ==(rhs: VpnAction): Bool {
        return match ((this, rhs)) {
            case (Start, Start) => true
            case (Stop, Stop) => true
            case _ => false
        }
    }

    public operator func !=(rhs: VpnAction): Bool {
        return !(this == rhs)
    }
}

func vpnActionOf(text: String): Option<VpnAction> {
    if (text == "start") {
        return Some(VpnAction.Start)
    }
    if (text == "stop") {
        return Some(VpnAction.Stop)
    }
    return None
}

func vpnActionText(action: VpnAction): String {
    match (action) {
        case Start => "start"
        case Stop => "stop"
    }
}

/** VPN 会话阶段。 */
public enum VpnControlPhase {
    | Starting
    | Active
    | Cancelled
    | Unavailable
    | Uncertain
}

extend VpnControlPhase {
    public operator func ==(rhs: VpnControlPhase): Bool {
        return match ((this, rhs)) {
            case (Starting, Starting) => true
            case (Active, Active) => true
            case (Cancelled, Cancelled) => true
            case (Unavailable, Unavailable) => true
            case (Uncertain, Uncertain) => true
            case _ => false
        }
    }

    public operator func !=(rhs: VpnControlPhase): Bool {
        return !(this == rhs)
    }
}

func vpnPhaseText(phase: VpnControlPhase): String {
    match (phase) {
        case Starting => "starting"
        case Active => "active"
        case Cancelled => "cancelled"
        case Unavailable => "unavailable"
        case Uncertain => "uncertain"
    }
}

func vpnPhaseOf(text: String): Option<VpnControlPhase> {
    if (text == "starting") {
        return Some(VpnControlPhase.Starting)
    }
    if (text == "active") {
        return Some(VpnControlPhase.Active)
    }
    if (text == "cancelled") {
        return Some(VpnControlPhase.Cancelled)
    }
    if (text == "unavailable") {
        return Some(VpnControlPhase.Unavailable)
    }
    if (text == "uncertain") {
        return Some(VpnControlPhase.Uncertain)
    }
    return None
}

/** 控制命令（v2，含不可变的用户监听选择；派发仍需持久的代证明）。 */
public struct VpnControlCommand {
    public let id: String
    public let action: VpnAction
    public let groupIndex: Int64
    public let timeoutMs: Int64
    /** 不可变用户选择；派发仍需持久代证明。 */
    public let listenerConsent: Bool

    public init(id: String, action: VpnAction, groupIndex: Int64, timeoutMs: Int64, listenerConsent: Bool) {
        this.id = id
        this.action = action
        this.groupIndex = groupIndex
        this.timeoutMs = timeoutMs
        this.listenerConsent = listenerConsent
    }
}

/** 控制状态。 */
public struct VpnControlStatus {
    public let id: String
    public let phase: VpnControlPhase

    public init(id: String, phase: VpnControlPhase) {
        this.id = id
        this.phase = phase
    }
}

/** 结构体级命令校验：字段域（version/action/listenerConsent 类型由结构体保证）。 */
public func validVpnCommand(command: VpnControlCommand): Bool {
    return validVpnRequestId(command.id) && command.groupIndex >= 0 && command.groupIndex <= 255 &&
        command.timeoutMs >= 1 && command.timeoutMs <= 60000
}

/** 结构体级状态校验：id 域（version/phase 类型由结构体保证）。 */
public func validVpnStatus(status: VpnControlStatus): Bool {
    return validVpnRequestId(status.id)
}

/** 请求 id：32 位小写十六进制。 */
public func validVpnRequestId(value: String): Bool {
    let bytes = value.toArray()
    if (bytes.size != 32) {
        return false
    }
    for (c in bytes) {
        if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
            return false
        }
    }
    return true
}

func numField(value: Option<JsonValue>): Option<Float64> {
    match (value) {
        case Some(JNum(n)) => return Some(n)
        case _ => return None
    }
}

func boolField(value: Option<JsonValue>): Option<Bool> {
    match (value) {
        case Some(JBool(b)) => return Some(b)
        case _ => return None
    }
}

func strField(value: Option<JsonValue>): Option<String> {
    match (value) {
        case Some(JStr(s)) => return Some(s)
        case _ => return None
    }
}

func integralBounds(n: Float64, low: Int64, high: Int64): Option<Int64> {
    if (Float64(Int64(n)) != n || n < Float64(low) || n > Float64(high)) {
        return None
    }
    return Some(Int64(n))
}

/** v2 命令的域校验（不含键集精确性——那由规范化往返保证）。 */
func validV2Fields(id: String, actionText: String, groupIndex: Int64, timeoutMs: Int64,
    listenerConsent: Bool): Bool {
    return validVpnRequestId(id) && vpnActionOf(actionText).isSome() &&
        groupIndex >= 0 && groupIndex <= 255 && timeoutMs >= 1 && timeoutMs <= 60000
}

func commandJson(version: Int64, id: String, actionText: String, groupIndex: Int64,
    timeoutMs: Int64, listenerConsent: Bool): JsonValue {
    return JObj([
        ("version", JNum(Float64(version))),
        ("id", JStr(id)),
        ("action", JStr(actionText)),
        ("groupIndex", JNum(Float64(groupIndex))),
        ("timeoutMs", JNum(Float64(timeoutMs))),
        ("listenerConsent", JBool(listenerConsent))
    ])
}

/**
 * 解析控制命令。v1 旧日志（无监听字段、5 键）按原语义迁移为
 * listenerConsent=false 的 v2；其余一律要求 v2 规范形式与原文逐字节一致。
 */
public func parseVpnCommand(text: String): Option<VpnControlCommand> {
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
    let version = numField(jsonGet(root, "version"))
    if (version.isNone()) {
        return None
    }
    if (version.getOrThrow() == 1.0) {
        // 保留磁盘上的既有 v1 规范日志不改动；旧记录从不授权监听覆盖。
        if (pairs.size != 5) {
            return None
        }
        let id = strField(jsonGet(root, "id"))
        let actionText = strField(jsonGet(root, "action"))
        let groupIndex = numField(jsonGet(root, "groupIndex"))
        let timeoutMs = numField(jsonGet(root, "timeoutMs"))
        if (id.isNone() || actionText.isNone() || groupIndex.isNone() || timeoutMs.isNone()) {
            return None
        }
        let gi = integralBounds(groupIndex.getOrThrow(), 0, 255)
        let tm = integralBounds(timeoutMs.getOrThrow(), 1, 60000)
        if (gi.isNone() || tm.isNone()) {
            return None
        }
        let legacyJson = JObj([
            ("version", JNum(1.0)),
            ("id", JStr(id.getOrThrow())),
            ("action", JStr(actionText.getOrThrow())),
            ("groupIndex", JNum(Float64(gi.getOrThrow()))),
            ("timeoutMs", JNum(Float64(tm.getOrThrow())))
        ])
        if (jsonSerialize(legacyJson) != text) {
            return None
        }
        if (!validV2Fields(id.getOrThrow(), actionText.getOrThrow(), gi.getOrThrow(), tm.getOrThrow(), false)) {
            return None
        }
        return Some(VpnControlCommand(id.getOrThrow(), vpnActionOf(actionText.getOrThrow()).getOrThrow(),
            gi.getOrThrow(), tm.getOrThrow(), false))
    }
    if (version.getOrThrow() != 2.0 || pairs.size != 6) {
        return None
    }
    let id = strField(jsonGet(root, "id"))
    let actionText = strField(jsonGet(root, "action"))
    let groupIndex = numField(jsonGet(root, "groupIndex"))
    let timeoutMs = numField(jsonGet(root, "timeoutMs"))
    let listenerConsent = boolField(jsonGet(root, "listenerConsent"))
    if (id.isNone() || actionText.isNone() || groupIndex.isNone() ||
        timeoutMs.isNone() || listenerConsent.isNone()) {
        return None
    }
    let gi = integralBounds(groupIndex.getOrThrow(), 0, 255)
    let tm = integralBounds(timeoutMs.getOrThrow(), 1, 60000)
    if (gi.isNone() || tm.isNone()) {
        return None
    }
    if (!validV2Fields(id.getOrThrow(), actionText.getOrThrow(), gi.getOrThrow(), tm.getOrThrow(),
        listenerConsent.getOrThrow())) {
        return None
    }
    let canonical = commandJson(2, id.getOrThrow(), actionText.getOrThrow(), gi.getOrThrow(),
        tm.getOrThrow(), listenerConsent.getOrThrow())
    if (jsonSerialize(canonical) != text) {
        return None
    }
    return Some(VpnControlCommand(id.getOrThrow(), vpnActionOf(actionText.getOrThrow()).getOrThrow(),
        gi.getOrThrow(), tm.getOrThrow(), listenerConsent.getOrThrow()))
}

/** 规范化序列化命令（写日志用）。 */
public func serializeVpnCommand(command: VpnControlCommand): String {
    return jsonSerialize(commandJson(2, command.id, vpnActionText(command.action),
        command.groupIndex, command.timeoutMs, command.listenerConsent))
}

/** 解析控制状态：v1 三键规范形式与原文逐字节一致。 */
public func parseVpnStatus(text: String): Option<VpnControlStatus> {
    if (text.size == 0 || text.size > 160) {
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
    let version = numField(jsonGet(root, "version"))
    let id = strField(jsonGet(root, "id"))
    let phaseText = strField(jsonGet(root, "phase"))
    if (pairs.size != 3 || version.isNone() || id.isNone() || phaseText.isNone() ||
        version.getOrThrow() != 1.0) {
        return None
    }
    let phase = vpnPhaseOf(phaseText.getOrThrow())
    if (phase.isNone() || !validVpnRequestId(id.getOrThrow())) {
        return None
    }
    let canonical = JObj([
        ("version", JNum(1.0)),
        ("id", JStr(id.getOrThrow())),
        ("phase", JStr(phaseText.getOrThrow()))
    ])
    if (jsonSerialize(canonical) != text) {
        return None
    }
    return Some(VpnControlStatus(id.getOrThrow(), phase.getOrThrow()))
}

/** 规范化序列化状态（写日志用）。 */
public func serializeVpnStatus(status: VpnControlStatus): String {
    return jsonSerialize(JObj([
        ("version", JNum(1.0)),
        ("id", JStr(status.id)),
        ("phase", JStr(vpnPhaseText(status.phase)))
    ]))
}
