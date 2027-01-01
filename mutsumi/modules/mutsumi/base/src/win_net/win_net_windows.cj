package mutsumi_base.win_net

import std.collection.{ArrayList, HashSet}
import mutsumi_base.common.netip

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: ArrayList<Int64>, _: HashSet<Int64>, _: netip.Addr): Unit {
}
@When[os == "Windows"]
@C
foreign func GetAdaptersAddresses(family: UInt32, flags: UInt32, reserved: CPointer<Unit>,
    adapterAddresses: CPointer<UInt8>, sizePointer: CPointer<UInt32>): UInt32

@When[os == "Windows"]
@C
foreign func malloc(size: UIntNative): CPointer<UInt8>

@When[os == "Windows"]
@C
foreign func free(ptr: CPointer<UInt8>): Unit

@When[os == "Windows"]
public struct WinAdapterInfo {
    public let index: Int64
    public let mtu: Int64
    public let name: String
    public let descLower: String
    public let hardwareAddr: Array<UInt8>
    public let ifType: UInt32
    public let operStatus: UInt32
    public let hasGateway: Bool
    public let addresses: Array<netip.Prefix>
    public let dnsServers: Array<String>

    public init(index: Int64, mtu: Int64, name: String, hardwareAddr: Array<UInt8>,
        ifType: UInt32, operStatus: UInt32, addresses: Array<netip.Prefix>, dnsServers: Array<String>,
        descLower!: String = "", hasGateway!: Bool = false) {
        this.index = index
        this.mtu = mtu
        this.name = name
        this.descLower = descLower
        this.hardwareAddr = hardwareAddr
        this.ifType = ifType
        this.operStatus = operStatus
        this.hasGateway = hasGateway
        this.addresses = addresses
        this.dnsServers = dnsServers
    }
}

@When[os == "Windows"]
func readU16LE(p: CPointer<UInt8>, off: Int64): UInt16 {
    return UInt16(unsafe { (p + off).read() }) | (UInt16(unsafe { (p + off + 1).read() }) << 8)
}

