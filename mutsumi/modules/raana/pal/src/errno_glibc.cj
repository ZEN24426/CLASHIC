package raana_pal

@When[os != "Windows" && env != "android"]
foreign func __errno_location(): CPointer<Int32>

@When[os != "Windows" && env != "android"]
public func lastErrno(): Int32 {
    return unsafe { __errno_location().read() }
}
