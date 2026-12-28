package mutsumi_core.rules.provider

// 对齐 mihomo rules/provider/parse.go。
// 全量切换至强类型 RuleProviderSpec，彻底移除动态反射解码。

import std.collection.{ArrayList, HashMap}

import mutsumi_core.component.resource.{DefaultHttpTimeout, FileVehicle, HTTPVehicle}
import mutsumi_contract.RuleProviderSpec
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P
import mutsumi_core.rules.common

// ParseRuleProviderSpec 解析强类型 RuleProviderSpec 为 RuleProvider。
public func ParseRuleProviderSpec(name: String, spec: RuleProviderSpec,
    parse: common.ParseRuleFunc): P.RuleProvider {
    let behavior = P.ParseBehavior(spec.behavior)
    let format = P.ParseRuleFormat(spec.format)

    let vehicle: P.Vehicle = match (spec.providerType) {
        case "file" =>
            let path = constant.Path.Resolve(spec.path)
            if (!constant.Path.IsSafePath(path)) {
                throw constant.Path.ErrNotSafePath(path)
            }
            FileVehicle(path)
        case "http" =>
            var path = constant.Path.GetPathByHash("rules", spec.url)
            if (spec.path != "") {
                path = constant.Path.Resolve(spec.path)
                if (!constant.Path.IsSafePath(path)) {
                    throw constant.Path.ErrNotSafePath(path)
                }
            }
            HTTPVehicle(spec.url, path, spec.proxy, flattenHeader(spec.header),
                DefaultHttpTimeout, spec.sizeLimit)
        case "inline" =>
            return InlineProvider(name, behavior, spec.payload.toArray(), parse)
        case _ =>
            throw IllegalArgumentException("unsupported vehicle type: ${spec.providerType}")
    }

    var intervalSec = spec.interval
    if (intervalSec < 0) {
        intervalSec = 0
    }
    let interval = Duration.second * intervalSec

    return RuleSetProvider(name, behavior, format, interval, vehicle, spec.payload.toArray(), parse)
}

// flattenHeader：Go header 为 map[string][]string → HTTPVehicle 简化为单值头（取每键首值）。
func flattenHeader(header: HashMap<String, ArrayList<String>>): HashMap<String, String> {
    let out = HashMap<String, String>()
    for ((k, vs) in header) {
        if (vs.size > 0) {
            out.add(k, (vs.get(0)).getOrThrow())
        }
    }
    return out
}
