import coreInfo from 'libclashic_core_info.so';
import { fileIo } from '@kit.CoreFileKit';
import { AppVaultLock } from '../vault/AppVaultLock';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HarmonyVaultFiles } from '../vault/HarmonyVaultFiles';
import { HuksCipher } from '../vault/HuksCipher';
import { VaultTransaction } from '../vault/VaultTransaction';
import { BundleEntry, BundleNative, Deadline, ResourceFetcher, ResourcePlan, ResourcePlanner, ResourceRequest, GeoRequest, VaultReader } from './RestrictedStartWorkflow';
import { decodePlanWithoutGeo } from './ResourcePlanBinary';
import { SessionLocalGeo } from './SessionLocalGeo';

const vaultTrace = (step: number): void => { try { hilog.info(0x0000, 'ClashicVault', 'step %{public}d', step); } catch (_) { /* diagnosis only */ } };

interface NativeBundleEntry { name: ArrayBuffer; data: ArrayBuffer; }

/** Reads only the HUKS-backed private profile; transfers plaintext ownership.
 * An optional overlay receives the loaded plaintext before it is handed to
 * the workflow; it must return a valid replacement document or the original
 * bytes, and it never receives or returns a buffer it does not own. */
const MAX_OHOS_VAULT_PROFILE_BYTES: number = 16 * 1024 * 1024;

function readActiveConfigFromOhosVault(filesDir: string): Uint8Array | undefined {
  const path = `${filesDir}/clashic_core/config.yaml`;
  let file: fileIo.File | undefined;
  try {
    if (!fileIo.accessSync(path)) {
      return undefined;
    }
    const stat = fileIo.statSync(path);
    if (stat.size <= 0 || stat.size > MAX_OHOS_VAULT_PROFILE_BYTES) {
      return undefined;
    }
    file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    const buffer = new ArrayBuffer(stat.size);
    const readBytes = fileIo.readSync(file.fd, buffer);
    if (readBytes <= 0) {
      return undefined;
    }
    return new Uint8Array(buffer, 0, readBytes);
  } catch (_) {
    return undefined;
  } finally {
    if (file !== undefined) {
      try { fileIo.closeSync(file); } catch (_) { /* ignore close failure */ }
    }
  }
}

export class HuksVaultReader implements VaultReader {
  private filesDir: string;
  private readonly overlay: ((doc: Uint8Array) => Promise<Uint8Array>) | undefined;
  constructor(filesDir: string, overlay?: (doc: Uint8Array) => Promise<Uint8Array>) {
    this.filesDir = filesDir;
    this.overlay = overlay;
  }
  async load(): Promise<Uint8Array> {
    // Prefer OhosFileVault's atomic 16 MiB active config.yaml over legacy 48 KiB VaultTransaction.
    const ohosVaultDoc = readActiveConfigFromOhosVault(this.filesDir);
    if (ohosVaultDoc !== undefined) {
      vaultTrace(63);
      if (this.overlay === undefined) return ohosVaultDoc;
      let patched: Uint8Array = ohosVaultDoc;
      try { patched = await this.overlay(ohosVaultDoc); } catch (_) { patched = ohosVaultDoc; }
      if (patched !== ohosVaultDoc) ohosVaultDoc.fill(0);
      return patched;
    }
    const lock = new AppVaultLock(this.filesDir);
    if (!await lock.acquire()) { vaultTrace(60); throw new Error('profile unavailable'); }
    let data: Uint8Array | undefined; let released: boolean = false;
    try {
      const vault = new VaultTransaction(new HarmonyVaultFiles(this.filesDir, 'profile'), new HuksCipher('profile'));
      const result = await vault.load();
      data = result.data;
      if (result.status !== 'ready' || data === undefined) { vaultTrace(61); throw new Error('profile unavailable'); }
    } catch (_) {
      if (data !== undefined) data.fill(0);
      throw new Error('profile unavailable');
    } finally {
      try { released = await lock.release(); } catch (_) { released = false; }
      if (!released && data !== undefined) data.fill(0);
    }
    if (!released || data === undefined) { vaultTrace(62); throw new Error('profile unavailable'); }
    vaultTrace(63);
    if (this.overlay === undefined) return data;
    // The overlay never blocks the start: on any failure the saved document
    // launches unchanged.
    let patched: Uint8Array = data;
    try { patched = await this.overlay(data); } catch (_) { patched = data; }
    if (patched !== data) data.fill(0);
    return patched;
  }
}

