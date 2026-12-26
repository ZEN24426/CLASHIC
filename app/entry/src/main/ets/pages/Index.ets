/*
 * Copyright (c) 2026 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0.
 */
import { common } from '@kit.AbilityKit';
import { promptAction, uiMaterial } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { OhosFilePickerAdapter } from '../platform/ohos/OhosFilePickerAdapter';
import configInspection from 'libclashic_config_inspection.so';
import { ConfigInspectionWorkflow, InspectionAdapters, InspectionReader, InspectionResult } from '../subscription/ConfigInspectionWorkflow';
import { MemoryInspectionReader, QrScanOutcome, classifyImportText, scanConfigQr, textToConfigBytes } from '../subscription/RemoteConfigImport';
import { initializeRegionAndProfile } from '../subscription/RegionStartup';
import { AppVaultLock } from '../vault/AppVaultLock';
import { ConfigSaveWorkflow } from '../vault/ConfigSaveWorkflow';
import { VaultRecoveryWorkflow } from '../vault/VaultRecoveryWorkflow';
import { HarmonyVaultFiles } from '../vault/HarmonyVaultFiles';
import { HuksCipher } from '../vault/HuksCipher';
import { MAX_SAVED_PROFILE_BYTES, VaultTransaction } from '../vault/VaultTransaction';
import { ClashicControlClient, formatControlError } from '../ClashicControlClient';
import type { ImportResultDto } from '../ClashicControlClient';
import { OhosStorageBackend } from '../control/OhosStorageBackend';
import { OhosHttpTransport } from '../control/OhosHttpTransport';
import { saveOutcomeKeepsProfileReady } from '../vault/SaveReadiness';
import { ProfileRegistry } from '../subscription/ProfileRegistry';
import { ProfileManager } from '../subscription/ProfileManager';
import { ProfileMigration } from '../subscription/ProfileMigration';
import { NO_HEALTH_GROUP, healthGroupOf, validInspection } from '../subscription/InspectionShape';
import { SavedProfileInspection } from '../subscription/SavedProfileInspection';
import { SubscriptionDownloader } from '../subscription/SubscriptionDownloader';
import { refreshSubscriptionProfile, RefreshDownloadOutcome, RefreshProfileRef, RefreshSaveOutcome, RefreshTrafficLike } from '../subscription/SubscriptionRefreshWorkflow';
import { TrafficInfoParser } from '../subscription/TrafficInfoParser';
import type { SubscriptionProfile, TrafficInfo, PanelType } from '../subscription/ProfileModel';
import { RegionId, RegionGroup, NamedNode, groupNodes } from '../subscription/RegionGroups';
import { RegionPreferenceStore } from '../subscription/RegionPreferenceStore';
import { getRegionPreferenceStore, invalidateFailedRegionPreferenceStore } from '../subscription/RegionPreferences';
import { notifyRegionPreferences } from '../subscription/RegionPreferenceSignals';
import { ReadmeAccountStore } from '../subscription/ReadmeAccountStore';
import type { ReadmePanelAccount } from '../subscription/ReadmeAccountStore';
import { CoreSettings, CoreSettingsStore, DEFAULT_CORE_SETTINGS } from '../subscription/CoreSettingsOverlay';
import { getCoreSettingsStore } from '../subscription/CoreSettingsPreferences';
import { ListenerConsentStore } from '../subscription/ListenerConsentStore';
import { getListenerConsentStore, invalidateListenerConsentStore } from '../subscription/ListenerConsentPreferences';
import { getVpnControlClient, vpnControlDispatchAvailable } from '../vpn/VpnControlClientNative';
import type { VpnControlClient } from '../vpn/VpnControlClient';
import { registerVpnUiPolling, unregisterVpnUiPolling } from '../vpn/VpnUiPolling';
import { NODE_AUTOMATIC, NODE_BATCH_RESULT_WINDOW_MS, NODE_DISABLED, NODE_PROBE, NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS,
  NODE_SELECT, NODE_SELECTION_KEY, NODE_UNREACHABLE, NodeRequest, NodeStatus, sameNodeReadings, validNodeProfile } from '../vpn/NodeRuntimeProtocol';
import { readNodeStatus, writeNodeRequest } from '../vpn/VpnControlJournal';
import { startWithSavedListenerChoice } from '../vpn/ListenerConsentStartNative';
import { requestVpnKeepAlive } from '../vpn/VpnKeepAlive';
import { VpnPanelController, VpnPanelPhase } from '../vpn/VpnPanelController';
import type { VpnPanelClient } from '../vpn/VpnPanelController';
import { VpnSelfRepair } from '../vpn/VpnSelfRepair';
import type { SelfRepairAction } from '../vpn/VpnSelfRepair';
import { makeSelectorJournal } from '../runtime/SelectorJournalNative';
import { nodeProfileIdentity } from '../runtime/NodeProfileIdentity';
import { getPinnedGeoProvisioner } from '../runtime/GeoDataProvisioning';
import { GeoDataProvisioner } from '../runtime/GeoDataProvisioner';
import { HarmonyBundledGeoSource } from '../runtime/HarmonyBundledGeo';
import { ClashicConfig } from './ClashicConfig';
import { ClashicNodeReading, ClashicNodes } from './ClashicNodes';
import { ClashicReadmeImport } from './ClashicReadmeImport';
import { ClashicSettings } from './ClashicSettings';
import {
  CLASHIC_AMBIENT_ORB_A, CLASHIC_AMBIENT_ORB_B, CLASHIC_BOTTOM_INSET_KEY, CLASHIC_BP_KEY,
  CLASHIC_BRAND, CLASHIC_BRAND_ON, CLASHIC_CANVAS, CLASHIC_CARD, CLASHIC_HERO_BORDER,
  CLASHIC_MUTED, CLASHIC_RADIUS_CARD, CLASHIC_RADIUS_HERO, CLASHIC_RADIUS_ICON,
  CLASHIC_RADIUS_ICON_SM, CLASHIC_RADIUS_INNER, CLASHIC_SECONDARY, CLASHIC_SHADOW,
  CLASHIC_SURFACE_BORDER, CLASHIC_TEXT, CLASHIC_TINT, CLASHIC_TOP_INSET_KEY,
  ClashicBreakpoint, createCardMaterial, createFloatingBarMaterial,
  createHeroMaterial, createSidebarMaterial
} from './ClashicTheme';

// Local encrypted save and readback were verified on the target device.
// Backup restoration and recovery after interruption remain separate limits.
const LOCAL_SAVE_VERIFIED: boolean = true;
const MAX_PROFILE_IMPORT_BYTES: number = 16 * 1024 * 1024;
// The health group index comes only from the offline structural check, which
// derives it from the controlled group set in UTF-8 byte order. Never guess an
// index from a node's region, a group name or the configuration order.
// Startup checks the controlled groups in sequence under one deadline.
const VPN_HEALTH_TIMEOUT_MS: number = 45000;
const CONNECTION_TAB: number = 0;
const CONFIG_TAB: number = 1;
const NODES_TAB: number = 2;
const SETTINGS_TAB: number = 3;
type NodePreferenceSaveStatus = 'saved' | 'failed' | 'unconfirmed';

@Entry
@Component
struct Index {
  @State private configBusy: boolean = false;
  @State private startupBusy: boolean = true;
  @State private configStatus: string = '正在载入已保存的配置。';
  @State private saveStatus: string = '';
  @State private nodeCount: number = 0;
  @State private groupCount: number = 0;
  @State private ruleCount: number = 0;
  @State private profileList: SubscriptionProfile[] = [];
  @State private profileListReady: boolean = false;
  @State private regionGroups: RegionGroup[] = [];
  @State private regionGroupsVersion: number = 0;
  @State private regionSettingsReady: boolean = false;
  @State private regionSettingsBusy: boolean = false;
  @State private regionSettingsStatus: string = '正在读取地区设置。';
  @State private listenerConsent: boolean = false;
  @State private listenerConsentReady: boolean = false;
  @State private listenerConsentBusy: boolean = false;
  @State private listenerConsentStatus: string = '正在读取选择。';
  @State private vpnPhase: VpnPanelPhase = 'unverified';
  @State private savedProfileReady: boolean = false;
  @State private healthGroup: number = NO_HEALTH_GROUP;
  @State private vpnCanStop: boolean = false;
  @State private vpnRecovering: boolean = false;
  @State private vpnStartInFlight: boolean = false;
  @State private vpnForceStopBusy: boolean = false;
  private vpnSelfRepair: VpnSelfRepair = new VpnSelfRepair();
  private vpnRepairTimer: number = -1;
  private vpnRepairBusy: boolean = false;
  @State private vpnRepairPending: boolean = false;
  @State private vpnRepairAttempt: number = 0;
  @State private vpnRepairTotal: number = 0;
  @State private vpnPreparationStatus: string = '';
  @State private currentTab: number = CONNECTION_TAB;
  @State private importSheetVisible: boolean = false;
  @State private urlInputVisible: boolean = false;
  @State private readmeInputVisible: boolean = false;
  @State private urlDraft: string = '';
  @State private urlError: string = '';
  @State private saveMayHaveCompleted: boolean = false;
  @State private nodeReadings: ClashicNodeReading[] = [];
  @State private activeNodeId: string = '';
  @State private activeNodeConfirmed: boolean = false;
  @State private activeManualNodeId: string = '';
  @State private nodeStartupPending: boolean = false;
  @State private requestedNodeId: string = '';
  @State private pendingNodeId: string = '';
  @State private pendingTestNodeId: string = '';
  @State private nodeOperationBusy: boolean = false;
  @State private nodePreferenceSaving: boolean = false;
  @State private nodeBatchTesting: boolean = false;
  @State private nodeBatchTimedOut: boolean = false;
  @State private nodeBatchTotal: number = 0;
  @State private nodeStatus: string = '';
  private nodeProfileKey: string = '';
  @State private activePanelType: PanelType = 'direct';
  @State private coreSettings: CoreSettings = DEFAULT_CORE_SETTINGS;
  @State private coreSettingsReady: boolean = false;
  @State private coreSettingsBusy: boolean = false;
  @State private coreSettingsStatus: string = '正在读取设置。';
  private coreSettingsStore: CoreSettingsStore | undefined;
  private nodeRequest: NodeRequest | undefined;
  private nodeClient: VpnControlClient | undefined;
  private nodeStatusReading: boolean = false;
  private nodeTelemetry: NodeStatus | undefined;
  private nodeBatchAckDeadline: number = 0;
  private importSheetClosing: boolean = false;
  private pendingImportSource: 'file' | 'qr' | undefined;
  private tabsController: TabsController = new TabsController();
  @StorageProp(CLASHIC_BP_KEY) private breakpoint: ClashicBreakpoint = 'sm';
  @StorageProp(CLASHIC_TOP_INSET_KEY) private topInset: number = 0;
  @StorageProp(CLASHIC_BOTTOM_INSET_KEY) private bottomInset: number = 0;
  private tabMaterial: uiMaterial.ImmersiveMaterial = createFloatingBarMaterial();
  private sidebarMaterial: uiMaterial.ImmersiveMaterial = createSidebarMaterial();
  private cardMaterial: uiMaterial.ImmersiveMaterial = createCardMaterial();
  private heroMaterial: uiMaterial.ImmersiveMaterial = createHeroMaterial();
  private regionStore: RegionPreferenceStore | undefined;
  private listenerStore: ListenerConsentStore | undefined;
  private disabledRegions: RegionId[] = [];
  private regionSignalToken: number = 0;
  private currentNodes: NamedNode[] = [];
  private pageActive: boolean = true;
  private pageGeneration: number = 0;
  private workflow: ConfigInspectionWorkflow = new ConfigInspectionWorkflow();
  private savedProfileInspection: SavedProfileInspection = new SavedProfileInspection();
  private saveWorkflow: ConfigSaveWorkflow = new ConfigSaveWorkflow(new ConfigInspectionWorkflow());
  private vpnPanel: VpnPanelController | undefined;
  private vpnPollingCallback: (() => void) | undefined;
  private profileRegistry: ProfileRegistry | undefined;
  private profileManager: ProfileManager | undefined;
  private subscriptionDownloader: SubscriptionDownloader | undefined;
  private profileMigration: ProfileMigration | undefined;
  private readmeAccountStore: ReadmeAccountStore | undefined;
  @State private readmeAccounts: ReadmePanelAccount[] = [];
  @State private trafficMap: Record<string, TrafficInfo | undefined> = {};
  @State private refreshingProfileId: string = '';
  private selfCheckDone: boolean = false;

  aboutToAppear(): void {
    this.pageActive = true;
    this.startupBusy = true;
    this.savedProfileReady = false;
    this.healthGroup = NO_HEALTH_GROUP;
    this.configStatus = '正在载入已保存的配置。';
    this.vpnPreparationStatus = '';
    this.bindVpnPanel();
    const generation = this.pageGeneration;
    this.vpnPollingCallback = (): void => {
      if (!this.pageActive || this.pageGeneration !== generation || this.vpnPanel === undefined) return;
      void this.refreshVpnPanel(generation);
    };
    registerVpnUiPolling(this.vpnPollingCallback);
    void this.reattachLiveVpnSession();
    void this.loadListenerConsent();
    void initializeRegionAndProfile(
      async (): Promise<boolean> => this.loadRegionSettings(),
      async (): Promise<void> => { await this.restoreProfiles(); },
      (): boolean => this.pageActive && this.pageGeneration === generation
    ).catch((): void => {}).finally((): void => {
      if (this.pageActive && this.pageGeneration === generation) {
        this.startupBusy = false;
        if (!this.regionSettingsReady) this.configStatus = '请重新载入已保存配置。';
      }
    });
    if (this.saveMayHaveCompleted) this.saveStatus = '保存状态尚未确认，请重新检查后再操作。';
  }

