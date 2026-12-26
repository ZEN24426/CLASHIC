package clashic_control

import std.unittest.*
import std.unittest.testmacro.*
import std.collection.HashMap
import std.collection.ArrayList

/**
 * Scripted HTTP mock for deterministic subscription and README panel tests.
 */
class MockHttpTransport <: HttpTransport {
    private var routes: HashMap<String, HttpResponse> = HashMap<String, HttpResponse>()
    public var requests: ArrayList<HttpRequest> = ArrayList<HttpRequest>()
    public var failUrlPrefix: String = ""

    public init() {}

    public func register(url: String, resp: HttpResponse): Unit {
        this.routes.add(url, resp)
    }

    public func send(req: HttpRequest): HttpTransportResult {
        this.requests.add(req)
        if (!this.failUrlPrefix.isEmpty() && req.url.startsWith(this.failUrlPrefix)) {
            return HttpTransportResult.fail("MOCK_NET_DOWN", "Simulated network failure", detail: req.url)
        }
        if (let Some(resp) <- this.routes.get(req.url)) {
            return HttpTransportResult.success(resp)
        }
        return HttpTransportResult.success(HttpResponse(404, "{\"message\":\"Not Found\"}".toArray()))
    }
}

/**
 * Scripted VPN runtime adapter mock for state machine tests.
 */
class MockVpnAdapter <: VpnRuntimeAdapter {
    public var hotReloadSupported: Bool = false
    public var failActivateProfile: String = ""
    public var failStartProfile: String = ""
    public var failReloadProfile: String = ""
    public var throwOnStartProfile: String = ""
    public var stopCount: Int64 = 0
    public var startCalls: ArrayList<String> = ArrayList<String>()
    public var reloadCalls: ArrayList<String> = ArrayList<String>()
    public var running: Bool = false
    public var active: Option<String> = None
    public var discardedRunIds: ArrayList<Int64> = ArrayList<Int64>()
    public var discardedFds: ArrayList<Int32> = ArrayList<Int32>()

    public init() {}

    public func discardTun(runId: Int64, tunFd: Int32): Unit {
        this.discardedRunIds.add(runId)
        this.discardedFds.add(tunFd)
    }

    public func supportsHotReload(): Bool {
        return this.hotReloadSupported
    }

    public func start(profileId: String, timeoutMs: Int64): VpnAdapterResult {
        let _ = timeoutMs
        this.startCalls.add(profileId)
        if (profileId == this.throwOnStartProfile) {
            throw Exception("boom on start ${profileId}")
        }
        if (profileId == this.failStartProfile) {
            return VpnAdapterResult.fail("MOCK_CORE_START_ERR", "Core rejected config", detail: profileId)
        }
        this.running = true
        this.active = Some(profileId)
        return VpnAdapterResult.success()
    }

    public func stop(timeoutMs: Int64): VpnAdapterResult {
        let _ = timeoutMs
        this.stopCount++
        this.running = false
        return VpnAdapterResult.success()
    }

    public func reload(profileId: String, timeoutMs: Int64): VpnAdapterResult {
        let _ = timeoutMs
        this.reloadCalls.add(profileId)
        if (profileId == this.failReloadProfile) {
            return VpnAdapterResult.fail("MOCK_RELOAD_ERR", "Hot reload unsupported for field", detail: profileId)
        }
        this.active = Some(profileId)
        this.running = true
        return VpnAdapterResult.success()
    }

    public func activateProfile(profileId: String): VpnAdapterResult {
        if (profileId == this.failActivateProfile) {
            return VpnAdapterResult.fail("MOCK_ACTIVATE_ERR", "Profile file missing", detail: profileId)
        }
        this.active = Some(profileId)
        return VpnAdapterResult.success()
    }

    public func isActuallyRunning(): Bool {
        return this.running
    }

    public func currentActiveProfileId(): Option<String> {
        return this.active
    }
}

