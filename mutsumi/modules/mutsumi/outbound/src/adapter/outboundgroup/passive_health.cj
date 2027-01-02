package mutsumi_outbound.adapter.outboundgroup

// 被动健康档：熔断与打分**全部在读写时按传入时刻惰性求值**，不起任何定时器、
// 不驻留任何后台协程——满足"零后台空转协程"红线。
//
//   - 熔断：连续失败达 BreakerFailThreshold 次即开闸，下一次选路立刻跳过该节点
//     （毫秒级生效，因为判据是"此刻时刻 vs 开闸到期时刻"，不依赖任何轮询）；
//     开闸时长自 BreakerBaseOpenMs 起，半开探测再失败则翻倍，上限 BreakerMaxOpenMs。
//   - 半开：到期后只放行**一次**探测；探测成功即闭合，失败则按退避重新开闸。
//     探测授予带时间戳，若调用方丢失了结果（连接被丢弃等）超过一个基准窗口后
//     自动重新授予，避免节点被永久锁死。
//   - 打分：score = EWMA(往返延迟) + JitterWeight × EWMA(相邻样本偏差)。
//     均值低但抖动大的节点得分被抬起，从而让位给更稳的节点。
//   - 无样本时 score 返回 None，由调用方回落到 provider 的 LastDelayForTestUrl。
//
// 时刻一律由调用方传入（生产用 nowMs()，单测喂人造时刻），
// 这样"毫秒级熔断"可被确定性复现，而不是靠真机计时。

import std.collection.{ArrayList, HashMap}
import std.sync.Mutex

public let BreakerFailThreshold: Int64 = 3
public let BreakerBaseOpenMs: Int64 = 15000
public let BreakerMaxOpenMs: Int64 = 60000
public let EwmaAlpha: Float64 = 0.25
public let JitterWeight: Float64 = 0.5

class NodeHealth {
    var ewmaRtt: Float64 = 0.0
    var ewmaJitter: Float64 = 0.0
    var samples: Int64 = 0
    var consecutiveFailures: Int64 = 0
    var openUntilMs: Int64 = 0
    var openMs: Int64 = 0
    var probing: Bool = false
    var probeAtMs: Int64 = 0

    init() {
    }
}

public class PassiveHealthTracker {
    private let mu: Mutex
    private let nodes: HashMap<String, NodeHealth>
    private let failThreshold: Int64
    private let baseOpenMs: Int64
    private let maxOpenMs: Int64

    public init() {
        this.mu = Mutex()
        this.nodes = HashMap<String, NodeHealth>()
        this.failThreshold = BreakerFailThreshold
        this.baseOpenMs = BreakerBaseOpenMs
        this.maxOpenMs = BreakerMaxOpenMs
    }

    private func nodeOf(name: String): NodeHealth {
        let opt = nodes.get(name)
        if (opt.isSome()) {
            return opt.getOrThrow()
        }
        let n = NodeHealth()
        nodes.add(name, n)
        return n
    }

    private func availableLocked(name: String, at: Int64): Bool {
        let opt = nodes.get(name)
        if (opt.isNone()) {
            return true
        }
        let n = opt.getOrThrow()
        if (n.openUntilMs == 0) {
            return true
        }
        if (at < n.openUntilMs) {
            return false
        }
        // 半开：同一窗口内只放行一次探测
        if (n.probing && at - n.probeAtMs < baseOpenMs) {
            return false
        }
        n.probing = true
        n.probeAtMs = at
        return true
    }

    private func openUntilLocked(name: String): Int64 {
        let opt = nodes.get(name)
        if (opt.isNone()) {
            return 0
        }
        return opt.getOrThrow().openUntilMs
    }

