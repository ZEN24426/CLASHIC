package mutsumi_core.dns

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.netip
import std.sync.{AtomicBool, AtomicInt64}
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

class StaleGenMockClient <: DnsClient {
    public let calls: AtomicInt64 = AtomicInt64(0)
    public let started: AtomicBool = AtomicBool(false)
    public let release: AtomicBool = AtomicBool(false)

    public func Address(): String {
        return "mock://stale-gen"
    }

    public func ResetConnection(): Unit {}

    public func ExchangeContext(_: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        let _ = calls.fetchAdd(1)
        started.store(true)
        while (!release.load()) {
            sleep(Duration.millisecond * 5)
        }
        let q = m.Question[0]
        let resp = dnsmsg.Msg()
        resp.SetRcode(m, dnsmsg.RcodeSuccess)
        let rr = dnsmsg.A()
        rr.Hdr = dnsmsg.RR_Header(q.Name, dnsmsg.TypeA, dnsmsg.ClassINET, 300)
        rr.A = netip.MustParseAddr("203.0.113.9").AsSlice()
        resp.Answer.add(rr)
        return (Some(resp), None)
    }
}

func makeQuestionMsg(name: String, qtype: UInt16): dnsmsg.Msg {
    let m = dnsmsg.Msg()
    m.SetQuestion(name, qtype)
    return m
}

func makeSoaRR(name: String, ttl: UInt32): dnsmsg.RR {
    let soa = dnsmsg.RFC3597()
    soa.Hdr = dnsmsg.RR_Header(name, dnsmsg.TypeSOA, dnsmsg.ClassINET, ttl)
    return soa
}

@Test
class DnsCacheBoundsAndGenTests {
    @TestCase
    func dnsCacheKeyNormalizesAsciiCase() {
        let q1 = dnsmsg.Question("Example.COM.", dnsmsg.TypeA, dnsmsg.ClassINET)
        let q2 = dnsmsg.Question("example.com.", dnsmsg.TypeA, dnsmsg.ClassINET)
        let q3 = dnsmsg.Question("example.com.", dnsmsg.TypeAAAA, dnsmsg.ClassINET)
        @Expect(dnsCacheKey(q1), dnsCacheKey(q2))
        @Expect(dnsCacheKey(q1) != dnsCacheKey(q3), true)
    }

    @TestCase
    func positiveCacheTtlClampedToMax() {
        let cache = Config().newCache()
        let q = dnsmsg.Question("HugeTTL.Example.", dnsmsg.TypeA, dnsmsg.ClassINET)
        let m = makeQuestionMsg("HugeTTL.Example.", dnsmsg.TypeA)
        let rr = dnsmsg.A()
        rr.Hdr = dnsmsg.RR_Header(q.Name, dnsmsg.TypeA, dnsmsg.ClassINET, 999999)
        rr.A = netip.MustParseAddr("1.2.3.4").AsSlice()
        m.Answer.add(rr)

        let beforeSec = DateTime.now().toUnixTimeStamp().toSeconds()
        putMsgToCache(cache, q, m)
        let (hit, expireOpt) = getMsgFromCache(cache, dnsmsg.Question("hugettl.example.", dnsmsg.TypeA, dnsmsg.ClassINET))
        @Expect(hit.isSome(), true)
        @Expect(expireOpt.isSome(), true)
        let deltaSec = expireOpt.getOrThrow().toUnixTimeStamp().toSeconds() - beforeSec
        @Expect(deltaSec <= Int64(MAX_DNS_CACHE_TTL) + 1, true)
        @Expect(deltaSec >= Int64(MAX_DNS_CACHE_TTL) - 2, true)
    }