func buildLargeYaml(targetBytes: Int64): String {
    var sb = "# Large realistic Clash subscription\nmixed-port: 7890\nmode: rule\nproxies:\n"
    var idx: Int64 = 1
    while (sb.size < targetBytes) {
        sb = sb + "  - name: \"Node-${idx}-HK-Premium\"\n" +
            "    type: ss\n" +
            "    server: hk${idx}.example.net\n" +
            "    port: 443\n" +
            "    cipher: aes-256-gcm\n" +
            "    password: \"secret-${idx}\"\n" +
            "    udp: true\n"
        idx++
    }
    sb = sb + "proxy-groups:\n  - name: PROXY\n    type: select\n    proxies:\n      - DIRECT\nrules:\n  - MATCH,PROXY\n"
    return sb
}

func encodeBase64(input: String, urlSafe!: Bool = false, pad!: Bool = true): String {
    let alphabet = if (urlSafe) {
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".toArray()
    } else {
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toArray()
    }
    let data = input.toArray()
    let out = ArrayList<UInt8>()
    var i: Int64 = 0
    while (i < data.size) {
        let b0 = Int64(data[i])
        let b1 = if (i + 1 < data.size) { Int64(data[i + 1]) } else { 0 }
        let b2 = if (i + 2 < data.size) { Int64(data[i + 2]) } else { 0 }
        out.add(alphabet[(b0 >> 2) & 0x3F])
        out.add(alphabet[((b0 << 4) | (b1 >> 4)) & 0x3F])
        if (i + 1 < data.size) {
            out.add(alphabet[((b1 << 2) | (b2 >> 6)) & 0x3F])
        } else if (pad) {
            out.add(61u8)
        }
        if (i + 2 < data.size) {
            out.add(alphabet[b2 & 0x3F])
        } else if (pad) {
            out.add(61u8)
        }
        i += 3
    }
    return String.fromUtf8(out.toArray())
}

@Test
public class ControlPlaneTest {
    @TestCase
    public func testLargeSubscription200KiBAnd16MiBLimit() {
        let transport = MockHttpTransport()
        let largeYaml = buildLargeYaml(205 * 1024)
        @Assert(largeYaml.size > 200 * 1024)

        let respHeaders = HashMap<String, String>()
        respHeaders.add("Subscription-Userinfo", "upload=1024; download=2048; total=1048576; expire=1900000000")
        transport.register("https://sub.example.com/large.yaml", HttpResponse(200, largeYaml.toArray(), headers: respHeaders))

        let engine = SubscriptionEngine(transport)
        let res = engine.fetch("https://sub.example.com/large.yaml")
        @Assert(res.ok)
        @Assert(res.byteSize > 200 * 1024)
        @Assert(res.redirectCount == 0)
        @Assert(res.traffic.isSome())
        let t = res.traffic.getOrThrow()
        @Assert(t.uploadBytes == 1024)
        @Assert(t.downloadBytes == 2048)
        @Assert(t.totalBytes == 1048576)
        @Assert(t.expireTimestamp == 1900000000)

        // Verify Clash-compatible User-Agent sent
        @Assert(transport.requests.size == 1)
        @Assert(transport.requests[0].headers.get("User-Agent").getOrThrow().contains("clash"))

        // Verify > 16 MiB rejected cleanly
        let overLimitBytes = Array<UInt8>(16 * 1024 * 1024 + 1, repeat: 65u8)
        transport.register("https://sub.example.com/huge.yaml", HttpResponse(200, overLimitBytes))
        let hugeRes = engine.fetch("https://sub.example.com/huge.yaml")
        @Assert(!hugeRes.ok)
        @Assert(hugeRes.error.getOrThrow().code == "SUB_SIZE_EXCEEDED")
    }

