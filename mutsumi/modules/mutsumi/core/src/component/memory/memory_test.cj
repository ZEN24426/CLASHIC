package mutsumi_core.component.memory

import std.unittest.*
import std.unittest.testmacro.*

// 纯内存解析单测：不依赖 /proc、/sys，任何平台可跑。覆盖 VmRSS/MemTotal kB 解析
// 与 cgroup limit（正常值 / max / v1 无限制魔数 / 畸形输入）。
@Test
class MemoryParseTests {
    @TestCase
    func parseVmRssBytesNormal() {
        let status = "Name:\tclashic-core\nVmPeak:\t  123456 kB\nVmRSS:\t   54321 kB\nRssAnon:\t 40000 kB\n"
        @Assert(parseVmRssBytes(status) == 54321 * 1024)
    }

    @TestCase
    func parseVmRssBytesZeroAndMissing() {
        @Assert(parseVmRssBytes("VmRSS:\t0 kB\n") == 0)
        @Assert(parseVmRssBytes("Name:\tx\nVmSize:\t10 kB\n") == 0)
        @Assert(parseVmRssBytes("") == 0)
    }

    @TestCase
    func parseMemTotalBytesNormal() {
        let meminfo = "MemTotal:       16384000 kB\nMemFree:         8192000 kB\n"
        @Assert(parseMemTotalBytes(meminfo) == 16384000 * 1024)
    }

    @TestCase
    func parseMemTotalBytesMissing() {
        @Assert(parseMemTotalBytes("SwapTotal: 0 kB\n") == 0)
        @Assert(parseMemTotalBytes("MemTotal:") == 0)
    }

    @TestCase
    func parseCgroupNormalValue() {
        @Assert(parseCgroupMemoryLimitBytes("268435456\n") == 268435456)
        @Assert(parseCgroupMemoryLimitBytes("  134217728  ") == 134217728)
    }

    @TestCase
    func parseCgroupMaxAndEmpty() {
        @Assert(parseCgroupMemoryLimitBytes("max\n") == 0)
        @Assert(parseCgroupMemoryLimitBytes("") == 0)
        @Assert(parseCgroupMemoryLimitBytes("   ") == 0)
    }

    @TestCase
    func parseCgroupV1UnlimitedMagic() {
        // cgroup v1 无限制魔数 >= 1PiB 视为无容器上限
        @Assert(parseCgroupMemoryLimitBytes("9223372036854771712\n") == 0)
        @Assert(parseCgroupMemoryLimitBytes("9223372036854775807") == 0)
    }

    @TestCase
    func parseCgroupMalformed() {
        @Assert(parseCgroupMemoryLimitBytes("12KB") == 0)
        @Assert(parseCgroupMemoryLimitBytes("-100") == 0)
        @Assert(parseCgroupMemoryLimitBytes("1_000") == 0)
        // 恰为 1PiB 边界（1<<50）按无限制处理 → 0
        @Assert(parseCgroupMemoryLimitBytes("1125899906842624") == 0)
        // 严格小于 1PiB 的合法值（1TiB）仍保留
        @Assert(parseCgroupMemoryLimitBytes("1099511627776") == 1099511627776)
    }
}
