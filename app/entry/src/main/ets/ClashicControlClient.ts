import { ImportPayloadParser } from './control/ImportPayloadParser.ts';
import { MemoryStorageBackend, ProfileVault } from './control/ProfileVault.ts';
import { ProxySelectionState } from './control/ProxySelectionState.ts';
import { ReadmeSubscriptionService } from './control/ReadmeSubscriptionService.ts';
import { SubscriptionEngine } from './control/SubscriptionEngine.ts';
import { VpnSessionMachine } from './control/VpnSessionMachine.ts';
import type { VpnAdapterResult, VpnRuntimeAdapter } from './control/VpnSessionMachine.ts';
import {
  DEFAULT_PROBE_URL,
  extractControllerSecret,
  formatError,
  makeError,
  summarizeProfileYaml,
  utf8Decode,
  utf8Encode
} from './control/types.ts';
import type {
  ControlError,
  ControlVpnState,
  HttpTransport,
  ProfileMetadata,
  ProfileSummary,
  StorageBackend,
  TrafficInfo
} from './control/types.ts';

export type { ControlError as ControlErrorDto, ControlVpnState, TrafficInfo as ControlTrafficDto, ProfileMetadata as ProfileCardDto, ProfileSummary };
export { DEFAULT_PROBE_URL };

export interface ControlSnapshotDto {
  state: ControlVpnState;
  derivedState: ControlVpnState;
  runId: number;
  activeProfileId: string | null;
  selectedProfileId: string | null;
  canEditOrImport: boolean;
  canSwitchProfile: boolean;
  delayGeneration: number;
  lastError: ControlError | null;
  lastErrorText: string;
  profiles: ProfileMetadata[];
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
  error: ControlError | null;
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
  traffic?: TrafficInfo | null;
  error?: ControlError | null;
}

export interface ProfileContentDto {
  ok: boolean;
  profileId?: string;
  byteSize?: number;
  content?: string;
  error?: ControlError | null;
}

export interface ActiveProfilePathDto {
  ok: boolean;
  activeProfileId?: string | null;
  activeConfigPath?: string;
  coreHomeDir?: string;
  vaultDir?: string;
  error?: ControlError | null;
}

export interface ProxySelectDto {
  ok: boolean;
  group?: string;
  selected?: string | null;
  previous?: string;
  error?: ControlError | null;
}

export const DEFAULT_CONTROLLER_URL: string = 'http://127.0.0.1:9090';
export const DEFAULT_CONTROLLER_SECRET: string = 'clashic-mortis';

const PREFS_KEY: string = 'control_prefs.json';

interface ControlPrefs {
  routeMode?: string;
  pendingRouteMode?: string;
}

export interface ControllerProxyInfo {
  name: string;
  type: string;
  now?: string;
  all?: string[];
  delayMs: number; // -1 untested, 0 timeout/error, >0 ms
}

export interface ControllerProxiesResultDto {
  ok: boolean;
  primaryGroup: string;
  currentNode: string;
  groups: ControllerProxyInfo[];
  proxies: ControllerProxyInfo[];
  error?: ControlError | null;
}

export interface NodeDelayResultDto {
  ok: boolean;
  node: string;
  delayMs: number; // 0 timeout/error, >0 ms
  error?: ControlError | null;
}

export interface DelayGenerationDto {
  ok: boolean;
  generation?: number;
  error?: ControlError | null;
}

export interface PatchConfigsResultDto {
  ok: boolean;
  httpStatus: number;
  error?: ControlError | null;
}

export interface RouteModeResultDto {
  ok: boolean;
  mode: string;
  httpStatus: number;
  error?: ControlError | null;
}

export interface KernelVersionDto {
  ok: boolean;
  version: string;
  meta: boolean;
  raana: string;
  snapshotSchemaVersion: number;
  xhttpSupported: boolean | null;
  components: Record<string, string>;
  error?: ControlError | null;
}

export interface KernelMemoryDto {
  ok: boolean;
  inuseBytes: number;
  oslimitBytes: number;
  error?: ControlError | null;
}

export const VALID_ROUTE_MODES: string[] = ['rule', 'global', 'direct'];
export const FALLBACK_CORE_VERSION: string = '2.0.0';

class VaultVpnRuntimeAdapter implements VpnRuntimeAdapter {
  private readonly vault: ProfileVault;
  private running: boolean = false;
  private activeId: string | null = null;

