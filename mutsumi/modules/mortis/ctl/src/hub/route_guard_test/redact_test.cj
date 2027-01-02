package mortis_ctl.hub.route_guard_test

import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

import mutsumi_log.log

@Test
class LogRedactionTests {
    @TestCase
    func authorizationHeadersAreRedactedAndSchemeKept() {
        @Expect(log.RedactSensitive("Authorization: Bearer abc.def-123"), "Authorization: Bearer <redacted>")
        @Expect(log.RedactSensitive("Authorization: Basic dXNlcjpwYXNz"), "Authorization: Basic <redacted>")
        @Expect(log.RedactSensitive("Proxy-Authorization: Bearer pxy-token-9"), "Proxy-Authorization: Bearer <redacted>")
        @Expect(log.RedactSensitive("{\"Authorization\": \"Bearer tok_xyz\"}"), "{\"Authorization\": \"Bearer <redacted>\"}")
        let line = log.RedactSensitive("Authorization: Bearer top-secret-value")
        @Expect(line.contains("top-secret-value"), false)
        @Expect(line.contains("Bearer <redacted>"), true)
    }

    @TestCase
    func urlUserInfoPasswordIsRedacted() {
        @Expect(log.RedactSensitive("ss://aes-256-gcm:secret@1.2.3.4:8388#tag"),
            "ss://aes-256-gcm:<redacted>@1.2.3.4:8388#tag")
        @Expect(log.RedactSensitive("https://alice:toppass@example.com:8443/path"),
            "https://alice:<redacted>@example.com:8443/path")
        let line = log.RedactSensitive("dial https://user:p@ss@proxy.example.com:443/x")
        @Expect(line.contains("p@ss"), false)
        @Expect(line.contains("proxy.example.com:443/x"), true)
    }

    @TestCase
    func jsonYamlKvSensitiveKeysAreRedacted() {
        @Expect(log.RedactSensitive("{\"password\":\"s3cr3t\",\"user\":\"bob\"}"),
            "{\"password\":\"<redacted>\",\"user\":\"bob\"}")
        @Expect(log.RedactSensitive("{\"uuid\": \"550e8400-e29b-41d4\", \"access_token\": \"abc\"}"),
            "{\"uuid\": \"<redacted>\", \"access_token\": \"<redacted>\"}")
        @Expect(log.RedactSensitive("password: hunter2\nhost: example.com\n"), "password: <redacted>\nhost: example.com\n")
        @Expect(log.RedactSensitive("  token: \"abc def\"  # comment"), "  token: \"<redacted>\"  # comment")
        @Expect(log.RedactSensitive("token=abc123&password=xyz&user=bob"),
            "token=<redacted>&password=<redacted>&user=bob")
        @Expect(log.RedactSensitive("obfs-password: obfspass\nprivate-key: \"k1\"\nauth_str: authval\nPSK: p1"),
            "obfs-password: <redacted>\nprivate-key: \"<redacted>\"\nauth_str: <redacted>\nPSK: <redacted>")
        @Expect(log.RedactSensitive("passwd=oldpwd;secret=shh;uuid=u1;obfs-password=x"),
            "passwd=<redacted>;secret=<redacted>;uuid=<redacted>;obfs-password=<redacted>")
    }

    @TestCase
    func redactionIsIdempotent() {
        let samples: Array<String> = [
            "Authorization: Bearer abc123",
            "Authorization: Basic xyz",
            "https://alice:pass@example.com:8443/path",
            "{\"password\":\"s3cr3t\",\"token\":\"t1\"}",
            "password: hunter2",
            "token=abc123&user=bob"
        ]
        for (s in samples) {
            let once = log.RedactSensitive(s)
            let twice = log.RedactSensitive(once)
            @Expect(twice, once)
        }
    }

    @TestCase
    func ordinaryTextIsNotDamaged() {
        let samples: Array<String> = [
            "https://example.com:8443/path?status=200",
            "127.0.0.1:7890",
            "dial 10.0.0.1:443 via proxy.example.com:7890",
            "status=502 upstream dial failed",
            "token expired after 30s",
            "uuid is missing",
            "user@example.com",
            "GET /proxies/name/delay HTTP/1.1 200 OK",
            "error code 429 Too Many Requests"
        ]
        for (s in samples) {
            @Expect(log.RedactSensitive(s), s)
        }
        @Expect(log.RedactSensitive(""), "")
    }

    @TestCase
    func eventPayloadAndLogStreamAreRedacted() {
        let ev = log.Event(log.LogLevel.INFO, "stream password=topsecret123 host=example.com")
        @Expect(ev.Payload.contains("topsecret123"), false)
        @Expect(ev.Payload.contains("<redacted>"), true)
        @Expect(ev.Payload.contains("host=example.com"), true)
        let formatted = log.FormatEventLine(ev)
        @Expect(formatted.contains("topsecret123"), false)
        @Expect(formatted.contains("example.com"), true)

        let before = log.SubscriberCount()
        let prevLevel = log.Level()
        log.SetLevel(log.LogLevel.SILENT)
        let sub = log.Subscribe()
        try {
            log.Infoln("stream password=topsecret123 host=example.com")
            var got: Option<log.Event> = None
            var waited: Int64 = 0
            while (got.isNone() && waited < 2000) {
                got = sub.Poll()
                if (got.isNone()) {
                    sleep(Duration.millisecond * 5)
                    waited += 5
                }
            }
            @Expect(got.isSome(), true)
            let payload = got.getOrThrow().Payload
            @Expect(payload.contains("topsecret123"), false)
            @Expect(payload.contains("<redacted>"), true)
        } finally {
            log.UnSubscribe(sub)
            log.SetLevel(prevLevel)
        }
        @Expect(log.SubscriberCount(), before)

        var fatalCaught = false
        try {
            log.Fatalln("token=fatalleak")
        } catch (e: Exception) {
            fatalCaught = true
            @Expect(e.message.contains("fatalleak"), false)
            @Expect(e.message.contains("<redacted>"), true)
        }
        @Expect(fatalCaught, true)
    }
}
