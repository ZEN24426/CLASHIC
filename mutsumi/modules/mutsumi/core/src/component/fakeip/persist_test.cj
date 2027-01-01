package mutsumi_core.component.fakeip

import mutsumi_base.common.netip
import std.collection.ArrayList
import std.fs
import std.unittest.*
import std.unittest.testmacro.*

func fakeBytesEq(a: Array<Byte>, b: Array<Byte>): Bool {
    if (a.size != b.size) {
        return false
    }
    for (i in 0..a.size) {
        if (a[i] != b[i]) {
            return false
        }
    }
    return true
}

func fakeTestRemoveOnly(dir: String): Unit {
    try {
        fs.remove(dir, recursive: true)
    } catch (_: Exception) {}
}

func fakeTestClean(dir: String): Unit {
    try {
        fs.remove(dir, recursive: true)
    } catch (_: Exception) {}
    fs.Directory.create(dir, recursive: true)
}

func fakeTestWriteBytes(path: String, data: Array<Byte>): Unit {
    let f = fs.File(path, fs.OpenMode.Write)
    try {
        f.write(data)
        f.flush()
    } finally {
        f.close()
    }
}

func mustPool(prefix: String, path: String): Pool {
    let (pOpt, err) = NewPool(Options(netip.MustParsePrefix(prefix), 1000, true, cachePath: path))
    @Assert(err.isNone())
    return pOpt.getOrThrow()
}

func assertFreshFirstIp(p: Pool, want: String): Unit {
    let ip = p.Lookup("brand-new-probe.example")
    @Assert(ip.toString() == want)
}

@Test
class FakeIpPersistTests {
    @TestCase
    func roundTripRestorePreservesMappingsCursorAndThrottlesWrites() {
        let dir = "/tmp/mutsumi-fakeip-ut-rt"
        fakeTestClean(dir)
        let path = "${dir}/fakeip.cache"
        try {
            let p1 = mustPool("198.18.0.0/24", path)
            let ips = ArrayList<String>()
            for (i in 0..10) {
                let ip = p1.Lookup("d${i}.example")
                ips.add(ip.toString())
            }
            @Assert(ips[0] == "198.18.0.4")
            @Assert(p1.persistDirty)
            // 节流窗口内未逐条落盘（lastFlushMs 初始化为建池时刻）
            @Assert(!fs.exists(path))
            p1.StoreState()
            @Assert(fs.exists(path))
            @Assert(!p1.persistDirty)
            @Assert(!fs.exists("${path}.tmp"))
            p1.Close()
            @Assert(p1.persistClosed)

            // 销毁重建后 100% 还原，游标续接新分配不撞车
            let p2 = mustPool("198.18.0.0/24", path)
            for (i in 0..10) {
                let ip = p2.Lookup("D${i}.EXAMPLE")
                @Assert(ip.toString() == ips[i])
                @Assert(p2.LookBack(ip).isSome())
                @Assert(p2.LookBack(ip).getOrThrow() == "d${i}.example")
            }
            let nextIp = p2.Lookup("fresh-after-restart.example")
            @Assert(nextIp.toString() == "198.18.0.14")

            // 节流上限内多次分配仍合并为一次写（文件内容未变，仅 StoreState 后才更新）
            let savedBefore = fs.File.readFrom(path)
            p2.Lookup("another.example")
            @Assert(fakeBytesEq(fs.File.readFrom(path), savedBefore))
            p2.StoreState()
            @Assert(fs.exists(path))
            @Assert(!fs.exists("${path}.tmp"))
            p2.Close()
        } finally {
            fakeTestRemoveOnly(dir)
        }
    }

    @TestCase
    func pureMemoryPathsUnchangedWhenDisabledOrNoCachePath() {
        let dir = "/tmp/mutsumi-fakeip-ut-mem"
        fakeTestClean(dir)
        let p1Path = "${dir}/nopersist1.cache"
        let p2Path = "${dir}/nopersist2.cache"
        try {
            let (aOpt, ea) = NewPool(Options(netip.MustParsePrefix("198.18.0.0/24"), 16, true))
            @Assert(ea.isNone())
            let a = aOpt.getOrThrow()
            a.Lookup("pure.example")
            a.StoreState()
            a.Close()
            @Assert(!fs.exists(p1Path))

            let (bOpt, eb) = NewPool(Options(netip.MustParsePrefix("198.18.0.0/24"), 16, false, cachePath: p1Path))
            @Assert(eb.isNone())
            let b = bOpt.getOrThrow()
            b.Lookup("pure.example")
            b.StoreState()
            b.Close()
            @Assert(!fs.exists(p1Path))
            @Assert(b.LookBack(b.Lookup("pure.example")).isSome())
            let _ = p2Path
        } finally {
            fakeTestRemoveOnly(dir)
        }
    }

    @TestCase
    func subnetChangeInvalidatesSavedState() {
        let dir = "/tmp/mutsumi-fakeip-ut-cidr"
        fakeTestClean(dir)
        let path = "${dir}/fakeip.cache"
        try {
            let p1 = mustPool("198.18.0.0/24", path)
            let oldIp = p1.Lookup("keep.example").toString()
            p1.StoreState()

            let p2 = mustPool("198.19.0.0/24", path)
            let newIp = p2.Lookup("keep.example").toString()
            @Assert(newIp != oldIp)
            @Assert(newIp.startsWith("198.19."))
            @Assert(p2.IPNet().Contains(p2.Lookup("keep.example")))
            p2.Close()
        } finally {
            fakeTestRemoveOnly(dir)
        }
    }

