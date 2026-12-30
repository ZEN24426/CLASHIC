package mutsumi_outbound.adapter.provider_lifecycle_test

import mutsumi_base.common.context
import mutsumi_base.common.utils.{HashType, NewUInt16Ranges}
import mutsumi_contract.ProxySpec
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P
import mutsumi_outbound.adapter.provider.{NewHealthCheck, NewProxySetProvider}
import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

class FailingVehicle <: P.Vehicle {
    public func Type(): P.VehicleType {
        return P.VehicleType.HTTP
    }

    public func Path(): String {
        return "/tmp/nonexistent-provider-lifecycle-test.yaml"
    }

    public func Url(): String {
        return "http://127.0.0.1/fail"
    }

    public func Proxy(): String {
        return ""
    }

    public func Read(_: context.Context, _: HashType): (Array<Byte>, HashType) {
        throw Exception("simulated network error")
    }

    public func Write(_: Array<Byte>): Unit {}
}

@Test
class ProxySetProviderLifecycleTests {
    @TestCase
    func initialFailureAndIdempotentClose() {
        let hc = NewHealthCheck(ArrayList<constant.Proxy>().toArray(),
            "http://127.0.0.1/generate_204", UInt64(1000), UInt64(60), false,
            NewUInt16Ranges("204"))
        let pv = NewProxySetProvider("fail-pv", Duration.second * 60, ArrayList<ProxySpec>(),
            { _ => ArrayList<constant.Proxy>().toArray() },
            { _ => ArrayList<constant.Proxy>().toArray() },
            FailingVehicle(), hc)

        var threw = false
        try {
            pv.Initial()
        } catch (_: Exception) {
            threw = true
        }
        @Expect(threw, true)
        @Expect(pv.Closed(), false)

        pv.Close()
        @Expect(pv.Closed(), true)
        // 二次 Close 幂等
        pv.Close()
        @Expect(pv.Closed(), true)
    }
}