    @TestCase
    public func testRedirects3HopsAndOver5HopsRejected() {
        let transport = MockHttpTransport()
        let h1 = HashMap<String, String>()
        h1.add("Location", "https://cdn1.example.com/step2")
        let h2 = HashMap<String, String>()
        h2.add("Location", "https://cdn2.example.com/step3")
        let h3 = HashMap<String, String>()
        h3.add("Location", "/final.yaml")
        let okYaml = "mixed-port: 7890\nproxies:\n  - name: a\n    type: direct\nrules:\n  - MATCH,DIRECT\n"

        transport.register("https://start.example.com/sub", HttpResponse(301, Array<UInt8>(), headers: h1))
        transport.register("https://cdn1.example.com/step2", HttpResponse(302, Array<UInt8>(), headers: h2))
        transport.register("https://cdn2.example.com/step3", HttpResponse(307, Array<UInt8>(), headers: h3))
        transport.register("https://cdn2.example.com/final.yaml", HttpResponse(200, okYaml.toArray()))

        let engine = SubscriptionEngine(transport)
        let okRes = engine.fetch("https://start.example.com/sub")
        @Assert(okRes.ok)
        @Assert(okRes.redirectCount == 3)
        @Assert(okRes.finalUrl == "https://cdn2.example.com/final.yaml")

        // Loop detection
        let la = HashMap<String, String>()
        la.add("Location", "https://loop.example.com/b")
        let lb = HashMap<String, String>()
        lb.add("Location", "https://loop.example.com/a")
        transport.register("https://loop.example.com/a", HttpResponse(302, Array<UInt8>(), headers: la))
        transport.register("https://loop.example.com/b", HttpResponse(302, Array<UInt8>(), headers: lb))
        let loopRes = engine.fetch("https://loop.example.com/a")
        @Assert(!loopRes.ok)
        @Assert(loopRes.error.getOrThrow().code == "SUB_REDIRECT_LOOP")

        // > 5 non-loop hops
        for (i in 0..7) {
            let lh = HashMap<String, String>()
            lh.add("Location", "https://chain.example.com/${i + 1}")
            transport.register("https://chain.example.com/${i}", HttpResponse(308, Array<UInt8>(), headers: lh))
        }
        transport.register("https://chain.example.com/7", HttpResponse(200, okYaml.toArray()))
        let tooManyRes = engine.fetch("https://chain.example.com/0")
        @Assert(!tooManyRes.ok)
        @Assert(tooManyRes.error.getOrThrow().code == "SUB_TOO_MANY_REDIRECTS")
    }

    @TestCase
    public func testReadmeSubscriptionFullPipelineAndZeroOverwrite() {
        let transport = MockHttpTransport()
        let storage = MemoryStorageBackend()
        let vault = ProfileVault(storage)

        // Seed existing profile to verify zero overwrite on auth/refresh failure
        let seedContent = "mixed-port: 7890\nproxies:\n  - name: seed\n    type: direct\nrules:\n  - MATCH,DIRECT\n"
        let seedRes = vault.saveProfile("p-readme", "Seed Profile", seedContent.toArray(), sourceUrl: "https://panel.example.com/old-sub")
        @Assert(seedRes.ok)

        // 1) V2Board login rejected must NOT overwrite existing profile
        transport.register(
            "https://panel.example.com/api/v1/passport/auth/login",
            HttpResponse(422, "{\"message\":\"invalid password\"}".toArray())
        )
        let service = ReadmeSubscriptionService(transport)
        let failLogin = service.loginAndImportToVault(
            vault, "p-readme", "My README Sub", "https://panel.example.com", "user@example.com", "wrong"
        )
        @Assert(!failLogin.ok)
        @Assert(failLogin.error.getOrThrow().code == "README_LOGIN_REJECTED")
        @Assert(vault.readProfileString("p-readme").getOrThrow() == seedContent)

        // 2) V2Board login success + 2-hop redirect + >200 KiB YAML into ProfileVault
        let largeYaml = buildLargeYaml(210 * 1024)
        transport.register(
            "https://panel.example.com/api/v1/passport/auth/login",
            HttpResponse(200, "{\"data\":{\"token\":\"tok123\",\"auth_data\":\"Bearer abc\"}}".toArray())
        )
        transport.register(
            "https://panel.example.com/api/v1/user/getSubscribe",
            HttpResponse(200, "{\"data\":{\"subscribe_url\":\"https://panel.example.com/sub?token=tok123\"}}".toArray())
        )
        let redir1 = HashMap<String, String>()
        redir1.add("Location", "https://edge.example.com/yaml/tok123")
        transport.register("https://panel.example.com/sub?token=tok123", HttpResponse(302, Array<UInt8>(), headers: redir1))
        let uiHeaders = HashMap<String, String>()
        uiHeaders.add("subscription-userinfo", "upload=100; download=200; total=50000; expire=2000000000")
        transport.register("https://edge.example.com/yaml/tok123", HttpResponse(200, largeYaml.toArray(), headers: uiHeaders))

        let importOk = service.loginAndImportToVault(
            vault, "p-readme", "My README Sub", "https://panel.example.com", "user@example.com", "goodpass", updatedAtMs: 12345
        )
        @Assert(importOk.ok)
        @Assert(importOk.panelType == "V2Board")
        @Assert(importOk.redirectCount == 1)
        @Assert(importOk.byteSize == largeYaml.size)
        @Assert(vault.readProfileString("p-readme").getOrThrow() == largeYaml)
        let meta = vault.getMetadata("p-readme").getOrThrow()
        @Assert(meta.sourceUrl == "https://panel.example.com/sub?token=tok123")
        @Assert(meta.revision == 2)
        @Assert(meta.traffic.getOrThrow().totalBytes == 50000)

        // 3) Refresh failure (HTTP 500) must leave existing 210 KiB YAML byte-identical
        transport.register("https://edge.example.com/yaml/tok123", HttpResponse(500, "server error".toArray()))
        let refreshFail = service.refreshExisting(vault, "p-readme", updatedAtMs: 99999)
        @Assert(!refreshFail.ok)
        @Assert(refreshFail.error.getOrThrow().code == "SUB_HTTP_STATUS")
        @Assert(vault.readProfileString("p-readme").getOrThrow() == largeYaml)
        @Assert(vault.getMetadata("p-readme").getOrThrow().revision == 2)

        // 4) SSPanel fallback when V2Board returns 404
        transport.register(
            "https://sspanel.example.com/api/v1/passport/auth/login",
            HttpResponse(404, "{\"message\":\"Not Found\"}".toArray())
        )
        let cookieArr: Array<String> = ["uid=42; Path=/", "key=xyz; HttpOnly"]
        transport.register(
            "https://sspanel.example.com/auth/login",
            HttpResponse(200, "{\"ret\":1,\"msg\":\"ok\"}".toArray(), setCookies: cookieArr)
        )
        transport.register(
            "https://sspanel.example.com/user",
            HttpResponse(200, "<a href=\"/link/abc123?clash=1&amp;extend=1\">sub</a>".toArray())
        )
        let ssLogin = service.loginAndFetchSubscriptionUrl("https://sspanel.example.com", "a@b.com", "pass")
        @Assert(ssLogin.ok)
        @Assert(ssLogin.panelType == "SSPanel")
        @Assert(ssLogin.subscriptionUrl == "https://sspanel.example.com/link/abc123?clash=1&extend=1")
    }

