package mutsumi_core.dns

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.netip
import std.collection.ArrayList
import std.sync.{AtomicBool, AtomicInt64}
import std.time.{DateTime, MonoTime}
import std.unittest.*
import std.unittest.testmacro.*

class SwrMockClient <: DnsClient {
    public let calls: AtomicInt64 = AtomicInt64(0)
    public let delayMs: Int64
    public let waitRelease: AtomicBool
    public let released: AtomicBool = AtomicBool(true)
    public let firstIp: String
    public let nextIp: String

    public init(delayMs!: Int64 = 0, waitRelease!: Bool = false, firstIp!: String = "198.51.100.10", nextIp!: String = "198.51.100.20") {
        this.delayMs = delayMs
        this.waitRelease = AtomicBool(waitRelease)
        this.released.store(!waitRelease)
        this.firstIp = firstIp
        this.nextIp = nextIp
    }

    public func Address(): String {
        return "mock://swr"
    }

    public func ResetConnection(): Unit {}

    public func ExchangeContext(ctx: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        let n = calls.fetchAdd(1) + 1
        if (waitRelease.load()) {
            while (!released.load()) {
                if (ctx.Done()) {
                    return (None, ctx.Err())
                }
                sleep(Duration.millisecond * 5)
            }
        } else if (delayMs > 0) {
            sleep(Duration.millisecond * delayMs)
        }
        let q = m.Question[0]
        let resp = dnsmsg.Msg()
        resp.SetRcode(m, dnsmsg.RcodeSuccess)
        let rr = dnsmsg.A()
        rr.Hdr = dnsmsg.RR_Header(q.Name, dnsmsg.TypeA, dnsmsg.ClassINET, 300)
        let _ = n
        rr.A = netip.MustParseAddr(nextIp).AsSlice()
        resp.Answer.add(rr)
        return (Some(resp), None)
    }
}

func seedCacheExpire(cache: DnsCache, q: dnsmsg.Question, m: dnsmsg.Msg, expireDeltaMs: Int64): Unit {
    let exp = DateTime.fromUnixTimeStamp(Duration.millisecond * (nowMs() + expireDeltaMs))
    cache.SetWithExpire(dnsCacheKey(q), m, exp)
}

func makePositiveAnswer(name: String, qtype: UInt16, ip: String): dnsmsg.Msg {
    let m = makeQuestionMsg(name, qtype)
    m.SetRcode(m, dnsmsg.RcodeSuccess)
    let rr = dnsmsg.A()
    rr.Hdr = dnsmsg.RR_Header(m.Question[0].Name, dnsmsg.TypeA, dnsmsg.ClassINET, 300)
    rr.A = netip.MustParseAddr(ip).AsSlice()
    m.Answer.add(rr)
    return m
}

func firstARecordIp(m: dnsmsg.Msg): String {
    if (m.Answer.size == 0) {
        return ""
    }
    match (m.Answer[0] as dnsmsg.A) {
        case Some(a) =>
            let b = a.A
            if (b.size == 4) {
                return "${b[0]}.${b[1]}.${b[2]}.${b[3]}"
            }
            return ""
        case None =>
            return ""
    }
}

@Test
class DnsSwrTests {
    @TestCase
    func freshHitDoesNotQueryUpstream() {
        let mock = SwrMockClient()
        let r = Resolver(mainClients: [mock], cache: Config().newCache())
        let m = makeQuestionMsg("fresh.swr.example.", dnsmsg.TypeA)

        let (r1, e1) = r.ExchangeContext(context.Background(), m)
        @Expect(e1.isNone(), true)
        @Expect(firstARecordIp(r1.getOrThrow()), "198.51.100.20")
        let (r2, e2) = r.ExchangeContext(context.Background(), m)
        @Expect(e2.isNone(), true)
        @Expect(firstARecordIp(r2.getOrThrow()), "198.51.100.20")
        @Expect(mock.calls.load(), 1)
        sleep(Duration.millisecond * 60)
        @Expect(mock.calls.load(), 1)
    }

