package mutsumi_core.component.tls

import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.net.{NativeTcp, NativeTcpConn, NativeTcpListener, UDPAddr}
import mutsumi_base.common.netip
import mutsumi_base.common.pool.{LargeSlabPool, LargeSlabSize, RelaySlabPool, SmallSlabPool, TinySlabPool}

func tlsTestDeadline(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds() + 10000
}

func tlsTestCertPem(): String {
    let lines = [
        "-----BEGIN CERTIFICATE-----",
        "MIIC6DCCAdCgAwIBAgIUdem8n4VoviOikpKxTYWLubhtCMwwDQYJKoZIhvcNAQEL",
        "BQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MB4XDTI2MTIyNDA2NDUyOFoXDTM2MTIy",
        "MTA2NDUyOFowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEF",
        "AAOCAQ8AMIIBCgKCAQEAiKfX/ZmQY+DeJBZfZjB6Vkc3z6u06UwoD3avhbduW7Au",
        "lxC5DnyxuyPfGOfzbowDVPlmnYXAmEWlnAItlD3pIHiNOEK6IzmavbyaCfQVjrmQ",
        "c4ZYOZnY/DYTQfdrodq8NzukBT01DwiLx0UpxBgoBe6HRL/u1Ui1lgsTe797moVJ",
        "pzTinUALMPKyqDckm5y6G5BA4ue2Dlx/4cdUTXod6Eygqe2+7SM1I5NvjBxacvyk",
        "no+ASKwpW4GWgzMVxaOJUVvItL8bWZZuyAEuFiSQM/ihxGQFbIB9AY/l5PBrNoiw",
        "Pya6lWY/Ia1deVjKExTkbyy/9Rox9D971QPtQaaP/QIDAQABozIwMDAdBgNVHQ4E",
        "FgQUO141WK2N/P/VDHDHzjm8sLviOxMwDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG",
        "9w0BAQsFAAOCAQEALNwOkPJvGSVaiopHePR7+D3jPEoiFr4IYokF+RMg9FmwyQEM",
        "4MkZn7/KRU34WQBG2g6kDU+fmctmve1QOHSGgMVvNgrNmdk/PNS6enehXXp1kqoY",
        "MrrRanJff5CozyQztVvFysRb1rv1I+1gZ9XYsBxDI8HoqR+XVFIwNSl6ua7aqikt",
        "Sk6YfkelvKqvjSeqA/Vs/l+oIy3oFjApBUYzgKD+tWxTqbE4ZO66l0ThaoXMDvHt",
        "5qQSI4e2Ck7ig2a984LLiAlcsspe1s0EBVP3+Qo/9o6Vilv1KynmNHfprozPWV1I",
        "k6/f696rFxXuVDJMiVJy8enBCJiDTLRoCZiJbA==",
        "-----END CERTIFICATE-----",
    ]
    var out = ""
    for (l in lines) {
        out += l + "\n"
    }
    return out
}