    @TestCase
    public func testVpnSessionMachineLockFreeWatchdogAndRollback() {
        let adapter = MockVpnAdapter()
        let sm = VpnSessionMachine(adapter)

        // Start failure resets cleanly to Error and stays unlocked
        adapter.failStartProfile = "bad-p1"
        let failStart = sm.start("bad-p1")
        @Assert(!failStart.ok)
        @Assert(sm.state == VpnSessionState.Error)
        @Assert(sm.lastError.getOrThrow().code == "MOCK_CORE_START_ERR")
        @Assert(sm.canEditOrImportProfile())
        @Assert(sm.canSwitchProfile())

        // Immediately switch to good profile from Error state
        let switchFromErr = sm.switchProfile("good-p1")
        @Assert(switchFromErr.ok)
        @Assert(sm.state == VpnSessionState.Idle)
        @Assert(sm.activeProfileId.getOrThrow() == "good-p1")

        // Watchdog timeout resets cleanly and preserves diagnostic
        let wdRes = sm.handleWatchdogTimeout("tun setup hung 10s")
        @Assert(!wdRes.ok)
        @Assert(sm.state == VpnSessionState.Error)
        @Assert(sm.lastError.getOrThrow().code == "VPN_WATCHDOG_TIMEOUT")
        @Assert(sm.canSwitchProfile())

        // Start good profile
        let startOk = sm.start("good-p1")
        @Assert(startOk.ok)
        @Assert(sm.state == VpnSessionState.Running)
        @Assert(sm.canEditOrImportProfile())

        // Hot reload switch while Running
        adapter.hotReloadSupported = true
        let hotRes = sm.switchProfile("good-p2")
        @Assert(hotRes.ok)
        @Assert(hotRes.usedHotReload)
        @Assert(sm.state == VpnSessionState.Running)
        @Assert(sm.activeProfileId.getOrThrow() == "good-p2")

        // Atomic stop+start switch when hot reload not supported
        adapter.hotReloadSupported = false
        let stopsBefore = adapter.stopCount
        let atomicRes = sm.switchProfile("good-p3")
        @Assert(atomicRes.ok)
        @Assert(!atomicRes.usedHotReload)
        @Assert(adapter.stopCount == stopsBefore + 1)
        @Assert(sm.state == VpnSessionState.Running)
        @Assert(sm.activeProfileId.getOrThrow() == "good-p3")

        // Target switch failure auto-rolls back to good-p3
        adapter.failStartProfile = "broken-p4"
        let rollbackRes = sm.switchProfile("broken-p4")
        @Assert(!rollbackRes.ok)
        @Assert(rollbackRes.rolledBack)
        @Assert(sm.state == VpnSessionState.Running)
        @Assert(sm.activeProfileId.getOrThrow() == "good-p3")
        @Assert(sm.lastError.getOrThrow().code == "VPN_SWITCH_ROLLED_BACK")

        // Foreground reconcile corrects stale Running state when actual runtime stopped
        adapter.running = false
        sm.reconcileFromAdapter()
        @Assert(sm.state == VpnSessionState.Idle)
    }

