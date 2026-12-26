import { ImportPayloadParser } from './control/ImportPayloadParser.ts';
import { MemoryStorageBackend, ProfileVault } from './control/ProfileVault.ts';
import { ProxySelectionState } from './control/ProxySelectionState.ts';
import { ReadmeSubscriptionService } from './control/ReadmeSubscriptionService.ts';
import { SubscriptionEngine } from './control/SubscriptionEngine.ts';
import { VpnSessionMachine } from './control/VpnSessionMachine.ts';
import type { VpnAdapterResult, VpnRuntimeAdapter } from './control/VpnSessionMachine.ts';
import {
  DEFAULT_PROBE_URL,
  formatError,
  makeError,
  summarizeProfileYaml,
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

export interface DelayGenerationDto {
  ok: boolean;
  generation?: number;
  error?: ControlError | null;
}

class VaultVpnRuntimeAdapter implements VpnRuntimeAdapter {
  private readonly vault: ProfileVault;
  private running: boolean = false;
  private activeId: string | null = null;

  constructor(vault: ProfileVault) {
    this.vault = vault;
  }

  supportsHotReload(): boolean { return false; }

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
