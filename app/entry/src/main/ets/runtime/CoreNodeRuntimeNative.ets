import { util } from '@kit.ArkTS';
import coreInfo from 'libclashic_core_info.so';
import { isValidStopEpoch } from '../vpn/CoreStop';
import { NODE_BATCH_PROBE_TIMEOUT_MS, NODE_PROBE, NODE_PROBE_ALL, NODE_SELECT, NODE_SNAPSHOT } from '../vpn/NodeRuntimeProtocol';

const MAX_NAME_BYTES: number = 512;
const MAX_RESULT_BYTES: number = 1024 * 1024;
const MAX_PROBE_TIMEOUT_MS: number = 30000;

/** Extension-only adapter. Load it through the protected session factory. */
export class CoreNodeRuntimeNative {
  static async call(epoch: string, operation: number, node: string, timeoutMs: number): Promise<ArrayBuffer | undefined> {
    const probing = operation === NODE_PROBE || operation === NODE_PROBE_ALL;
    const needsName = operation === NODE_PROBE || operation === NODE_SELECT;
    const limit = operation === NODE_PROBE_ALL ? NODE_BATCH_PROBE_TIMEOUT_MS : MAX_PROBE_TIMEOUT_MS;
    if (!isValidStopEpoch(epoch) || !Number.isSafeInteger(operation) ||
      operation < NODE_SNAPSHOT || operation > NODE_PROBE_ALL ||
      !Number.isSafeInteger(timeoutMs) || timeoutMs < 0 || timeoutMs > limit ||
      probing !== (timeoutMs !== 0) || needsName !== (node.length !== 0) ||
      node.length > MAX_NAME_BYTES || node.includes('\u0000')) {
      return undefined;
    }
    let encoded: Uint8Array | undefined;
    let bytes: Uint8Array | undefined;
    try {
      // ArkTS returns undefined when encoding the empty string.
      encoded = needsName ? new util.TextEncoder().encodeInto(node) : new Uint8Array(0);
      if (encoded.byteLength > MAX_NAME_BYTES) return undefined;
      bytes = encoded.slice();
      const result = await coreInfo.nodeRuntimeAtEpochAsync(epoch, operation, bytes.buffer as ArrayBuffer, timeoutMs);
      if (result.byteLength > 0 && result.byteLength <= MAX_RESULT_BYTES) return result;
      new Uint8Array(result).fill(0);
      return undefined;
    } catch (_) {
      return undefined;
    } finally {
      encoded?.fill(0);
      bytes?.fill(0);
    }
  }
}
