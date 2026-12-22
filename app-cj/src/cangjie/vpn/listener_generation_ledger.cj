package clashic.vpn

/**
 * 监听代账本（原 vpn/ListenerGenerationLedger.ts）。
 *
 * 同一独占跨进程锁必须覆盖每个写入者与认领者。发布语义：start 前写
 * pending、stop 前写 terminal；两次写入之间的崩溃只能阻塞派发。新的
 * start 仍需独立的 OS 对账。
 */

/** 代阶段。 */
enum GenerationPhase {
    | Pending
    | Challenged
    | Approved
    | Claimed
    | Terminal
}

extend GenerationPhase {
    public operator func ==(rhs: GenerationPhase): Bool {
        return match ((this, rhs)) {
            case (Pending, Pending) => true
            case (Challenged, Challenged) => true
            case (Approved, Approved) => true
            case (Claimed, Claimed) => true
            case (Terminal, Terminal) => true
            case _ => false
        }
    }

    public operator func !=(rhs: GenerationPhase): Bool {
        return !(this == rhs)
    }
}

func generationPhaseOf(text: String): Option<GenerationPhase> {
    if (text == "pending") {
        return Some(GenerationPhase.Pending)
    }
    if (text == "challenged") {
        return Some(GenerationPhase.Challenged)
    }
    if (text == "approved") {
        return Some(GenerationPhase.Approved)
    }
    if (text == "claimed") {
        return Some(GenerationPhase.Claimed)
    }
    if (text == "terminal") {
        return Some(GenerationPhase.Terminal)
    }
    return None
}

func generationPhaseText(phase: GenerationPhase): String {
    match (phase) {
        case Pending => "pending"
        case Challenged => "challenged"
        case Approved => "approved"
        case Claimed => "claimed"
        case Terminal => "terminal"
    }
}

/** 一代记录：version=1、单调序列、阶段、挑战值与命令快照（恒 action=start）。 */
struct Generation {
    let sequence: Int64
    let phase: GenerationPhase
    let challenge: String
    let command: VpnControlCommand

    init(sequence: Int64, phase: GenerationPhase, challenge: String, command: VpnControlCommand) {
        this.sequence = sequence
        this.phase = phase
        this.challenge = challenge
        this.command = command
    }
}

/** 同一独占跨进程锁必须覆盖每个写入者与认领者。 */
public interface ListenerGenerationPorts {
    func acquire(): Bool
    func release(): Bool
    func readCommand(): Option<VpnControlCommand>
    func writeCommand(command: VpnControlCommand): Unit
    func readState(): Option<String>
    func writeState(value: String): Unit
}

/** 命令快照：恒以 action=start 固化进状态。 */
func snapshotStart(command: VpnControlCommand): VpnControlCommand {
    return VpnControlCommand(command.id, VpnAction.Start, command.groupIndex, command.timeoutMs,
        command.listenerConsent)
}

/** 规范化编码一代状态（JSON.stringify 语义）。 */
func encodeGeneration(sequence: Int64, phase: GenerationPhase, command: VpnControlCommand,
    challenge!: String = ""): String {
    return jsonSerialize(JObj([
        ("version", JNum(1.0)),
        ("sequence", JNum(Float64(sequence))),
        ("phase", JStr(generationPhaseText(phase))),
        ("challenge", JStr(challenge)),
        ("command", commandJson(2, command.id, "start", command.groupIndex, command.timeoutMs,
            command.listenerConsent))
    ]))
}

