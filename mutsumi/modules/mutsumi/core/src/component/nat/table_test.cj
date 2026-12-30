package mutsumi_core.component.nat

import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.netip
import mutsumi_contract.constant

class NatTestPacketSender <: constant.PacketSender {
    let id: Int64

    init(id: Int64) {
        this.id = id
    }

    public func Send(packet: constant.PacketAdapter): Unit {
        packet.Drop()
    }

    public func Process(_: constant.PacketConn, _: constant.WriteBackProxy): Unit {
    }

    public func Close(): Unit {
    }

    public func DoSniff(_: constant.Metadata): Unit {
    }

    public func AddMapping(_: constant.Metadata, _: constant.Metadata): Unit {
    }

    public func RestoreReadFrom(addr: netip.Addr): netip.Addr {
        return addr
    }
}

@Test
class NatTableLimitTests {
    @TestCase
    func sweepExpiredRemovesIdleEntriesAndRefreshesOnHit() {
        let table = Table(4, 1000)
        let first = table.GetOrCreate("a", { => NatTestPacketSender(1) })
        @Expect(first.Existed, false)
        let again = table.GetOrCreate("a", { => NatTestPacketSender(2) })
        @Expect(again.Existed, true)
        @Expect(table.Get("a").isSome(), true)
        let now = DateTime.now().toUnixTimeStamp().toMilliseconds()
        @Expect(table.SweepExpired(now + 500), 0)
        @Expect(table.SweepExpired(now + 2000), 1)
        @Expect(table.Get("a").isNone(), true)
    }

    @TestCase
    func capacityEvictsOldestEntryWhenFull() {
        let table = Table(2, 60_000)
        let _ = table.GetOrCreate("a", { => NatTestPacketSender(1) })
        sleep(Duration.millisecond * 10)
        let _ = table.GetOrCreate("b", { => NatTestPacketSender(2) })
        sleep(Duration.millisecond * 10)
        let c = table.GetOrCreate("c", { => NatTestPacketSender(3) })
        @Expect(c.Existed, false)
        @Expect(table.Get("a").isNone(), true)
        @Expect(table.Get("b").isSome(), true)
        @Expect(table.Get("c").isSome(), true)
    }

    @TestCase
    func capacitySweepsExpiredBeforeEvictingActiveEntry() {
        let table = Table(1, 1000)
        let _ = table.GetOrCreate("old", { => NatTestPacketSender(1) })
        let now = DateTime.now().toUnixTimeStamp().toMilliseconds()
        @Expect(table.SweepExpired(now + 2000), 1)
        let fresh = table.GetOrCreate("new", { => NatTestPacketSender(2) })
        @Expect(fresh.Existed, false)
        @Expect(table.Get("new").isSome(), true)
    }
}