func tlsTestKeyPem(): String {
    let lines = [
        "-----BEGIN PRIVATE KEY-----",
        "MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQCIp9f9mZBj4N4k",
        "Fl9mMHpWRzfPq7TpTCgPdq+Ft25bsC6XELkOfLG7I98Y5/NujANU+WadhcCYRaWc",
        "Ai2UPekgeI04QrojOZq9vJoJ9BWOuZBzhlg5mdj8NhNB92uh2rw3O6QFPTUPCIvH",
        "RSnEGCgF7odEv+7VSLWWCxN7v3uahUmnNOKdQAsw8rKoNySbnLobkEDi57YOXH/h",
        "x1RNeh3oTKCp7b7tIzUjk2+MHFpy/KSej4BIrClbgZaDMxXFo4lRW8i0vxtZlm7I",
        "AS4WJJAz+KHEZAVsgH0Bj+Xk8Gs2iLA/JrqVZj8hrV15WMoTFORvLL/1GjH0P3vV",
        "A+1Bpo/9AgMBAAECggEACFjbkNjnMK6c1a6h06EHlqBhg0IX+hMbNFHvJ+IGhTu2",
        "UNG7mAFbrX8OrXEHlcZKyCSMFSLvxW1QT76d+vAq0/9WaEFtKLcn9vR09+wslUFL",
        "lpQ2FzNI8CORGruqm6I70meGcy/OqfUp7TlR3dw4NPU3ASb0cfCFGkiMFLLjcX1M",
        "CzbVO64Sc9tCqnwvnzwAx4si25YDt1qgtQuCeFrflMk5kNjeSFBhQirrvEbvOLSH",
        "WT5fSoAnrUsN3bYH1Tdr2EczuDm4/ZrxtGKeXKWztr0OrKmTB0ou5kxoB/eexoWL",
        "Sb8WKJLjKVeukawN0YCOYNT+ME84qBHdg8HVbyhxSQKBgQDAi01X5dxuNm/FK15L",
        "YhkQ1CmCHW7TSir09pNRBNatpubq/zugTYdxzdl3Gdh1Ocd8ZdT4hByHPqCFCvpP",
        "7KgLXh0D5SiZ8RtK63jawXep8yU58L2BXjsiejcl34aD+H7U7W7hyIBSwzmx3fjv",
        "Oxy48D8peN0vPSDDVh2B9xfTuQKBgQC1sU0asfn2pxW0KrTekdPaw1v0WmqOuOUX",
        "S6X2G58vPUeQ/Ie+dkEBy7GA0xYcs9KMCVvoYPovYhtlp4fUP1G5wK2yXv7oPcAI",
        "UKAA4Z0C3/4PmRksLiBK8R92DeNctJPMxe4P1JMaTuPNisgyRXSpta2ZN0HbZ4Fb",
        "95nJ4VRIZQKBgE7bfqTGPp5g6yvslCT5m1x6GDnzBgXBNZC4QCOJgMcEOUT7nZcM",
        "ybFBZpRR4IY6UMpRBoV1zh1R9/olQdlkCnsFY4rJ2vQZfF0VzZyCahkPvSpav7Jx",
        "PnTjaxy2zGfWaVOZnrUYIf5DeKixSZfpNN1FgAjjOGt1dKqr5U/qPDb5AoGAamod",
        "rrTuoffaTlt086aVXlttUABkyJKiGrLD0RD8er55XAGLv5GjIVob7Ee1e7oWZs5U",
        "dhXWckoTocYtV7J+Oz0OfpoE0iDYiAYwsFNzkmt+ccRJagbaAwqWUp5vu6xHpHeI",
        "ptzqC06JPak697aWTY+KzWH/wHEu4p5yBDtlEcECgYAViQXVZBJol40oMyAF02Xw",
        "8MXQefN2MGXqULbtCIepRTYK9K8h1ZaaznHXBlPSmqALxEk/BIKgkSK9G8pc7MFD",
        "uvcafanu1NGlF8ODLiKQlCaplmPpxQeZeRcH4g1owcsrlZPE7ScCxA/lQO5QM3Fj",
        "oX7GZeYS6uk7MN6a8o1dLQ==",
        "-----END PRIVATE KEY-----",
    ]
    var out = ""
    for (l in lines) {
        out += l + "\n"
    }
    return out
}

func tlsTestSlabServer(ln: NativeTcpListener, cert: String, key: String, expect: Int64): Bool {
    let accepted = ln.Accept()
    let conn = match (accepted) {
        case x: NativeTcpConn => x
        case _ => throw Exception("tls test: accept returned non-native conn")
    }
    conn.SetDeadline(tlsTestDeadline())
    let cfg = TLSConfig()
    cfg.CertificatePem = cert
    cfg.KeyPem = key
    cfg.DisableSessionTickets = true
    let (sOpt, serr) = Server(conn, cfg)
    if (serr.isSome()) {
        conn.Close()
        return false
    }
    let s = sOpt.getOrThrow()
    let slab = SmallSlabPool.Borrow()
    try {
        var total: Int64 = 0
        while (total < expect) {
            let (n, err) = s.ReadSlab(slab)
            if (err.isSome() || n <= 0) {
                return false
            }
            let werr = s.WriteSlab(slab, n)
            if (werr.isSome()) {
                return false
            }
            total += n
        }
        return total == expect
    } finally {
        s.Close()
        SmallSlabPool.Release(slab)
    }
}