/** N-API independently copies and bounds every span before its async work. */
export class CoreBundleNative implements BundleNative {
  private readonly listenerConsent: boolean;
  private readonly trace: ((step: number) => void) | undefined;
  constructor(listenerConsent: boolean = false, trace?: (step: number) => void) {
    this.listenerConsent = listenerConsent;
    this.trace = trace;
  }
  async epoch(): Promise<string> { return coreInfo.lifecycleEpochAsync(); }
  async cancel(): Promise<void> { await coreInfo.cancelLifecycleAsync(); }
  async submit(epoch: string, doc: Uint8Array, entries: BundleEntry[], geo?: Uint8Array, digest?: Uint8Array): Promise<boolean> {
    const resources: NativeBundleEntry[] = entries.map((entry: BundleEntry): NativeBundleEntry => {
      return { name: entry.name.buffer as ArrayBuffer, data: entry.data.buffer as ArrayBuffer };
    });
    const result: number = await coreInfo.launchBundleAtEpochAsync(doc.buffer as ArrayBuffer, resources,
      geo ? geo.buffer as ArrayBuffer : null, digest ? digest.buffer as ArrayBuffer : null, epoch, this.listenerConsent);
    if (result !== 1) {
      // Fixed publish stages: 11=preconditions, 12=capture, 13=epoch recheck,
      // 14=listener receipt, 15=policy publish, 16=panic. Results 121..125
      // preserve policy expansion diagnostics 341..345; 131..136 preserve
      // DNS upstream endpoint diagnostics 351..356.
      if (result >= 11 && result <= 136) this.trace?.(220 + result);
      return false;
    }
    return true;
  }
}

export class RuntimeDeadline implements Deadline {
  arm(onTimeout: () => void, millis: number): () => void {
    const id: number = setTimeout(onTimeout, millis);
    return (): void => { clearTimeout(id); };
  }
}

/** Bounded offline core plan; missing GEOIP provenance fails before any fetch.
 * Fixed diagnosis codes: 17 = native plan rejected, 18 = plan needs GEOIP but
 * no local geo source is wired. Never logs document content. */
