/** `health` is the core's health group index: -1 when the document has no
 * controlled group, otherwise a UTF-8-byte-ordered index in 0..255. It is only
 * present on results produced by the current core. */
export interface InspectionResult { code: number; counts: number[]; health?: number; names?: string[]; profileKey?: string; }
export interface InspectionReader {
  read(buffer: Uint8Array): Promise<number>;
  close(): Promise<void>;
}
export interface InspectionAdapters {
  open(): Promise<InspectionReader | null>;
  check(bytes: Uint8Array): Promise<InspectionResult>;
}
export interface InspectionOutcome {
  status: 'checked' | 'cancelled' | 'rejected' | 'busy' | 'too-large' | 'empty' | 'close-failed';
  value?: InspectionResult;
}

/** Bounded, single-flight in-memory inspection. Cancellation invalidates a
 * late result; it cannot abort an OS read, native check or close in progress. */
export class ConfigInspectionWorkflow {
  private busy: boolean = false;
  private generation: number = 0;

  cancel(): void { this.generation++; }

  async inspect(adapters: InspectionAdapters, byteLimit: number = 256 * 1024): Promise<InspectionOutcome> {
    if (this.busy) return { status: 'busy' };
    if (!Number.isSafeInteger(byteLimit) || byteLimit < 1 || byteLimit > 256 * 1024) return { status: 'rejected' };
    this.busy = true;
    const generation = this.generation;
    let reader: InspectionReader | null = null;
    let accumulated: Uint8Array | undefined;
    let chunk: Uint8Array | undefined;
    let exact: Uint8Array | undefined;
    let outcome: InspectionOutcome = { status: 'rejected' };
    try {
      reader = await adapters.open();
      if (this.generation !== generation || reader === null) {
        outcome = { status: 'cancelled' };
      } else {
        accumulated = new Uint8Array(byteLimit);
        chunk = new Uint8Array(16 * 1024);
        let total = 0;
        let eof = false;
        let tooLarge = false;
        for (let i = 0; i < 1024; i++) {
          const n = await reader.read(chunk);
          if (this.generation !== generation) throw new Error('cancelled');
          if (!Number.isSafeInteger(n) || n < 0 || n > chunk.length) {
            throw new Error('invalid read');
          }
          if (total + n > accumulated.length) { tooLarge = true; break; }
          if (n === 0) { eof = true; break; }
          accumulated.set(chunk.subarray(0, n), total);
          total += n;
          chunk.fill(0);
        }
        if (tooLarge) {
          outcome = { status: 'too-large' };
        } else if (eof && total === 0) {
          outcome = { status: 'empty' };
        } else {
          if (!eof) throw new Error('invalid input');
          exact = accumulated.slice(0, total);
          accumulated.fill(0);
          const value = await adapters.check(exact);
          outcome = { status: 'checked', value };
        }
      }
    } catch (_) {
      outcome = { status: 'rejected' };
    } finally {
      if (exact !== undefined) exact.fill(0);
      if (chunk !== undefined) chunk.fill(0);
      if (accumulated !== undefined) accumulated.fill(0);
      if (reader !== null) {
        try { await reader.close(); } catch (_) { outcome = { status: 'close-failed' }; }
      }
      if (this.generation !== generation) outcome = { status: 'cancelled' };
      this.busy = false;
    }
    return outcome;
  }
}
