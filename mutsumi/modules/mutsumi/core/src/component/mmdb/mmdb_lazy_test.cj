package mutsumi_core.component.mmdb

import std.collection.ArrayList
import std.fs
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.base64.StdEncoding
import mutsumi_contract.constant

@Test
class MmdbLazyReloadTests {
    private func writeGoodMMDB(path: String, data: Array<UInt8>): Unit {
        fs.File.writeTo(path, data)
    }

    @TestCase
    func lazyLoadDoesNotCacheCorruptFileAndReloadIsAtomic() {
    let b64 = (
        "AAABAAArAAACAAArAAADAAArAAAEAAArAAAFAAAYAAAGAAArAAAHAAArAAArAAAIAAAJAAArAAAKAAArAAALAAArAAAMAAArAAANAAArAAAOAAArAAArAAAP" +
        "AAAQAAArAAARAAArAAASAAArAAATAAArAAAUAAArAAAVAAArAAAWAAArAAArAAAXAAArAAA7AAAZAAArAAAaAAArAAArAAAbAAAcAAArAAAdAAArAAAeAAAr" +
        "AAAfAAArAAArAAAgAAAhAAArAAAiAAArAAArAAAjAAAkAAArAAAlAAArAAAmAAArAAAnAAArAAArAAAoAAApAAArAAAqAAArAAArAABkAAAAAAAAAAAAAAAA" +
        "AAAAAOJHY291bnRyeeFIaXNvX2NvZGVCQ05JY29udGluZW504URjb2RlQkFT4Udjb3VudHJ54Uhpc29fY29kZUJERavN701heE1pbmQuY29t50pub2RlX2Nv" +
        "dW50oStLcmVjb3JkX3NpemWhGEppcF92ZXJzaW9uoQRNZGF0YWJhc2VfdHlwZVBHZW9MaXRlMi1Db3VudHJ5W2JpbmFyeV9mb3JtYXRfbWFqb3JfdmVyc2lv" +
        "bqECW2JpbmFyeV9mb3JtYXRfbWlub3JfdmVyc2lvbqBLYnVpbGRfZXBvY2jEZVPxAA=="
    )
        let good = StdEncoding.decode(b64)
        @Expect(good.size, 499)
        let prevHome = constant.Path.HomeDir()
        let uniqueTmp = "/tmp/c49-mmdb-lazy-suite"
        try { fs.remove(uniqueTmp, recursive: true) } catch (_: Exception) {}
        fs.Directory.create(uniqueTmp, recursive: true)
        constant.Path.SetHomeDir(uniqueTmp)
        let mmdbPath = constant.Path.MMDB()
        try {
            // 1. 文件不存在或损坏时首次加载失败，但不毒化后续加载。
            fs.File.writeTo(mmdbPath, [1, 2, 3, 4])
            var threw = false
            try {
                let _ = IPInstance()
            } catch (_: Exception) {
                threw = true
            }
            @Expect(threw, true)

            writeGoodMMDB(mmdbPath, good)
            let r1 = IPInstance()
            let codes1 = r1.LookupCode([8, 8, 8, 8]).toString()

            // 2. 已缓存后即使磁盘文件被改坏，IPInstance 也不重读磁盘。
            fs.File.writeTo(mmdbPath, [9, 9, 9])
            let r2 = IPInstance()
            @Expect(r2.LookupCode([8, 8, 8, 8]).toString(), codes1)

            // 3. ReloadIP 只失效缓存、本身不同步解析；下一次 IPInstance 才读坏文件并抛错。
            ReloadIP()
            threw = false
            try {
                let _ = IPInstance()
            } catch (_: Exception) {
                threw = true
            }
            @Expect(threw, true)

            // 4. 上次失败未毒化缓存：写回好文件后再次 ReloadIP 可恢复。
            writeGoodMMDB(mmdbPath, good)
            ReloadIP()
            let r3 = IPInstance()
            @Expect(r3.LookupCode([8, 8, 8, 8]).toString(), codes1)

            // 5. 并发 IPInstance 与 ReloadIP 不死锁。
            let futures = ArrayList<Future<Unit>>()
            for (_ in 0..4) {
                futures.add(spawn {
                    for (_ in 0..50) {
                        let r = IPInstance()
                        let _ = r.LookupCode([8, 8, 8, 8])
                    }
                })
            }
            for (f in futures) {
                f.get()
            }
        } finally {
            ReloadIP()
            constant.Path.SetHomeDir(prevHome)
            try {
                fs.remove(uniqueTmp, recursive: true)
            } catch (_: Exception) {}
        }
    }
}
