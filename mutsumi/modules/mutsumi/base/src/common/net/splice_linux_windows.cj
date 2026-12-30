package mutsumi_base.common.net

@When[os == "Windows"]
public class SplicePipe {
    public let r: Int32
    public let w: Int32
    public init(r: Int32, w: Int32) {
        this.r = r
        this.w = w
    }
}

@When[os == "Windows"]
public class SplicePipePool {
    public init() {}
    public func Take(): Option<SplicePipe> { return None }
    public func Put(_: SplicePipe): Unit {}
    public func Discard(_: SplicePipe): Unit {}
}

@When[os == "Windows"]
public let SplicePipes: SplicePipePool = SplicePipePool()

@When[os == "Windows"]
public func SpliceOn(): Bool { return false }

@When[os == "Windows"]
public func SpliceIgnoreSigpipe(): Bool { return false }