  constructor(vault: ProfileVault) {
    this.vault = vault;
  }

  supportsHotReload(): boolean { return true; }

  activateProfile(profileId: string): VpnAdapterResult {
    const res = this.vault.setActive(profileId);
    if (!res.ok) return { ok: false, error: res.error };
    this.activeId = profileId;
    return { ok: true };
  }

  start(profileId: string, _timeoutMs: number): VpnAdapterResult {
    this.running = true;
    this.activeId = profileId;
    return { ok: true };
  }

  stop(_timeoutMs: number): VpnAdapterResult {
    this.running = false;
    return { ok: true };
  }

  reload(_profileId: string, _timeoutMs: number): VpnAdapterResult {
    return { ok: false, error: makeError('HOT_RELOAD_UNSUPPORTED', 'Using atomic stop-activate-start') };
  }

  discardTun(_runId: number, _tunFd: number): void {}
  isActuallyRunning(): boolean { return this.running; }
  currentActiveProfileId(): string | null { return this.activeId; }
}

const unconfiguredTransport: HttpTransport = {
  async send(req) {
    return { ok: false, error: makeError('HTTP_TRANSPORT_MISSING', 'HTTP transport is not configured', req.url) };
  }
};

export function formatControlError(err?: ControlError | null): string {
  return formatError(err);
}

/**
 * Pure ArkTS / TypeScript control plane facade.
 * Zero ark_interop, zero dlopen, zero cangjieOptions runtime risk.
 */
export class ClashicControlClient {
  private static storage: StorageBackend = new MemoryStorageBackend();
  private static transport: HttpTransport = unconfiguredTransport;
  private static vault: ProfileVault = new ProfileVault(ClashicControlClient.storage);
  private static subEngine: SubscriptionEngine = new SubscriptionEngine(ClashicControlClient.transport);
  private static readmeService: ReadmeSubscriptionService = new ReadmeSubscriptionService(ClashicControlClient.transport, ClashicControlClient.subEngine);
  private static vpnMachine: VpnSessionMachine = new VpnSessionMachine(new VaultVpnRuntimeAdapter(ClashicControlClient.vault));
  private static selectionState: ProxySelectionState = new ProxySelectionState();
  private static lastErrorText: string = '';
  private static initialized: boolean = false;
  private static adaptersConfigured: boolean = false;
  private static currentFilesDir: string = '';

  static configureAdapters(storage: StorageBackend, transport: HttpTransport): void {
    ClashicControlClient.storage = storage;
    ClashicControlClient.transport = transport;
    ClashicControlClient.vault = new ProfileVault(storage);
    ClashicControlClient.subEngine = new SubscriptionEngine(transport);
    ClashicControlClient.readmeService = new ReadmeSubscriptionService(transport, ClashicControlClient.subEngine);
    ClashicControlClient.vpnMachine = new VpnSessionMachine(new VaultVpnRuntimeAdapter(ClashicControlClient.vault));
    ClashicControlClient.selectionState = new ProxySelectionState();
    ClashicControlClient.lastErrorText = '';
    ClashicControlClient.adaptersConfigured = true;
    ClashicControlClient.initialized = true;
  }

  static hasConfiguredAdapters(): boolean {
    return ClashicControlClient.adaptersConfigured;
  }

  static isAvailable(): boolean {
    return true;
  }

  static init(filesDir: string): { ok: boolean; snapshot?: ControlSnapshotDto; error?: ControlError } {
    ClashicControlClient.currentFilesDir = filesDir;
    ClashicControlClient.initialized = true;
    return { ok: true, snapshot: ClashicControlClient.getSnapshot() };
  }

  static ensureInitialized(): boolean {
    return ClashicControlClient.initialized || ClashicControlClient.currentFilesDir.length > 0;
  }

  static getSnapshot(): ControlSnapshotDto {
    const sm = ClashicControlClient.vpnMachine;
    const activeId = sm.activeProfileId ?? ClashicControlClient.vault.activeProfileId;
    return {
      state: sm.state,
      derivedState: sm.deriveState(),
      runId: sm.currentRunId,
      activeProfileId: activeId,
      selectedProfileId: sm.selectedProfileId ?? ClashicControlClient.vault.activeProfileId,
      canEditOrImport: sm.canEditOrImportProfile(),
      canSwitchProfile: sm.canSwitchProfile(),
      delayGeneration: ClashicControlClient.selectionState.delayGeneration,
      lastError: sm.lastError,
      lastErrorText: ClashicControlClient.lastErrorText,
      profiles: ClashicControlClient.vault.listProfiles()
    };
  }