    @TestCase
    func stalePositiveReturnsUnder20msAndRefreshesOnce() {
        let mock = SwrMockClient(delayMs: 200)
        let cache = Config().newCache()
        let r = Resolver(mainClients: [mock], cache: cache)
        let m = makeQuestionMsg("swr-fast.example.", dnsmsg.TypeA)
        seedCacheExpire(cache, m.Question[0], makePositiveAnswer("swr-fast.example.", dnsmsg.TypeA, "192.0.2.44"), -5000)

        let t0 = MonoTime.now()
        let (res, err) = r.ExchangeContext(context.Background(), m)
        let us = (MonoTime.now() - t0).toMicroseconds()
        @Expect(err.isNone(), true)
        @Expect(firstARecordIp(res.getOrThrow()), "192.0.2.44")
        @Expect(us < 20_000, true)
        @Expect(res.getOrThrow().Answer[0].Header().Ttl, swrStaleTtl)

        var refreshed = false
        for (_ in 0..100) {
            sleep(Duration.millisecond * 20)
            let (cur, _) = r.ExchangeContext(context.Background(), m)
            if (let Some(cm) <- cur) {
                if (firstARecordIp(cm) == "198.51.100.20") {
                    refreshed = true
                    break
                }
            }
        }
        @Expect(refreshed, true)
        let callsAfter = mock.calls.load()
        let (again, _) = r.ExchangeContext(context.Background(), m)
        @Expect(firstARecordIp(again.getOrThrow()), "198.51.100.20")
        @Expect(mock.calls.load(), callsAfter)
    }

    @TestCase
    func twentyConcurrentStaleHitsTriggerSingleRefresh() {
        let mock = SwrMockClient(delayMs: 200)
        let cache = Config().newCache()
        let r = Resolver(mainClients: [mock], cache: cache)
        let m = makeQuestionMsg("herd.swr.example.", dnsmsg.TypeA)
        seedCacheExpire(cache, m.Question[0], makePositiveAnswer("herd.swr.example.", dnsmsg.TypeA, "192.0.2.77"), -1000)

        let slots = ArrayList<AsyncResult<String>>()
        for (_ in 0..20) {
            slots.add(AsyncResult<String>())
        }
        let gate = AtomicBool(false)
        let t0 = MonoTime.now()
        for (i in 0..20) {
            let slot = slots[i]
            let mm = m.Copy()
            spawn {
                while (!gate.load()) {
                    sleep(Duration.millisecond * 1)
                }
                let (res, _) = r.ExchangeContext(context.Background(), mm)
                slot.set(firstARecordIp(res.getOrThrow()))
            }
        }
        gate.store(true)
        var allOld = true
        for (slot in slots) {
            let (v, ended) = slot.waitTimeout(Duration.millisecond * 1000)
            if (!ended || (v ?? "") != "192.0.2.77") {
                allOld = false
            }
        }
        let elapsedMs = (MonoTime.now() - t0).toMilliseconds()
        @Expect(allOld, true)
        @Expect(elapsedMs < 200, true)

        var refreshed = false
        for (_ in 0..100) {
            sleep(Duration.millisecond * 20)
            let (cur, _) = r.ExchangeContext(context.Background(), m)
            if (let Some(cm) <- cur) {
                if (firstARecordIp(cm) == "198.51.100.20") {
                    refreshed = true
                    break
                }
            }
        }
        @Expect(refreshed, true)
        @Expect(mock.calls.load(), 1)
    }

    @TestCase
    func beyondGraceWindowFetchesSynchronously() {
        let mock = SwrMockClient(delayMs: 50)
        let cache = Config().newCache()
        let r = Resolver(mainClients: [mock], cache: cache)
        let m = makeQuestionMsg("expired-long.example.", dnsmsg.TypeA)
        seedCacheExpire(cache, m.Question[0], makePositiveAnswer("expired-long.example.", dnsmsg.TypeA, "192.0.2.88"), -(swrGraceWindowMs + 10_000))

        let t0 = MonoTime.now()
        let (res, err) = r.ExchangeContext(context.Background(), m)
        let elapsedMs = (MonoTime.now() - t0).toMilliseconds()
        @Expect(err.isNone(), true)
        @Expect(firstARecordIp(res.getOrThrow()), "198.51.100.20")
        @Expect(elapsedMs >= 40, true)
        @Expect(mock.calls.load(), 1)
    }

