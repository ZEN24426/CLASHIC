import { createBridgeNotImplementedError } from '../PlatformBridgeContract.ts';
import type {
  PlatformCapabilities,
  PlatformFilePickerHost,
  PlatformFileReaderHandle,
  PlatformHostPaths,
  PlatformId,
  PlatformKeyValueHandle,
  PlatformRuntime,
  PlatformStorageHost,
  PlatformVpnHost,
  PlatformVpnStartReceipt,
  PlatformVpnStatus,
  PlatformVpnStopReceipt
} from '../PlatformRuntime.ts';

/**
 * Android host skeleton for ArkUI-X adaptation (Step A).
 *
 * Every method explicitly throws PlatformNotImplementedError with the planned
 * ArkUI-X Platform Bridge method name. No fake success or hardcoded VPN state
 * is permitted in this skeleton.
 */
export class AndroidStorageStub implements PlatformStorageHost {
  async openKeyValueStore(_name: string, _shared: boolean): Promise<PlatformKeyValueHandle> {
    throw createBridgeNotImplementedError('android', 'storage.open');
  }
}

export class AndroidFilePickerStub implements PlatformFilePickerHost {
  async pickAndReadBytes(_maxBytes: number): Promise<Uint8Array | undefined> {
    throw createBridgeNotImplementedError('android', 'picker.openDocumentBytes');
  }

  async pickAndOpenReader(): Promise<PlatformFileReaderHandle | null> {
    throw createBridgeNotImplementedError('android', 'picker.openDocumentBytes');
  }
}

export class AndroidVpnStub implements PlatformVpnHost {
  async prepareProtection(): Promise<void> {
    throw createBridgeNotImplementedError('android', 'vpn.prepare');
  }

  async start(_configJson: string): Promise<PlatformVpnStartReceipt> {
    throw createBridgeNotImplementedError('android', 'vpn.start');
  }

  async stop(): Promise<PlatformVpnStopReceipt> {
    throw createBridgeNotImplementedError('android', 'vpn.stop');
  }

  async status(): Promise<PlatformVpnStatus> {
    throw createBridgeNotImplementedError('android', 'vpn.status');
  }
}

export class AndroidPlatformRuntimeStub implements PlatformRuntime {
  readonly id: PlatformId = 'android';
  readonly capabilities: PlatformCapabilities = {
    vpnExtension: false,
    sharedPreferencesGskv: false,
    documentPicker: false,
    hardwareKeystore: false,
    nativeCoreInfo: false,
    configInspection: false
  };
  readonly storage: PlatformStorageHost = new AndroidStorageStub();
  readonly filePicker: PlatformFilePickerHost = new AndroidFilePickerStub();
  readonly vpn: PlatformVpnHost = new AndroidVpnStub();

  getHostPaths(): PlatformHostPaths {
    throw createBridgeNotImplementedError('android', 'host.getPaths');
  }
}
