import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { NODE_AUTOMATIC, NODE_BATCH_PROBE_TIMEOUT_MS, NODE_DISABLED, NODE_PROBE, NODE_PROBE_ALL, NODE_SELECTION_KEY,
  NODE_SELECT, NODE_SNAPSHOT, NodeSnapshot, indexNativeNodeRoster, parseNativeNodeSnapshot, validNodeProfile } from '../vpn/NodeRuntimeProtocol';
import { makeSelectorJournal } from './SelectorJournalNative';
import { CoreNodeRuntimeNative } from './CoreNodeRuntimeNative';

export interface NodeRuntimeAccess {
  profile(): string;
  run(operation: number, index: number): Promise<NodeSnapshot | undefined>;
}

const PROBE_TIMEOUT_MS = 3000;

/** Lives only in the protected extension, and retains only the node roster,
 * profile identity and the exact native publish epoch. */
export class NodeRuntimeSession implements NodeRuntimeAccess {
  private names: string[] = [];
  private nodeIndexes: Map<string, number> | undefined;
  private profileKey: string = '';
  private epoch: string = '';
  private restoreIndex: number = -1;
  private snapshotReported: boolean = false;
  private closed: boolean = false;
  private context: common.Context;

  constructor(context: common.Context) { this.context = context; }

  profile(): string { return this.profileKey; }

  capture(profileKey: string, names: string[]): void {
    if (this.closed || !validNodeProfile(profileKey)) return;
    try {
      const roster = names.slice();
      const indexes = indexNativeNodeRoster(roster);
      if (indexes === undefined) return;
      this.profileKey = profileKey;
      this.names = roster;
      this.nodeIndexes = indexes;
    } catch (_) { /* an unavailable roster must not block automatic VPN startup */ }
  }

  async prepare(epoch: string): Promise<void> {
    if (this.closed || this.profileKey === '') return;
    this.epoch = epoch;
    try {
      const stored = await makeSelectorJournal(this.context).read(this.profileKey);
      const preferred = stored.entries?.find(entry => entry.group === NODE_SELECTION_KEY)?.selected;
      const index = preferred ? this.nodeIndexes?.get(preferred) ?? -1 : -1;
      if (index >= 0 && !this.closed) {
        this.restoreIndex = index;
        // The core admits pre-attach selection only for a proven, eligible member.
        const selected = await this.call(NODE_SELECT, this.names[index], 0);
        if (this.restoreIndex === index && selected?.manual === index) this.restoreIndex = -1;
      }
    } catch (_) { /* selection is optional */ }
  }

  async run(operation: number, index: number): Promise<NodeSnapshot | undefined> {
    if (this.closed || this.epoch === '' || this.names.length === 0) return undefined;
    if (operation === NODE_SNAPSHOT) return this.snapshot();
    if (operation === NODE_AUTOMATIC) {
      this.restoreIndex = -1;
      return this.call(operation, '', 0);
    }
    if (operation === NODE_PROBE_ALL) return this.call(operation, '', NODE_BATCH_PROBE_TIMEOUT_MS);
    if (index < 0 || index >= this.names.length) return undefined;
    if (operation === NODE_SELECT) this.restoreIndex = -1;
    return this.call(operation, this.names[index], operation === NODE_PROBE ? PROBE_TIMEOUT_MS : 0);
  }

  private async snapshot(): Promise<NodeSnapshot | undefined> {
    const current = await this.call(NODE_SNAPSHOT, '', 0);
    if (current === undefined) return undefined;
    const mayProbe = this.snapshotReported;
    this.snapshotReported = true;
    const index = this.restoreIndex;
    if (index < 0) return current;
    if (current.manual >= 0 || current.delays[index] === NODE_DISABLED) {
      this.restoreIndex = -1;
      return current;
    }
    if (current.selectable[index] === '1') return this.restoreVerified(index, current);
    if (!mayProbe || current.startupPending === true) return current;

    // Publish the usable route first. Retry the saved choice once after the startup sweep releases its probe slot.
    const measured = await this.call(NODE_PROBE, this.names[index], PROBE_TIMEOUT_MS);
    if (this.restoreIndex !== index) return undefined;
    if (measured?.selectable[index] === '1') return this.restoreVerified(index, measured);
    this.restoreIndex = -1;
    return measured ?? current;
  }

  private async restoreVerified(index: number, current: NodeSnapshot): Promise<NodeSnapshot | undefined> {
    const selected = await this.call(NODE_SELECT, this.names[index], 0);
    if (this.restoreIndex !== index) return undefined;
    if (selected?.manual === index || current.startupPending !== true) this.restoreIndex = -1;
    return selected ?? current;
  }

  private async call(operation: number, name: string, timeoutMs: number): Promise<NodeSnapshot | undefined> {
    let bytes: Uint8Array | undefined;
    try {
      const result = await CoreNodeRuntimeNative.call(this.epoch, operation, name, timeoutMs);
      if (result === undefined) return undefined;
      bytes = new Uint8Array(result);
      if (this.closed || this.nodeIndexes === undefined) return undefined;
      const decoder = util.TextDecoder.create('utf-8', { fatal: true });
      return parseNativeNodeSnapshot(decoder.decodeToString(bytes), this.nodeIndexes);
    } catch (_) { return undefined; }
    finally { bytes?.fill(0); }
  }

  close(): void {
    this.closed = true;
    this.names = [];
    this.nodeIndexes = undefined;
    this.epoch = '';
    this.profileKey = '';
    this.restoreIndex = -1;
  }
}
