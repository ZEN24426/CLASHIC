import { common } from '@kit.AbilityKit';
import { RegionId } from '../subscription/RegionGroups';
import { readAuthoritativeRegionPreferences } from '../subscription/RegionPreferences';
import { acknowledgeRegionPreferences, subscribeRegionChanges } from '../subscription/RegionPreferenceSignals';
import { RegionChangeReceiver } from './RegionChangeReceiver';

export interface RegionPolicySession {
  setDisabledRegions(disabled: RegionId[]): Promise<'pending' | 'applied' | 'unavailable'>;
  cancel(): Promise<'cancelled' | 'uncertain'>;
}

/** Attach only to an already active session. To avoid a gap at startup, a
 * future session launcher must subscribe before reading its initial snapshot,
 * buffer notifications through startup, and reconcile again before enabling
 * traffic. Until that launcher exists this adapter is deliberately unused. */
export async function followRegionPreferences(context: common.Context,
  session: RegionPolicySession): Promise<() => void> {
  const receiver = new RegionChangeReceiver({
    readAuthoritative: async (): Promise<RegionId[]> => readAuthoritativeRegionPreferences(context),
    apply: async (disabled: RegionId[]): Promise<'pending' | 'applied' | 'unavailable'> => session.setDisabledRegions(disabled),
    acknowledge: async (token: number): Promise<void> => acknowledgeRegionPreferences(context, token),
    requestStop: async (): Promise<void> => {
      if (await session.cancel() !== 'cancelled') throw new Error('region session unavailable');
    }
  });
  const unsubscribe = await subscribeRegionChanges(context, (token: number): void => { receiver.signal(token); });
  return (): void => { receiver.close(); unsubscribe(); };
}
