package mortis_ctl.config

// 对照 mihomo config/config.go 的结果结构（General/Inbound/.../Config）与全部
// parse* 子解析器。差异说明：
// 1. Go 的 struct 内嵌（General 内嵌 Inbound）在 Cangjie 用显式字段 Inbound 承载，
//    访问路径为 general.Inbound.Tun（上游 general.Tun）。
// 2. parseProxies 已回补（二十一批，adapter/provider/outboundgroup 组件就绪）；
//    parseListeners 仍依赖 listener 组件（未移植 [-]），直接抛异常。
// 3. temporaryUpdateGeneral 为上游 go:linkname hack，此处直接内联（批 158：
//    仅 geodata 7 全局，parse 结束后回滚；UA/ETag 临时项仍未复刻）。
// 4. dns.ParseNameServer wireguard init hook 跳过（wireguard 未移植）。
// 5. 各子解析器失败抛 IllegalArgumentException；顶层 Parse/ParseRawConfig 捕获
//    转为 (Option<Config>, Option<Exception>)。
// 6. AuthUser 内聚于本包（上游 component/auth 未移植，仅 hub 需要）。

import std.collection.{ArrayList, HashMap, HashSet}
import std.sort.sort
import std.time.DateTime

import mutsumi_outbound.adapter.{NewProxy, ParseProxy, ProxyOption}
import mutsumi_outbound.adapter.outbound
import mutsumi_outbound.adapter.outboundgroup
import mutsumi_outbound.adapter.provider
import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.orderedmap.OrderedMap
import mutsumi_base.common.url
import mutsumi_base.common.utils
import mutsumi_core.component.cidr
import mutsumi_core.component.fakeip
import mutsumi_core.component.geodata
import mutsumi_core.component.process
import mutsumi_core.component.resolver
import mutsumi_core.component.sniffer
import mutsumi_core.component.trie
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P
import mutsumi_contract.constant.sniffer as snifferTypes
import mutsumi_core.dns
import mutsumi_inbound.listener.config as LC
import mutsumi_inbound.listener.inbound as IN
import mutsumi_log.log
import raana_clash
import mutsumi_core.rules as R
import mutsumi_core.rules.common as RC
import mutsumi_core.rules.provider as RP
import mutsumi_core.rules.wrapper as RW

// === AuthUser（上游 component/auth/auth.go）===

// AuthUser 内聚于 config 包：MiaoMeng 未建 auth 包（listener/reality 等未移植 [-]）。

public func parseGeneral(cfg: raana_clash.ClashConfigIR): General { // public：供 verify 向量测试
    if (cfg.GlobalClientFingerprint != "") {
        log.Errorln("The `global-client-fingerprint` configuration is removed, " +
            "please set `client-fingerprint` directly on the proxy instead")
    }
    let general = General()
    let inbound = general.Inbound
    inbound.Port = cfg.Port
    inbound.SocksPort = cfg.SocksPort
    inbound.RedirPort = cfg.RedirPort
    inbound.TProxyPort = cfg.TProxyPort
    inbound.MixedPort = cfg.MixedPort
    inbound.ShadowSocksConfig = cfg.ShadowSocksConfig
    inbound.VmessConfig = cfg.VmessConfig
    inbound.AllowLan = cfg.AllowLan
    inbound.SkipAuthPrefixes = cfg.SkipAuthPrefixes
    inbound.LanAllowedIPs = cfg.LanAllowedIPs
    inbound.LanDisAllowedIPs = cfg.LanDisAllowedIPs
    inbound.BindAddress = cfg.BindAddress
    inbound.InboundTfo = cfg.InboundTfo
    inbound.InboundMPTCP = cfg.InboundMPTCP
    general.UnifiedDelay = cfg.UnifiedDelay
    general.Mode = constant.ParseTunnelMode(cfg.Mode)
    general.LogLevel = log.ParseLogLevel(cfg.LogLevel)
    general.IPv6 = cfg.IPv6
    general.Interface = cfg.Interface
    general.RoutingMark = cfg.RoutingMark
    general.GeoXUrl.GeoIp = cfg.GeoXUrl.GeoIp
    general.GeoXUrl.Mmdb = cfg.GeoXUrl.Mmdb
    general.GeoXUrl.ASN = cfg.GeoXUrl.ASN
    general.GeoXUrl.GeoSite = cfg.GeoXUrl.GeoSite
    general.GeoAutoUpdate = cfg.GeoAutoUpdate
    general.GeoUpdateInterval = cfg.GeoUpdateInterval
    general.GeodataMode = cfg.GeodataMode
    general.GeodataLoader = cfg.GeodataLoader
    general.GeositeMatcher = cfg.GeositeMatcher
    general.TCPConcurrent = cfg.TCPConcurrent
    general.FindProcessMode = process.ParseFindProcessMode(cfg.FindProcessMode)
    general.GlobalUA = cfg.GlobalUA
    general.ETagSupport = cfg.ETagSupport
    general.KeepAliveIdle = cfg.KeepAliveIdle
    general.KeepAliveInterval = cfg.KeepAliveInterval
    general.DisableKeepAlive = cfg.DisableKeepAlive
    return general
}

