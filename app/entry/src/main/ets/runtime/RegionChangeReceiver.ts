import type { RegionId } from '../subscription/RegionGroups.ts';

export interface RegionChangeActions {
  /** Read the application's shared GSKV value, never the event payload. */
  readAuthoritative(): Promise<RegionId[]>;
  /** Apply to the current profile-bound session; pending is not an ack. */
  apply(disabled: RegionId[]): Promise<'pending' | 'applied' | 'unavailable'>;
  acknowledge(token: number): Promise<void>;
  requestStop(): Promise<void>;
}

/** A bounded single-flight notification receiver. A notification is only a
 * wake-up and correlation token; it never contains the desired policy. The
 * platform adapter must authenticate/filter its publisher before invoking it. */
export class RegionChangeReceiver {
  private actions: RegionChangeActions;
  private queued: number | undefined;
  private worker: Promise<boolean> | undefined;
  private closed: boolean = false;
  constructor(actions: RegionChangeActions) { this.actions = actions; }

  signal(token: number): boolean {
    if (this.closed || !Number.isInteger(token) || token < 1 || token > 2147483647) return false;
    this.queued = token;
    this.startWorker();
    return true;
  }

  private startWorker(): void {
    if (this.worker !== undefined || this.closed || this.queued === undefined) return;
    const work = Promise.resolve().then((): Promise<boolean> => this.run());
    this.worker = work;
    void work.then((ok: boolean): void => {
      if (this.worker !== work) return;
      this.worker = undefined;
      if (ok) this.startWorker();
    }, (): void => { if (this.worker === work) this.worker = undefined; });
  }

  async waitIdle(): Promise<boolean> {
    while (this.worker !== undefined) {
      if (!await this.worker) return false;
    }
    return !this.closed;
  }

  private async run(): Promise<boolean> {
    try {
      while (!this.closed && this.queued !== undefined) {
        const token = this.queued;
        this.queued = undefined;
        const disabled = await this.actions.readAuthoritative();
        if (this.closed) return false;
        const result = await this.actions.apply(disabled);
        if (this.closed) return false;
        if (result !== 'applied') throw new Error('unavailable');
        // A newer notification may correspond to a newer saved selection.
        // Do not acknowledge the older token until the newer state is read.
        if (this.queued === undefined) await this.actions.acknowledge(token);
      }
      return !this.closed;
    } catch (_) {
      this.closed = true; this.queued = undefined;
      try { await this.actions.requestStop(); } catch (_) { /* stop is unverified */ }
      return false;
    }
  }

  close(): void { this.closed = true; this.queued = undefined; }
}
