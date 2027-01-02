package mutsumi_contract.constant

// GeoDB 代际。放在 contract 层：tunnel 的规则匹配热缓存键要带它，但
// component.geodata -> component.resource -> tunnel 已经成环，tunnel 再反向
// import geodata 会把环闭合，故把代号下沉到两侧都能读的这一层。

import std.sync.AtomicInt64

private let geoSiteGen: AtomicInt64 = AtomicInt64(0)
private let geoIPGen: AtomicInt64 = AtomicInt64(0)

public func GeoSiteGeneration(): Int64 {
    return geoSiteGen.load()
}

public func GeoIPGeneration(): Int64 {
    return geoIPGen.load()
}

public func BumpGeoSiteGeneration(): Unit {
    geoSiteGen.fetchAdd(1)
}

public func BumpGeoIPGeneration(): Unit {
    geoIPGen.fetchAdd(1)
}
