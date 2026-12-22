import type { TunBackend } from './TunConnection.ts';

export interface OwnedVpnConfig { vpnId?: string; }
export interface OwnedVpnConnection<T extends OwnedVpnConfig> {
  generateVpnId(): Promise<string>;
  create(config: T): Promise<number>;
  destroy(vpnId: string): Promise<void>;
  protectProcessNet(): Promise<void>;
}
export type OwnedVpnBackendState = 'idle' | 'protecting' | 'protected' | 'preparing' | 'creating' | 'active' | 'destroying' | 'uncertain' | 'closed';
const undispatchedErrors: WeakMap<object, object> = new WeakMap<object, object>();
const uncertainDestroyBackends: WeakMap<object, object> = new WeakMap<object, object>();
export function isOwnedVpnCreateNotDispatchedFor(error: unknown, backend: object): boolean {
  if (typeof error !== 'object' || error === null || undispatchedErrors.get(backend) !== error) return false;
  undispatchedErrors.delete(backend);
  return true;
}
export function isOwnedVpnDestroyUncertainFor(error: unknown, backend: object): boolean {
  if (typeof error !== 'object' || error === null || uncertainDestroyBackends.get(error) !== backend) return false;
  uncertainDestroyBackends.delete(error);
  return true;
}

/** A single-use system connection. It never invokes legacy destroy-all and
 * never destroys after an unconfirmed create. No ID or platform error escapes. */
export class OwnedVpnBackend<T extends OwnedVpnConfig> implements TunBackend {
  #stateValue: OwnedVpnBackendState = 'idle';
  #closing: boolean = false;
  #connection: OwnedVpnConnection<T> | undefined;
  #vpnId: string | undefined;
  #destroyTask: Promise<void> | undefined;
  #connect: () => OwnedVpnConnection<T>;
  #config: (vpnId: string) => T;
  #onInvalidate: (() => void) | undefined;
  constructor(connect: () => OwnedVpnConnection<T>, config: (vpnId: string) => T, onInvalidate?: () => void) {
    this.#connect = connect; this.#config = config; this.#onInvalidate = onInvalidate;
    // No Object.freeze(this): this runtime silently drops post-freeze private
    // field writes, which froze the state machine at its initial values
    // (device evidence 2026-11-27: same-instance state stayed 'idle').
  }
  get state(): OwnedVpnBackendState { return this.#stateValue; }
  #beforeDispatch(): Error {
    const error = new Error('VPN creation not dispatched');
    // Another create may be preparing or may already own this identity.
    // In either case this error cannot prove that the VPN was not created.
    if (this.#stateValue !== 'preparing' && this.#vpnId === undefined) {
      undispatchedErrors.set(this, error);
    }
    return error;
  }
  invalidate(): void {
    if (this.#closing) return;
    this.#closing = true;
    try { this.#onInvalidate?.(); } catch (_) { /* adapter is still closed to new dispatch */ }
  }

  /** Protect the very same connection later used for create/destroy. This
   * API cannot undo process protection; a failure or late completion after
   * invalidation remains uncertain and this instance cannot be reused. */
  async prepareProtection(protect: (connection: OwnedVpnConnection<T>) => Promise<void>): Promise<void> {
    if (this.#stateValue !== 'idle' || this.#closing || typeof protect !== 'function') throw new Error('VPN protection unavailable');
    this.#stateValue = 'protecting';
    try {
      const connection = this.#connect();
      this.#connection = connection;
      await protect(connection);
      if (this.#closing) throw new Error('VPN protection invalidated');
      this.#stateValue = 'protected';
    } catch (_) {
      this.#stateValue = 'uncertain';
      throw new Error('VPN protection outcome unavailable');
    }
  }

  async create(): Promise<number> {
    if (this.#stateValue !== 'protected' || this.#connection === undefined) {
      throw this.#beforeDispatch();
    }
    if (this.#closing) throw this.#beforeDispatch();
    undispatchedErrors.delete(this);
    this.#stateValue = 'preparing';
    const connection = this.#connection; let vpnId: string; let config: T;
    try {
      vpnId = await connection.generateVpnId();
      if (typeof vpnId !== 'string' || !/^[\x21-\x7e]{1,256}$/.test(vpnId) || this.#closing) throw new Error('unavailable');
      config = this.#config(vpnId);
      if (!config || config.vpnId !== vpnId || this.#closing) throw new Error('unavailable');
    } catch (_) {
      this.#stateValue = this.#closing ? 'closed' : 'protected';
      throw this.#beforeDispatch();
    }
    this.#connection = connection; this.#vpnId = vpnId; this.#stateValue = 'creating';
    try {
      const fd = await connection.create(config);
      this.#stateValue = 'active';
      return fd;
    } catch (_) {
      // A rejected system call may still have side effects. Retain the exact
      // connection and ID, but do not destroy without ownership confirmation.
      this.#stateValue = 'uncertain';
      throw new Error('VPN creation outcome unavailable');
    }
  }

  async destroy(): Promise<void> {
    if (this.#destroyTask !== undefined) return this.#destroyTask;
    if (this.#stateValue === 'closed') return;
    if (this.#stateValue !== 'active' || this.#connection === undefined || this.#vpnId === undefined) {
      throw new Error('VPN ownership unavailable');
    }
    const connection = this.#connection; const vpnId = this.#vpnId;
    this.#stateValue = 'destroying';
    const work = Promise.resolve().then(async (): Promise<void> => {
      try {
        await connection.destroy(vpnId);
        this.#stateValue = 'closed'; this.#connection = undefined; this.#vpnId = undefined;
      } catch (_) {
        // Rejection may follow an effective or partial destruction. Keep the
        // identity, but require independent reconciliation before any retry.
        this.#stateValue = 'uncertain';
        const error = new Error('VPN destruction outcome unavailable');
        uncertainDestroyBackends.set(error, this);
        throw error;
      }
    });
    this.#destroyTask = work;
    try { await work; } finally { if (this.#destroyTask === work) this.#destroyTask = undefined; }
  }
}
Object.freeze(OwnedVpnBackend.prototype);
