package mutsumi_core.component.geodata

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_core.component.mmdb.{MmdbReader, MmdbValue}

// ── 手工 MMDB 构造器：搜索树 + 16B 分隔 + 数据段 + marker + metadata ──

func mfzAppendStr(out: ArrayList<UInt8>, s: String): Unit {
    for (c in s.toArray()) {
        out.add(c)
    }
}

func mfzAppendZeros(out: ArrayList<UInt8>, n: Int64): Unit {
    var i: Int64 = 0
    while (i < n) {
        out.add(UInt8(0))
        i += 1
    }
}

func mfzAppendU24(out: ArrayList<UInt8>, v: Int64): Unit {
    out.add(UInt8((v >> 16) & 0xFF))
    out.add(UInt8((v >> 8) & 0xFF))
    out.add(UInt8(v & 0xFF))
}

func mfzAppendU64(out: ArrayList<UInt8>, v: UInt64): Unit {
    var shift: UInt64 = 56
    while (true) {
        out.add(UInt8((v >> shift) & UInt64(0xFF)))
        if (shift == 0) {
            break
        }
        shift -= 8
    }
}

func mfzAppendMetaUint16(out: ArrayList<UInt8>, v: Int64): Unit {
    if (v <= 0xFF) {
        out.add(UInt8(0xA1))
        out.add(UInt8(v & 0xFF))
    } else {
        out.add(UInt8(0xA2))
        out.add(UInt8((v >> 8) & 0xFF))
        out.add(UInt8(v & 0xFF))
    }
}

func mfzAppendMarker(out: ArrayList<UInt8>): Unit {
    out.add(UInt8(0xAB))
    out.add(UInt8(0xCD))
    out.add(UInt8(0xEF))
    mfzAppendStr(out, "MaxMind.com")
}

// metadata map：record_size / node_count / ip_version（均按 1 字节 uint16 编码）
func mfzAppendMeta(out: ArrayList<UInt8>, recordSize: Int64, nodeCount: Int64, ipVersion: Int64): Unit {
    out.add(UInt8(0xE3)) // MAP，3 项
    out.add(UInt8(0x4B))
    mfzAppendStr(out, "record_size")
    mfzAppendMetaUint16(out, recordSize)
    out.add(UInt8(0x4A))
    mfzAppendStr(out, "node_count")
    mfzAppendMetaUint16(out, nodeCount)
    out.add(UInt8(0x4A))
    mfzAppendStr(out, "ip_version")
    mfzAppendMetaUint16(out, ipVersion)
}

// node_count 用 8 字节 uint64 编码，用于打爆 node_count * record_size 的乘法
func mfzAppendMetaHugeNodes(out: ArrayList<UInt8>, recordSize: Int64, nodeCount: UInt64): Unit {
    out.add(UInt8(0xE3))
    out.add(UInt8(0x4B))
    mfzAppendStr(out, "record_size")
    mfzAppendMetaUint16(out, recordSize)
    out.add(UInt8(0x4A))
    mfzAppendStr(out, "node_count")
    out.add(UInt8(0xC8)) // UINT64，8 字节
    mfzAppendU64(out, nodeCount)
    out.add(UInt8(0x4A))
    mfzAppendStr(out, "ip_version")
    mfzAppendMetaUint16(out, 4)
}

// 健康库：node_count=1 / record_size=24 / ip_version=4，
// 左记录 = 17（指向数据段起点），右记录 = 1（== node_count ⇒ 未命中）。
// 数据段是一条 MAP { "k": "v" }。
func mfzHealthyDb(): Array<UInt8> {
    let out = ArrayList<UInt8>()
    mfzAppendU24(out, 17)
    mfzAppendU24(out, 1)
    mfzAppendZeros(out, 16)
    out.add(UInt8(0xE1)) // MAP，1 项
    out.add(UInt8(0x41))
    mfzAppendStr(out, "k")
    out.add(UInt8(0x41))
    mfzAppendStr(out, "v")
    mfzAppendMarker(out)
    mfzAppendMeta(out, 24, 1, 4)
    return out.toArray()
}

