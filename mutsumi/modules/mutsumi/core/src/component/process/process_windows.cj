package mutsumi_core.component.process

import mutsumi_base.common.netip
import mutsumi_contract.constant

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: netip.Addr, _: constant.AdapterType): Unit {
}
@When[os == "Windows"]
public let ErrInvalidNetwork: Exception = Exception("invalid network")
@When[os == "Windows"]
public let ErrPlatformNotSupport: Exception = Exception("not support on this platform")
@When[os == "Windows"]
public let ErrNotFound: Exception = Exception("process not found")

@When[os == "Windows"]
public type PackageNameResolver = (constant.Metadata) -> (String, Option<Exception>)
@When[os == "Windows"]
public var DefaultPackageNameResolver: Option<PackageNameResolver> = None

@When[os == "Windows"]
public func FindPackageName(metadata: constant.Metadata): (String, Option<Exception>) {
    match (DefaultPackageNameResolver) {
        case Some(fn) => return fn(metadata)
        case None => return ("", Some(ErrPlatformNotSupport))
    }
}

@When[os == "Windows"]
public func FindProcessName(_: String, _: netip.Addr, _: Int64): (UInt32, String, Option<Exception>) {
    return (0, "", Some(ErrPlatformNotSupport))
}
