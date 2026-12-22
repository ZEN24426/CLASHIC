export type VaultFile = 'marker' | 'a' | 'b';
export type VaultKind = 'marker' | 'payload';
export const MAX_SAVED_PROFILE_BYTES = 48 * 1024;
export interface VaultFiles {
  /** Return null only for a verified missing file; errors must throw. */
  read(file: VaultFile): Promise<Uint8Array | null>;
  /** Replace one fixed name atomically. A failure may occur after replacement;
   * callers must treat the commit outcome as uncertain. */
  replace(file: VaultFile, bytes: Uint8Array): Promise<void>;
}
export interface VaultCipher {
  hasKey(): Promise<boolean>;
  /** Must never replace a previously existing key, including concurrent races. */
  createKey(): Promise<void>;
  seal(kind: VaultKind, bytes: Uint8Array): Promise<Uint8Array>;
  open(kind: VaultKind, bytes: Uint8Array): Promise<Uint8Array>;
}
export type VaultStatus = 'empty' | 'ready' | 'saved' | 'busy' | 'key-missing' | 'orphan' | 'corrupt' | 'failed' | 'invalid';
export interface VaultResult { status: VaultStatus; data?: Uint8Array; }
export type RecoveryStatus = 'ready' | 'empty' | 'key-missing' | 'candidates' | 'no-verified-candidates' | 'unavailable' | 'busy';
/** Authenticated candidates may be old or uncommitted. A count alone never
 * selects a slot, changes the marker, or proves which revision was intended. */
export interface RecoveryAssessment { status: RecoveryStatus; candidates: number; }

interface Current { status: VaultStatus; slot?: number; revision?: number; data?: Uint8Array; }

function slotFile(slot: number): VaultFile {
  return slot === 0 ? 'a' : 'b';
}

/** Experimental single-process transaction. The filesystem adapter must
 * independently establish its rename and durability guarantees. */
export class VaultTransaction {
  private busy: boolean = false;
  private files: VaultFiles;
  private cipher: VaultCipher;
  constructor(files: VaultFiles, cipher: VaultCipher) { this.files = files; this.cipher = cipher; }

  private async current(returnData: boolean, checkWriteSlot: boolean = false): Promise<Current> {
    let marker: Uint8Array | null = null;
    let selected: Uint8Array | null = null;
    let markerPlain: Uint8Array | undefined;
    let payloadPlain: Uint8Array | undefined;
    try {
      marker = await this.files.read('marker');
      const exists = await this.cipher.hasKey();
      if (marker === null) {
        // A missing marker alone does not establish that this is a new vault.
        for (const file of ['a', 'b'] as VaultFile[]) {
          const orphan = await this.files.read(file);
          if (orphan !== null) {
            orphan.fill(0);
            return { status: exists ? 'orphan' : 'key-missing' };
          }
        }
        return { status: 'empty' };
      }
      if (!exists) return { status: 'key-missing' };
      try { markerPlain = await this.cipher.open('marker', marker); } catch (_) { return { status: 'corrupt' }; }
      if (markerPlain.length !== 5 || markerPlain[4] > 1) return { status: 'corrupt' };
      const revision = new DataView(markerPlain.buffer, markerPlain.byteOffset, markerPlain.byteLength).getUint32(0, false);
      if (revision === 0) return { status: 'corrupt' };
      const slot = markerPlain[4];
      if (checkWriteSlot) {
        // Keep the pre-write check for the exact slot that will be replaced.
        const inactive = await this.files.read(slotFile(1 - slot));
        inactive?.fill(0);
      }
      selected = await this.files.read(slotFile(slot));
      if (selected === null) return { status: 'corrupt' };
      try { payloadPlain = await this.cipher.open('payload', selected); } catch (_) { return { status: 'corrupt' }; }
      if (payloadPlain.length <= 4 || payloadPlain.length > MAX_SAVED_PROFILE_BYTES + 4 ||
        new DataView(payloadPlain.buffer, payloadPlain.byteOffset, payloadPlain.byteLength).getUint32(0, false) !== revision) {
        return { status: 'corrupt' };
      }
      return returnData ? { status: 'ready', revision, slot, data: payloadPlain.slice(4) } :
        { status: 'ready', revision, slot };
    } catch (_) { return { status: 'failed' }; }
    finally {
      if (marker !== null) marker.fill(0); if (selected !== null) selected.fill(0);
      if (markerPlain !== undefined) markerPlain.fill(0); if (payloadPlain !== undefined) payloadPlain.fill(0);
    }
  }