    @TestCase
    func nxdomainAndNodataNegativeCacheBounds() {
        let cache = Config().newCache()

        // NXDOMAIN with large SOA TTL -> clamped <= 60s
        let qNxSoa = dnsmsg.Question("nx-soa.example.", dnsmsg.TypeA, dnsmsg.ClassINET)
        let mNxSoa = makeQuestionMsg(qNxSoa.Name, qNxSoa.Qtype)
        mNxSoa.SetRcode(mNxSoa, dnsmsg.RcodeNameError)
        mNxSoa.Ns.add(makeSoaRR("example.", 3600))
        let t1 = DateTime.now().toUnixTimeStamp().toSeconds()
        putMsgToCache(cache, qNxSoa, mNxSoa)
        let (h1, e1) = getMsgFromCache(cache, qNxSoa)
        @Expect(h1.isSome(), true)
        let d1 = e1.getOrThrow().toUnixTimeStamp().toSeconds() - t1
        @Expect(d1 >= 58 && d1 <= 61, true)

        // NXDOMAIN without SOA -> 15s
        let qNxNoSoa = dnsmsg.Question("nx-nosoa.example.", dnsmsg.TypeA, dnsmsg.ClassINET)
        let mNxNoSoa = makeQuestionMsg(qNxNoSoa.Name, qNxNoSoa.Qtype)
        mNxNoSoa.SetRcode(mNxNoSoa, dnsmsg.RcodeNameError)
        let t2 = DateTime.now().toUnixTimeStamp().toSeconds()
        putMsgToCache(cache, qNxNoSoa, mNxNoSoa)
        let (h2, e2) = getMsgFromCache(cache, qNxNoSoa)
        @Expect(h2.isSome(), true)
        let d2 = e2.getOrThrow().toUnixTimeStamp().toSeconds() - t2
        @Expect(d2 >= 13 && d2 <= 16, true)

        // NODATA with large SOA TTL -> clamped <= 60s
        let qNdSoa = dnsmsg.Question("nodata-soa.example.", dnsmsg.TypeAAAA, dnsmsg.ClassINET)
        let mNdSoa = makeQuestionMsg(qNdSoa.Name, qNdSoa.Qtype)
        mNdSoa.SetRcode(mNdSoa, dnsmsg.RcodeSuccess)
        mNdSoa.Ns.add(makeSoaRR("example.", 7200))
        let t3 = DateTime.now().toUnixTimeStamp().toSeconds()
        putMsgToCache(cache, qNdSoa, mNdSoa)
        let (h3, e3) = getMsgFromCache(cache, qNdSoa)
        @Expect(h3.isSome(), true)
        let d3 = e3.getOrThrow().toUnixTimeStamp().toSeconds() - t3
        @Expect(d3 >= 58 && d3 <= 61, true)

        // NODATA without SOA -> 15s
        let qNdNoSoa = dnsmsg.Question("nodata-nosoa.example.", dnsmsg.TypeAAAA, dnsmsg.ClassINET)
        let mNdNoSoa = makeQuestionMsg(qNdNoSoa.Name, qNdNoSoa.Qtype)
        mNdNoSoa.SetRcode(mNdNoSoa, dnsmsg.RcodeSuccess)
        let t4 = DateTime.now().toUnixTimeStamp().toSeconds()
        putMsgToCache(cache, qNdNoSoa, mNdNoSoa)
        let (h4, e4) = getMsgFromCache(cache, qNdNoSoa)
        @Expect(h4.isSome(), true)
        let d4 = e4.getOrThrow().toUnixTimeStamp().toSeconds() - t4
        @Expect(d4 >= 13 && d4 <= 16, true)

        // SERVFAIL -> 5s
        let qSf = dnsmsg.Question("servfail.example.", dnsmsg.TypeA, dnsmsg.ClassINET)
        let mSf = makeQuestionMsg(qSf.Name, qSf.Qtype)
        mSf.SetRcode(mSf, dnsmsg.RcodeServerFailure)
        let t5 = DateTime.now().toUnixTimeStamp().toSeconds()
        putMsgToCache(cache, qSf, mSf)
        let (h5, e5) = getMsgFromCache(cache, qSf)
        @Expect(h5.isSome(), true)
        let d5 = e5.getOrThrow().toUnixTimeStamp().toSeconds() - t5
        @Expect(d5 >= 3 && d5 <= 6, true)
    }

    @TestCase
    func resetConnectionBumpsCacheGenBlocksStaleWrite() {
        let mock = StaleGenMockClient()
        let cache = Config().newCache()
        let r = Resolver(mainClients: [mock], cache: cache, ipv6: false)
        let q = dnsmsg.Question("stale-gen.example.", dnsmsg.TypeA, dnsmsg.ClassINET)
        let m = makeQuestionMsg(q.Name, q.Qtype)

        let (ctx, cancel) = context.WithCancel(context.Background())
        spawn {
            let _ = r.exchangeWithoutCache(ctx, m)
        }
        while (!mock.started.load()) {
            sleep(Duration.millisecond * 5)
        }
        let genBefore = r.cacheGen.load()
        r.ResetConnection()
        @Expect(r.cacheGen.load() > genBefore, true)

        mock.release.store(true)
        sleep(Duration.millisecond * 60)
        cancel()

        let (cached, _) = getMsgFromCache(cache, q)
        @Expect(cached.isNone(), true)
    }
}
