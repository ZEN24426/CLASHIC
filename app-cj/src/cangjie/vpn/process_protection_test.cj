package clashic.vpn

import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

@Test
class ProcessProtectionTests {
    @TestCase
    func gatesOpenAndProtectionStateTracked() {
        let gate = ProcessProtection()
        gate.assertCoreStartAllowed()
        gate.assertCoreLoadAllowed()
        assertProcessProtectionSetupBlocked()
        let sawPending = AtomicBool(false)
        gate.establish({ =>
            sawPending.store(gate.state == ProtectionState.Pending)
        })
        @Assert(sawPending.load())
        @Assert(gate.state == ProtectionState.Requested)
        gate.assertCoreStartAllowed()
        gate.assertCoreLoadAllowed()
        gate.close()
        gate.assertCoreStartAllowed()
        @Assert(gate.state == ProtectionState.Closed)
    }

    @TestCase
    func failureBlocksUseAndCannotBeRetriedBySameGate() {
        let gate = ProcessProtection()
        var threw = false
        try {
            gate.establish({ =>
                throw Exception("system error")
            })
        } catch (_) {
            threw = true
        }
        @Assert(threw)
        @Assert(gate.state == ProtectionState.Failed)
        gate.assertCoreStartAllowed()
        var refused = false
        try {
            gate.establish({ => () })
        } catch (_) {
            refused = true
        }
        @Assert(refused)
        @Assert(gate.state == ProtectionState.Failed)
    }

    @TestCase
    func concurrentProtectionRefusedAndClosingDuringCallInvalidatesIt() {
        let gate = ProcessProtection()
        let entered = AtomicBool(false)
        let release = AtomicBool(false)
        let failed = AtomicBool(false)
        let fut = spawn {
            try {
                gate.establish({ =>
                    entered.store(true)
                    var spins: Int64 = 0
                    while (!release.load() && spins < 30000) {
                        sleep(Duration.millisecond)
                        spins += 1
                    }
                })
            } catch (_) {
                failed.store(true)
            }
        }
        var spins: Int64 = 0
        while (!entered.load() && spins < 30000) {
            sleep(Duration.millisecond)
            spins += 1
        }
        @Assert(entered.load())
        var refused = false
        try {
            gate.establish({ => () })
        } catch (_) {
            refused = true
        }
        @Assert(refused)
        gate.close()
        release.store(true)
        fut.get()
        @Assert(failed.load())
        @Assert(gate.state == ProtectionState.Closed)
        gate.assertCoreStartAllowed()
    }

    @TestCase
    func synchronousExceptionFromSystemAdapterAlsoFailsClosed() {
        let gate = ProcessProtection()
        var threw = false
        try {
            gate.establish({ =>
                throw Exception("unavailable")
            })
        } catch (_) {
            threw = true
        }
        @Assert(threw)
        @Assert(gate.state == ProtectionState.Failed)
    }
}
