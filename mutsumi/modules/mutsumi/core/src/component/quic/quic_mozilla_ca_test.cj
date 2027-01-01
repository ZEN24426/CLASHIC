package mutsumi_core.component.quic

import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_core.component.ca

@Test
class QuicMozillaCaMergeTests {
    @TestCase
    func embeddedOnlyBundleIsValidForBridge() {
        ca.ResetCertificate()
        let bundle = ca.GetEffectiveCaPem()
        @Assert(bundle != "")
        let s1 = QuicTlsSession.newClientWithCa("localhost", "h3", true, bundle)
        @Assert(s1.Valid(), true)
        s1.Close()
    }

    @TestCase
    func userPlusEmbeddedBundleIsValidForBridge() {
        ca.ResetCertificate()
        let user = caTestEmbeddedUserPem()
        @Assert(ca.AddCertificatePem(user).isNone())
        let merged = ca.GetEffectiveCaPem()
        @Assert(merged.startsWith(user.trimAscii() + "\n"))
        let s2 = QuicTlsSession.newClientWithCa("localhost", "h3", true, merged)
        @Assert(s2.Valid(), true)
        s2.Close()

        ca.ResetCertificate()
        let s3 = QuicTlsSession.newClientWithCa("localhost", "h3", true, ca.GetEffectiveCaPem())
        @Assert(s3.Valid(), true)
        @Assert(ca.GetEffectiveCaPem() == ca.EmbeddedCaBundle())
        s3.Close()
    }

    @TestCase
    func quicClientUsesEmbeddedFallbackWithoutUserCa() {
        ca.ResetCertificate()
        let opts = QuicClientOptions()
        opts.serverName = "localhost"
        opts.verify = true
        let merged = if (opts.verify) { ca.GetEffectiveCaPem() } else { "" }
        @Assert(merged != "")
        @Assert(merged == ca.EmbeddedCaBundle())
    }
}

func caTestEmbeddedUserPem(): String {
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
