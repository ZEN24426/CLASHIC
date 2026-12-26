/**
 * Strongly-typed ArkTS/TS client wrapping the pure Cangjie `clashicControl`
 * ark_interop facade (libohos_app_cangjie_entry.so).
 *
 * Guarantees:
 * - Zero silent fallback to legacy Harbor 48 KiB / maxRedirects:0 logic.
 * - Surfaces explicit CONTROL_MODULE_LOAD_FAILED errors when native module cannot be loaded.
 * - Pure TypeScript with no @kit.* imports so it is directly unit-testable under Node.
 */

export type ControlVpnState =
  | 'Idle'
  | 'PreparingVpn'
  | 'TunReady'
  | 'CoreStarting'
  | 'Running'
  | 'Switching'
  | 'Stopping'
  | 'Error';

export interface ControlErrorDto {
  code: string;
  message: string;
  detail: string;
}

export interface ControlTrafficDto {
  upload: number;
  download: number;
  total: number;
  expire: number;
}

export interface ProfileCardDto {
  id: string;
  name: string;
  sourceUrl: string;
  sourceKind: string;
  panelType: string;
  updatedAtMs: number;
  revision: number;
  byteSize: number;
  traffic: ControlTrafficDto | null;
}

export interface ControlSnapshotDto {
  state: ControlVpnState;
  derivedState: ControlVpnState;
  runId: number;
  activeProfileId: string | null;
  selectedProfileId: string | null;
  canEditOrImport: boolean;
  canSwitchProfile: boolean;
  delayGeneration: number;
  lastError: ControlErrorDto | null;
  lastErrorText: string;
  profiles: ProfileCardDto[];
}

export interface VpnTransitionDto {
  ok: boolean;
  runId: number;
  state: ControlVpnState;
  activeProfileId: string | null;
  selectedProfileId: string | null;
  usedHotReload: boolean;
  rolledBack: boolean;
  discardedStaleTun: boolean;
  error: ControlErrorDto | null;
}

export interface ImportResultDto {
  ok: boolean;
  kind?: string;
  profileId?: string;
  panelType?: string;
  redirectCount?: number;
  byteSize?: number;
  nodeCount?: number;
  decodedFromBase64?: boolean;
  traffic?: ControlTrafficDto | null;
  error?: ControlErrorDto | null;
}

export interface ProfileContentDto {
  ok: boolean;
  profileId?: string;
  byteSize?: number;
  content?: string;
  error?: ControlErrorDto | null;
}

export interface ActiveProfilePathDto {
  ok: boolean;
  activeProfileId?: string | null;
  activeConfigPath?: string;
  coreHomeDir?: string;
  vaultDir?: string;
  error?: ControlErrorDto | null;
}

export interface ProxySelectDto {
  ok: boolean;
  group?: string;
  selected?: string | null;
  previous?: string;
  error?: ControlErrorDto | null;
}

export interface DelayGenerationDto {
  ok: boolean;
  generation?: number;
  error?: ControlErrorDto | null;
}

export interface NativeClashicControlModule {
  init(filesDir: string): string;
  getSnapshot(): string;
  clearError(): string;
  beginStart(profileId: string): string;
  markTunReady(runId: number, tunFd: number): string;
  markCoreStarting(runId: number): string;
  completeCoreStart(runId: number, profileId: string, tunFd: number): string;
  failTransition(runId: number, code: string, message: string, detail: string): string;
  stopVpn(): string;
  handleWatchdogTimeout(reason: string): string;
  reconcileVpnState(actualRunning: boolean, activeProfileId: string): string;
  switchProfile(targetId: string, autoRollback: boolean, keepSelectionOnFailure: boolean): string;
  listProfiles(): string;
  deleteProfile(id: string): string;
  parseAndImportPayload(rawText: string, name: string): string;
  importRawFileBytes(bytes: ArrayBuffer, name: string): string;
  readmeLoginAndImport(origin: string, email: string, password: string, name: string): string;
  refreshProfile(profileId: string): string;
  optimisticSelectProxy(group: string, proxy: string): string;
  confirmSelectProxy(group: string, proxy: string): string;
  rollbackSelectProxy(group: string): string;
  nextDelayGeneration(): string;
  cancelDelayTests(): string;
  getProfileContent(profileId: string): string;
  getActiveProfilePath(): string;
}

