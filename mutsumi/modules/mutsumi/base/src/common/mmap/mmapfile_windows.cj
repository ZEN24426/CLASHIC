package mutsumi_base.common.mmap

import std.collection.HashSet
import std.fs.{exists, remove, rename}
import std.sync.{AtomicInt64, Mutex}

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: HashSet<Int64>, _: AtomicInt64, _: Mutex): Unit {
    let _: (String) -> Bool = exists
    let _: (String, Bool) -> Unit = remove
    let _: (String, String, Bool) -> Unit = rename
}
@When[os == "Windows"]
@C
foreign func _open(path: CString, flags: Int32, mode: Int32): Int32

@When[os == "Windows"]
@C
foreign func _close(fd: Int32): Int32

@When[os == "Windows"]
@C
foreign func _read(fd: Int32, buf: CPointer<UInt8>, count: UInt32): Int32

@When[os == "Windows"]
@C
foreign func _lseeki64(fd: Int32, offset: Int64, origin: Int32): Int64

@When[os == "Windows"]
@C
foreign func _chsize_s(fd: Int32, size: Int64): Int32

@When[os == "Windows"]
@C
foreign func _commit(fd: Int32): Int32

@When[os == "Windows"]
@C
foreign func _getpid(): Int32

@When[os == "Windows"]
@C
foreign func malloc(size: UIntNative): CPointer<UInt8>

@When[os == "Windows"]
@C
foreign func calloc(num: UIntNative, size: UIntNative): CPointer<UInt8>

@When[os == "Windows"]
@C
foreign func free(ptr: CPointer<UInt8>): Unit

// msvcrt _open flags
@When[os == "Windows"]
public let FdOpenReadOnly: Int32 = 0x0000
@When[os == "Windows"]
public let FdOpenWriteOnly: Int32 = 0x0001
@When[os == "Windows"]
public let FdOpenReadWrite: Int32 = 0x0002
@When[os == "Windows"]
public let FdOpenCreate: Int32 = 0x0100
@When[os == "Windows"]
public let FdOpenExclusive: Int32 = 0x0400
@When[os == "Windows"]
public let FdOpenTruncate: Int32 = 0x0200
@When[os == "Windows"]
public let FdOpenNoFollow: Int32 = 0x0000
@When[os == "Windows"]
public let FdOpenCloexec: Int32 = 0x0080
@When[os == "Windows"]
let FdOpenBinary: Int32 = 0x8000

@When[os == "Windows"]
public let MapProtRead: Int32 = 1
@When[os == "Windows"]
public let MapProtWrite: Int32 = 2
@When[os == "Windows"]
public let MapShared: Int32 = 1
@When[os == "Windows"]
public let MapPrivate: Int32 = 2
@When[os == "Windows"]
public let MapAnonymous: Int32 = 0x20

@When[os == "Windows"]
public let AdviceDontNeed: Int32 = 4
@When[os == "Windows"]
public let MsyncSync: Int32 = 4

@When[os == "Windows"]
let PageSizeV: Int64 = 4096
@When[os == "Windows"]
let TmpNonce: AtomicInt64 = AtomicInt64(0)
@When[os == "Windows"]
let FdIoMu: Mutex = Mutex()
@When[os == "Windows"]
let OpenFds: HashSet<Int32> = HashSet<Int32>()

@When[os == "Windows"]
func trackOpenFd(fd: Int32): Int32 {
    if (fd >= 0) {
        FdIoMu.lock()
        OpenFds.add(fd)
        FdIoMu.unlock()
    }
    return fd
}

@When[os == "Windows"]
public func PageSize(): Int64 { return PageSizeV }

@When[os == "Windows"]
public func RoundUpPage(n: Int64): Int64 {
    if (n <= 0) {
        return PageSizeV
    }
    let rem = n % PageSizeV
    if (rem == 0) {
        return n
    }
    return n + (PageSizeV - rem)
}

@When[os == "Windows"]
public func OpenRead(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { _open(cs, FdOpenReadOnly | FdOpenBinary, 0) }
    unsafe { LibC.free(cs) }
    return trackOpenFd(fd)
}

@When[os == "Windows"]
public func OpenReadNoFollow(path: String): Int32 {
    return OpenRead(path)
}

@When[os == "Windows"]
public func OpenCreateReadWrite(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { _open(cs, FdOpenReadWrite | FdOpenCreate | FdOpenExclusive | FdOpenTruncate | FdOpenBinary, 0x180) }
    unsafe { LibC.free(cs) }
    return trackOpenFd(fd)
}

@When[os == "Windows"]
public func OpenCreateWriteExclusive(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { _open(cs, FdOpenWriteOnly | FdOpenCreate | FdOpenExclusive | FdOpenBinary, 0x180) }
    unsafe { LibC.free(cs) }
    return trackOpenFd(fd)
}

