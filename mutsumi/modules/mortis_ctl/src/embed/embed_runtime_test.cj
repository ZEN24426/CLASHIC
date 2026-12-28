package mortis_ctl.embed

import std.convert.*
import std.net.TcpSocket
import std.sync.AtomicInt64
import std.unittest.*
import std.unittest.testmacro.*
import raana_pal as raana

private func makeYaml(mixedPort: Int64, ctrlPort: Int64): Array<Byte> {
    let s = "mixed-port: ${mixedPort}\n" +
        "external-controller: 127.0.0.1:${ctrlPort}\n" +
        "allow-lan: false\n" +
        "mode: rule\n" +
        "log-level: silent\n" +
        "proxies: []\n" +
        "proxy-groups: []\n" +
        "rules:\n" +
        "  - MATCH,DIRECT\n"
    return s.toArray()
}

@Test
class EmbedLifecycleStressTests {
    @TestCase
    func tenRoundLifecycleReloadStaleEpochAndNetworkChange() {
        let netEvents = AtomicInt64(0)
        raana.clearNetworkChangeListeners()
        raana.registerNetworkChangeListener({ _ =>
            let _ = netEvents.fetchAdd(1)
        })

        // Drive EmbedSession directly inside Cangjie unit tests to avoid Cangjie 1.2.1
        // cjnative's "@C self-call" runtime bug ("Check failed: module != nullptr").
        // The 10 exported @C mutsumi_cj_* symbols in cabi.cj remain intact for C hosts.
        let s = createSession()
        @Expect(s.id > 0)

        var round: Int64 = 0
        var epoch: Int64 = 10
        while (round < 10) {
            let p1 = 27890 + round
            let c1 = 29090 + round
            let rcStart = s.start(makeYaml(p1, c1), epoch)
            @Expect(rcStart, 0)

            let st1 = s.statusJson()
            @Expect(st1.contains("\"state\":\"running\""))
            @Expect(st1.contains("\"mixed_port\":${p1}"))

            // Corrupt YAML reload must fail cleanly without killing session
            let rcBad = s.reload("mixed-port: [not-a-number\n:::\n".toArray(), epoch + 1)
            @Expect(rcBad != 0)

            // Valid reload with next epoch must succeed
            let p2 = 28890 + round
            let c2 = 30090 + round
            let rcRel = s.reload(makeYaml(p2, c2), epoch + 1)
            @Expect(rcRel, 0)

            // Stale epoch stop must be rejected (-2)
            let rcStale = s.stop(epoch, 1000)
            @Expect(rcStale, -2)

            // Network change callback wired via raana
            let rcNet = s.onNetworkChanged()
            @Expect(rcNet, 0)

            // Stop with valid epoch
            let rcStop = s.stop(epoch + 2, 2000)
            @Expect(rcStop, 0)

            let st2 = s.statusJson()
            @Expect(st2.contains("\"state\":\"stopped\""))

            epoch += 3
            round += 1
        }

        @Expect(netEvents.load(), 10)
        s.destroy()
        raana.clearNetworkChangeListeners()
    }

    @TestCase
    func embedModePatchWhitelistPut405AndTunBoundaries() {
        let s = createSession()
        let rcStart = s.start(makeYaml(27980, 29180), 100)
        @Expect(rcStart, 0)

        // Wait briefly for REST controller to bind
        sleep(Duration.millisecond * 120)

        // 1. PATCH /configs whitelist: mode=global, log-level=debug, allow-lan=true, ipv6=false -> 204
        let (patchCode, _) = rawHttp("127.0.0.1", 29180, "PATCH", "/configs",
            "{\"mode\":\"global\",\"log-level\":\"debug\",\"allow-lan\":true,\"ipv6\":false}")
        @Expect(patchCode, 204)

        let (getCode, getBody) = rawHttp("127.0.0.1", 29180, "GET", "/configs", "")
        @Expect(getCode, 200)
        @Expect(getBody.contains("\"mode\":\"global\""))
        @Expect(getBody.contains("\"log-level\":\"debug\""))
        @Expect(getBody.contains("\"allow-lan\":true"))
        @Expect(getBody.contains("\"ipv6\":false"))

        // Restore rule / info / false / true
        let (restoreCode, _) = rawHttp("127.0.0.1", 29180, "PATCH", "/configs",
            "{\"mode\":\"rule\",\"log-level\":\"info\",\"allow-lan\":false,\"ipv6\":true}")
        @Expect(restoreCode, 204)

        // 2. PATCH /configs with only non-whitelisted field -> 403
        let (denyCode, _) = rawHttp("127.0.0.1", 29180, "PATCH", "/configs", "{\"mixed-port\":12345}")
        @Expect(denyCode, 403)

        // 3. PUT /configs in embedMode -> 405
        let (putCode, _) = rawHttp("127.0.0.1", 29180, "PUT", "/configs", "{}")
        @Expect(putCode, 405)

        // 4. attachTunFd stale epoch & invalid fd boundaries
        @Expect(s.attachTunFd(-1, 1500, 100), -1)
        @Expect(s.attachTunFd(99, 1500, 99), -2)

        // Clean stop
        @Expect(s.stop(101, 2000), 0)
        @Expect(s.attachTunFd(99, 1500, 100), -2)
        s.destroy()
        @Expect(s.attachTunFd(99, 1500, 200), -1)
    }
}

private func rawHttp(host: String, port: UInt16, method: String, path: String, body: String): (Int64, String) {
    let sock = TcpSocket(host, port)
    sock.connect()
    try {
        let bodyBytes = body.toArray()
        let req = "${method} ${path} HTTP/1.1\r\n" +
            "Host: ${host}:${port}\r\n" +
            "Content-Type: application/json\r\n" +
            "Content-Length: ${bodyBytes.size}\r\n" +
            "Connection: close\r\n\r\n" + body
        sock.write(req.toArray())
        let buf = Array<Byte>(4096, repeat: 0)
        var total = ""
        while (true) {
            let n = sock.read(buf)
            if (n <= 0) {
                break
            }
            total = total + String.fromUtf8(buf[0..n])
        }
        var code: Int64 = -1
        let lines = total.split("\r\n")
        if (lines.size > 0) {
            let parts = lines[0].split(" ")
            if (parts.size >= 2) {
                code = Int64.tryParse(parts[1]) ?? -1
            }
        }
        return (code, total)
    } finally {
        sock.close()
    }
}
