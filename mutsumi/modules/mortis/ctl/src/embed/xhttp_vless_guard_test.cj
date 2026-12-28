package mortis_ctl.embed

import std.unittest.*
import std.unittest.testmacro.*
import mutsumi_contract.{ProxySpec, XhttpHeaderSpec}
import mutsumi_outbound.adapter
import mutsumi_outbound.adapter.outbound

@Test
public class XhttpVlessGuardTests {
    @TestCase
    public func testParseProxySpecAndNewVlessXhttpGuards() {
        // 1. Valid VLESS+XHTTP via ParseProxySpec
        let spec = ProxySpec()
        spec.name = "ok-xhttp"
        spec.proxyType = "vless"
        spec.server = "127.0.0.1"
        spec.port = 443
        spec.hasPort = true
        spec.uuid = "00000000-0000-0000-0000-000000000001"
        spec.network = "splithttp"
        spec.tls.enabled = true
        spec.xhttp.present = true
        spec.xhttp.path = "/xhttp"
        spec.xhttp.host = "cdn.example.test"
        spec.xhttp.mode = "packet-up"
        spec.xhttp.headers.add(XhttpHeaderSpec("X-Test", "1"))
        let (pxOpt, pxErr) = adapter.ParseProxySpec(spec, Array<adapter.ProxyOption>())
        @Assert(pxErr.isNone(), true)
        @Assert(pxOpt.getOrThrow().Name(), "ok-xhttp")

        // 2. Reject stream-up
        let badMode = outbound.VlessOption()
        badMode.Name = "bad-mode"
        badMode.Server = "127.0.0.1"
        badMode.Port = 443
        badMode.UUID = "00000000-0000-0000-0000-000000000001"
        badMode.Network = "xhttp"
        badMode.XhttpOpts.Mode = "stream-up"
        let (_, errMode) = outbound.NewVless(badMode)
        @Assert(errMode.isSome(), true)

        // 3. Reject download-settings
        let badDl = outbound.VlessOption()
        badDl.Name = "bad-dl"
        badDl.Server = "127.0.0.1"
        badDl.Port = 443
        badDl.UUID = "00000000-0000-0000-0000-000000000001"
        badDl.Network = "xhttp"
        badDl.XhttpOpts.HasDownloadSettings = true
        let (_, errDl) = outbound.NewVless(badDl)
        @Assert(errDl.isSome(), true)

        // 4. Reject non-empty flow on xhttp
        let badFlow = outbound.VlessOption()
        badFlow.Name = "bad-flow"
        badFlow.Server = "127.0.0.1"
        badFlow.Port = 443
        badFlow.UUID = "00000000-0000-0000-0000-000000000001"
        badFlow.Network = "xhttp"
        badFlow.Flow = "xtls-rprx-vision"
        let (_, errFlow) = outbound.NewVless(badFlow)
        @Assert(errFlow.isSome(), true)
    }
}
