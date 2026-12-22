import { isOwnedVpnCreateNotDispatchedFor, isOwnedVpnDestroyUncertainFor } from './OwnedVpnBackend.ts';

/** Ownership wrapper; the fd returned by create is borrowed from the system. */
export interface TunBackend {
  create(): Promise<number>;
  destroy(): Promise<void>;
  /** Stop pre-create preparation where possible; never destroy an active VPN. */
  invalidate?(): void;
}

export type TunState = 'idle' | 'authorizing' | 'creating' | 'active' | 'destroying' | 'uncertain' | 'closed';

/** The native fd ABI uses a signed 32-bit integer. */
export function isValidTunFd(fd: number): boolean {
  return Number.isSafeInteger(fd) && fd >= 0 && fd <= 2147483647;
}

/** System creation verified on device 2026-11-24/25 by the TUN I/O probe
 * (create returned a descriptor, fd checks passed, destroy by id and stop
 * cleaned up, no leftover interface) and by the synthetic restricted
 * publish in the same experiment. See probes/ClashicTunIOProbe/DEVICE-RESULT
 * and research/DATA-PLANE-GATES-20261125.md. The authorization callback is
 * still invoked first so a failing protection callback keeps blocking. */
export function assertSystemTunStartBlocked(authorize: () => void): void {
  authorize();
  return;
}

// The error is bound to the exact adapter instance which observed successful
// system creation. A caller cannot assert ownership by fabricating an error.
const invalidFdOwners: WeakMap<object, object> = new WeakMap<object, object>();
const undispatchedOwners: WeakMap<object, object> = new WeakMap<object, object>();

class CreatedTunCleanupRequiredError extends Error {
  constructor(owner: object, message: string) {
    super(message);
    invalidFdOwners.set(this, owner);
  }
}

/** Recognize only an error minted for this exact adapter instance. */
export function isCreatedTunCleanupRequiredFor(error: unknown, owner: object): boolean {
  return typeof error === 'object' && error !== null && invalidFdOwners.get(error) === owner;
}

class TunCreateNotDispatchedError extends Error {
  constructor(owner: object, message: string = 'TUN creation was not dispatched') { super(message); undispatchedOwners.set(this, owner); }
}
export function isTunCreateNotDispatchedFor(error: unknown, owner: object): boolean {
  return typeof error === 'object' && error !== null && undispatchedOwners.get(error) === owner;
}

/**
 * This class must be used only inside the VPN extension process. It does not
 * close the returned fd. A backend rejection can follow a partial system create;
 * unknown ownership must be reconciled by the platform, never blindly destroyed.
 */
export class TunConnection {
  /** destroy() permanently closes this adapter; a new session needs a new adapter. */
  get singleUse(): boolean { return true; }
  #current: TunState = 'idle';
  #authorize: () => void;
  #backend: TunBackend;
  #closing: boolean = false;
  #createTask: Promise<number> | null = null;
  #destroyTask: Promise<void> | null = null;
  #shutdownTask: Promise<void> | null = null;

  constructor(authorize: () => void, backend: TunBackend) {
    this.#authorize = authorize;
    this.#backend = backend;
    // No Object.freeze(this): this runtime silently drops post-freeze private
    // field writes (device evidence 2026-11-27); the state machine must mutate.
  }

