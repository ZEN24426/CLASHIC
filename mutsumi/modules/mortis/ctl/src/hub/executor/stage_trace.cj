package mortis_ctl.hub.executor

import std.sync.Mutex
import std.time.DateTime
import raana_pal as raana

@When[os != "Windows"]
@C
foreign func open(path: CString, flags: Int32, mode: Int32): Int32

@When[os != "Windows"]
@C
foreign func write(fd: Int32, buf: CPointer<UInt8>, count: UIntNative): IntNative

@When[os != "Windows"]
@C
foreign func fsync(fd: Int32): Int32

@When[os != "Windows"]
@C
foreign func close(fd: Int32): Int32

@When[os != "Windows"]
let stOWronly: Int32 = 1
@When[os != "Windows"]
let stOCreat: Int32 = 0x40
@When[os != "Windows"]
let stOTrunc: Int32 = 0x200
@When[os != "Windows"]
let stOAppend: Int32 = 0x400
@When[os != "Windows"]
let stMode: Int32 = 0x180 // 0600

private let stageTraceMux: Mutex = Mutex()
private var stageTracePath: String = ""

@When[os != "Windows"]
func appendLineSync(path: String, line: String, truncate: Bool): Unit {
    if (path == "") {
        return
    }
    let flags = if (truncate) {
        stOWronly | stOCreat | stOTrunc
    } else {
        stOWronly | stOCreat | stOAppend
    }
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { open(cs, flags, stMode) }
    unsafe { LibC.free(cs) }
    if (fd < 0) {
        return
    }
    let bytes = line.toArray()
    if (bytes.size > 0) {
        unsafe {
            let h = acquireArrayRawData(bytes)
            try {
                let _ = write(fd, h.pointer, UIntNative(bytes.size))
            } finally {
                releaseArrayRawData(h)
            }
        }
    }
    let _ = unsafe { fsync(fd) }
    let _ = unsafe { close(fd) }
}

@When[os == "Windows"]
func appendLineSync(_: String, _: String, _: Bool): Unit {
}

func formatStageLine(stage: String): String {
    let ms = DateTime.nowUTC().toUnixTimeStamp().toMilliseconds()
    return "${ms} | ${stage}\n"
}

public func ResetNativeStageTrace(homeDir: String): Unit {
    let trimmed = homeDir.trimAscii()
    let path = if (trimmed == "") {
        ""
    } else if (trimmed.endsWith("/") || trimmed.endsWith("\\")) {
        "${trimmed}last_native_stage.log"
    } else {
        "${trimmed}/last_native_stage.log"
    }
    stageTraceMux.lock()
    try {
        stageTracePath = path
        if (path != "") {
            raana.setStageTraceHook(TraceNativeStage)
            appendLineSync(path, formatStageLine("trace_reset"), true)
        } else {
            raana.clearStageTraceHook()
        }
    } finally {
        stageTraceMux.unlock()
    }
}

public func TraceNativeStage(stage: String): Unit {
    stageTraceMux.lock()
    try {
        if (stageTracePath != "") {
            appendLineSync(stageTracePath, formatStageLine(stage), false)
        }
    } finally {
        stageTraceMux.unlock()
    }
}
