import { common } from '@kit.AbilityKit';
import type {
  PlatformVpnHost,
  PlatformVpnStartReceipt,
  PlatformVpnStatus,
  PlatformVpnStopReceipt
} from '../PlatformRuntime';
import { getVpnControlClient } from '../../vpn/VpnControlClientNative';

/**
 * OHOS PlatformVpnHost wrapper.
 * Full protected launch continues to run through SystemTunConnection +
 * ClashicVpnAbility + VpnPanelController so existing safety checks remain intact.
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
    return {
      accepted: false,
      sessionId: '',
      reason: 'Use VpnPanelController/startWithSavedListenerChoice for OHOS protected VPN launch'
    };
  }

  async stop(): Promise<PlatformVpnStopReceipt> {
    const client = getVpnControlClient(this.context);
    const nextState = await client.stop();
    return {
      requested: true,
      verifiedStopped: nextState === 'idle' || nextState === 'cancelled',
      reason: nextState
    };
  }

  async status(): Promise<PlatformVpnStatus> {
    const client = getVpnControlClient(this.context);
    const currentState = await client.refresh();
    if (currentState === 'reported-active') {
      return { state: 'running', detail: currentState };
    }
    if (currentState === 'starting') {
      return { state: 'starting', detail: currentState };
    }
    if (currentState === 'stopping') {
      return { state: 'stopping', detail: currentState };
    }
    if (currentState === 'idle' || currentState === 'cancelled') {
      return { state: 'stopped', detail: currentState };
    }
    return { state: 'unverified', detail: currentState };
  }
}