    @TestCase
    public func testImportPayloadParserAllFiveTiersAndDiagnostics() {
        // Tier 1: clash:// deep link with URL-encoded target
        let deep = ImportPayloadParser.parse("  clash://install-config?url=https%3A%2F%2Fexample.com%2Fsub%3Ftoken%3Dabc%26clash%3D1  ")
        @Assert(deep.ok)
        @Assert(deep.kind.getOrThrow() == ImportPayloadKind.RemoteSubscription)
        @Assert(deep.subscriptionUrl == "https://example.com/sub?token=abc&clash=1")

        // Tier 2: Direct HTTPS URL
        let direct = ImportPayloadParser.parse("\u{FEFF}  https://example.com/clash.yaml\r\n")
        @Assert(direct.ok)
        @Assert(direct.kind.getOrThrow() == ImportPayloadKind.RemoteSubscription)
        @Assert(direct.subscriptionUrl == "https://example.com/clash.yaml")

        // Tier 3: Node share URIs -> valid Clash YAML
        let hy2 = ImportPayloadParser.parse("hy2://pass123@edge.example.com:8443?sni=edge.example.com&insecure=1#HK-Hy2")
        @Assert(hy2.ok)
        @Assert(hy2.kind.getOrThrow() == ImportPayloadKind.NodeShareYaml)
        @Assert(hy2.yamlContent.contains("type: hysteria2"))
        @Assert(hy2.yamlContent.contains("proxy-groups:"))
        @Assert(hy2.yamlContent.contains("rules:"))

        let ssAuth = encodeBase64("aes-256-gcm:mypwd", urlSafe: false, pad: false)
        let ss = ImportPayloadParser.parse("ss://${ssAuth}@1.2.3.4:8388#SS-Node")
        @Assert(ss.ok)
        @Assert(ss.yamlContent.contains("type: ss"))
        @Assert(ss.yamlContent.contains("aes-256-gcm"))

        let trojan = ImportPayloadParser.parse("trojan://tpass@t.example.com:443?sni=sni.example.com#Trojan-Node")
        @Assert(trojan.ok)
        @Assert(trojan.yamlContent.contains("type: trojan"))

        let vless = ImportPayloadParser.parse("vless://11111111-2222-3333-4444-555555555555@v.example.com:443?security=tls&sni=v.example.com&type=ws#VLESS-Node")
        @Assert(vless.ok)
        @Assert(vless.yamlContent.contains("type: vless"))
        @Assert(vless.yamlContent.contains("tls: true"))

        let vmessJson = "{\"add\":\"m.example.com\",\"port\":\"443\",\"id\":\"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\",\"aid\":\"0\",\"net\":\"ws\",\"tls\":\"tls\",\"ps\":\"VMESS-Node\"}"
        let vmessB64 = encodeBase64(vmessJson, urlSafe: false, pad: true)
        let vmess = ImportPayloadParser.parse("vmess://${vmessB64}")
        @Assert(vmess.ok)
        @Assert(vmess.yamlContent.contains("type: vmess"))
        @Assert(vmess.yamlContent.contains("VMESS-Node"))

        // Tier 4: Base64-encoded YAML (URL-safe, no padding) & multi-line node list
        let rawYaml = "# Comment header\nmixed-port: 7890\nproxy-providers:\n  p1:\n    type: http\n"
        let b64Yaml = encodeBase64(rawYaml, urlSafe: true, pad: false)
        let parsedB64Yaml = ImportPayloadParser.parse(b64Yaml)
        @Assert(parsedB64Yaml.ok)
        @Assert(parsedB64Yaml.decodedFromBase64)
        @Assert(parsedB64Yaml.kind.getOrThrow() == ImportPayloadKind.PlainYaml)

        let multiNodes = "hy2://p1@a.example.com:443#N1\ntrojan://p2@b.example.com:443#N2\n"
        let b64Nodes = encodeBase64(multiNodes, urlSafe: false, pad: false)
        let parsedB64Nodes = ImportPayloadParser.parse(b64Nodes)
        @Assert(parsedB64Nodes.ok)
        @Assert(parsedB64Nodes.decodedFromBase64)
        @Assert(parsedB64Nodes.nodeCount == 2)

        // Tier 5: Comment-prefixed YAML with proxy-providers:
        let plainYaml = "\u{FEFF}# Clash Config\r\n# Generated today\r\nproxy-providers:\r\n  provider1:\r\n    type: file\r\n"
        let parsedPlain = ImportPayloadParser.parse(plainYaml)
        @Assert(parsedPlain.ok)
        @Assert(parsedPlain.kind.getOrThrow() == ImportPayloadKind.PlainYaml)

        // Unrecognized input yields clear structured diagnostic
        let bad = ImportPayloadParser.parse("totally-not-a-valid-subscription-or-yaml!!!")
        @Assert(!bad.ok)
        @Assert(bad.error.getOrThrow().code == "IMPORT_UNRECOGNIZED")
        @Assert(bad.error.getOrThrow().detail.contains("prefix=totally-not"))
    }

