package mutsumi_base.common.net

import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.netip

@When[os != "Windows"]
func c55OptInt(fd: Int32, level: Int32, opt: Int32): Int32 {
    let (v, err) = ntcGetIntRaw(fd, level, opt)
    if (err.isSome()) {
        throw err.getOrThrow()
    }
    return v
}

@When[os != "Windows"]
@Test
class C55TcpSocketOptionsTests {
    @TestCase
    func nativeAcceptAndDialApplyNoDelayAndKeepAlive() {
        let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 16)
        @Assert(lerr.isNone())
        let ln = lnOpt.getOrThrow()
        let port = (ln.Addr() as UDPAddr).getOrThrow().Port
        try {
            let (cOpt, cerr) = NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), port, 5000, "", 0)
            @Assert(cerr.isNone())
            let cli = cOpt.getOrThrow()
            try {
                @Assert(c55OptInt(cli.Fd(), ntcIpprotoTcp, ntcTcpNodelay) == 1)
                @Assert(c55OptInt(cli.Fd(), ntcSolSocket, ntcSoKeepalive) == 1)
                let acc = ln.Accept()
                try {
                    let raw = acc as NativeTcpConn
                    if (let Some(n) <- raw) {
                        // Accept 路径必须带 TCP_NODELAY + SO_KEEPALIVE + KEEPIDLE/INTVL/CNT
                        @Assert(c55OptInt(n.Fd(), ntcIpprotoTcp, ntcTcpNodelay) == 1)
                        @Assert(c55OptInt(n.Fd(), ntcSolSocket, ntcSoKeepalive) == 1)
                        @Assert(c55OptInt(n.Fd(), ntcIpprotoTcp, ntcTcpKeepidle) == 15)
                        @Assert(c55OptInt(n.Fd(), ntcIpprotoTcp, ntcTcpKeepintvl) == 15)
                        @Assert(c55OptInt(n.Fd(), ntcIpprotoTcp, ntcTcpKeepcnt) == 9)
                        // PeekIdleNonBlocking：空闲 1，对端发字节后 -1，对端关闭后 0
                        @Assert(n.PeekIdleNonBlocking() == 1)
                        let ping = "x".toArray()
                        let (pwn, pwe) = cli.Write(ping, 0, 1)
                        @Assert(pwe.isNone() && pwn == 1)
                        sleep(Duration.millisecond * 80)
                        @Assert(n.PeekIdleNonBlocking() == -1)
                        let rbuf = Array<Byte>(4, repeat: 0)
                        let (rn, rerr) = n.Read(rbuf, 0, 4)
                        @Assert(rerr.isNone() && rn == 1)
                        @Assert(n.PeekIdleNonBlocking() == 1)
                        cli.Close()
                        sleep(Duration.millisecond * 80)
                        @Assert(n.PeekIdleNonBlocking() == 0)
                    } else {
                        throw Exception("expected NativeTcpConn")
                    }
                } catch (e: Exception) {
                    ln.Close()
                    throw e
                }
            } catch (e: Exception) {
                cli.Close()
                ln.Close()
                throw e
            }
        } finally {
            ln.Close()
        }
    }
}
