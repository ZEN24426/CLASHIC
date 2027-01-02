package mutsumi_proto.transport.hysteria2

import std.collection.{ArrayList, HashSet}
import std.net.{IPAddress, IPSocketAddress}
import std.sync.Mutex
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_core.component.quic.PosixUdp

// C-53b-diag 实测的 5 元组黑洞：服务端收得到包但永不回包。
// 这里只记录「客户端用哪些本地源端口发过 Initial」，不回任何字节。
class Hy2Blackhole {
    private let sock: PosixUdp
    private let mux: Mutex = Mutex()
    private let ports: ArrayList<UInt16> = ArrayList<UInt16>()
    private var stop: Bool = false

    init(sock: PosixUdp) {
        this.sock = sock
    }

    public func Run(): Unit {
        let buf = Array<Byte>(2048, repeat: 0)
        while (true) {
            mux.lock()
            let done = stop
            mux.unlock()
            if (done) {
                break
            }
            if (let Some((from, _)) <- sock.ReceiveFrom(buf, 100)) {
                mux.lock()
                try {
                    ports.add(from.port)
                } finally {
                    mux.unlock()
                }
            }
        }
    }

    public func Stop(): Unit {
        mux.lock()
        try {
            stop = true
        } finally {
            mux.unlock()
        }
    }

    public func DistinctPorts(): Int64 {
        mux.lock()
        try {
            let seen = HashSet<UInt16>()
            for (p in ports) {
                seen.add(p)
            }
            return Int64(seen.size)
        } finally {
            mux.unlock()
        }
    }
}

@Test
class Hy2PortRotationTests {
    // 首端口黑洞模拟：握手超时后必须换本地 UDP 源端口再试一次，
    // 否则重拨仍命中同一条被丢弃的 5 元组。
    @TestCase
    func blackholedHandshakeRetriesWithNewLocalPort() {
        let target = IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(27895))
        let (sOpt, sErr) = PosixUdp.Bind(target)
        @Assert(sErr.isNone() && sOpt.isSome())
        let sock = sOpt.getOrThrow()
        let hole = Hy2Blackhole(sock)
        spawn {
            hole.Run()
        }

        let opts = Hysteria2Options()
        opts.server = "127.0.0.1"
        opts.port = UInt16(27895)
        opts.sni = "localhost"
        opts.password = "c56-blackhole"
        opts.skipVerify = true
        opts.handshakeTimeoutMs = 1500
        let client = Hysteria2Client(opts)
        let err = client.Connect(target)
        hole.Stop()
        sock.Close()

        @Assert(err.isSome())
        // 两次拨号必须落在两个不同的本地源端口上。
        @Assert(hole.DistinctPorts() >= 2)
    }
}
