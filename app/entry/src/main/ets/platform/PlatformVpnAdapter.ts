export type VpnTunnelState = 'stopped' | 'starting' | 'running' | 'stopping' | 'unverified';

export interface VpnTunnelAddress {
  address: string;
  prefixLength: number;
}

export interface VpnTunnelRoute {
  destination: string;
  prefixLength: number;
  gateway: string;
}

export interface PlatformVpnConfig {
  sessionName: string;
  mtu: number;
  addresses: VpnTunnelAddress[];
  routes: VpnTunnelRoute[];
  dnsServers: string[];
  disallowedApps: string[];
}

export interface PlatformVpnReceipt {
  accepted: boolean;
  sessionId: string;
  verifiedStopped: boolean;
  detail: string;
}

export interface PlatformVpnAdapter {
  preparePermission(): Promise<boolean>;
  startTunnel(config: PlatformVpnConfig): Promise<PlatformVpnReceipt>;
  stopTunnel(): Promise<PlatformVpnReceipt>;
  queryState(): Promise<VpnTunnelState>;
}