func tlsTestSlabClient(port: UInt16, expect: Int64, seed: Int64): Bool {
    let (opt, derr) = NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), port, 5000, "", 0)
    if (derr.isSome()) {
        return false
    }
    let conn = opt.getOrThrow()
    conn.SetDeadline(tlsTestDeadline())
    let cfg = TLSConfig()
    cfg.InsecureSkipVerify = true
    cfg.ServerName = "localhost"
    let (cOpt, cerr) = Client(conn, cfg)
    if (cerr.isSome()) {
        conn.Close()
        return false
    }
    let c = cOpt.getOrThrow()
    let wslab = RelaySlabPool.Borrow()
    let rslab = SmallSlabPool.Borrow()
    try {
        var sent: Int64 = 0
        while (sent < expect) {
            let chunk = if (expect - sent < 8192) { expect - sent } else { 8192 }
            for (i in 0..chunk) {
                unsafe { (wslab.ptr + i).write(UInt8((seed * 29 + (sent + i) * 17 + 3) & 0xff)) }
            }
            let view = wslab.Slice(0, chunk)
            let werr = c.WriteSlab(view, chunk)
            if (werr.isSome()) {
                return false
            }
            sent += chunk
        }
        var got: Int64 = 0
        while (got < expect) {
            let (n, rerr) = c.ReadSlab(rslab)
            if (rerr.isSome() || n <= 0) {
                return false
            }
            for (j in 0..n) {
                let want = UInt8((seed * 29 + (got + j) * 17 + 3) & 0xff)
                let have = unsafe { (rslab.ptr + j).read() }
                if (have != want) {
                    return false
                }
            }
            got += n
        }
        return got == expect
    } finally {
        c.Close()
        RelaySlabPool.Release(wslab)
        SmallSlabPool.Release(rslab)
    }
}

func tlsTestRangeServer(ln: NativeTcpListener, cert: String, key: String): Bool {
    let accepted = ln.Accept()
    let conn = match (accepted) {
        case x: NativeTcpConn => x
        case _ => throw Exception("tls range test: accept returned non-native conn")
    }
    conn.SetDeadline(tlsTestDeadline())
    let cfg = TLSConfig()
    cfg.CertificatePem = cert
    cfg.KeyPem = key
    cfg.DisableSessionTickets = true
    let (sOpt, serr) = Server(conn, cfg)
    if (serr.isSome()) {
        conn.Close()
        return false
    }
    let s = sOpt.getOrThrow()
    s.Close()
    return true
}

func tlsTestRangeClient(port: UInt16): Bool {
    let (opt, derr) = NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), port, 5000, "", 0)
    if (derr.isSome()) {
        return false
    }
    let conn = opt.getOrThrow()
    conn.SetDeadline(tlsTestDeadline())
    let cfg = TLSConfig()
    cfg.InsecureSkipVerify = true
    cfg.ServerName = "localhost"
    cfg.DisableSessionTickets = true
    let (cOpt, cerr) = Client(conn, cfg)
    if (cerr.isSome()) {
        conn.Close()
        return false
    }
    let c = cOpt.getOrThrow()
    try {
        let buf = Array<Byte>(8, repeat: 0x5a)
        let cases: Array<(Int64, Int64)> = [(-1, 1), (0, -1), (9, 0), (1, 8), (0, 9)]
        for ((off, len) in cases) {
            let (rn, rerr) = c.Read(buf, off, len)
            if (rn != 0 || rerr.isNone()) {
                return false
            }
            let (wn, werr) = c.Write(buf, off, len)
            if (wn != 0 || werr.isNone()) {
                return false
            }
        }
        let (zn, zerr) = c.Read(buf, 0, 0)
        if (zn != 0 || zerr.isSome()) {
            return false
        }
        let (zwn, zwerr) = c.Write(buf, 0, 0)
        if (zwn != 0 || zwerr.isSome()) {
            return false
        }
        return true
    } finally {
        c.Close()
    }
}

