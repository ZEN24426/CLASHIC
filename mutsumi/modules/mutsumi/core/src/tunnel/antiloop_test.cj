package mutsumi_core.tunnel

import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.netip
import mutsumi_contract.constant

func altIp(s: String): netip.Addr {
    return netip.ParseAddr(s).getOrThrow()
}

func altBlocked(host: String, dstIp: netip.Addr, port: Int64): Unit {
    let err = CheckProxyLoop(host, dstIp, UInt16(port))
    @Assert(err.isSome())
    @Assert(err.getOrThrow().message.startsWith("proxy loop detected: "))
}

func altAllowed(host: String, dstIp: netip.Addr, port: Int64): Unit {
    @Assert(CheckProxyLoop(host, dstIp, UInt16(port)).isNone())
}

@Test
class AntiLoopTests {
    @TestCase
    func blocksLoopbackAndUnspecifiedTargetsOnActivePorts(): Unit {
        ClearAllAntiLoopBindings()
        try {
            UpdateAntiLoopEndpoints("proxy",
                ["127.0.0.1:7890", "[::1]:7891", "0.0.0.0:7892", "[::]:7893"], [])
            altBlocked("127.0.0.1", netip.Addr(), 7890)
            altBlocked("127.0.0.2", netip.Addr(), 7890)
            altBlocked("127.255.255.1", netip.Addr(), 7890)
            altBlocked("0.0.0.0", netip.Addr(), 7892)
            altBlocked("::1", netip.Addr(), 7891)
            altBlocked("::", netip.Addr(), 7893)
            altBlocked("localhost", netip.Addr(), 7890)
            altBlocked("LOCALHOST", netip.Addr(), 7890)
            altBlocked("", altIp("127.0.0.1"), 7890)
            altBlocked("", altIp("::1"), 7891)
            altBlocked("[::1]", netip.Addr(), 7891)

            // 本机非入站端口放行
            altAllowed("127.0.0.1", netip.Addr(), 9999)
            altAllowed("localhost", netip.Addr(), 9999)
            altAllowed("::1", netip.Addr(), 9999)
            // 远端目标即使命中活跃端口也放行
            altAllowed("8.8.8.8", altIp("8.8.8.8"), 7890)
            altAllowed("example.com", altIp("93.184.216.34"), 7890)
            altAllowed("", altIp("1.1.1.1"), 7890)
            // 端口 0 不拦截
            altAllowed("127.0.0.1", netip.Addr(), 0)

            // 畸形端点不崩溃且不污染表
            UpdateAntiLoopEndpoints("bad", ["", "bad", ":0", "host:notaport", "127.0.0.1:99999"], ["not-an-ip", "*"])
            altBlocked("127.0.0.1", netip.Addr(), 7890)
            altAllowed("127.0.0.1", netip.Addr(), 9999)
        } finally {
            ClearAllAntiLoopBindings()
        }
    }

    @TestCase
    func reloadReplacesOldPortsAndExplicitBindAddresses(): Unit {
        ClearAllAntiLoopBindings()
        try {
            UpdateAntiLoopEndpoints("explicit", ["192.168.50.10:8080"], [])
            altBlocked("192.168.50.10", netip.Addr(), 8080)
            altBlocked("", altIp("192.168.50.10"), 8080)
            altAllowed("192.168.50.11", netip.Addr(), 8080)

            UpdateAntiLoopEndpoints("explicit", ["127.0.0.1:8081"], [])
            altAllowed("127.0.0.1", netip.Addr(), 8080)
            altBlocked("127.0.0.1", netip.Addr(), 8081)
            altAllowed("192.168.50.10", netip.Addr(), 8080)

            UpdateAntiLoopEndpoints("proxy", ["127.0.0.1:9000"], ["192.168.77.7"])
            altBlocked("192.168.77.7", netip.Addr(), 9000)
            altAllowed("192.168.77.7", netip.Addr(), 9999)

            ClearAntiLoopSource("explicit")
            altAllowed("127.0.0.1", netip.Addr(), 8081)
            altBlocked("127.0.0.1", netip.Addr(), 9000)
            ClearAntiLoopSource("proxy")
            altAllowed("127.0.0.1", netip.Addr(), 9000)
        } finally {
            ClearAllAntiLoopBindings()
        }
    }

