package mutsumi_core.component.memory

// Windows 原生内存查询：通过 kernel32.dll 的 K32GetProcessMemoryInfo 与 GlobalMemoryStatusEx
// 获取当前进程 RSS（WorkingSetSize）与物理内存上限（ullTotalPhys）。
// 零额外 import，避免非 Windows 目标产生 unused import 告警。

@When[os == "Windows"]
@C
foreign func GetCurrentProcess(): CPointer<Unit>

@When[os == "Windows"]
@C
foreign func K32GetProcessMemoryInfo(process: CPointer<Unit>, counters: CPointer<UInt8>, cb: UInt32): Int32

@When[os == "Windows"]
@C
foreign func GlobalMemoryStatusEx(status: CPointer<UInt8>): Int32

@When[os == "Windows"]
func writeU32LE(p: CPointer<UInt8>, off: Int64, v: UInt32): Unit {
    unsafe {
        (p + off).write(UInt8(v & 0xFF))
        (p + off + 1).write(UInt8((v >> 8) & 0xFF))
        (p + off + 2).write(UInt8((v >> 16) & 0xFF))
        (p + off + 3).write(UInt8((v >> 24) & 0xFF))
    }
}

@When[os == "Windows"]
func readU64LE(p: CPointer<UInt8>, off: Int64): UInt64 {
    var v: UInt64 = 0
    for (i in 0..8) {
        v |= UInt64(unsafe { (p + off + i).read() }) << (i * 8)
    }
    return v
}

// GetSelfRssBytes：Windows 进程 WorkingSetSize（字节）；失败安全返回 0。
@When[os == "Windows"]
public func GetSelfRssBytes(): UInt64 {
    let cb: UInt32 = 72 // sizeof(PROCESS_MEMORY_COUNTERS) on x64
    let buf = unsafe { LibC.malloc<UInt8>(count: Int64(cb)) }
    if (buf.isNull()) {
        return 0
    }
    try {
        for (i in 0..Int64(cb)) {
            unsafe { (buf + i).write(0) }
        }
        writeU32LE(buf, 0, cb)
        let proc = unsafe { GetCurrentProcess() }
        let ok = unsafe { K32GetProcessMemoryInfo(proc, buf, cb) }
        if (ok == 0) {
            return 0
        }
        // WorkingSetSize offset = 16 in x64 PROCESS_MEMORY_COUNTERS
        return readU64LE(buf, 16)
    } finally {
        unsafe { LibC.free(buf) }
    }
}

// GetOsMemoryLimit：Windows 物理内存总量 ullTotalPhys（字节）；失败安全返回 0。
@When[os == "Windows"]
public func GetOsMemoryLimit(): UInt64 {
    let dwLength: UInt32 = 64 // sizeof(MEMORYSTATUSEX)
    let buf = unsafe { LibC.malloc<UInt8>(count: Int64(dwLength)) }
    if (buf.isNull()) {
        return 0
    }
    try {
        for (i in 0..Int64(dwLength)) {
            unsafe { (buf + i).write(0) }
        }
        writeU32LE(buf, 0, dwLength)
        let ok = unsafe { GlobalMemoryStatusEx(buf) }
        if (ok == 0) {
            return 0
        }
        // ullTotalPhys offset = 8 in MEMORYSTATUSEX
        return readU64LE(buf, 8)
    } finally {
        unsafe { LibC.free(buf) }
    }
}
