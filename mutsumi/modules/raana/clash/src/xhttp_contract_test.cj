package raana_clash

import std.fs
import std.unittest.*
import std.unittest.testmacro.*

@Test
public class XhttpContractTests {
    @TestCase
    public func testVlessXhttpModesAliasesFlowAndSnapshotV3() {
        let cachePath = "/tmp/raana_clash_xhttp_v3_test.json"
        try { if (fs.exists(cachePath)) { fs.remove(cachePath) } } catch (_: Exception) {}
        try {
            let yaml = """
mixed-port: 7890
proxies:
  - name: "xh-stream-one"
    type: vless
    server: 198.51.100.10
    port: 443
    uuid: 00000000-0000-0000-0000-000000000001
    tls: true
    servername: sni.example.test
    alpn: [h2]
    network: xhttp
    flow: null
    xhttp-opts:
      path: "xhttp/secretToken123"
      host: "cdn.example.test"
      mode: stream-one
      no-grpc-header: true
      no-sse-header: true
      x-padding-bytes: "100-500"
      sc-max-each-post-bytes: 524288
      sc-min-posts-interval-ms: 15
      sc-max-buffered-posts: 20
      headers:
        User-Agent: "clash-test/2.0"
        X-Custom-Auth: "super-secret-header-value"
  - name: "xh-packet-up-reality"
    type: vless
    server: 198.51.100.11
    port: 443
    uuid: 00000000-0000-0000-0000-000000000002
    tls: true
    network: splithttp
    flow: xtls-rprx-vision
    reality-opts:
      public-key: pub_dummy_key
      short-id: abcd
    xhttp-opts:
      path: "/split"
      mode: packet-up
  - name: "xh-auto"
    type: vless
    server: 198.51.100.12
    port: 443
    uuid: 00000000-0000-0000-0000-000000000003
    tls: true
    network: xhttp
  - name: "skip-stream-up"
    type: vless
    server: 198.51.100.13
    port: 443
    uuid: 00000000-0000-0000-0000-000000000004
    tls: true
    network: xhttp
    xhttp-opts:
      mode: stream-up
  - name: "skip-dl-settings"
    type: vless
    server: 198.51.100.14
    port: 443
    uuid: 00000000-0000-0000-0000-000000000005
    tls: true
    network: xhttp
    xhttp-opts:
      mode: packet-up
      download-settings:
        path: /dl
  - name: "skip-vmess-xhttp"
    type: vmess
    server: 198.51.100.15
    port: 443
    uuid: 00000000-0000-0000-0000-000000000006
    network: xhttp
proxy-groups:
  - name: "MAIN"
    type: select
    proxies: ["xh-stream-one", "xh-packet-up-reality", "xh-auto", "skip-stream-up", "skip-dl-settings", "skip-vmess-xhttp"]
rules:
  - MATCH,MAIN
"""
            let bytes = yaml.toArray()
            let (cfg1, err1, hit1) = UnmarshalClashConfigWithCache(bytes, cachePath)
            @Expect(err1.isNone(), true)
            @Expect(hit1, false)
            @Expect(cfg1.Proxy.size, 3)
            @Expect(GetLatestReport().skippedProxies.size, 3)
            @Expect(GetLatestReport().warnings.size >= 4, true) // 1 flow warning + 3 skip warnings

            // Verify flow was warned and cleared on xh-packet-up-reality
            @Expect(cfg1.Proxy[1].flow, "")
            @Expect(cfg1.Proxy[1].network, "xhttp")
            @Expect(cfg1.Proxy[1].xhttp.mode, "packet-up")
            @Expect(cfg1.Proxy[2].xhttp.mode, "auto")
            @Expect(cfg1.Proxy[2].xhttp.path, "/")

            // Verify skip reasons & non-zero line numbers
            var sawStreamUp = false
            var sawDownload = false
            var sawNonVless = false
            for (sp in GetLatestReport().skippedProxies) {
                @Expect(sp.line > 0, true)
                if (sp.name == "skip-stream-up" && sp.reason.contains("stream-up")) { sawStreamUp = true }
                if (sp.name == "skip-dl-settings" && sp.reason.contains("download-settings")) { sawDownload = true }
                if (sp.name == "skip-vmess-xhttp" && sp.reason.contains("vmess")) { sawNonVless = true }
            }
            @Expect(sawStreamUp, true)
            @Expect(sawDownload, true)
            @Expect(sawNonVless, true)

            // Snapshot v3 roundtrip hit
            let (cfg2, err2, hit2) = UnmarshalClashConfigWithCache(bytes, cachePath)
            @Expect(err2.isNone(), true)
            @Expect(hit2, true)
            let p0 = cfg2.Proxy[0]
            @Expect(p0.network, "xhttp")
            @Expect(p0.xhttp.present, true)
            @Expect(p0.xhttp.path, "/xhttp/secretToken123")
            @Expect(p0.xhttp.host, "cdn.example.test")
            @Expect(p0.xhttp.mode, "stream-one")
            @Expect(p0.xhttp.noGrpcHeader, true)
            @Expect(p0.xhttp.noSseHeader, true)
            @Expect(p0.xhttp.xPaddingBytes, "100-500")
            @Expect(p0.xhttp.scMaxEachPostBytes, 524288)
            @Expect(p0.xhttp.scMinPostsIntervalMs, 15)
            @Expect(p0.xhttp.scMaxBufferedPosts, 20)
            @Expect(p0.xhttp.headers.size, 2)
            @Expect(p0.xhttp.headers[1].key, "X-Custom-Auth")
            @Expect(p0.xhttp.headers[1].value, "super-secret-header-value")

            // Snapshot v2 file triggers fallback & atomic rewrite to v3
            let rawV3 = String.fromUtf8(fs.File.readFrom(cachePath))
            @Expect(rawV3.contains("\"schema_version\":3"), true)
            fs.File.writeTo(cachePath, rawV3.replace("\"schema_version\":3", "\"schema_version\":2").toArray())
            let (_, err3, hit3) = UnmarshalClashConfigWithCache(bytes, cachePath)
            @Expect(err3.isNone(), true)
            @Expect(hit3, false)
            @Expect(String.fromUtf8(fs.File.readFrom(cachePath)).contains("\"schema_version\":3"), true)
        } finally {
            try { if (fs.exists(cachePath)) { fs.remove(cachePath) } } catch (_: Exception) {}
            try { if (fs.exists("${cachePath}.tmp")) { fs.remove("${cachePath}.tmp") } } catch (_: Exception) {}
        }
    }

