export type PlatformId = 'ohos' | 'android' | 'ios' | 'unknown';

export interface PlatformCapabilities {
  vpnExtension: boolean;
  sharedPreferencesGskv: boolean;
  documentPicker: boolean;
  hardwareKeystore: boolean;
  nativeCoreInfo: boolean;
  configInspection: boolean;
}

export interface PlatformHostPaths {
  filesDir: string;
  cacheDir: string;
  configDir: string;
}

export class PlatformNotImplementedError extends Error {
  readonly platform: PlatformId;
  readonly capability: string;
  readonly bridgeMethod: string;

  constructor(platform: PlatformId, capability: string, bridgeMethod: string = '') {
    const suffix = bridgeMethod.length > 0 ? ` (bridge: ${bridgeMethod})` : '';
    super(`Platform '${platform}' has not implemented '${capability}'${suffix}`);
    this.name = 'PlatformNotImplementedError';
    this.platform = platform;
    this.capability = capability;
    this.bridgeMethod = bridgeMethod;
  }
}

export interface PlatformStorageHost {
  openKeyValueStore(name: string, shared: boolean): Promise<PlatformKeyValueHandle>;
}

export interface PlatformKeyValueHandle {
  has(key: string): Promise<boolean>;
  getString(key: string, defaultValue: string): Promise<string>;
  putString(key: string, value: string): Promise<void>;
  remove(key: string): Promise<void>;
  flush(): Promise<void>;
}

export interface PlatformFileReaderHandle {
  read(buffer: Uint8Array): Promise<number>;
  close(): Promise<void>;
}

export interface PlatformFilePickerHost {
  pickAndReadBytes(maxBytes: number): Promise<Uint8Array | undefined>;
  pickAndOpenReader(): Promise<PlatformFileReaderHandle | null>;
}

export interface PlatformVpnHost {
  prepareProtection(): Promise<void>;
  start(configJson: string): Promise<PlatformVpnStartReceipt>;
  stop(): Promise<PlatformVpnStopReceipt>;
  status(): Promise<PlatformVpnStatus>;
}

export interface PlatformVpnStartReceipt {
  accepted: boolean;
  sessionId: string;
  reason: string;
}

export interface PlatformVpnStopReceipt {
  requested: boolean;
  verifiedStopped: boolean;
  reason: string;
}

export type PlatformVpnState = 'stopped' | 'starting' | 'running' | 'stopping' | 'unverified';

export interface PlatformVpnStatus {
  state: PlatformVpnState;
  detail: string;
}

export interface PlatformRuntime {
  readonly id: PlatformId;
  readonly capabilities: PlatformCapabilities;
  readonly storage: PlatformStorageHost;
  readonly filePicker: PlatformFilePickerHost;
  readonly vpn: PlatformVpnHost;
  getHostPaths(): PlatformHostPaths;
}

let activeRuntime: PlatformRuntime | undefined = undefined;

export function registerPlatformRuntime(runtime: PlatformRuntime): void {
  activeRuntime = runtime;
}

export function getPlatformRuntime(): PlatformRuntime {
  if (activeRuntime === undefined) {
    throw new PlatformNotImplementedError('unknown', 'PlatformRuntime.registerPlatformRuntime');
  }
  return activeRuntime;
}

export function hasPlatformRuntime(): boolean {
  return activeRuntime !== undefined;
}

export function resetPlatformRuntimeForTest(): void {
  activeRuntime = undefined;
}