    @TestCase
    func metadataGuardAndMultiSourceIsolation(): Unit {
        ClearAllAntiLoopBindings()
        try {
            UpdateAntiLoopEndpoints("proxy", ["127.0.0.1:7890"], [])
            UpdateAntiLoopEndpoints("controller-tcp", ["127.0.0.1:9090"], [])
            UpdateAntiLoopEndpoints("explicit", ["10.1.2.3:8080"], [])

            let mdHost = constant.Metadata()
            mdHost.Host = "localhost"
            mdHost.DstPort = UInt16(7890)
            let e1 = CheckProxyLoopMetadata(mdHost)
            @Assert(e1.isSome())
            @Assert(e1.getOrThrow().message.contains("proxy loop detected: ") &&
                e1.getOrThrow().message.contains(":7890"))

            let mdResolved = constant.Metadata()
            mdResolved.Host = "example.com"
            mdResolved.DstIP = altIp("127.0.0.1")
            mdResolved.DstPort = UInt16(7890)
            @Assert(CheckProxyLoopMetadata(mdResolved).isSome())

            let mdLoopIp = constant.Metadata()
            mdLoopIp.DstIP = altIp("127.0.0.1")
            mdLoopIp.DstPort = UInt16(7890)
            @Assert(CheckProxyLoopMetadata(mdLoopIp).isSome())

            let mdRemote = constant.Metadata()
            mdRemote.Host = "example.com"
            mdRemote.DstIP = altIp("93.184.216.34")
            mdRemote.DstPort = UInt16(7890)
            @Assert(CheckProxyLoopMetadata(mdRemote).isNone())

            let mdOtherPort = constant.Metadata()
            mdOtherPort.Host = "127.0.0.1"
            mdOtherPort.DstPort = UInt16(9999)
            @Assert(CheckProxyLoopMetadata(mdOtherPort).isNone())

            let mdZero = constant.Metadata()
            mdZero.Host = "127.0.0.1"
            mdZero.DstPort = UInt16(0)
            @Assert(CheckProxyLoopMetadata(mdZero).isNone())

            let mdCtrl = constant.Metadata()
            mdCtrl.Host = "localhost"
            mdCtrl.DstPort = UInt16(9090)
            @Assert(CheckProxyLoopMetadata(mdCtrl).isSome())

            let mdExplicit = constant.Metadata()
            mdExplicit.Host = "10.1.2.3"
            mdExplicit.DstPort = UInt16(8080)
            @Assert(CheckProxyLoopMetadata(mdExplicit).isSome())

            ClearAntiLoopSource("proxy")
            @Assert(CheckProxyLoop("localhost", netip.Addr(), UInt16(7890)).isNone())
            @Assert(CheckProxyLoop("localhost", netip.Addr(), UInt16(9090)).isSome())
            ClearAntiLoopSource("controller-tcp")
            @Assert(CheckProxyLoop("localhost", netip.Addr(), UInt16(9090)).isNone())
            @Assert(CheckProxyLoop("10.1.2.3", netip.Addr(), UInt16(8080)).isSome())

            let active = AntiLoopActivePorts()
            var sawExplicit = false
            for (p in active) {
                if (p == UInt16(8080)) {
                    sawExplicit = true
                }
            }
            @Assert(sawExplicit)

            ClearAllAntiLoopBindings()
            @Assert(CheckProxyLoop("10.1.2.3", netip.Addr(), UInt16(8080)).isNone())
            @Assert(AntiLoopActivePorts().size == 0)
        } finally {
            ClearAllAntiLoopBindings()
        }
    }
}
