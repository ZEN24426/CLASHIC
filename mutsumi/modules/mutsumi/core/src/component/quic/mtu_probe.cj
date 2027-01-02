package mutsumi_core.component.quic

// RFC 8899 DPLPMTUD 的纯逻辑状态机：不碰 socket、不看时钟以外的任何外部状态，
// 全部输入只有「探测包发出 / 被确认 / 丢失」三件事与当前时刻，便于单测穷举。
//
// 口径：
//   - base 是 QUIC 允许的最小包（1200），current 只升不降——降包长会让已经在途的
//     大包继续丢，收益为负；
//   - 一次只挂一个探测，探测在途期间不再发新探测；
//   - 丢失即把该尺寸钉成黑洞上界，之后的探测**不得越过**它：越过已知黑洞去试更大的包
//     只会稳定地重复丢包；
//   - 单次丢失可能是拥塞而非黑洞，所以同一个尺寸按指数退避重试，连续失败到
//     MtuProbeMaxFailures 次才彻底停手。

public let MtuBaseBytes: Int64 = 1200
public let MtuMaxBytes: Int64 = 1452
public let MtuProbeStepBytes: Int64 = 32
public let MtuProbeMinIntervalMs: Int64 = 500
public let MtuProbeMaxIntervalMs: Int64 = 30000
public let MtuProbeMaxFailures: Int64 = 3

public class PathMtuProber {
    public var enabled: Bool = true
    public var baseMtu: Int64 = MtuBaseBytes
    public var maxMtu: Int64 = MtuMaxBytes
    public var current: Int64 = MtuBaseBytes
    public var failedSize: Int64 = 0
    public var failCount: Int64 = 0
    public var probeSize: Int64 = 0
    public var probeIntervalMs: Int64 = MtuProbeMinIntervalMs
    private var probeSentMs: Int64 = 0
    private var probing: Bool = false
    private var exhausted: Bool = false

    public init() {
    }

    public init(base: Int64, max: Int64) {
        this.baseMtu = base
        this.maxMtu = max
        this.current = base
    }

    public func CurrentMtu(): Int64 {
        return current
    }

    public func IsProbing(): Bool {
        return probing
    }

    public func IsExhausted(): Bool {
        return exhausted
    }

    // 下一个候选探测尺寸；0 表示当前不该探测。
    public func NextProbeSize(nowMs: Int64): Int64 {
        if (!enabled || exhausted || probing) {
            return 0
        }
        if (current >= maxMtu) {
            return 0
        }
        if (probeSentMs > 0 && nowMs - probeSentMs < probeIntervalMs) {
            return 0
        }
        var candidate = current + MtuProbeStepBytes
        if (candidate > maxMtu) {
            candidate = maxMtu
        }
        // 已知黑洞上界之内不再试更大的包；重试就钉在黑洞那个尺寸上。
        if (candidate < failedSize) {
            candidate = failedSize
        }
        if (candidate > maxMtu || candidate <= current) {
            exhausted = true
            return 0
        }
        return candidate
    }

    public func OnProbeSent(size: Int64, nowMs: Int64): Unit {
        probing = true
        probeSize = size
        probeSentMs = nowMs
    }

    public func OnProbeAcked(size: Int64): Unit {
        if (!probing || size != probeSize) {
            return
        }
        probing = false
        probeSize = 0
        if (size > current) {
            current = size
        }
        failCount = 0
        probeIntervalMs = MtuProbeMinIntervalMs
    }

    public func OnProbeLost(size: Int64): Unit {
        if (!probing || size != probeSize) {
            return
        }
        probing = false
        probeSize = 0
        if (size > failedSize) {
            failedSize = size
        }
        failCount += 1
        if (failCount >= MtuProbeMaxFailures) {
            exhausted = true
        }
        var next = probeIntervalMs * 2
        if (next > MtuProbeMaxIntervalMs) {
            next = MtuProbeMaxIntervalMs
        }
        probeIntervalMs = next
    }
}