    // recordSuccess：一次成功往返。闭合熔断器并把样本并入 EWMA。
    // 成功路径与时刻无关（无论何时成功都立即闭合），故不收时刻参数。
    public func recordSuccess(name: String, rttMs: Int64): Unit {
        mu.lock()
        let n = nodeOf(name)
        let rtt = Float64(rttMs)
        if (n.samples == 0) {
            n.ewmaRtt = rtt
            n.ewmaJitter = 0.0
        } else {
            var dev = rtt - n.ewmaRtt
            if (dev < 0.0) {
                dev = 0.0 - dev
            }
            n.ewmaJitter = (1.0 - EwmaAlpha) * n.ewmaJitter + EwmaAlpha * dev
            n.ewmaRtt = (1.0 - EwmaAlpha) * n.ewmaRtt + EwmaAlpha * rtt
        }
        n.samples += 1
        n.consecutiveFailures = 0
        n.probing = false
        n.openUntilMs = 0
        n.openMs = 0
        mu.unlock()
    }

    // recordFailure：一次失败/超时。达阈值即开闸；半开探测失败则退避翻倍。
    public func recordFailure(name: String, at: Int64): Unit {
        mu.lock()
        let n = nodeOf(name)
        n.consecutiveFailures += 1
        let wasProbing = n.probing
        n.probing = false
        if (wasProbing) {
            var next = n.openMs * 2
            if (next < baseOpenMs) {
                next = baseOpenMs
            }
            if (next > maxOpenMs) {
                next = maxOpenMs
            }
            n.openMs = next
            n.openUntilMs = at + next
        } else if (n.openUntilMs == 0 && n.consecutiveFailures >= failThreshold) {
            n.openMs = baseOpenMs
            n.openUntilMs = at + baseOpenMs
        }
        mu.unlock()
    }

    // available：该节点此刻能否参与选路（开闸期恒 false，到期转半开单次探测）。
    public func available(name: String, at: Int64): Bool {
        mu.lock()
        let ok = availableLocked(name, at)
        mu.unlock()
        return ok
    }

    public func isOpen(name: String, at: Int64): Bool {
        mu.lock()
        let u = openUntilLocked(name)
        mu.unlock()
        return u != 0 && at < u
    }

    public func openUntil(name: String): Int64 {
        mu.lock()
        let u = openUntilLocked(name)
        mu.unlock()
        return u
    }

    public func failureCount(name: String): Int64 {
        mu.lock()
        var out: Int64 = 0
        let opt = nodes.get(name)
        if (opt.isSome()) {
            out = opt.getOrThrow().consecutiveFailures
        }
        mu.unlock()
        return out
    }

    // score：EWMA 延迟 + 权重 × EWMA 抖动；无样本返回 None。
    public func score(name: String): Option<Float64> {
        mu.lock()
        var out: Option<Float64> = None
        let opt = nodes.get(name)
        if (opt.isSome()) {
            let n = opt.getOrThrow()
            if (n.samples > 0) {
                out = Some(n.ewmaRtt + JitterWeight * n.ewmaJitter)
            }
        }
        mu.unlock()
        return out
    }

    // filterAvailable：按入参顺序返回此刻可选的节点名；**全部熔断时退化为
    // 开闸最早到期的那一个**，绝不返回空数组（避免上层拿到空集后越界/NPE）。
    public func filterAvailable(names: Array<String>, at: Int64): Array<String> {
        mu.lock()
        let keep = ArrayList<String>()
        for (n in names) {
            if (availableLocked(n, at)) {
                keep.add(n)
            }
        }
        var out = keep.toArray()
        if (out.size == 0 && names.size > 0) {
            var best = names[0]
            var bestUntil = openUntilLocked(best)
            for (n in names[1..names.size]) {
                let u = openUntilLocked(n)
                if (u < bestUntil) {
                    best = n
                    bestUntil = u
                }
            }
            out = [best]
        }
        mu.unlock()
        return out
    }

    public func clear(): Unit {
        mu.lock()
        nodes.clear()
        mu.unlock()
    }

    public func size(): Int64 {
        mu.lock()
        let n = nodes.size
        mu.unlock()
        return n
    }
}
