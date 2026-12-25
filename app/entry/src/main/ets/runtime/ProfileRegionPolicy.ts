import { disabledNodeNames } from '../subscription/RegionGroups.ts';
import type { NamedNode, RegionId } from '../subscription/RegionGroups.ts';

export type RegionUpdateResult = 'pending' | 'applied' | 'unavailable';
export interface ProfileNameInspector { names(profile: Uint8Array): Promise<string[]>; }
export interface DisabledNameSink { replace(names: string[]): Promise<RegionUpdateResult>; }

/** One-session mapping tied to the exact plaintext profile used by the start
 * workflow. It never stores or logs the profile, addresses, or credentials.
 * Callers must deliver subsequent preference changes to the same instance. */
export class ProfileRegionPolicy {
  private inspector: ProfileNameInspector;
  private sink: DisabledNameSink;
  private nodes: NamedNode[] | undefined;
  private preparing: boolean = false;
  private closed: boolean = false;
  private desired: RegionId[] = [];
  private revision: number = 0;

  constructor(inspector: ProfileNameInspector, sink: DisabledNameSink) {
    this.inspector = inspector; this.sink = sink;
  }

  hasProfile(): boolean { return !this.closed && this.nodes !== undefined; }

  /** Must finish before the candidate profile is submitted. */
  async prepare(profile: Uint8Array, disabled: RegionId[]): Promise<boolean> {
    if (this.closed || this.preparing || this.nodes !== undefined || !(profile instanceof Uint8Array) ||
      profile.length === 0 || profile.length > 16 * 1024 * 1024 || !Array.isArray(disabled)) return false;
    const selection = disabled.slice();
    try { disabledNodeNames([], selection); } catch (_) { return false; }
    this.desired = selection;
    this.revision++;
    this.preparing = true;
    try {
      const names = await this.inspector.names(profile);
      if (this.closed || !Array.isArray(names) || names.length === 0 || names.length > 1000) return false;
      const nodes: NamedNode[] = names.map((name: string): NamedNode => ({ id: name, name: name }));
      while (!this.closed) {
        const revision = this.revision;
        const blocked = disabledNodeNames(nodes, this.desired);
        if (await this.sink.replace(blocked) !== 'pending' || this.closed) return false;
        if (revision === this.revision) { this.nodes = nodes; return true; }
      }
      return false;
    } catch (_) { return false; }
    finally { this.preparing = false; }
  }

  /** Names are never accepted from the caller: updates use the bound profile. */
  async setRegions(disabled: RegionId[]): Promise<RegionUpdateResult> {
    if (this.closed || !Array.isArray(disabled) || this.revision >= Number.MAX_SAFE_INTEGER) return 'unavailable';
    try {
      const selection = disabled.slice();
      disabledNodeNames([], selection);
      if (this.preparing) { this.desired = selection; this.revision++; return 'pending'; }
      if (this.nodes === undefined) return 'unavailable';
      const blocked = disabledNodeNames(this.nodes, selection);
      const result = await this.sink.replace(blocked);
      return this.closed ? 'unavailable' : result;
    } catch (_) { return 'unavailable'; }
  }

  close(): void { this.closed = true; this.nodes = undefined; this.desired = []; }
}
