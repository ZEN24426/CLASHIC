import { isValidStopEpoch } from '../vpn/CoreStop.ts';

export interface ResourceRequest { name: Uint8Array; location: Uint8Array; behavior: 'domain' | 'ipcidr'; }
export interface GeoRequest { location: Uint8Array; digest: Uint8Array; expectedSize: number; }
export interface ResourcePlan { resources: ResourceRequest[]; geo?: GeoRequest; }
export interface BundleEntry { name: Uint8Array; data: Uint8Array; }
export interface VaultReader { load(): Promise<Uint8Array>; }
export interface ResourcePlanner { plan(doc: Uint8Array, epoch: string): Promise<ResourcePlan>; }
export interface ResourceFetcher {
  fetchResource(request: ResourceRequest, epoch: string): Promise<Uint8Array>;
  fetchGeo(request: GeoRequest, epoch: string): Promise<Uint8Array>;
  cancel(epoch?: string): Promise<void>;
}
export interface BundleNative {
  epoch(): Promise<string>;
  submit(epoch: string, doc: Uint8Array, resources: BundleEntry[], geo?: Uint8Array, digest?: Uint8Array): Promise<boolean>;
  cancel(): Promise<void>;
}
export interface Deadline { arm(onTimeout: () => void, millis: number): () => void; }
export type StartResult = 'submitted' | 'unavailable' | 'cancelled' | 'uncertain' | 'busy';
export interface StartReceipt { status: StartResult; epoch?: string; }
export type ProfileSnapshotObserver = (profile: Uint8Array) => Promise<boolean>;

function validBytes(value: Uint8Array, max: number): boolean {
  return value instanceof Uint8Array && value.length > 0 && value.length <= max &&
    value.byteOffset === 0 && value.byteLength === value.buffer.byteLength;
}
function same(a: Uint8Array, b: Uint8Array): boolean {
  return a.length === b.length && a.every((v: number, i: number): boolean => v === b[i]);
}

/** Private injectable orchestration. Dependencies transfer exclusive ownership
 * of returned buffers; a rejected dependency must clean its own partial work.
 * Cancel is cooperative: an adapter that never settles retains buffers and the
 * single-flight gate. No UI or network access is enabled by this class. */
export class RestrictedStartWorkflow {
  private busy: boolean = false;
  private cancelled: boolean = false;
  private cancelFailed: boolean = false;
  private epochAcquired: boolean = false;
  private activeEpoch: string | undefined;
  private cancelWork: Promise<void> | undefined;
  private fetcher: ResourceFetcher;
  private native: BundleNative;
  private trace?: (step: number) => void;
  constructor(fetcher: ResourceFetcher, native: BundleNative, trace?: (step: number) => void) {
    this.fetcher = fetcher; this.native = native; this.trace = trace;
  }

  cancel(): boolean {
    if (!this.busy) return false;
    if (this.cancelled) return true;
    this.cancelled = true;
    const epoch = this.activeEpoch;
    const fetchCancel = Promise.resolve().then((): Promise<void> => this.fetcher.cancel(epoch)).catch((): void => { this.cancelFailed = true; });
    const nativeCancel = this.epochAcquired ? Promise.resolve().then((): Promise<void> => this.native.cancel()).catch((): void => { this.cancelFailed = true; }) : Promise.resolve();
    this.cancelWork = Promise.all([fetchCancel, nativeCancel]).then((): void => {});
    return true;
  }

  async start(vault: VaultReader, planner: ResourcePlanner, deadline: Deadline): Promise<StartResult> {
    return (await this.startWithReceipt(vault, planner, deadline)).status;
  }