  static clearError(): ControlSnapshotDto {
    ClashicControlClient.lastErrorText = '';
    return ClashicControlClient.getSnapshot();
  }

  static beginStart(profileId: string): { ok: boolean; runId: number; state: ControlVpnState; error?: ControlError | null } {
    const res = ClashicControlClient.vpnMachine.beginStart(profileId);
    return { ok: res.ok, runId: res.runId, state: res.state, error: res.error };
  }

  static markTunReady(runId: number, tunFd: number): VpnTransitionDto {
    return ClashicControlClient.vpnMachine.markTunReady(runId, tunFd);
  }

  static markCoreStarting(runId: number): VpnTransitionDto {
    return ClashicControlClient.vpnMachine.markCoreStarting(runId);
  }

  static completeCoreStart(runId: number, profileId: string, tunFd: number = -1): VpnTransitionDto {
    return ClashicControlClient.vpnMachine.completeCoreStart(runId, profileId, tunFd);
  }

  static failTransition(runId: number, code: string, message: string, detail: string = ''): VpnTransitionDto {
    const err = makeError(code, message, detail);
    ClashicControlClient.lastErrorText = formatError(err);
    return ClashicControlClient.vpnMachine.failTransition(runId, err);
  }

  static stopVpn(): VpnTransitionDto {
    ClashicControlClient.selectionState.cancelDelayTests();
    return ClashicControlClient.vpnMachine.stop();
  }

  static handleWatchdogTimeout(reason: string): VpnTransitionDto {
    const res = ClashicControlClient.vpnMachine.handleWatchdogTimeout(reason);
    if (res.error) ClashicControlClient.lastErrorText = formatError(res.error);
    return res;
  }

  static reconcileVpnState(actualRunning: boolean, activeProfileId: string = ''): ControlSnapshotDto {
    ClashicControlClient.vpnMachine.reconcile(actualRunning, activeProfileId || null);
    return ClashicControlClient.getSnapshot();
  }

  static switchProfile(targetId: string, autoRollback: boolean = true, keepSelectionOnFailure: boolean = true): VpnTransitionDto {
    ClashicControlClient.selectionState.cancelDelayTests();
    const res = ClashicControlClient.vpnMachine.switchProfile(targetId, autoRollback, keepSelectionOnFailure);
    if (res.error) ClashicControlClient.lastErrorText = formatError(res.error);
    return res;
  }

  static listProfiles(): ProfileMetadata[] {
    return ClashicControlClient.vault.listProfiles();
  }

  static deleteProfile(id: string): { ok: boolean; error?: ControlError | null } {
    return ClashicControlClient.vault.deleteProfile(id);
  }

  static parseAndImportPayload(rawText: string, name: string = 'Imported Profile'): ImportResultDto {
    const parsed = ImportPayloadParser.parse(rawText);
    if (!parsed.ok || !parsed.kind) {
      if (parsed.error) ClashicControlClient.lastErrorText = formatError(parsed.error);
      return { ok: false, error: parsed.error };
    }
    if (parsed.kind === 'RemoteSubscription') {
      return { ok: false, kind: 'RemoteSubscription', error: makeError('USE_ASYNC_IMPORT', 'Use parseAndImportPayloadAsync for remote URLs', parsed.subscriptionUrl) };
    }
    const profileId = `imp-${Date.now()}`;
    const bytes = utf8Encode(parsed.yamlContent);
    const saveRes = ClashicControlClient.vault.saveProfile(profileId, name, bytes, {
      sourceKind: parsed.sourceLabel,
      updatedAtMs: Date.now(),
      setAsActive: true
    });
    if (!saveRes.ok) {
      return { ok: false, kind: parsed.kind, error: saveRes.error };
    }
    return {
      ok: true,
      kind: parsed.kind,
      profileId,
      byteSize: bytes.length,
      nodeCount: parsed.nodeCount,
      decodedFromBase64: parsed.decodedFromBase64
    };
  }

