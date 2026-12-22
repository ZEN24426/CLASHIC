import type { ExtensionSession, ExtensionStartResult } from './VpnExtensionControl.ts';
import type { RegionId } from '../subscription/RegionGroups.ts';

/** Sequence a single extension session without loading its core at import time.
 * A dispatched protection request or module load may have irreversible side
 * effects; cancellation never claims that either was undone. */
export interface ProtectedSessionPorts {
  prepare(): Promise<void>;
  assertLoadAllowed(): void;
  loadFactory(): Promise<(listenerConsent: boolean) => ExtensionSession>;
  invalidate(): void;
  /** Fixed step codes only (hilog); omitted in host tests. */
  trace?(step: number): void;
}

export class ProtectedSessionLaunch implements ExtensionSession {
  private ports: ProtectedSessionPorts;
  private attempted: boolean = false;
  private cancelled: boolean = false;
  private protectionDispatched: boolean = false;
  private loadDispatched: boolean = false;
  private session: ExtensionSession | undefined;

  constructor(ports: ProtectedSessionPorts) { this.ports = ports; }

  async start(groupIndex: number, timeoutMs: number, disabled: RegionId[], listenerConsent: boolean = false): Promise<ExtensionStartResult> {
    if (this.attempted || this.cancelled) return 'cancelled';
    if (typeof listenerConsent !== 'boolean') return 'unavailable';
    this.attempted = true;
    try {
      this.protectionDispatched = true;
      this.ports.trace?.(2);
      await this.ports.prepare();
      if (this.cancelled) return 'uncertain';
      this.ports.assertLoadAllowed();
      if (this.cancelled) return 'uncertain';
      this.loadDispatched = true;
      this.ports.trace?.(3);
      const factory = await this.ports.loadFactory();
      if (this.cancelled) return 'uncertain';
      this.ports.trace?.(4);
      this.session = factory(listenerConsent);
      if (this.cancelled) {
        try { await this.session.cancel(); } catch (_) { /* outcome stays uncertain */ }
        return 'uncertain';
      }
      this.ports.trace?.(5);
      const result = await this.session.start(groupIndex, timeoutMs, disabled);
      if (this.cancelled) return 'uncertain';
      if (result !== 'active') {
        this.ports.invalidate();
        return 'uncertain';
      }
      return 'active';
    } catch (_) {
      try { this.ports.invalidate(); } catch (_) { /* outcome remains uncertain */ }
      return 'uncertain';
    }
  }

  async cancel(): Promise<'cancelled' | 'uncertain'> {
    this.cancelled = true;
    try { this.ports.invalidate(); } catch (_) { return 'uncertain'; }
    if (this.session !== undefined) {
      try { await this.session.cancel(); } catch (_) { return 'uncertain'; }
    }
    // The process may retain system protection or Go initialization effects.
    return this.protectionDispatched || this.loadDispatched ? 'uncertain' : 'cancelled';
  }
}
