// DNS Resolver 主实现（对照 mihomo dns/resolver.go）
package mutsumi_core.dns

import mutsumi_base.common.arc
import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.lru
import mutsumi_base.common.netip
import mutsumi_base.common.singleflight
import mutsumi_core.common
import mutsumi_core.component.resolver
import mutsumi_core.component.trie
import mutsumi_contract.constant
import mutsumi_log.log
import std.collection.{ArrayList, HashMap}
import std.sync.{AtomicInt64, Mutex}
import std.time.DateTime

// SWR 乐观缓存参数：仅正缓存可在 TTL 到期后最多 3600s 宽限窗内乐观返回；
// 后台异步刷新按 (小写域名, Qtype) 去重，最多 32 个并发在途刷新，零空闲常驻协程。
let swrGraceWindowMs: Int64 = 3600_000
let swrStaleTtl: UInt32 = 2
let swrMaxConcurrentRefresh: Int64 = 32

// RetryCounter 对照 Go exchangeWithoutCache 闭包捕获 var retryNum：
// Cangjie lambda 不能捕获 var，用类容器持有可变计数
class RetryCounter {
    private var n: Int64 = 0

    public func next(): Int64 {
        let v = n
        n += 1
        return v
    }
}

// LruDnsCache 用 LruCache 适配 DnsCache 接口
public class LruDnsCache <: DnsCache {
    public let cache: lru.LruCache<String, dnsmsg.Msg>

    public init(cache: lru.LruCache<String, dnsmsg.Msg>) {
        this.cache = cache
    }

    public func GetWithExpire(key: String): (Option<dnsmsg.Msg>, Option<DateTime>) {
        return cache.GetWithExpire(key)
    }

    public func SetWithExpire(key: String, value: dnsmsg.Msg, expire: DateTime): Unit {
        cache.SetWithExpire(key, value, expire)
    }

    public func Clear(): Unit {
        cache.Clear()
    }

    // PurgeExpired：逐键核对过期时刻，只删已过期项（在有效期内的条目一律保留）。
    public func PurgeExpired(): Int64 {
        let now = DateTime.now().toUnixTimeStamp()
        var dropped: Int64 = 0
        for ((k, _) in cache.Entries()) {
            let (v, exp) = cache.GetWithExpire(k)
            if (v.isNone()) {
                continue
            }
            match (exp) {
                case Some(e) =>
                    if (e.toUnixTimeStamp() <= now) {
                        cache.Delete(k)
                        dropped += 1
                    }
                case None => ()
            }
        }
        return dropped
    }
}

// ArcDnsCache 用 ARC 适配 DnsCache 接口
public class ArcDnsCache <: DnsCache {
    public let cache: arc.ARC<String, dnsmsg.Msg>

    public init(cache: arc.ARC<String, dnsmsg.Msg>) {
        this.cache = cache
    }

    public func GetWithExpire(key: String): (Option<dnsmsg.Msg>, Option<DateTime>) {
        return cache.GetWithExpire(key)
    }

    public func SetWithExpire(key: String, value: dnsmsg.Msg, expire: DateTime): Unit {
        cache.SetWithExpire(key, value, expire)
    }

    public func Clear(): Unit {
        cache.Clear()
    }

    // ARC 只暴露整体 Clear，没有逐键删除接口：非 aggressive 收缩下不误伤在有效期内的条目，
    // 故返回 0（整体清空只在 Resolvers 的 aggressive 档走 ClearCache）。
    public func PurgeExpired(): Int64 {
        return 0
    }
}

// Resolver DNS 解析器（对照 Go *Resolver，实现 resolver.Resolver 接口）
public class Resolver <: resolver.Resolver & resolver.PrimaryIPv4Resolver {
    let ipv6: Bool
    let ipv6TimeoutMs: Int64
    public let mainClients: Array<DnsClient>
    private var fallback: Option<Array<DnsClient>> = None
    private var fallbackDomainFilters: Array<constant.DomainMatcher> = Array<constant.DomainMatcher>()
    private var fallbackIPFilters: Array<constant.IpMatcher> = Array<constant.IpMatcher>()
    private var fallbackLazyQuery: Bool = false
    let group: singleflight.Group<Option<dnsmsg.Msg>> = singleflight.Group<Option<dnsmsg.Msg>>()
    let cache: DnsCache
    let cacheGen: AtomicInt64 = AtomicInt64(0)
    private let swrLock: Mutex = Mutex()
    let swrInFlight: HashMap<String, (Int64, () -> Unit)> = HashMap<String, (Int64, () -> Unit)>()
    private let swrSeq: AtomicInt64 = AtomicInt64(0)
    private var policy: Array<DnsPolicy> = Array<DnsPolicy>()
    var defaultResolver: Option<Resolver> = None

