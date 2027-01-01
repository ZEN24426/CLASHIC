package mutsumi_inbound.listener.redir

import mutsumi_contract.constant
import mutsumi_inbound.adapter.inbound

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: constant.AdapterType, _: inbound.ListenConfig): Unit {
}
@When[os == "Windows"]
public class UdpListener <: constant.Listener {
    private let addr: String

    init(addr: String) {
        this.addr = addr
    }

    public func Start(): Unit {}
    public func RawAddress(): String { return this.addr }
    public func Address(): String { return this.addr }
    public func Close(): Unit {}
}

@When[os == "Windows"]
public func NewTproxyUdp(_: String, _: String, _: Int64, _: constant.Tunnel,
    _: Array<inbound.Addition>): (Option<UdpListener>, Option<Exception>) {
    return (None, Some(Exception("TProxy UDP is not supported on Windows")))
}
