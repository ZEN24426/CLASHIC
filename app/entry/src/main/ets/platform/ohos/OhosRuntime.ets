import { common } from '@kit.AbilityKit';
import {
  PlatformCapabilities,
  PlatformHostPaths,
  PlatformId,
  PlatformRuntime,
  registerPlatformRuntime
} from '../PlatformRuntime';
import { OhosFilePickerAdapter } from './OhosFilePickerAdapter';
import { OhosStorageAdapter } from './OhosStorageAdapter';
import { OhosVpnAdapter } from './OhosVpnAdapter';

export class OhosPlatformRuntime implements PlatformRuntime {
  readonly id: PlatformId = 'ohos';
  readonly capabilities: PlatformCapabilities = {
    vpnExtension: true,
    sharedPreferencesGskv: true,
    documentPicker: true,
    hardwareKeystore: true,
    nativeCoreInfo: true,
    configInspection: true
  };
  readonly storage: OhosStorageAdapter;
  readonly filePicker: OhosFilePickerAdapter;
  readonly vpn: OhosVpnAdapter;
  private readonly context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.storage = new OhosStorageAdapter(context);
    this.filePicker = new OhosFilePickerAdapter(context);
    this.vpn = new OhosVpnAdapter(context);
  }

  getHostPaths(): PlatformHostPaths {
    const appContext = this.context.getApplicationContext();
    return {
      filesDir: appContext.filesDir,
      cacheDir: appContext.cacheDir,
      configDir: appContext.filesDir
    };
  }
}

export function installOhosPlatformRuntime(context: common.UIAbilityContext): OhosPlatformRuntime {
  const runtime = new OhosPlatformRuntime(context);
  registerPlatformRuntime(runtime);
  return runtime;
}