    public init(
        mainClients!: Array<DnsClient>,
        cache!: DnsCache,
        ipv6!: Bool = false,
        ipv6TimeoutMs!: Int64 = 0,
        policy!: Array<DnsPolicy> = Array<DnsPolicy>(),
    ) {
        this.ipv6 = ipv6
        this.ipv6TimeoutMs = ipv6TimeoutMs
        this.mainClients = mainClients
        this.cache = cache
        this.policy = policy
    }

    // setPolicy/setFallback 供 NewResolver 组装（对照 Go 直接赋值字段）
    public func setPolicy(policy: Array<DnsPolicy>): Unit {
        this.policy = policy
    }

    public func getPolicy(): Array<DnsPolicy> {
        return policy
    }

    public func setFallback(
        fallback: Array<DnsClient>,
        ipFilters: Array<constant.IpMatcher>,
        domainFilters: Array<constant.DomainMatcher>,
        lazyQuery: Bool,
    ): Unit {
        this.fallback = Some(fallback)
        this.fallbackIPFilters = ipFilters
        this.fallbackDomainFilters = domainFilters
        this.fallbackLazyQuery = lazyQuery
    }

    public func LookupIPPrimaryIPv4(ctx: context.Context, host: String): (Array<netip.Addr>, Option<Exception>) {
        if (!this.ipv6) {
            return lookupIP(ctx, host, dnsmsg.TypeA)
        }
        let (v6Ctx, v6Cancel) = context.WithCancel(ctx)
        let ch = AsyncResult<Array<netip.Addr>>()
        spawn {
            match (lookupIP(v6Ctx, host, dnsmsg.TypeAAAA)) {
                case (ips, None) =>
                    ch.set(ips)
                case (_, Some(_)) =>
                    ch.close()
            }
        }

        let (ips, err) = lookupIP(ctx, host, dnsmsg.TypeA)
        if (err.isNone()) {
            v6Cancel()
            return (ips, None)
        }

        let ipOpt = ch.wait()
        v6Cancel()
        match (ipOpt) {
            case Some(ip) =>
                return (ip, None)
            case None =>
                return (Array<netip.Addr>(), Some(resolver.ErrIPNotFound()))
        }
    }

    public func LookupIP(ctx: context.Context, host: String): (Array<netip.Addr>, Option<Exception>) {
        if (!this.ipv6) {
            return lookupIP(ctx, host, dnsmsg.TypeA)
        }
        let (v6Ctx, v6Cancel) = context.WithCancel(ctx)
        let ch = AsyncResult<Array<netip.Addr>>()
        spawn {
            match (lookupIP(v6Ctx, host, dnsmsg.TypeAAAA)) {
                case (ips, None) =>
                    ch.set(ips)
                case (_, Some(_)) =>
                    ch.close()
            }
        }

        let (ips, err) = lookupIP(ctx, host, dnsmsg.TypeA)
        let waitIPv6 = if (ipv6TimeoutMs > 0) {
            Duration.millisecond * ipv6TimeoutMs
        } else {
            Duration.millisecond * 100
        }
        let (ipv6sOpt, ended) = ch.waitTimeout(waitIPv6)
        v6Cancel()
        if (!ended) {
            if (ips.size == 0 && err.isSome()) {
                return (Array<netip.Addr>(), err)
            }
            return (ips, None)
        }
        match (ipv6sOpt) {
            case Some(ipv6s) =>
                // ips = append(ips, ipv6s...)
                let out = ArrayList<netip.Addr>()
                for (ip in ips) {
                    out.add(ip)
                }
                for (ip in ipv6s) {
                    out.add(ip)
                }
                return (out.toArray(), None)
            case None =>
                if (err.isSome()) {
                    return (Array<netip.Addr>(), Some(resolver.ErrIPNotFound()))
                }
                return (ips, None)
        }
    }

    // LookupIPv4 request with TypeA
    public func LookupIPv4(ctx: context.Context, host: String): (Array<netip.Addr>, Option<Exception>) {
        return lookupIP(ctx, host, dnsmsg.TypeA)
    }

    // LookupIPv6 request with TypeAAAA
    public func LookupIPv6(ctx: context.Context, host: String): (Array<netip.Addr>, Option<Exception>) {
        return lookupIP(ctx, host, dnsmsg.TypeAAAA)
    }

    func shouldIPFallback(ip: netip.Addr): Bool {
        for (filter in fallbackIPFilters) {
            if (filter.MatchIp(ip)) {
                return true
            }
        }
        return false
    }