// 自指 key 指针库：MAP 的 key 是一个 POINTER，其目标就是 key 自身的控制字节
// （lo + 1 == key 偏移）。decodeKey 若不带 depth 闸会无限自递归直到爆栈。
func mfzSelfKeyDb(): Array<UInt8> {
    let out = ArrayList<UInt8>()
    mfzAppendU24(out, 17)
    mfzAppendU24(out, 1)
    mfzAppendZeros(out, 16)
    out.add(UInt8(0xE1)) // MAP，1 项（数据段起点）
    out.add(UInt8(0x20)) // key = POINTER，size 0 ⇒ pointerSize 1
    out.add(UInt8(0x01)) // 指针值 1 ⇒ 目标 = lo + 1 = key 自身
    out.add(UInt8(0x40)) // 占位 value（永不可达）
    mfzAppendMarker(out)
    mfzAppendMeta(out, 24, 1, 4)
    return out.toArray()
}

// node_count = 2^62、record_size = 32：乘法 2^62 * 32 溢出 Int64。
func mfzHugeNodeCountDb(): Array<UInt8> {
    let out = ArrayList<UInt8>()
    mfzAppendU24(out, 17)
    mfzAppendU24(out, 1)
    mfzAppendZeros(out, 16)
    out.add(UInt8(0xE1))
    out.add(UInt8(0x41))
    mfzAppendStr(out, "k")
    out.add(UInt8(0x41))
    mfzAppendStr(out, "v")
    mfzAppendMarker(out)
    mfzAppendMetaHugeNodes(out, 32, UInt64(0x4000000000000000))
    return out.toArray()
}

func mfzBadRecordSizeDb(recordSize: Int64): Array<UInt8> {
    let out = ArrayList<UInt8>()
    mfzAppendU24(out, 17)
    mfzAppendU24(out, 1)
    mfzAppendZeros(out, 16)
    out.add(UInt8(0xE1))
    out.add(UInt8(0x41))
    mfzAppendStr(out, "k")
    out.add(UInt8(0x41))
    mfzAppendStr(out, "v")
    mfzAppendMarker(out)
    mfzAppendMeta(out, recordSize, 1, 4)
    return out.toArray()
}

func mfzIp4(a: Int64, b: Int64, c: Int64, d: Int64): Array<UInt8> {
    return [UInt8(a), UInt8(b), UInt8(c), UInt8(d)]
}

// FromBytes 契约：非法库必须抛 IllegalArgumentException（不是 Overflow / 除零等其它类型）。
func mfzFromBytesIA(db: Array<UInt8>): Bool {
    try {
        let _ = MmdbReader.FromBytes(db)
        return false
    } catch (_: IllegalArgumentException) {
        return true
    } catch (_: Exception) {
        return false
    }
}

// Lookup 契约：吞错（mihomo 语义），任何库/输入都不得抛。
func mfzLookupNeverThrows(db: Array<UInt8>): Bool {
    var rOpt: Option<MmdbReader> = None
    try {
        rOpt = Some(MmdbReader.FromBytes(db))
    } catch (_: Exception) {
        return true
    }
    let r = rOpt.getOrThrow()
    try {
        let _ = r.Lookup(mfzIp4(8, 8, 8, 8))
        let _ = r.Lookup(mfzIp4(0, 0, 0, 0))
        let _ = r.Lookup(mfzIp4(128, 0, 0, 0))
        let _ = r.Lookup(Array<UInt8>(16, repeat: 0))
        let _ = r.Lookup(Array<UInt8>(0, repeat: 0))
        return true
    } catch (_: Exception) {
        return false
    }
}

// 固定种子 xorshift64（只移位/异或）。
class MfzPrng {
    private var state: UInt64

    init(seed: UInt64) {
        this.state = seed
    }

    func nextU64(): UInt64 {
        var x = state
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        state = x
        return x
    }

    func nextByte(): Byte {
        return UInt8(nextU64() & UInt64(0xFF))
    }

    func below(n: Int64): Int64 {
        if (n <= 0) {
            return 0
        }
        return Int64(nextU64() % UInt64(n))
    }
}

func mfzMutate(p: MfzPrng, src: Array<UInt8>): Array<UInt8> {
    if (src.size == 0) {
        return [UInt8(p.below(256))]
    }
    let n = src.size
    let mode = p.below(3)
    var out = Array<UInt8>(n, { i => src[i] })
    if (mode == 0) {
        let keep = p.below(n + 1)
        out = Array<UInt8>(keep, { i => src[i] })
    } else if (mode == 1) {
        out[p.below(n)] = p.nextByte()
    } else {
        var k: Int64 = 0
        while (k < 4) {
            out[p.below(n)] = p.nextByte()
            k += 1
        }
    }
    return out
}

