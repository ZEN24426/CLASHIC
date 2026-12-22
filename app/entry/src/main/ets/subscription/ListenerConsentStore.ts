/** Fixed-format local preference. It contains no profile data or listener values. */
export interface ListenerConsentBackend {
  read(): Promise<string | undefined>;
  write(value: string): Promise<void>;
}

export function parseListenerConsent(value: string): boolean {
  if (value === '{"version":1,"approved":false}') return false;
  if (value === '{"version":1,"approved":true}') return true;
  throw new Error('listener preference unavailable');
}

/** Single UI-process writer. A failed read/write poisons the instance because
 * a rejected write may already have committed. Never infer approval from an
 * unreadable or malformed value. The VPN command must carry a fresh snapshot. */
export class ListenerConsentStore {
  private readonly backend: ListenerConsentBackend;
  private queue: Promise<void> = Promise.resolve();
  private loaded: boolean = false;
  private failed: boolean = false;
  private approved: boolean = false;
  private startLocked: boolean = false;
  private startPending: boolean = false;

  constructor(backend: ListenerConsentBackend) { this.backend = backend; }

  private enqueue<T>(task: () => Promise<T>): Promise<T> {
    const result = this.queue.then(async (): Promise<T> => {
      if (this.failed) throw new Error('listener preference unavailable');
      try { return await task(); }
      catch (_) { this.failed = true; throw new Error('listener preference unavailable'); }
    });
    this.queue = result.then((): void => {}, (): void => {});
    return result;
  }

  private async ensureLoaded(): Promise<void> {
    if (this.loaded) return;
    const raw = await this.backend.read();
    this.approved = raw === undefined ? false : parseListenerConsent(raw);
    this.loaded = true;
  }

  /** Missing preference is explicitly not approved. */
  load(): Promise<boolean> {
    return this.enqueue(async (): Promise<boolean> => { await this.ensureLoaded(); return this.approved; });
  }

  /** The choice remains locked until the VPN controller confirms a stop or
   * establishes that the start did not create a request. */
  get lockedForStart(): boolean { return this.startLocked; }

  startWithSnapshot<T>(dispatch: (approved: boolean) => Promise<T>): Promise<T> {
    if (this.startLocked) return Promise.reject(new Error('listener choice locked'));
    this.startLocked = true;
    this.startPending = true;
    return this.enqueue(async (): Promise<boolean> => {
      await this.ensureLoaded();
      return this.approved;
    }).then(dispatch).finally((): void => { this.startPending = false; });
  }

  /** Called by the VPN panel after the client has settled. */
  releaseStartLock(): boolean {
    if (!this.startLocked || this.startPending) return false;
    this.startLocked = false;
    return true;
  }

  setApproved(value: boolean): Promise<boolean> {
    if (this.startLocked) return Promise.reject(new Error('listener choice locked'));
    return this.enqueue(async (): Promise<boolean> => {
      if (typeof value !== 'boolean') throw new Error('listener preference unavailable');
      await this.ensureLoaded();
      const encoded = value ? '{"version":1,"approved":true}' : '{"version":1,"approved":false}';
      await this.backend.write(encoded);
      if (await this.backend.read() !== encoded) throw new Error('listener preference unavailable');
      this.approved = value;
      return value;
    });
  }
}
