package mutsumi_outbound.adapter.outboundgroup

// 对照 mihomo adapter/outboundgroup/urltest.go。
// 差异：
//   - Go 内嵌 GroupBase → Cangjie 类继承；错误契约 throw；
//   - fastNode C.Proxy 可空 → Option<constant.Proxy>；
//   - tolerance 比较 UInt16 相加溢出（Cangjie UInt16 + 抛异常）→ UInt32
//     域比较（0xffff + 0xffff < UInt32 max，无回绕差异）；
//   - NewURLTest 的 emptyFallback nil 检查：参数非 Option，由
//     ParseProxyGroup 前置保证非空（对照 Go 非空路径）。

import std.collection.{ArrayList, HashMap}

import mutsumi_contract.common.callback
import mutsumi_base.common.context
import mutsumi_schema.common.json
import mutsumi_schema.common.json.Tag
import mutsumi_base.common.net
import mutsumi_base.common.singledo
import mutsumi_base.common.utils
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P

public class URLTestOption {
    @Tag["tolerance,omitempty"]
    public var Tolerance: UInt16 = UInt16(0)

    public init() {
    }
}

public class URLTest <: GroupBase & ProxyGroup & SelectAble {
    private var selectedV: String
    private let testUrlV: String
    private let expectedStatusV: String
    private let toleranceV: UInt16
    private let disableUDPV: Bool
    private var fastNodeV: Option<constant.Proxy> = None
    private let fastSingle: singledo.Single<constant.Proxy>

    init(option: GroupCommonOption, urlTestOption: URLTestOption, emptyFallback: constant.Proxy, providers: Array<P.ProxyProvider>) {
        super(groupBaseOptionFromCommon(option, constant.AdapterType.URLTest, emptyFallback, providers))
        this.selectedV = ""
        this.testUrlV = option.URL
        this.expectedStatusV = option.ExpectedStatus
        this.toleranceV = urlTestOption.Tolerance
        this.disableUDPV = option.DisableUDP
        this.fastSingle = singledo.NewSingle<constant.Proxy>(Duration.second * 10)
    }

    public func Now(): String {
        return fast(false).Name()
    }

    // Set implements SelectAble
    public func Set(name: String): Option<Exception> {
        for (proxy in GetProxies(false)) {
            if (proxy.Name() == name) {
                ForceSet(name)
                return None
            }
        }
        return Some(Exception("proxy not exist"))
    }

    // ForceSet implements SelectAble
    public func ForceSet(name: String): Unit {
        selectedV = name
        fastSingle.Reset()
    }

    // DialContext implements C.ProxyAdapter
    public override func DialContext(ctx: context.Context, metadata: constant.Metadata): constant.Conn {
        let proxy = fast(true)
        var c: constant.Conn
        let t0 = nowMs()
        try {
            c = proxy.DialContext(ctx, metadata)
        } catch (e: Exception) {
            if (noteDialFailure(proxy.Name())) {
                fastSingle.Reset()
            }
            onDialFailed(proxy.Type(), e, { => healthCheck() })
            throw e
        }
        noteDialSuccess(proxy.Name(), nowMs() - t0)
        c.AppendToChains(this)

        if (net.NeedHandshake(c)) {
            c = callback.NewFirstWriteCallBackConn(c, { err: Option<Exception> =>
                if (err.isNone()) {
                    onDialSuccess()
                } else {
                    if (noteDialFailure(proxy.Name())) {
                        fastSingle.Reset()
                    }
                    onDialFailed(proxy.Type(), err.getOrThrow(), { => healthCheck() })
                }
            })
        }

        return c
    }

    // ListenPacketContext implements C.ProxyAdapter
    public override func ListenPacketContext(ctx: context.Context, metadata: constant.Metadata): constant.PacketConn {
        let proxy = fast(true)
        let pc: constant.PacketConn
        let t0 = nowMs()
        try {
            pc = proxy.ListenPacketContext(ctx, metadata)
        } catch (e: Exception) {
            if (noteDialFailure(proxy.Name())) {
                fastSingle.Reset()
            }
            onDialFailed(proxy.Type(), e, { => healthCheck() })
            throw e
        }
        noteDialSuccess(proxy.Name(), nowMs() - t0)
        pc.AppendToChains(this)

        return pc
    }

    // Unwrap implements C.ProxyAdapter
    public override func Unwrap(_: constant.Metadata, touch: Bool): Option<constant.Proxy> {
        return Some(fast(touch))
    }

    // healthCheck：覆写 GroupBase.healthCheck（前后失效 fastSingle 缓存）。
    public override func healthCheck(): Unit {
        fastSingle.Reset()
        super.healthCheck()
        fastSingle.Reset()
    }

