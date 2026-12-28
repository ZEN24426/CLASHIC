package mortis_ctl.embed

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*
import mutsumi_base.common.base64.StdEncoding
import mutsumi_contract.{
    AuthUserSpec,
    ListenerSpec,
    OverrideProxyNameSpec,
    OverrideSpec,
    ProxyProviderSpec,
    RuleProviderSpec
}
import mutsumi_core.rules as R
import mutsumi_core.rules.provider as RP
import mutsumi_inbound.listener
import mutsumi_inbound.listener.inbound as IN
import mutsumi_outbound.adapter.provider as PP
import mutsumi_schema.common.convert
import raana_clash

@Test
public class BatchBEndToEndTests {
    @TestCase
    public func testConvertsV2RayOverrideAndProxyProviderSpec() {
        raana_clash.registerProviderCodecs()
        let rawLinks = "ss://YWVzLTEyOC1nY206cGFzcw@198.51.100.31:8388#SS-Node\n" +
            "vless://00000000-0000-0000-0000-000000000003@198.51.100.32:443?security=tls&sni=edge.example.test&type=ws&path=/ws#VL-Node\n"
        let b64 = StdEncoding.encode(rawLinks.toArray()).toArray()
        let specs = convert.ConvertsV2Ray(b64)
        @Expect(specs.size, 2)
        @Expect(specs[0].proxyType, "ss")
        @Expect(specs[0].name, "SS-Node")
        @Expect(specs[0].port, 8388)
        @Expect(specs[1].proxyType, "vless")
        @Expect(specs[1].tls.sni, "edge.example.test")
        @Expect(specs[1].ws.present, true)

        // applyOverrideToSpec
        let ov = OverrideSpec()
        ov.tfo = Some(true)
        ov.udp = Some(true)
        ov.skipCertVerify = Some(true)
        ov.dialerProxy = Some("relay")
        ov.additionalPrefix = Some("[OV] ")
        ov.additionalSuffix = Some("!")
        ov.proxyName.add(OverrideProxyNameSpec("SS-(\\w+)", "Shadowsocks-$1"))
        PP.applyOverrideToSpec(ov, specs[0])
        @Expect(specs[0].name, "[OV] Shadowsocks-Node!")
        @Expect(specs[0].dialer.tfo, true)
        @Expect(specs[0].dialer.dialerProxy, "relay")
        @Expect(specs[0].udp, true)
        @Expect(specs[0].tls.skipCertVerify, true)

        // ParseProxyProviderSpec inline (clear dialerProxy since test tunnel is None)
        specs[0].dialer.dialerProxy = ""
        let ppSpec = ProxyProviderSpec()
        ppSpec.name = "inline-pp"
        ppSpec.providerType = "inline"
        ppSpec.payload.add(specs[0])
        let pd = PP.ParseProxyProviderSpec("inline-pp", ppSpec, None)
        @Expect(pd.Count(), 1)
        @Expect(pd.Proxies()[0].Name(), "[OV] Shadowsocks-Node!")

        // override-expr rejected
        let badSpec = ProxyProviderSpec()
        badSpec.name = "bad-pp"
        badSpec.providerType = "inline"
        badSpec.hasOverrideExpr = true
        var threw = false
        try {
            let _ = PP.ParseProxyProviderSpec("bad-pp", badSpec, None)
        } catch (e: UnsupportedException) {
            threw = true
        }
        @Expect(threw, true)
    }

    @TestCase
    public func testRuleProviderSpecAndInboundListenerSpecs() {
        let rpSpec = RuleProviderSpec()
        rpSpec.name = "inline-rp"
        rpSpec.providerType = "inline"
        rpSpec.behavior = "domain"
        rpSpec.payload = ArrayList<String>(["+.example.test"])
        let rp = RP.ParseRuleProviderSpec("inline-rp", rpSpec, R.ParseRule)
        @Expect(rp.Name(), "inline-rp")

        // ListenerSpec: mixed, socks, http, tunnel, vless, shadowsocks
        let mixed = ListenerSpec()
        mixed.listenerType = "mixed"
        mixed.name = "m1"
        mixed.listen = "127.0.0.1"
        mixed.port = "0"
        mixed.authUsers.add(AuthUserSpec("u1", "p1"))
        let lMixed = IN.ParseListenerSpec(mixed)
        @Expect(lMixed.Name(), "m1")
        lMixed.Close()

        let socks = ListenerSpec()
        socks.listenerType = "socks"
        socks.name = "s1"
        socks.listen = "127.0.0.1"
        socks.port = "0"
        let lSocks = IN.ParseListenerSpec(socks)
        @Expect(lSocks.Name(), "s1")
        lSocks.Close()

        let http = ListenerSpec()
        http.listenerType = "http"
        http.name = "h1"
        http.listen = "127.0.0.1"
        http.port = "0"
        let lHttp = IN.ParseListenerSpec(http)
        @Expect(lHttp.Name(), "h1")
        lHttp.Close()

        let tunnel = ListenerSpec()
        tunnel.listenerType = "tunnel"
        tunnel.name = "t1"
        tunnel.listen = "127.0.0.1"
        tunnel.port = "0"
        tunnel.network = ArrayList<String>(["tcp"])
        tunnel.target = "192.0.2.1:443"
        let lTunnel = IN.ParseListenerSpec(tunnel)
        @Expect(lTunnel.Name(), "t1")
        lTunnel.Close()

        let ssCfg = listener.decodeShadowsocksServerJson(
            "{\"enable\":true,\"listen\":\":18388\",\"cipher\":\"aes-128-gcm\",\"password\":\"pw\",\"udp\":true,\"simple-obfs\":{\"enable\":true,\"mode\":\"http\"}}"
        )
        @Expect(ssCfg.Enable, true)
        @Expect(ssCfg.Listen, ":18388")
        @Expect(ssCfg.Cipher, "aes-128-gcm")
        @Expect(ssCfg.Udp, true)
        @Expect(ssCfg.SimpleObfs.Enable, true)
        @Expect(ssCfg.SimpleObfs.Mode, "http")
    }
}