@Test
class TlsBoundaryTests {
    @TestCase
    func negativeRangesAndOversizedPemRejected() {
        let big = String.fromUtf8(Array<Byte>(LargeSlabSize + 1, repeat: 65))
        let nullCtx = CPointer<Unit>()
        @Assert(loadCaPem(nullCtx, big).isSome())
        @Assert(useCertKey(nullCtx, big, "x").isSome())
        @Assert(useCertKey(nullCtx, "x", big).isSome())

        var threw = false
        try {
            let _ = pinned(Array<Byte>(LargeSlabSize + 1, repeat: 0), { _: CPointer<UInt8> => true })
        } catch (_) {
            threw = true
        }
        @Assert(threw)

        let tiny0 = TinySlabPool.Live()
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let relay0 = RelaySlabPool.Live()
        let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 32)
        @Assert(lerr.isNone())
        let ln = lnOpt.getOrThrow()
        var port: UInt16 = 0
        match (ln.Addr()) {
            case ua: UDPAddr => port = ua.Port
            case _ => ()
        }
        @Assert(port != 0)
        let portVal = port
        let cert = tlsTestCertPem()
        let key = tlsTestKeyPem()
        let server = spawn { tlsTestRangeServer(ln, cert, key) }
        let client = spawn { tlsTestRangeClient(portVal) }
        let srvOk = server.get()
        let cliOk = client.get()
        ln.Close()
        @Assert(srvOk)
        @Assert(cliOk)
        @Assert(TinySlabPool.Live() == tiny0)
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
        @Assert(RelaySlabPool.Live() == relay0)
    }
}

@Test
class TlsSlabConnTests {
    @TestCase
    func tlsSlabConnRoundTripAndPoolLeaksZero() {
        let expect: Int64 = 40000
        let tiny0 = TinySlabPool.Live()
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let relay0 = RelaySlabPool.Live()
        let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 32)
        @Assert(lerr.isNone())
        let ln = lnOpt.getOrThrow()
        var port: UInt16 = 0
        match (ln.Addr()) {
            case ua: UDPAddr => port = ua.Port
            case _ => ()
        }
        @Assert(port != 0)
        let portVal = port
        let cert = tlsTestCertPem()
        let key = tlsTestKeyPem()
        let server = spawn { tlsTestSlabServer(ln, cert, key, expect) }
        let client = spawn { tlsTestSlabClient(portVal, expect, 7) }
        let srvOk = server.get()
        let cliOk = client.get()
        ln.Close()
        @Assert(srvOk)
        @Assert(cliOk)
        @Assert(TinySlabPool.Live() == tiny0)
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
        @Assert(RelaySlabPool.Live() == relay0)
    }
}