  static async parseAndImportPayloadAsync(rawText: string, name: string = 'Imported Profile'): Promise<ImportResultDto> {
    const parsed = ImportPayloadParser.parse(rawText);
    if (!parsed.ok || !parsed.kind) {
      if (parsed.error) ClashicControlClient.lastErrorText = formatError(parsed.error);
      return { ok: false, error: parsed.error };
    }
    const profileId = `imp-${Date.now()}`;
    if (parsed.kind === 'RemoteSubscription') {
      const fetched = await ClashicControlClient.subEngine.refreshProfile(
        ClashicControlClient.vault,
        profileId,
        name,
        parsed.subscriptionUrl,
        { sourceKind: parsed.sourceLabel, panelType: 'direct', setAsActive: true }
      );
      if (!fetched.ok) {
        if (fetched.error) ClashicControlClient.lastErrorText = formatError(fetched.error);
        return { ok: false, kind: 'RemoteSubscription', redirectCount: fetched.redirectCount, error: fetched.error };
      }
      return {
        ok: true,
        kind: 'RemoteSubscription',
        profileId,
        redirectCount: fetched.redirectCount,
        byteSize: fetched.byteSize,
        traffic: fetched.traffic
      };
    }
    const bytes = utf8Encode(parsed.yamlContent);
    const saveRes = ClashicControlClient.vault.saveProfile(profileId, name, bytes, {
      sourceKind: parsed.sourceLabel,
      updatedAtMs: Date.now(),
      setAsActive: true
    });
    if (!saveRes.ok) {
      return { ok: false, kind: parsed.kind, error: saveRes.error };
    }
    return {
      ok: true,
      kind: parsed.kind,
      profileId,
      byteSize: bytes.length,
      nodeCount: parsed.nodeCount,
      decodedFromBase64: parsed.decodedFromBase64
    };
  }

  static importRawFileBytes(bytes: ArrayBuffer, name: string = 'Imported File'): ImportResultDto {
    const data = new Uint8Array(bytes);
    const profileId = `file-${Date.now()}`;
    const saveRes = ClashicControlClient.vault.saveProfile(profileId, name, data, {
      sourceKind: 'file',
      updatedAtMs: Date.now(),
      setAsActive: true
    });
    if (!saveRes.ok) {
      if (saveRes.error) ClashicControlClient.lastErrorText = formatError(saveRes.error);
      return { ok: false, error: saveRes.error };
    }
    return { ok: true, profileId, byteSize: data.length };
  }

  static async readmeLoginAndImportAsync(origin: string, email: string, password: string, name?: string): Promise<ImportResultDto> {
    const profileId = `readme-${Date.now()}`;
    const res = await ClashicControlClient.readmeService.loginAndImportToVault(
      ClashicControlClient.vault,
      profileId,
      name || origin,
      origin,
      email,
      password
    );
    if (!res.ok) {
      if (res.error) ClashicControlClient.lastErrorText = formatError(res.error);
      return { ok: false, panelType: res.panelType, redirectCount: res.redirectCount, error: res.error };
    }
    return {
      ok: true,
      profileId: res.profileId,
      panelType: res.panelType,
      redirectCount: res.redirectCount,
      byteSize: res.byteSize,
      traffic: res.traffic
    };
  }

  static async refreshProfileAsync(profileId: string): Promise<ImportResultDto> {
    const res = await ClashicControlClient.readmeService.refreshExisting(ClashicControlClient.vault, profileId);
    if (!res.ok) {
      if (res.error) ClashicControlClient.lastErrorText = formatError(res.error);
      return { ok: false, profileId, redirectCount: res.redirectCount, error: res.error };
    }
    return {
      ok: true,
      profileId: res.profileId,
      panelType: res.panelType,
      redirectCount: res.redirectCount,
      byteSize: res.byteSize,
      traffic: res.traffic
    };
  }

  static optimisticSelectProxy(group: string, proxy: string): ProxySelectDto {
    const prev = ClashicControlClient.selectionState.optimisticSelect(group, proxy);
    return { ok: true, group, selected: proxy, previous: prev };
  }

  static confirmSelectProxy(group: string, proxy: string = ''): ProxySelectDto {
    ClashicControlClient.selectionState.confirmSelection(group, proxy || undefined);
    return { ok: true, group };
  }

  static rollbackSelectProxy(group: string): ProxySelectDto {
    const reverted = ClashicControlClient.selectionState.rollbackSelection(group);
    return { ok: true, group, selected: reverted };
  }

  static nextDelayGeneration(): DelayGenerationDto {
    return { ok: true, generation: ClashicControlClient.selectionState.nextDelayTestGeneration() };
  }