@Test
class MmdbFuzzTests {
    @TestCase
    func healthyDatabaseStillDecodes() {
        let r = MmdbReader.FromBytes(mfzHealthyDb())
        @Assert(r.Metadata.RecordSize == 24)
        @Assert(r.Metadata.NodeCount == 1)
        @Assert(r.Metadata.IPVersion == 4)

        let hit = r.Lookup(mfzIp4(0, 0, 0, 0))
        @Assert(hit.isSome())
        match (hit) {
            case Some(MmdbValue.MapVal(m)) => @Assert(m.size == 1 && m.contains("k"))
            case _ => @Assert(false)
        }
        // 右记录 == node_count ⇒ 未命中
        @Assert(r.Lookup(mfzIp4(128, 0, 0, 0)).isNone())
        // 空 IP / IPv6 查 IPv4 库：吞错返回 None
        @Assert(r.Lookup(Array<UInt8>(0, repeat: 0)).isNone())
        @Assert(r.Lookup(Array<UInt8>(16, repeat: 0)).isNone())
    }

    // 封堵点：decodeKey 无 depth 闸 ⇒ 自指 key 指针无限递归爆栈（栈溢出 catch 不住）。
    @TestCase
    func selfReferentialKeyPointerIsBounded() {
        let db = mfzSelfKeyDb()
        @Assert(mfzLookupNeverThrows(db))
        let r = MmdbReader.FromBytes(db)
        @Assert(r.Lookup(mfzIp4(0, 0, 0, 0)).isNone())
        @Assert(r.Lookup(mfzIp4(8, 8, 8, 8)).isNone())
    }

    // 封堵点：metadata 全是攻击者可控字节，node_count * record_size 溢出 ⇒
    // 旧实现要么抛 OverflowException（契约外），要么算出垃圾 searchTreeSize 后越界读。
    @TestCase
    func metadataMultiplicationOverflowIsRejected() {
        @Assert(mfzFromBytesIA(mfzHugeNodeCountDb()))
        @Assert(mfzLookupNeverThrows(mfzHugeNodeCountDb()))
    }

    @TestCase
    func invalidRecordSizeIsRejectedBeforeAnyArithmetic() {
        // record_size 必须先立界：0 会让 Int64.Max / record_size 除零
        @Assert(mfzFromBytesIA(mfzBadRecordSizeDb(0)))
        @Assert(mfzFromBytesIA(mfzBadRecordSizeDb(1)))
        @Assert(mfzFromBytesIA(mfzBadRecordSizeDb(23)))
        @Assert(mfzFromBytesIA(mfzBadRecordSizeDb(25)))
        @Assert(mfzFromBytesIA(mfzBadRecordSizeDb(33)))
        @Assert(mfzFromBytesIA(mfzBadRecordSizeDb(255)))
    }

    @TestCase
    func structurallyBrokenBuffersAreRejected() {
        @Assert(mfzFromBytesIA(Array<UInt8>(0, repeat: 0)))
        @Assert(mfzFromBytesIA(mfzIp4(1, 2, 3, 4)))
        // 有 marker 但 metadata 截断
        let out = ArrayList<UInt8>()
        mfzAppendMarker(out)
        out.add(UInt8(0xE3))
        @Assert(mfzFromBytesIA(out.toArray()))
        // marker 存在但 metadata 不是 map
        let out2 = ArrayList<UInt8>()
        mfzAppendMarker(out2)
        out2.add(UInt8(0x41))
        mfzAppendStr(out2, "x")
        @Assert(mfzFromBytesIA(out2.toArray()))
        // marker 在数据段之前 ⇒ dataSectionStart > markerStart
        let out3 = ArrayList<UInt8>()
        mfzAppendMarker(out3)
        mfzAppendMeta(out3, 24, 4096, 4)
        mfzAppendZeros(out3, 64)
        @Assert(mfzFromBytesIA(out3.toArray()))
    }

    @TestCase
    func seededMutationOverHealthyDatabaseIsCrashFree() {
        let prng = MfzPrng(UInt64(0xC60F0225))
        let healthy = mfzHealthyDb()
        let selfKey = mfzSelfKeyDb()
        var rounds: Int64 = 0
        while (rounds < 800) {
            let base = if (prng.below(2) == 0) { healthy } else { selfKey }
            let db = mfzMutate(prng, base)
            @Assert(mfzLookupNeverThrows(db))
            rounds += 1
        }
    }

    @TestCase
    func everyTruncationPrefixIsSafe() {
        let healthy = mfzHealthyDb()
        var k: Int64 = 0
        while (k <= healthy.size) {
            let part = healthy[0..k]
            @Assert(mfzLookupNeverThrows(part))
            k += 1
        }
    }
}
