package mutsumi_core.component.ca

import std.collection.{HashSet, ArrayList}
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
        let list = EmbeddedMozillaCaPemList()
        @Assert(EmbeddedMozillaCACount == 113)
        @Assert(list.size == EmbeddedMozillaCACount)
        var allOk = true
        for (pem in list) {
            if (!pem.startsWith("-----BEGIN CERTIFICATE-----\n") || !pem.endsWith("-----END CERTIFICATE-----\n")) {
                allOk = false
            }
        }
        @Assert(allOk, true)
    }

    @TestCase
    func embeddedCertsExactCountAndFingerprintEquivalence() {
        let list = EmbeddedMozillaCaPemList()
        let sb = StringBuilder()
        let fps = HashSet<String>()
        for (pem in list) {
            sb.append(pem.trimAscii())
            sb.append("\n")
            let bodyLines = ArrayList<String>()
            for (line in pem.trimAscii().split("\n")) {
                if (!line.startsWith("-----")) {
                    bodyLines.add(line)
                }
            }
            let der = decodeBase64Ascii(ArrayListStrJoin(bodyLines))
            fps.add(sha256HexOfBytes(der))
        }
        @Assert(fps.size == 113)
        let canonHash = sha256HexOfBytes(sb.toString().toArray())
        @Assert(canonHash == "1013e610f3f1d85f420cf2d90ee0446e368deeb7e1b3aa67f3741ae3e82835fd")
    }

    @TestCase
    func embeddedBundleJoinsAllCertsAndIsCached() {
        let b1 = EmbeddedCaBundle()
        let b2 = EmbeddedCaBundle()
        @Assert(b1 == b2)
        @Assert(countPemMarkers(b1) == EmbeddedMozillaCACount)
        let list = EmbeddedMozillaCaPemList()
        @Assert(b1.contains(list[0].trimAscii()))
        @Assert(b1.contains(list[EmbeddedMozillaCACount - 1].trimAscii()))
    }

    @TestCase
    func lz4DecoderHandlesOverlapAndRejectsCorrupt() {
        // token 0x10 (1 literal 'a', match len 4+4=8) off=1 -> 9 个 'a'，再加纯字面尾块结束
        let comp: Array<Byte> = [0x14, 0x61, 0x01, 0x00, 0x40, 0x61, 0x61, 0x61, 0x61]
        let dec = lz4DecompressBlock(comp, 13)
        var allA = true
        for (b in dec) {
            if (b != UInt8(97)) {
                allA = false
            }
        }
        @Assert(allA, true)
        @Assert(dec.size == 13)

        var badOffset = false
        try {
            let bad1: Array<Byte> = [0x00, 0x01, 0x00]
            let _ = lz4DecompressBlock(bad1, 4)
        } catch (_: IllegalArgumentException) {
            badOffset = true
        }
        @Assert(badOffset, true)

        var overrun = false
        try {
            let bad2: Array<Byte> = [0x50, 0x61, 0x62]
            let _ = lz4DecompressBlock(bad2, 5)
        } catch (_: IllegalArgumentException) {
            overrun = true
        }
        @Assert(overrun, true)
    }

    @TestCase
    func mobileSystemCaProbeFallbackSemantics() {
        // Linux 测试宿主机非移动端：MobileExtraRootCaPem 为空，纯内嵌兜底不变；
        // OHOS/Android 交叉编译时该函数由 @When 移动端分支接管并包含内嵌 113 张兜底。
        ResetCertificate()
        let eff = GetEffectiveCaPem()
        @Assert(eff == EmbeddedCaBundle())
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

func ArrayListStrJoin(parts: ArrayList<String>): String {
    let sb = StringBuilder()
    for (p in parts) {
        sb.append(p)
    }
    return sb.toString()
}
