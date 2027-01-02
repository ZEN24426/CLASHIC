package mutsumi_contract.constant

// CidrRuleInfo：IP-CIDR 规则的只读前缀属性。
// 单独成接口而不并入 Rule：并入会让全部规则实现类被迫补方法。
// rules/accel 只按它取前缀与 no-resolve 属性，从而不必反向依赖
// mutsumi_core.rules.common（那会把 geodata -> resource -> tunnel 的既有依赖环闭死）。
import mutsumi_base.common.netip

public interface CidrRuleInfo {
    func CidrPrefix(): netip.Prefix
    func CidrIsSource(): Bool
    func CidrNoResolve(): Bool
}