    // effScore：EWMA 延迟 + 抖动综合分；被动健康档尚无样本时回落到 provider 延迟。
    private func effScore(p: constant.Proxy): Float64 {
        let s = healthV.score(p.Name())
        if (s.isSome()) {
            return s.getOrThrow()
        }
        return Float64(p.LastDelayForTestUrl(testUrlV))
    }

    func fast(touch: Bool): constant.Proxy {
        let (elmOpt, _, shared) = fastSingle.Do({ =>
            let all = GetProxies(touch)
            // 熔断中的节点此刻不参与选路；全部熔断时退化为最早到期者（tracker 保证非空）。
            let proxies = breakerFilter(all, nowMs())
            if (selectedV != "") {
                for (proxy in proxies) {
                    if (!proxy.AliveForTestUrl(testUrlV)) {
                        continue
                    }
                    if (proxy.Name() == selectedV) {
                        fastNodeV = Some(proxy)
                        return (proxy, None)
                    }
                }
            }

            var fastP = proxies[0]
            var minScore = effScore(fastP)
            var fastNotExist = true

            for (proxy in proxies[1..proxies.size]) {
                if (fastNodeV.isSome() && proxy.Name() == fastNodeV.getOrThrow().Name()) {
                    fastNotExist = false
                }

                if (!proxy.AliveForTestUrl(testUrlV)) {
                    continue
                }

                let s = effScore(proxy)
                if (s < minScore) {
                    fastP = proxy
                    minScore = s
                }
            }
            // tolerance（综合分域比较；UInt16 相加会溢出，故不落回 UInt16 域）
            var keepFastNode = true
            if (fastNodeV.isNone()) {
                keepFastNode = false
            }
            if (fastNotExist) {
                keepFastNode = false
            }
            if (fastNodeV.isSome() && !fastNodeV.getOrThrow().AliveForTestUrl(testUrlV)) {
                keepFastNode = false
            }
            if (fastNodeV.isSome() &&
                effScore(fastNodeV.getOrThrow()) > minScore + Float64(toleranceV)) {
                keepFastNode = false
            }
            if (keepFastNode) {
                return (fastNodeV.getOrThrow(), None)
            }
            fastNodeV = Some(fastP)
            return (fastP, None)
        })
        if (shared && touch) { // a shared fastSingle.Do() may cause providers untouched, so we touch them again
            Touch()
        }

        return elmOpt.getOrThrow()
    }

    // SupportUDP implements C.ProxyAdapter
    public override func SupportUDP(): Bool {
        if (disableUDPV) {
            return false
        }
        return fast(false).SupportUDP()
    }

    // IsL3Protocol implements C.ProxyAdapter
    public override func IsL3Protocol(metadata: constant.Metadata): Bool {
        return fast(false).IsL3Protocol(metadata)
    }

    // WriteMapping implements 控制面 JSON 快路径（覆写 Base：分组不输出 id 键）
    public override func WriteMapping(m: json.JsonMapping): Unit {
        let all = ArrayList<String>()
        for (proxy in GetProxies(false)) {
            all.add(proxy.Name())
        }
        m.Put("type", Type().toString())
        m.Put("now", Now())
        m.Put("all", all)
        m.Put("testUrl", testUrlV)
        m.Put("expectedStatus", expectedStatusV)
        m.Put("fixed", selectedV)
        m.Put("hidden", Hidden())
        m.Put("icon", Icon())
        m.Put("emptyFallback", EmptyFallback().getOrThrow().Name())
    }

    // Providers implements ProxyGroup
    public func Providers(): Array<P.ProxyProvider> {
        return providersV
    }

    // Proxies implements ProxyGroup
    public func Proxies(): Array<constant.Proxy> {
        return GetProxies(false)
    }

    // URLTest implements ProxyGroup（覆写 GroupBase.URLTest：固定分组 testUrl）
    public override func URLTest(ctx: context.Context, _: String, expectedStatus: utils.IntRanges<UInt16>): (HashMap<String, UInt16>, Option<Exception>) {
        return super.URLTest(ctx, testUrlV, expectedStatus)
    }
}

// NewURLTest：构造 URLTest 分组（对照 Go；emptyFallback 由 ParseProxyGroup
// 前置保证非空）。
public func NewURLTest(option: GroupCommonOption, urlTestOption: URLTestOption, emptyFallback: constant.Proxy, providers: Array<P.ProxyProvider>): URLTest {
    return URLTest(option, urlTestOption, emptyFallback, providers)
}
