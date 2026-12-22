import coreInfo from 'libclashic_core_info.so';
import { CoreStop } from './CoreStop';
import { CoreLifecycleStop } from './CoreLifecycleStop';

/** Unused integration seam. Importing this module loads Go and requires device QA. */
export function createCheckedCoreStop(epoch: string, timeoutMs: number): CoreStop {
  return new CoreStop(epoch, timeoutMs, (value: string, wait: number): Promise<number> => {
    return coreInfo.stopCheckedAsync(value, wait);
  });
}

/** Unused until an engine and complete socket protection are validated. */
export function createCoreLifecycleStop(timeoutMs: number): CoreLifecycleStop {
  return new CoreLifecycleStop((): Promise<string> => coreInfo.cancelLifecycleAsync(),
    (epoch: string, wait: number): Promise<number> => coreInfo.stopCheckedAsync(epoch, wait), timeoutMs);
}

/** Snapshot only: it may be stale immediately and must not authorize stopping. */
export function getCoreLifecycleEpochSnapshot(): Promise<string> {
  return coreInfo.lifecycleEpochAsync();
}