    @TestCase
    public func testRedactXhttpOptsAndSensitiveHeaders() {
        let raw = """
proxies:
  - name: "xh-test"
    type: vless
    server: origin.secret-node.test
    port: 443
    network: xhttp
    xhttp-opts:
      mode: packet-up
      path: /xhttp/randomSecretSeg987?k=v
      host: cdn.secret-domain.test
      headers:
        User-Agent: "mutsumi-test/1.0"
        Authorization: "Bearer super-secret-bearer"
        Cookie: "sid=secret-cookie-val"
        X-Custom-Gate: "private-gate-token"
"""
        let red = redactSensitiveText(raw)
        @Expect(!red.contains("randomSecretSeg987"), true)
        @Expect(!red.contains("cdn.secret-domain.test"), true)
        @Expect(!red.contains("origin.secret-node.test"), true)
        @Expect(!red.contains("super-secret-bearer"), true)
        @Expect(!red.contains("secret-cookie-val"), true)
        @Expect(!red.contains("private-gate-token"), true)

        @Expect(red.contains("network: xhttp"), true)
        @Expect(red.contains("mode: packet-up"), true)
        @Expect(red.contains("port: 443"), true)
        @Expect(red.contains("/xhttp/<redacted-path>?<redacted>"), true)
        @Expect(red.contains("User-Agent: \"mutsumi-test/1.0\""), true)
    }
}