func tlsHostVerifyCertPem(): String {
    let lines = [
        "-----BEGIN CERTIFICATE-----",
        "MIIDDTCCAfWgAwIBAgIUCV0Wj2yItYuOFNh9tZ/9ad85Us0wDQYJKoZIhvcNAQEL",
        "BQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MB4XDTI3MDEwMTA4Mzk0OFoXDTM2MTIy",
        "OTA4Mzk0OFowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEF",
        "AAOCAQ8AMIIBCgKCAQEAqdj2dXqF8tXq+x7LR8ne/eaNSknG5cbIoFCZd8QJQCE3",
        "Lkdkbylj4ACMzDlFdjTuJMwagkl2I6+gd7f0zSFp5Ah0Cs5uFqP6xpqR+z/TKg0G",
        "YsmhTyDUyd9Q21602dDBUjOQRC3ynhKLE2FJDurqm1JdvXDYLxhZNZfBXNZevy2z",
        "UoPEl5QzZwnSpVheh/k7q+7JJ05ng4RF0Y1NTNXR4pDUALKmRI6AFZeDsUx2FfvM",
        "cEneCG/gfdHkPJSuLXkkFs4G513vunTPXhg8+d1xmlQ3F0eSXnWqziqny9NKx/xM",
        "fM+cTGdQfxazh+mTe8hfjz+otywRZbc/QgKCzc5/DQIDAQABo1cwVTAdBgNVHQ4E",
        "FgQU9LvJiyWmCHab7HZ+6jV2ytMnTDAwIwYDVR0RBBwwGoIJbG9jYWxob3N0gg0q",
        "LmV4YW1wbGUuY29tMA8GA1UdEwEB/wQFMAMBAf8wDQYJKoZIhvcNAQELBQADggEB",
        "AHnwQzv2j44koKgzsOyQvXYjvd87LFlQ6LYWaIwqUSLWfDbHGs5t5q2r5xPihoFW",
        "3J06feqR1YAkrNn6FReyb3E5CxZqQPkxlxPFEcYY8Sptqms151jxCj1kcmeSyi9B",
        "Uv2hICa732t/AiMmqhaV9Hb71iPIiYoZPx+Vo3j1zuAppfq/JD4diqTMvYDRVUaT",
        "CvPdW8T2T4/+Br8hInhMYWpyZvbsA4DW4Szkco2PhxE5Vr9fkw7+uKUyL2iFiA1b",
        "+4ZAkHTFl+iBhlfPkiY5DjnA7ojp5Zyo4OX59A+VHxexw6aMsPEmwQ0foe9IoYz1",
        "bepio9jC1IJxPfs75I9Lz8M=",
        "-----END CERTIFICATE-----",
    ]
    var out = ""
    for (l in lines) {
        out += l + "\n"
    }
    return out
}