/** 状态中的命令成员解析（TS validVpnCommand 作用于已解析对象的等价检查）。 */
func parseStateCommand(value: JsonValue): Option<VpnControlCommand> {
    let pairs = match (value) {
        case JObj(p) => p
        case _ => return None
    }
    if (pairs.size != 6) {
        return None
    }
    let version = numField(jsonGet(value, "version"))
    if (version.isNone() || version.getOrThrow() != 2.0) {
        return None
    }
    let id = strField(jsonGet(value, "id"))
    let actionText = strField(jsonGet(value, "action"))
    if (id.isNone() || actionText.isNone()) {
        return None
    }
    let action = vpnActionOf(actionText.getOrThrow())
    if (action.isNone()) {
        return None
    }
    let groupIndex = numField(jsonGet(value, "groupIndex"))
    let timeoutMs = numField(jsonGet(value, "timeoutMs"))
    let listenerConsent = boolField(jsonGet(value, "listenerConsent"))
    if (groupIndex.isNone() || timeoutMs.isNone() || listenerConsent.isNone()) {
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
    return Some(VpnControlCommand(id.getOrThrow(), action.getOrThrow(), gi.getOrThrow(), tm.getOrThrow(),
        listenerConsent.getOrThrow()))
}

/** 解析状态文本：缺失返回 None，畸形一律抛 'generation unavailable'。 */
func parseState(raw: Option<String>): Option<Generation> {
    match (raw) {
        case None =>
            return None
        case Some(text) =>
            if (text.size == 0 || text.size > 512) {
                throw Exception("generation unavailable")
            }
            let rootOpt = jsonParse(text)
            if (rootOpt.isNone()) {
                throw Exception("generation unavailable")
            }
            let root = rootOpt.getOrThrow()
            let pairs = match (root) {
                case JObj(p) => p
                case _ => throw Exception("generation unavailable")
            }
            if (pairs.size != 5) {
                throw Exception("generation unavailable")
            }
            let version = numField(jsonGet(root, "version"))
            if (version.isNone() || version.getOrThrow() != 1.0) {
                throw Exception("generation unavailable")
            }
            let sequenceNum = numField(jsonGet(root, "sequence"))
            // isIntegral 已拒绝 |v| >= 2^53（Number.isSafeInteger 语义）。
            if (sequenceNum.isNone() || !isIntegral(sequenceNum.getOrThrow()) ||
                sequenceNum.getOrThrow() < 1.0) {
                throw Exception("generation unavailable")
            }
            let sequence = Int64(sequenceNum.getOrThrow())
            let phaseText = strField(jsonGet(root, "phase"))
            if (phaseText.isNone()) {
                throw Exception("generation unavailable")
            }
            let phase = generationPhaseOf(phaseText.getOrThrow())
            if (phase.isNone()) {
                throw Exception("generation unavailable")
            }
            let ph = phase.getOrThrow()
            let challenge = strField(jsonGet(root, "challenge"))
            if (challenge.isNone()) {
                throw Exception("generation unavailable")
            }
            let ch = challenge.getOrThrow()
            if (ph == GenerationPhase.Pending || ph == GenerationPhase.Terminal) {
                if (ch != "") {
                    throw Exception("generation unavailable")
                }
            } else {
                if (!validVpnRequestId(ch)) {
                    throw Exception("generation unavailable")
                }
            }
            let commandValue = jsonGet(root, "command")
            if (commandValue.isNone()) {
                throw Exception("generation unavailable")
            }
            let command = parseStateCommand(commandValue.getOrThrow())
            if (command.isNone() || !validVpnCommand(command.getOrThrow()) ||
                (command.getOrThrow()).action != VpnAction.Start) {
                throw Exception("generation unavailable")
            }
            let cmd = command.getOrThrow()
            if (encodeGeneration(sequence, ph, cmd, challenge: ch) != text) {
                throw Exception("generation unavailable")
            }
            return Some(Generation(sequence, ph, ch, cmd))
    }
}

/** 请求等价：忽略 action，比较 id/分组/超时/监听选择。 */
func sameRequest(a: Option<VpnControlCommand>, b: VpnControlCommand): Bool {
    match (a) {
        case Some(cmd) =>
            return validVpnCommand(cmd) && cmd.id == b.id && cmd.groupIndex == b.groupIndex &&
                cmd.timeoutMs == b.timeoutMs && cmd.listenerConsent == b.listenerConsent
        case None =>
            return false
    }
}

/** 持锁执行 action：获取失败、释放失败均以 'generation unavailable' 拒绝；
 *  释放失败吞掉 action 的异常（对应 JS finally 的覆盖 throw）。 */
func ledgerHeld<T>(ports: ListenerGenerationPorts, action: () -> T): T {
    if (!ports.acquire()) {
        throw Exception("generation unavailable")
    }
    var released = false
    var actionErr: Option<Exception> = None
    var result: Option<T> = None
    try {
        result = Some(action())
    } catch (e: Exception) {
        actionErr = Some(e)
    }
    try {
        released = ports.release()
    } catch (_) {
        released = false
    }
    if (!released) {
        throw Exception("generation unavailable")
    }
    match (actionErr) {
        case Some(e) =>
            throw e
        case None =>
            return result.getOrThrow()
    }
}

/** 写入后读回逐一比对（Option 无 ==）。 */
func putState(ports: ListenerGenerationPorts, encoded: String): Unit {
    ports.writeState(encoded)
    match (ports.readState()) {
        case Some(v) =>
            if (v != encoded) {
                throw Exception("generation unavailable")
            }
        case None =>
            throw Exception("generation unavailable")
    }
}

/** start 前发布 pending、stop 前发布 terminal。start 越过 terminal 旧代需
 *  不同 id 且序列未耗尽；stop 只接受同请求旧代。最后写命令日志。 */
public func writeListenerGenerationCommand(ports: ListenerGenerationPorts, command: VpnControlCommand): Unit {
    if (!validVpnCommand(command)) {
        throw Exception("generation unavailable")
    }
    let current = snapshotStart(command)
    let action = command.action
    ledgerHeld(ports, { =>
        let previous = parseState(ports.readState())
        if (action == VpnAction.Start) {
            match (previous) {
                case Some(prev) =>
                    // Number.MAX_SAFE_INTEGER = 9007199254740991
                    if (prev.phase != GenerationPhase.Terminal || prev.command.id == current.id ||
                        prev.sequence >= 9007199254740991) {
                        throw Exception("generation unavailable")
                    }
                    putState(ports, encodeGeneration(prev.sequence + 1, GenerationPhase.Pending, current))
                case None =>
                    putState(ports, encodeGeneration(1, GenerationPhase.Pending, current))
            }
        } else if (previous.isSome()) {
            let prev = previous.getOrThrow()
            if (!sameRequest(Some(prev.command), current)) {
                throw Exception("generation unavailable")
            }
            if (prev.phase != GenerationPhase.Terminal) {
                putState(ports, encodeGeneration(prev.sequence, GenerationPhase.Terminal, prev.command))
            }
        } else if (current.listenerConsent) {
            throw Exception("generation unavailable")
        }
        ports.writeCommand(VpnControlCommand(current.id, action, current.groupIndex, current.timeoutMs,
            current.listenerConsent))
    })
}

/** 扩展实例提交自己的新鲜随机挑战；先前进程的挑战不可收养。 */
public func challengeListenerGeneration(ports: ListenerGenerationPorts, expected: VpnControlCommand,
    challenge: String): Bool {
    if (!validVpnCommand(expected) || expected.action != VpnAction.Start || !validVpnRequestId(challenge)) {
        return false
    }
    let request = snapshotStart(expected)
    try {
        return ledgerHeld(ports, { =>
            let stored = ports.readCommand()
            let state = parseState(ports.readState())
            if (stored.isNone() || (stored.getOrThrow()).action != VpnAction.Start ||
                !sameRequest(stored, request)) {
                return false
            }
            if (state.isNone()) {
                return false
            }
            let gen = state.getOrThrow()
            if (gen.phase != GenerationPhase.Pending || !sameRequest(Some(gen.command), request)) {
                return false
            }
            putState(ports, encodeGeneration(gen.sequence, GenerationPhase.Challenged, gen.command,
                challenge: challenge))
            return true
        })
    } catch (_) {
        return false
    }
}

/** 只有仍持有活跃请求的 UI 客户端可批准；写期间失活则先落 terminal 再放锁。 */
public func approveListenerGeneration(ports: ListenerGenerationPorts, expected: VpnControlCommand,
    isCurrent: () -> Bool): Bool {
    if (!validVpnCommand(expected) || expected.action != VpnAction.Start) {
        return false
    }
    let request = snapshotStart(expected)
    try {
        return ledgerHeld(ports, { =>
            let stored = ports.readCommand()
            let state = parseState(ports.readState())
            if (!isCurrent()) {
                return false
            }
            if (stored.isNone() || (stored.getOrThrow()).action != VpnAction.Start ||
                !sameRequest(stored, request)) {
                return false
            }
            if (state.isNone()) {
                return false
            }
            let gen = state.getOrThrow()
            if (gen.phase != GenerationPhase.Challenged || !sameRequest(Some(gen.command), request)) {
                return false
            }
            putState(ports, encodeGeneration(gen.sequence, GenerationPhase.Approved, gen.command,
                challenge: gen.challenge))
            if (!isCurrent()) {
                putState(ports, encodeGeneration(gen.sequence, GenerationPhase.Terminal, gen.command))
                return false
            }
            return true
        })
    } catch (_) {
        return false
    }
}

/** 只有生成该挑战的扩展实例可认领；认领后命令日志仍须是同一 start 请求。 */
public func claimListenerGeneration(ports: ListenerGenerationPorts, expected: VpnControlCommand,
    challenge: String): Bool {
    if (!validVpnCommand(expected) || expected.action != VpnAction.Start || !validVpnRequestId(challenge)) {
        return false
    }
    let request = snapshotStart(expected)
    try {
        return ledgerHeld(ports, { =>
            let stored = ports.readCommand()
            let state = parseState(ports.readState())
            if (stored.isNone() || (stored.getOrThrow()).action != VpnAction.Start ||
                !sameRequest(stored, request)) {
                return false
            }
            if (state.isNone()) {
                return false
            }
            let gen = state.getOrThrow()
            if (gen.phase != GenerationPhase.Approved || gen.challenge != challenge ||
                !sameRequest(Some(gen.command), request)) {
                return false
            }
            putState(ports, encodeGeneration(gen.sequence, GenerationPhase.Claimed, gen.command,
                challenge: challenge))
            let latest = ports.readCommand()
            return latest.isSome() && (latest.getOrThrow()).action == VpnAction.Start &&
                sameRequest(latest, request)
        })
    } catch (_) {
        return false
    }
}

/** 串行化初始同步派发与 terminal 写入；异步会话运行期间不持跨进程锁。
 *  dispatch 在锁内调用（TS 不 await），锁释放后才等待 operation。 */
public func dispatchListenerGeneration<T>(ports: ListenerGenerationPorts, expected: VpnControlCommand,
    isCurrent: () -> Bool, dispatch: () -> Future<T>): T {
    if (!validVpnCommand(expected) || expected.action != VpnAction.Start) {
        throw Exception("generation unavailable")
    }
    let request = snapshotStart(expected)
    // 已知偏差：TS 以 void operation.catch(...) 兜底未观察的拒绝；仓颉
    // Future 无该设施，异常捕获责任在 dispatch 闭包的 spawn 体。
    let operation = ledgerHeld(ports, { =>
        let stored = ports.readCommand()
        let state = parseState(ports.readState())
        if (!isCurrent() || stored.isNone() || (stored.getOrThrow()).action != VpnAction.Start ||
            !sameRequest(stored, request)) {
            throw Exception("generation unavailable")
        }
        if (state.isNone()) {
            throw Exception("generation unavailable")
        }
        let gen = state.getOrThrow()
        if (gen.phase != GenerationPhase.Claimed || !sameRequest(Some(gen.command), request)) {
            throw Exception("generation unavailable")
        }
        return dispatch()
    })
    return operation.get()
}