type LoaderRecord = Record<string, Object | undefined>;

let injectedModule: NativeClashicControlModule | undefined;
let lastLoadError: string = '';

function isValidModule(candidate: Object | undefined): candidate is NativeClashicControlModule {
  if (!candidate || typeof candidate !== 'object') {
    return false;
  }
  const rec = candidate as Record<string, Object | undefined>;
  return typeof rec['init'] === 'function' &&
    typeof rec['getSnapshot'] === 'function' &&
    typeof rec['parseAndImportPayload'] === 'function' &&
    typeof rec['beginStart'] === 'function';
}

export function registerNativeControlModule(mod: NativeClashicControlModule | undefined): void {
  injectedModule = mod;
  lastLoadError = '';
}

export function registerNativeControlModuleForTest(mod: NativeClashicControlModule | undefined): void {
  registerNativeControlModule(mod);
}

export function getControlLoadError(): string {
  return lastLoadError;
}

function resolveNativeModule(): NativeClashicControlModule | undefined {
  if (injectedModule) {
    return injectedModule;
  }
  const root = globalThis as Object as LoaderRecord;
  const attempts: string[] = [];

  // 1) Direct globalThis mount (if registered via EntryAbility or ark_interop)
  const direct = root['clashicControl'];
  if (isValidModule(direct)) {
    return direct;
  }
  attempts.push('globalThis.clashicControl: unavailable');

  // 2) Standard HarmonyOS NAPI bridge (libclashic_control.so wrapping @C exports)
  const reqNapi = root['requireNapi'];
  if (typeof reqNapi === 'function') {
    try {
      const mod = (reqNapi as (name: string) => Object | undefined)('clashic_control');
      if (isValidModule(mod)) {
        return mod;
      }
      attempts.push('requireNapi(clashic_control): invalid exports');
    } catch (e) {
      attempts.push(`requireNapi(clashic_control) error: ${String(e)}`);
    }
  } else {
    attempts.push('globalThis.requireNapi: missing');
  }

  // 3) Optional requireCJLib probe (only when SDK ships libark_interop_loader.so)
  const reqCj = root['requireCJLib'];
  if (typeof reqCj === 'function') {
    try {
      const mod = (reqCj as (name: string) => Object | undefined)('libohos_app_cangjie_entry.so');
      if (isValidModule(mod)) {
        return mod;
      }
      attempts.push('requireCJLib(libohos_app_cangjie_entry.so): invalid exports');
    } catch (e) {
      attempts.push(`requireCJLib error: ${String(e)}`);
    }
  }

  lastLoadError = `[CONTROL_MODULE_LOAD_FAILED] ${attempts.join(' | ')}`;
  return undefined;
}

function parseJson<T>(raw: string, fallback: T): T {
  try {
    return JSON.parse(raw) as T;
  } catch (_) {
    return fallback;
  }
}

function makeLoadError(): ControlErrorDto {
  return {
    code: 'CONTROL_MODULE_LOAD_FAILED',
    message: 'Pure Cangjie clashicControl module could not be loaded',
    detail: lastLoadError || 'libohos_app_cangjie_entry.so not registered'
  };
}

function makeErrorSnapshot(err: ControlErrorDto): ControlSnapshotDto {
  return {
    state: 'Error',
    derivedState: 'Error',
    runId: 0,
    activeProfileId: null,
    selectedProfileId: null,
    canEditOrImport: true,
    canSwitchProfile: true,
    delayGeneration: 0,
    lastError: err,
    lastErrorText: `[${err.code}] ${err.message}${err.detail ? ': ' + err.detail : ''}`,
    profiles: []
  };
}

