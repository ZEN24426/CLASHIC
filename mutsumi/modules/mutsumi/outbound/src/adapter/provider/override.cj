package mutsumi_outbound.adapter.provider

// 对照 mihomo adapter/provider/override.go。
// 全量切换至强类型 mutsumi_contract.OverrideSpec + applyOverrideToSpec(spec: ProxySpec)。
// 差异：
//   - [-] override-expr（override_expr.go）：ParseProxyProviderSpec 前置拦截抛异常；
//   - regexp2.Replace($N 组引用) → 手写 regexReplaceAll（原 std 库 Matcher.replaceAll
//     不支持 $N 替换，展开 $0..$9）。

import mutsumi_base.common.regex.{NfaMatchData, NfaRegex}

import mutsumi_contract.{OverrideSpec, ProxySpec}

// applyOverrideToSpec：将 OverrideSpec 强类型覆写项写入 ProxySpec（失败 throw）。
public func applyOverrideToSpec(overrideSpec: OverrideSpec, spec: ProxySpec): Unit {
    if (let Some(v) <- overrideSpec.tfo) {
        spec.dialer.tfo = v
    }
    if (let Some(v) <- overrideSpec.mptcp) {
        spec.dialer.mptcp = v
    }
    if (let Some(v) <- overrideSpec.udp) {
        spec.udp = v
        spec.hasUdp = true
    }
    if (let Some(v) <- overrideSpec.udpOverTcp) {
        spec.udpOverTcp = v
    }
    if (let Some(v) <- overrideSpec.up) {
        spec.hysteria2.up = v
    }
    if (let Some(v) <- overrideSpec.down) {
        spec.hysteria2.down = v
    }
    if (let Some(v) <- overrideSpec.dialerProxy) {
        spec.dialer.dialerProxy = v
    }
    if (let Some(v) <- overrideSpec.skipCertVerify) {
        spec.tls.skipCertVerify = v
    }
    if (let Some(v) <- overrideSpec.nameCertVerify) {
        spec.tls.nameCertVerify = v
    }
    if (let Some(v) <- overrideSpec.interfaceName) {
        spec.dialer.interfaceName = v
    }
    if (let Some(v) <- overrideSpec.routingMark) {
        spec.dialer.routingMark = v
    }
    if (let Some(v) <- overrideSpec.ipVersion) {
        spec.dialer.ipVersion = v
    }

    for (expr in overrideSpec.proxyName) {
        spec.name = regexReplaceAll(expr.pattern, spec.name, expr.target)
    }
    if (let Some(prefix) <- overrideSpec.additionalPrefix) {
        spec.name = "${prefix}${spec.name}"
    }
    if (let Some(suffix) <- overrideSpec.additionalSuffix) {
        spec.name = "${spec.name}${suffix}"
    }
}

// regexReplaceAll：正则替换全部匹配，replacement 支持 $0..$9 组引用。
// pattern 非法 throw。
public func regexReplaceAll(pattern: String, name: String, target: String): String {
    var re: NfaRegex
    try {
        re = NfaRegex(pattern)
    } catch (e: Exception) {
        throw IllegalArgumentException("proxy name replace error: ${e.message}")
    }
    let matches = re.findAll(name, group: true)
    if (matches.size == 0) {
        return name
    }
    let nameArr = name.toArray()
    let sb = StringBuilder()
    var last: Int64 = 0
    for (md in matches) {
        let pos = md.matchPosition(0)
        sb.append(String.fromUtf8(nameArr[last..pos.start]))
        sb.append(expandGroups(md, target))
        last = pos.end
    }
    sb.append(String.fromUtf8(nameArr[last..nameArr.size]))
    return sb.toString()
}

// expandGroups：展开 replacement 中的 $0..$9 组引用（越界组替换为空串）。
private func expandGroups(md: NfaMatchData, target: String): String {
    let arr = target.toArray()
    let sb = StringBuilder()
    var i: Int64 = 0
    var litStart: Int64 = 0
    while (i < arr.size) {
        if (UInt32(arr[i]) == UInt32(r'$') && i + 1 < arr.size && UInt32(arr[i + 1]) >= UInt32(r'0') && UInt32(arr[i + 1]) <= UInt32(r'9')) {
            if (i > litStart) {
                sb.append(String.fromUtf8(arr[litStart..i]))
            }
            let num: Int64 = Int64(UInt32(arr[i + 1]) - UInt32(r'0'))
            if (num <= md.groupCount()) {
                sb.append(md.matchString(num))
            }
            i += 2
            litStart = i
        } else {
            i += 1
        }
    }
    if (litStart < arr.size) {
        sb.append(String.fromUtf8(arr[litStart..arr.size]))
    }
    return sb.toString()
}
