package mutsumi_core.component.resource

import mutsumi_base.common.context
import mutsumi_base.common.io
import mutsumi_base.common.utils.{HashType, MakeHash}
import mutsumi_contract.constant.provider as P
import std.collection.ArrayList
import std.fs
import std.sync.AtomicBool
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

class MockRemoteVehicle <: P.Vehicle {
    private let pathV: String
    private let payloadV: Array<Byte>
    public var readCount: Int64 = 0

    init(path: String, payload: Array<Byte>) {
        this.pathV = path
        this.payloadV = payload
    }

    public func Type(): P.VehicleType {
        return P.VehicleType.HTTP
    }

    public func Path(): String {
        return pathV
    }

    public func Url(): String {
        return "http://127.0.0.1/mock"
    }

    public func Proxy(): String {
        return ""
    }

    public func Read(_: context.Context, _: HashType): (Array<Byte>, HashType) {
        readCount += 1
        return (payloadV, MakeHash(payloadV))
    }

    public func Write(buf: Array<Byte>): Unit {
        safeWrite(pathV, buf)
    }
}

class MemoryReader <: io.Reader {
    private let data: Array<Byte>
    private var off: Int64 = 0

    init(s: String) {
        this.data = s.toArray()
    }

    public func Read(buf: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (off >= data.size) {
            return (0, Some(io.EOFException()))
        }
        let avail = data.size - off
        let n = if (length < avail) { length } else { avail }
        for (i in 0..n) {
            buf[offset + i] = data[off + i]
        }
        off += n
        return (n, None)
    }
}

@Test
class ResourceSafetyTests {
    @TestCase
    func safeWriteAtomicallyOverwritesWithoutTempLeftover() {
        let ts = DateTime.now().toUnixTimeStamp().toNanoseconds()
        let dir = "/tmp/mutsumi-res-test-${ts}"
        let target = "${dir}/cache.yaml"
        fs.Directory.create(dir, recursive: true)
        try {
            safeWrite(target, "old-content".toArray())
            @Expect(String.fromUtf8(fs.File.readFrom(target)), "old-content")

            safeWrite(target, "new-atomic-content".toArray())
            @Expect(String.fromUtf8(fs.File.readFrom(target)), "new-atomic-content")

            let tmpFound = AtomicBool(false)
            fs.Directory.walk(dir, { info =>
                if (info.name.contains(".tmp.")) {
                    tmpFound.store(true)
                }
                true
            })
            @Expect(tmpFound.load(), false)
        } finally {
            try { fs.remove(dir, recursive: true) } catch (_: Exception) {}
        }
    }

    @TestCase
    func fetcherInitialFallsBackOnEmptyLocalCache() {
        let ts = DateTime.now().toUnixTimeStamp().toNanoseconds()
        let dir = "/tmp/mutsumi-res-empty-${ts}"
        let cachePath = "${dir}/rules.yaml"
        fs.Directory.create(dir, recursive: true)
        try {
            fs.File.writeTo(cachePath, Array<Byte>(0, repeat: 0))
            let vehicle = MockRemoteVehicle(cachePath, "GOOD".toArray())
            let fetcher = Fetcher<String>("empty-test", Duration.Zero, vehicle, None,
                { buf: Array<Byte> =>
                    let s = String.fromUtf8(buf)
                    if (s != "GOOD") {
                        throw Exception("bad payload")
                    }
                    return s
                },
                { _ => () })
            let got = fetcher.Initial()
            @Expect(got, Some("GOOD"))
            @Expect(vehicle.readCount, 1)
            @Expect(String.fromUtf8(fs.File.readFrom(cachePath)), "GOOD")
            fetcher.Close()
        } finally {
            try { fs.remove(dir, recursive: true) } catch (_: Exception) {}
        }
    }

    @TestCase
    func fetcherInitialFallsBackOnCorruptLocalCache() {
        let ts = DateTime.now().toUnixTimeStamp().toNanoseconds()
        let dir = "/tmp/mutsumi-res-corrupt-${ts}"
        let cachePath = "${dir}/rules.yaml"
        fs.Directory.create(dir, recursive: true)
        try {
            fs.File.writeTo(cachePath, "CORRUPT".toArray())
            let vehicle = MockRemoteVehicle(cachePath, "GOOD".toArray())
            let fetcher = Fetcher<String>("corrupt-test", Duration.Zero, vehicle, None,
                { buf: Array<Byte> =>
                    let s = String.fromUtf8(buf)
                    if (s != "GOOD") {
                        throw Exception("corrupt payload")
                    }
                    return s
                },
                { _ => () })
            let got = fetcher.Initial()
            @Expect(got, Some("GOOD"))
            @Expect(vehicle.readCount, 1)
            @Expect(String.fromUtf8(fs.File.readFrom(cachePath)), "GOOD")
            fetcher.Close()
        } finally {
            try { fs.remove(dir, recursive: true) } catch (_: Exception) {}
        }
    }

    @TestCase
    func httpSizeCapRejectsOversizedBodiesAndDefaultsTo64MiB() {
        @Expect(effectiveSizeLimit(0), DEFAULT_MAX_HTTP_RESPONSE_BYTES)
        @Expect(effectiveSizeLimit(-1), DEFAULT_MAX_HTTP_RESPONSE_BYTES)
        @Expect(effectiveSizeLimit(1024), 1024)

        let chunkedReader = MemoryReader("a\r\n0123456789\r\n0\r\n\r\n")
        let (_, cErr) = readChunked(chunkedReader, 5, ArrayList<Int64>([0]), context.Background())
        @Expect(cErr.isSome(), true)

        let eofReader = MemoryReader("0123456789")
        let (_, eErr) = readToEOF(eofReader, 5, context.Background())
        @Expect(eErr.isSome(), true)

        let (ctx, cancel) = context.WithCancel(context.Background())
        cancel()
        let (_, cancelErr) = readExactChunked(MemoryReader("0123456789"), 10, ctx)
        @Expect(cancelErr.isSome(), true)
    }
}