function normalizeSnapshot(raw: string): ControlSnapshotDto {
  const fallbackErr: ControlErrorDto = { code: 'CONTROL_PARSE_ERROR', message: 'Invalid snapshot JSON', detail: raw };
  let parsed: Record<string, Object | null | undefined>;
  try {
    const obj: Object = JSON.parse(raw) as Object;
    if (!obj || typeof obj !== 'object') {
      return makeErrorSnapshot(fallbackErr);
    }
    parsed = obj as Record<string, Object | null | undefined>;
  } catch (_) {
    return makeErrorSnapshot(fallbackErr);
  }
  // If native bridge returned an error envelope ({ ok: false, error: ... })
  // or omitted profiles, normalize cleanly without losing lock-free UI defaults.
  if (parsed['ok'] === false && parsed['error'] && typeof parsed['error'] === 'object') {
    return makeErrorSnapshot(parsed['error'] as ControlErrorDto);
  }
  const rawProfiles = parsed['profiles'];
  const profiles: ProfileCardDto[] = Array.isArray(rawProfiles) ? (rawProfiles as ProfileCardDto[]) : [];
  const lastErr = (parsed['lastError'] && typeof parsed['lastError'] === 'object')
    ? (parsed['lastError'] as ControlErrorDto)
    : null;
  const lastErrText = typeof parsed['lastErrorText'] === 'string'
    ? (parsed['lastErrorText'] as string)
    : (lastErr ? `[${lastErr.code}] ${lastErr.message}` : '');
  const state = (typeof parsed['state'] === 'string' ? parsed['state'] : 'Idle') as ControlVpnState;
  const derivedState = (typeof parsed['derivedState'] === 'string' ? parsed['derivedState'] : state) as ControlVpnState;
  return {
    state,
    derivedState,
    runId: typeof parsed['runId'] === 'number' ? (parsed['runId'] as number) : 0,
    activeProfileId: typeof parsed['activeProfileId'] === 'string' ? (parsed['activeProfileId'] as string) : null,
    selectedProfileId: typeof parsed['selectedProfileId'] === 'string' ? (parsed['selectedProfileId'] as string) : null,
    canEditOrImport: parsed['canEditOrImport'] !== false,
    canSwitchProfile: parsed['canSwitchProfile'] !== false,
    delayGeneration: typeof parsed['delayGeneration'] === 'number' ? (parsed['delayGeneration'] as number) : 0,
    lastError: lastErr,
    lastErrorText: lastErrText,
    profiles
  };
}

export class ClashicControlClient {
  private static initialized: boolean = false;
  private static currentFilesDir: string = '';

  static isAvailable(): boolean {
    return resolveNativeModule() !== undefined;
  }

  static init(filesDir: string): { ok: boolean; snapshot?: ControlSnapshotDto; error?: ControlErrorDto } {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    ClashicControlClient.currentFilesDir = filesDir;
    const raw = mod.init(filesDir);
    const parsed = parseJson<{ ok: boolean; snapshot?: ControlSnapshotDto; error?: ControlErrorDto }>(
      raw,
      { ok: false, error: { code: 'CONTROL_PARSE_ERROR', message: 'Invalid init response JSON', detail: raw } }
    );
    if (parsed.ok) {
      ClashicControlClient.initialized = true;
    }
    return parsed;
  }

  static ensureInitialized(): boolean {
    if (ClashicControlClient.initialized) {
      return true;
    }
    if (ClashicControlClient.currentFilesDir.length > 0) {
      return ClashicControlClient.init(ClashicControlClient.currentFilesDir).ok;
    }
    return false;
  }

