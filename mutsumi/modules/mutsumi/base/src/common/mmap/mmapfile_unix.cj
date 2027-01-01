package mutsumi_base.common.mmap

// 最小 POSIX 文件映射 FFI（Linux / aarch64-linux-ohos 公共子集）。
// 常数按 sys/mman.h 与 asm-generic/fcntl.h 公共值固化；
// 仅用 open/close/pread/mmap/munmap/msync/madvise/ftruncate/fsync/rename/unlink，
// 不使用 mremap / MAP_POPULATE / memfd_create。页大小运行时由 sysconf(_SC_PAGESIZE) 获取。

@When[os != "Windows"]
import std.sync.AtomicInt64

@When[os != "Windows"]
@C
foreign func open(path: CString, flags: Int32, mode: Int32): Int32

@When[os != "Windows"]
@C
foreign func close(fd: Int32): Int32

@When[os != "Windows"]
@C
foreign func pread(fd: Int32, buf: CPointer<UInt8>, count: UIntNative, offset: Int64): IntNative

@When[os != "Windows"]
@C
foreign func ftruncate(fd: Int32, length: Int64): Int32

@When[os != "Windows"]
@C
foreign func fsync(fd: Int32): Int32

@When[os != "Windows"]
@C
foreign func mmap(addr: CPointer<UInt8>, len: UIntNative, prot: Int32,
    flags: Int32, fd: Int32, off: Int64): CPointer<UInt8>

@When[os != "Windows"]
@C
foreign func munmap(addr: CPointer<UInt8>, len: UIntNative): Int32

@When[os != "Windows"]
@C
foreign func msync(addr: CPointer<UInt8>, len: UIntNative, flags: Int32): Int32

@When[os != "Windows"]
@C
foreign func madvise(addr: CPointer<UInt8>, len: UIntNative, advice: Int32): Int32

@When[os != "Windows"]
@C
foreign func sysconf(name: Int32): Int64

@When[os != "Windows"]
@C
foreign func rename(oldPath: CString, newPath: CString): Int32

@When[os != "Windows"]
@C
foreign func unlink(path: CString): Int32

@When[os != "Windows"]
@C
foreign func getpid(): Int32

@When[os != "Windows"]
@C
foreign func statx(dirfd: Int32, pathname: CString, flags: Int32, mask: UInt32,
    statxbuf: CPointer<UInt8>): Int32

@When[os != "Windows"]
@C
foreign func flock(fd: Int32, operation: Int32): Int32

@When[os != "Windows"]
@C
foreign func free(p: CString): Unit

@When[os != "Windows"]
public let FdOpenReadOnly: Int32 = 0
@When[os != "Windows"]
public let FdOpenWriteOnly: Int32 = 1
@When[os != "Windows"]
public let FdOpenReadWrite: Int32 = 2
@When[os != "Windows"]
public let FdOpenCreate: Int32 = 0x40
@When[os != "Windows"]
public let FdOpenExclusive: Int32 = 0x80
@When[os != "Windows"]
public let FdOpenTruncate: Int32 = 0x200
@When[os != "Windows"]
public let FdOpenNoFollow: Int32 = 0x20000
@When[os != "Windows"]
public let FdOpenCloexec: Int32 = 0x80000

@When[os != "Windows"]
private let AtEmptyPath: Int32 = 0x1000
@When[os != "Windows"]
private let StatxType: UInt32 = 0x1
@When[os != "Windows"]
private let StatxSize: UInt32 = 0x200
@When[os != "Windows"]
private let StatxRegularMask: Int64 = 0xf000
@When[os != "Windows"]
private let StatxRegularFile: Int64 = 0x8000
@When[os != "Windows"]
private let FlockExclusiveNbOp: Int32 = 2 | 4

