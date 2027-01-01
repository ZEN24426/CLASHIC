package mutsumi_core.component.quic

import std.collection.ArrayList
import std.sync.{AtomicInt64, AtomicBool}
import std.unittest.*
import std.unittest.testmacro.*

@Test
class ByteQueueConcurrencyTests {
    @TestCase
    func concurrentProducersAndConsumerConserveEveryByte() {
        let q = ByteQueue()
        let writerCount: Int64 = 4
        let perWriter: Int64 = 4000
        let chunkSize: Int64 = 64
        let produced = AtomicInt64(0)
        let done = AtomicBool(false)
        var futures = ArrayList<Future<Unit>>()
        for (w in 0..writerCount) {
            let tag = UInt8(17 + w * 53)
            let handle = spawn {
                for (i in 0..perWriter) {
                    let chunk = Array<Byte>(chunkSize, repeat: tag)
                    if (i % 2 == 0) {
                        q.Add(chunk)
                    } else {
                        q.AddRange(chunk, 0, chunkSize)
                    }
                    produced.fetchAdd(chunkSize)
                }
            }
            futures.add(handle)
        }

        let counts = Array<Int64>(4, repeat: 0)
        var badBytes: Int64 = 0
        var consumed: Int64 = 0
        var round: Int64 = 0
        while (true) {
            round += 1
            var data = Array<Byte>(0, repeat: 0)
            if (round % 2 == 0) {
                let buf = Array<Byte>(256, repeat: 0)
                let n = q.ReadInto(buf, 0, Int64(buf.size))
                if (n > 0) {
                    data = buf[0..n].toArray()
                }
            } else {
                data = q.ReadAll()
            }
            for (b in data) {
                consumed += 1
                var matched = false
                for (w in 0..4) {
                    if (b == UInt8(17 + w * 53)) {
                        counts[w] += 1
                        matched = true
                        break
                    }
                }
                if (!matched) {
                    badBytes += 1
                }
            }
            if (consumed >= writerCount * perWriter * chunkSize) {
                break
            }
            sleep(Duration.millisecond * 1)
        }
        for (f in futures) {
            f.get()
        }
        done.store(true)
        let rest = q.ReadAll()
        for (b in rest) {
            consumed += 1
            var matched = false
            for (w in 0..4) {
                if (b == UInt8(17 + w * 53)) {
                    counts[w] += 1
                    matched = true
                    break
                }
            }
            if (!matched) {
                badBytes += 1
            }
        }
        @Expect(consumed, produced.load())
        @Expect(consumed, writerCount * perWriter * chunkSize)
        @Expect(badBytes, 0)
        for (w in 0..4) {
            @Expect(counts[w], perWriter * chunkSize)
        }
        @Expect(q.Size(), 0)
    }

    @TestCase
    func concurrentClearSizeAndReadStaySafe() {
        let q = ByteQueue()
        let stop = AtomicBool(false)
        let chunk = Array<Byte>(512, repeat: UInt8(7))
        var writers = ArrayList<Future<Unit>>()
        for (_ in 0..4) {
            writers.add(spawn {
                for (_ in 0..3000) {
                    q.Add(chunk)
                }
            })
        }
        let clearer = spawn {
            for (_ in 0..200) {
                q.Clear()
                sleep(Duration.millisecond * 1)
            }
        }
        for (_ in 0..400) {
            let _ = q.Size()
            let all = q.ReadAll()
            @Expect(all.size >= 0, true)
            sleep(Duration.millisecond * 1)
        }
        stop.store(true)
        for (w in writers) {
            w.get()
        }
        clearer.get()
        @Expect(q.Size(), q.ReadAll().size)
        q.Add(chunk)
        @Expect(q.Size(), 512)
        q.Clear()
        @Expect(q.Size(), 0)
    }
}