    public func ResolveECH(ctx: context.Context, host: String): (Array<UInt8>, Option<Exception>) {
        let query = dnsmsg.Msg()
        query.SetQuestion(dnsmsg.Fqdn(host), dnsmsg.TypeHTTPS)

        let (msgOpt, err) = ExchangeContext(ctx, query)
        if (err.isSome()) {
            return (Array<UInt8>(), err)
        }
        match (msgOpt) {
            case Some(msg) =>
                for (rr in msg.Answer) {
                    match (rr) {
                        case resource: dnsmsg.HTTPS =>
                            for (value in resource.Value) {
                                match (value) {
                                    case echConfig: dnsmsg.SVCBECHConfig =>
                                        return (echConfig.ECH, None)
                                    case _ =>
                                        ()
                                }
                            }
                        case _ =>
                            ()
                    }
                }
            case None =>
                ()
        }
        return (Array<UInt8>(), Some(Exception("no ECH config found in DNS records")))
    }

    // ExchangeContext 带缓存的批量 DNS 请求
    public func ExchangeContext(ctx: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        if (m.Question.size == 0) {
            return (None, Some(Exception("should have one question at least")))
        }
        let (msgOpt, err, continueFetch) = exchangeContextImpl(ctx, m)
        // 对照 Go defer：continueFetch 或 ctx 超时/取消时后台刷新缓存
        if (continueFetch || isDeadlineOrCanceled(err)) {
            let r = this
            let genSnapshot = cacheGen.load()
            spawn {
                let (bctx, cancel) = context.WithTimeout(context.Background(), Duration.millisecond * resolver.DefaultDNSTimeout)
                let _ = r.exchangeWithoutCache(bctx, m, expectedGen: Some(genSnapshot)) // ignore result, just for putMsgToCache
                cancel()
            }
        }
        return (msgOpt, err)
    }

    private func exchangeContextImpl(ctx: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>, Bool) {
        let q = m.Question[0]
        let domain = msgToDomain(m)
        let (msgOpt, expireTime) = getMsgFromCache(cache, q)
        match (msgOpt) {
            case Some(msg) =>
                let now = nowMs()
                let expireMs = match (expireTime) {
                    case Some(t) =>
                        t.toUnixTimeStamp().toMilliseconds()
                    case None =>
                        0
                }
                log.Debugln("[DNS] cache hit ${domain} --> ${msgToLogString(msg)}, expire at unix ${expireMs / 1000}")
                if (expireMs < now) {
                    // 仅正缓存且处于 SWR 宽限窗内才立即乐观返回旧记录；
                    // 负缓存（NXDOMAIN/NODATA/SERVFAIL）与超宽限窗缓存一律同步走上游。
                    let isPositive = msg.Rcode == dnsmsg.RcodeSuccess && msg.Answer.size > 0
                    let age = now - expireMs
                    if (isPositive && age <= swrGraceWindowMs) {
                        setMsgTTL(msg, swrStaleTtl)
                        scheduleSWRRefresh(q, m)
                        return (Some(msg), None, false)
                    }
                    let (mm, err) = exchangeWithoutCache(ctx, m)
                    return (mm, err, false)
                }
                // updating TTL by subtracting common delta time from each DNS record
                updateMsgTTL(msg, UInt32((expireMs - now) / 1000))
                return (Some(msg), None, false)
            case None =>
                let (mm, err) = exchangeWithoutCache(ctx, m)
                return (mm, err, false)
        }
    }

    private func swrKeyOf(q: dnsmsg.Question): String {
        return "${q.Name.toAsciiLower()}|${q.Qtype}"
    }

    private func scheduleSWRRefresh(q: dnsmsg.Question, m: dnsmsg.Msg): Unit {
        let swrKey = swrKeyOf(q)
        let gen = cacheGen.load()
        let token = swrSeq.fetchAdd(1) + 1
        swrLock.lock()
        if (swrInFlight.contains(swrKey) || Int64(swrInFlight.size) >= swrMaxConcurrentRefresh) {
            swrLock.unlock()
            return
        }
        let (bctx, cancel) = context.WithTimeout(context.Background(), Duration.millisecond * resolver.DefaultDNSTimeout)
        swrInFlight[swrKey] = (token, cancel)
        swrLock.unlock()
        let r = this
        spawn {
            let _ = r.exchangeWithoutCache(bctx, m, expectedGen: Some(gen))
            cancel()
            r.swrLock.lock()
            if (let Some(entry) <- r.swrInFlight.get(swrKey)) {
                if (entry[0] == token) {
                    r.swrInFlight.remove(swrKey)
                }
            }
            r.swrLock.unlock()
        }
    }

    private func cancelSWRRefreshes(): Unit {
        let cancels = ArrayList<() -> Unit>()
        swrLock.lock()
        for ((_, entry) in swrInFlight) {
            cancels.add(entry[1])
        }
        swrInFlight.clear()
        swrLock.unlock()
        for (c in cancels) {
            c()
        }
    }

