package raana_pal

@When[env == "android"]
foreign func __errno(): CPointer<Int32>

@When[env == "android"]
public func lastErrno(): Int32 {
    return unsafe { __errno().read() }
}
