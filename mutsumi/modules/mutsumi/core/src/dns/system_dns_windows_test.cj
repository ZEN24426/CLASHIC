package mutsumi_core.dns

@When[os == "Windows"]
import mutsumi_base.common.netip
@When[os == "Windows"]
import std.collection.HashSet
@When[os == "Windows"]
import std.unittest.*
@When[os == "Windows"]
import std.unittest.testmacro.*

@When[os == "Windows"]
@Test
class WindowsSystemDnsTests {
    @TestCase
    func readConfigFiltersPlaceholdersAndDedupes() {
        let (servers, err) = dnsReadConfig()
        @Expect(err.isNone())
        @Expect(servers.size > 0)
        let seen = HashSet<String>()
        for (s in servers) {
            let ipOpt = netip.ParseAddr(s)
            @Expect(ipOpt.isSome())
            let ip = ipOpt.getOrThrow()
            @Expect(!ip.IsUnspecified())
            @Expect(!s.startsWith("fec0:0:0:ffff"))
            @Expect(seen.add(s))
        }
    }
}
