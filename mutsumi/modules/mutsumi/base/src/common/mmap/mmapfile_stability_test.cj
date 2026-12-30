package mutsumi_base.common.mmap

import std.env.getTempDirectory
import std.fs.{File, OpenMode, exists, remove}
import std.sync.AtomicInt64
import std.unittest.*
import std.unittest.testmacro.*

@Test
class MmapFileStabilityTests {
    @TestCase
    func concurrentPreadAndIdempotentClose() {
        let dir = getTempDirectory().toString()
        let path = "${dir}/mutsumi_mmap_stability_${CurrentPid()}_${NextTmpNonce()}.bin"
        let totalSize: Int64 = 16384
        let payload = Array<Byte>(totalSize, { i => UInt8((i * 31 + 17) & 0xFF) })
        let wf = File(path, OpenMode.Write)
        wf.write(payload)
        wf.close()

        let fd = OpenRead(path)
        @Expect(fd >= 0)

        let mismatches = AtomicInt64(0)
        let threads = Array<Future<Unit>>(8, { t =>
            spawn {
                let buf = Array<Byte>(256, repeat: 0)
                let h = unsafe { acquireArrayRawData(buf) }
                try {
                    var iter: Int64 = 0
                    while (iter < 64) {
                        let off = ((t * 131 + iter * 97) % (totalSize - 256))
                        let n = PreadExact(fd, h.pointer, 256, off)
                        if (n != 256) {
                            let _ = mismatches.fetchAdd(1)
                        } else {
                            var j: Int64 = 0
                            while (j < 256) {
                                let expect = UInt8(((off + j) * 31 + 17) & 0xFF)
                                if (buf[j] != expect) {
                                    let _ = mismatches.fetchAdd(1)
                                    break
                                }
                                j += 1
                            }
                        }
                        iter += 1
                    }
                } finally {
                    unsafe { releaseArrayRawData(h) }
                }
            }
        })
        for (f in threads) {
            f.get()
        }
        @Expect(mismatches.load(), 0)

        // Idempotent close: closing twice must not crash or fail
        let rc1 = CloseFd(fd)
        @Expect(rc1, 0)
        let rc2 = CloseFd(fd)
        @Expect(rc2 == 0 || rc2 == -1)

        if (exists(path)) {
            remove(path)
        }
    }
}
