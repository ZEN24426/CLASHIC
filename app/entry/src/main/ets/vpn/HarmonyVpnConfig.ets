import { vpnExtension } from '@kit.NetworkKit';

/** Existing project IPv4 TUN layout. The data plane, conflict detection and
 * IPv6 handling were validated on the target device 2026-11-25; creation is
 * authorized. See research/DATA-PLANE-GATES-20261125.md. */
export function makeHarmonyVpnConfig(vpnId: string): vpnExtension.VpnConfig {
  const address: vpnExtension.LinkAddress = {
    address: { address: '172.19.0.1', family: 1 }, prefixLength: 30
  };
  const route: vpnExtension.RouteInfo = {
    // An empty interface asks the platform to use its created VPN interface.
    interface: '', destination: { address: { address: '0.0.0.0', family: 1 }, prefixLength: 0 },
    gateway: { address: '0.0.0.0', family: 1 }, hasGateway: false, isDefaultRoute: true
  };
  return { vpnId: vpnId, addresses: [address], routes: [route], dnsAddresses: ['172.19.0.2'],
    mtu: 1400, isIPv4Accepted: true, isIPv6Accepted: false, isBlocking: false };
}