  static cancelDelayTests(): DelayGenerationDto {
    return { ok: true, generation: ClashicControlClient.selectionState.cancelDelayTests() };
  }

  static isDelayGenerationCurrent(generation: number): boolean {
    return ClashicControlClient.selectionState.isDelayTestGenerationCurrent(generation);
  }

  static async patchConfigs(body: string, baseUrl: string = DEFAULT_CONTROLLER_URL): Promise<PatchConfigsResultDto> {
    const cleanBase = baseUrl.replace(/\/+$/, '');
    const res = await ClashicControlClient.transport.send({
      url: `${cleanBase}/configs`,
      method: 'PATCH',
      headers: ClashicControlClient.getControllerAuthHeaders({ 'Content-Type': 'application/json', 'Accept': 'application/json' }),
      body,
      timeoutMs: 5000,
      maxBytes: 64 * 1024
    });
    if (!res.ok || !res.response) {
      return { ok: false, httpStatus: 0, error: res.error ?? makeError('CONTROLLER_UNREACHABLE', 'Failed to PATCH /configs') };
    }
    const code = res.response.statusCode;
    if (code < 200 || code >= 300) {
      const message = code === 403
        ? 'PATCH /configs rejected: only mode/log-level/allow-lan/ipv6 are patchable in embed mode (HTTP 403)'
        : `PATCH /configs returned HTTP ${code}`;
      return { ok: false, httpStatus: code, error: makeError('CONTROLLER_HTTP_ERROR', message) };
    }
    return { ok: true, httpStatus: code };
  }

  static async setRouteMode(mode: string, baseUrl: string = DEFAULT_CONTROLLER_URL): Promise<RouteModeResultDto> {
    if (VALID_ROUTE_MODES.indexOf(mode) < 0) {
      return {
        ok: false,
        mode,
        httpStatus: 0,
        error: makeError('ROUTE_MODE_INVALID', `Unsupported route mode: ${mode}`, 'expected rule | global | direct')
      };
    }
    const payload: Record<string, string> = { 'mode': mode };
    const res = await ClashicControlClient.patchConfigs(JSON.stringify(payload), baseUrl);
    return { ok: res.ok, mode, httpStatus: res.httpStatus, error: res.error ?? null };
  }

  static async fetchVersion(baseUrl: string = DEFAULT_CONTROLLER_URL): Promise<KernelVersionDto> {
    const empty: KernelVersionDto = {
      ok: false,
      version: FALLBACK_CORE_VERSION,
      meta: false,
      raana: '',
      snapshotSchemaVersion: -1,
      xhttpSupported: null,
      components: {}
    };
    const cleanBase = baseUrl.replace(/\/+$/, '');
    const res = await ClashicControlClient.transport.send({
      url: `${cleanBase}/version`,
      method: 'GET',
      headers: ClashicControlClient.getControllerAuthHeaders({ 'Accept': 'application/json' }),
      body: '',
      timeoutMs: 5000,
      maxBytes: 256 * 1024
    });
    if (!res.ok || !res.response) {
      return { ...empty, error: res.error ?? makeError('CONTROLLER_UNREACHABLE', 'Failed to query /version') };
    }
    if (res.response.statusCode < 200 || res.response.statusCode >= 300) {
      return { ...empty, error: makeError('CONTROLLER_HTTP_ERROR', `Controller /version returned HTTP ${res.response.statusCode}`) };
    }
    try {
      const parsed = JSON.parse(utf8Decode(res.response.body)) as {
        version?: string;
        meta?: boolean;
        raana?: string;
        snapshot_schema_version?: number;
        xhttp?: boolean;
        components?: Record<string, string>;
      };
      const components: Record<string, string> = {};
      const rawComps = parsed.components;
      if (rawComps && typeof rawComps === 'object') {
        for (const k of Object.keys(rawComps)) {
          components[k] = String(rawComps[k]);
        }
      }
      const rawVersion = typeof parsed.version === 'string' ? parsed.version.trim() : '';
      const snapVer = typeof parsed.snapshot_schema_version === 'number' && parsed.snapshot_schema_version >= 0
        ? parsed.snapshot_schema_version
        : -1;
      const xhttp = typeof parsed.xhttp === 'boolean' ? parsed.xhttp : null;
      return {
        ok: true,
        version: rawVersion.length > 0 ? rawVersion : FALLBACK_CORE_VERSION,
        meta: parsed.meta === true,
        raana: typeof parsed.raana === 'string' ? parsed.raana : '',
        snapshotSchemaVersion: snapVer,
        xhttpSupported: xhttp,
        components
      };
    } catch (err) {
      return { ...empty, error: makeError('VERSION_PARSE_ERROR', err instanceof Error ? err.message : String(err)) };
    }
  }

