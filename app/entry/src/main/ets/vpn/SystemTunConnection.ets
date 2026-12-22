import { common } from '@kit.AbilityKit';
import { vpnExtension } from '@kit.NetworkKit';
import { SystemProtection } from './SystemProtection';
import { TunConnection, assertSystemTunStartBlocked } from './TunConnection';
import { OwnedVpnBackend, OwnedVpnConnection } from './OwnedVpnBackend';
import { makeHarmonyVpnConfig } from './HarmonyVpnConfig';
import { assertProcessProtectionSetupBlocked } from './ProcessProtection';

const protectionSetups: WeakMap<object, () => Promise<void>> = new WeakMap<object, () => Promise<void>>();
const traceSetups: WeakMap<object, (step: number) => void> = new WeakMap<object, (step: number) => void>();

/** Real API adapter. Its protection and TUN start gates opened 2026-11-25 after
 * the packet bridge and protected upstream were verified on the target device.
 * See research/DATA-PLANE-GATES-20261125.md. */
export class SystemTunConnection extends TunConnection {
  constructor(context: common.VpnExtensionContext, protection: SystemProtection, trace?: (step: number) => void) {
    // The safety gate opened 2026-11-25; factory execution now proceeds after
    // authorization. See research/DATA-PLANE-GATES-20261125.md.
    const backend = new OwnedVpnBackend<vpnExtension.VpnConfig>(
      (): vpnExtension.VpnConnection => vpnExtension.createVpnConnection(context),
      (vpnId: string): vpnExtension.VpnConfig => makeHarmonyVpnConfig(vpnId),
      (): void => protection.close());
    super((): void => assertSystemTunStartBlocked((): void => protection.assertCoreStartAllowed()), backend);
    if (trace !== undefined) {
      traceSetups.set(this, (step: number): void => {
        try { trace(step); } catch (_) { /* diagnosis only */ }
      });
    }
    protectionSetups.set(this, async (): Promise<void> => {
      assertProcessProtectionSetupBlocked();
      await backend.prepareProtection(async (connection: OwnedVpnConnection<vpnExtension.VpnConfig>): Promise<void> => {
        await protection.establish(connection);
      });
    });
  }

  async create(): Promise<number> {
    const trace = traceSetups.get(this);
    trace?.(60);
    try {
      const fd: number = await super.create();
      trace?.(62);
      return fd;
    } catch (error) {
      trace?.(61);
      // The parent already sanitizes errors. Their identity carries TUN ownership.
      if (error instanceof Error) throw error;
      throw new Error('TUN create failed');
    }
  }

  async prepareProtection(): Promise<void> {
    const setup = protectionSetups.get(this);
    if (setup === undefined) throw new Error('process protection unavailable');
    await setup();
  }
}
