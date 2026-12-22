import { common } from '@kit.AbilityKit';
import { commonEventManager } from '@kit.BasicServicesKit';

function bundle(context: common.Context): string {
  const name = context.getApplicationContext().applicationInfo.name;
  if (!name || name.length > 255) throw new Error('region notification unavailable');
  return name;
}

function emit(context: common.Context, suffix: string, token: number): Promise<void> {
  if (!Number.isInteger(token) || token < 1 || token > 2147483647) return Promise.reject(new Error('region notification unavailable'));
  return new Promise<void>((resolve: () => void, reject: (error: Error) => void): void => {
    try {
      const name = bundle(context);
      commonEventManager.publish(name + suffix, { bundleName: name, code: token }, (error): void => {
        if (error) reject(new Error('region notification unavailable')); else resolve();
      });
    } catch (_) { reject(new Error('region notification unavailable')); }
  });
}

/** Contains only a correlation token; state is read from private GSKV. */
export function notifyRegionPreferences(context: common.Context, token: number): Promise<void> {
  return emit(context, '.REGION_CHANGED_V1', token);
}

export function acknowledgeRegionPreferences(context: common.Context, token: number): Promise<void> {
  return emit(context, '.REGION_APPLIED_V1', token);
}

async function subscribe(context: common.Context, suffix: string, onToken: (token: number) => void): Promise<() => void> {
  const name = bundle(context);
  const event = name + suffix;
  const subscriber = await commonEventManager.createSubscriber({ events: [event], publisherBundleName: name });
  try {
    await commonEventManager.subscribeToEvent(subscriber, (data: commonEventManager.CommonEventData): void => {
      // Publisher filter is enforced by the platform; parameters are ignored.
      const code = data.code;
      if (data.event === event && code !== undefined && Number.isInteger(code) && code >= 1 && code <= 2147483647) onToken(code);
    });
  } catch (_) { commonEventManager.unsubscribe(subscriber); throw new Error('region notification unavailable'); }
  return (): void => { commonEventManager.unsubscribe(subscriber); };
}

export function subscribeRegionChanges(context: common.Context, onToken: (token: number) => void): Promise<() => void> {
  return subscribe(context, '.REGION_CHANGED_V1', onToken);
}

export function subscribeRegionAcks(context: common.Context, onToken: (token: number) => void): Promise<() => void> {
  return subscribe(context, '.REGION_APPLIED_V1', onToken);
}