func tlsHostVerifyKeyPem(): String {
    let lines = [
        "-----BEGIN PRIVATE KEY-----",
        "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQCp2PZ1eoXy1er7",
        "HstHyd795o1KScblxsigUJl3xAlAITcuR2RvKWPgAIzMOUV2NO4kzBqCSXYjr6B3",
        "t/TNIWnkCHQKzm4Wo/rGmpH7P9MqDQZiyaFPINTJ31DbXrTZ0MFSM5BELfKeEosT",
        "YUkO6uqbUl29cNgvGFk1l8Fc1l6/LbNSg8SXlDNnCdKlWF6H+Tur7sknTmeDhEXR",
        "jU1M1dHikNQAsqZEjoAVl4OxTHYV+8xwSd4Ib+B90eQ8lK4teSQWzgbnXe+6dM9e",
        "GDz53XGaVDcXR5JedarOKqfL00rH/Ex8z5xMZ1B/FrOH6ZN7yF+PP6i3LBFltz9C",
        "AoLNzn8NAgMBAAECggEADP13WWQl4H0J5sDj1+QRoPuZbMgYZTR/MvuscSOAzZ3S",
        "Duu45mOVAZR+hZQPwvWot7nAgUcbDlRSrTVYN2QfKX3tWhzlqzz0DhfToxKuP3YV",
        "j0f6hVxudINsN2BBQV4c8FYvP3eq1E94wY0G6GmBHfX+Y2HBDFZhZEmXVAFf57Z3",
        "+QWAqagswlROHtH749M1n3FU1WmrHLFuzJ7RauuqJu4lEamos6Z4rQkpzIfcv9nS",
        "Ac9+yYedmYoLLf+LWGzBChRAyo0JzA/JZtcMCjgFVEktviRDGkCK6WxocVvnrQAC",
        "ceEqRLcjLYQD66Fu4dqhZY//QzWD0pl/IScxcc2VRQKBgQDpsiKqLos+4oMv4ofE",
        "P6PofUzgPaJz1GmeEzm/Ru0wuyYkjGt0UgQmk/BBay0p1koFz1uYHjMhnHgx7cAL",
        "ejFdOOwYoWsXiTVoZzM2PlZdG/bLdBJ5d+lnkHJ1/xHj58MbjOnADsqSr/7a28I6",
        "yFb+jQdvQvJ0eU4JHtWfrEjIywKBgQC6DtQAdOAb1gCyXcBGFpliO5LUMJZ9s5rX",
        "yMyQb9lay28uDzvJd95q9wM8DvrIWzYU9gLtdBl7HToyvWuB9qRVUhhUye69pVN8",
        "E7qBOn6bmk9+KTmyz7gKr9YqL0bJ0/+tFjB0coVwq711BzNbUzowbWvAAakOC+yj",
        "hZQYJV5UhwKBgQCu5CdZIRgIadAvx+I/Fjl+RjeAIeAvuymHqW+wHE5qB8UV2RiZ",
        "pr+Ad3p4GtNj2gDvtC0h/IfbgZPaGcl9TWcgEvdtv2+7321ewszqrWBIsiLSQ/2H",
        "dhvw64Mdl1Q2MT4sohpVJzym5pteAtSq1T91pOmJdJqqXBXwcWkB5BdcXQKBgA+H",
        "eU5ocuQf4oMArDGtZTP7wO+Q9p6bRQtJqTlM/JlFbYwsnVLdfGT1JQH4Rho+8q6h",
        "MfFbxVyvPdJKWRTJ30F3zqwVBqYxjFxI0UJD/ZlDMetXyYcRK01JC9kNhR0HYsmx",
        "lm3BuT2EOBXyeejfc3XjTCEEgnW3rRKg7ZFuXQc1AoGACpivvhHpjab/Vf2JouPm",
        "twNOJGIIqbxU//c9/qdX/4IxE06st5v+Os/XdVZ41cHvKahEbbYeBJJ2lvrlY+8H",
        "DJsvFR3BJcJBuh7ErLiFXxxgiAjuhjtxsvO/ItYKdk8M13cyvQmH59QlEMEGZvQy",
        "+xgQh6lBl/wKYhsgzx61bI0=",
        "-----END PRIVATE KEY-----",
    ]
    var out = ""
    for (l in lines) {
        out += l + "\n"
    }
    return out
}

func tlsHostVerifyServerOnce(ln: NativeTcpListener, cert: String, key: String): Bool {
    let conn = match (ln.Accept()) {
        case x: NativeTcpConn => x
        case _ => return false
    }
    conn.SetDeadline(tlsTestDeadline())
    let cfg = TLSConfig()
    cfg.CertificatePem = cert
    cfg.KeyPem = key
    cfg.DisableSessionTickets = true
    let (sOpt, serr) = Server(conn, cfg)
    if (serr.isSome()) {
        conn.Close()
        return false
    }
    sOpt.getOrThrow().Close()
    conn.Close()
    return true
}

// 返回 (客户端握手是否成功, 服务端握手是否成功)。
func tlsHostVerifyRound(srvCert: String, srvKey: String, caPem: String, serverName: String,
    nameCertVerify: String): (Bool, Bool) {
    let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 32)
    if (lerr.isSome()) {
        return (false, false)
    }
    let ln = lnOpt.getOrThrow()
    var port: UInt16 = 0
    match (ln.Addr()) {
        case ua: UDPAddr => port = ua.Port
        case _ => ()
    }
    if (port == 0) {
        ln.Close()
        return (false, false)
    }
    let server = spawn { tlsHostVerifyServerOnce(ln, srvCert, srvKey) }
    let (opt, derr) = NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), port, 5000, "", 0)
    var clientOk = false
    if (derr.isNone()) {
        let conn = opt.getOrThrow()
        conn.SetDeadline(tlsTestDeadline())
        let cfg = TLSConfig()
        cfg.InsecureSkipVerify = false
        cfg.CaPem = caPem
        cfg.ServerName = serverName
        cfg.NameCertVerify = nameCertVerify
        cfg.DisableSessionTickets = true
        let (cOpt, cerr) = Client(conn, cfg)
        if (cerr.isNone()) {
            clientOk = true
            cOpt.getOrThrow().Close()
        }
        conn.Close()
    }
    let srvOk = server.get()
    ln.Close()
    return (clientOk, srvOk)
}

