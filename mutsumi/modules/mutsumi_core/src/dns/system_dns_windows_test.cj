package mutsumi_core.dns

import mutsumi_base.common.netip
import std.collection.HashSet
import std.unittest.*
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
