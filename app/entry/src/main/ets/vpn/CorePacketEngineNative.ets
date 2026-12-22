import { common } from '@kit.AbilityKit';
import coreInfo from 'libclashic_core_info.so';
import { CorePacketEngine, CorePacketBindings } from './CorePacketEngine';
import { SystemProtection } from './SystemProtection';

/**
 * Integration factory for the full core launch + TUN start path. The restricted
 * session path uses RestrictedBundlePacketEngine directly; this factory remains
 * for the non-restricted launch path. Core loading, initialization and network
 * paths were verified on the target device 2026-11-25.
 * See research/DATA-PLANE-GATES-20261125.md.
 * The native bridge accepts exactly the sandbox path below, not user paths.
 */
export function createCorePacketEngine(context: common.VpnExtensionContext,
  protection: SystemProtection, controllerSecret: string): CorePacketEngine {
  const home: string = `${context.filesDir}/clashic-core`;
  if (home !== '/data/storage/el2/base/haps/entry/files/clashic-core') {
    throw new Error('core data directory is unavailable');
  }
  const bindings: CorePacketBindings = {
    assertReady: (): void => protection.assertCoreStartAllowed(),
    lifecycleEpoch: (): Promise<string> => coreInfo.lifecycleEpochAsync(),
    launch: (epoch: string): Promise<number> => coreInfo.launchAtEpochAsync(home, controllerSecret, epoch),
    startTun: (fd: number, epoch: string): Promise<number> => coreInfo.startTunAtEpochAsync(fd, epoch),
    cancelLifecycle: (): Promise<string> => coreInfo.cancelLifecycleAsync(),
    stopChecked: (epoch: string, timeout: number): Promise<number> => coreInfo.stopCheckedAsync(epoch, timeout)
  };
  return new CorePacketEngine(bindings, 5000);
}