    // exchangeWithoutCache 不查缓存的批量 DNS 请求；expectedGen 显式传入发起时快照，
    // 防止异步 worker 晚于 Reset/Clear 才读取 cacheGen 而把旧请求结果写进新代际缓存。
    func exchangeWithoutCache(ctx: context.Context, m: dnsmsg.Msg, expectedGen!: Option<Int64> = None): (Option<dnsmsg.Msg>, Option<Exception>) {
        let q = m.Question[0]
        let key = dnsCacheKey(q)
        let gen = match (expectedGen) {
            case Some(g) => g
            case None => cacheGen.load()
        }
        let retryMax: Int64 = 3
        let retry = RetryCounter()
        let r = this
        let fn: () -> (Option<dnsmsg.Msg>, Option<Exception>) = { =>
            // reset timeout in singleflight
            let (ictx, cancel) = context.WithTimeout(context.Background(), Duration.millisecond * resolver.DefaultDNSTimeout)
            let (result, cacheUse, exErr) = r.exchangeOnce(ictx, m, q)
            cancel()
            if (exErr.isSome()) {
                // 错误路径：借 Msg.Opcode 携带 retryNum（对照 Go）
                let carrier = dnsmsg.Msg()
                carrier.Opcode = retry.next()
                return (Some(carrier), exErr)
            }
            if (cacheUse && gen == r.cacheGen.load()) {
                match (result) {
                    case Some(rm) =>
                        putMsgToCache(r.cache, q, rm)
                    case None =>
                        ()
                }
            }
            return (result, None)
        }

        let ch = group.DoChan(key, fn)

        // 对照 Go select{<-ch, <-ctx.Done()}：轮询取数；ctx 到期时先尝试即时取数，
        // 取不到则启动后台重试监视器并返回 ctx.Err()
        var resultOpt = ch.tryRemove()
        while (resultOpt.isNone()) {
            if (ctx.Done()) {
                resultOpt = ch.tryRemove()
                if (resultOpt.isNone()) {
                    spawn { // start a retrying monitor in background
                        // dequeue() 阻塞直到 singleflight 出结果
                        let result = ch.remove()
                        let shared = result.Shared
                        if (result.Err.isSome() && !shared && gen == r.cacheGen.load()) {
                            match (result.Val) {
                                case Some(Some(carrier)) =>
                                    if (carrier.Opcode < retryMax) {
                                        r.group.DoChan(key, fn)
                                    }
                                case _ =>
                                    ()
                            }
                        }
                    }
                    return (None, ctx.Err())
                }
                break
            }
            resultOpt = ch.remove(Duration.millisecond * 50)
        }

        let result = resultOpt.getOrThrow()
        let shared = result.Shared
        if (result.Err.isSome() && !shared && gen == r.cacheGen.load()) {
            match (result.Val) {
                case Some(Some(carrier)) =>
                    if (carrier.Opcode < retryMax) { // retry
                        group.DoChan(key, fn)
                    }
                case _ =>
                    ()
            }
        }

        if (result.Err.isNone()) {
            match (result.Val) {
                case Some(Some(msg)) =>
                    if (shared) {
                        return (Some(msg.Copy()), None)
                    }
                    return (Some(msg), None)
                case _ =>
                    return (None, None)
            }
        }
        return (None, result.Err)
    }

    private func exchangeOnce(ctx: context.Context, m: dnsmsg.Msg, q: dnsmsg.Question): (Option<dnsmsg.Msg>, Bool, Option<Exception>) {
        let isIPReq = isIPRequest(q)
        if (isIPReq) {
            let (msg, err) = ipExchange(ctx, m)
            return (msg, true, err)
        }
        match (matchPolicy(m)) {
            case Some(matched) =>
                return batchExchange(ctx, matched, m)
            case None =>
                return batchExchange(ctx, mainClients, m)
        }
    }

    func matchPolicy(m: dnsmsg.Msg): Option<Array<DnsClient>> {
        if (policy.size == 0) {
            return None
        }

        let domain = msgToDomain(m)
        if (domain == "") {
            return None
        }

        for (p in policy) {
            match (p.Match(domain)) {
                case Some(clients) =>
                    if (clients.size > 0) {
                        return Some(clients)
                    }
                case None =>
                    ()
            }
        }
        return None
    }

    func shouldOnlyQueryFallback(m: dnsmsg.Msg): Bool {
        match (fallback) {
            case None =>
                return false
            case Some(_) =>
                ()
        }
        if (fallbackDomainFilters.size == 0) {
            return false
        }

        let domain = msgToDomain(m)
        if (domain == "") {
            return false
        }

        for (df in fallbackDomainFilters) {
            if (df.MatchDomain(domain)) {
                return true
            }
        }
        return false
    }