    @TestCase
    func cacheGenChangeDropsInFlightRefreshResult() {
        let mock = SwrMockClient(waitRelease: true, nextIp: "198.51.100.99")
        let cache = Config().newCache()
        let r = Resolver(mainClients: [mock], cache: cache)
        let m = makeQuestionMsg("gen-drop.example.", dnsmsg.TypeA)
        seedCacheExpire(cache, m.Question[0], makePositiveAnswer("gen-drop.example.", dnsmsg.TypeA, "192.0.2.99"), -5000)

        let (res, err) = r.ExchangeContext(context.Background(), m)
        @Expect(err.isNone(), true)
        @Expect(firstARecordIp(res.getOrThrow()), "192.0.2.99")
        var started = false
        for (_ in 0..100) {
            if (mock.calls.load() >= 1) {
                started = true
                break
            }
            sleep(Duration.millisecond * 5)
        }
        @Expect(started, true)
        sleep(Duration.millisecond * 30)

        r.ClearCache()
        @Expect(r.swrInFlight.size, 0)
        mock.released.store(true)
        sleep(Duration.millisecond * 250)

        let (cached, _) = cache.GetWithExpire(dnsCacheKey(m.Question[0]))
        @Expect(cached.isNone(), true)
        let callsAfterClear = mock.calls.load()
        @Expect(callsAfterClear, 1)
    }

    @TestCase
    func resetConnectionDropsSwrStaleAndRefresh() {
        let mock = SwrMockClient(waitRelease: true, nextIp: "198.51.100.66")
        let cache = Config().newCache()
        let r = Resolver(mainClients: [mock], cache: cache)
        let m = makeQuestionMsg("reset-swr.example.", dnsmsg.TypeA)
        seedCacheExpire(cache, m.Question[0], makePositiveAnswer("reset-swr.example.", dnsmsg.TypeA, "192.0.2.66"), -5000)

        let (res, _) = r.ExchangeContext(context.Background(), m)
        @Expect(firstARecordIp(res.getOrThrow()), "192.0.2.66")
        sleep(Duration.millisecond * 40)
        r.ResetConnection()
        mock.released.store(true)
        sleep(Duration.millisecond * 200)
        let (cached, _) = cache.GetWithExpire(dnsCacheKey(m.Question[0]))
        @Expect(cached.isNone(), true)
    }

    @TestCase
    func negativeCacheNeverServedStale() {
        let mock = SwrMockClient()
        let cache = Config().newCache()
        let r = Resolver(mainClients: [mock], cache: cache)
        let m = makeQuestionMsg("nx-stale.example.", dnsmsg.TypeA)
        let nx = makeQuestionMsg("nx-stale.example.", dnsmsg.TypeA)
        nx.SetRcode(nx, dnsmsg.RcodeNameError)
        seedCacheExpire(cache, m.Question[0], nx, -2000)

        let (res, err) = r.ExchangeContext(context.Background(), m)
        @Expect(err.isNone(), true)
        @Expect(res.getOrThrow().Rcode, dnsmsg.RcodeSuccess)
        @Expect(firstARecordIp(res.getOrThrow()), "198.51.100.20")
        @Expect(mock.calls.load(), 1)

        // ARC 缓存同样支持正缓存 SWR 且拒绝负缓存 stale
        var arcCfg = Config()
        arcCfg.CacheAlgorithm = "arc"
        let arcCache = arcCfg.newCache()
        seedCacheExpire(arcCache, m.Question[0], nx, -2000)
        let rArc = Resolver(mainClients: [mock], cache: arcCache)
        let (arcRes, arcErr) = rArc.ExchangeContext(context.Background(), m)
        @Expect(arcErr.isNone(), true)
        @Expect(firstARecordIp(arcRes.getOrThrow()), "198.51.100.20")
    }
}
