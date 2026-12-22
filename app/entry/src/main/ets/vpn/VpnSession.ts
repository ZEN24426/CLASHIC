import { isCreatedTunCleanupRequiredFor, isTunCreateNotDispatchedFor, isValidTunFd } from './TunConnection.ts';

/** Contract for the system connection owned by the VPN session. */
export interface VpnSystem {
  /** True when destroy permanently closes this system adapter. */
  readonly singleUse?: boolean;
  /** A rejection has uncertain ownership unless it carries proof minted by this exact
   * trusted TunConnection instance after create resolved. */
  create(): Promise<number>;
  destroy(): Promise<void>;
  /** Synchronously prevent a pending pre-create step from dispatching. */
  invalidate?(): void;
}

export interface PacketEngine {
  /** Verify readiness and arrange protection of every outbound socket before connect. */
  prepare(): Promise<void>;
  /** fd is borrowed; this interface does not specify ownership or closing it. */
  attach(fd: number): Promise<void>;
  /** Must promptly request cancellation of pending prepare/attach operations. */
  requestCancel(): void;
  /** Must be safe after a partial prepare or attach and on repeated calls. */
  stop(): Promise<void>;
}

export type SessionState = 'idle' | 'starting' | 'active' | 'stopping' | 'cleanup-required' | 'closed';

export class VpnSession {
  #state: SessionState = 'idle';
  #startTask: Promise<void> | null = null;
  #stopTask: Promise<void> | null = null;
  #cancelled = false;
  #engineCleanup = false;
  #vpnCleanup = false;
  #createOutcomeUnknown = false;
  #closed = false;

  #system: VpnSystem;
  #engine: PacketEngine | null;
  #singleUseSystem: boolean;

  constructor(system: VpnSystem, engine: PacketEngine | null) {
    this.#system = system;
    this.#engine = engine;
    this.#singleUseSystem = system.singleUse === true;
    // No Object.freeze(this): this runtime silently drops post-freeze private
    // field writes (device evidence 2026-11-27); the session state must mutate.
  }

  get state(): SessionState { return this.#state; }

  async start(): Promise<void> {
    if (this.#closed || this.#state !== 'idle' || this.#startTask !== null || this.#stopTask !== null) {
      throw new Error('session is not idle');
    }
    if (this.#engine === null) throw new Error('no verified packet engine');
    this.#cancelled = false;
    this.#state = 'starting';
    const engine = this.#engine;
    // Publish the task before calling adapter code, including synchronous hooks.
    const task = Promise.resolve().then(() => this.#startInternal(engine));
    this.#startTask = task;
    try { await task; } finally { this.#startTask = null; }
  }

  async #startInternal(engine: PacketEngine): Promise<void> {
    try {
      this.#checkCancelled();
      this.#engineCleanup = true;
      await engine.prepare();
      this.#checkCancelled();
      this.#createOutcomeUnknown = true;
      let fd: number;
      try {
        fd = await this.#system.create();
      } catch (error) {
        if (isCreatedTunCleanupRequiredFor(error, this.#system)) {
          this.#createOutcomeUnknown = false;
          this.#vpnCleanup = true;
        } else if (isTunCreateNotDispatchedFor(error, this.#system)) {
          this.#createOutcomeUnknown = false;
        }
        throw error;
      }
      this.#createOutcomeUnknown = false;
      this.#vpnCleanup = true;
      if (!isValidTunFd(fd)) throw new Error('invalid TUN fd');
      this.#checkCancelled();
      await engine.attach(fd);
      this.#checkCancelled();
      this.#state = 'active';
    } catch (error) {
      try { await this.#cleanup(); } catch {
        throw new Error('start failed and cleanup is required');
      }
      throw error;
    }
  }

  #checkCancelled(): void {
    if (this.#cancelled) throw new Error('start cancelled');
  }

  async stop(waitMs: number = 5000): Promise<void> {
    if (!Number.isSafeInteger(waitMs) || waitMs < 1 || waitMs > 60000) {
      throw new Error('invalid stop wait');
    }
    if (this.#stopTask === null) {
      this.#cancelled = true;
      // Publish before adapter code; a synchronous cancellation hook can re-enter.
      const task = Promise.resolve().then(async () => {
        try { this.#engine?.requestCancel(); } catch { /* cleanup still runs */ }
        await this.#stopInternal();
      });
      this.#stopTask = task;
      // Publish the shared stop task before invoking a potentially reentrant
      // system hook. Once a one-shot adapter is invalidated, it cannot be used
      // by a later session even if no TUN was created.
      if (this.#state !== 'idle') {
        try {
          if (this.#system.invalidate !== undefined) {
            if (this.#singleUseSystem) this.#closed = true;
            this.#system.invalidate();
          }
        } catch {
          if (this.#singleUseSystem) this.#closed = true;
          /* Ownership remains checked during cleanup. */
        }
      }
      // A timeout below does not settle or cancel task. Keep it published until
      // it really settles so a later start cannot reuse the old session.
      void task.then(() => {
        if (this.#stopTask === task) this.#stopTask = null;
      }, () => {
        if (this.#stopTask === task) this.#stopTask = null;
      });
    }
    const task = this.#stopTask;
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('stop still pending')), waitMs);
      task.then(() => { clearTimeout(timer); resolve(); }, (error: Error) => {
        clearTimeout(timer);
        reject(error);
      });
    });
  }

  /** Permanently reject restart; a timed-out stop remains pending in background. */
  async close(waitMs: number = 5000): Promise<void> {
    this.#closed = true;
    await this.stop(waitMs);
    if (this.#state === 'idle') this.#state = 'closed';
  }

  async #stopInternal(): Promise<void> {
    const starting = this.#startTask;
    if (starting !== null) {
      try { await starting; } catch { /* cleanup is checked below */ }
    }
    if (this.#engineCleanup || this.#vpnCleanup) await this.#cleanup();
    if (this.#createOutcomeUnknown) throw new Error('VPN ownership requires reconciliation');
  }

  async #cleanup(): Promise<void> {
    this.#state = 'stopping';
    // Stop packet I/O before tearing down the system interface. A rejected or
    // pending stop does not prove quiescence: retain the TUN and allow retry.
    // The platform may terminate the process while cleanup is pending.
    let failed = false;
    if (this.#engineCleanup && this.#engine !== null) {
      try {
        await this.#engine.stop();
        this.#engineCleanup = false;
      } catch { failed = true; }
    }
    if (!failed && this.#vpnCleanup) {
      try {
        await this.#system.destroy();
        this.#vpnCleanup = false;
        if (this.#singleUseSystem) this.#closed = true;
      } catch { failed = true; }
    }
    if (failed || this.#createOutcomeUnknown) {
      this.#state = 'cleanup-required';
      throw new Error('cleanup or VPN ownership reconciliation required');
    }
    this.#state = this.#closed ? 'closed' : 'idle';
  }
}
