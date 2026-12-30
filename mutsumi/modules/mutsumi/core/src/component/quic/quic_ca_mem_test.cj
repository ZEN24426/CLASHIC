package mutsumi_core.component.quic

import std.unittest.*
import std.unittest.testmacro.*
import mutsumi_core.component.ca

private func quicTestCertPem(): String {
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

@Test
public class QuicCaMemTests {
    @TestCase
    public func testNewClientWithCaSingleDuplicateAndSkipVerify() {
        let certPem = quicTestCertPem()
        let certCrlf = certPem.replace("\n", "\r\n")
        let bundle = "# comment\r\n" + certCrlf + "# duplicate cert\r\n" + certCrlf

        let s1 = QuicTlsSession.newClientWithCa("localhost", "h3", true, certPem)
        @Assert(s1.Valid(), true)
        s1.Close()

        let s2 = QuicTlsSession.newClientWithCa("localhost", "h3", true, bundle)
        @Assert(s2.Valid(), true)
        s2.Close()

        // Default wrapper delegates cleanly
        let s3 = QuicTlsSession.newClient("localhost", "h3", true)
        @Assert(s3.Valid(), true)
        s3.Close()

        // verify=false skips CA validation even with garbage string
        let s4 = QuicTlsSession.newClientWithCa("localhost", "h3", false, "ignored-garbage")
        @Assert(s4.Valid(), true)
        s4.Close()
    }

    @TestCase
    public func testNewClientWithCaInvalidAndOversizedFailClosed() {
        var threwInvalid = false
        try {
            let s = QuicTlsSession.newClientWithCa("localhost", "h3", true, "not a valid pem")
            s.Close()
        } catch (_: Exception) {
            threwInvalid = true
        }
        @Assert(threwInvalid, true)

        let big = String.fromUtf8(Array<Byte>(4 * 1024 * 1024 + 1, repeat: 65))
        var threwBig = false
        try {
            let s = QuicTlsSession.newClientWithCa("localhost", "h3", true, big)
            s.Close()
        } catch (_: Exception) {
            threwBig = true
        }
        @Assert(threwBig, true)
    }

    @TestCase
    public func testGlobalCaPoolMergedIntoQuicTlsClient() {
        ca.ResetCertificate()
        try {
            let certPem = quicTestCertPem()
            @Assert(ca.AddCertificatePem(certPem).isNone(), true)
            let globalPem = ca.GetGlobalCaPem()
            @Assert(globalPem.contains("-----BEGIN CERTIFICATE-----"), true)
            let s = QuicTlsSession.newClientWithCa("localhost", "h3", true, globalPem)
            @Assert(s.Valid(), true)
            s.Close()
        } finally {
            ca.ResetCertificate()
        }
    }
}