  private async loadListenerConsent(): Promise<void> {
    const generation = this.pageGeneration;
    let store: ListenerConsentStore | undefined;
    this.listenerConsentReady = false;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      store = await getListenerConsentStore(context);
      const value = await store.load();
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.listenerStore = store;
      this.listenerConsent = value;
      this.listenerConsentReady = !store.lockedForStart;
      this.listenerConsentStatus = store.lockedForStart ? '请在确认停止连接后更改此选择。' :
        (value ? '仅 VPN 模式已开启。' : '仅 VPN 模式未开启。');
      this.updateVpnPanel();
    } catch (_) {
      if (store !== undefined) { try { await invalidateListenerConsentStore(store); } catch (_) {} }
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.listenerStore = store !== undefined && store.lockedForStart ? store : undefined;
      this.listenerConsentReady = false;
      this.listenerConsentStatus = store !== undefined && store.lockedForStart ?
        '请在确认停止连接后更改此选择。' : '无法读取该选择，请重新打开应用。';
      this.updateVpnPanel();
    }
  }

  private async updateListenerConsent(value: boolean): Promise<void> {
    if (!this.listenerConsentReady || this.listenerConsentBusy || !this.connectionSettingsEditable() ||
      this.listenerStore === undefined) return;
    const generation = this.pageGeneration;
    const store = this.listenerStore;
    this.listenerConsentBusy = true;
    try {
      const saved = await store.setApproved(value);
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.listenerConsent = saved;
      this.listenerConsentStatus = saved ? '仅 VPN 模式已开启。' : '仅 VPN 模式未开启。';
      this.vpnPreparationStatus = '';
    } catch (_) {
      if (store.lockedForStart) {
        if (this.pageActive && this.pageGeneration === generation) {
          this.listenerConsentReady = false;
          this.listenerConsentStatus = '请在确认停止连接后更改此选择。';
        }
        return;
      }
      try { await invalidateListenerConsentStore(store); } catch (_) {}
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.listenerStore = undefined;
      this.listenerConsentReady = false;
      this.listenerConsentStatus = '保存状态未确认，请重新打开应用检查。';
    } finally { this.listenerConsentBusy = false; }
  }
  /** Settings apply to the next connection; editing stays open while the VPN
   * runs because the overlay is patched at launch, not live. */
  private async updateCoreSettings(next: CoreSettings): Promise<void> {
    const store = this.coreSettingsStore;
    if (store === undefined || this.coreSettingsBusy) return;
    const generation = this.pageGeneration;
    this.coreSettingsBusy = true;
    try {
      const saved = await store.save(next);
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.coreSettings = saved;
      this.coreSettingsStatus = '已保存，将在下次连接时生效。';
    } catch (_) {
      if (this.pageActive && this.pageGeneration === generation) {
        this.coreSettingsStatus = '设置未保存，请重试。';
      }
    } finally { this.coreSettingsBusy = false; }
  }

  aboutToDisappear(): void {
    this.pageActive = false; this.pageGeneration++; this.workflow.cancel(); this.savedProfileInspection.cancel(); this.saveWorkflow.cancel();
    this.cancelPendingSelfRepair();
    this.vpnRepairBusy = false;
    this.vpnPanel?.cancelUndispatched();
    this.savedProfileReady = false;
    this.vpnStartInFlight = false;
    if (this.vpnPollingCallback !== undefined) { unregisterVpnUiPolling(this.vpnPollingCallback); this.vpnPollingCallback = undefined; }
    this.pendingImportSource = undefined;
    this.importSheetVisible = false;
    this.urlDraft = '';
    this.resetNodeProfile('');
    this.nodeClient = undefined;
    this.currentNodes = []; this.regionGroups = [];
    if (this.saveWorkflow.commitInProgress) this.saveMayHaveCompleted = true;
  }

  private ensureControlReady(): void {
    try {
      if (!ClashicControlClient.hasConfiguredAdapters()) {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const filesDir = context.getApplicationContext().filesDir;
        ClashicControlClient.configureAdapters(new OhosStorageBackend(filesDir), new OhosHttpTransport());
        ClashicControlClient.init(filesDir);
        hilog.info(0x0000, 'ClashicCB', '[ClashicCB] lazy-initialized control plane for %{public}s', filesDir);
      }
    } catch (error) {
      const msg = error instanceof Error ? error.message : String(error);
      hilog.error(0x0000, 'ClashicCB', '[ClashicCB] ensureControlReady failed: %{public}s', msg);
    }
  }

  private async refreshProfileList(): Promise<void> {
    const generation = this.pageGeneration;
    this.ensureControlReady();
    if (ClashicControlClient.isAvailable()) {
      const snap = ClashicControlClient.getSnapshot();
      if (!this.pageActive || this.pageGeneration !== generation) return;
      const rawProfiles = Array.isArray(snap.profiles) ? snap.profiles : [];
      const activeId = snap.activeProfileId ?? snap.selectedProfileId ?? '';
      const list: SubscriptionProfile[] = rawProfiles.map((dto): SubscriptionProfile => ({
        id: dto.id,
        name: dto.name,
        url: dto.sourceUrl,
        panelType: dto.panelType === 'V2Board' ? 'V2Board' : (dto.panelType === 'SSPanel' ? 'SSPanel' : (dto.sourceKind === 'file' ? 'file' : (dto.sourceUrl.length > 0 ? 'direct' : 'qr'))),
        active: dto.id === activeId,
        createdAt: dto.updatedAtMs,
        updatedAt: dto.updatedAtMs
      }));
      const map: Record<string, TrafficInfo | undefined> = {};
      for (const dto of rawProfiles) {
        if (dto.traffic !== null) {
          map[dto.id] = {
            upload: dto.traffic.upload,
            download: dto.traffic.download,
            total: dto.traffic.total,
            expire: dto.traffic.expire,
            fetchedAt: dto.updatedAtMs,
            available: true
          };
        }
      }
      this.profileList = [...list];
      this.trafficMap = map;
      this.savedProfileReady = list.length > 0;
      this.profileListReady = true;
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] refreshProfileList count=%{public}d active=%{public}s', list.length, activeId);
      if (snap.lastError !== null && list.length === 0) {
        this.saveStatus = formatControlError(snap.lastError);
      }
      return;
    }
    if (this.profileManager === undefined) return;
    try {
      const list = await this.profileManager.listConfigs();
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.profileList = list;
      const map: Record<string, TrafficInfo | undefined> = {};
      for (const profile of list) {
        map[profile.id] = await this.profileManager.getTraffic(profile.id);
      }
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.trafficMap = map;
      this.profileListReady = true;
    } catch (_) {
      if (this.pageActive && this.pageGeneration === generation) this.profileListReady = true;
    }
  }

  private async restoreProfiles(): Promise<void> {
    const generation = this.pageGeneration;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const appFilesDir = context.getApplicationContext().filesDir;
      this.profileRegistry = new ProfileRegistry(appFilesDir, context, (storageKey: string): VaultTransaction =>
        new VaultTransaction(new HarmonyVaultFiles(appFilesDir, 'profiles/' + storageKey),
          new HuksCipher('profile:' + storageKey)));
      const client: VpnPanelClient | undefined = this.nodeClient;
      this.profileManager = client === undefined ? undefined :
        new ProfileManager(this.profileRegistry, client, this.workflow);
      this.subscriptionDownloader = new SubscriptionDownloader(new TrafficInfoParser());
      this.profileMigration = new ProfileMigration(this.profileRegistry,
        new VaultTransaction(new HarmonyVaultFiles(appFilesDir, 'profile'), new HuksCipher('profile')));
      this.readmeAccountStore = new ReadmeAccountStore(
        new VaultTransaction(new HarmonyVaultFiles(appFilesDir, 'readme-accounts'), new HuksCipher('readme')));
      this.readmeAccounts = await this.readmeAccountStore.list();
      // Settings are a convenience overlay: a read failure must not fail the
      // config restore, so it is contained here.
      try {
        this.coreSettingsStore = await getCoreSettingsStore(context);
        const settings = await this.coreSettingsStore.load();
        if (!this.pageActive || this.pageGeneration !== generation) return;
        this.coreSettings = settings;
        this.coreSettingsReady = true;
        this.coreSettingsStatus = '';
      } catch (_) {
        if (!this.pageActive || this.pageGeneration !== generation) return;
        this.coreSettingsReady = false;
        this.coreSettingsStatus = '无法读取设置，请重新打开应用。';
      }
      const migration = await this.profileMigration.migrate();
      if (!this.pageActive || this.pageGeneration !== generation) return;
      if (migration.status === 'failed') {
        this.configStatus = '配置迁移未完成，请重新导入配置。';
        this.profileListReady = true;
        this.savedProfileReady = false;
        return;
      }
      await this.refreshProfileList();
      if (!this.pageActive || this.pageGeneration !== generation) return;
      const manager = this.profileManager;
      const active = manager === undefined ? undefined : await manager.getActiveConfig();
      if (active === undefined) {
        this.savedProfileReady = false;
        this.activePanelType = 'direct';
        this.healthGroup = NO_HEALTH_GROUP;
        this.nodeCount = 0; this.groupCount = 0; this.ruleCount = 0;
        this.currentNodes = []; this.regionGroups = [];
        this.configStatus = '暂无可用配置。';
        this.saveStatus = '';
        return;
      }
      this.activePanelType = active.panelType;
      const content = manager === undefined ? undefined : await manager.getContent(active.id);
      if (content === undefined) {
        this.savedProfileReady = false;
        this.configStatus = '暂无可用配置。';
        this.saveStatus = '';
        return;
      }
      try {
        const result = await this.checkBytes(content);
        if (!this.pageActive || this.pageGeneration !== generation) return;
        this.showSavedInspection(result);
        this.saveStatus = '';
      } finally { content.fill(0); }
    } catch (error) {
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.configStatus = `配置载入失败：${error instanceof Error ? error.message : String(error)}`;
      this.profileListReady = true;
      this.savedProfileReady = false;
    }
  }

  /** Keep the single-slot VPN vault aligned with the selected profile: the
   * extension reads that vault, while the profile list stores per-profile
   * copies. A failure keeps the switch but VPN start reports its own error. */
  private async mirrorActiveProfileToVpnVault(): Promise<void> {
    const manager = this.profileManager;
    if (manager === undefined) return;
    let content: Uint8Array | undefined;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const filesDir = context.getApplicationContext().filesDir;
    const lock = new AppVaultLock(filesDir);
    let saved: boolean = false;
    try {
      const active = await manager.getActiveConfig();
      if (active === undefined) return;
      content = await manager.getContent(active.id);
      if (content === undefined) return;
      if (!await lock.acquire()) return;
      const store = new VaultTransaction(new HarmonyVaultFiles(filesDir, 'profile'), new HuksCipher('profile'));
      saved = (await store.save(content)).status === 'saved';
    } catch (error) {
      console.error(`vpn vault mirror failed: ${error instanceof Error ? error.message : String(error)}`);
    } finally {
      if (content !== undefined) content.fill(0);
      try { await lock.release(); } catch (_) { /* best effort */ }
    }
    if (!saved) console.error('vpn vault mirror was not saved');
  }

  private async onProfileRefresh(id: string): Promise<void> {
    this.ensureControlReady();
    if (ClashicControlClient.isAvailable()) {
      if (this.refreshingProfileId !== '' || this.configBusy) {
        this.showImportFeedback('正在执行其他操作，请稍候再刷新。');
        return;
      }
      const generation = this.pageGeneration;
      this.configBusy = true;
      this.refreshingProfileId = id;
      this.saveStatus = '正在刷新订阅……';
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] onProfileRefresh start id=%{public}s', id);
      try {
        const res = await ClashicControlClient.refreshProfileAsync(id);
        hilog.info(0x0000, 'ClashicCB', '[ClashicCB] onProfileRefresh ok=%{public}s err=%{public}s',
          String(res.ok), res.error ? res.error.code : '');
        if (!this.pageActive || this.pageGeneration !== generation) return;
        if (res.ok) {
          await this.refreshProfileList();
          this.showImportFeedback(`刷新成功（${res.byteSize ?? 0} B，重定向 ${res.redirectCount ?? 0} 次）。`);
        } else {
          this.showImportFeedback(`刷新失败，已保留旧配置：${formatControlError(res.error)}`);
        }
      } catch (error) {
        this.showImportFeedback(`刷新失败，已保留旧配置：${error instanceof Error ? error.message : String(error)}`);
      } finally {
        this.refreshingProfileId = '';
        this.configBusy = false;
      }
      return;
    }
    const manager = this.profileManager;
    const downloader = this.subscriptionDownloader;
    if (manager === undefined || downloader === undefined) return;
    if (this.refreshingProfileId !== '' || this.configBusy) return;
    const generation = this.pageGeneration;
    this.configBusy = true;
    this.refreshingProfileId = id;
    this.saveStatus = '正在刷新订阅……';
    let message = '刷新失败，已保留旧配置。';
    try {
      const outcome = await refreshSubscriptionProfile(id, {
        getProfile: async (profileId: string): Promise<RefreshProfileRef | undefined> => {
          const list = await manager.listConfigs();
          const found = list.find((p): boolean => p.id === profileId);
          return found === undefined ? undefined : { id: found.id, url: found.url, active: found.active };
        },
        download: async (url: string): Promise<RefreshDownloadOutcome> => {
          return await downloader.download(url, true);
        },
        saveRefreshed: async (
          profileId: string,
          data: Uint8Array,
          traffic: RefreshTrafficLike | undefined
        ): Promise<RefreshSaveOutcome> => {
          return await manager.refreshConfig(profileId, data, traffic);
        },
        mirrorActiveToVault: async (): Promise<void> => {
          await this.mirrorActiveProfileToVpnVault();
        },
        reloadDisplay: async (): Promise<void> => {
          if (!this.pageActive || this.pageGeneration !== generation) return;
          await this.refreshProfileList();
          await this.loadActiveForDisplay();
        }
      });
      if (!this.pageActive || this.pageGeneration !== generation) return;
      message = outcome.message;
    } catch (error) {
      console.error(`profile refresh failed: ${error instanceof Error ? error.message : String(error)}`);
      message = `刷新失败，已保留旧配置：${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.refreshingProfileId = '';
      this.configBusy = false;
      if (this.pageActive && this.pageGeneration === generation) {
        this.saveStatus = message;
        this.updateVpnPanel();
      }
    }
  }

  private async onProfileSwitch(id: string): Promise<void> {
    this.ensureControlReady();
    if (ClashicControlClient.isAvailable()) {
      const generation = this.pageGeneration;
      this.configBusy = true;
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] onProfileSwitch start id=%{public}s', id);
      try {
        ClashicControlClient.cancelDelayTests();
        const res = ClashicControlClient.switchProfile(id, true, true);
        hilog.info(0x0000, 'ClashicCB', '[ClashicCB] onProfileSwitch ok=%{public}s state=%{public}s err=%{public}s',
          String(res.ok), res.state, res.error ? res.error.code : '');
        if (!this.pageActive || this.pageGeneration !== generation) return;
        await this.refreshProfileList();
        if (res.ok) {
          this.showImportFeedback(res.usedHotReload ? '已热切换活动配置。' : '已切换活动配置。');
        } else if (res.rolledBack) {
          this.showImportFeedback(`切换失败，已回滚旧配置：${formatControlError(res.error)}`);
        } else {
          this.showImportFeedback(`切换失败：${formatControlError(res.error)}`);
        }
      } catch (error) {
        this.showImportFeedback(`切换失败：${error instanceof Error ? error.message : String(error)}`);
      } finally {
        this.configBusy = false;
      }
      return;
    }
    if (this.profileManager === undefined) return;
    const generation = this.pageGeneration;
    this.configBusy = true;
    let message = '';
    try {
      const result = await this.profileManager.switchActive(id);
      if (!this.pageActive || this.pageGeneration !== generation) return;
      switch (result.status) {
        case 'switched':
          message = '已切换活动配置。';
          await this.mirrorActiveProfileToVpnVault();
          await this.refreshProfileList();
          await this.loadActiveForDisplay();
          break;
        case 'vpn-connected':
          message = '请先停止 VPN 后再切换配置。';
          break;
        default:
          message = '配置不存在。';
          break;
      }
    } catch (error) {
      console.error(`profile switch failed: ${error instanceof Error ? error.message : String(error)}`);
      message = `切换失败：${error instanceof Error ? error.message : String(error)}`;
    } finally {
      this.configBusy = false;
      if (this.pageActive && this.pageGeneration === generation) {
        this.saveStatus = message;
        this.updateVpnPanel();
      }
    }
  }

  private async onProfileDelete(id: string): Promise<void> {
    this.ensureControlReady();
    if (ClashicControlClient.isAvailable()) {
      const generation = this.pageGeneration;
      this.configBusy = true;
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] onProfileDelete start id=%{public}s', id);
      try {
        const res = ClashicControlClient.deleteProfile(id);
        hilog.info(0x0000, 'ClashicCB', '[ClashicCB] onProfileDelete ok=%{public}s err=%{public}s',
          String(res.ok), res.error ? res.error.code : '');
        if (!this.pageActive || this.pageGeneration !== generation) return;
        await this.refreshProfileList();
        this.showImportFeedback(res.ok ? '已删除配置。' : `删除失败：${formatControlError(res.error)}`);
      } catch (error) {
        this.showImportFeedback(`删除失败：${error instanceof Error ? error.message : String(error)}`);
      } finally {
        this.configBusy = false;
      }
      return;
    }
    if (this.profileManager === undefined) return;
    const generation = this.pageGeneration;
    this.configBusy = true;
    let message = '';
    try {
      const result = await this.profileManager.deleteConfig(id);
      if (!this.pageActive || this.pageGeneration !== generation) return;
      switch (result.status) {
        case 'deleted':
          message = '已删除配置。';
          await this.refreshProfileList();
          await this.loadActiveForDisplay();
          break;
        case 'protected':
          message = '请先停止 VPN 后再删除活动配置。';
          break;
        default:
          message = '配置不存在。';
          break;
      }
    } catch (_) {
      message = '删除失败，请重试。';
    } finally {
      this.configBusy = false;
      if (this.pageActive && this.pageGeneration === generation) {
        this.saveStatus = message;
        this.updateVpnPanel();
      }
    }
  }

  private async loadActiveForDisplay(): Promise<'loaded' | 'missing' | 'stale'> {
    if (this.profileManager === undefined) return 'missing';
    const generation = this.pageGeneration;
    const active = await this.profileManager.getActiveConfig();
    if (!this.pageActive || this.pageGeneration !== generation) return 'stale';
    if (active === undefined) {
      this.savedProfileReady = false;
      this.activePanelType = 'direct';
      this.healthGroup = NO_HEALTH_GROUP;
      this.nodeCount = 0; this.groupCount = 0; this.ruleCount = 0;
      this.currentNodes = []; this.regionGroups = [];
      this.configStatus = '暂无可用配置。';
      return 'missing';
    }
    this.activePanelType = active.panelType;
    const content = await this.profileManager.getContent(active.id);
    if (!this.pageActive || this.pageGeneration !== generation) return 'stale';
    if (content === undefined) {
      this.savedProfileReady = false;
      this.configStatus = '暂无可用配置。';
      return 'missing';
    }
    try {
      const result = await this.checkBytes(content);
      if (!this.pageActive || this.pageGeneration !== generation) return 'stale';
      this.showSavedInspection(result);
    } finally { content.fill(0); }
    return 'loaded';
  }

  private async importConfigContent(content: Uint8Array, url: string, panelType: PanelType, name: string,
    traffic: TrafficInfo | undefined): Promise<void> {
    if (this.profileManager === undefined) return;
    const generation = this.pageGeneration;
    this.configBusy = true;
    this.saveStatus = '正在保存配置……';
    let message = '保存状态未确认，请重新检查后再操作。';
    try {
      const result = await this.profileManager.importConfig(content, url, panelType, name, traffic);
      if (!this.pageActive || this.pageGeneration !== generation) return;
      switch (result.status) {
        case 'saved':
          message = '已保存配置。';
          this.saveMayHaveCompleted = false;
          await this.mirrorActiveProfileToVpnVault();
          await this.refreshProfileList();
          await this.loadActiveForDisplay();
          break;
        case 'too-large':
          message = '超过 48 KiB，未保存。';
          break;
        case 'invalid-content':
          message = '配置 YAML 无法解析，未保存。';
          break;
        case 'storage-full':
          message = '存储已满，请先删除已有配置后再导入。';
          break;
        case 'uncertain':
          message = '保存状态未确认，请重新检查后再操作。';
          break;
      }
    } catch (_) {
      message = '导入不可用，未确认保存状态。';
    } finally {
      this.configBusy = false;
      if (this.pageActive && this.pageGeneration === generation) this.saveStatus = message;
    }
  }

  private async readFileBytes(context: common.UIAbilityContext): Promise<Uint8Array | undefined> {
    const filePicker = new OhosFilePickerAdapter(context);
    return await filePicker.pickAndReadBytes(MAX_PROFILE_IMPORT_BYTES);
  }

  private bindVpnPanel(): void {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const client = getVpnControlClient(context);
      this.nodeClient = client;
      this.vpnPanel = new VpnPanelController({ client,
        dispatchAllowed: (): boolean => vpnControlDispatchAvailable(),
        startWithSavedChoice: async (groupIndex: number, timeoutMs: number, isCurrent: () => boolean) =>
          startWithSavedListenerChoice(context, groupIndex, timeoutMs, isCurrent) });
      this.updateVpnPanel();
    } catch (_) {
      this.vpnPanel = undefined;
      this.nodeClient = undefined;
      this.vpnPhase = 'unverified';
      this.vpnCanStop = false;
    }
  }

  private updateVpnPanel(): void {
    this.vpnRecovering = this.nodeClient?.recoveryPending === true;
    if (this.vpnPanel === undefined) {
      this.vpnPhase = 'unverified';
      this.vpnCanStop = false;
      this.reconcileVpnKeepAlive();
      return;
    }
    this.vpnPhase = this.vpnPanel.phase;
    this.vpnCanStop = this.vpnPanel.canStop();
    this.reconcileVpnKeepAlive();
    if (this.vpnPhase !== 'reported-active') {
      this.activeNodeConfirmed = false;
      this.activeManualNodeId = '';
      this.nodeStartupPending = false;
      this.nodeTelemetry = undefined;
      if (this.nodeBatchTesting) this.nodeStatus = '测速已随 VPN 停止。';
      if (this.nodeRequest !== undefined || this.nodeBatchTesting) this.finishNodeRequest();
    }
    const store = this.listenerStore;
    if (store !== undefined && store.lockedForStart) {
      if (this.vpnPanel.releaseListenerChoice(store)) {
        void this.loadListenerConsent();
      } else {
        this.listenerConsentReady = false;
        this.listenerConsentStatus = '请在确认停止连接后更改此选择。';
      }
    }
    this.driveSelfRepair();
  }

  private reconcileVpnKeepAlive(): void {
    const hold: boolean = this.vpnPhase === 'starting' || this.vpnPhase === 'reported-active' ||
      this.vpnPhase === 'stopping' || this.vpnPhase === 'uncertain' ||
      this.vpnRepairPending || this.vpnRepairBusy;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      requestVpnKeepAlive(context, hold);
    } catch (_) { /* keep-alive is best-effort */ }
  }

  private async refreshVpnPanel(generation: number): Promise<void> {
    const panel = this.vpnPanel;
    if (panel === undefined) return;
    await panel.refresh();
    if (this.pageActive && this.pageGeneration === generation && this.vpnPanel === panel) {
      this.updateVpnPanel();
      if (this.vpnPhase === 'reported-active') void this.refreshNodeRuntime(generation);
    }
  }

  private resetNodeProfile(profile: string): void {
    this.nodeProfileKey = profile;
    this.nodeReadings = profile === '' ? [] : this.currentNodes.map((node: NamedNode): ClashicNodeReading =>
      ({ id: node.id, state: 'untested', selectable: true }));
    this.activeNodeId = '';
    this.activeNodeConfirmed = false;
    this.activeManualNodeId = '';
    this.nodeStartupPending = false;
    this.requestedNodeId = '';
    this.nodeStatus = '';
    this.nodeTelemetry = undefined;
    this.nodeBatchTotal = 0;
    this.finishNodeRequest();
  }

  private async loadNodePreference(profile: string, generation: number): Promise<void> {
    this.nodeOperationBusy = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const stored = await makeSelectorJournal(context).read(profile);
      if (!this.pageActive || this.pageGeneration !== generation || this.nodeProfileKey !== profile) return;
      const choice = stored.entries?.find(entry => entry.group === NODE_SELECTION_KEY)?.selected;
      if (choice && this.currentNodes.some((node: NamedNode): boolean => node.id === choice)) this.requestedNodeId = choice;
    } catch (_) { /* the default selection remains automatic */ }
    finally {
      if (this.pageGeneration === generation && this.nodeProfileKey === profile) this.nodeOperationBusy = false;
    }
  }

  private nodeChoiceAvailable(): boolean {
    return this.savedProfileReady && validNodeProfile(this.nodeProfileKey) && !this.startupBusy &&
      !this.configBusy && !this.regionSettingsBusy && !this.vpnStartInFlight && !this.nodeWorkBusy() && !this.nodeBatchTesting &&
      (this.vpnPhase === 'reported-active' ? this.activeNodeConfirmed : this.connectionSettingsEditable());
  }

  /** A profile fetched through a README panel login picks its node itself:
   * after batch testing the app switches to the lowest-latency node and the
   * manual selection controls stay hidden for it. */
  private panelProfileActive(): boolean {
    return this.activePanelType === 'V2Board' || this.activePanelType === 'SSPanel';
  }

  /** The lowest measured, selectable node id, or '' when none measured. */
  private lowestLatencySelectableNodeId(): string {
    let best = '';
    let bestDelay = -1;
    for (const reading of this.nodeReadings) {
      if (reading.state !== 'measured' || !reading.selectable) continue;
      const delay = reading.delayMs ?? -1;
      if (delay < 0) continue;
      if (bestDelay < 0 || delay < bestDelay) {
        bestDelay = delay;
        best = reading.id;
      }
    }
    return best;
  }

  private nodeWorkBusy(): boolean {
    return this.nodeOperationBusy || this.nodePreferenceSaving;
  }

  private isCurrentNodeProfile(profile: string, generation: number): boolean {
    return this.pageActive && this.pageGeneration === generation && this.nodeProfileKey === profile;
  }

  private isCurrentNodeSession(profile: string, generation: number, session: string | undefined): boolean {
    return this.isCurrentNodeProfile(profile, generation) && this.vpnPhase === 'reported-active' &&
      this.nodeClient?.currentId === session;
  }

  private nodeProbeAvailable(): boolean {
    return this.vpnPhase === 'reported-active' && !this.nodeStartupPending && this.nodeChoiceAvailable();
  }

  private finishNodeRequest(): void {
    this.nodeRequest = undefined;
    this.pendingNodeId = '';
    this.pendingTestNodeId = '';
    this.nodeOperationBusy = false;
    this.clearNodeBatch();
  }

  private clearNodeBatch(): void {
    this.nodeBatchTesting = false;
    this.nodeBatchTimedOut = false;
    this.nodeBatchAckDeadline = 0;
  }

  private async saveNodePreference(profile: string, selected: string): Promise<NodePreferenceSaveStatus> {
    this.nodePreferenceSaving = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const journal = makeSelectorJournal(context);
      const result = await journal.set(profile, NODE_SELECTION_KEY, selected);
      if (result === 'saved') return 'saved';
      if (result !== 'uncertain') return 'failed';
      const stored = await journal.read(profile);
      if (stored.status === 'unavailable') return 'unconfirmed';
      const verified = stored.entries?.find(entry => entry.group === NODE_SELECTION_KEY)?.selected ?? '';
      return verified === selected ? 'saved' : 'failed';
    } catch (_) { return 'unconfirmed'; }
    finally { this.nodePreferenceSaving = false; }
  }

  private async changeNode(operation: number, id: string): Promise<void> {
    const probing = operation === NODE_PROBE || operation === NODE_PROBE_ALL;
    if (probing ? !this.nodeProbeAvailable() : !this.nodeChoiceAvailable()) return;
    const named = operation === NODE_PROBE || operation === NODE_SELECT;
    const index = named ? this.currentNodes.findIndex((node: NamedNode): boolean => node.id === id) : -1;
    if (named && (index < 0 || !this.regionGroups.some((group: RegionGroup): boolean =>
      group.enabled && group.nodes.some((node: NamedNode): boolean => node.id === id)))) return;
    if (operation === NODE_PROBE_ALL) {
      const total = this.nodeReadings.filter((node: ClashicNodeReading): boolean => node.state !== 'disabled').length;
      if (total === 0) {
        this.nodeStatus = '没有已启用的节点可测速。';
        return;
      }
      this.nodeBatchTotal = total;
      this.nodeBatchTesting = true;
    }
    const profile = this.nodeProfileKey;
    const generation = this.pageGeneration;
    this.nodeOperationBusy = true;
    this.nodeStatus = '';
    if (operation === NODE_PROBE) this.pendingTestNodeId = id;
    else this.pendingNodeId = id;

    if (this.vpnPhase !== 'reported-active') {
      const result = await this.saveNodePreference(profile, id);
      if (this.isCurrentNodeProfile(profile, generation)) {
        if (result === 'saved') this.requestedNodeId = id;
        this.nodeStatus = result === 'saved' ? (id === '' ? '下次连接使用自动选择。' : '下次连接优先使用已选节点。') :
          (result === 'unconfirmed' ? '节点选择保存状态尚未确认。' : '节点选择保存失败，请重试。');
        this.finishNodeRequest();
      }
      return;
    }

    const session = this.nodeClient?.currentId;
    let request: NodeRequest | undefined;
    try {
      if (session === undefined) throw new Error('node session unavailable');
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      request = { session, profile, id: util.generateRandomUUID().replace(/-/g, '').toLowerCase(),
        operation, index, expires: Date.now() + NODE_REQUEST_WINDOW_MS };
      this.nodeRequest = request;
      this.nodeStatus = operation === NODE_PROBE_ALL ? '' :
        (operation === NODE_PROBE ? '正在测量节点延迟…' : '正在应用节点选择…');
      await writeNodeRequest(context, request);
    } catch (_) {
      if (this.isCurrentNodeSession(profile, generation, session) && this.nodeRequest === request) {
        this.nodeStatus = '节点操作未能提交，请重试。';
        this.finishNodeRequest();
      }
    }
  }

  private nodeResultDeadline(request: NodeRequest): number {
    return request.expires + (request.operation === NODE_PROBE_ALL ? NODE_BATCH_RESULT_WINDOW_MS : 0);
  }

  private async refreshNodeRuntime(generation: number): Promise<void> {
    const session = this.nodeClient?.currentId;
    const profile = this.nodeProfileKey;
    if (this.nodeStatusReading || session === undefined || !validNodeProfile(profile)) return;
    this.nodeStatusReading = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const status: NodeStatus | undefined = await readNodeStatus(context);
      if (!this.isCurrentNodeSession(profile, generation, session)) return;
      const pending = this.nodeRequest;
      if (status !== undefined && status.session === session && status.profile === profile &&
        status.delays.length === this.currentNodes.length) {
        const previous = this.nodeTelemetry;
        if (previous === undefined || !sameNodeReadings(previous, status)) {
          this.nodeReadings = this.currentNodes.map((node: NamedNode, index: number): ClashicNodeReading => {
            const delay = status.delays[index];
            const selectable = status.selectable[index] === '1';
            if (delay >= 0) return { id: node.id, state: 'measured', delayMs: delay, selectable };
            if (delay === NODE_DISABLED) return { id: node.id, state: 'disabled', selectable: false };
            if (delay === NODE_UNREACHABLE) return { id: node.id, state: 'unreachable', selectable };
            return { id: node.id, state: 'untested', selectable };
          });
        }
        this.nodeTelemetry = status;
        if (previous === undefined || previous.effective !== status.effective || previous.manual !== status.manual ||
          previous.startupPending !== status.startupPending) {
          this.activeNodeId = status.effective >= 0 ? this.currentNodes[status.effective].id : '';
          this.activeManualNodeId = status.manual >= 0 ? this.currentNodes[status.manual].id : '';
          this.nodeStartupPending = status.startupPending === true;
          this.activeNodeConfirmed = true;
        }
        if (status.result === 3 && (pending === undefined || pending.id === status.request)) {
          if (!this.nodeBatchTesting) {
            this.nodeBatchTesting = true;
            this.nodeBatchTotal = status.delays.filter((delay: number): boolean => delay !== NODE_DISABLED).length;
          }
          if (this.nodeBatchAckDeadline === 0) {
            this.nodeBatchAckDeadline = pending === undefined ? Date.now() + NODE_BATCH_RESULT_WINDOW_MS :
              this.nodeResultDeadline(pending);
          }
          this.nodeBatchTimedOut = Date.now() > this.nodeBatchAckDeadline;
          return;
        }
        if (this.nodeBatchTesting && pending?.operation !== NODE_PROBE_ALL) this.clearNodeBatch();
        if (pending !== undefined && pending.id === status.request) {
          let autoSelectId = '';
          if (pending.operation === NODE_PROBE_ALL) {
            if (status.result === 1) {
              const available = status.delays.filter((delay: number): boolean => delay >= 0).length;
              this.nodeStatus = `测速完成，${available}/${this.nodeBatchTotal} 个节点可用。`;
              // Panel profiles pick their node themselves: switch to the
              // lowest-latency selectable node without asking the user.
              if (this.panelProfileActive()) {
                const candidate = this.lowestLatencySelectableNodeId();
                if (candidate.length > 0 && candidate !== this.activeNodeId) autoSelectId = candidate;
              }
            } else {
              this.nodeStatus = '全部测速未完成，请重试。';
            }
          } else if (status.result !== 1 || (pending.operation !== NODE_PROBE && status.manual !== pending.index)) {
            this.nodeStatus = pending.operation === NODE_PROBE ? '测速暂不可用。' : '无法切换到该节点，当前选择未变。';
          } else if (pending.operation === NODE_PROBE) {
            this.nodeStatus = status.delays[pending.index] >= 0 ? '延迟已更新。' : '该节点本次测速未成功。';
          } else {
            const choice = status.manual < 0 ? '' : this.currentNodes[status.manual].id;
            const result = await this.saveNodePreference(profile, choice);
            if (result === 'saved' && this.isCurrentNodeProfile(profile, generation)) this.requestedNodeId = choice;
            if (!this.isCurrentNodeSession(profile, generation, session) || this.nodeRequest !== pending) return;
            this.nodeStatus = result === 'saved' ? (choice === '' ? '已恢复自动选择。' : '新代理连接将使用已选节点。') :
              (result === 'unconfirmed' ? '本次选择已应用，保存状态尚未确认。' : '本次选择已应用，未保存到下次连接。');
          }
          if (this.nodeRequest === pending) this.finishNodeRequest();
          if (autoSelectId.length > 0) void this.changeNode(NODE_SELECT, autoSelectId);
          return;
        }
      }
      if (pending !== undefined && Date.now() > this.nodeResultDeadline(pending)) {
        this.nodeStatus = '操作响应超时，请查看当前节点后重试。';
        this.finishNodeRequest();
      }
    } catch (_) {
      if (this.nodeRequest !== undefined && Date.now() > this.nodeResultDeadline(this.nodeRequest) &&
        this.isCurrentNodeSession(profile, generation, session)) {
        this.nodeStatus = '暂无法读取节点操作结果，请重试。';
        this.finishNodeRequest();
      }
    } finally { this.nodeStatusReading = false; }
  }

  private async requestVpnStart(repair: boolean = false): Promise<void> {
    const panel = this.vpnPanel;
    if (panel === undefined || !this.vpnCanStart()) return;
    if (!repair) this.vpnSelfRepair.noteUserConnect();
    this.cancelPendingSelfRepair();
    const generation = this.pageGeneration;
    const isCurrent = (): boolean => this.pageActive && this.pageGeneration === generation && this.vpnPanel === panel;
    this.vpnStartInFlight = true;
    if (repair) this.vpnSelfRepair.noteRepairProgress();
    this.nodeStatus = '';
    this.vpnPreparationStatus = '正在准备并校验 GEOIP 数据。';
    try {
      let provisioner: GeoDataProvisioner | undefined;
      try {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        provisioner = getPinnedGeoProvisioner(context.getApplicationContext().filesDir,
          new HarmonyBundledGeoSource(context.resourceManager));
      } catch (_) { /* report the preparation failure below */ }
      let prepared: boolean = false;
      try {
        prepared = await provisioner?.verifyInstalled().catch((): boolean => false) === true;
        if (!prepared && provisioner !== undefined && isCurrent()) {
          prepared = await provisioner.ensure() === 'ready';
        }
      } catch (_) { /* show a fixed preparation failure */ }
      if (!isCurrent()) return;
      if (!prepared) {
        this.vpnPreparationStatus = '无法准备或校验 GEOIP 数据，请重试。';
        return;
      }
      this.vpnPreparationStatus = '';
      this.nodeStatus = '';
      const pending = panel.start(this.vpnProfileReady(), this.healthGroup, VPN_HEALTH_TIMEOUT_MS);
      this.updateVpnPanel();
      await pending;
    } finally {
      if (isCurrent()) {
        this.vpnStartInFlight = false;
        this.updateVpnPanel();
      }
    }
  }

  private async requestVpnStop(): Promise<void> {
    const panel = this.vpnPanel;
    if (panel === undefined) return;
    this.vpnSelfRepair.noteUserDisconnect();
    this.cancelPendingSelfRepair();
    const generation = this.pageGeneration;
    const pending = panel.stop();
    this.updateVpnPanel();
    await pending;
    if (!this.pageActive || this.pageGeneration !== generation || this.vpnPanel !== panel) return;
    this.updateVpnPanel();
    const client = this.nodeClient;
    if (this.vpnPhase !== 'uncertain' || client === undefined) return;
    const recovered = client.recoverFromUncertain();
    this.updateVpnPanel();
    await recovered;
    if (this.pageActive && this.pageGeneration === generation && this.vpnPanel === panel) this.updateVpnPanel();
  }

  /** A stop that neither confirms nor fails must stay escapable: once every
   * stop task has settled, the user may force the uncertain generation down. */
  private forceStopAvailable(): boolean {
    const client = this.nodeClient;
    return !this.vpnForceStopBusy && this.vpnPhase === 'stopping' && client !== undefined &&
      client.stopSettled && client.currentId !== undefined;
  }

  private async requestForceStop(): Promise<void> {
    const client = this.nodeClient;
    if (!this.forceStopAvailable() || client === undefined) return;
    this.vpnSelfRepair.noteUserDisconnect();
    this.cancelPendingSelfRepair();
    this.vpnForceStopBusy = true;
    this.updateVpnPanel();
    try {
      await client.recoverFromUncertain();
    } finally {
      this.vpnForceStopBusy = false;
      if (this.pageActive && this.nodeClient === client) this.updateVpnPanel();
    }
  }

  private vpnPhaseLabel(): string {
    if (this.vpnRecovering) return '正在核对连接';
    if (this.vpnRepairPending || this.vpnRepairBusy) return '正在自动恢复';
    switch (this.vpnPhase) {
      case 'starting': return '正在启动';
      case 'reported-active': return 'VPN 已启动';
      case 'stopping': return '正在停止';
      case 'cancelled': return '已确认停止';
      case 'unavailable': return '启动不可用';
      case 'uncertain': return '状态未确认';
      default: return this.vpnStartInFlight ? '正在准备连接' : '等待连接';
    }
  }

  /** Drop the pending self-repair timer without touching the intent. */
  private cancelPendingSelfRepair(): void {
    if (this.vpnRepairTimer >= 0) {
      clearTimeout(this.vpnRepairTimer);
      this.vpnRepairTimer = -1;
    }
    if (this.vpnRepairPending) {
      this.vpnRepairPending = false;
      this.reconcileVpnKeepAlive();
    }
  }

  /** Feed the current observation into the repair supervisor and, when it
   * decides to act, schedule the returned action. Every execution re-runs
   * the full user-facing checks; nothing here bypasses preflight, consent
   * or journal reconciliation. */
  private driveSelfRepair(): void {
    if (this.vpnPhase === 'reported-active') {
      this.vpnSelfRepair.noteConnectionEstablished();
      if (this.vpnRepairPending) this.cancelPendingSelfRepair();
      return;
    }
    if (this.startupBusy || this.vpnStartInFlight || this.vpnRepairBusy || this.vpnRepairTimer >= 0) return;
    const action: SelfRepairAction | undefined = this.vpnSelfRepair.decide({
      phase: this.vpnPhase,
      sessionCheckRetryable: this.canRetrySessionCheck(),
      wedged: (this.vpnPhase === 'uncertain' && !this.canRetrySessionCheck()) ||
        (this.vpnPhase === 'stopping' && this.forceStopAvailable()),
      reconnectReady: this.vpnCanStart()
    });
    if (action === undefined) return;
    this.vpnRepairAttempt = action.attempt;
    this.vpnRepairTotal = action.total;
    this.vpnRepairPending = true;
    this.reconcileVpnKeepAlive();
    this.vpnRepairTimer = setTimeout((): void => {
      this.vpnRepairTimer = -1;
      this.executeSelfRepair(action);
    }, action.delayMs);
  }

  private executeSelfRepair(action: SelfRepairAction): void {
    this.vpnRepairPending = false;
    if (!this.pageActive || this.startupBusy || this.vpnStartInFlight || this.vpnRepairBusy) return;
    if (this.vpnPhase === 'reported-active' || this.vpnPhase === 'starting') return;
    this.vpnSelfRepair.noteRepairDispatched();
    this.vpnRepairBusy = true;
    if (action.kind === 'session-check') void this.runSelfRepairSessionCheck();
    else if (action.kind === 'reconcile') void this.runSelfRepairReconcile();
    else void this.runSelfRepairReconnect();
  }

  private async runSelfRepairSessionCheck(): Promise<void> {
    try {
      await this.retrySessionCheck();
    } catch (_) { /* the next observation re-drives repair */ }
    finally {
      this.vpnRepairBusy = false;
      if (this.pageActive) this.updateVpnPanel();
    }
  }

  private async runSelfRepairReconcile(): Promise<void> {
    const client = this.nodeClient;
    try {
      if (client !== undefined && (this.vpnPhase === 'uncertain' || this.vpnPhase === 'stopping')) {
        const pending = client.recoverFromUncertain();
        this.updateVpnPanel();
        await pending;
      }
    } catch (_) { /* the next observation re-drives repair */ }
    finally {
      this.vpnRepairBusy = false;
      if (this.pageActive) this.updateVpnPanel();
    }
  }

  private async runSelfRepairReconnect(): Promise<void> {
    try {
      if (this.vpnCanStart()) await this.requestVpnStart(true);
    } catch (_) { /* requestVpnStart keeps its own error state */ }
    finally {
      this.vpnRepairBusy = false;
      if (this.pageActive) this.updateVpnPanel();
    }
  }

  /** A live session owned by this app counts as the user's connect intent:
   * reattach read-only at startup, then keep repairing it automatically. */
  private async reattachLiveVpnSession(): Promise<void> {
    const client = this.nodeClient;
    if (client === undefined) return;
    this.vpnRepairBusy = true;
    try {
      const pending = client.reconcileForeground();
      this.updateVpnPanel();
      await pending;
    } catch (_) { /* fall back to the unverified panel state */ }
    finally {
      this.vpnRepairBusy = false;
      if (this.pageActive) this.updateVpnPanel();
      if (this.pageActive && this.vpnPhase === 'reported-active') this.vpnSelfRepair.noteUserConnect();
    }
  }

  private vpnProfileReady(): boolean {
    return this.savedProfileReady && !this.saveMayHaveCompleted && !this.configBusy && !this.startupBusy &&
      this.regionSettingsReady && !this.regionSettingsBusy && this.listenerConsentReady && !this.listenerConsentBusy &&
      !this.nodeWorkBusy();
  }

  private vpnCanStart(): boolean {
    return !this.vpnStartInFlight && this.vpnPanel !== undefined &&
      this.vpnPanel.canStart(this.vpnProfileReady(), this.healthGroup, VPN_HEALTH_TIMEOUT_MS);
  }

  private vpnPhaseDetail(): string {
    if (this.vpnRecovering) return '正在确认本应用已有的 VPN 会话。';
    if (this.vpnRepairPending || this.vpnRepairBusy) {
      return `连接中断，正在自动恢复…（第 ${this.vpnRepairAttempt}/${this.vpnRepairTotal} 次）`;
    }
    if (this.vpnSelfRepair.givenUp) {
      return '自动恢复已达上限，请手动重新连接或检查网络后重试。';
    }
    switch (this.vpnPhase) {
      case 'starting': return '正在检查配置与节点，准备建立 VPN。';
      case 'reported-active': return this.nodeStartupPending ? 'VPN 已连接，正在检查其余节点。' : '正在使用当前配置转发流量。';
      case 'stopping': return '正在等待 VPN 停止确认；长时间未确认时可强制停止。';
      case 'uncertain': return this.canRetrySessionCheck() ? '暂无法确认本应用的 VPN 是否仍在运行，点按「重新确认连接」可尝试恢复。' : '请点按「请求停止」确认状态，确认后会自动恢复。';
      case 'unavailable': return '启动不可用，请检查配置与网络后重试。';
      default:
        if (this.startupBusy) return '正在读取配置与本机设置。';
        if (this.saveMayHaveCompleted) return '配置保存状态待确认，请前往配置检查。';
        if (!this.savedProfileReady) return '导入配置后即可开始连接。';
        if (this.healthGroup === NO_HEALTH_GROUP) return '配置需要可用于健康检查的策略组。';
        if (!this.regionSettingsReady || !this.listenerConsentReady) return '正在等待本机连接设置。';
        return this.vpnPhase === 'cancelled' ? '可以用已保存的配置重新连接。' : '连接前会检查配置和节点。';
    }
  }

  private async loadRegionSettings(): Promise<boolean> {
    const generation = this.pageGeneration;
    this.regionSettingsReady = false;
    let store: RegionPreferenceStore | undefined;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      store = await getRegionPreferenceStore(context);
      const disabled = await store.load();
      if (!this.pageActive || this.pageGeneration !== generation) return false;
      this.regionStore = store;
      this.disabledRegions = disabled;
      this.regionGroups = groupNodes(this.currentNodes, disabled);
      this.regionSettingsReady = true;
      this.regionSettingsStatus = '已读取本机地区设置。';
      return true;
    } catch (_) {
      if (store !== undefined) {
        try { await invalidateFailedRegionPreferenceStore(store); } catch (_) { /* retain the reported failure */ }
      }
      if (!this.pageActive || this.pageGeneration !== generation) return false;
      this.regionStore = undefined;
      this.regionSettingsReady = false;
      this.regionSettingsStatus = '无法读取地区设置，请在配置页重新载入已保存配置。';
      return false;
    }
  }

  private async updateRegionEnabled(id: RegionId, enabled: boolean): Promise<void> {
    if (!this.regionSettingsReady || this.regionSettingsBusy || this.configBusy || this.nodeWorkBusy() ||
      !this.connectionSettingsEditable() ||
      this.regionStore === undefined) return;
    const store = this.regionStore;
    const generation = this.pageGeneration;
    this.regionSettingsBusy = true;
    try {
      this.disabledRegions = await store.setEnabled(id, enabled);
      this.regionGroups = groupNodes(this.currentNodes, this.disabledRegions);
      this.regionSignalToken = this.regionSignalToken >= 2147483647 ? 1 : this.regionSignalToken + 1;
      try {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        await notifyRegionPreferences(context, this.regionSignalToken);
        this.regionSettingsStatus = '地区设置已保存。';
      } catch (_) {
        this.regionSettingsStatus = '地区设置已保存，请在重新连接后确认生效。';
      }
    } catch (_) {
      try { await invalidateFailedRegionPreferenceStore(store); } catch (_) { /* retain the reported failure */ }
      if (!this.pageActive || this.pageGeneration !== generation) return;
      this.regionStore = undefined;
      this.regionSettingsReady = false;
      this.regionGroups = groupNodes(this.currentNodes, this.disabledRegions);
      this.regionSettingsStatus = '地区设置保存状态未确认，请在配置页重新载入已保存配置。';
    } finally { this.regionSettingsBusy = false; }
  }

  private async checkBytes(bytes: Uint8Array): Promise<InspectionResult> {
    const result = JSON.parse(await configInspection.check(bytes.buffer)) as InspectionResult;
    if (!validInspection(result)) throw new Error('invalid inspection result');
    if (result.code === 0) return result;
    const names: string[] = await configInspection.getNodeNames(bytes.buffer);
    if (!Array.isArray(names) || names.length !== result.counts[0] || names.length > 1000 ||
      names.some((name: string): boolean => typeof name !== 'string' || name.length === 0 || name.length > 512) ||
      new Set<string>(names).size !== names.length) throw new Error('invalid node names');
    result.names = names;
    if (bytes.length <= MAX_PROFILE_IMPORT_BYTES) {
      try { result.profileKey = await nodeProfileIdentity(bytes); } catch (_) { /* DNS/VPN startup can run automatically */ }
    }
    return result;
  }

  private async selfCheck(): Promise<void> {
    if (this.selfCheckDone) return;
    const yaml = 'proxies:\n  - {name: synthetic, type: hysteria2, server: example.test, port: 443, password: synthetic}\nproxy-groups: []\nrules: ["MATCH,DIRECT"]\n';
    const bytes = new Uint8Array(yaml.length);
    for (let i = 0; i < yaml.length; i++) bytes[i] = yaml.charCodeAt(i);
    try {
      const result = await this.checkBytes(bytes);
      if (result.code !== 7 || result.counts[0] !== 1 || result.counts[1] !== 0 || result.counts[2] !== 1 ||
        result.health !== NO_HEALTH_GROUP) {
        throw new Error('inspection self-check failed');
      }
    } finally { bytes.fill(0); }
    this.selfCheckDone = true;
  }

  private description(code: number): string {
    switch (code) {
      case 0: return '配置 YAML 无法解析，请检查格式。';
      case 7: return '已完成基础 YAML 解析；配置项由内核运行时生效。';
      default: return '已完成基础 YAML 解析；部分扩展字段由内核运行时处理。';
    }
  }

  /** Present only inspection data; the vault plaintext is cleared by its
   * reader before the restored result reaches the page. */
  private showSavedInspection(result: InspectionResult): void {
    this.vpnPreparationStatus = '';
    this.savedProfileReady = !this.saveMayHaveCompleted;
    this.healthGroup = healthGroupOf(result);
    this.nodeCount = result.counts[0];
    this.groupCount = result.counts[1];
    this.ruleCount = result.counts[2];
    if (result.names !== undefined) {
      const nodes: NamedNode[] = result.names.map((name: string): NamedNode => ({ id: name, name: name }));
      this.currentNodes = nodes;
      this.regionGroupsVersion++;
      this.regionGroups = groupNodes(nodes, this.disabledRegions);
    }
    const profileKey = result.profileKey ?? '';
    if (this.nodeProfileKey !== profileKey) {
      this.resetNodeProfile(profileKey);
      if (profileKey !== '') void this.loadNodePreference(profileKey, this.pageGeneration);
    }
    this.configStatus = this.inspectionSummary(result, true);
  }

  private inspectionSummary(result: InspectionResult, saved: boolean): string {
    const c = result.counts;
    // Fixed numeric only: the index comes from the core's controlled group set
    // in UTF-8 byte order, never from a name shown on this page.
    const health = result.code === 7 && typeof result.health === 'number' ?
      (result.health >= 0 ? `健康检查组索引 ${result.health}。` : '未识别到可健康检查的策略组。') + '\n' : '';
    return `${this.description(result.code)}\n节点 ${c[0]}，策略组 ${c[1]}，规则 ${c[2]}，规则提供者 ${c[5]}。\n关闭证书校验的 Hysteria2/Trojan 节点 ${c[3]}。\n${health}${saved ? '已载入配置。' : '本次仅检查文件，当前配置继续使用。'}`;
  }

  private configControlsAvailable(): boolean {
    return !this.configBusy && !this.startupBusy && !this.vpnStartInFlight && !this.regionSettingsBusy &&
      !this.nodeWorkBusy();
  }

  private connectionSettingsEditable(): boolean {
    if (ClashicControlClient.isAvailable()) {
      const snap = ClashicControlClient.getSnapshot();
      return snap.canEditOrImport !== false && snap.canSwitchProfile !== false;
    }
    return true;
  }

  private profileImportAvailable(): boolean {
    return LOCAL_SAVE_VERIFIED && this.configControlsAvailable() && this.connectionSettingsEditable();
  }

  private openImportSheet(): void {
    this.switchTab(CONFIG_TAB);
    if (!this.profileImportAvailable()) return;
    this.urlInputVisible = false;
    this.readmeInputVisible = false;
    this.urlError = '';
    this.importSheetClosing = false;
    this.importSheetVisible = true;
  }

  private chooseImportSource(source: 'file' | 'qr'): void {
    if (!this.profileImportAvailable()) return;
    this.pendingImportSource = source;
    this.importSheetVisible = false;
  }

  private afterImportSheet(): void {
    const source = this.pendingImportSource;
    this.pendingImportSource = undefined;
    this.urlInputVisible = false;
    this.readmeInputVisible = false;
    this.urlError = '';
    if (!this.configBusy) this.urlDraft = '';
    if (!this.pageActive) return;
    if (source === 'file') void this.saveConfig();
    else if (source === 'qr') void this.importFromQr();
  }

  private async reloadSavedConfig(adoptCurrent: boolean = false): Promise<void> {
    if (!this.pageActive || !this.configControlsAvailable()) return;
    if (this.profileManager === undefined) return;
    if (adoptCurrent && (!this.saveMayHaveCompleted || !this.connectionSettingsEditable())) return;
    const generation = this.pageGeneration;
    const isCurrent = (): boolean => this.pageActive && this.pageGeneration === generation;
    this.configBusy = true;
    try {
      if (!this.regionSettingsReady && !await this.loadRegionSettings()) {
        if (isCurrent()) this.saveStatus = '暂无法读取地区设置，请稍后重试。';
        return;
      }
      if (isCurrent()) {
        await this.refreshProfileList();
        if (isCurrent()) {
          const status = await this.loadActiveForDisplay();
          // Adoption must recheck the live active profile first: only a
          // successful re-inspection may clear the uncertain-save state.
          if (isCurrent() && adoptCurrent && status === 'loaded') {
            this.saveMayHaveCompleted = false;
            this.savedProfileReady = true;
            this.saveStatus = '已采用当前配置。';
          }
        }
      }
    } catch (_) {
      if (isCurrent()) this.saveStatus = '暂无法载入已保存的配置。';
    } finally { this.configBusy = false; }
  }

  private async inspectConfig(): Promise<void> {
    if (!this.configControlsAvailable()) return;
    this.savedProfileInspection.cancel();
    this.configBusy = true;
    this.configStatus = '正在准备本地检查……';
    const generation = this.pageGeneration;
    let message = '无法读取或检查所选文件。';
    try {
      await this.selfCheck();
      if (!this.pageActive || this.pageGeneration !== generation) return;
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const adapters: InspectionAdapters = {
        open: (): Promise<InspectionReader | null> => this.openConfigFile(context),
        check: (bytes: Uint8Array): Promise<InspectionResult> => this.checkBytes(bytes)
      };
      const outcome = await this.workflow.inspect(adapters);
      if (outcome.status === 'cancelled') { message = '未选择文件，或检查已取消。'; return; }
      if (outcome.status === 'too-large') { message = '文件超过 256 KiB，未进行检查。'; return; }
      if (outcome.status === 'empty') { message = '文件为空，未进行检查。'; return; }
      if (outcome.status === 'close-failed') { message = '文件关闭失败，检查结果不可用。'; return; }
      if (outcome.status !== 'checked' || outcome.value === undefined) return;
      if (!this.pageActive || this.pageGeneration !== generation) return;
      message = this.inspectionSummary(outcome.value, false);
    } catch (_) {
      message = '本地检查不可用，或文件无法读取。';
    } finally {
      this.configBusy = false;
      if (this.pageActive && this.pageGeneration === generation) this.configStatus = message;
    }
  }

  private async storageSelfCheck(appFilesDir: string): Promise<void> {
    const lock = new AppVaultLock(appFilesDir);
    if (!await lock.acquire()) throw new Error('storage lock unavailable');
    let releaseOK: boolean = false;
    const data = new Uint8Array([72, 97, 114, 98, 111, 114, 45, 115, 101, 108, 102, 116, 101, 115, 116]);
    try {
      const vault = new VaultTransaction(new HarmonyVaultFiles(appFilesDir, 'selftest'), new HuksCipher('selftest'));
      if ((await vault.save(data)).status !== 'saved') throw new Error('self-check unavailable');
      const loaded = await vault.load();
      try {
        if (loaded.status !== 'ready' || loaded.data === undefined || loaded.data.length !== data.length) {
          throw new Error('self-check unavailable');
        }
        for (let i = 0; i < data.length; i++) if (loaded.data[i] !== data[i]) throw new Error('self-check unavailable');
      } finally { if (loaded.data !== undefined) loaded.data.fill(0); }
    } finally {
      data.fill(0);
      releaseOK = await lock.release();
    }
    if (!releaseOK) throw new Error('storage lock unavailable');
  }

  private async runStorageSelfCheck(): Promise<void> {
    if (!this.configControlsAvailable()) return;
    this.configBusy = true;
    const generation = this.pageGeneration;
    let message = '本机存储检查未通过。';
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await this.storageSelfCheck(context.getApplicationContext().filesDir);
      message = '本机存储读写检查通过。';
    } catch (_) {
      // The synthetic diagnostic does not change the saved configuration.
    } finally {
      this.configBusy = false;
      if (this.pageActive && this.pageGeneration === generation) this.configStatus = message;
    }
  }

  private async openConfigFile(context: common.UIAbilityContext): Promise<InspectionReader | null> {
    const filePicker = new OhosFilePickerAdapter(context);
    const reader = await filePicker.pickAndOpenReader();
    if (reader === null) return null;
    return {
      read: async (buffer: Uint8Array): Promise<number> => reader.read(buffer),
      close: async (): Promise<void> => { await reader.close(); }
    } as InspectionReader;
  }

  private async saveConfig(): Promise<void> {
    this.ensureControlReady();
    if (!this.profileImportAvailable()) {
      this.showImportFeedback('当前正在执行其他操作，请稍候再导入文件。');
      return;
    }
    this.savedProfileInspection.cancel();
    this.configBusy = true;
    this.importSheetVisible = false;
    this.saveStatus = '正在读取文件……';
    hilog.info(0x0000, 'ClashicCB', '[ClashicCB] saveConfig start');
    const generation = this.pageGeneration;
    let message = '读取文件失败，未保存。';
    let content: Uint8Array | undefined;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      content = await this.readFileBytes(context);
      if (!this.pageActive || this.pageGeneration !== generation) {
        content?.fill(0);
        this.configBusy = false;
        return;
      }
      if (content === undefined) {
        message = '未选择文件，或文件为空。';
      } else if (content.length > MAX_PROFILE_IMPORT_BYTES) {
        content.fill(0);
        message = '文件超过 16 MiB，未保存。';
      } else {
        if (ClashicControlClient.isAvailable()) {
          const copy = content.buffer.slice(content.byteOffset, content.byteOffset + content.byteLength);
          const imported = ClashicControlClient.importRawFileBytes(copy, '本地配置');
          hilog.info(0x0000, 'ClashicCB', '[ClashicCB] saveConfig import ok=%{public}s size=%{public}d err=%{public}s',
            String(imported.ok), imported.byteSize ?? 0, imported.error ? imported.error.code : '');
          if (!imported.ok) {
            message = formatControlError(imported.error);
          } else {
            this.configBusy = false;
            await this.refreshProfileList();
            this.showImportFeedback(`已导入本地配置（${imported.byteSize ?? content.length} B）。`);
            return;
          }
        } else {
          this.configBusy = false;
          await this.importConfigContent(content, '', 'file', '本地配置', undefined);
          return;
        }
      }
    } catch (error) {
      message = `读取文件失败，未保存：${error instanceof Error ? error.message : String(error)}`;
    }
    this.configBusy = false;
    if (this.pageActive && this.pageGeneration === generation) this.showImportFeedback(message);
  }

  private async saveProfile(generation: number, localFile: boolean,
    open: (context: common.UIAbilityContext) => Promise<InspectionReader | null>): Promise<void> {
    const isCurrent = (): boolean => this.pageActive && this.pageGeneration === generation;
    const source = localFile ? '文件' : '导入内容';
    let message = localFile ? '保存不可用，未确认保存状态。' : '导入不可用，未确认保存状态。';
    let saved = false;
    try {
      if (!isCurrent()) return;
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const appFilesDir = context.getApplicationContext().filesDir;
      const adapters: InspectionAdapters = {
        open: (): Promise<InspectionReader | null> => open(context),
        check: (data: Uint8Array): Promise<InspectionResult> => this.checkBytes(data)
      };
      const store = new VaultTransaction(new HarmonyVaultFiles(appFilesDir, 'profile'), new HuksCipher('profile'));
      const result = await this.saveWorkflow.save(adapters, new AppVaultLock(appFilesDir), store);
      if (!saveOutcomeKeepsProfileReady(result.status)) this.savedProfileReady = false;
      switch (result.status) {
        case 'saved':
          message = localFile ? '已保存本地配置。' : '已保存导入的配置。';
          this.saveMayHaveCompleted = false;
          saved = true;
          if (isCurrent() && result.inspection !== undefined) this.showSavedInspection(result.inspection);
          break;
        case 'cancelled': message = localFile ? '未选择文件，或保存已取消。' : '导入已取消。'; break;
        case 'too-large': message = `${source}超过 48 KiB，未保存。`; break;
        case 'empty': message = `${source}为空，未保存。`; break;
        case 'invalid-content': message = `${source}未通过结构检查，未保存。`; break;
        case 'key-missing': message = '已有数据的密钥不可用，未覆盖原数据。'; break;
        case 'orphan': case 'corrupt': message = '已有数据需要恢复，未覆盖原数据。'; break;
        case 'uncertain': message = '保存状态未确认，请重新检查后再操作。'; this.saveMayHaveCompleted = true; break;
      }
    } catch (_) {
      if (this.saveWorkflow.commitInProgress || this.saveMayHaveCompleted) {
        message = '保存状态未确认，请重新检查后再操作。'; this.saveMayHaveCompleted = true;
        this.savedProfileReady = false;
      } else {
        message = localFile ? '保存验证未通过，未开始保存所选文件。' : '导入内容验证未通过，未保存。';
      }
    } finally {
      this.configBusy = false;
      if (isCurrent()) this.saveStatus = message;
    }
    if (saved && isCurrent()) void this.runPostSaveChecks(generation);
  }

  /** After a successful import the checks that were previously manual buttons
   * run automatically. Only failures are reported so the inspection summary
   * and the save-success message remain visible when everything passes. */
  private async runPostSaveChecks(generation: number): Promise<void> {
    if (!this.configControlsAvailable()) return;
    let storageOK = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await this.storageSelfCheck(context.getApplicationContext().filesDir);
    } catch (_) { storageOK = false; }
    if (!storageOK && this.pageActive && this.pageGeneration === generation) {
      this.configStatus = '本机存储检查未通过。';
    }
  }

  /** Downloads a subscription or configuration URL via native ArkTS control
   * plane so the profile is persisted in clashic_vault and mirrored to
   * clashic_core/config.yaml consistently with QR/file/README imports. */
  private async importFromUrlText(url: string, panel: PanelType = 'direct'): Promise<void> {
    this.ensureControlReady();
    if (!this.profileImportAvailable()) {
      this.showImportFeedback('当前正在执行其他操作，请稍候再导入。');
      return;
    }
    const trimmed = url.trim();
    if (classifyImportText(trimmed) !== 'url') {
      this.urlError = '请输入以 https:// 或 http:// 开头的链接。';
      this.showImportFeedback(this.urlError);
      return;
    }
    this.savedProfileInspection.cancel();
    this.configBusy = true;
    this.importSheetVisible = false;
    this.showImportFeedback('正在下载订阅配置……');
    hilog.info(0x0000, 'ClashicCB', '[ClashicCB] importFromUrlText start panel=%{public}s len=%{public}d', panel, trimmed.length);
    try {
      const res = await ClashicControlClient.parseAndImportPayloadAsync(trimmed, '订阅配置');
      hilog.info(0x0000, 'ClashicCB', '[ClashicCB] importFromUrlText ok=%{public}s size=%{public}d redirects=%{public}d err=%{public}s',
        String(res.ok), res.byteSize ?? 0, res.redirectCount ?? 0, res.error ? res.error.code : '');
      if (res.ok) {
        this.urlDraft = '';
        await this.refreshProfileList();
        this.showImportFeedback(`订阅导入成功（${res.byteSize ?? 0} B，重定向 ${res.redirectCount ?? 0} 次）。`);
      } else {
        this.showImportFeedback(`下载失败，未保存：${formatControlError(res.error)}`);
      }
    } catch (error) {
      const msg = error instanceof Error ? error.message : String(error);
      hilog.error(0x0000, 'ClashicCB', '[ClashicCB] importFromUrlText exception: %{public}s', msg);
      this.showImportFeedback(`下载失败，未保存：${msg}`);
    } finally {
      this.configBusy = false;
    }
  }

  /** Persists one README panel account into the encrypted readme vault so the
   * subscription can be re-queried later without re-entering credentials. */
  private async saveReadmeAccount(account: ReadmePanelAccount): Promise<void> {
    const store = this.readmeAccountStore;
    if (store === undefined) return;
    const generation = this.pageGeneration;
    const saved = await store.save(account);
    if (!this.pageActive || this.pageGeneration !== generation) return;
    if (saved) this.readmeAccounts = await store.list();
  }

  private async removeReadmeAccount(origin: string): Promise<void> {
    const store = this.readmeAccountStore;
    if (store === undefined) return;
    const generation = this.pageGeneration;
    const removed = await store.remove(origin);
    if (!this.pageActive || this.pageGeneration !== generation) return;
    if (removed) this.readmeAccounts = await store.list();
  }

  private showImportFeedback(message: string): void {
    this.saveStatus = message;
    try {
      hilog.info(0x0000, 'ClashicQR', '%{public}s', message);
    } catch (_) { /* logging only */ }
    try {
      promptAction.showToast({ message: message, duration: 3000 });
    } catch (_) { /* toast fallback */ }
  }

  /** Scans a QR code with the system scan page and routes the payload through
   * ClashicControlClient. Always emits explicit toast + status feedback. */
  private async importFromQr(): Promise<void> {
    this.ensureControlReady();
    if (!this.profileImportAvailable()) {
      this.showImportFeedback('当前正在执行其他操作，请稍候再扫码。');
      return;
    }
    try {
      hilog.info(0x0000, 'ClashicQR', '[ClashicQR] start scanConfigQr');
    } catch (_) { /* logging only */ }
    this.configBusy = true;
    try {
      let scanned: QrScanOutcome;
      try {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        scanned = await scanConfigQr(context);
      } catch (error) {
        const err = error as Error;
        scanned = { status: 'unavailable', errorMessage: err?.message ?? String(error) };
      }
      const preview = scanned.text ? scanned.text.trim().slice(0, 24) : '';
      try {
        hilog.info(0x0000, 'ClashicQR', '[ClashicQR] status=%{public}s len=%{public}d prefix=%{public}s',
          scanned.status, scanned.text ? scanned.text.length : 0, preview);
      } catch (_) { /* logging only */ }
      if (scanned.status === 'unavailable') {
        const codePart = scanned.errorCode !== undefined ? `code=${scanned.errorCode}` : 'code=UNKNOWN';
        const msgPart = scanned.errorMessage ? ` ${scanned.errorMessage}` : '';
        this.showImportFeedback(`二维码扫描失败（${codePart}）${msgPart}`);
        return;
      }
      if (scanned.status === 'cancelled') {
        this.showImportFeedback('已取消扫码。');
        return;
      }
      if (scanned.status !== 'scanned' || scanned.text === undefined) {
        this.showImportFeedback('未识别到二维码内容。');
        return;
      }
      const text: string = scanned.text.trim();
      this.showImportFeedback('已识别二维码，正在下载/解析配置……');
      const cjRes = await ClashicControlClient.parseAndImportPayloadAsync(text, '二维码配置');
      try {
        hilog.info(0x0000, 'ClashicQR', '[ClashicQR] import ok=%{public}s kind=%{public}s size=%{public}d redirects=%{public}d err=%{public}s',
          String(cjRes.ok), cjRes.kind ?? '', cjRes.byteSize ?? 0, cjRes.redirectCount ?? 0, cjRes.error ? cjRes.error.code : '');
      } catch (_) { /* logging only */ }
      if (cjRes.ok) {
        await this.refreshProfileList();
        this.showImportFeedback(`二维码导入成功（${cjRes.kind ?? 'profile'}，${cjRes.byteSize ?? 0} B${cjRes.nodeCount ? '，' + cjRes.nodeCount + ' 个节点' : ''}）`);
        return;
      }
      this.showImportFeedback(formatControlError(cjRes.error));
    } catch (error) {
      const msg = error instanceof Error ? error.message : String(error);
      try {
        hilog.error(0x0000, 'ClashicQR', '[ClashicQR] import exception: %{public}s', msg);
      } catch (_) { /* logging only */ }
      this.showImportFeedback(`二维码导入异常：${msg}`);
    } finally {
      this.configBusy = false;
    }
  }

  private async runImportedSave(bytes: Uint8Array, generation: number): Promise<void> {
    try {
      await this.saveProfile(generation, false, async (): Promise<InspectionReader> => new MemoryInspectionReader(bytes));
    } finally { bytes.fill(0); }
  }

  private async inspectSavedConfig(): Promise<void> {
    if (!LOCAL_SAVE_VERIFIED || !this.configControlsAvailable()) return;
    this.configBusy = true;
    const generation = this.pageGeneration;
    let message = '暂无法确认已保存配置的状态。';
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const filesDir = context.getApplicationContext().filesDir;
      const vault = new VaultTransaction(new HarmonyVaultFiles(filesDir, 'profile'), new HuksCipher('profile'));
      const result = await new VaultRecoveryWorkflow().inspect(new AppVaultLock(filesDir), vault);
      switch (result.status) {
        case 'ready': message = this.saveMayHaveCompleted ?
          '存在可解密的配置；上次更改是否写入仍未确认，请保留原始文件。' : '已保存的配置可以解密。'; break;
        case 'empty': message = '没有已保存的配置。'; break;
        case 'key-missing': message = '已有数据的密钥不可用；原数据未被覆盖，请保留原始配置文件。'; break;
        case 'candidates': message = '发现 ' + result.candidates + ' 份通过认证的候选数据，可能是旧数据或未完成的保存；未自动覆盖，请保留原始配置文件。'; break;
        case 'no-verified-candidates': message = '暂未验证到可用的候选数据；原数据未被覆盖，请保留原始配置文件。'; break;
        default: message = '暂无法确认已保存配置的状态，请保留原始配置文件。';
      }
    } catch (_) { message = '暂无法确认已保存配置的状态，请保留原始配置文件。'; }
    finally {
      this.configBusy = false;
      if (this.pageActive && this.pageGeneration === generation) this.saveStatus = message;
    }
  }

  private primaryActionLabel(): string {
    if (this.vpnRecovering) return '正在确认…';
    if (this.canRetrySessionCheck()) return '重新确认连接';
    if (this.vpnPhase === 'stopping') return this.forceStopAvailable() ? '强制停止' : '正在停止…';
    if (this.vpnCanStop) return this.vpnPhase === 'reported-active' ? '停止 VPN' : '请求停止';
    if (this.vpnStartInFlight) return '正在准备…';
    if (this.startupBusy) return '正在载入…';
    if (this.saveMayHaveCompleted || (this.savedProfileReady && this.healthGroup === NO_HEALTH_GROUP)) return '查看配置';
    if (!this.savedProfileReady) return '导入配置';
    return this.vpnPhase === 'cancelled' ? '重新连接' : '连接';
  }

  private primaryActionEnabled(): boolean {
    if (this.vpnRecovering) return false;
    if (this.vpnPhase === 'stopping') return this.forceStopAvailable();
    if (this.canRetrySessionCheck()) return true;
    if (this.vpnCanStop) return true;
    if (this.vpnStartInFlight || this.startupBusy) return false;
    if (this.saveMayHaveCompleted || (this.savedProfileReady && this.healthGroup === NO_HEALTH_GROUP)) return true;
    return this.savedProfileReady ? this.vpnCanStart() : this.profileImportAvailable();
  }

  private activatePrimaryAction(): void {
    if (!this.primaryActionEnabled()) return;
    if (this.canRetrySessionCheck()) void this.retrySessionCheck();
    else if (this.forceStopAvailable()) void this.requestForceStop();
    else if (this.vpnCanStop) void this.requestVpnStop();
    else if (this.saveMayHaveCompleted || (this.savedProfileReady && this.healthGroup === NO_HEALTH_GROUP)) {
      this.switchTab(CONFIG_TAB);
    } else if (!this.savedProfileReady) this.openImportSheet();
    else void this.requestVpnStart();
  }

  private canRetrySessionCheck(): boolean {
    return this.vpnPhase === 'uncertain' && this.nodeClient !== undefined && this.nodeClient.currentId === undefined;
  }

  private async retrySessionCheck(): Promise<void> {
    const client = this.nodeClient;
    if (!this.canRetrySessionCheck() || client === undefined) return;
    const pending = client.reconcileForeground();
    this.updateVpnPanel();
    await pending;
    if (!this.pageActive || this.nodeClient !== client) return;
    this.updateVpnPanel();
    if (this.vpnPhase !== 'uncertain') return;
    const recovered = client.recoverFromUncertain();
    this.updateVpnPanel();
    await recovered;
    if (this.pageActive && this.nodeClient === client) this.updateVpnPanel();
  }

  private statusAccent(): string {
    if (this.vpnPhase === 'reported-active') return '#65E6B6';
    if (this.vpnPhase === 'uncertain' || this.vpnPhase === 'unavailable') return '#FFCD85';
    return '#A9E3EF';
  }

  private proxyNodeLabel(): string {
    if (this.vpnPhase === 'reported-active') return '当前代理节点';
    return this.requestedNodeId !== '' ? '已选节点' : '上次使用';
  }

  private proxyNodeValue(): string {
    if (this.vpnPhase === 'reported-active') {
      if (!this.activeNodeConfirmed) return '正在读取节点…';
      return this.activeNodeId !== '' ? this.activeNodeId : '无活动代理节点';
    }
    return this.requestedNodeId !== '' ? this.requestedNodeId : this.activeNodeId;
  }

  private nodePageStatus(): string {
    if (this.nodeBatchTimedOut) return '测速结果未确认。停止 VPN 后可重试。';
    if (this.nodeStatus !== '') return this.nodeStatus;
    if (this.vpnPhase === 'reported-active') {
      if (!this.activeNodeConfirmed) return '正在读取当前节点与延迟…';
      const preferredPending = this.requestedNodeId !== '' && this.activeManualNodeId === '';
      const preferred = preferredPending ?
        this.nodeReadings.find((node: ClashicNodeReading): boolean => node.id === this.requestedNodeId) : undefined;
      if (this.nodeStartupPending) {
        if (!preferredPending) return '正在检查其余节点，稍后可手动测速。';
        return preferred?.state === 'disabled' ? '首选节点已停用。当前使用自动选择，正在检查其余节点。' :
          '首选节点尚待确认。当前使用自动选择，正在检查其余节点。';
      }
      if (preferredPending) {
        return preferred?.state === 'disabled' || preferred?.state === 'unreachable' ?
          '首选节点当前不可用，正在使用自动选择。' : '首选节点尚未应用，正在使用自动选择。';
      }
      return '切换应用于默认代理流量的新连接。';
    }
    return '连接后可测速，预选节点会在下次连接时优先生效。';
  }

  @Builder
  AmbientBackdrop() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column().width('100%').height('100%').backgroundColor(CLASHIC_CANVAS)
      Circle().width(340).height(340).fill(CLASHIC_AMBIENT_ORB_A)
        .blur(90).translate({ x: 96, y: -96 })
      Circle().width(280).height(280).fill(CLASHIC_AMBIENT_ORB_B)
        .blur(80).position({ x: -90, y: '58%' })
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.None)
  }

  @Builder
  PageTitle(title: string, subtitle?: string) {
    Column({ space: 4 }) {
      Text(title).width('100%')
        .fontSize(this.breakpoint === 'lg' ? 32 : 34)
        .fontWeight(FontWeight.Bold).fontColor(CLASHIC_TEXT)
        .letterSpacing(-0.4)
      if (subtitle && subtitle.length > 0) {
        Text(subtitle).width('100%')
          .fontSize(13).fontColor(CLASHIC_MUTED)
      }
    }.width('100%')
    .padding({ left: 2, right: 2, top: this.breakpoint === 'sm' ? 6 : 4, bottom: 2 })
    .accessibilityGroup(true)
  }

  @Builder
  ConnectionCard() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Circle().width(240).height(240).fill('#2029B1C1').blur(12).translate({ x: 64, y: -68 })
      Circle().width(156).height(156).fill('#285FE0EC').blur(8).translate({ x: 34, y: -22 })
      Column({ space: 18 }) {
        Row({ space: 12 }) {
          Column({ space: 8 }) {
            Row({ space: 7 }) {
              Circle().width(8).height(8).fill(this.statusAccent())
              Text('VPN 连接').fontSize(13).fontWeight(FontWeight.Medium).fontColor('#C9EFF4')
            }
            Text(this.vpnPhaseLabel()).width('100%')
              .fontSize(this.breakpoint === 'lg' ? 28 : 27).fontWeight(FontWeight.Bold).fontColor('#F3FCFF')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Stack() {
            Circle().width(62).height(62).fill('#2868DFE7')
              .border({ width: 0.75, color: '#45B8F3FA' })
            SymbolGlyph($r('sys.symbol.lock_shield_fill')).fontSize(31).fontColor([this.statusAccent()])
          }.width(62).height(62).accessibilityLevel('no')
        }.width('100%')

        Text(this.vpnPreparationStatus.length > 0 ? this.vpnPreparationStatus : this.vpnPhaseDetail())
          .width('100%').fontSize(14).lineHeight(22).fontColor('#D9EFF4')

        Button(this.primaryActionLabel(), { type: ButtonType.Capsule })
          .width('100%').constraintSize({ minHeight: 50 })
          .fontSize(16).fontWeight(FontWeight.Bold).fontColor('#0F3742')
          .backgroundColor('#F2FCFE').enabled(this.primaryActionEnabled())
          .hoverEffect(HoverEffect.Scale)
          .onClick((): void => this.activatePrimaryAction())
      }.width('100%').alignItems(HorizontalAlign.Start).padding(22)
    }.width('100%').borderRadius(CLASHIC_RADIUS_HERO).clip(true)
    .border({ width: 0.75, color: CLASHIC_HERO_BORDER })
    .linearGradient({ angle: 122, colors: [['#0D3440', 0], ['#0B5A66', 1]] })
    .systemMaterial(this.heroMaterial)
    .shadow({ radius: 22, color: CLASHIC_SHADOW, offsetY: 8 })
  }

  @Builder
  CurrentProfileCard() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.folder_fill')).fontSize(21).fontColor([CLASHIC_BRAND])
        }.width(44).height(44).justifyContent(FlexAlign.Center)
        .backgroundColor(CLASHIC_TINT).borderRadius(CLASHIC_RADIUS_ICON)
        Column({ space: 4 }) {
          Text('当前配置').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT).width('100%')
          Text(this.savedProfileReady ? `${this.nodeCount} 个节点 · ${this.groupCount} 个策略组` :
            (this.startupBusy ? '正在读取' : (this.saveMayHaveCompleted ? '保存状态待确认' : '暂无可用配置')))
            .fontSize(13).fontColor(CLASHIC_SECONDARY).width('100%')
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([CLASHIC_MUTED]).accessibilityLevel('no')
      }.width('100%').padding(14)
    }.width('100%').padding(0).borderRadius(CLASHIC_RADIUS_CARD)
    .backgroundColor(CLASHIC_CARD)
    .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
    .systemMaterial(this.cardMaterial)
    .hoverEffect(HoverEffect.Highlight)
    .onClick((): void => this.switchTab(CONFIG_TAB))
  }

  @Builder
  ProxyNodeCard() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.network_acceleration')).fontSize(21).fontColor([CLASHIC_BRAND])
        }.width(44).height(44).justifyContent(FlexAlign.Center)
        .backgroundColor(CLASHIC_TINT).borderRadius(CLASHIC_RADIUS_ICON)
        Column({ space: 4 }) {
          Text(this.proxyNodeLabel()).fontSize(13).fontColor(CLASHIC_SECONDARY).width('100%')
          Text(this.proxyNodeValue()).fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT).width('100%')
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([CLASHIC_MUTED]).accessibilityLevel('no')
      }.width('100%').padding(14)
    }.width('100%').padding(0).borderRadius(CLASHIC_RADIUS_CARD)
    .backgroundColor(CLASHIC_CARD)
    .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
    .systemMaterial(this.cardMaterial)
    .hoverEffect(HoverEffect.Highlight)
    .onClick((): void => this.switchTab(NODES_TAB))
  }

  @Builder
  ConnectionModeCard() {
    Column({ space: 8 }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text('仅 VPN 模式').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT).width('100%')
          Text('开启时停用配置中的代理端口、局域网共享和外部控制器。')
            .fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY).width('100%')
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.listenerConsent })
          .selectedColor(CLASHIC_BRAND)
          .enabled(this.listenerConsentReady && !this.listenerConsentBusy && this.connectionSettingsEditable())
          .accessibilityText('仅 VPN 模式')
          .onChange((value: boolean) => { if (value !== this.listenerConsent) void this.updateListenerConsent(value); })
      }.width('100%')
      if (!this.listenerConsentReady || this.listenerConsentBusy) {
        Text(this.listenerConsentBusy ? '正在保存连接模式…' : this.listenerConsentStatus)
          .width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_MUTED)
      }
    }.width('100%').padding(16).borderRadius(CLASHIC_RADIUS_CARD)
    .backgroundColor(CLASHIC_CARD)
    .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
    .systemMaterial(this.cardMaterial)
    .alignItems(HorizontalAlign.Start)
  }

  private switchTab(index: number): void {
    this.currentTab = index;
    if (this.breakpoint === 'sm') {
      this.tabsController.changeIndex(index);
    }
  }

  private contentMaxWidth(): number {
    if (this.breakpoint === 'lg') {
      return 1080;
    }
    if (this.breakpoint === 'md') {
      return 780;
    }
    return 600;
  }

  private contentHorizontalPadding(): number {
    if (this.breakpoint === 'lg') {
      return 32;
    }
    if (this.breakpoint === 'md') {
      return 24;
    }
    return 16;
  }

  private showProxyNodeCard(): boolean {
    return this.vpnPhase === 'reported-active' || this.requestedNodeId !== '' || this.activeNodeId !== '';
  }

  @Builder
  TabIcon(title: string, icon: Resource, index: number) {
    Column({ space: 3 }) {
      SymbolGlyph(icon).fontSize(21).fontColor([this.currentTab === index ? CLASHIC_BRAND : CLASHIC_SECONDARY])
      Text(title).fontSize(11)
        .fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.currentTab === index ? CLASHIC_BRAND : CLASHIC_SECONDARY)
    }.height(48).width('92%').justifyContent(FlexAlign.Center).borderRadius(24)
    .backgroundColor(this.currentTab === index ? CLASHIC_TINT : Color.Transparent)
  }

  @Builder
  SidebarNavItem(title: string, icon: Resource, index: number) {
    Button({ type: ButtonType.Normal }) {
      if (this.breakpoint === 'lg') {
        Row({ space: 12 }) {
          SymbolGlyph(icon).fontSize(20)
            .fontColor([this.currentTab === index ? CLASHIC_BRAND : CLASHIC_SECONDARY])
          Text(title).fontSize(15)
            .fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.currentTab === index ? CLASHIC_BRAND : CLASHIC_TEXT)
            .layoutWeight(1)
        }.width('100%').padding({ left: 14, right: 14, top: 11, bottom: 11 })
      } else {
        Column({ space: 4 }) {
          SymbolGlyph(icon).fontSize(21)
            .fontColor([this.currentTab === index ? CLASHIC_BRAND : CLASHIC_SECONDARY])
          Text(title).fontSize(11)
            .fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.currentTab === index ? CLASHIC_BRAND : CLASHIC_SECONDARY)
        }.width('100%').padding({ top: 10, bottom: 10 }).justifyContent(FlexAlign.Center)
      }
    }.width('100%').padding(0).borderRadius(CLASHIC_RADIUS_INNER)
    .backgroundColor(this.currentTab === index ? CLASHIC_TINT : Color.Transparent)
    .hoverEffect(HoverEffect.Highlight)
    .onClick((): void => this.switchTab(index))
  }

  @Builder
  SideNavigation() {
    Column({ space: 8 }) {
      if (this.breakpoint === 'lg') {
        Row({ space: 10 }) {
          Stack() {
            Circle().width(36).height(36).fill(CLASHIC_TINT)
            SymbolGlyph($r('sys.symbol.lock_shield_fill')).fontSize(20).fontColor([CLASHIC_BRAND])
          }.width(36).height(36)
          Column({ space: 1 }) {
            Text('CLASHIC').fontSize(17).fontWeight(FontWeight.Bold).fontColor(CLASHIC_TEXT)
            Text('mutsumi v1.0.0').fontSize(11).fontColor(CLASHIC_MUTED)
          }.alignItems(HorizontalAlign.Start)
        }.width('100%').padding({ left: 10, right: 10, top: 10, bottom: 14 })
      } else {
        Stack() {
          Circle().width(38).height(38).fill(CLASHIC_TINT)
          SymbolGlyph($r('sys.symbol.lock_shield_fill')).fontSize(20).fontColor([CLASHIC_BRAND])
        }.width(38).height(38).margin({ top: 8, bottom: 12 })
      }

      this.SidebarNavItem('连接', $r('sys.symbol.lock_shield'), CONNECTION_TAB)
      this.SidebarNavItem('配置', $r('sys.symbol.folder'), CONFIG_TAB)
      this.SidebarNavItem('节点', $r('sys.symbol.list_bullet'), NODES_TAB)
      this.SidebarNavItem('设置', $r('sys.symbol.gearshape'), SETTINGS_TAB)

      Blank()

      if (this.breakpoint === 'lg') {
        Row({ space: 8 }) {
          Circle().width(8).height(8).fill(this.statusAccent())
          Text(this.vpnPhaseLabel()).fontSize(12).fontColor(CLASHIC_SECONDARY)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        }.width('100%').padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .borderRadius(CLASHIC_RADIUS_INNER)
        .backgroundColor(CLASHIC_TINT)
      }
    }
    .width(this.breakpoint === 'lg' ? 224 : 84)
    .height('100%')
    .padding({
      left: 12,
      right: 12,
      top: Math.max(16, this.topInset + 8),
      bottom: Math.max(16, this.bottomInset + 8)
    })
    .backgroundColor(CLASHIC_CARD)
    .border({ width: { right: 0.5 }, color: CLASHIC_SURFACE_BORDER })
    .systemMaterial(this.sidebarMaterial)
  }

  @Builder
  ImportRow(title: string, icon: Resource, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph(icon).fontSize(19).fontColor([CLASHIC_BRAND])
        }.width(36).height(36).borderRadius(CLASHIC_RADIUS_ICON_SM).backgroundColor(CLASHIC_TINT).justifyContent(FlexAlign.Center)
        Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([CLASHIC_MUTED]).accessibilityLevel('no')
      }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 })
    }.width('100%').padding(0).borderRadius(CLASHIC_RADIUS_INNER).backgroundColor(CLASHIC_CANVAS)
    .hoverEffect(HoverEffect.Highlight)
    .onClick(action)
  }

  @Builder
  ImportSheet() {
    Column({ space: 10 }) {
      if (this.readmeInputVisible) {
        ClashicReadmeImport({
          canImport: this.profileImportAvailable(),
          accounts: this.readmeAccounts,
          canContinue: (): boolean => this.pageActive && !this.importSheetClosing && this.importSheetVisible &&
            this.readmeInputVisible && this.profileImportAvailable(),
          onBack: (): void => { this.readmeInputVisible = false; },
          onImport: (url: string, panel: PanelType): void => { void this.importFromUrlText(url, panel); },
          onImported: (result: ImportResultDto): void => {
            hilog.info(0x0000, 'ClashicCB', '[ClashicCB] readme onImported ok=%{public}s id=%{public}s',
              String(result.ok), result.profileId ?? '');
            this.importSheetVisible = false;
            this.readmeInputVisible = false;
            void this.refreshProfileList().then((): void => {
              this.showImportFeedback(`README 订阅导入成功（${result.panelType ?? 'panel'}，${result.byteSize ?? 0} B）。`);
            });
          },
          onSaveAccount: (account: ReadmePanelAccount): void => { void this.saveReadmeAccount(account); },
          onRemoveAccount: (origin: string): void => { void this.removeReadmeAccount(origin); }
        })
      } else if (!this.urlInputVisible) {
        this.ImportRow('配置文件', $r('sys.symbol.folder'), (): void => this.chooseImportSource('file'))
        this.ImportRow('订阅链接', $r('sys.symbol.network_acceleration'), (): void => { this.urlInputVisible = true; })
        this.ImportRow('README 订阅', $r('sys.symbol.list_bullet'), (): void => { this.readmeInputVisible = true; })
        this.ImportRow('扫描二维码', $r('sys.symbol.qrcode'), (): void => this.chooseImportSource('qr'))
      } else {
        Text('订阅链接').width('100%').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        TextInput({ placeholder: 'https://', text: this.urlDraft })
          .width('100%').height(48).borderRadius(CLASHIC_RADIUS_INNER)
          .backgroundColor(CLASHIC_CANVAS).fontColor(CLASHIC_TEXT)
          .type(InputType.URL).enableAutoFill(false).enterKeyType(EnterKeyType.Go)
          .accessibilityText('订阅链接').onChange((value: string) => { this.urlDraft = value; this.urlError = ''; })
          .onSubmit((): void => { if (this.urlDraft.trim().length > 0) void this.importFromUrlText(this.urlDraft); })
        Text(this.urlError.length > 0 ? this.urlError : '建议使用 HTTPS。HTTP 链接和下载内容会明文传输。')
          .width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_SECONDARY)
        Row({ space: 10 }) {
          Button('返回', { type: ButtonType.Capsule }).height(45).layoutWeight(1)
            .fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .hoverEffect(HoverEffect.Highlight)
            .onClick((): void => { this.urlInputVisible = false; this.urlError = ''; })
          Button('下载并保存', { type: ButtonType.Capsule }).height(45).layoutWeight(2)
            .backgroundColor(CLASHIC_BRAND).fontColor(CLASHIC_BRAND_ON)
            .hoverEffect(HoverEffect.Scale)
            .enabled(this.urlDraft.trim().length > 0 && this.profileImportAvailable())
            .onClick((): void => { void this.importFromUrlText(this.urlDraft); })
        }.width('100%')
      }
      if (this.savedProfileReady) {
        Text('导入成功后会替换当前配置。')
          .width('100%').fontSize(13).lineHeight(20).fontColor(CLASHIC_MUTED).padding({ top: 2 })
      }
    }.width('100%').padding({ left: 20, right: 20, top: 6, bottom: 22 }).alignItems(HorizontalAlign.Start)
  }

  @Builder
  ConnectionPageContent() {
    Scroll() {
      Column({ space: 16 }) {
        this.PageTitle('CLASHIC', this.breakpoint === 'sm' ? '' : 'mutsumi v1.0.0 · 代理与连接控制台')
        if (this.breakpoint === 'lg') {
          Row({ space: 16 }) {
            Column({ space: 16 }) {
              this.ConnectionCard()
              this.ConnectionModeCard()
            }.layoutWeight(7)
            Column({ space: 16 }) {
              if (this.showProxyNodeCard()) {
                this.ProxyNodeCard()
              }
              this.CurrentProfileCard()
            }.layoutWeight(5)
          }.width('100%').alignItems(VerticalAlign.Top)
        } else if (this.breakpoint === 'md') {
          this.ConnectionCard()
          if (this.showProxyNodeCard()) {
            Row({ space: 14 }) {
              Column() { this.ProxyNodeCard() }.layoutWeight(1)
              Column() { this.CurrentProfileCard() }.layoutWeight(1)
            }.width('100%').alignItems(VerticalAlign.Top)
          } else {
            this.CurrentProfileCard()
          }
          this.ConnectionModeCard()
        } else {
          this.ConnectionCard()
          if (this.showProxyNodeCard()) {
            this.ProxyNodeCard()
          }
          this.CurrentProfileCard()
          this.ConnectionModeCard()
        }
      }.width('100%').constraintSize({ maxWidth: this.contentMaxWidth() })
      .padding({
        left: this.contentHorizontalPadding(),
        right: this.contentHorizontalPadding(),
        top: this.breakpoint === 'sm' ? Math.max(14, this.topInset + 8) : Math.max(20, this.topInset + 10),
        bottom: this.breakpoint === 'sm' ? Math.max(108, this.bottomInset + 92) : Math.max(32, this.bottomInset + 20)
      })
    }.width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
  }

  @Builder
  ConfigPageContent() {
    Scroll() {
      Column({ space: 14 }) {
        this.PageTitle('配置')
        ClashicConfig({
          profileReady: this.savedProfileReady,
          saveUnconfirmed: this.saveMayHaveCompleted,
          loading: this.startupBusy,
          importEnabled: this.profileImportAvailable(),
          controlsEnabled: this.configControlsAvailable(),
          nodeCount: this.nodeCount, groupCount: this.groupCount, ruleCount: this.ruleCount,
          saveStatus: this.saveStatus,
          inspectionStatus: this.configStatus,
          profiles: this.profileList,
          profileListReady: this.profileListReady,
          trafficMap: this.trafficMap,
          refreshingId: this.refreshingProfileId,
          onSwitch: (id: string): void => { void this.onProfileSwitch(id); },
          onDelete: (id: string): void => { void this.onProfileDelete(id); },
          onRefresh: (id: string): void => { void this.onProfileRefresh(id); },
          onImport: (): void => this.openImportSheet(),
          onAdoptSaved: (): void => { void this.reloadSavedConfig(true); }
        })
      }.width('100%').constraintSize({ maxWidth: this.contentMaxWidth() })
      .padding({
        left: this.contentHorizontalPadding(),
        right: this.contentHorizontalPadding(),
        top: this.breakpoint === 'sm' ? Math.max(14, this.topInset + 8) : Math.max(20, this.topInset + 10),
        bottom: this.breakpoint === 'sm' ? Math.max(108, this.bottomInset + 92) : Math.max(32, this.bottomInset + 20)
      })
    }.width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
  }

  @Builder
  NodesPageContent() {
    Scroll() {
      Column({ space: 14 }) {
        this.PageTitle('节点')
        ClashicNodes({
          groups: this.regionGroups,
          revision: this.regionGroupsVersion,
          profileReady: this.savedProfileReady,
          settingsReady: this.regionSettingsReady,
          settingsBusy: this.regionSettingsBusy || this.configBusy || this.nodeWorkBusy(),
          editingAllowed: this.connectionSettingsEditable(),
          status: this.regionSettingsStatus === '已读取本机地区设置。' ? '' : this.regionSettingsStatus,
          nodeReadings: this.nodeReadings,
          activeNodeId: this.activeNodeId,
          activeNodeConfirmed: this.activeNodeConfirmed,
          activeManualNodeId: this.activeManualNodeId,
          requestedNodeId: this.requestedNodeId,
          pendingNodeId: this.pendingNodeId,
          pendingTestNodeId: this.pendingTestNodeId,
          batchTesting: this.nodeBatchTesting && !this.nodeBatchTimedOut,
          batchTotal: this.nodeBatchTotal,
          selectionAllowed: this.nodeChoiceAvailable(),
          testingAllowed: this.nodeProbeAvailable(),
          nodeStatus: this.nodePageStatus(),
          manualSelection: !this.panelProfileActive(),
          onToggle: (id: RegionId, enabled: boolean): void => { void this.updateRegionEnabled(id, enabled); },
          onImport: (): void => this.openImportSheet(),
          onSelectNode: (id: string): void => {
            if (ClashicControlClient.isAvailable()) {
              ClashicControlClient.optimisticSelectProxy('PROXY', id);
            }
            void this.changeNode(NODE_SELECT, id).then((): void => {
              if (ClashicControlClient.isAvailable()) {
                ClashicControlClient.confirmSelectProxy('PROXY', id);
              }
            }).catch((): void => {
              if (ClashicControlClient.isAvailable()) {
                ClashicControlClient.rollbackSelectProxy('PROXY');
              }
            });
          },
          onTestNode: (id: string): void => {
            if (ClashicControlClient.isAvailable()) {
              ClashicControlClient.nextDelayGeneration();
            }
            void this.changeNode(NODE_PROBE, id);
          },
          onTestAll: (): void => {
            if (ClashicControlClient.isAvailable()) {
              ClashicControlClient.nextDelayGeneration();
            }
            void this.changeNode(NODE_PROBE_ALL, '');
          },
          onRestoreAutomatic: (): void => {
            if (ClashicControlClient.isAvailable()) {
              ClashicControlClient.cancelDelayTests();
              ClashicControlClient.optimisticSelectProxy('PROXY', '');
            }
            void this.changeNode(NODE_AUTOMATIC, '');
          }
        })
      }.width('100%').constraintSize({ maxWidth: this.contentMaxWidth() })
      .padding({
        left: this.contentHorizontalPadding(),
        right: this.contentHorizontalPadding(),
        top: this.breakpoint === 'sm' ? Math.max(14, this.topInset + 8) : Math.max(20, this.topInset + 10),
        bottom: this.breakpoint === 'sm' ? Math.max(108, this.bottomInset + 92) : Math.max(32, this.bottomInset + 20)
      })
    }.width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
  }

  @Builder
  SettingsPageContent() {
    Scroll() {
      Column({ space: 14 }) {
        this.PageTitle('设置')
        ClashicSettings({
          logLevel: this.coreSettings.logLevel,
          ipv6: this.coreSettings.ipv6,
          unifiedDelay: this.coreSettings.unifiedDelay,
          tcpConcurrent: this.coreSettings.tcpConcurrent,
          ready: this.coreSettingsReady,
          busy: this.coreSettingsBusy,
          status: this.coreSettingsStatus,
          onChange: (next: CoreSettings): void => { void this.updateCoreSettings(next); }
        })
      }.width('100%').constraintSize({ maxWidth: this.contentMaxWidth() })
      .padding({
        left: this.contentHorizontalPadding(),
        right: this.contentHorizontalPadding(),
        top: this.breakpoint === 'sm' ? Math.max(14, this.topInset + 8) : Math.max(20, this.topInset + 10),
        bottom: this.breakpoint === 'sm' ? Math.max(108, this.bottomInset + 92) : Math.max(32, this.bottomInset + 20)
      })
    }.width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
  }

  build() {
    Stack() {
      this.AmbientBackdrop()

      if (this.breakpoint === 'sm') {
        Tabs({ barPosition: BarPosition.End, index: this.currentTab, controller: this.tabsController }) {
          TabContent() { this.ConnectionPageContent() }
            .tabBar(this.TabIcon('连接', $r('sys.symbol.lock_shield'), CONNECTION_TAB))
          TabContent() { this.ConfigPageContent() }
            .tabBar(this.TabIcon('配置', $r('sys.symbol.folder'), CONFIG_TAB))
          TabContent() { this.NodesPageContent() }
            .tabBar(this.TabIcon('节点', $r('sys.symbol.list_bullet'), NODES_TAB))
          TabContent() { this.SettingsPageContent() }
            .tabBar(this.TabIcon('设置', $r('sys.symbol.gearshape'), SETTINGS_TAB))
        }
        .width('100%').height('100%').backgroundColor(Color.Transparent)
        .barMode(BarMode.Fixed).barHeight(60).barOverlap(true)
        .barFloatingStyle({
          barSideMargin: 18,
          barBottomMargin: Math.max(12, this.bottomInset),
          systemMaterial: this.tabMaterial
        })
        .onChange((index: number) => { this.currentTab = index; })
      } else {
        Row() {
          this.SideNavigation()
          Stack() {
            if (this.currentTab === CONNECTION_TAB) {
              this.ConnectionPageContent()
            } else if (this.currentTab === CONFIG_TAB) {
              this.ConfigPageContent()
            } else if (this.currentTab === NODES_TAB) {
              this.NodesPageContent()
            } else {
              this.SettingsPageContent()
            }
          }.layoutWeight(1).height('100%')
        }.width('100%').height('100%')
      }
    }
    .width('100%').height('100%')
    .bindSheet($$this.importSheetVisible, this.ImportSheet(), {
      height: SheetSize.FIT_CONTENT,
      preferType: this.breakpoint === 'sm' ? SheetType.BOTTOM : SheetType.CENTER,
      showClose: true,
      keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
      title: { title: '导入配置' },
      backgroundColor: CLASHIC_CARD,
      onWillDisappear: (): void => { this.importSheetClosing = true; },
      onDisappear: (): void => this.afterImportSheet()
    })
  }
}
