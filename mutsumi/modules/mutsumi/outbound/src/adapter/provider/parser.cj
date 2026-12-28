package mutsumi_outbound.adapter.provider

// 对照 mihomo adapter/provider/parser.go。
// 全量切换至强类型 ProxyProviderSpec，彻底移除动态反射解码。

import std.collection.{ArrayList, HashMap}

import mutsumi_base.common.utils
import mutsumi_core.component.resource
import mutsumi_contract.ProxyProviderSpec
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P

// ParseProxyProviderSpec：解析强类型 ProxyProviderSpec 为 ProxyProvider（失败 throw）。
public func ParseProxyProviderSpec(name: String, spec: ProxyProviderSpec, tunnel: Option<constant.Tunnel>): P.ProxyProvider {
    if (spec.hasOverrideExpr) {
        throw UnsupportedException("override-expr not supported (expr engine not ported [-])")
    }

    let expectedStatus = utils.NewUInt16Ranges(spec.healthCheck.expectedStatus)

    var hcInterval: UInt64 = UInt64(0)
    var intervalSec = spec.healthCheck.interval
    if (spec.healthCheck.enable) {
        if (intervalSec == 0) {
            intervalSec = 300
        }
        hcInterval = UInt64(intervalSec)
    }
    let hc = NewHealthCheck(ArrayList<constant.Proxy>().toArray(),
        spec.healthCheck.url, UInt64(spec.healthCheck.timeout), hcInterval,
        spec.healthCheck.lazy, expectedStatus)

    let (specsParser, bufParser) = NewProxiesSpecParsers(name, tunnel, spec.filter,
        spec.excludeFilter, spec.excludeType, spec.dialerProxy, spec.overrideSpec, spec.ageSecretKey)

    if (spec.providerType == "inline") {
        return NewInlineProvider(name, spec.payload, specsParser, hc)
    }

    let vehicle: P.Vehicle = if (spec.providerType == "http") {
        var path = constant.Path.GetPathByHash("proxies", spec.url)
        if (spec.path != "") {
            path = constant.Path.Resolve(spec.path)
            if (!constant.Path.IsSafePath(path)) {
                throw constant.Path.ErrNotSafePath(path)
            }
        }
        let header = HashMap<String, String>()
        for ((k, vs) in spec.header) {
            if (let Some(v0) <- vs.get(0)) {
                header.add(k, v0)
            }
        }
        resource.HTTPVehicle(spec.url, path, spec.proxy, header, resource.DefaultHttpTimeout, spec.sizeLimit)
    } else {
        if (spec.providerType != "file") {
            throw IllegalArgumentException("unsupport vehicle type: ${spec.providerType}")
        }
        let path = constant.Path.Resolve(spec.path)
        if (!constant.Path.IsSafePath(path)) {
            throw constant.Path.ErrNotSafePath(path)
        }
        resource.FileVehicle(path)
    }

    let interval = Duration.second * spec.interval
    return NewProxySetProvider(name, interval, spec.payload, specsParser, bufParser, vehicle, hc)
}
