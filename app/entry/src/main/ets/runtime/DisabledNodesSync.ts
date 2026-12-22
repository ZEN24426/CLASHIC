import { isValidStopEpoch } from '../vpn/CoreStop.ts';

export interface DisabledNodesNative {
  /** Rejects or returns false when the exact candidate/epoch is unavailable. */
  replace(epoch: string, names: string[]): Promise<boolean>;
}

/** Maintains the whole disabled-node union and serializes updates. This does
 * not persist settings, select nodes, or authorize the VPN. A false result
 * never claims whether a dispatched native operation applied. */
export class DisabledNodesSync {
  private desired: string[] = [];
  private revision: number = 0;
  private applied: number = -1;
  private epoch: string | undefined;
  private worker: Promise<boolean> | undefined;
  private closed: boolean = false;
  private native: DisabledNodesNative;
  constructor(native: DisabledNodesNative) { this.native = native; }

  setDesired(names: string[]): boolean {
    if (this.closed || !Array.isArray(names) || names.length > 1000 ||
      names.some((n: string): boolean => typeof n !== 'string' || n.length === 0 || n.length > 512) ||
      new Set<string>(names).size !== names.length || this.revision >= Number.MAX_SAFE_INTEGER) return false;
    this.desired = names.slice(); this.revision++;
    return true;
  }

  isBound(): boolean { return !this.closed && this.epoch !== undefined; }

  bind(epoch: string): Promise<boolean> {
    if (this.closed || this.epoch !== undefined || !isValidStopEpoch(epoch)) return Promise.resolve(false);
    this.epoch = epoch;
    return this.flush();
  }

  flush(): Promise<boolean> {
    if (this.closed || this.epoch === undefined) return Promise.resolve(false);
    if (this.worker !== undefined) {
      const pending = this.worker;
      return pending.then((ok: boolean): Promise<boolean> | boolean => {
        if (!ok || this.closed) return false;
        if (this.applied === this.revision) return true;
        if (this.worker === pending) this.worker = undefined;
        return this.flush();
      });
    }
    const work = Promise.resolve().then(async (): Promise<boolean> => {
      while (!this.closed && this.epoch !== undefined && this.applied !== this.revision) {
        const revision = this.revision;
        const snapshot = this.desired.slice();
        let ok = false;
        try { ok = await this.native.replace(this.epoch, snapshot); } catch (_) { ok = false; }
        if (!ok || this.closed) return false;
        this.applied = revision;
      }
      return !this.closed && this.applied === this.revision;
    });
    this.worker = work;
    void work.then((): void => { if (this.worker === work) this.worker = undefined; },
      (): void => { if (this.worker === work) this.worker = undefined; });
    return work;
  }

  close(): void { this.closed = true; this.desired = []; this.epoch = undefined; }
}