    func ipExchange(ctx: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        match (matchPolicy(m)) {
            case Some(matched) =>
                match (asyncExchange(ctx, matched, m).wait()) {
                    case Some(res) =>
                        return (res.Msg, res.Err)
                    case None =>
                        return (None, None)
                }
            case None =>
                ()
        }

        let onlyFallback = shouldOnlyQueryFallback(m)
        if (onlyFallback) {
            match (fallback) {
                case Some(fb) =>
                    match (asyncExchange(ctx, fb, m).wait()) {
                        case Some(res) =>
                            return (res.Msg, res.Err)
                        case None =>
                            return (None, None)
                    }
                case None =>
                    ()
            }
        }

        let msgCh = asyncExchange(ctx, mainClients, m)

        match (fallback) {
            case None =>
                // directly return if no fallback servers are available
                match (msgCh.wait()) {
                    case Some(res) =>
                        return (res.Msg, res.Err)
                    case None =>
                        return (None, None)
                }
            case Some(_) =>
                ()
        }

        var fallbackMsg: Option<AsyncResult<ExchangeResult>> = None
        var fbCancel: Option<() -> Unit> = None
        if (!fallbackLazyQuery) {
            let (fbCtx, cancel) = context.WithCancel(ctx)
            fbCancel = Some(cancel)
            fallbackMsg = Some(asyncExchange(fbCtx, fallback.getOrThrow(), m))
        }
        let resOpt = msgCh.wait()
        match (resOpt) {
            case Some(res) =>
                if (res.Err.isNone()) {
                    match (res.Msg) {
                        case Some(rm) =>
                            let ips = msgToIP(rm)
                            if (ips.size != 0) {
                                var shouldNotFallback = true
                                for (ip in ips) {
                                    if (shouldIPFallback(ip)) {
                                        shouldNotFallback = false
                                        break
                                    }
                                }
                                if (shouldNotFallback) {
                                    if (let Some(cancel) <- fbCancel) {
                                        cancel()
                                    }
                                    return (res.Msg, res.Err) // no need to wait for fallback result
                                }
                            }
                        case None =>
                            ()
                    }
                }
            case None =>
                ()
        }

        if (fallbackMsg.isNone()) {
            fallbackMsg = Some(asyncExchange(ctx, fallback.getOrThrow(), m))
        }
        let fbRes = fallbackMsg.getOrThrow().wait()
        if (let Some(cancel) <- fbCancel) {
            cancel()
        }
        match (fbRes) {
            case Some(res) =>
                return (res.Msg, res.Err)
            case None =>
                return (None, None)
        }
    }

    func lookupIP(ctx: context.Context, host: String, dnsType: UInt16): (Array<netip.Addr>, Option<Exception>) {
        match (netip.ParseAddr(host)) {
            case Some(ip0) =>
                let ip = ip0.Unmap()
                let isIPv4 = ip.Is4()
                if (dnsType == dnsmsg.TypeAAAA && !isIPv4) {
                    return ([ip], None)
                } else if (dnsType == dnsmsg.TypeA && isIPv4) {
                    return ([ip], None)
                } else {
                    return (Array<netip.Addr>(), Some(resolver.ErrIPVersion()))
                }
            case None =>
                ()
        }

        let query = dnsmsg.Msg()
        query.SetQuestion(dnsmsg.Fqdn(host), dnsType)

        let (msgOpt, err) = ExchangeContext(ctx, query)
        if (err.isSome()) {
            return (Array<netip.Addr>(), err)
        }
        match (msgOpt) {
            case Some(msg) =>
                let ips = msgToIP(msg)
                if (ips.size == 0) {
                    return (Array<netip.Addr>(), Some(resolver.ErrIPNotFound()))
                }
                return (ips, None)
            case None =>
                return (Array<netip.Addr>(), Some(resolver.ErrIPNotFound()))
        }
    }

    func asyncExchange(ctx: context.Context, clients: Array<DnsClient>, msg: dnsmsg.Msg): AsyncResult<ExchangeResult> {
        let ch = AsyncResult<ExchangeResult>()
        spawn {
            let (res, _, err) = batchExchange(ctx, clients, msg)
            ch.set(ExchangeResult(res, err))
        }
        return ch
    }

    // Invalid 表示该 resolver 是否可用
    public func Invalid(): Bool {
        return mainClients.size > 0
    }

    public func ClearCache(): Unit {
        let _ = cacheGen.fetchAdd(1)
        cancelSWRRefreshes()
        cache.Clear()
    }

