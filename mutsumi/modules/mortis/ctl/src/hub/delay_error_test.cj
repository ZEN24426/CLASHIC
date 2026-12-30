package mortis_ctl.hub

import std.unittest.*
import std.unittest.testmacro.*

import mortis_ctl.hub.route.{formatDelayErrorMessage, sanitizeDelayError}

@Test
class DelayErrorSanitizeTests {
    @TestCase
    func formatDelayErrorIncludesVerifyAndRedactsSecret() {
        let msg = formatDelayErrorMessage(Some(Exception(
            "tls: handshake failed: SSL_connect error=1 verify=18(self-signed certificate) secret=abc123"
        )))
        @Assert(msg.startsWith("An error occurred in the delay test: "))
        @Assert(msg.contains("verify=18(self-signed certificate)"))
        @Assert(!msg.contains("abc123"))
        @Assert(msg.contains("secret=<redacted>"))

        // Subsequent None call must stay clean (no cross-call pollution)
        @Assert(formatDelayErrorMessage(None) == "An error occurred in the delay test")
        // Empty exception message falls back cleanly
        @Assert(formatDelayErrorMessage(Some(Exception("   \n\t"))) == "An error occurred in the delay test")
    }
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