    @TestCase
    func truncatedCorruptOversizedAndCountOverflowDegradeSafely() {
        let dir = "/tmp/mutsumi-fakeip-ut-bad"
        fakeTestClean(dir)
        let path = "${dir}/fakeip.cache"
        try {
            let seed = mustPool("198.18.0.0/24", path)
            for (i in 0..8) {
                seed.Lookup("s${i}.example")
            }
            seed.StoreState()
            let good = fs.File.readFrom(path)
            seed.Close()

            // 1. 截断
            fakeTestWriteBytes(path, good[0..(good.size / 2)])
            let t = mustPool("198.18.0.0/24", path)
            assertFreshFirstIp(t, "198.18.0.4")
            t.Close()
            @Assert(!fs.exists("${path}.tmp"))

            // 2. 乱码
            fakeTestWriteBytes(path, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
            let g = mustPool("198.18.0.0/24", path)
            assertFreshFirstIp(g, "198.18.0.4")
            g.Close()

            // 3. 位翻转（checksum 不匹配）
            let flipped = Array<Byte>(good.size, { i => good[i] })
            flipped[20] = flipped[20] ^ UInt8(0xFF)
            fakeTestWriteBytes(path, flipped)
            let f = mustPool("198.18.0.0/24", path)
            assertFreshFirstIp(f, "198.18.0.4")
            f.Close()

            // 4. 超 8 MiB 上限
            fakeTestWriteBytes(path, Array<Byte>(fakeIpMaxFileBytes + 32, repeat: 65))
            let big = mustPool("198.18.0.0/24", path)
            assertFreshFirstIp(big, "198.18.0.4")
            big.Close()

            // 5a. 同网段满 65536 条边界（全部合法可还原）
            var entries = ArrayList<(String, netip.Addr)>()
            for (i in 0..65536) {
                let suffix = UInt32(i)
                entries.add(("h${i}.example", netip.AddrFrom4([
                    198, 18, UInt8((suffix >> 8) & 0xFF), UInt8(suffix & 0xFF)
                ])))
            }
            // /16 网段内 65536 个地址全部有效
            let bigCidr = "198.18.0.0/16"
            let bigPrefix = netip.MustParsePrefix(bigCidr)
            let encoded = encodeFakeIpState(bigCidr, false,
                netip.MustParseAddr("198.18.0.10"), entries)
            let dec = decodeFakeIpState(encoded, bigCidr, bigPrefix)
            @Assert(dec.isSome())
            @Assert(dec.getOrThrow().entries.size == fakeIpMaxEntries)

            // 5b. 声明 count 超 65536 且重算有效 checksum，仍须拒绝
            let raw = ArrayList<Byte>()
            for (b in fakeIpMagic) {
                raw.add(b)
            }
            appendU32(raw, fakeIpVersion)
            let cb = bigCidr.toArray()
            appendU32(raw, UInt32(cb.size))
            for (b in cb) {
                raw.add(b)
            }
            raw.add(0)
            let ob = "198.18.0.10".toArray()
            appendU32(raw, UInt32(ob.size))
            for (b in ob) {
                raw.add(b)
            }
            appendU32(raw, UInt32(fakeIpMaxEntries + 1))
            appendU64(raw, fnv1a64(raw.toArray(), raw.size))
            let overCnt = decodeFakeIpState(raw.toArray(), bigCidr, bigPrefix)
            @Assert(overCnt.isNone())

            // 6. 恢复合法文件后仍能正常加载（未被前面的失败降级破坏）
            fakeTestWriteBytes(path, good)
            let back = mustPool("198.18.0.0/24", path)
            @Assert(back.Lookup("s3.example").toString() != "")
            @Assert(back.LookBack(back.Lookup("s3.example")).isSome())
            back.Close()
            @Assert(!fs.exists("${path}.tmp"))
        } finally {
            fakeTestRemoveOnly(dir)
        }
    }

    @TestCase
    func cloneFromMarksDirtyAndCloseFlushesSynchronously() {
        let dir = "/tmp/mutsumi-fakeip-ut-clone"
        fakeTestClean(dir)
        let path = "${dir}/fakeip.cache"
        try {
            let src = mustPool("198.18.0.0/24", path)
            let want = src.Lookup("hot.example").toString()
            src.StoreState()

            let (dstOpt, derr) = NewPool(Options(netip.MustParsePrefix("198.18.0.0/24"), 1000, true, cachePath: path))
            @Assert(derr.isNone())
            let dst = dstOpt.getOrThrow()
            dst.CloneFrom(src)
            @Assert(dst.persistDirty)
            src.Close()
            // src 已 Close，后续关闭持久层但内存仍可查
            let extra = src.Lookup("mem-only.example")
            src.StoreState()
            @Assert(src.persistClosed)
            dst.StoreState()
            @Assert(!dst.persistDirty)
            @Assert(!fs.exists("${path}.tmp"))

            let reloaded = mustPool("198.18.0.0/24", path)
            @Assert(reloaded.Lookup("hot.example").toString() == want)
            @Assert(reloaded.LookBack(netip.MustParseAddr(want)).isSome())
            let _ = extra
            reloaded.Close()
        } finally {
            fakeTestRemoveOnly(dir)
        }
    }
}