  /** Read-only assessment; caller must hold the same cross-process vault lock
   * as load/save. Never creates a key, replaces vault records, returns plaintext,
   * or chooses a candidate. A filesystem adapter may create its directory. */
  async inspectRecovery(): Promise<RecoveryAssessment> {
    if (this.busy) return { status: 'busy', candidates: 0 };
    this.busy = true;
    try {
      const current = await this.current(false);
      if (current.status === 'ready') return { status: 'ready', candidates: 0 };
      if (current.status === 'empty') return { status: 'empty', candidates: 0 };
      if (current.status === 'key-missing') return { status: 'key-missing', candidates: 0 };
      if (current.status !== 'orphan' && current.status !== 'corrupt') return { status: 'unavailable', candidates: 0 };
      let count = 0;
      for (const file of ['a', 'b'] as VaultFile[]) {
        let sealed: Uint8Array | null = null;
        let plaintext: Uint8Array | undefined;
        try {
          sealed = await this.files.read(file);
          if (sealed === null) continue;
          try { plaintext = await this.cipher.open('payload', sealed); } catch (_) { continue; }
          if (plaintext.length <= 4 || plaintext.length > MAX_SAVED_PROFILE_BYTES + 4) continue;
          const revision = new DataView(plaintext.buffer, plaintext.byteOffset, plaintext.byteLength).getUint32(0, false);
          if (revision !== 0) count++;
        } finally {
          if (sealed !== null) sealed.fill(0);
          if (plaintext !== undefined) plaintext.fill(0);
        }
      }
      return { status: count > 0 ? 'candidates' : 'no-verified-candidates', candidates: count };
    } catch (_) { return { status: 'unavailable', candidates: 0 }; }
    finally { this.busy = false; }
  }

  async load(): Promise<VaultResult> {
    if (this.busy) return { status: 'busy' };
    this.busy = true;
    try {
      const state = await this.current(true);
      return state.status === 'ready' ? { status: 'ready', data: state.data } : { status: state.status };
    } finally { this.busy = false; }
  }

  async save(data: Uint8Array): Promise<VaultResult> {
    if (this.busy) return { status: 'busy' };
    if (!(data instanceof Uint8Array) || data.length === 0 || data.length > MAX_SAVED_PROFILE_BYTES) {
      return { status: 'invalid' };
    }
    this.busy = true;
    let committed: Current | undefined; let framed: Uint8Array | undefined; let sealed: Uint8Array | undefined;
    let marker: Uint8Array | undefined; let sealedMarker: Uint8Array | undefined; let verified: Uint8Array | undefined;
    try {
      const current = await this.current(false, true);
      if (current.status !== 'empty' && current.status !== 'ready') return { status: current.status };
      if (current.status === 'empty' && !await this.cipher.hasKey()) await this.cipher.createKey();
      const revision = current.status === 'ready' ? (current.revision as number) + 1 : 1;
      if (revision > 0xffffffff) return { status: 'failed' };
      const slot = current.status === 'ready' && current.slot === 0 ? 1 : 0;
      framed = new Uint8Array(data.length + 4);
      new DataView(framed.buffer).setUint32(0, revision, false); framed.set(data, 4);
      sealed = await this.cipher.seal('payload', framed);
      verified = await this.cipher.open('payload', sealed);
      if (verified.length !== framed.length || !verified.every((v: number, i: number): boolean => v === framed![i])) return { status: 'failed' };
      verified.fill(0); verified = undefined;
      marker = new Uint8Array(5); new DataView(marker.buffer).setUint32(0, revision, false); marker[4] = slot;
      sealedMarker = await this.cipher.seal('marker', marker);
      verified = await this.cipher.open('marker', sealedMarker);
      if (verified.length !== marker.length || !verified.every((v: number, i: number): boolean => v === marker![i])) return { status: 'failed' };
      verified.fill(0); verified = undefined;
      await this.files.replace(slotFile(slot), sealed);
      await this.files.replace('marker', sealedMarker);
      // A successful replace is not enough to report a usable saved profile:
      // independently reopen and authenticate the selected marker and slot.
      // A failed check is uncertain because the marker may already be committed.
      committed = await this.current(true);
      if (committed.status !== 'ready' || committed.revision !== revision || committed.slot !== slot ||
        committed.data === undefined || committed.data.length !== framed.length - 4 ||
        !committed.data.every((v: number, i: number): boolean => v === framed![i + 4])) return { status: 'failed' };
      return { status: 'saved' };
    } catch (_) { return { status: 'failed' }; }
    finally {
      if (committed?.data !== undefined) committed.data.fill(0);
      if (framed !== undefined) framed.fill(0); if (sealed !== undefined) sealed.fill(0);
      if (marker !== undefined) marker.fill(0); if (sealedMarker !== undefined) sealedMarker.fill(0);
      if (verified !== undefined) verified.fill(0);
      this.busy = false;
    }
  }
}
