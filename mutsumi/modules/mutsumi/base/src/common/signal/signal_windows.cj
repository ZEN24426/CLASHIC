package mutsumi_base.common.signal

import std.time.DateTime

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: DateTime): Unit {
}
@When[os == "Windows"]
public let SIGHUP: Int64 = 1
@When[os == "Windows"]
public let SIGINT: Int64 = 2
@When[os == "Windows"]
public let SIGUSR1: Int64 = 10
@When[os == "Windows"]
public let SIGUSR2: Int64 = 12
@When[os == "Windows"]
public let SIGTERM: Int64 = 15

@When[os == "Windows"]
@C
foreign func getpid(): Int32

@When[os == "Windows"]
public class SignalSet {
    let sigs: Array<Int64>
    public let valid: Bool
    public let count: Int64

    public init(sigs: Array<Int64>) {
        this.sigs = sigs
        this.valid = true
        this.count = sigs.size
    }

    public func Has(sig: Int64): Bool {
        for (s in this.sigs) {
            if (s == sig) {
                return true
            }
        }
        return false
    }

    public func Block(): Bool { return true }
    public func LeaderMasked(): Bool { return false }
    public func Unblock(): Bool { return true }
    public func MaskBits(): UInt64 { return 0 }
    public func MaskedHere(): Bool { return false }
    public func Strands(): Int64 { return 0 }
    public func Interrupts(): Int64 { return 0 }
    public func ParkThread(): UInt64 { return 0 }
    public func Ignore(): Bool { return true }
    public func Default(): Bool { return true }

    public func Wait(timeoutNs!: Int64 = 0): Option<Int64> {
        if (timeoutNs > 0) {
            sleep(Duration.nanosecond * timeoutNs)
        }
        return None
    }
}

@When[os == "Windows"]
public func MonotonicNs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toNanoseconds()
}

@When[os == "Windows"]
public func SelfSignal(_: Int64): Bool { return false }

@When[os == "Windows"]
public func SignalThread(_: UInt64, _: Int64): Bool { return false }

@When[os == "Windows"]
public func SelfPid(): Int64 { return Int64(unsafe { getpid() }) }

@When[os == "Windows"]
public func SelfTid(): Int64 { return 0 }

@When[os == "Windows"]
public func IsLeaderThread(): Bool { return true }

@When[os == "Windows"]
public func CurrentThread(): UInt64 { return 0 }