@When[os == "Windows"]
public func OpenCreateLockFile(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { _open(cs, FdOpenReadWrite | FdOpenCreate | FdOpenBinary, 0x180) }
    unsafe { LibC.free(cs) }
    return trackOpenFd(fd)
}

@When[os == "Windows"]
public func FlockExclusiveNb(fd: Int32): Bool {
    return fd >= 0
}

@When[os == "Windows"]
public func FstatFd(fd: Int32): (Bool, Bool, Int64) {
    if (fd < 0) {
        return (false, false, 0)
    }
    FdIoMu.lock()
    try {
        if (!OpenFds.contains(fd)) {
            return (false, false, 0)
        }
        let end = unsafe { _lseeki64(fd, 0, 2) }
        if (end < 0) {
            return (false, false, 0)
        }
        let _ = unsafe { _lseeki64(fd, 0, 0) }
        return (true, true, end)
    } finally {
        FdIoMu.unlock()
    }
}

@When[os == "Windows"]
public func CloseFd(fd: Int32): Int32 {
    if (fd < 0) {
        return -1
    }
    FdIoMu.lock()
    if (!OpenFds.remove(fd)) {
        FdIoMu.unlock()
        return 0
    }
    let rc = unsafe { _close(fd) }
    FdIoMu.unlock()
    return rc
}

@When[os == "Windows"]
public func PreadExact(fd: Int32, dst: CPointer<UInt8>, len: Int64, off: Int64): Int64 {
    if (fd < 0 || dst.isNull() || len <= 0 || off < 0) {
        return 0
    }
    FdIoMu.lock()
    try {
        if (!OpenFds.contains(fd)) {
            return -1
        }
        if (unsafe { _lseeki64(fd, off, 0) } < 0) {
            return -1
        }
        var done: Int64 = 0
        while (done < len) {
            let want = len - done
            let chunk: UInt32 = if (want > 0x40000000) { UInt32(0x40000000) } else { UInt32(want) }
            let n = unsafe { _read(fd, dst + done, chunk) }
            if (n < 0) {
                return -1
            }
            if (n == 0) {
                break
            }
            done += Int64(n)
        }
        return done
    } finally {
        FdIoMu.unlock()
    }
}

@When[os == "Windows"]
public func TruncateFd(fd: Int32, len: Int64): Int32 {
    if (fd < 0 || len < 0) {
        return -1
    }
    return unsafe { _chsize_s(fd, len) }
}

@When[os == "Windows"]
public func FsyncFd(fd: Int32): Int32 {
    if (fd < 0) {
        return -1
    }
    return unsafe { _commit(fd) }
}

@When[os == "Windows"]
public func MapReadOnly(fd: Int32, len: Int64): CPointer<UInt8> {
    if (fd < 0 || len <= 0) {
        return CPointer<UInt8>()
    }
    let buf = unsafe { malloc(UIntNative(len)) }
    if (buf.isNull()) {
        return CPointer<UInt8>()
    }
    let n = PreadExact(fd, buf, len, 0)
    if (n != len) {
        unsafe { free(buf) }
        return CPointer<UInt8>()
    }
    return buf
}

@When[os == "Windows"]
public func MapReadWriteShared(_: Int32, len: Int64): CPointer<UInt8> {
    return MapAnon(len)
}

@When[os == "Windows"]
public func MapAnon(len: Int64): CPointer<UInt8> {
    if (len <= 0) {
        return CPointer<UInt8>()
    }
    return unsafe { calloc(UIntNative(len), UIntNative(1)) }
}

@When[os == "Windows"]
public func UnmapRegion(addr: CPointer<UInt8>, _: Int64): Int32 {
    if (addr.isNull()) {
        return 0
    }
    unsafe { free(addr) }
    return 0
}

@When[os == "Windows"]
public func SyncWriter(_: CPointer<UInt8>, _: Int64): Int32 { return 0 }

@When[os == "Windows"]
public func AdviseDrop(_: CPointer<UInt8>, _: Int64): Int32 { return 0 }

@When[os == "Windows"]
public func RenameFile(oldPath: String, newPath: String): Int32 {
    try {
        rename(oldPath, to: newPath, overwrite: true)
        return 0
    } catch (_: Exception) {
        return -1
    }
}

@When[os == "Windows"]
public func UnlinkFile(path: String): Int32 {
    try {
        if (exists(path)) {
            remove(path)
        }
        return 0
    } catch (_: Exception) {
        return -1
    }
}

@When[os == "Windows"]
public func CurrentPid(): Int32 {
    return unsafe { _getpid() }
}

@When[os == "Windows"]
public func NextTmpNonce(): Int64 {
    return TmpNonce.fetchAdd(1)
}