  async startWithReceipt(vault: VaultReader, planner: ResourcePlanner, deadline: Deadline,
    observeProfile?: ProfileSnapshotObserver): Promise<StartReceipt> {
    if (this.busy) return { status: 'busy' };
    this.busy = true; this.cancelled = false; this.cancelFailed = false; this.epochAcquired = false; this.activeEpoch = undefined; this.cancelWork = undefined;
    let disarm: (() => void) | undefined; let doc: Uint8Array | undefined; let plan: ResourcePlan | undefined;
    let geo: Uint8Array | undefined; let geoWork: Promise<Uint8Array | undefined> | undefined; let geoFailed = false;
    let submitted = false; let result: StartResult = 'unavailable';
    let receiptEpoch: string | undefined;
    const entries: BundleEntry[] = [];
    try {
      // The whole-start budget must leave time for the protected native fetch
      // after earlier providers and GEOIP preparation. A 30 s total budget was
      // shorter than one native attempt once startup had already spent 14 s.
      disarm = deadline.arm((): void => { this.cancel(); }, 120000);
      this.trace?.(10);
      const epoch = await this.native.epoch();
      if (!isValidStopEpoch(epoch)) throw new Error('unavailable');
      this.activeEpoch = epoch; this.epochAcquired = true;
      if (this.cancelled) { try { await this.native.cancel(); } catch (_) { this.cancelFailed = true; } throw new Error('cancelled'); }
      this.trace?.(11);
      doc = await vault.load();
      if (this.cancelled || !validBytes(doc, 16 * 1024 * 1024)) throw new Error('unavailable');
      if (observeProfile !== undefined) {
        // The observer borrows its own copy so it cannot mutate the bytes that
        // will be submitted to the core. It must not retain the borrowed copy.
        this.trace?.(12);
        const profileCopy = doc.slice();
        let observed = false;
        try { observed = await observeProfile(profileCopy); }
        finally { profileCopy.fill(0); }
        if (!observed || this.cancelled) throw new Error('unavailable');
      }
      this.trace?.(13);
      plan = await planner.plan(doc, epoch);
      if (this.cancelled || !plan || !Array.isArray(plan.resources) || plan.resources.length > 32) throw new Error('unavailable');
      const owned: ArrayBufferLike[] = [doc.buffer];
      for (let i = 0; i < plan.resources.length; i++) {
        const request = plan.resources[i];
        if (!request || (request.behavior !== 'domain' && request.behavior !== 'ipcidr') || !validBytes(request.name, 512) || !validBytes(request.location, 4096) ||
          owned.includes(request.name.buffer) || owned.includes(request.location.buffer) || request.name.buffer === request.location.buffer) {
          this.trace?.(196); throw new Error('unavailable');
        }
        for (let j = 0; j < i; j++) if (same(request.name, plan.resources[j].name)) { this.trace?.(197); throw new Error('unavailable'); }
        owned.push(request.name.buffer, request.location.buffer);
      }
      if (plan.geo) {
        if (!validBytes(plan.geo.location, 4096) || !validBytes(plan.geo.digest, 32) || plan.geo.digest.length !== 32 ||
          !Number.isSafeInteger(plan.geo.expectedSize) || plan.geo.expectedSize < 1 || plan.geo.expectedSize > 32 * 1024 * 1024 ||
          owned.includes(plan.geo.location.buffer) || owned.includes(plan.geo.digest.buffer) || plan.geo.location.buffer === plan.geo.digest.buffer) {
          this.trace?.(198); throw new Error('unavailable');
        }
        owned.push(plan.geo.location.buffer, plan.geo.digest.buffer);
        // The local reader and protected network bridge are independent. Do
        // not admit any work until we have checked the entire plan.
        const request = plan.geo;
        geoWork = (async (): Promise<Uint8Array | undefined> => {
          try {
            this.trace?.(15);
            const data = await this.fetcher.fetchGeo(request, epoch);
            try { this.trace?.(450); } catch (_) { /* retain ownership of the returned asset */ }
            return data;
          } catch (_) {
            geoFailed = true;
            return undefined;
          }
        })();
      }
      let total = 0;
      this.trace?.(14);
      for (let i: number = 0; i < plan.resources.length; i++) {
        if (this.cancelled || geoFailed) throw new Error('unavailable');
        const request = plan.resources[i];
        // Fixed zero-based provider index for device diagnosis; no name or URL.
        this.trace?.(400 + i);
        const data = await this.fetcher.fetchResource(request, epoch);
        entries.push({ name: request.name, data });
        if (this.cancelled) throw new Error('unavailable');
        if (!validBytes(data, 4 * 1024 * 1024)) { this.trace?.(189); throw new Error('unavailable'); }
        if (owned.includes(data.buffer)) { this.trace?.(190); throw new Error('unavailable'); }
        owned.push(data.buffer); total += data.length;
        if (total > 16 * 1024 * 1024) { this.trace?.(193); throw new Error('unavailable'); }
      }
      if (plan.geo && geoWork !== undefined) {
        geo = await geoWork;
        if (this.cancelled || geo === undefined) throw new Error('unavailable');
        if (!validBytes(geo, 32 * 1024 * 1024) || geo.length !== plan.geo.expectedSize) { this.trace?.(194); throw new Error('unavailable'); }
        if (owned.includes(geo.buffer)) { this.trace?.(195); throw new Error('unavailable'); }
      }
      if (this.cancelled) throw new Error('cancelled');
      submitted = true;
      this.trace?.(16);
      let accepted: boolean = false;
      try {
        accepted = await this.native.submit(epoch, doc, entries, geo, plan.geo?.digest);
      } catch (_) {
        this.trace?.(219);
        throw new Error('unavailable');
      }
      result = this.cancelled ? 'uncertain' : accepted ? 'submitted' : 'unavailable';
      if (result === 'submitted') receiptEpoch = epoch;
    } catch (_) {
      result = this.cancelled ? (submitted ? 'uncertain' : 'cancelled') : (submitted ? 'uncertain' : 'unavailable');
    } finally {
      // A failed provider can still leave a local read in flight. Keep the
      // deadline and ownership until its bytes (or failure) have settled.
      if (geoWork !== undefined && geo === undefined) geo = await geoWork;
      if (disarm) { try { disarm(); } catch (_) {} }
      if (this.cancelWork) await this.cancelWork;
      if (this.cancelled) result = submitted || this.cancelFailed ? 'uncertain' : 'cancelled';
      if (doc instanceof Uint8Array) doc.fill(0);
      for (const entry of entries) { if (entry.name instanceof Uint8Array) entry.name.fill(0); if (entry.data instanceof Uint8Array) entry.data.fill(0); }
      if (plan && Array.isArray(plan.resources)) for (const r of plan.resources) { if (r?.name instanceof Uint8Array) r.name.fill(0); if (r?.location instanceof Uint8Array) r.location.fill(0); }
      if (plan?.geo) { if (plan.geo.location instanceof Uint8Array) plan.geo.location.fill(0); if (plan.geo.digest instanceof Uint8Array) plan.geo.digest.fill(0); }
      if (geo instanceof Uint8Array) geo.fill(0);
      this.busy = false; this.epochAcquired = false; this.activeEpoch = undefined;
    }
    return result === 'submitted' ? { status: result, epoch: receiptEpoch } : { status: result };
  }
}