// pathIsLocal 近似 Go filepath.IsLocal：非绝对路径且不含 ".." 元素。
func pathIsLocal(p: String): Bool {
    if (p == "" || p.startsWith("/")) {
        return false
    }
    for (seg in p.split("/")) {
        if (seg == "..") {
            return false
        }
    }
    return true
}

func parseController(cfg: raana_clash.ClashConfigIR): Controller {
    let uiPath = cfg.ExternalUI
    if (uiPath != "" && !constant.Path.IsSafePath(uiPath)) {
        throw constant.Path.ErrNotSafePath(uiPath)
    }
    let uiName = cfg.ExternalUIName
    if (uiName != "" && !pathIsLocal(uiName)) {
        throw IllegalArgumentException("external UI name is not local: ${uiName}")
    }
    let c = Controller()
    c.ExternalController = cfg.ExternalController
    c.ExternalUI = cfg.ExternalUI
    c.ExternalUIURL = cfg.ExternalUIURL
    c.ExternalUIName = cfg.ExternalUIName
    c.Secret = cfg.Secret
    c.ExternalControllerRoutingMark = cfg.ExternalControllerRoutingMark
    c.ExternalControllerPipe = cfg.ExternalControllerPipe
    c.ExternalControllerUnix = cfg.ExternalControllerUnix
    c.ExternalControllerTLS = cfg.ExternalControllerTLS
    c.ExternalDohServer = cfg.ExternalDohServer
    c.Cors.AllowOrigins = cfg.ExternalControllerCors.AllowOrigins.toArray()
    c.Cors.AllowPrivateNetwork = cfg.ExternalControllerCors.AllowPrivateNetwork
    return c
}

func parseExperimental(cfg: raana_clash.ClashConfigIR): Experimental {
    let e = Experimental()
    e.QUICGoDisableGSO = cfg.Experimental.QUICGoDisableGSO
    e.QUICGoDisableECN = cfg.Experimental.QUICGoDisableECN
    e.IP4PEnable = cfg.Experimental.IP4PEnable
    return e
}

func parseIPTables(cfg: raana_clash.ClashConfigIR): IPTables {
    let i = IPTables()
    i.Enable = cfg.IPTables.Enable
    i.InboundInterface = cfg.IPTables.InboundInterface
    i.Bypass = cfg.IPTables.Bypass.toArray()
    i.DnsRedirect = cfg.IPTables.DnsRedirect
    return i
}

func parseNTP(cfg: raana_clash.ClashConfigIR): NTP {
    let n = NTP()
    n.Enable = cfg.NTP.Enable
    n.Server = cfg.NTP.Server
    n.Port = cfg.NTP.Port
    n.Interval = cfg.NTP.Interval
    n.DialerProxy = cfg.NTP.DialerProxy
    n.WriteToSystem = cfg.NTP.WriteToSystem
    return n
}

func parseProfile(cfg: raana_clash.ClashConfigIR): Profile {
    let p = Profile()
    p.StoreSelected = cfg.Profile.StoreSelected
    p.StoreFakeIP = cfg.Profile.StoreFakeIP
    return p
}

func parseTLS(cfg: raana_clash.ClashConfigIR): TLS {
    let t = TLS()
    t.Certificate = cfg.TLS.Certificate
    t.PrivateKey = cfg.TLS.PrivateKey
    t.ClientAuthType = cfg.TLS.ClientAuthType
    t.ClientAuthCert = cfg.TLS.ClientAuthCert
    t.EchKey = cfg.TLS.EchKey
    t.CustomTrustCert = cfg.TLS.CustomTrustCert.toArray()
    return t
}

// parseProxies：解析代理/分组/provider（对照 Go parseProxies）。
// 差异：T.Tunnel 全局未注入（tunnel 执行器未移植 [-]）：
// ParseProxy 不带 WithTunnelForAPI、ParseProxyProvider 传 None；
// 其余流程（六内置代理、dagSort、provider 解析、分组解析、ReservedName
// compatible provider、GLOBAL selector、validateDialerProxies）逐行对齐。