    @TestCase
    public func testVpnSubStagesRunIdAndDiscardStaleTun() {
        let adapter = MockVpnAdapter()
        let sm = VpnSessionMachine(adapter)

        // Happy path: Idle -> PreparingVpn -> TunReady -> CoreStarting -> Running
        let r1 = sm.beginStart("p1")
        @Assert(r1 == 1)
        @Assert(sm.state == VpnSessionState.PreparingVpn)
        @Assert(sm.deriveState() == VpnSessionState.PreparingVpn)

        let tun1 = sm.markTunReady(r1, 42i32)
        @Assert(tun1.ok)
        @Assert(sm.state == VpnSessionState.TunReady)

        let cs1 = sm.markCoreStarting(r1)
        @Assert(cs1.ok)
        @Assert(sm.state == VpnSessionState.CoreStarting)

        let done1 = sm.completeCoreStart(r1, "p1")
        @Assert(done1.ok)
        @Assert(sm.state == VpnSessionState.Running)
        @Assert(sm.deriveState() == VpnSessionState.Running)

        // Cancel/start a newer runId while old runId arrives late with a TUN fd
        let r2 = sm.beginStart("p2")
        @Assert(r2 > r1)
        let _ = sm.stop()
        let staleTun = sm.markTunReady(r2, 99i32)
        @Assert(!staleTun.ok)
        @Assert(staleTun.discardedStaleTun)
        @Assert(staleTun.error.getOrThrow().code == "VPN_STALE_RUN_DISCARDED")
        @Assert(adapter.discardedRunIds.size == 1)
        @Assert(adapter.discardedRunIds[0] == r2)
        @Assert(adapter.discardedFds[0] == 99i32)

        // Switch failure with keepSelectionOnFailure=true keeps user intent while rolling back runtime
        let _ = sm.start("healthy")
        adapter.failStartProfile = "broken-target"
        let swRes = sm.switchProfile("broken-target", autoRollback: true, keepSelectionOnFailure: true)
        @Assert(!swRes.ok)
        @Assert(swRes.rolledBack)
        @Assert(sm.state == VpnSessionState.Running)
        @Assert(sm.activeProfileId.getOrThrow() == "healthy")
        @Assert(sm.selectedProfileId.getOrThrow() == "broken-target")
    }