@Test
class TlsIpSanAndEnvCaTests {
    @TestCase
    func extractIpLiteralHandlesV4V6BracketsAndDomains() {
        @Assert(extractIpLiteral("127.0.0.1") == "127.0.0.1")
        @Assert(extractIpLiteral("223.5.5.5") == "223.5.5.5")
        @Assert(extractIpLiteral("::1") == "::1")
        @Assert(extractIpLiteral("[::1]") == "::1")
        @Assert(extractIpLiteral("[2001:db8::1]") == "2001:db8::1")
        @Assert(extractIpLiteral("www.baidu.com") == "")
        @Assert(extractIpLiteral("") == "")
        @Assert(extractIpLiteral("[127.0.0.1") == "")
        @Assert(extractIpLiteral("  223.5.5.5  ") == "223.5.5.5")
    }

    @TestCase
    func hostnameAndWildcardVerifyViaEvpParam() {
        let cert = tlsHostVerifyCertPem()
        let key = tlsHostVerifyKeyPem()
        // 正确精确域名：链 + 主机名均通过。
        let (okExact, srvExact) = tlsHostVerifyRound(cert, key, cert, "localhost", "")
        @Assert(okExact && srvExact)
        // 通配符证书 *.example.com 匹配单级子域。
        let (okWild, srvWild) = tlsHostVerifyRound(cert, key, cert, "a.example.com", "")
        @Assert(okWild && srvWild)
        // 通配符不得跨级匹配。
        let (okDeep, _) = tlsHostVerifyRound(cert, key, cert, "b.a.example.com", "")
        @Assert(!okDeep)
        // 错误域名必须被证书校验拒绝（即使证书链被 CaPem 信任）。
        let (okWrong, _) = tlsHostVerifyRound(cert, key, cert, "wrong.example.net", "")
        @Assert(!okWrong)
        // NameCertVerify 覆盖主机名校验名：ServerName 不匹配但 NameCertVerify 匹配 → 通过。
        let (okOverride, srvOverride) = tlsHostVerifyRound(cert, key, cert, "wrong-sni.example.net", "localhost")
        @Assert(okOverride && srvOverride)
        // NameCertVerify 指定错误域名时同样拒绝。
        let (okNcWrong, _) = tlsHostVerifyRound(cert, key, cert, "localhost", "bad.example.net")
        @Assert(!okNcWrong)
    }

    @TestCase
    func buildClientCtxAndLoadEnvCaSafeWhenUnsetOrMissing() {
        let cfg = TLSConfig()
        cfg.ServerName = "223.5.5.5"
        let (ctx, err) = buildClientCtx(cfg, false)
        @Assert(err.isNone())
        @Assert(!ctx.isNull())
        try {
            let caC = toCString("/nonexistent/clashic_missing_ca_bundle.pem")
            try {
                let rc = unsafe { SSL_CTX_load_verify_locations(ctx, caC, CString(CPointer<UInt8>())) }
                @Assert(rc != 1)
            } finally {
                freeCString(caC)
            }
            let _ = loadEnvCaFile(ctx)
        } finally {
            unsafe { SSL_CTX_free(ctx) }
        }
        let k = buildClientCtxKey(cfg, false)
        @Assert(k.startsWith("c|peer|"))
    }
}
