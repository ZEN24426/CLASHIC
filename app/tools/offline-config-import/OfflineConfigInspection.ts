/**
 * Host-tested orchestration seam. This is not wired into the application.
 * Adapters must perform no network activity, persistence, or sensitive logging.
 * An accepted structure result is not a usable configuration or permission to
 * create a VPN. The consumer receives no config bytes or selected URI.
 */
export interface OfflineReader {
  /** Reads at most buffer.length bytes, returns zero at EOF. */
  read(buffer: Uint8Array): Promise<number>;
  close(): Promise<void>;
}

export interface OfflineAdapters {
  /** User-selected document only. Never put its URI in an error or log. */
  open(): Promise<OfflineReader>;
  /** Trusted offline checker. Must not retain or mutate the borrowed bytes. */
  check(bytes: Uint8Array): Promise<boolean>;
}

export type InspectionResult = 'structure-only' | 'rejected' | 'cancelled' | 'busy';
const MAX_BYTES = 256 * 1024;
const CHUNK_BYTES = 16 * 1024;
const MAX_READS = 1024;

export class OfflineConfigInspection {
  #busy = false;
  #cancelled = false;

  /** Invalidates the pending result; it does not abort an OS read or checker. */
  cancel(): void { if (this.#busy) this.#cancelled = true; }

  async inspect(adapters: OfflineAdapters): Promise<InspectionResult> {
    if (this.#busy) return 'busy';
    this.#busy = true;
    this.#cancelled = false;
    let reader: OfflineReader | undefined;
    let accumulated: Uint8Array | undefined;
    let chunk: Uint8Array | undefined;
    let exact: Uint8Array | undefined;
    let result: InspectionResult = 'rejected';
    try {
      reader = await adapters.open();
      if (this.#cancelled) throw new Error('cancelled');
      accumulated = new Uint8Array(MAX_BYTES);
      chunk = new Uint8Array(CHUNK_BYTES);
      let total = 0;
      let eof = false;
      for (let i = 0; i < MAX_READS; i++) {
        const n = await reader.read(chunk);
        if (this.#cancelled) throw new Error('cancelled');
        if (!Number.isSafeInteger(n) || n < 0 || n > chunk.length) throw new Error('read failed');
        if (n === 0) { eof = true; break; }
        if (total + n > MAX_BYTES) throw new Error('too large');
        accumulated.set(chunk.subarray(0, n), total);
        total += n;
        chunk.fill(0);
      }
      if (!eof || total === 0) throw new Error('incomplete');
      exact = accumulated.slice(0, total);
      accumulated.fill(0);
      const accepted = await adapters.check(exact);
      result = accepted === true ? 'structure-only' : 'rejected';
    } catch (_) {
      result = 'rejected';
    } finally {
      if (exact !== undefined) exact.fill(0);
      if (chunk !== undefined) chunk.fill(0);
      if (accumulated !== undefined) accumulated.fill(0);
      if (reader !== undefined) {
        try { await reader.close(); } catch (_) { result = 'rejected'; }
      }
      if (this.#cancelled) result = 'cancelled';
      this.#busy = false;
    }
    return result;
  }
}