    @TestCase
    public func testRefreshAcceptRaceGuardZeroOverwrite() {
        let transport = MockHttpTransport()
        let vault = ProfileVault(MemoryStorageBackend())
        let engine = SubscriptionEngine(transport)

        let oldYaml = "mixed-port: 7890\nproxies:\n  - name: old\n    type: direct\nrules:\n  - MATCH,DIRECT\n"
        let newYaml = "mixed-port: 7890\nproxies:\n  - name: new\n    type: direct\nrules:\n  - MATCH,DIRECT\n"
        let _ = vault.saveProfile("p1", "Main", oldYaml.toArray(), sourceUrl: "https://sub.example.com/v1")
        transport.register("https://sub.example.com/v1", HttpResponse(200, newYaml.toArray()))

        // 1) Deleted in flight -> aborted
        let _ = vault.saveProfile("p-del", "Temp", oldYaml.toArray(), sourceUrl: "https://sub.example.com/v1")
        let _ = vault.deleteProfile("p-del")
        let delGuard = engine.refreshProfile(
            vault, "p-del", "Temp", "https://sub.example.com/v1",
            expectedSourceUrl: Some("https://sub.example.com/v1"),
            expectedRevision: Some(1)
        )
        @Assert(!delGuard.ok)
        @Assert(delGuard.error.getOrThrow().code == "SUB_REFRESH_STALE_ABORTED")
        @Assert(vault.readProfile("p-del").isNone())

        // 2) sourceUrl changed in flight -> aborted, old content untouched
        let _ = vault.updateMetadata("p1", sourceUrl: Some("https://sub.example.com/v2"))
        let urlGuard = engine.refreshProfile(
            vault, "p1", "Main", "https://sub.example.com/v1",
            expectedSourceUrl: Some("https://sub.example.com/v1"),
            expectedRevision: Some(1)
        )
        @Assert(!urlGuard.ok)
        @Assert(urlGuard.error.getOrThrow().code == "SUB_REFRESH_STALE_ABORTED")
        @Assert(vault.readProfileString("p1").getOrThrow() == oldYaml)

        // 3) revision drifted in flight -> aborted, old content untouched
        let _ = vault.updateMetadata("p1", sourceUrl: Some("https://sub.example.com/v1"), bumpRevision: true)
        let revGuard = engine.refreshProfile(
            vault, "p1", "Main", "https://sub.example.com/v1",
            expectedSourceUrl: Some("https://sub.example.com/v1"),
            expectedRevision: Some(1)
        )
        @Assert(!revGuard.ok)
        @Assert(revGuard.error.getOrThrow().code == "SUB_REFRESH_STALE_ABORTED")
        @Assert(vault.readProfileString("p1").getOrThrow() == oldYaml)

        // 4) Matching url + revision -> commits cleanly
        let okRefresh = engine.refreshProfile(
            vault, "p1", "Main", "https://sub.example.com/v1",
            expectedSourceUrl: Some("https://sub.example.com/v1"),
            expectedRevision: Some(2)
        )
        @Assert(okRefresh.ok)
        @Assert(vault.readProfileString("p1").getOrThrow() == newYaml)
    }

    @TestCase
    public func testProxySelectionOptimisticRollbackAndDelayGeneration() {
        let sel = ProxySelectionState()
        let _ = sel.optimisticSelect("PROXY", "HK-01")
        @Assert(sel.getSelected("PROXY").getOrThrow() == "HK-01")
        sel.confirmSelection("PROXY")
        @Assert(!sel.hasPendingRollback("PROXY"))

        // Switch twice before confirm, then rollback -> returns to original confirmed node
        let _ = sel.optimisticSelect("PROXY", "JP-01")
        let _ = sel.optimisticSelect("PROXY", "US-01")
        @Assert(sel.getSelected("PROXY").getOrThrow() == "US-01")
        let reverted = sel.rollbackSelection("PROXY")
        @Assert(reverted.getOrThrow() == "HK-01")
        @Assert(sel.getSelected("PROXY").getOrThrow() == "HK-01")

        // Delay test generation cancelation invalidates old probe generation
        let g1 = sel.nextDelayTestGeneration()
        @Assert(sel.isDelayTestGenerationCurrent(g1))
        let g2 = sel.cancelDelayTests()
        @Assert(!sel.isDelayTestGenerationCurrent(g1))
        @Assert(sel.isDelayTestGenerationCurrent(g2))
    }
}