    // PurgeExpiredCache：只丢已过期缓存条目（退后台收缩钩子用）；
    // aggressive 时同时取消在途 SWR 预取——预取是非必需的后台刷新，退后台后无人消费。
    public func PurgeExpiredCache(aggressive: Bool): Int64 {
        if (aggressive) {
            cancelSWRRefreshes()
        }
        return cache.PurgeExpired()
    }

    public func ResetConnection(): Unit {
        // 网络已变：先递增缓存代次、取消在途 SWR 刷新并清缓存与 in-flight，立即作废 stale，
        // 防止旧网络在途响应污染新缓存；再 reset client，避免新查询加入旧死等。
        let _ = cacheGen.fetchAdd(1)
        cancelSWRRefreshes()
        cache.Clear()
        group.Reset()
        for (c in mainClients) {
            c.ResetConnection()
        }
        match (fallback) {
            case Some(fb) =>
                for (c in fb) {
                    c.ResetConnection()
                }
            case None =>
                ()
        }
        match (defaultResolver) {
            case Some(dr) =>
                dr.ResetConnection()
            case None =>
                ()
        }
        // 再清一次：reset 期间启动的查询可能仍持用旧连接，reset 之后的请求不得加入它。
        group.Reset()
    }
}

func isDeadlineOrCanceled(err: Option<Exception>): Bool {
    match (err) {
        case Some(e) =>
            return context.IsContextCanceledOrDeadline(e)
        case None =>
            return false
    }
}

// NameServer DNS 服务器配置（对照 Go NameServer）
public struct NameServer {
    public let Net: String
    public let Addr: String
    public let ProxyAdapter: Option<constant.ProxyAdapter>
    public let ProxyName: String
    public let Params: HashMap<String, String>
    public let PreferH3: Bool

    public init(
        net!: String,
        addr!: String,
        proxyAdapter!: Option<constant.ProxyAdapter> = None,
        proxyName!: String = "",
        params!: HashMap<String, String> = HashMap<String, String>(),
        preferH3!: Bool = false,
    ) {
        Net = net
        Addr = addr
        ProxyAdapter = proxyAdapter
        ProxyName = proxyName
        Params = params
        PreferH3 = preferH3
    }

    // Equal 全字段相等比较。
    // 差异：Cangjie 无法比较接口实例，ProxyAdapter 按 Name() 比较（代理名实践唯一）。
    public func Equal(ns2: NameServer): Bool {
        return this.Net == ns2.Net &&
            this.Addr == ns2.Addr &&
            adapterName(this.ProxyAdapter) == adapterName(ns2.ProxyAdapter) &&
            this.ProxyName == ns2.ProxyName &&
            mapsEqual(this.Params, ns2.Params) &&
            this.PreferH3 == ns2.PreferH3
    }

    // transportEqual 报告两个 NameServer 是否共享同一裸传输、可复用同一 client。
    // 除 wrapper-only 参数外全比较（双向 paramsEqual）。
    public func transportEqual(ns2: NameServer): Bool {
        return this.Net == ns2.Net &&
            this.Addr == ns2.Addr &&
            adapterName(this.ProxyAdapter) == adapterName(ns2.ProxyAdapter) &&
            this.ProxyName == ns2.ProxyName &&
            this.PreferH3 == ns2.PreferH3 &&
            paramsEqual(this.Params, ns2.Params) &&
            paramsEqual(ns2.Params, this.Params)
    }
}

func adapterName(a: Option<constant.ProxyAdapter>): String {
    match (a) {
        case Some(p) =>
            return p.Name()
        case None =>
            return ""
    }
}

func mapsEqual(a: HashMap<String, String>, b: HashMap<String, String>): Bool {
    if (a.size != b.size) {
        return false
    }
    for ((k, v) in a) {
        if ((b.get(k) ?? "") != v) {
            return false
        }
    }
    return true
}

func paramsEqual(a: HashMap<String, String>, b: HashMap<String, String>): Bool {
    for ((k, v) in a) {
        if (isWrapperOnlyParam(k)) {
            continue
        }
        match (b.get(k)) {
            case Some(bv) =>
                if (bv != v) {
                    return false
                }
            case None =>
                return false
        }
    }
    return true
}

// Policy DNS 分流策略条目（对照 Go Policy）
public struct Policy {
    public let Domain: String
    public let Matcher: Option<constant.DomainMatcher>
    public let NameServers: Array<NameServer>

    public init(domain!: String, matcher!: Option<constant.DomainMatcher>, nameServers!: Array<NameServer>) {
        Domain = domain
        Matcher = matcher
        NameServers = nameServers
    }
}

