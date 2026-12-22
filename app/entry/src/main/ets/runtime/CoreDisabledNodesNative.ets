import { util } from '@kit.ArkTS';
import coreInfo from 'libclashic_core_info.so';
import { isValidStopEpoch } from '../vpn/CoreStop';
import { DisabledNodesNative } from './DisabledNodesSync';

/** Explicit native adapter; names stay in memory and are not logged. */
export class CoreDisabledNodesNative implements DisabledNodesNative {
  async replace(epoch: string, names: string[]): Promise<boolean> {
    if (!isValidStopEpoch(epoch) || names.length > 1000) return false;
    const owned: Uint8Array[] = [];
    try {
      const encoder = new util.TextEncoder();
      for (const name of names) {
        const raw = encoder.encodeInto(name);
        const exact = raw.slice(); raw.fill(0);
        if (exact.length === 0 || exact.length > 512) { exact.fill(0); return false; }
        owned.push(exact);
      }
      const buffers: ArrayBuffer[] = owned.map((item: Uint8Array): ArrayBuffer => item.buffer as ArrayBuffer);
      return await coreInfo.setDisabledNodesAtEpochAsync(buffers, epoch) === 1;
    } catch (_) { return false; }
    finally { for (const item of owned) item.fill(0); }
  }
}
