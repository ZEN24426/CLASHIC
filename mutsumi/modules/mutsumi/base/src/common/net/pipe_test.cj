package mutsumi_base.common.net

import std.sync.{AtomicBool, AtomicInt64}
import std.unittest.*
import std.unittest.testmacro.*

@Test
class PipeRingTests {
    @TestCase
    func concurrentReadWriteLargeFlowWithBackpressure() {
        let (a, b) = Pipe()
        let total: Int64 = 256 * 1024 + 137
        let started = AtomicBool(false)
        let done = AtomicBool(false)
        let wf = spawn {
            started.store(true)
            let buf = Array<Byte>(4096, repeat: 0)
            var written: Int64 = 0
            while (written < total) {
                let n = if (total - written < buf.size) { total - written } else { buf.size }
                for (i in 0..n) {
                    buf[i] = UInt8((written + i) % 251)
                }
                let (wn, e) = a.Write(buf, 0, n)
                if (e.isSome() || wn != n) {
                    return false
                }
                written += wn
            }
            done.store(true)
            true
        }
        while (!started.load()) {
            sleep(Duration.millisecond)
        }
        // 128KiB 环容量远小于总量：写端必然在背压 Condition 上等待
        sleep(Duration.millisecond * 30)
        @Assert(!done.load())
        let rbuf = Array<Byte>(8192, repeat: 0)
        var got: Int64 = 0
        var dataOk = true
        while (got < total) {
            let want = if (total - got < rbuf.size) { total - got } else { rbuf.size }
            let (rn, e) = b.Read(rbuf, 0, want)
            if (e.isSome() || rn <= 0) {
                dataOk = false
                break
            }
            for (j in 0..rn) {
                if (rbuf[j] != UInt8((got + j) % 251)) {
                    dataOk = false
                }
            }
            got += rn
        }
        @Assert(dataOk)
        @Assert(got == total)
        @Assert(wf.get())
        @Assert(done.load())
        a.Close()
        let (zn, ze) = b.Read(rbuf, 0, 4)
        @Assert(zn == 0 && ze.isSome())
    }

    @TestCase
    func singleLargeWriteBlocksUntilReaderDrains() {
        let (a, b) = Pipe()
        let payload = Array<Byte>(128 * 1024, repeat: 0)
        for (i in 0..payload.size) {
            payload[i] = UInt8((i * 7 + 3) % 241)
        }
        let done = AtomicBool(false)
        let wnBox = AtomicInt64(0)
        let wf = spawn {
            let (wn, e) = a.Write(payload, 0, payload.size)
            if (e.isSome()) {
                return false
            }
            wnBox.store(wn)
            done.store(true)
            true
        }
        sleep(Duration.millisecond * 30)
        @Assert(!done.load())
        let rbuf = Array<Byte>(32768, repeat: 0)
        var got: Int64 = 0
        var dataOk = true
        while (got < payload.size) {
            let want = if (payload.size - got < rbuf.size) { payload.size - got } else { rbuf.size }
            let (rn, e) = b.Read(rbuf, 0, want)
            if (e.isSome() || rn <= 0) {
                dataOk = false
                break
            }
            for (j in 0..rn) {
                if (rbuf[j] != payload[got + j]) {
                    dataOk = false
                }
            }
            got += rn
        }
        @Assert(dataOk)
        @Assert(got == payload.size)
        @Assert(wf.get())
        @Assert(done.load())
        @Assert(wnBox.load() == payload.size)
        a.Close()
    }

    @TestCase
    func closeDrainsBufferedThenWakesBlockedRead() {
        let (a, b) = Pipe()
        let msg = Array<Byte>(1000, repeat: 0)
        for (i in 0..msg.size) {
            msg[i] = UInt8(i % 251)
        }
        let (wn, we) = a.Write(msg, 0, msg.size)
        @Assert(we.isNone() && wn == msg.size)
        // Close 后已缓冲字节仍必须完整可读（sing pipe 语义）
        a.Close()
        let out = Array<Byte>(msg.size, repeat: 0)
        var got: Int64 = 0
        var ok = true
        while (got < msg.size) {
            let (rn, e) = b.Read(out, got, msg.size - got)
            if (e.isSome() || rn <= 0) {
                ok = false
                break
            }
            got += rn
        }
        @Assert(ok && got == msg.size)
        for (i in 0..msg.size) {
            if (out[i] != msg[i]) {
                ok = false
            }
        }
        @Assert(ok)
        let (zn, ze) = b.Read(out, 0, 4)
        @Assert(zn == 0 && ze.isSome())

        // 阻塞中的 Read 必须被 Close 立即唤醒返回 EOF
        let (c, d) = Pipe()
        let rf = spawn {
            let one = Array<Byte>(1, repeat: 0)
            let (rn, e) = d.Read(one, 0, 1)
            (rn, e.isSome())
        }
        sleep(Duration.millisecond * 30)
        c.Close()
        let (rn2, hasErr) = rf.get()
        @Assert(rn2 == 0 && hasErr)
    }
}
