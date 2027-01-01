package clashiccore

// Unix 专用符号只在非 Windows 目标参与编译；import 必须同样加 @When，
// 否则 Windows 目标下这三枚符号（UnixSocket / UnixSocketAddress / mnet）报 unused import。
@When[os != "Windows"]
import std.net.{UnixSocket, UnixSocketAddress}
@When[os != "Windows"]
import mutsumi_base.common.net as mnet

@When[os != "Windows"]
func connectIpc(target: String): Option<mnet.Conn> {
    let sock = UnixSocket(UnixSocketAddress(target))
    try {
        sock.connect()
    } catch (e: Exception) {
        println("clashic-core: connect ${target} failed: ${e.message}")
        return None
    }
    return Some(mnet.UnixConn(sock, target))
}
