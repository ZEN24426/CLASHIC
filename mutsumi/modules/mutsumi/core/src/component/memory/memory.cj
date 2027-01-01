package mutsumi_core.component.memory

// 对齐 mihomo component/memory/memory_linux.go。
// GetMemoryInfo 读 /proc/<pid>/statm 换算 RSS/VMS。
// 差异：pageSize 硬编码 4096（Cangjie std 无 Getpagesize；Linux x86_64/arm64
// 均 4096）；HOST_PROC 环境变量不支持（容器场景 [-]）。

import std.fs

public struct MemoryInfoStat {
    public let RSS: UInt64
    public let VMS: UInt64

    public init(rss: UInt64, vms: UInt64) {
        this.RSS = rss
        this.VMS = vms
    }
}

let pageSize: UInt64 = 4096

// GetMemoryInfo：返回 (info?, err)。statm 缺失或格式非法时 err 置位。
public func GetMemoryInfo(pid: Int32): (Option<MemoryInfoStat>, Option<Exception>) {
    let path = "/proc/${pid}/statm"
    let bytes: Array<Byte>
    try {
        bytes = fs.File.readFrom(path)
    } catch (e: Exception) {
        return (None, Some(e))
    }
    let content = String.fromUtf8(bytes)
    let fields = content.split(" ")
    if (fields.size < 2) {
        return (None, Some(Exception("invalid statm format: ${content}")))
    }
    let vms = match (parseUInt64(fields[0])) {
        case Some(v) => v
        case None => return (None, Some(Exception("invalid statm vms: ${fields[0]}")))
    }
    let rss = match (parseUInt64(fields[1])) {
        case Some(v) => v
        case None => return (None, Some(Exception("invalid statm rss: ${fields[1]}")))
    }
    return (Some(MemoryInfoStat(rss * pageSize, vms * pageSize)), None)
}

func parseUInt64(s: String): Option<UInt64> {
    if (s.size == 0) {
        return None
    }
    var v: UInt64 = 0
    for (c in s.toArray()) {
        if (c < 48 || c > 57) {
            return None
        }
        v = v * 10 + UInt64(c - 48)
    }
    return Some(v)
}

// readFileOrEmpty：读文本文件，缺失/异常（Windows 无 /proc、容器无某路径）安全回退空串，绝不 panic。
@When[os != "Windows"]
func readFileOrEmpty(path: String): String {
    try {
        return String.fromUtf8(fs.File.readFrom(path))
    } catch (e: Exception) {
        return ""
    }
}

// parseKbField：逐行扫描以 key 开头的行，取该行首个连续数字串（键名不含数字，即 kB 数值）换算字节；失败返回 0。
// 免疫 4KB/16KB 页差异：/proc 的 VmRSS/MemTotal 恒以 kB 表述，与页大小无关。
func parseKbField(content: String, key: String): UInt64 {
    for (line in content.split("\n")) {
        if (line.startsWith(key)) {
            var v: UInt64 = 0
            var started = false
            for (c in line.toArray()) {
                if (c >= 48 && c <= 57) {
                    v = v * 10 + UInt64(c - 48)
                    started = true
                } else if (started) {
                    break
                }
            }
            if (started) {
                return v * 1024
            }
            return 0
        }
    }
    return 0
}

// parseVmRssBytes：解析 /proc/<pid>/status 的 "VmRSS:" 行 → 字节；失败返回 0。
public func parseVmRssBytes(statusContent: String): UInt64 {
    return parseKbField(statusContent, "VmRSS:")
}

// parseMemTotalBytes：解析 /proc/meminfo 的 "MemTotal:" 行 → 字节；失败返回 0。
public func parseMemTotalBytes(meminfoContent: String): UInt64 {
    return parseKbField(meminfoContent, "MemTotal:")
}

// parseCgroupMemoryLimitBytes：解析 cgroup memory limit 文本 → 字节。
// 允许前后空白/换行；"max"/空/含任何非数字非空白字符 → 0；
// 数值 >= 1PiB 视为无容器上限（cgroup v1 无限制魔数如 9223372036854771712）→ 0。
public func parseCgroupMemoryLimitBytes(raw: String): UInt64 {
    var v: UInt64 = 0
    var any = false
    var seenDigit = false
    for (c in raw.toArray()) {
        if (c >= 48 && c <= 57) {
            v = v * 10 + UInt64(c - 48)
            any = true
            seenDigit = true
        } else if (c == 32 || c == 9 || c == 10 || c == 13) {
            if (seenDigit) {
                continue // 尾随空白
            }
            continue // 前导空白
        } else {
            return 0 // 字母、符号（max/12KB/-100/1_000）一律视为非法
        }
    }
    if (!any) {
        return 0
    }
    if (v >= (UInt64(1) << 50)) {
        return 0
    }
    return v
}

// GetSelfRssBytes：本进程真实 RSS（字节）。优先 /proc/self/status 的 VmRSS（kB，免疫页大小），
// 缺失/解析为 0 时才回退 /proc/self/statm（resident 页数 × pageSize）。Windows/无 /proc → 0。
@When[os != "Windows"]
public func GetSelfRssBytes(): UInt64 {
    let status = readFileOrEmpty("/proc/self/status")
    if (status.size > 0) {
        let v = parseVmRssBytes(status)
        if (v > 0) {
            return v
        }
    }
    let statm = readFileOrEmpty("/proc/self/statm")
    if (statm.size == 0) {
        return 0
    }
    let fields = statm.split(" ")
    if (fields.size < 2) {
        return 0
    }
    match (parseUInt64(fields[1])) {
        case Some(pages) => return pages * pageSize
        case None => return 0
    }
}

// GetOsMemoryLimit：进程可用内存上限（字节）。取 min(cgroup 硬上限, 宿主 MemTotal)；
// 无容器上限时返回宿主 MemTotal；非 Linux 或读取失败安全返回 0。
@When[os != "Windows"]
public func GetOsMemoryLimit(): UInt64 {
    let hostTotal = parseMemTotalBytes(readFileOrEmpty("/proc/meminfo"))
    var cgLimit = parseCgroupMemoryLimitBytes(readFileOrEmpty("/sys/fs/cgroup/memory.max"))
    if (cgLimit == 0) {
        cgLimit = parseCgroupMemoryLimitBytes(readFileOrEmpty("/sys/fs/cgroup/memory/memory.limit_in_bytes"))
    }
    if (cgLimit > 0 && hostTotal > 0) {
        return if (cgLimit < hostTotal) { cgLimit } else { hostTotal }
    }
    if (cgLimit > 0) {
        return cgLimit
    }
    return hostTotal
}
