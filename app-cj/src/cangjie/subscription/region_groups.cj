package clashic.subscription

/** 离线、基于名字的地区分组（RegionGroups.ts 移植起点）。
 * 本模块不读取配置、不持久化、不控制 VPN；地区名与 ID 可能含敏感信息。
 * TS 的字符串联合地区 ID 在 Cangjie 以 String 别名承载，取值域由
 * regionGroups 表与调用方约束。 */
public type RegionId = String