// Config Resolver 构造配置（对照 Go Config）
public struct Config {
    public var Main: Array<NameServer> = Array<NameServer>()
    public var Fallback: Array<NameServer> = Array<NameServer>()
    public var Default: Array<NameServer> = Array<NameServer>()
    public var ProxyServer: Array<NameServer> = Array<NameServer>()
    public var DirectServer: Array<NameServer> = Array<NameServer>()
    public var DirectFollowPolicy: Bool = false
    public var IPv6: Bool = false
    public var IPv6Timeout: Int64 = 0 // 毫秒
    public var FallbackIPFilter: Array<constant.IpMatcher> = Array<constant.IpMatcher>()
    public var FallbackDomainFilter: Array<constant.DomainMatcher> = Array<constant.DomainMatcher>()
    public var FallbackLazyQuery: Bool = false
    // 成员名避开类型名 Policy（Cangjie 同名遮蔽）
    public var Policies: Array<Policy> = Array<Policy>()
    public var ProxyServerPolicies: Array<Policy> = Array<Policy>()
    public var CacheAlgorithm: String = ""
    public var CacheMaxSize: Int64 = 0

    public init() {
    }

    // newCache 构造 DNS 消息缓存（CacheMaxSize <= 0 → 4096；"arc"→ARC 否则 Lru+WithStale）
    public func newCache(): DnsCache {
        var size = CacheMaxSize
        if (size <= 0) {
            size = 4096
        }
        if (CacheAlgorithm == "arc") {
            return ArcDnsCache(arc.ARC<String, dnsmsg.Msg>([
                arc.WithSize<String, dnsmsg.Msg>(size),
                arc.WithStale<String, dnsmsg.Msg>(true),
            ]))
        }
        return LruDnsCache(lru.LruCache<String, dnsmsg.Msg>([
            lru.WithSize<String, dnsmsg.Msg>(size),
            lru.WithStale<String, dnsmsg.Msg>(true),
        ]))
    }
}

// Resolvers 三路 resolver 聚合（对照 Go Resolvers）
public class Resolvers {
    public let MainResolver: Resolver
    public let ProxyResolver: Option<Resolver>
    public let DirectResolver: Option<Resolver>

    public init(mainResolver: Resolver, proxyResolver: Option<Resolver>, directResolver: Option<Resolver>) {
        MainResolver = mainResolver
        ProxyResolver = proxyResolver
        DirectResolver = directResolver
        // 注册退后台收缩钩子：同名覆盖，热重载重建 Resolvers 时不会堆钩子。
        let m = mainResolver
        let p = proxyResolver
        let d = directResolver
        common.RegisterShrinkHook("dns", { aggressive: Bool =>
            var n = m.PurgeExpiredCache(aggressive)
            match (p) {
                case Some(r) => n += r.PurgeExpiredCache(aggressive)
                case None => ()
            }
            match (d) {
                case Some(r) => n += r.PurgeExpiredCache(aggressive)
                case None => ()
            }
            n
        })
    }

    public func PurgeExpiredCache(aggressive: Bool): Int64 {
        var n = MainResolver.PurgeExpiredCache(aggressive)
        match (ProxyResolver) {
            case Some(r) => n += r.PurgeExpiredCache(aggressive)
            case None => ()
        }
        match (DirectResolver) {
            case Some(r) => n += r.PurgeExpiredCache(aggressive)
            case None => ()
        }
        return n
    }

    public func ClearCache(): Unit {
        MainResolver.ClearCache()
        match (ProxyResolver) {
            case Some(r) =>
                r.ClearCache()
            case None =>
                ()
        }
        match (DirectResolver) {
            case Some(r) =>
                r.ClearCache()
            case None =>
                ()
        }
    }

    public func ResetConnection(): Unit {
        MainResolver.ResetConnection()
        match (ProxyResolver) {
            case Some(r) =>
                r.ResetConnection()
            case None =>
                ()
        }
        match (DirectResolver) {
            case Some(r) =>
                r.ResetConnection()
            case None =>
                ()
        }
    }
}

public func NewResolverFromClient(client: DnsClient): Resolver {
    return Resolver(
        mainClients: [client],
        cache: Config().newCache(),
        ipv6: true,
    )
}

// ClientCacheEntry/ClientTransformer 对照 Go NewResolver 内局部闭包
// cacheTransform 捕获 var nameServerCache：类容器持有可变缓存
class ClientCacheEntry {
    let ns: NameServer
    let client: DnsClient

    init(ns: NameServer, client: DnsClient) {
        this.ns = ns
        this.client = client
    }
}

class ClientTransformer {
    let defaultResolver: Option<resolver.Resolver>
    let entries = ArrayList<ClientCacheEntry>()

    init(defaultResolver: Option<resolver.Resolver>) {
        this.defaultResolver = defaultResolver
    }

