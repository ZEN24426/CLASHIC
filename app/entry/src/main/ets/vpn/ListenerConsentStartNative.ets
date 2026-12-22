import { common } from '@kit.AbilityKit';
import { getListenerConsentStore } from '../subscription/ListenerConsentPreferences';
import { VpnControlClientState } from './VpnControlClient';
import { getVpnControlClient } from './VpnControlClientNative';
import { startWithListenerChoice } from './ListenerConsentStart';

/** UI action wrapper for saved listener consent. The VPN controller's liveness
 * gate opened 2026-11-24; cross-process restart and stop reconciliation are
 * verified. See research/VPN-CONTROL-LIVENESS-20261124.md. */
export async function startWithSavedListenerChoice(context: common.UIAbilityContext,
  groupIndex: number, timeoutMs: number, isCurrent?: () => boolean): Promise<VpnControlClientState> {
  return await startWithListenerChoice(await getListenerConsentStore(context), getVpnControlClient(context), groupIndex, timeoutMs, isCurrent);
}
