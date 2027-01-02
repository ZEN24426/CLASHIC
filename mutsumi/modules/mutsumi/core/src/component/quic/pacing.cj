package mutsumi_core.component.quic

// RFC 9002 §7.7 发包 Pacing 的纯逻辑令牌桶：输入只有「速率 / cwnd / 时刻 / 请求字节数」，
// 不碰 socket 与连接状态，便于单测穷举。
//
// 口径：
//   - 速率未知（<=0）或被关掉时一律放行，绝不能因为「还没测出 srtt」把连接卡死；
//   - 首次调用给一份起步预算，避免「第一个包就发不出去」的自锁；
//   - 桶上限只在补充时施加，否则起步预算会被一个偏小的 cwnd 立刻削掉。
public class PaceBudget {
    public var enabled: Bool = true
    public var bytes: Float64 = 0.0
    private var lastUs: Int64 = 0
    private var primed: Bool = false

    public init() {
    }

    public func Reset(): Unit {
        bytes = 0.0
        lastUs = 0
        primed = false
    }

    public func Allow(n: Int64, rateBps: Int64, cwndBytes: Int64, nowUs: Int64,
        initialBytes: Int64): Bool {
        if (!enabled || rateBps <= 0) {
            return true
        }
        if (!primed) {
            primed = true
            lastUs = nowUs
            bytes = Float64(initialBytes)
        }
        let elapsed = nowUs - lastUs
        if (elapsed > 0) {
            bytes += Float64(rateBps) * Float64(elapsed) / 1000000.0
            lastUs = nowUs
            let cap = Float64(cwndBytes)
            if (cap > 0.0 && bytes > cap) {
                bytes = cap
            }
        }
        if (bytes < Float64(n)) {
            return false
        }
        bytes -= Float64(n)
        return true
    }
}

// RFC 9000 §13.2.1 Delayed ACK 的纯逻辑判据：每 2 个 ack-eliciting 包回一次、最长压 25ms、
// 出现包号缺口（乱序）立刻回。计数器与时钟都从外面喂，便于单测穷举。
public class AckDelayPolicy {
    public static let MaxElicitingBeforeAck: Int64 = 2
    public static let MaxDelayMs: Int64 = 25

    public var pending: Bool = false
    public var elicitingSinceAck: Int64 = 0
    public var urgent: Bool = false
    public var lastAckMs: Int64 = 0

    public init() {
    }

    public func OnAckElicitingReceived(): Unit {
        pending = true
        elicitingSinceAck += 1
    }

    // 包号缺口：对端马上要开始补包，不能再压。
    public func OnGapDetected(): Unit {
        pending = true
        urgent = true
    }

    public func ShouldAck(nowMs: Int64): Bool {
        if (!pending) {
            return false
        }
        return urgent || elicitingSinceAck >= MaxElicitingBeforeAck ||
            nowMs - lastAckMs >= MaxDelayMs
    }

    public func OnAckSent(nowMs: Int64): Unit {
        pending = false
        elicitingSinceAck = 0
        urgent = false
        lastAckMs = nowMs
    }
}