  static async fetchMemory(baseUrl: string = DEFAULT_CONTROLLER_URL): Promise<KernelMemoryDto> {
    const cleanBase = baseUrl.replace(/\/+$/, '');
    const res = await ClashicControlClient.transport.send({
      url: `${cleanBase}/memory`,
      method: 'GET',
      headers: ClashicControlClient.getControllerAuthHeaders({ 'Accept': 'application/json' }),
      body: '',
      timeoutMs: 5000,
      maxBytes: 64 * 1024
    });
    if (!res.ok || !res.response) {
      return { ok: false, inuseBytes: 0, oslimitBytes: 0, error: res.error ?? makeError('CONTROLLER_UNREACHABLE', 'Failed to query /memory') };
    }
    if (res.response.statusCode < 200 || res.response.statusCode >= 300) {
      return { ok: false, inuseBytes: 0, oslimitBytes: 0, error: makeError('CONTROLLER_HTTP_ERROR', `Controller /memory returned HTTP ${res.response.statusCode}`) };
    }
    try {
      const parsed = JSON.parse(utf8Decode(res.response.body)) as { inuse?: number; oslimit?: number };
      const inuseBytes = typeof parsed.inuse === 'number' && parsed.inuse > 0 ? parsed.inuse : 0;
      const oslimitBytes = typeof parsed.oslimit === 'number' && parsed.oslimit > 0 ? parsed.oslimit : 0;
      return { ok: true, inuseBytes, oslimitBytes };
    } catch (err) {
      return { ok: false, inuseBytes: 0, oslimitBytes: 0, error: makeError('MEMORY_PARSE_ERROR', err instanceof Error ? err.message : String(err)) };
    }
  }

  static loadRouteModePreference(): string {
    const prefs = ClashicControlClient.readPrefs();
    const mode = prefs ? prefs.routeMode ?? '' : '';
    return VALID_ROUTE_MODES.indexOf(mode) >= 0 ? mode : '';
  }

  static saveRouteModePreference(mode: string, deferToNextStart: boolean = true): boolean {
    if (VALID_ROUTE_MODES.indexOf(mode) < 0) return false;
    return ClashicControlClient.writePrefs({ routeMode: mode, pendingRouteMode: deferToNextStart ? mode : '' });
  }

  static peekPendingRouteMode(): string {
    const prefs = ClashicControlClient.readPrefs();
    const mode = prefs ? prefs.pendingRouteMode ?? '' : '';
    return VALID_ROUTE_MODES.indexOf(mode) >= 0 ? mode : '';
  }

  static clearPendingRouteMode(): void {
    const prefs = ClashicControlClient.readPrefs();
    if (!prefs || (prefs.pendingRouteMode ?? '').length === 0) return;
    ClashicControlClient.writePrefs({ routeMode: prefs.routeMode ?? '', pendingRouteMode: '' });
  }

  private static readPrefs(): ControlPrefs | null {
    try {
      const raw = ClashicControlClient.storage.read(PREFS_KEY);
      if (!raw || raw.length === 0) return null;
      const parsed = JSON.parse(utf8Decode(raw)) as ControlPrefs;
      return parsed && typeof parsed === 'object' ? parsed : null;
    } catch (_) {
      return null;
    }
  }

  private static writePrefs(prefs: ControlPrefs): boolean {
    try {
      const err = ClashicControlClient.storage.writeAtomic(PREFS_KEY, utf8Encode(JSON.stringify(prefs)));
      return !err;
    } catch (_) {
      return false;
    }
  }

  private static getControllerAuthHeaders(base: Record<string, string>): Record<string, string> {
    const out: Record<string, string> = {};
    for (const k of Object.keys(base)) {
      out[k] = base[k];
    }
    let secret = DEFAULT_CONTROLLER_SECRET;
    const activeId = ClashicControlClient.vault.activeProfileId;
    if (activeId) {
      const text = ClashicControlClient.vault.readProfileString(activeId);
      if (text) {
        const yamlSecret = extractControllerSecret(text);
        if (yamlSecret.length > 0) {
          secret = yamlSecret;
        }
      }
    }
    if (secret.length > 0) {
      out['Authorization'] = `Bearer ${secret}`;
    }
    return out;
  }

