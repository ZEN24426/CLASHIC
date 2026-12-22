import type { VpnControlClientState } from './VpnControlClient.ts';
import type { ListenerConsentStore } from '../subscription/ListenerConsentStore.ts';

export type VpnPanelPhase = 'unverified' | 'starting' | 'reported-active' | 'stopping' | 'cancelled' | 'unavailable' | 'uncertain';
export interface VpnPanelClient {
  readonly state: VpnControlClientState;
  readonly currentId: string | undefined;
  readonly recoveryPending?: boolean;
  reset(): boolean;
  stop(): Promise<VpnControlClientState>;
  refresh(): Promise<VpnControlClientState>;
  recoverFromUncertain?(): Promise<VpnControlClientState>;
}
export interface VpnPanelPorts {
  readonly client: VpnPanelClient;
  dispatchAllowed(): boolean;
  startWithSavedChoice(groupIndex: number, timeoutMs: number, isCurrent: () => boolean): Promise<VpnControlClientState>;
}

/** Starts and stops remain owned by the client. A user can request a new
 * generation after the client has independently confirmed the previous stop. */
export class VpnPanelController {
  private readonly ports: VpnPanelPorts;
  private startPending: boolean = false;
  private refreshPending: boolean = false;
  private stopPending: Promise<VpnPanelPhase> | undefined;
  private startGeneration: number = 0;
  constructor(ports: VpnPanelPorts) { this.ports = ports; }

  get phase(): VpnPanelPhase {
    const value = this.ports.client.state;
    return value === 'idle' ? 'unverified' : value;
  }
  canStart(profileReady: boolean, groupIndex: number, timeoutMs: number): boolean {
    const client = this.ports.client;
    const available = (client.state === 'idle' && client.currentId === undefined) || client.state === 'cancelled' ||
      client.state === 'uncertain';
    return profileReady && client.recoveryPending !== true && !this.startPending && !this.refreshPending && this.stopPending === undefined &&
      available && this.ports.dispatchAllowed() &&
      Number.isSafeInteger(groupIndex) && groupIndex >= 0 && groupIndex <= 255 &&
      Number.isSafeInteger(timeoutMs) && timeoutMs >= 1 && timeoutMs <= 60000;
  }
  releaseListenerChoice(store: ListenerConsentStore): boolean {
    const client = this.ports.client;
    return client.recoveryPending !== true && !this.startPending && (client.state === 'cancelled' ||
      (client.state === 'idle' && client.currentId === undefined)) && store.releaseStartLock();
  }
  canStop(): boolean {
    const state = this.ports.client.state;
    return this.startPending || (this.ports.client.currentId !== undefined && state !== 'idle' && state !== 'cancelled');
  }
  /** Leaving the page cancels only a start which has not created a request. */
  cancelUndispatched(): void {
    if (this.startPending && this.ports.client.currentId === undefined) this.startGeneration++;
  }
  async start(profileReady: boolean, groupIndex: number, timeoutMs: number): Promise<VpnPanelPhase> {
    if (!this.canStart(profileReady, groupIndex, timeoutMs)) return this.phase;
    const client = this.ports.client;
    if (client.state === 'uncertain') {
      if (client.recoverFromUncertain === undefined) return this.phase;
      const recovered = await client.recoverFromUncertain();
      if (recovered !== 'idle' || !this.canStart(profileReady, groupIndex, timeoutMs)) return this.phase;
    }
    if (client.state === 'cancelled' && !client.reset()) return this.phase;
    this.startPending = true;
    const generation = ++this.startGeneration;
    try { await this.ports.startWithSavedChoice(groupIndex, timeoutMs, (): boolean => this.startGeneration === generation); }
    catch (_) { /* the client retains any uncertain operation */ }
    finally { this.startPending = false; }
    return this.phase;
  }
  stop(): Promise<VpnPanelPhase> {
    if (this.stopPending !== undefined) return this.stopPending;
    if (!this.canStop()) return Promise.resolve(this.phase);
    this.startGeneration++;
    let requested: Promise<VpnControlClientState>;
    try { requested = this.ports.client.stop(); }
    catch (_) { return Promise.resolve(this.phase); }
    const task = Promise.resolve(requested).then(async (): Promise<VpnPanelPhase> => {
      return this.phase;
    }, (): VpnPanelPhase => this.phase);
    this.stopPending = task;
    void task.then((): void => { if (this.stopPending === task) this.stopPending = undefined; },
      (): void => { if (this.stopPending === task) this.stopPending = undefined; });
    return task;
  }
  async refresh(): Promise<VpnPanelPhase> {
    if (this.refreshPending || this.ports.client.currentId === undefined || this.ports.client.state === 'cancelled') return this.phase;
    this.refreshPending = true;
    try { await this.ports.client.refresh(); } catch (_) { /* client reports uncertainty */ }
    finally { this.refreshPending = false; }
    return this.phase;
  }
}
