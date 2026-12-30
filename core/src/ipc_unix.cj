package clashiccore

import std.net.{UnixSocket, UnixSocketAddress}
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
