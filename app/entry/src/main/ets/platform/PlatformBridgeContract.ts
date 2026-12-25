import { PlatformNotImplementedError } from './PlatformRuntime.ts';
import type { PlatformId } from './PlatformRuntime.ts';

/**
 * ArkUI-X Platform Bridge protocol definition for CLASHIC.
 *
 * Host mapping:
 * - OHOS:    Direct ArkTS @kit.* and NAPI calls (libclashic_core_info.so / libclashic_config_inspection.so).
 * - Android: StageActivity + ClashicBridgePlugin (Java/Kotlin) + ClashicVpnService (VpnService)
 *            + JNI wrapper around libclashic_core.so (once cross-compiled for arm64-v8a).
 * - iOS:     Future StageViewController + NEPacketTunnelProvider.
 *
 * Contract rule: unimplemented methods MUST fail explicitly with PlatformNotImplementedError;
 * bridges MUST NEVER return fake success or hardcoded VPN state.
 */
export const CLASHIC_BRIDGE_CHANNEL: string = 'clashic.platform.bridge.v1';

export type BridgeMethod =
  | 'host.getPaths'
  | 'vpn.prepare'
  | 'vpn.start'
  | 'vpn.stop'
  | 'vpn.status'
  | 'vpn.protectFd'
  | 'storage.open'
  | 'storage.has'
  | 'storage.getString'
  | 'storage.putString'
  | 'storage.remove'
  | 'storage.flush'
  | 'picker.openDocumentBytes'
  | 'core.getRuntimeVersion'
  | 'core.launch'
  | 'core.attachTunFd'
  | 'core.stop'
  | 'core.health'
  | 'core.inspectConfig';

export interface BridgeRequestEnvelope {
  protocolVersion: 1;
  method: BridgeMethod;
  payloadJson: string;
}

export interface BridgeResponseEnvelope {
  ok: boolean;
  payloadJson: string;
  errorCode: string;
  errorMessage: string;
}

export interface BridgeHostPathsPayload {
  filesDir: string;
  cacheDir: string;
  configDir: string;
}

export interface BridgeVpnStartPayload {
  sessionName: string;
  mtu: number;
  addresses: string[];
  routes: string[];
  dnsServers: string[];
  configPath: string;
}

export interface BridgeCoreLaunchPayload {
  homeDir: string;
  configBytesBase64: string;
  embedMode: boolean;
}

export function createBridgeRequest(method: BridgeMethod, payloadJson: string): BridgeRequestEnvelope {
  const envelope: BridgeRequestEnvelope = {
    protocolVersion: 1,
    method: method,
    payloadJson: payloadJson
  };
  return envelope;
}

export function createBridgeNotImplementedError(
  platform: PlatformId,
  method: BridgeMethod
): PlatformNotImplementedError {
  return new PlatformNotImplementedError(platform, `bridge:${method}`, `${CLASHIC_BRIDGE_CHANNEL}/${method}`);
}
