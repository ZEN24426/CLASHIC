package mutsumi_core.component.ca

import std.unittest.*
import std.unittest.testmacro.*

func caTestCertPem(): String {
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
    for (l in lines) { out += l + "\n" }
    return out
}

func countPemMarkers(s: String): Int64 {
    return Int64(s.split("-----BEGIN CERTIFICATE-----").size - 1)
}

@Test
class MozillaCaEmbeddedTests {
    @TestCase
    func embeddedPoolLoadsNonEmptyAndWellFormed() {
        @Assert(EmbeddedMozillaCACount > 50)
        @Assert(EmbeddedMozillaCAPem.size == EmbeddedMozillaCACount)
        var allOk = true
        for (pem in EmbeddedMozillaCAPem) {
            if (!pem.contains("-----BEGIN CERTIFICATE-----") || !pem.contains("-----END CERTIFICATE-----")) {
                allOk = false
            }
        }
        @Assert(allOk, true)
    }

    @TestCase
    func embeddedBundleJoinsAllCertsAndIsCached() {
        let b1 = EmbeddedCaBundle()
        let b2 = EmbeddedCaBundle()
        @Assert(b1 == b2)
        @Assert(countPemMarkers(b1) == EmbeddedMozillaCACount)
        @Assert(b1.contains(EmbeddedMozillaCAPem[0].trimAscii()))
        @Assert(b1.contains(EmbeddedMozillaCAPem[EmbeddedMozillaCACount - 1].trimAscii()))
    }

    @TestCase
    func effectiveFallsBackToEmbeddedWhenPoolEmpty() {
        ResetCertificate()
        let eff = GetEffectiveCaPem()
        @Assert(eff != "")
        @Assert(eff == EmbeddedCaBundle())
    }

    @TestCase
    func userPemMergedFirstAndCoexistsWithEmbedded() {
        ResetCertificate()
        let user = caTestCertPem()
        @Assert(AddCertificatePem(user).isNone())
        let eff = GetEffectiveCaPem()
        @Assert(eff.startsWith(user.trimAscii() + "\n"))
        @Assert(countPemMarkers(eff) == EmbeddedMozillaCACount + 1)

        // 同一证书重复追加不报错，合并面允许重复段（桥侧幂等吸收）。
        @Assert(AddCertificatePem(user).isNone())
        let eff2 = GetEffectiveCaPem()
        @Assert(countPemMarkers(eff2) == EmbeddedMozillaCACount + 2)
        ResetCertificate()
    }

    @TestCase
    func hotReloadResetRestoresEmbeddedOnlyConsistently() {
        ResetCertificate()
        let user = caTestCertPem()
        let _ = AddCertificatePem(user)
        let withUser = GetEffectiveCaPem()
        ResetCertificate()
        let afterReset = GetEffectiveCaPem()
        @Assert(afterReset == EmbeddedCaBundle())
        @Assert(withUser != afterReset)
        let _ = AddCertificatePem(user)
        @Assert(GetEffectiveCaPem() == withUser)
        ResetCertificate()
    }
}