@When[os != "Windows"]
public let MapProtRead: Int32 = 1
@When[os != "Windows"]
public let MapProtWrite: Int32 = 2
@When[os != "Windows"]
public let MapShared: Int32 = 1
@When[os != "Windows"]
public let MapPrivate: Int32 = 2
@When[os != "Windows"]
public let MapAnonymous: Int32 = 0x20

@When[os != "Windows"]
public let AdviceDontNeed: Int32 = 4
@When[os != "Windows"]
public let MsyncSync: Int32 = 4

@When[os != "Windows"]
private let ScPageSize: Int32 = 30

@When[os != "Windows"]
private func detectPageSize(): Int64 {
    let v = unsafe { sysconf(ScPageSize) }
    if (v > 0) {
        return v
    }
    return 4096
}

@When[os != "Windows"]
private let PageSizeV: Int64 = detectPageSize()

@When[os != "Windows"]
public func PageSize(): Int64 {
    return PageSizeV
}

@When[os != "Windows"]
public func RoundUpPage(n: Int64): Int64 {
    let ps = PageSizeV
    if (n <= 0) {
        return ps
    }
    let rem = n % ps
    if (rem == 0) {
        return n
    }
    return n + (ps - rem)
}

@When[os != "Windows"]
private func checkPtr(p: CPointer<UInt8>): CPointer<UInt8> {
    if (p.isNull() || p.toUIntNative() == UIntNative.Max) {
        return CPointer<UInt8>()
    }
    return p
}

@When[os != "Windows"]
public func OpenRead(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { open(cs, FdOpenReadOnly | FdOpenCloexec, 0) }
    unsafe { free(cs) }
    return fd
}

@When[os != "Windows"]
public func OpenReadNoFollow(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { open(cs, FdOpenReadOnly | FdOpenNoFollow | FdOpenCloexec, 0) }
    unsafe { free(cs) }
    return fd
}

@When[os != "Windows"]
public func OpenCreateReadWrite(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { open(cs, FdOpenReadWrite | FdOpenCreate | FdOpenExclusive | FdOpenTruncate | FdOpenCloexec, 0x180) }
    unsafe { free(cs) }
    return fd
}

@When[os != "Windows"]
public func OpenCreateWriteExclusive(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { open(cs, FdOpenWriteOnly | FdOpenCreate | FdOpenExclusive | FdOpenCloexec, 0x180) }
    unsafe { free(cs) }
    return fd
}

@When[os != "Windows"]
public func OpenCreateLockFile(path: String): Int32 {
    let cs = unsafe { LibC.mallocCString(path) }
    let fd = unsafe { open(cs, FdOpenReadWrite | FdOpenCreate | FdOpenCloexec, 0x180) }
    unsafe { free(cs) }
    return fd
}

@When[os != "Windows"]
public func FlockExclusiveNb(fd: Int32): Bool {
    return unsafe { flock(fd, FlockExclusiveNbOp) } == 0
}

// FstatFd：对已打开 fd 做一次 statx(AT_EMPTY_PATH)，返回 (是否成功, 是否常规文件, 精确字节数)。
@When[os != "Windows"]
public func FstatFd(fd: Int32): (Bool, Bool, Int64) {
    let buf = MapAnon(256)
    if (buf.isNull()) {
        return (false, false, 0)
    }
    let cs = unsafe { LibC.mallocCString("") }
    let rc = unsafe { statx(fd, cs, AtEmptyPath, StatxType | StatxSize, buf) }
    unsafe { free(cs) }
    if (rc != 0) {
        UnmapRegion(buf, 256)
        return (false, false, 0)
    }
    var mask: Int64 = 0
    var mode: Int64 = 0
    var size: Int64 = 0
    unsafe {
        var i: Int64 = 0
        while (i < 4) {
            mask = mask | (Int64((buf + i).read()) << (i * 8))
            i += 1
        }
        i = 0
        while (i < 2) {
            mode = mode | (Int64((buf + 28 + i).read()) << (i * 8))
            i += 1
        }
        i = 0
        while (i < 8) {
            size = size | (Int64((buf + 40 + i).read()) << (i * 8))
            i += 1
        }
    }
    UnmapRegion(buf, 256)
    if ((mask & Int64(StatxType)) == 0 || (mask & Int64(StatxSize)) == 0) {
        return (false, false, 0)
    }
    return (true, (mode & StatxRegularMask) == StatxRegularFile, size)
}

