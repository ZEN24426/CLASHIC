package mortis_ctl.hub.executor

import std.unittest.*
import std.unittest.testmacro.*

@Test
class SandboxGateTests {
    @TestCase
    func netfilterGateRejectsWithoutRunningCommands() {
        let box = Array<Int64>(1, repeat: 0)
        let wasAllowed = IsNetfilterAllowed()
        SetNetCmdRunner({ _: Array<String> =>
            box[0] += 1
            (true, "ok")
        })
        SetNetfilterAllowed(false)
        @Assert(!IsNetfilterAllowed())
        let res = setTProxyIPTables("lo", Array<String>(), 7895, false, 0)
        @Assert(res.isSome())
        @Assert(box[0] == 0)

        iptInterfaceName = "tun0"
        iptTProxyPort = 7895
        iptDnsRedirect = true
        iptDnsPort = 53
        cleanupTProxyIPTables()
        @Assert(box[0] == 0)
        @Assert(iptInterfaceName == "" && iptTProxyPort == 0 && !iptDnsRedirect && iptDnsPort == 0)

        SetNetfilterAllowed(true)
        @Assert(IsNetfilterAllowed())
        SetNetfilterAllowed(wasAllowed)
        ResetNetCmdRunner()
    }

    @TestCase
    func nonFatalIptablesFailureDoesNotExit() {
        SetIptablesFatal(false)
        iptablesFailed("sandbox test failure")
        let last = LastIptablesFailure()
        @Assert(last.isSome())
        @Assert(last.getOrThrow().contains("sandbox test failure"))
    }

    @TestCase
    func mobileStubRunnerSemanticsRejectWithoutProcess() {
        let stub: (Array<String>) -> (Bool, String) = { args: Array<String> =>
            let cmd = if (args.size > 0) { args[0] } else { "<empty>" }
            (false, "external command '${cmd}' is unsupported on OHOS/Android mobile targets")
        }
        let (ok1, msg1) = stub(["iptables", "-V"])
        @Assert(!ok1)
        @Assert(msg1.contains("iptables"))
        @Assert(msg1.contains("unsupported"))
        let (ok2, msg2) = stub(Array<String>())
        @Assert(!ok2)
        @Assert(msg2.contains("unsupported"))

        let wasAllowed = IsNetfilterAllowed()
        SetNetCmdRunner(stub)
        SetNetfilterAllowed(true)
        let res = setTProxyIPTables("lo", Array<String>(), 7895, false, 0)
        @Assert(res.isSome())
        @Assert(res.getOrThrow().message.contains("iptables"))
        cleanupTProxyIPTables()
        @Assert(iptInterfaceName == "" && iptTProxyPort == 0)
        SetNetfilterAllowed(wasAllowed)
        ResetNetCmdRunner()
    }
}

// @Test 宏在 @When 裁剪之前展开类体，因此 @When 放在整个测试类外层、类内不再嵌套 @When。
@When[env == "ohos" || env == "android"]
@Test
class MobileSandboxGateTests {
    @TestCase
    func mobileDefaultRunnerIsStub() {
        let (ok, msg) = defaultNetCmdRunner(["iptables", "-V"])
        @Assert(!ok)
        @Assert(msg.contains("unsupported"))
    }
}
