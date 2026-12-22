import coreInfo from 'libclashic_core_info.so';
import { VpnSession, VpnSystem } from '../vpn/VpnSession';
import { RestrictedBundlePacketBindings, RestrictedBundlePacketEngine } from '../vpn/RestrictedBundlePacketEngine';
import { RestrictedStartWorkflow } from './RestrictedStartWorkflow';
import { CoreBundleNative, CoreProtectedRuleFetcher } from './RestrictedStartAdapters';
import { CoreHealthNative } from './CoreHealthNative';
import { CoreDisabledNodesNative } from './CoreDisabledNodesNative';
import { DisabledNodesSync } from './DisabledNodesSync';
import { RestrictedSessionCoordinator, SessionReadiness } from './RestrictedSessionCoordinator';
import { SessionLocalGeo } from './SessionLocalGeo';

/** The extension can construct this only after its separate loading gates.
 * Readiness gates opened 2026-11-25 with device evidence recorded in
 * research/DATA-PLANE-GATES-20261125.md: HUKS storage persistence plus
 * cross-process listener storage, synthetic restricted publication on device
 * (pub=1, which runs resolver claim, DNS prepare, fake session and policy
 * publication inside publishFakeAtEpoch), the protectProcessNet contrast, the
 * hooked Go dial with physical-network bind (core=1|pub=1|go=0), and TUN
 * create/fd/destroy with a data-plane round trip. The kernel admit/seal atomic
 * checks behind these gates remain in force; `trace` only emits fixed step
 * codes (hilog tag ClashicStart) and never configuration content. */
export function createRestrictedSessionCoordinator(system: VpnSystem, listenerConsent: boolean = false, geo?: SessionLocalGeo,
  trace?: (step: number) => void): RestrictedSessionCoordinator {
  const native = new CoreBundleNative(listenerConsent, trace);
  const fetcher = new CoreProtectedRuleFetcher(geo, trace);
  const bindings: RestrictedBundlePacketBindings = {
    assertReady: (): void => { trace?.(34); },
    lifecycleEpoch: async (): Promise<string> => {
      const value: string = await coreInfo.lifecycleEpochAsync();
      trace?.(35);
      return value;
    },
    startRestrictedTun: async (fd: number, epoch: string): Promise<number> => {
      trace?.(31);
      const value: number = await coreInfo.startRestrictedTunAtEpochAsync(fd, epoch);
      trace?.(value === 1 ? 32 : 33);
      return value;
    },
    cancelLifecycle: (): Promise<string> => coreInfo.cancelLifecycleAsync(),
    stopChecked: async (epoch: string, timeout: number): Promise<number> => {
      try {
        const status: number = await coreInfo.stopCheckedAsync(epoch, timeout);
        trace?.(Number.isSafeInteger(status) && status >= 0 && status <= 6 ? 500 + status : 507);
        return status;
      } catch (_) {
        trace?.(508);
        throw new Error('checked core stop failed');
      }
    }
  };
  const engine = new RestrictedBundlePacketEngine(bindings, 5000, trace);
  const session = new VpnSession(system, engine);
  const ready: SessionReadiness = {
    assertPreparationAllowed: (): void => { trace?.(20); },
    assertSessionAllowed: (): void => { trace?.(26); }
  };
  return new RestrictedSessionCoordinator(new RestrictedStartWorkflow(fetcher, native, trace), native,
    new CoreHealthNative(trace), session, engine, ready, new DisabledNodesSync(new CoreDisabledNodesNative()), trace);
}