  static async fetchControllerProxies(baseUrl: string = DEFAULT_CONTROLLER_URL): Promise<ControllerProxiesResultDto> {
    const cleanBase = baseUrl.replace(/\/+$/, '');
    const res = await ClashicControlClient.transport.send({
      url: `${cleanBase}/proxies`,
      method: 'GET',
      headers: ClashicControlClient.getControllerAuthHeaders({ 'Accept': 'application/json' }),
      body: '',
      timeoutMs: 5000,
      maxBytes: 2 * 1024 * 1024
    });
    if (!res.ok || !res.response) {
      return {
        ok: false,
        primaryGroup: '',
        currentNode: '',
        groups: [],
        proxies: [],
        error: res.error ?? makeError('CONTROLLER_UNREACHABLE', 'Failed to query /proxies')
      };
    }
    if (res.response.statusCode < 200 || res.response.statusCode >= 300) {
      return {
        ok: false,
        primaryGroup: '',
        currentNode: '',
        groups: [],
        proxies: [],
        error: makeError('CONTROLLER_HTTP_ERROR', `Controller /proxies returned HTTP ${res.response.statusCode}`)
      };
    }
    try {
      const parsed = JSON.parse(utf8Decode(res.response.body)) as { proxies?: Record<string, Record<string, Object>> };
      const rawMap = parsed.proxies ?? {};
      const groups: ControllerProxyInfo[] = [];
      const proxies: ControllerProxyInfo[] = [];
      const builtInTypes = new Set(['Direct', 'Reject', 'RejectDrop', 'Compatible', 'Pass']);
      const groupTypes = new Set(['Selector', 'URLTest', 'Fallback', 'LoadBalance', 'Relay']);

      for (const name of Object.keys(rawMap)) {
        const entry = rawMap[name];
        if (!entry) continue;
        const type = typeof entry['type'] === 'string' ? (entry['type'] as string) : '';
        const now = typeof entry['now'] === 'string' ? (entry['now'] as string) : undefined;
        const all = Array.isArray(entry['all']) ? (entry['all'] as Object[]).map((x) => String(x)) : undefined;
        let delayMs = -1;
        const history = entry['history'];
        if (Array.isArray(history) && history.length > 0) {
          const last = history[history.length - 1] as Record<string, Object>;
          if (last && typeof last['delay'] === 'number') {
            delayMs = last['delay'] as number;
          }
        }
        const info: ControllerProxyInfo = { name, type, now, all, delayMs };
        if (groupTypes.has(type)) {
          groups.push(info);
        } else if (!builtInTypes.has(type)) {
          proxies.push(info);
        }
      }

      let primaryGroup = '';
      const proxyGroup = groups.find((g) => g.name === 'PROXY' && g.type === 'Selector');
      if (proxyGroup) {
        primaryGroup = proxyGroup.name;
      } else {
        const firstSelector = groups.find((g) => g.type === 'Selector' && g.name !== 'GLOBAL');
        if (firstSelector) primaryGroup = firstSelector.name;
        else {
          const globalGroup = groups.find((g) => g.name === 'GLOBAL');
          if (globalGroup) primaryGroup = globalGroup.name;
        }
      }
      const activeObj = primaryGroup ? groups.find((g) => g.name === primaryGroup) : undefined;
      const currentNode = activeObj?.now ?? '';

      return { ok: true, primaryGroup, currentNode, groups, proxies };
    } catch (err) {
      return {
        ok: false,
        primaryGroup: '',
        currentNode: '',
        groups: [],
        proxies: [],
        error: makeError('CONTROLLER_PARSE_ERROR', err instanceof Error ? err.message : String(err))
      };
    }
  }