@When[os != "Windows"]
public func CloseFd(fd: Int32): Int32 {
    return unsafe { close(fd) }
}

@When[os != "Windows"]
public func PreadExact(fd: Int32, dst: CPointer<UInt8>, len: Int64, off: Int64): Int64 {
    var total: Int64 = 0
    unsafe {
        while (total < len) {
            let n = pread(fd, dst + total, UIntNative(len - total), off + total)
            if (n <= 0) {
                break
            }
            total += Int64(n)
        }
    }
    return total
}

@When[os != "Windows"]
public func TruncateFd(fd: Int32, len: Int64): Int32 {
    return unsafe { ftruncate(fd, len) }
}

@When[os != "Windows"]
public func FsyncFd(fd: Int32): Int32 {
    return unsafe { fsync(fd) }
}

@When[os != "Windows"]
public func MapReadOnly(fd: Int32, len: Int64): CPointer<UInt8> {
    let p = unsafe { mmap(CPointer<UInt8>(), UIntNative(RoundUpPage(len)), MapProtRead, MapPrivate, fd, 0) }
    return checkPtr(p)
}

@When[os != "Windows"]
public func MapReadWriteShared(fd: Int32, len: Int64): CPointer<UInt8> {
    let p = unsafe { mmap(CPointer<UInt8>(), UIntNative(RoundUpPage(len)), MapProtRead | MapProtWrite, MapShared, fd, 0) }
    return checkPtr(p)
}

@When[os != "Windows"]
public func MapAnon(len: Int64): CPointer<UInt8> {
    let p = unsafe { mmap(CPointer<UInt8>(), UIntNative(RoundUpPage(len)), MapProtRead | MapProtWrite,
        MapPrivate | MapAnonymous, -1, 0) }
    return checkPtr(p)
}

@When[os != "Windows"]
public func UnmapRegion(addr: CPointer<UInt8>, len: Int64): Int32 {
    if (addr.isNull() || len <= 0) {
        return 0
    }
    return unsafe { munmap(addr, UIntNative(RoundUpPage(len))) }
}

@When[os != "Windows"]
public func SyncWriter(addr: CPointer<UInt8>, len: Int64): Int32 {
    if (addr.isNull() || len <= 0) {
        return -1
    }
    return unsafe { msync(addr, UIntNative(len), MsyncSync) }
}

@When[os != "Windows"]
public func AdviseDrop(addr: CPointer<UInt8>, len: Int64): Int32 {
    if (addr.isNull() || len <= 0) {
        return 0
    }
    return unsafe { madvise(addr, UIntNative(RoundUpPage(len)), AdviceDontNeed) }
}

@When[os != "Windows"]
public func RenameFile(oldPath: String, newPath: String): Int32 {
    let a = unsafe { LibC.mallocCString(oldPath) }
    let b = unsafe { LibC.mallocCString(newPath) }
    let rc = unsafe { rename(a, b) }
    unsafe {
        free(a)
        free(b)
    }
    return rc
}

@When[os != "Windows"]
public func UnlinkFile(path: String): Int32 {
    let a = unsafe { LibC.mallocCString(path) }
    let rc = unsafe { unlink(a) }
    unsafe { free(a) }
    return rc
}

@When[os != "Windows"]
public func CurrentPid(): Int32 {
    return unsafe { getpid() }
}

@When[os != "Windows"]
private let tmpCounter = AtomicInt64(0)

@When[os != "Windows"]
public func NextTmpNonce(): Int64 {
    return tmpCounter.fetchAdd(1)
}