  static getSnapshot(): ControlSnapshotDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return makeErrorSnapshot(makeLoadError());
    }
    return normalizeSnapshot(mod.getSnapshot());
  }

  static clearError(): ControlSnapshotDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return makeErrorSnapshot(makeLoadError());
    }
    return normalizeSnapshot(mod.clearError());
  }

  static beginStart(profileId: string): { ok: boolean; runId: number; state: ControlVpnState; error?: ControlErrorDto | null } {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, runId: 0, state: 'Error', error: makeLoadError() };
    }
    return parseJson(mod.beginStart(profileId), { ok: false, runId: 0, state: 'Error', error: makeLoadError() });
  }

  static markTunReady(runId: number, tunFd: number): VpnTransitionDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, runId, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() };
    }
    return parseJson<VpnTransitionDto>(mod.markTunReady(runId, tunFd), { ok: false, runId, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() });
  }

  static markCoreStarting(runId: number): VpnTransitionDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, runId, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() };
    }
    return parseJson<VpnTransitionDto>(mod.markCoreStarting(runId), { ok: false, runId, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() });
  }

  static completeCoreStart(runId: number, profileId: string, tunFd: number = -1): VpnTransitionDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, runId, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() };
    }
    return parseJson<VpnTransitionDto>(mod.completeCoreStart(runId, profileId, tunFd), { ok: false, runId, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() });
  }

  static failTransition(runId: number, code: string, message: string, detail: string = ''): VpnTransitionDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, runId, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() };
    }
    return parseJson<VpnTransitionDto>(mod.failTransition(runId, code, message, detail), { ok: false, runId, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() });
  }

  static stopVpn(): VpnTransitionDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, runId: 0, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() };
    }
    return parseJson<VpnTransitionDto>(mod.stopVpn(), { ok: false, runId: 0, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() });
  }

  static handleWatchdogTimeout(reason: string): VpnTransitionDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, runId: 0, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() };
    }
    return parseJson<VpnTransitionDto>(mod.handleWatchdogTimeout(reason), { ok: false, runId: 0, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() });
  }

  static reconcileVpnState(actualRunning: boolean, activeProfileId: string = ''): ControlSnapshotDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return makeErrorSnapshot(makeLoadError());
    }
    return parseJson<ControlSnapshotDto>(mod.reconcileVpnState(actualRunning, activeProfileId), makeErrorSnapshot(makeLoadError()));
  }

  static switchProfile(targetId: string, autoRollback: boolean = true, keepSelectionOnFailure: boolean = true): VpnTransitionDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, runId: 0, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() };
    }
    return parseJson<VpnTransitionDto>(mod.switchProfile(targetId, autoRollback, keepSelectionOnFailure), { ok: false, runId: 0, state: 'Error', activeProfileId: null, selectedProfileId: null, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeLoadError() });
  }

  static listProfiles(): ProfileCardDto[] {
    const mod = resolveNativeModule();
    if (!mod) {
      return [];
    }
    const parsed = parseJson<Object>(mod.listProfiles(), []);
    return Array.isArray(parsed) ? (parsed as ProfileCardDto[]) : [];
  }

  static deleteProfile(id: string): { ok: boolean; error?: ControlErrorDto | null } {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson(mod.deleteProfile(id), { ok: false, error: makeLoadError() });
  }

  static parseAndImportPayload(rawText: string, name: string = 'Imported Profile'): ImportResultDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ImportResultDto>(mod.parseAndImportPayload(rawText, name), { ok: false, error: makeLoadError() });
  }

  static importRawFileBytes(bytes: ArrayBuffer, name: string = 'Imported File'): ImportResultDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ImportResultDto>(mod.importRawFileBytes(bytes, name), { ok: false, error: makeLoadError() });
  }

  static readmeLoginAndImport(origin: string, email: string, password: string, name: string = 'README Subscription'): ImportResultDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ImportResultDto>(mod.readmeLoginAndImport(origin, email, password, name), { ok: false, error: makeLoadError() });
  }

  static refreshProfile(profileId: string): ImportResultDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ImportResultDto>(mod.refreshProfile(profileId), { ok: false, error: makeLoadError() });
  }

  static optimisticSelectProxy(group: string, proxy: string): ProxySelectDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ProxySelectDto>(mod.optimisticSelectProxy(group, proxy), { ok: false, error: makeLoadError() });
  }

  static confirmSelectProxy(group: string, proxy: string = ''): ProxySelectDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ProxySelectDto>(mod.confirmSelectProxy(group, proxy), { ok: false, error: makeLoadError() });
  }

  static rollbackSelectProxy(group: string): ProxySelectDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ProxySelectDto>(mod.rollbackSelectProxy(group), { ok: false, error: makeLoadError() });
  }

  static nextDelayGeneration(): DelayGenerationDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<DelayGenerationDto>(mod.nextDelayGeneration(), { ok: false, error: makeLoadError() });
  }

  static cancelDelayTests(): DelayGenerationDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<DelayGenerationDto>(mod.cancelDelayTests(), { ok: false, error: makeLoadError() });
  }

  static getProfileContent(profileId: string): ProfileContentDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ProfileContentDto>(mod.getProfileContent(profileId), { ok: false, error: makeLoadError() });
  }

  static getActiveProfilePath(): ActiveProfilePathDto {
    const mod = resolveNativeModule();
    if (!mod) {
      return { ok: false, error: makeLoadError() };
    }
    return parseJson<ActiveProfilePathDto>(mod.getActiveProfilePath(), { ok: false, error: makeLoadError() });
  }
}

export function formatControlError(err?: ControlErrorDto | null): string {
  if (!err) {
    return '未知错误';
  }
  return err.detail && err.detail.length > 0
    ? `[${err.code}] ${err.message} (${err.detail})`
    : `[${err.code}] ${err.message}`;
}
