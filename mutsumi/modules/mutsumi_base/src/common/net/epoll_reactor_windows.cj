package mutsumi_base.common.net

@When[os == "Windows"]
public class EpollSlot {
    private var readGen: Int64 = 0
    private var writeGen: Int64 = 0

    public init() {}

    public func ReadGen(): Int64 { return this.readGen }
    public func WriteGen(): Int64 { return this.writeGen }
    public func WakeAll(): Unit {
        this.readGen += 1
        this.writeGen += 1
    }
}

@When[os == "Windows"]
public func EpollWaitChange(_: EpollSlot, _: Int64, _: Bool, _: Int64): Option<Exception> {
    return Some(Exception("epoll is not supported on Windows"))
}

@When[os == "Windows"]
public class EpollShard {
    public init() {}

    public func Register(_: Int32): (Option<EpollSlot>, Option<Exception>) {
        return (Some(EpollSlot()), None)
    }

    public func Unregister(_: Int32, _: EpollSlot): Unit {}
    public func Shutdown(): Unit {}
}

@When[os == "Windows"]
public class EpollReactor {
    public static let shared: EpollReactor = EpollReactor()

    public init() {}

    public func Register(_: Int32): (Option<EpollSlot>, Option<Exception>) {
        return (Some(EpollSlot()), None)
    }

    public func Unregister(_: Int32, _: EpollSlot): Unit {}
    public func Shutdown(): Unit {}
}