export class CoreResourcePlanner implements ResourcePlanner {
  private readonly listenerConsent: boolean;
  private readonly geo: SessionLocalGeo | undefined;
  private readonly trace: ((step: number) => void) | undefined;
  constructor(listenerConsent: boolean = false, geo?: SessionLocalGeo, trace?: (step: number) => void) {
    this.listenerConsent = listenerConsent; this.geo = geo; this.trace = trace;
  }
  async plan(doc: Uint8Array, epoch: string): Promise<ResourcePlan> {
    this.trace?.(this.listenerConsent ? 19 : 8);
    let bytes: ArrayBuffer;
    try {
      bytes = await coreInfo.planRuleResourcesAsync(doc.buffer as ArrayBuffer, epoch, this.listenerConsent);
    } catch (error) {
      // Fixed bridge messages only; maps to distinct fixed step codes.
      let text: string = '';
      if (error instanceof Error) text = error.message;
      if (text.indexOf('policy rejected') >= 0) this.trace?.(170);
      else if (text.indexOf('symbol missing') >= 0) this.trace?.(171);
      else if (text.indexOf('output invalid') >= 0) this.trace?.(172);
      else if (text.indexOf('invalid resource plan arguments') >= 0) this.trace?.(173);
      else if (text.indexOf('busy') >= 0) this.trace?.(174);
      else this.trace?.(17);
      throw new Error('resources unavailable');
    }
    if (this.geo !== undefined) return this.geo.plan(new Uint8Array(bytes));
    const view = new Uint8Array(bytes);
    if (view.length >= 5 && view[4] === 1) this.trace?.(18);
    return { resources: decodePlanWithoutGeo(view) };
  }
}
// Each rule download uses the native protected network selected for this epoch.
export class CoreProtectedRuleFetcher implements ResourceFetcher {
  private readonly geo: SessionLocalGeo | undefined;
  private readonly trace: ((step: number) => void) | undefined;
  private cancelled: boolean = false;
  constructor(geo?: SessionLocalGeo, trace?: (step: number) => void) {
    this.geo = geo;
    this.trace = trace;
  }
  async fetchResource(request: ResourceRequest, epoch: string): Promise<Uint8Array> {
    if (this.cancelled || !/^[0-9]{1,20}$/.test(epoch) || (request.behavior !== 'domain' && request.behavior !== 'ipcidr') ||
      request.location.length < 1 || request.location.length > 4096 || request.location.byteOffset !== 0 ||
      request.location.byteLength !== request.location.buffer.byteLength) throw new Error('resources unavailable');
    const behavior: number = request.behavior === 'domain' ? 1 : 2;
    let body: ArrayBuffer | undefined;
    // DNS/bind/TLS and transport failures can be transient on a mobile link.
    // Retry only those fixed classes; policy, size and cancellation failures
    // remain terminal. The workflow deadline still bounds the whole request.
    for (let attempt: number = 0; attempt < 3; attempt++) {
      if (this.cancelled) throw new Error('resources unavailable');
      try {
        this.trace?.(203);
        body = await coreInfo.fetchProtectedRuleAsync(request.location.buffer as ArrayBuffer, behavior, epoch);
        this.trace?.(206);
        break;
      } catch (error) {
        // The native layer rejects with a fixed message plus one fixed
        // three-digit class code (181..222). Synchronous throws use fixed
        // messages. Only these fixed integers are traced.
        let text: string = '';
        if (error instanceof Error) text = error.message;
        let code: number = 0;
        if (text.length >= 22) {
          const suffix: number = Number(text.substring(text.length - 3));
          if (Number.isSafeInteger(suffix) && suffix >= 181 && suffix <= 222) code = suffix;
        }
        if (code === 0) {
          if (text === 'invalid resource arguments') code = 199;
          else if (text === 'resource busy') code = 200;
          else if (text === 'resource allocation') code = 201;
          else code = 202;
        }
        this.trace?.(code);
        const retryable: boolean = code === 182 || code === 216 || code === 217 || code === 218 || code === 222;
        if (!retryable || this.cancelled || attempt === 2) throw new Error('resources unavailable');
        await new Promise<void>((resolve): void => { setTimeout(resolve, attempt === 0 ? 250 : 750); });
      }
    }
    if (body === undefined) throw new Error('resources unavailable');
    const bytes = new Uint8Array(body);
    if (this.cancelled || bytes.length === 0 || bytes.length > 4 * 1024 * 1024) {
      bytes.fill(0);
      if (!this.cancelled) this.trace?.(187);
      throw new Error('resources unavailable');
    }
    return bytes;
  }
  async fetchGeo(request: GeoRequest, _epoch: string): Promise<Uint8Array> {
    if (this.cancelled || this.geo === undefined) throw new Error('resources unavailable');
    return await this.geo.fetch(request);
  }
  async cancel(epoch?: string): Promise<void> {
    this.cancelled = true;
    let failed: boolean = false;
    const requests: Promise<void>[] = [];
    if (epoch !== undefined) requests.push(Promise.resolve().then((): Promise<number> => coreInfo.cancelProtectedRuleFetchAsync(epoch)).then((value: number): void => {
      if (value !== 1) failed = true;
    }, (): void => { failed = true; }));
    if (this.geo !== undefined) {
      const local = this.geo;
      try { requests.push(local.cancel().catch((): void => { failed = true; })); }
      catch (_) { failed = true; }
    }
    await Promise.all(requests);
    if (failed) throw new Error('resources unavailable');
  }
}
