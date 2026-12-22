package kernel_api

/**
 * 内核异常基类。所有内核实现以本类（或子类）报告可预期失败，
 * `stageCode` 携带固定诊断码（原 NAPI 面靠错误消息文本区分的场景），
 * `message` 保留给日志。应用侧必须按 `stageCode` 分派，不得解析消息文本。
 */
public open class KernelException <: Exception {
    public let stageCode: Int64

    public init(message: String, stageCode!: Int64 = 0) {
        super(message)
        this.stageCode = stageCode
    }
}

/**
 * 参数未通过内核校验（原 NAPI 面的 'invalid ... arguments' 家族）。
 */
public class KernelArgumentException <: KernelException {
    public init(message: String) {
        super(message, stageCode: 0)
    }
}

/**
 * 资源/状态不可用（原 'health unavailable'、'profile unavailable'、
 * 'resources unavailable' 家族）。181..222 诊断码经 stageCode 传递；
 * 原 'policy rejected' / 'symbol missing' 消息对应 199 / 200 类码。
 */
public class KernelUnavailableException <: KernelException {
    public init(message: String, stageCode!: Int64 = 0) {
        super(message, stageCode: stageCode)
    }
}
