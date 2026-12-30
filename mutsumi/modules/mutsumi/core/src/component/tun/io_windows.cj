package mutsumi_core.component.tun

import mutsumi_base.common.io

@When[os == "Windows"]
public interface TunIO {
    func Fd(): Int32
    func Read(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>)
    func Write(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>)
    func Close(): Unit
}

@When[os == "Windows"]
public class FdTun <: TunIO {
    private let fd: Int32

    public init(fd: Int32, owns!: Bool = true) {
        let _ = owns
        this.fd = fd
    }

    public init(deviceName!: String = "tun0") {
        let _ = deviceName
        this.fd = -1
        throw Exception("TUN is not supported on Windows MVP")
    }

    public func Fd(): Int32 { return this.fd }

    public func Read(_: Array<Byte>, _: Int64, _: Int64): (Int64, Option<Exception>) {
        return (0, Some(Exception("TUN is not supported on Windows MVP")))
    }

    public func Write(_: Array<Byte>, _: Int64, _: Int64): (Int64, Option<Exception>) {
        return (0, Some(Exception("TUN is not supported on Windows MVP")))
    }

    public func Close(): Unit {}
}