  get state(): TunState { return this.#current; }

  async create(): Promise<number> {
    if (this.#closing || this.#current !== 'idle') throw new Error('TUN is not idle');
    // Publish the task and lock before invoking any adapter that can re-enter.
    this.#current = 'authorizing';
    const task = Promise.resolve().then((): Promise<number> => this.#createInternal());
    this.#createTask = task;
    try {
      return await task;
    } finally {
      if (this.#createTask === task) this.#createTask = null;
    }
  }

  async #createInternal(): Promise<number> {
    if (this.#closing) {
      this.#current = 'closed';
      throw new TunCreateNotDispatchedError(this, 'TUN is closing');
    }
    try {
      // Check that protection is ready before asking the system to create TUN.
      this.#authorize();
    } catch (_) {
      this.#current = this.#closing ? 'closed' : 'idle';
      // Never let an authorization callback impersonate the post-create error.
      throw new TunCreateNotDispatchedError(this, 'TUN authorization denied');
    }
    if (this.#closing) {
      this.#current = 'closed';
      throw new TunCreateNotDispatchedError(this, 'TUN is closing');
    }
    this.#current = 'creating';
    let fd: number;
    try {
      fd = await this.#backend.create();
    } catch (error) {
      const notDispatched = isOwnedVpnCreateNotDispatchedFor(error, this.#backend);
      if (notDispatched) {
        this.#current = this.#closing ? 'closed' : 'idle';
        throw new TunCreateNotDispatchedError(this);
      }
      this.#current = 'uncertain';
      throw new Error('TUN create outcome requires reconciliation');
    }
    this.#current = 'active';
    // A late successful create belongs to this instance, but its fd must not
    // reach the caller. A coordinator must stop packet I/O, then explicitly
    // destroy the confirmed connection; this adapter cannot infer quiescence.
    if (this.#closing) throw new CreatedTunCleanupRequiredError(this, 'TUN creation completed during shutdown');
    // A resolved create denotes ownership even if a malformed fd was returned;
    // callers must still run destroy and must not pass this fd to the engine.
    if (!isValidTunFd(fd)) {
      throw new CreatedTunCleanupRequiredError(this, 'invalid TUN fd after successful create');
    }
    return fd;
  }

  async destroy(): Promise<void> {
    if (this.#destroyTask !== null) return this.#destroyTask;
    if (this.#current === 'closed') return;
    if (this.#current === 'idle') { this.#current = 'closed'; return; }
    if (this.#current !== 'active') throw new Error('TUN ownership is not confirmed');
    this.#current = 'destroying';
    const task = Promise.resolve().then((): Promise<void> => this.#destroyInternal());
    this.#destroyTask = task;
    try {
      await task;
    } finally {
      if (this.#destroyTask === task) this.#destroyTask = null;
    }
  }

  async #destroyInternal(): Promise<void> {
    try {
      await this.#backend.destroy();
      this.#current = 'closed';
    } catch (error) {
      this.#current = isOwnedVpnDestroyUncertainFor(error, this.#backend) ? 'uncertain' : 'active';
      throw new Error('TUN destroy failed');
    }
  }

  /** Synchronously reject future work without destroying a possibly active TUN. */
  invalidate(): void {
    this.#closing = true;
    try { this.#backend.invalidate?.(); } catch (_) { /* ownership is still checked when create settles */ }
    if (this.#current === 'idle') this.#current = 'closed';
  }

  /**
   * Invalidate this adapter synchronously, then clean up only confirmed owned
   * connections. This is best effort: the platform onDestroy callback is void
   * and does not promise to keep the process alive while this Promise settles.
   * A future packet engine must stop I/O before calling this method.
   */
  shutdown(): Promise<void> {
    this.invalidate();
    if (this.#shutdownTask !== null) return this.#shutdownTask;
    const task = Promise.resolve().then((): Promise<void> => this.#shutdownInternal());
    this.#shutdownTask = task;
    void task.then((): void => {
      if (this.#shutdownTask === task) this.#shutdownTask = null;
    }, (): void => {
      if (this.#shutdownTask === task) this.#shutdownTask = null;
    });
    return task;
  }

  async #shutdownInternal(): Promise<void> {
    const pendingCreate = this.#createTask;
    if (pendingCreate !== null) {
      try { await pendingCreate; } catch (_) { /* inspect ownership below */ }
    }
    const pendingDestroy = this.#destroyTask;
    if (pendingDestroy !== null) await pendingDestroy;
    if (this.#current === 'active') await this.destroy();
    if (this.#current === 'uncertain') throw new Error('TUN ownership requires reconciliation');
    if (this.#current === 'idle') this.#current = 'closed';
  }
}