@When[os == "Windows"]
func readU32LE(p: CPointer<UInt8>, off: Int64): UInt32 {
    let b0 = UInt32(unsafe { (p + off).read() })
    let b1 = UInt32(unsafe { (p + off + 1).read() })
    let b2 = UInt32(unsafe { (p + off + 2).read() })
    let b3 = UInt32(unsafe { (p + off + 3).read() })
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

@When[os == "Windows"]
func readPtr(p: CPointer<UInt8>, off: Int64): CPointer<UInt8> {
    let pp = unsafe { CPointer<CPointer<UInt8>>(p + off) }
    return unsafe { pp.read() }
}

@When[os == "Windows"]
func readWStrAsciiLower(p: CPointer<UInt8>): String {
    if (p.isNull()) {
        return ""
    }
    let out = ArrayList<UInt8>()
    var i: Int64 = 0
    while (i < 256) {
        let lo = unsafe { (p + i * 2).read() }
        let hi = unsafe { (p + i * 2 + 1).read() }
        if (lo == 0 && hi == 0) {
            break
        }
        if (hi == 0 && lo >= 32 && lo <= 126) {
            let ch = if (lo >= 65 && lo <= 90) { lo + 32 } else { lo }
            out.add(ch)
        } else {
            out.add(32)
        }
        i += 1
    }
    return String.fromUtf8(out.toArray())
}

@When[os == "Windows"]
func isVirtualAdapter(a: WinAdapterInfo): Bool {
    if (a.ifType == 53 || a.ifType == 131 || a.ifType == 24) {
        return true
    }
    let d = a.descLower
    return d.contains("hyper-v") || d.contains("vethernet") || d.contains("wsl") ||
        d.contains("vmware") || d.contains("virtualbox") || d.contains("vbox") ||
        d.contains("wintun") || d.contains("utun") || d.contains("tun ") || d.contains("tun-") ||
        d.contains("wireguard") || d.contains("tap-") || d.contains("clash") ||
        d.contains("bluetooth") || d.contains("loopback")
}

@When[os == "Windows"]
func readCStr(p: CPointer<UInt8>): String {
    if (p.isNull()) {
        return ""
    }
    var len: Int64 = 0
    while (len < 256 && unsafe { (p + len).read() } != 0) {
        len += 1
    }
    let buf = Array<UInt8>(len, repeat: 0)
    var i: Int64 = 0
    while (i < len) {
        buf[i] = unsafe { (p + i).read() }
        i += 1
    }
    return String.fromUtf8(buf)
}

@When[os == "Windows"]
func isWinSiteLocalDnsPlaceholder(b16: Array<UInt8>): Bool {
    return b16.size == 16 &&
        b16[0] == 0xFE && b16[1] == 0xC0 &&
        b16[2] == 0x00 && b16[3] == 0x00 &&
        b16[4] == 0x00 && b16[5] == 0x00 &&
        b16[6] == 0xFF && b16[7] == 0xFF
}

@When[os == "Windows"]
func readSockaddrIp(sa: CPointer<UInt8>, filterDnsPlaceholder: Bool): Option<netip.Addr> {
    if (sa.isNull()) {
        return None
    }
    let family = readU16LE(sa, 0)
    if (family == 2) {
        let b0 = unsafe { (sa + 4).read() }
        let b1 = unsafe { (sa + 5).read() }
        let b2 = unsafe { (sa + 6).read() }
        let b3 = unsafe { (sa + 7).read() }
        let ip = netip.AddrFrom4([b0, b1, b2, b3])
        if (ip.IsValid()) {
            return Some(ip)
        }
        return None
    } else if (family == 23) {
        let b16 = Array<UInt8>(16, repeat: 0)
        var j: Int64 = 0
        while (j < 16) {
            b16[j] = unsafe { (sa + 8 + j).read() }
            j += 1
        }
        if (filterDnsPlaceholder && isWinSiteLocalDnsPlaceholder(b16)) {
            return None
        }
        let ip = netip.AddrFrom16(b16)
        if (ip.IsValid()) {
            return Some(ip)
        }
        return None
    }
    return None
}

@When[os == "Windows"]
public func queryWindowsAdapters(): (Array<WinAdapterInfo>, Option<Exception>) {
    let out = ArrayList<WinAdapterInfo>()
    var bufLen: UInt32 = 32768
    var sizeBuf = Array<UInt32>(1, repeat: bufLen)
    let sh = unsafe { acquireArrayRawData(sizeBuf) }
    var mem = unsafe { malloc(UIntNative(bufLen)) }
    if (mem.isNull()) {
        unsafe { releaseArrayRawData(sh) }
        return (Array<WinAdapterInfo>(), Some(Exception("malloc failed for GetAdaptersAddresses")))
    }
    // GAA_FLAG_INCLUDE_PREFIX (0x0010) | GAA_FLAG_INCLUDE_GATEWAYS (0x0080)
    let flags: UInt32 = 0x0090
    var rc = unsafe { GetAdaptersAddresses(0, flags, CPointer<Unit>(), mem, sh.pointer) }
    if (rc == 111) {
        unsafe { free(mem) }
        bufLen = unsafe { sh.pointer.read() }
        mem = unsafe { malloc(UIntNative(bufLen)) }
        if (mem.isNull()) {
            unsafe { releaseArrayRawData(sh) }
            return (Array<WinAdapterInfo>(), Some(Exception("realloc failed for GetAdaptersAddresses")))
        }
        rc = unsafe { GetAdaptersAddresses(0, flags, CPointer<Unit>(), mem, sh.pointer) }
    }
    unsafe { releaseArrayRawData(sh) }
    if (rc != 0) {
        unsafe { free(mem) }
        return (Array<WinAdapterInfo>(), Some(Exception("GetAdaptersAddresses failed: ${rc}")))
    }

    var cur = mem
    while (!cur.isNull()) {
        // IP_ADAPTER_ADDRESSES_LH offsets (64-bit Windows)
        let ifIndex = Int64(readU32LE(cur, 4))
        let nextPtr = readPtr(cur, 8)
        let adapterNamePtr = readPtr(cur, 16)
        let firstUnicastPtr = readPtr(cur, 24)
        let firstDnsPtr = readPtr(cur, 48)
        let descPtr = readPtr(cur, 64)
        let friendlyPtr = readPtr(cur, 72)
        let hwLen = Int64(readU32LE(cur, 88))
        // +92 is Flags (ULONG); verified against MinGW iptypes.h (x64 IP_ADAPTER_ADDRESSES_LH)
        let mtu = Int64(readU32LE(cur, 96))
        let ifType = readU32LE(cur, 100)
        let operStatus = readU32LE(cur, 104)
        let firstGatewayPtr = readPtr(cur, 208)
        let hasGateway = !firstGatewayPtr.isNull()

        let name = readCStr(adapterNamePtr)
        let descLower = readWStrAsciiLower(descPtr) + " " + readWStrAsciiLower(friendlyPtr)
        var hw = Array<UInt8>(0, repeat: 0)
        if (hwLen > 0 && hwLen <= 8) {
            hw = Array<UInt8>(hwLen, repeat: 0)
            var i: Int64 = 0
            while (i < hwLen) {
                hw[i] = unsafe { (cur + 80 + i).read() }
                i += 1
            }
        }

        let addrs = ArrayList<netip.Prefix>()
        var u = firstUnicastPtr
        while (!u.isNull()) {
            let nextU = readPtr(u, 8)
            let sa = readPtr(u, 16)
            let prefixLen = Int64(unsafe { (u + 52).read() })
            match (readSockaddrIp(sa, false)) {
                case Some(ip) => addrs.add(netip.PrefixFrom(ip, prefixLen))
                case None => ()
            }
            u = nextU
        }

        let dnsList = ArrayList<String>()
        var d = firstDnsPtr
        while (!d.isNull()) {
            let nextD = readPtr(d, 8)
            let sa = readPtr(d, 16)
            match (readSockaddrIp(sa, true)) {
                case Some(ip) =>
                    if (!ip.IsUnspecified()) {
                        dnsList.add(ip.toString())
                    }
                case None => ()
            }
            d = nextD
        }

        out.add(WinAdapterInfo(ifIndex, mtu, name, hw, ifType, operStatus, addrs.toArray(), dnsList.toArray(), descLower: descLower, hasGateway: hasGateway))
        cur = nextPtr
    }
    unsafe { free(mem) }
    return (out.toArray(), None)
}

@When[os == "Windows"]
func adapterPriority(a: WinAdapterInfo): Int64 {
    // Exclude virtual / tunnel adapters from preferred tiers.
    if (isVirtualAdapter(a)) {
        return 3
    }
    // Physical Ethernet (6) and Wi-Fi (71) with a default gateway first.
    if (a.hasGateway && (a.ifType == 6 || a.ifType == 71)) {
        return 0
    }
    // Any other non-virtual adapter with a default gateway.
    if (a.hasGateway) {
        return 1
    }
    // Non-virtual adapter without gateway.
    return 2
}

@When[os == "Windows"]
public func queryWindowsDnsServers(): Array<String> {
    let (adapters, err) = queryWindowsAdapters()
    if (err.isSome()) {
        return Array<String>()
    }
    let tier0 = ArrayList<String>()
    let tier1 = ArrayList<String>()
    let tier2 = ArrayList<String>()
    let fallback = ArrayList<String>()
    let seen = HashSet<String>()
    for (a in adapters) {
        // IfOperStatusUp == 1, skip loopback (IF_TYPE_SOFTWARE_LOOPBACK == 24)
        if (a.operStatus == 1 && a.ifType != 24) {
            let prio = adapterPriority(a)
            for (s in a.dnsServers) {
                if (seen.add(s)) {
                    if (prio == 0) {
                        tier0.add(s)
                    } else if (prio == 1) {
                        tier1.add(s)
                    } else if (prio == 2) {
                        tier2.add(s)
                    } else {
                        fallback.add(s)
                    }
                }
            }
        }
    }
    let out = ArrayList<String>()
    for (s in tier0) { out.add(s) }
    for (s in tier1) { out.add(s) }
    for (s in tier2) { out.add(s) }
    // Only use virtual/tunnel adapter DNS if no physical/regular Up adapter provided DNS.
    if (out.size == 0) {
        for (s in fallback) { out.add(s) }
    }
    return out.toArray()
}
