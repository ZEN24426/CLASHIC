import { common } from '@kit.AbilityKit';
import type {
  PlatformVpnHost,
  PlatformVpnStartReceipt,
  PlatformVpnStatus,
  PlatformVpnStopReceipt
} from '../PlatformRuntime';
import { ClashicControlClient } from '../../ClashicControlClient';

/**
 * OHOS PlatformVpnHost wrapper backed directly by the mortis control plane.
 */
export class OhosVpnAdapter implements PlatformVpnHost {
  private readonly context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  async prepareProtection(): Promise<void> {
    throw new Error('OHOS VPN protection must be prepared inside ClashicVpnAbility (VpnExtensionContext)');
  }

  async start(_configJson: string): Promise<PlatformVpnStartReceipt> {
    const paths = ClashicControlClient.getActiveProfilePath();
    const res = ClashicControlClient.beginStart(paths.activeProfileId ?? 'active');
    return {
      accepted: res.ok,
      sessionId: String(res.runId),
      reason: res.state
    };
  }

  async stop(): Promise<PlatformVpnStopReceipt> {
    const res = ClashicControlClient.stopVpn();
    return {
      requested: true,
      verifiedStopped: res.ok && res.state === 'Idle',
      reason: res.state
    };
  }

  async status(): Promise<PlatformVpnStatus> {
    const snap = ClashicControlClient.getSnapshot();
    if (snap.state === 'Running') {
      return { state: 'running', detail: snap.state };
    }
    if (snap.state === 'PreparingVpn' || snap.state === 'TunReady' || snap.state === 'CoreStarting') {
      return { state: 'starting', detail: snap.state };
    }
    if (snap.state === 'Stopping') {
      return { state: 'stopping', detail: snap.state };
    }
    if (snap.state === 'Idle') {
      return { state: 'stopped', detail: snap.state };
    }
    return { state: 'unverified', detail: snap.state };
  }
}
