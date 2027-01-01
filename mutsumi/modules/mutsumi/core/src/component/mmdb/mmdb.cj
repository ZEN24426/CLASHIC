package mutsumi_core.component.mmdb

// 对齐 mihomo component/mmdb/mmdb.go：LoadFromBytes/Verify/IPInstance/ASNInstance/
// ReloadIP/ReloadASN。与 Go sync.Once 的差异：首次加载抛异常不毒化后续重试，
// 且 Reload 与懒加载在同一互斥锁内完成，消除 Reset 解锁后才清空引用的并发窗口；
// Reload 只失效不立即解析文件，下次访问时懒加载（热更新接口写入假字节时不会同步抛错）。

import std.fs
import std.sync.Mutex

import mutsumi_contract.constant
import mutsumi_log.log.Infoln

private let ipLoadMutex: Mutex = Mutex()
private let asnLoadMutex: Mutex = Mutex()
var ipReaderRef: Option<IPReader> = None
var asnReaderRef: Option<ASNReader> = None

// LoadFromBytes 从字节加载 GeoIP 库（仅在尚未加载时生效，与旧 Once 首次生效语义一致）。
public func LoadFromBytes(buffer: Array<UInt8>): Unit {
    ipLoadMutex.lock()
    try {
        if (ipReaderRef.isNone()) {
            let reader = MmdbReader.FromBytes(buffer)
            ipReaderRef = Some(NewIPReader(reader))
        }
    } finally {
        ipLoadMutex.unlock()
    }
}

// Verify 校验 mmdb 文件是否可解析。
public func Verify(path: String): Bool {
    if (path == "") {
        return false
    }
    try {
        let buffer = fs.File.readFrom(path)
        _ = MmdbReader.FromBytes(buffer)
        return true
    } catch (_) {
        return false
    }
}

// IPInstance 返回 GeoIP 库单例（首次调用按 C.Path.MMDB() 懒加载并缓存 reader）。
public func IPInstance(): IPReader {
    ipLoadMutex.lock()
    try {
        if (let Some(r) <- ipReaderRef) {
            return r
        }
        let mmdbPath = constant.Path.MMDB()
        Infoln("Load MMDB file: ${mmdbPath}")
        let buffer = fs.File.readFrom(mmdbPath)
        let inst = NewIPReader(MmdbReader.FromBytes(buffer))
        ipReaderRef = Some(inst)
        return inst
    } finally {
        ipLoadMutex.unlock()
    }
}

// ASNInstance 返回 ASN 库单例。
public func ASNInstance(): ASNReader {
    asnLoadMutex.lock()
    try {
        if (let Some(r) <- asnReaderRef) {
            return r
        }
        let asnPath = constant.Path.ASN()
        Infoln("Load ASN file: ${asnPath}")
        let buffer = fs.File.readFrom(asnPath)
        let inst = ASNReader(MmdbReader.FromBytes(buffer))
        asnReaderRef = Some(inst)
        return inst
    } finally {
        asnLoadMutex.unlock()
    }
}

// ReloadIP 失效 GeoIP 单例（下次 IPInstance 重新懒加载，不在本调用内同步读文件）。
public func ReloadIP(): Unit {
    ipLoadMutex.lock()
    try {
        ipReaderRef = None
    } finally {
        ipLoadMutex.unlock()
    }
}

// ReloadASN 失效 ASN 单例（下次 ASNInstance 重新懒加载）。
public func ReloadASN(): Unit {
    asnLoadMutex.lock()
    try {
        asnReaderRef = None
    } finally {
        asnLoadMutex.unlock()
    }
}
