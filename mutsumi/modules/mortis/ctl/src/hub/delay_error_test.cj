package mortis_ctl.hub

import std.unittest.*
import std.unittest.testmacro.*

import mortis_ctl.hub.route.sanitizeDelayError

@Test
class DelayErrorSanitizeTests {
    @TestCase
    func emptyAndControlCharsSanitized() {
        @Assert(sanitizeDelayError("") == "")
        @Assert(sanitizeDelayError("   \r\n\t  ") == "")
        let dirty = "line1\r\n\tline2\u{0007}end"
        @Assert(sanitizeDelayError(dirty) == "line1 line2 end")
    }

    @TestCase
    func preservesTlsVerifyAndTimeoutDetails() {
        let tlsErr = "tls: handshake failed: SSL_connect error=1 verify=18(self-signed certificate)"
        @Assert(sanitizeDelayError(tlsErr) == tlsErr)
        let timeoutErr = "i/o timeout"
        @Assert(sanitizeDelayError(timeoutErr) == timeoutErr)
    }

    @TestCase
    func truncatesOverlongAndRedactsCredentials() {
        var longMsg = ""
        var i: Int64 = 0
        while (i < 220) {
            longMsg += "a"
            i += 1
        }
        let truncated = sanitizeDelayError(longMsg)
        @Assert(truncated.size == 160)

        let cred = "connect failed password=supersecret&token=xyz123 ok"
        let red = sanitizeDelayError(cred)
        @Assert(!red.contains("supersecret"))
        @Assert(!red.contains("xyz123"))
        @Assert(red.contains("password=<redacted>"))
        @Assert(red.contains("token=<redacted>"))
    }
}
