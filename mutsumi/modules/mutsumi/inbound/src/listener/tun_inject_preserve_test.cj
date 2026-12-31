package mutsumi_inbound.listener

import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.net
import mutsumi_contract.constant
import mutsumi_core.component.nat
import mutsumi_inbound.listener.config as LC

class InjectPreserveStubTunnel <: constant.Tunnel {
    public func HandleTCPConn(conn: net.Conn, metadata: constant.Metadata): Unit {
        throw Exception("stub tunnel unused in preserve branch")
    }
    public func HandleUDPPacket(packet: constant.UDPPacket, metadata: constant.Metadata): Unit {
        throw Exception("stub tunnel unused in preserve branch")
    }
    public func NatTable(): constant.NatTableT {
        return nat.Table()
    }
}

@Test
class TunInjectPreserveTests {
    @TestCase
    func reloadWithTunDisabledKeepsRuntimeInjectedFd() {
        let stub = InjectPreserveStubTunnel()
        let prev = tunInjectedFd
        tunInjectedFd = 4242
        let conf = LC.Tun()
        conf.Enable = false
        ReCreateTun(conf, stub)
        // 修复点：宿主注入 fd 在 tun.enable=false 的 reload 中不被 stopTun 清零。
        @Assert(InjectedTunFd() == 4242)
        @Assert(!TunActive())
        tunInjectedFd = prev
    }

    @TestCase
    func reloadWithTunDisabledAndNoInjectionStaysClean() {
        let stub = InjectPreserveStubTunnel()
        tunInjectedFd = 0
        let conf = LC.Tun()
        conf.Enable = false
        ReCreateTun(conf, stub)
        @Assert(InjectedTunFd() == 0)
        @Assert(!TunActive())
    }
}