  static async selectControllerProxy(
    group: string,
    node: string,
    baseUrl: string = DEFAULT_CONTROLLER_URL
  ): Promise<ProxySelectDto> {
    if (!group || !node) {
      return { ok: false, group, error: makeError('PROXY_SELECT_INVALID', 'Group and node must not be empty') };
    }
    const prev = ClashicControlClient.selectionState.optimisticSelect(group, node);
    const cleanBase = baseUrl.replace(/\/+$/, '');
    const res = await ClashicControlClient.transport.send({
      url: `${cleanBase}/proxies/${encodeURIComponent(group)}`,
      method: 'PUT',
      headers: ClashicControlClient.getControllerAuthHeaders({ 'Content-Type': 'application/json', 'Accept': 'application/json' }),
      body: JSON.stringify({ name: node }),
      timeoutMs: 5000,
      maxBytes: 64 * 1024
    });
    if (!res.ok || !res.response || res.response.statusCode < 200 || res.response.statusCode >= 300) {
      const reverted = ClashicControlClient.selectionState.rollbackSelection(group);
      const err = res.error ?? makeError(
        'PROXY_SELECT_FAILED',
        `Controller PUT /proxies/${group} returned HTTP ${res.response?.statusCode ?? 0}`
      );
      return { ok: false, group, selected: reverted, previous: prev, error: err };
    }
    ClashicControlClient.selectionState.confirmSelection(group, node);
    return { ok: true, group, selected: node, previous: prev };
  }

  static async testNodeDelay(
    node: string,
    probeUrl: string = DEFAULT_PROBE_URL,
    timeoutMs: number = 5000,
    baseUrl: string = DEFAULT_CONTROLLER_URL
  ): Promise<NodeDelayResultDto> {
    if (!node) {
      return { ok: false, node, delayMs: 0, error: makeError('DELAY_INVALID_NODE', 'Node name must not be empty') };
    }
    const cleanBase = baseUrl.replace(/\/+$/, '');
    const url = `${cleanBase}/proxies/${encodeURIComponent(node)}/delay?timeout=${timeoutMs}&url=${encodeURIComponent(probeUrl)}`;
    const res = await ClashicControlClient.transport.send({
      url,
      method: 'GET',
      headers: ClashicControlClient.getControllerAuthHeaders({ 'Accept': 'application/json' }),
      body: '',
      timeoutMs: timeoutMs + 2000,
      maxBytes: 64 * 1024
    });
    if (!res.ok || !res.response) {
      return { ok: false, node, delayMs: 0, error: res.error ?? makeError('DELAY_REQUEST_FAILED', 'Delay probe failed') };
    }
    if (res.response.statusCode < 200 || res.response.statusCode >= 300) {
      return {
        ok: false,
        node,
        delayMs: 0,
        error: makeError('DELAY_HTTP_ERROR', `Delay probe returned HTTP ${res.response.statusCode}`)
      };
    }
    try {
      const parsed = JSON.parse(utf8Decode(res.response.body)) as { delay?: number };
      const delayMs = typeof parsed.delay === 'number' && parsed.delay > 0 ? parsed.delay : 0;
      return { ok: delayMs > 0, node, delayMs };
    } catch (err) {
      return { ok: false, node, delayMs: 0, error: makeError('DELAY_PARSE_ERROR', err instanceof Error ? err.message : String(err)) };
    }
  }

  static getProfileContent(profileId: string): ProfileContentDto {
    if (!profileId) return { ok: false, error: makeError('VAULT_EMPTY_ID', 'Profile id must not be empty') };
    const text = ClashicControlClient.vault.readProfileString(profileId);
    if (text === null) return { ok: false, profileId, error: makeError('VAULT_NOT_FOUND', 'Profile content not found', profileId) };
    return { ok: true, profileId, byteSize: text.length, content: text };
  }

  static reloadVaultIndex(): void {
    ClashicControlClient.vault.reloadIndex();
  }

  static refreshActiveCoreMirror(): { removed: number; xhttpMatches: number; byteLen: number } {
    return ClashicControlClient.vault.refreshActiveCoreMirror();
  }

  static getActiveProfilePath(): ActiveProfilePathDto {
    const paths = ClashicControlClient.vault.getCorePaths();
    return {
      ok: true,
      activeProfileId: ClashicControlClient.vault.activeProfileId,
      activeConfigPath: paths.activeConfigPath,
      coreHomeDir: paths.coreHomeDir,
      vaultDir: paths.vaultDir
    };
  }

  static getActiveProfileSummary(): ProfileSummary {
    const activeId = ClashicControlClient.vault.activeProfileId;
    if (!activeId) {
      return { nodeCount: 0, groupCount: 0, ruleCount: 0, nodeNames: [], groupNames: [] };
    }
    const text = ClashicControlClient.vault.readProfileString(activeId);
    if (!text) {
      return { nodeCount: 0, groupCount: 0, ruleCount: 0, nodeNames: [], groupNames: [] };
    }
    return summarizeProfileYaml(text);
  }
}