    // transformServers 对照 Go cacheTransform：exact match 原样复用；
    // transportEqual 复用裸传输并 rewrap；否则 transform 全新构造
    func transformServers(nameservers: Array<NameServer>): Array<DnsClient> {
        let result = ArrayList<DnsClient>()
        for (ns in nameservers) {
            var exact: Option<DnsClient> = None
            var raw: Option<DnsClient> = None
            for (entry in entries) {
                if (entry.ns.Equal(ns)) {
                    exact = Some(entry.client) // exact match wins: reuse the wrapped client as-is
                    break
                }
                if (raw.isNone() && entry.ns.transportEqual(ns)) {
                    raw = Some(entry.client) // reusable raw transport; keep scanning for an exact match
                }
            }
            match (exact) {
                case Some(c) =>
                    result.add(c)
                    continue
                case None =>
                    ()
            }
            var dc: DnsClient
            match (raw) {
                case Some(r0) =>
                    dc = rewrapClient(r0, ns.Params) // reuse raw transport, re-wrap the client
                case None =>
                    // no reusable transport: build from scratch
                    let built = transform([ns], defaultResolver)
                    if (built.size == 0) {
                        continue
                    }
                    dc = built[0]
            }
            entries.add(ClientCacheEntry(ns, dc))
            result.add(dc)
        }
        return result.toArray()
    }
}

// PolicyBuilder 对照 Go makePolicy 局部闭包（triePolicy var 由类容器持有）
class PolicyBuilder {
    let transformer: ClientTransformer
    private var triePolicy: Option<trie.DomainTrie<Array<DnsClient>>> = None
    private let dnsPolicies = ArrayList<DnsPolicy>()

    init(transformer: ClientTransformer) {
        this.transformer = transformer
    }

    func insertPolicy(policy: Option<DnsPolicy>): Unit {
        match (triePolicy) {
            case Some(t) =>
                t.Optimize()
                dnsPolicies.add(DomainTriePolicy(t))
                triePolicy = None
            case None =>
                ()
        }
        match (policy) {
            case Some(p) =>
                dnsPolicies.add(p)
            case None =>
                ()
        }
    }

    func build(policies: Array<Policy>): Array<DnsPolicy> {
        for (policy in policies) {
            match (policy.Matcher) {
                case Some(matcher) =>
                    insertPolicy(Some(DomainMatcherPolicy(matcher, transformer.transformServers(policy.NameServers))))
                case None =>
                    if (triePolicy.isNone()) {
                        triePolicy = Some(trie.DomainTrie<Array<DnsClient>>())
                    }
                    match (triePolicy) {
                        case Some(t) =>
                            match (t.Insert(policy.Domain, transformer.transformServers(policy.NameServers))) {
                                case Some(err) =>
                                    log.Warnln("[DNS] skip invalid nameserver policy: ${err.toString()}")
                                case None =>
                                    ()
                            }
                        case None =>
                            ()
                    }
            }
        }
        insertPolicy(None)
        return dnsPolicies.toArray()
    }
}

// NewResolver 按配置构造三路 resolver（对照 Go NewResolver）
public func NewResolver(config: Config): Resolvers {
    let defaultResolver = Resolver(
        mainClients: transform(config.Default, None),
        cache: config.newCache(),
        ipv6TimeoutMs: config.IPv6Timeout,
    )

    let transformer = ClientTransformer(Some(defaultResolver))

    let r = Resolver(
        mainClients: transformer.transformServers(config.Main),
        cache: config.newCache(),
        ipv6: config.IPv6,
        ipv6TimeoutMs: config.IPv6Timeout,
        policy: PolicyBuilder(transformer).build(config.Policies),
    )
    r.defaultResolver = defaultResolver

    var proxyResolver: Option<Resolver> = None
    if (config.ProxyServer.size != 0) {
        proxyResolver = Some(
            Resolver(
                mainClients: transformer.transformServers(config.ProxyServer),
                cache: config.newCache(),
                ipv6: config.IPv6,
                ipv6TimeoutMs: config.IPv6Timeout,
                policy: PolicyBuilder(transformer).build(config.ProxyServerPolicies),
            )
        )
    }

    var directResolver: Option<Resolver> = None
    if (config.DirectServer.size != 0) {
        let dr = Resolver(
            mainClients: transformer.transformServers(config.DirectServer),
            cache: config.newCache(),
            ipv6: config.IPv6,
            ipv6TimeoutMs: config.IPv6Timeout,
        )
        if (config.DirectFollowPolicy) {
            dr.setPolicy(r.getPolicy())
        }
        directResolver = Some(dr)
    }

    if (config.Fallback.size != 0) {
        r.setFallback(
            transformer.transformServers(config.Fallback),
            config.FallbackIPFilter,
            config.FallbackDomainFilter,
            config.FallbackLazyQuery,
        )
    }

    return Resolvers(r, proxyResolver, directResolver)
}
