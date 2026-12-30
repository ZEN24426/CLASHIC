package mutsumi_core.tunnel.statistic

import mutsumi_base.common.buf
import mutsumi_base.common.context
import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_contract.constant
import std.sync.{AtomicInt64}
import std.unittest.*
import std.unittest.testmacro.*

class CountingMockConn <: constant.Conn {
    public let closeCalls: AtomicInt64 = AtomicInt64(0)
    private let chain: constant.Chain = constant.Chain()
    private let pchain: constant.Chain = constant.Chain()

    public func Read(_: Array<Byte>, _: Int64, _: Int64): (Int64, Option<Exception>) { return (0, None) }
    public func Write(_: Array<Byte>, _: Int64, length: Int64): (Int64, Option<Exception>) { return (length, None) }
    public func Close(): Unit { let _ = closeCalls.fetchAdd(1) }
    public func LocalAddr(): net.Addr { return net.UDPAddr(netip.IPv4Unspecified(), UInt16(0)) }
    public func RemoteAddr(): net.Addr { return net.UDPAddr(netip.IPv4Unspecified(), UInt16(0)) }
    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
    public func Chains(): constant.Chain { return chain }
    public func ProviderChains(): constant.Chain { return pchain }
    public func AppendToChains(_: constant.ProxyAdapter): Unit {}
    public func RemoteDestination(): String { return "" }
    public func ReaderReplaceable(): Bool { return false }
    public func WriterReplaceable(): Bool { return false }
    public func ReadBuffer(_: buf.Buffer): Option<Exception> { return None }
    public func WriteBuffer(_: buf.Buffer): Option<Exception> { return None }
    public func Upstream(): Any { return this }
}

class CountingMockPacketConn <: constant.PacketConn {
    public let closeCalls: AtomicInt64 = AtomicInt64(0)
    private let chain: constant.Chain = constant.Chain()
    private let pchain: constant.Chain = constant.Chain()

    public func ReadFrom(_: Array<Byte>, _: Int64, _: Int64): (Int64, net.Addr, Option<Exception>) {
        return (0, net.UDPAddr(netip.IPv4Unspecified(), UInt16(0)), None)
    }
    public func WriteTo(_: Array<Byte>, _: Int64, length: Int64, _: net.Addr): (Int64, Option<Exception>) {
        return (length, None)
    }
    public func Close(): Unit { let _ = closeCalls.fetchAdd(1) }
    public func LocalAddr(): net.Addr { return net.UDPAddr(netip.IPv4Unspecified(), UInt16(0)) }
    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
    public func Chains(): constant.Chain { return chain }
    public func ProviderChains(): constant.Chain { return pchain }
    public func AppendToChains(_: constant.ProxyAdapter): Unit {}
    public func RemoteDestination(): String { return "" }
    public func ResolveUDP(_: context.Context, _: constant.Metadata): Unit {}
    public func WaitReadFrom(): net.WaitReadFromResult {
        return net.WaitReadFromResult(Array<Byte>(0, repeat: 0), { => () }, net.UDPAddr(netip.IPv4Unspecified(), UInt16(0)), None)
    }
}

@Test
class StatisticSnapshotAndIdempotentCloseTests {
    @TestCase
    func makeSnapshotRefreshesLiveMemory() {
        let mgr = Manager()
        let snap = mgr.MakeSnapshot()
        @Expect(snap.Memory > 0, true)
    }

    @TestCase
    func tcpAndUdpTrackerCloseAreIdempotentUnderConcurrency() {
        let mgr = Manager()
        let tcpRaw = CountingMockConn()
        let tcpTracker = NewTCPTracker(tcpRaw, mgr, constant.Metadata(), None, 0, 0, false)

        let udpRaw = CountingMockPacketConn()
        let udpTracker = NewUDPTracker(udpRaw, mgr, constant.Metadata(), None, 0, 0, false)

        let done = AtomicInt64(0)
        for (_ in 0..4) {
            spawn {
                tcpTracker.Close()
                udpTracker.Close()
                let _ = done.fetchAdd(1)
            }
        }
        while (done.load() < 4) {
            sleep(Duration.millisecond * 2)
        }
        tcpTracker.Close()
        udpTracker.Close()

        @Expect(tcpRaw.closeCalls.load(), 1)
        @Expect(udpRaw.closeCalls.load(), 1)
    }
}
