package mutsumi_core.component.iface

import std.collection.HashMap
import std.sync.Mutex
import mutsumi_base.common.netip
@When[os == "Windows"]
import mutsumi_base.win_net

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: HashMap<Int64, Int64>, _: Mutex, _: netip.Addr): Unit {
}
@When[os == "Windows"]
public let FlagUp: UInt32 = 0x1
@When[os == "Windows"]
public let FlagBroadcast: UInt32 = 0x2
@When[os == "Windows"]
public let FlagLoopback: UInt32 = 0x8
@When[os == "Windows"]
public let FlagPointToPoint: UInt32 = 0x10
@When[os == "Windows"]
public let FlagMulticast: UInt32 = 0x1000

@When[os == "Windows"]
public class Interface {
    public var Index: Int64 = 0
    public var MTU: Int64 = 0
    public var Name: String = ""
    public var HardwareAddr: Array<UInt8> = Array<UInt8>(0, { _ => UInt8(0) })
    public var Flags: UInt32 = 0
    public var Addresses: Array<netip.Prefix> = Array<netip.Prefix>(0, { _ => netip.PrefixFrom(netip.Addr(), 0) })

    public init() {}

    public func PickIPv4Addr(destination: netip.Addr): (Option<netip.Prefix>, Option<Exception>) {
        var fallback: Option<netip.Prefix> = None
        for (p in this.Addresses) {
            if (p.addr.Is4()) {
                if (destination.IsValid() && p.Contains(destination)) {
                    return (Some(p), None)
                }
                if (fallback.isNone()) {
                    fallback = Some(p)
                }
            }
        }
        return (fallback, if (fallback.isSome()) { None } else { Some(Exception("no IPv4 address on interface ${this.Name}")) })
    }

    public func PickIPv6Addr(destination: netip.Addr): (Option<netip.Prefix>, Option<Exception>) {
        var fallback: Option<netip.Prefix> = None
        for (p in this.Addresses) {
            if (p.addr.Is6()) {
                if (destination.IsValid() && p.Contains(destination)) {
                    return (Some(p), None)
                }
                if (fallback.isNone()) {
                    fallback = Some(p)
                }
            }
        }
        return (fallback, if (fallback.isSome()) { None } else { Some(Exception("no IPv6 address on interface ${this.Name}")) })
    }
}

@When[os == "Windows"]
let ifaceMu: Mutex = Mutex()
@When[os == "Windows"]
var ifaceMapCache: Option<HashMap<String, Interface>> = None

@When[os == "Windows"]
public func Interfaces(): (HashMap<String, Interface>, Option<Exception>) {
    ifaceMu.lock()
    match (ifaceMapCache) {
        case Some(c) =>
            ifaceMu.unlock()
            return (c, None)
        case None => ()
    }
    ifaceMu.unlock()

    let (adapters, err) = win_net.queryWindowsAdapters()
    if (err.isSome()) {
        return (HashMap<String, Interface>(), err)
    }
    let result = HashMap<String, Interface>()
    for (a in adapters) {
        let iface = Interface()
        iface.Index = a.index
        iface.MTU = a.mtu
        iface.Name = a.name
        iface.HardwareAddr = a.hardwareAddr
        if (a.operStatus == 1) {
            iface.Flags = iface.Flags | FlagUp
        }
        if (a.ifType == 24) {
            iface.Flags = iface.Flags | FlagLoopback
        } else {
            iface.Flags = iface.Flags | FlagBroadcast | FlagMulticast
        }
        iface.Addresses = a.addresses
        if (iface.Name.size > 0) {
            result.add(iface.Name, iface)
        }
    }
    ifaceMu.lock()
    ifaceMapCache = Some(result)
    ifaceMu.unlock()
    return (result, None)
}

@When[os == "Windows"]
public func ResolveInterface(name: String): (Option<Interface>, Option<Exception>) {
    let (m, err) = Interfaces()
    if (err.isSome()) {
        return (None, err)
    }
    return (m.get(name), None)
}

@When[os == "Windows"]
public func ResolveInterfaceByAddr(addr: netip.Addr): (Option<Interface>, Option<Exception>) {
    let (m, err) = Interfaces()
    if (err.isSome()) {
        return (None, err)
    }
    for ((_, iface) in m) {
        for (p in iface.Addresses) {
            if (p.addr == addr) {
                return (Some(iface), None)
            }
        }
    }
    return (None, None)
}

@When[os == "Windows"]
public func IsLocalIp(addr: netip.Addr): (Bool, Option<Exception>) {
    let (opt, err) = ResolveInterfaceByAddr(addr)
    return (opt.isSome(), err)
}

@When[os == "Windows"]
public func FlushCache(): Unit {
    ifaceMu.lock()
    ifaceMapCache = None
    ifaceMu.unlock()
}
