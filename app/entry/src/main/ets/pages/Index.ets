import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { vpnExtension } from '@kit.NetworkKit';
import { ClashicControlClient, DEFAULT_PROBE_URL, formatControlError } from '../ClashicControlClient';
import type { ConnectionSnapshotItem, ControlLogEntry, ControlVpnState, ControllerProxyInfo, ImportResultDto, ProfileCardDto, RuleMatchResult } from '../ClashicControlClient';
import { OhosStorageBackend } from '../control/OhosStorageBackend';
import { OhosHttpTransport } from '../control/OhosHttpTransport';
import { scanConfigQr } from '../control/QrScanner';
import { OhosFilePickerAdapter } from '../platform/ohos/OhosFilePickerAdapter';
import { MAX_PROFILE_BYTES } from '../control/types';
import { probeVpnActiveSession, readVpnStatus, writeVpnCommand } from '../vpn/VpnControlJournal';
import type { VpnControlCommand } from '../vpn/VpnControlProtocol';
import { ClashicConfig } from './ClashicConfig';
import { ClashicNodes, NodeItemVm } from './ClashicNodes';
import { ClashicReadmeImport } from './ClashicReadmeImport';
import { ClashicSettings } from './ClashicSettings';
import {
  CLASHIC_AMBIENT_ORB_A,
  CLASHIC_AMBIENT_ORB_B,
  CLASHIC_BOTTOM_INSET_KEY,
  CLASHIC_BP_KEY,
  CLASHIC_BRAND,
  CLASHIC_BRAND_ON,
  CLASHIC_CANVAS,
  CLASHIC_CARD,
  CLASHIC_HERO_BORDER,
  CLASHIC_MUTED,
  CLASHIC_RADIUS_CARD,
  CLASHIC_RADIUS_ICON,
  CLASHIC_RADIUS_ICON_SM,
  CLASHIC_RADIUS_INNER,
  CLASHIC_RADIUS_HERO,
  CLASHIC_SECONDARY,
  CLASHIC_SHADOW,
  CLASHIC_SURFACE_BORDER,
  CLASHIC_TEXT,
  CLASHIC_TINT,
  CLASHIC_TOP_INSET_KEY,
  ClashicBreakpoint
} from './ClashicTheme';

const CONNECTION_TAB: number = 0;
const CONFIG_TAB: number = 1;
const NODES_TAB: number = 2;
const SETTINGS_TAB: number = 3;
const TAG: string = 'ClashicUI';
const DOMAIN: number = 0x0000;
const START_WATCHDOG_TIMEOUT_MS: number = 15000;
const LIVENESS_POLL_INTERVAL_MS: number = 5000;
const LIVENESS_MAX_MISSES: number = 2;

@Entry
@Component
struct Index {
  private tabsController: TabsController = new TabsController();
  private statusPollTimer: number = -1;
  private livenessPollTimer: number = -1;
  private livenessMisses: number = 0;
  private livenessChecking: boolean = false;
  private logsPollTimer: number = -1;
  private activeRequestId: string = '';
  private startWatchdogDeadlineMs: number = 0;

  private makeRequestId(): string {
    const hex = '0123456789abcdef';
    let out = '';
    for (let i = 0; i < 32; i++) {
      out += hex.charAt(Math.floor(Math.random() * 16));
    }
    return out;
  }

  private startStatusPolling(): void {
    this.stopStatusPolling();
    this.startWatchdogDeadlineMs = Date.now() + START_WATCHDOG_TIMEOUT_MS;
    this.statusPollTimer = setInterval((): void => {
      void this.pollVpnStatus();
    }, 500);
  }

  private stopStatusPolling(): void {
    if (this.statusPollTimer >= 0) {
      clearInterval(this.statusPollTimer);
      this.statusPollTimer = -1;
    }
    this.stopLivenessPolling();
    this.startWatchdogDeadlineMs = 0;
  }

  private startLivenessPolling(): void {
    this.stopLivenessPolling();
    this.livenessMisses = 0;
    this.livenessPollTimer = setInterval((): void => {
      void this.checkVpnLiveness();
    }, LIVENESS_POLL_INTERVAL_MS);
  }

  private stopLivenessPolling(): void {
    if (this.livenessPollTimer >= 0) {
      clearInterval(this.livenessPollTimer);
      this.livenessPollTimer = -1;
    }
    this.livenessMisses = 0;
    this.livenessChecking = false;
  }

  private async checkVpnLiveness(): Promise<void> {
    if (!this.activeRequestId || this.vpnState !== 'Running' || this.livenessChecking) return;
    this.livenessChecking = true;
    const expectedId = this.activeRequestId;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const alive = await probeVpnActiveSession(context, expectedId, this.makeRequestId());
      if (expectedId !== this.activeRequestId || this.vpnState !== 'Running') return;
      if (alive) {
        this.livenessMisses = 0;
        return;
      }
      this.livenessMisses += 1;
      if (this.livenessMisses >= LIVENESS_MAX_MISSES) {
        hilog.warn(0x0000, TAG, 'VPN liveness probe failed %{public}d times; leaving Running state', this.livenessMisses);
        ClashicControlClient.failTransition(ClashicControlClient.getSnapshot().runId, 'VPN_PROCESS_LOST', 'VPN 扩展进程已退出，连接已断开');
        this.activeRequestId = '';
        this.stopStatusPolling();
        this.syncSnapshot();
        this.showFeedback('VPN 扩展进程已退出，连接已断开。');
      }
    } catch (_) {
      /* ignore transient probe errors */
    } finally {
      this.livenessChecking = false;
    }
  }

  private async pollVpnStatus(): Promise<void> {
    if (!this.activeRequestId) return;
    if (this.vpnState !== 'Running' && this.startWatchdogDeadlineMs > 0 && Date.now() > this.startWatchdogDeadlineMs) {
      ClashicControlClient.handleWatchdogTimeout('VPN 启动超时（15s），扩展进程未返回运行态或已退出');
      this.activeRequestId = '';
      this.stopStatusPolling();
      this.syncSnapshot();
      this.showFeedback('VPN 启动超时（15s），请重试。');
      return;
    }
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const st = await readVpnStatus(context);
      if (!st || st.id !== this.activeRequestId) return;
      if (st.phase === 'starting' && this.vpnState !== 'Running') {
        this.startWatchdogDeadlineMs = Date.now() + START_WATCHDOG_TIMEOUT_MS;
        return;
      }
      if (st.phase === 'active') {
        this.startWatchdogDeadlineMs = 0;
        if (this.statusPollTimer >= 0) {
          clearInterval(this.statusPollTimer);
          this.statusPollTimer = -1;
        }
        if (this.vpnState !== 'Running') {
          ClashicControlClient.reconcileVpnState(true, this.activeProfileId);
          this.syncSnapshot();
          this.showFeedback('VPN 已连接。');
          void this.applyPendingRouteMode();
        }
        this.startLivenessPolling();
      } else if (st.phase === 'unavailable') {
        ClashicControlClient.failTransition(ClashicControlClient.getSnapshot().runId, 'VPN_CORE_UNAVAILABLE', '内核启动或 TUN 创建失败，已自动清理');
        this.activeRequestId = '';
        this.stopStatusPolling();
        this.syncSnapshot();
        this.showFeedback('VPN 启动失败，已清理运行态。');
      } else if (st.phase === 'cancelled') {
        ClashicControlClient.reconcileVpnState(false, '');
        this.activeRequestId = '';
        this.stopStatusPolling();
        this.syncSnapshot();
        this.showFeedback('VPN 已停止。');
      }
    } catch (_) { /* polling best-effort */ }
  }

  aboutToDisappear(): void {
    this.stopStatusPolling();
  }

  @StorageProp(CLASHIC_BP_KEY) private breakpoint: ClashicBreakpoint = 'sm';
  @StorageProp(CLASHIC_TOP_INSET_KEY) private topInset: number = 0;
  @StorageProp(CLASHIC_BOTTOM_INSET_KEY) private bottomInset: number = 0;

  @State private currentTab: number = CONNECTION_TAB;
  @State private vpnState: ControlVpnState = 'Idle';
  @State private profiles: ProfileCardDto[] = [];
  @State private activeProfileId: string = '';
  @State private activeProfileName: string = '';
  @State private activeConfigPath: string = '';
  @State private nodeCount: number = 0;
  @State private groupCount: number = 0;
  @State private ruleCount: number = 0;
  @State private nodes: NodeItemVm[] = [];
  @State private selectedNode: string = '';
  @State private selectorGroups: string[] = [];
  @State private activeProxyGroup: string = '';
  private controllerGroups: ControllerProxyInfo[] = [];
  private nodeDelayCache: Map<string, number> = new Map<string, number>();
  @State private delayGeneration: number = 0;
  @State private lastErrorText: string = '';
  @State private statusMessage: string = '';
  @State private busy: boolean = false;
  @State private refreshingId: string = '';
  @State private logLevel: string = 'info';
  @State private routeMode: string = 'rule';
  @State private testingDelays: boolean = false;
  @State private kernelHostVersion: string = '';
  @State private kernelVersion: string = '';
  @State private kernelXhttpText: string = '—';
  @State private kernelSchemaVersion: number = -1;
  @State private memoryInuseBytes: number = 0;
  @State private memoryLimitBytes: number = 0;
  @State private geoUpdating: boolean = false;
  @State private geoStatusText: string = '';
  @State private connections: ConnectionSnapshotItem[] = [];
  @State private connectionsUploadTotal: number = 0;
  @State private connectionsDownloadTotal: number = 0;
  @State private logs: ControlLogEntry[] = [];
  @State private logsFilterLevel: string = 'info';
  @State private logsPaused: boolean = false;
  @State private logsWindowOnly: boolean = false;
  @State private ruleMatchBusy: boolean = false;
  @State private ruleMatchError: string = '';
  @State private ruleMatchResult: RuleMatchResult | null = null;

  @State private importSheetVisible: boolean = false;
  @State private importMode: 'menu' | 'url' | 'readme' = 'menu';
  @State private importDraft: string = '';

  aboutToAppear(): void {
    this.ensureControlReady();
    this.syncSnapshot();
  }

  onPageShow(): void {
    this.ensureControlReady();
    this.syncSnapshot();
    if (this.vpnState === 'Running' && this.currentTab === SETTINGS_TAB) {
      void this.refreshTelemetry();
    }
  }

  aboutToDisappear(): void {
    this.stopLogsPolling();
  }

  private ensureControlReady(): void {
    try {
      if (!ClashicControlClient.hasConfiguredAdapters()) {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const filesDir = context.getApplicationContext().filesDir;
        ClashicControlClient.configureAdapters(new OhosStorageBackend(filesDir), new OhosHttpTransport());
        ClashicControlClient.init(filesDir);
        const savedMode = ClashicControlClient.loadRouteModePreference();
        if (savedMode.length > 0) {
          this.routeMode = savedMode;
        }
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'ensureControlReady failed: %{public}s', String(error));
    }
  }

  private showFeedback(message: string): void {
    this.statusMessage = message;
    hilog.info(DOMAIN, TAG, '%{public}s', message);
    try {
      promptAction.showToast({ message, duration: 2800 });
    } catch (_) { /* ignore toast failure */ }
  }

  private syncSnapshot(): void {
    const snap = ClashicControlClient.getSnapshot();
    const list = Array.isArray(snap.profiles) ? [...snap.profiles] : [];
    const activeId = snap.activeProfileId ?? snap.selectedProfileId ?? '';
    const active = list.find((p: ProfileCardDto): boolean => p.id === activeId);
    const summary = ClashicControlClient.getActiveProfileSummary();
    const pathInfo = ClashicControlClient.getActiveProfilePath();

    this.vpnState = snap.state;
    this.profiles = list;
    this.activeProfileId = activeId;
    this.activeProfileName = active ? active.name : '';
    this.activeConfigPath = pathInfo.activeConfigPath ?? '';
    this.delayGeneration = snap.delayGeneration;
    this.lastErrorText = snap.lastErrorText || (snap.lastError ? formatControlError(snap.lastError) : '');
    this.nodeCount = summary.nodeCount;
    this.groupCount = summary.groupCount;
    this.ruleCount = summary.ruleCount;
    this.nodes = summary.nodeNames.map((name: string): NodeItemVm => ({
      name,
      selected: name === this.selectedNode,
      delayMs: -1
    }));
  }

  private switchTab(tab: number): void {
    this.currentTab = tab;
    if (this.breakpoint === 'sm') {
      this.tabsController.changeIndex(tab);
    }
    if (tab === NODES_TAB && this.vpnState === 'Running') {
      void this.syncControllerProxies();
    }
    if (tab === SETTINGS_TAB && this.vpnState === 'Running') {
      void this.refreshTelemetry();
    } else {
      this.stopLogsPolling();
    }
  }

  private applyActiveGroup(groupName: string): void {
    const target = this.controllerGroups.find((g: ControllerProxyInfo): boolean => g.name === groupName);
    if (!target) return;
    this.activeProxyGroup = target.name;
    this.selectedNode = target.now ?? '';
    const orderedNames: string[] = (Array.isArray(target.all) && target.all.length > 0) ? target.all : [];
    this.nodes = orderedNames.map((name: string): NodeItemVm => {
      const cached = this.nodeDelayCache.get(name);
      return {
        name,
        selected: name === this.selectedNode,
        delayMs: cached !== undefined ? cached : -1
      };
    });
  }

  private handleSelectGroup(groupName: string): void {
    if (!groupName || groupName === this.activeProxyGroup) return;
    this.applyActiveGroup(groupName);
    this.showFeedback(`已切换策略组：${groupName}`);
  }

  private async handleRouteModeChange(mode: string): Promise<void> {
    const previous = this.routeMode;
    if (this.vpnState === 'Running') {
      this.routeMode = mode;
      const res = await ClashicControlClient.setRouteMode(mode);
      if (res.ok) {
        ClashicControlClient.saveRouteModePreference(mode, false);
        this.showFeedback(`路由模式已切换为 ${mode}（热切换生效）。`);
      } else {
        this.routeMode = previous;
        this.showFeedback(`路由模式切换失败，已回滚为 ${previous}：${formatControlError(res.error)}`);
      }
      return;
    }
    this.routeMode = mode;
    const saved = ClashicControlClient.saveRouteModePreference(mode);
    this.showFeedback(saved
      ? `路由模式已设为 ${mode}（内核未运行，偏好已保存，下次启动内核时自动下发）。`
      : `路由模式已设为 ${mode}（偏好保存失败，仅本次界面生效）。`);
  }

  private async applyPendingRouteMode(): Promise<void> {
    const pending = ClashicControlClient.peekPendingRouteMode();
    if (pending.length === 0) return;
    const res = await ClashicControlClient.setRouteMode(pending);
    if (res.ok) {
      ClashicControlClient.clearPendingRouteMode();
      this.routeMode = pending;
      this.showFeedback(`内核已启动，按保存的偏好应用路由模式 ${pending}。`);
    } else {
      this.showFeedback(`应用保存的路由模式 ${pending} 失败：${formatControlError(res.error)}`);
    }
  }

  private async syncControllerProxies(): Promise<void> {
    this.ensureControlReady();
    const res = await ClashicControlClient.fetchControllerProxies();
    if (!res.ok) return;
    const selectors = res.groups.filter((g: ControllerProxyInfo): boolean => g.type === 'Selector');
    this.controllerGroups = selectors;
    this.selectorGroups = selectors.map((g: ControllerProxyInfo): string => g.name);
    for (let i = 0; i < res.proxies.length; i++) {
      const p = res.proxies[i];
      if (p.delayMs >= 0) {
        this.nodeDelayCache.set(p.name, p.delayMs);
      }
    }
    if (selectors.length === 0) {
      if (res.primaryGroup.length > 0) this.activeProxyGroup = res.primaryGroup;
      if (res.currentNode.length > 0) this.selectedNode = res.currentNode;
      return;
    }
    const stillExists = selectors.some((g: ControllerProxyInfo): boolean => g.name === this.activeProxyGroup);
    let chosen = stillExists ? this.activeProxyGroup : '';
    if (!chosen) {
      const nonGlobal = selectors.find((g: ControllerProxyInfo): boolean => g.name !== 'GLOBAL');
      chosen = nonGlobal ? nonGlobal.name : selectors[0].name;
    }
    this.applyActiveGroup(chosen);
  }

  private openImportSheet(): void {
    this.importMode = 'menu';
    this.importDraft = '';
    this.importSheetVisible = true;
  }

  private async handleToggleVpn(): Promise<void> {
    this.ensureControlReady();
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (this.vpnState === 'Running' || this.vpnState === 'CoreStarting' || this.vpnState === 'TunReady' || this.vpnState === 'PreparingVpn') {
      const stopId = this.activeRequestId || this.makeRequestId();
      const stopCmd: VpnControlCommand = {
        version: 2,
        id: stopId,
        action: 'stop',
        groupIndex: 0,
        timeoutMs: 10000,
        listenerConsent: false
      };
      try { await writeVpnCommand(context, stopCmd); } catch (_) { /* best-effort */ }
      const stopRes = ClashicControlClient.stopVpn();
      try {
        await vpnExtension.stopVpnExtensionAbility({
          bundleName: context.abilityInfo.bundleName,
          abilityName: 'ClashicVpnAbility'
        });
      } catch (_) { /* extension may already be stopped */ }
      this.activeRequestId = '';
      this.stopStatusPolling();
      this.syncSnapshot();
      this.showFeedback(stopRes.ok ? 'VPN 已停止。' : formatControlError(stopRes.error));
      return;
    }

    if (this.profiles.length === 0 || !this.activeProfileId) {
      this.switchTab(CONFIG_TAB);
      this.openImportSheet();
      return;
    }

    const startRes = ClashicControlClient.beginStart(this.activeProfileId);
    const reqId = this.makeRequestId();
    this.activeRequestId = reqId;
    const startCmd: VpnControlCommand = {
      version: 2,
      id: reqId,
      action: 'start',
      groupIndex: 0,
      timeoutMs: 15000,
      listenerConsent: false
    };
    this.syncSnapshot();
    try {
      await writeVpnCommand(context, startCmd);
      await vpnExtension.startVpnExtensionAbility({
        bundleName: context.abilityInfo.bundleName,
        abilityName: 'ClashicVpnAbility'
      });
      this.startStatusPolling();
      this.showFeedback(`已发起连接（runId=${startRes.runId}）。`);
    } catch (error) {
      const msg = error instanceof Error ? error.message : String(error);
      ClashicControlClient.failTransition(startRes.runId, 'VPN_EXT_START_FAILED', msg);
      this.activeRequestId = '';
      this.stopStatusPolling();
      this.syncSnapshot();
      this.showFeedback(`启动 VPN 失败：${msg}`);
    }
  }

  private deriveProfileLabel(raw: string, fallback: string): string {
    const hash = raw.indexOf('#');
    if (hash >= 0 && raw.indexOf('://') >= 0 && !raw.includes('\n')) {
      try {
        const name = decodeURIComponent(raw.slice(hash + 1)).trim();
        if (name.length > 0 && name.length <= 48) return name;
      } catch (_) { /* ignore bad percent escape */ }
    }
    return fallback;
  }

  private async handleImportPayload(rawText: string, label: string): Promise<void> {
    this.ensureControlReady();
    const cleaned = rawText.trim();
    if (cleaned.length === 0) {
      this.showFeedback('输入内容为空，未导入。');
      return;
    }
    const effectiveLabel = this.deriveProfileLabel(cleaned, label);
    this.busy = true;
    this.importSheetVisible = false;
    this.showFeedback(`正在导入${effectiveLabel}……`);
    try {
      const res: ImportResultDto = await ClashicControlClient.parseAndImportPayloadAsync(cleaned, effectiveLabel);
      this.syncSnapshot();
      if (res.ok) {
        this.importDraft = '';
        this.showFeedback(`${effectiveLabel}导入成功（${res.byteSize ?? 0} B${res.redirectCount ? `，重定向 ${res.redirectCount} 次` : ''}）。`);
      } else {
        this.showFeedback(`${effectiveLabel}导入失败：${formatControlError(res.error)}`);
      }
    } catch (error) {
      this.showFeedback(`${effectiveLabel}导入异常：${error instanceof Error ? error.message : String(error)}`);
    } finally {
      this.busy = false;
    }
  }

  private async handleImportQr(): Promise<void> {
    this.ensureControlReady();
    this.importSheetVisible = false;
    this.busy = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const scanned = await scanConfigQr(context);
      if (scanned.status === 'cancelled') {
        this.showFeedback('已取消扫码。');
        return;
      }
      if (scanned.status === 'unavailable' || !scanned.text) {
        this.showFeedback(`扫码失败（code=${scanned.errorCode ?? 'UNKNOWN'}）${scanned.errorMessage ? ' ' + scanned.errorMessage : ''}`);
        return;
      }
      this.busy = false;
      await this.handleImportPayload(scanned.text, '二维码配置');
    } catch (error) {
      this.showFeedback(`扫码异常：${error instanceof Error ? error.message : String(error)}`);
    } finally {
      this.busy = false;
    }
  }

  private async handleImportFile(): Promise<void> {
    this.ensureControlReady();
    this.importSheetVisible = false;
    this.busy = true;
    this.statusMessage = '正在读取本地文件……';
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const picker = new OhosFilePickerAdapter(context);
      const bytes = await picker.pickAndReadBytes(MAX_PROFILE_BYTES);
      if (!bytes || bytes.length === 0) {
        this.showFeedback('未选择文件，或文件为空。');
        return;
      }
      const copy = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      const res = ClashicControlClient.importRawFileBytes(copy, '本地配置');
      this.syncSnapshot();
      this.showFeedback(res.ok ? `本地配置导入成功（${res.byteSize ?? bytes.length} B）。` : formatControlError(res.error));
    } catch (error) {
      this.showFeedback(`文件导入失败：${error instanceof Error ? error.message : String(error)}`);
    } finally {
      this.busy = false;
    }
  }

  private async handleRefreshProfile(id: string): Promise<void> {
    this.ensureControlReady();
    if (this.refreshingId !== '') return;
    this.refreshingId = id;
    this.showFeedback('正在刷新订阅……');
    try {
      const res = await ClashicControlClient.refreshProfileAsync(id);
      this.syncSnapshot();
      if (res.ok) {
        this.showFeedback(`刷新成功（${res.byteSize ?? 0} B，重定向 ${res.redirectCount ?? 0} 次）。`);
      } else {
        this.showFeedback(`刷新失败，已保留旧配置：${formatControlError(res.error)}`);
      }
    } catch (error) {
      this.showFeedback(`刷新异常：${error instanceof Error ? error.message : String(error)}`);
    } finally {
      this.refreshingId = '';
    }
  }

  private handleSwitchProfile(id: string): void {
    this.ensureControlReady();
    const wasRunning = this.vpnState === 'Running';
    const res = ClashicControlClient.switchProfile(id, true, true);
    this.selectedNode = '';
    this.syncSnapshot();
    if (res.ok) {
      if (wasRunning) {
        const reqId = this.makeRequestId();
        this.activeRequestId = reqId;
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const cmd: VpnControlCommand = {
          version: 2,
          id: reqId,
          action: 'start',
          groupIndex: 0,
          timeoutMs: 15000,
          listenerConsent: false
        };
        void writeVpnCommand(context, cmd).then((): void => {
          this.startStatusPolling();
          this.showFeedback('已无锁热切换，正在重载 VPN 内核…');
        }).catch((err: Error): void => {
          this.showFeedback(`配置已切换，但通知 VPN 进程重载失败：${err.message}`);
        });
      } else {
        this.showFeedback(res.usedHotReload ? '已热切换配置。' : '已切换活动配置。');
      }
    } else if (res.rolledBack) {
      this.showFeedback(`切换失败已回滚：${formatControlError(res.error)}`);
    } else {
      this.showFeedback(`切换失败：${formatControlError(res.error)}`);
    }
  }

  private handleDeleteProfile(id: string): void {
    this.ensureControlReady();
    const res = ClashicControlClient.deleteProfile(id);
    this.syncSnapshot();
    this.showFeedback(res.ok ? '已删除配置。' : formatControlError(res.error));
  }

  private handleSelectNode(name: string): void {
    this.ensureControlReady();
    const prevNode = this.selectedNode;
    const group = this.activeProxyGroup;
    if (!group) {
      this.showFeedback('请先连接 VPN 并刷新策略组。');
      return;
    }
    ClashicControlClient.optimisticSelectProxy(group, name);
    this.selectedNode = name;
    this.nodes = this.nodes.map((n: NodeItemVm): NodeItemVm => ({ name: n.name, selected: n.name === name, delayMs: n.delayMs }));
    if (this.vpnState === 'Running') {
      void ClashicControlClient.selectControllerProxy(group, name).then((res): void => {
        if (res.ok) {
          const idx = this.controllerGroups.findIndex((g: ControllerProxyInfo): boolean => g.name === group);
          if (idx >= 0) {
            this.controllerGroups[idx].now = name;
          }
          this.showFeedback(`已切换 [${group}] → ${name}`);
        } else {
          this.selectedNode = prevNode;
          this.nodes = this.nodes.map((n: NodeItemVm): NodeItemVm => ({ name: n.name, selected: n.name === prevNode, delayMs: n.delayMs }));
          this.showFeedback(`切换失败已回滚：${formatControlError(res.error)}`);
        }
      });
    } else {
      ClashicControlClient.confirmSelectProxy(group, name);
      this.showFeedback(`已选中节点：${name}（连接后生效）`);
    }
  }

  private handleRestoreAuto(): void {
    this.ensureControlReady();
    ClashicControlClient.cancelDelayTests();
    const group = this.activeProxyGroup;
    if (group) {
      ClashicControlClient.optimisticSelectProxy(group, '');
    }
    this.selectedNode = '';
    this.syncSnapshot();
    if (this.vpnState === 'Running') {
      void this.syncControllerProxies();
    }
    this.showFeedback('已刷新策略组状态。');
  }

  private handleTestAll(): void {
    this.ensureControlReady();
    const gen = ClashicControlClient.nextDelayGeneration().generation ?? 0;
    this.delayGeneration = gen;
    if (this.vpnState !== 'Running') {
      this.showFeedback('请先连接 VPN 后再测速。');
      return;
    }
    const targetNames = this.nodes.map((n: NodeItemVm): string => n.name);
    if (targetNames.length === 0) {
      this.showFeedback('当前没有可测速的节点。');
      return;
    }
    this.testingDelays = true;
    const groupName = this.activeProxyGroup.trim();
    if (groupName.length > 0) {
      this.showFeedback(`正在批量测速策略组 ${groupName}（#${gen}）…`);
      void this.runGroupDelayOrFallback(gen, groupName, targetNames);
    } else {
      this.showFeedback(`正在测速（#${gen}，共 ${targetNames.length} 项）…`);
      void this.runDelayTests(gen, targetNames);
    }
  }

  private async runGroupDelayOrFallback(gen: number, groupName: string, fallbackNames: string[]): Promise<void> {
    try {
      const resp = await ClashicControlClient.fetchGroupDelay(groupName, DEFAULT_PROBE_URL, 5000);
      if (!ClashicControlClient.isDelayGenerationCurrent(gen)) return;
      if (resp.ok) {
        const updated = [...this.nodes];
        let okCount = 0;
        for (let i = 0; i < resp.result.delays.length; i++) {
          const entry = resp.result.delays[i];
          this.nodeDelayCache.set(entry.node, entry.delayMs);
          if (entry.delayMs > 0) okCount++;
          const idx = updated.findIndex((n: NodeItemVm): boolean => n.name === entry.node);
          if (idx >= 0) {
            updated[idx] = { name: updated[idx].name, selected: updated[idx].selected, delayMs: entry.delayMs };
          }
        }
        this.nodes = updated;
        this.showFeedback(`批量测速完成：${okCount}/${resp.result.delays.length} 可用`);
        return;
      }
      if (resp.httpStatus === 404 || resp.httpStatus === 501) {
        await this.runDelayTests(gen, fallbackNames);
        return;
      }
      this.showFeedback(`批量测速失败：${formatControlError(resp.error)}`);
    } finally {
      if (ClashicControlClient.isDelayGenerationCurrent(gen)) {
        this.testingDelays = false;
      }
    }
  }

  private async runDelayTests(gen: number, names: string[]): Promise<void> {
    try {
      let okCount = 0;
      const batchSize = 4;
      for (let i = 0; i < names.length; i += batchSize) {
        if (!ClashicControlClient.isDelayGenerationCurrent(gen)) return;
        const chunk = names.slice(i, i + batchSize);
        const results = await Promise.all(
          chunk.map((name: string) => ClashicControlClient.testNodeDelay(name, DEFAULT_PROBE_URL, 5000))
        );
        if (!ClashicControlClient.isDelayGenerationCurrent(gen)) return;
        const updated = [...this.nodes];
        for (let j = 0; j < results.length; j++) {
          const r = results[j];
          this.nodeDelayCache.set(r.node, r.delayMs);
          if (r.delayMs > 0) okCount++;
          const idx = updated.findIndex((n: NodeItemVm): boolean => n.name === r.node);
          if (idx >= 0) {
            updated[idx] = { name: updated[idx].name, selected: updated[idx].selected, delayMs: r.delayMs };
          }
        }
        this.nodes = updated;
      }
      if (ClashicControlClient.isDelayGenerationCurrent(gen)) {
        this.showFeedback(`测速完成：${okCount}/${names.length} 可用`);
      }
    } finally {
      if (ClashicControlClient.isDelayGenerationCurrent(gen)) {
        this.testingDelays = false;
      }
    }
  }

  private async refreshTelemetry(): Promise<void> {
    if (this.vpnState !== 'Running') return;
    try {
      const verRes = await ClashicControlClient.fetchVersion();
      if (verRes.ok) {
        this.kernelHostVersion = verRes.hostVersion;
        this.kernelVersion = verRes.version;
        this.kernelSchemaVersion = verRes.snapshotSchemaVersion;
        this.kernelXhttpText = verRes.xhttpSupported === null ? '—' : (verRes.xhttpSupported ? 'true' : 'false');
      }
    } catch (_) { /* silent degrade */ }
    try {
      const memRes = await ClashicControlClient.fetchMemory();
      if (memRes.ok) {
        this.memoryInuseBytes = memRes.inuseBytes;
        this.memoryLimitBytes = memRes.oslimitBytes;
      }
    } catch (_) { /* silent degrade */ }
  }

  private async handleUpdateGeoDatabases(): Promise<void> {
    if (this.vpnState !== 'Running' || this.geoUpdating) return;
    this.geoUpdating = true;
    this.geoStatusText = '正在更新 Geo 数据库…';
    try {
      const res = await ClashicControlClient.updateGeoDatabases();
      if (res.ok) {
        this.geoStatusText = 'Geo 数据库更新成功并已热刷新';
        this.showFeedback(this.geoStatusText);
      } else {
        this.geoStatusText = `更新失败：${formatControlError(res.error)}`;
        this.showFeedback(this.geoStatusText);
      }
    } finally {
      this.geoUpdating = false;
    }
  }

  private async refreshConnections(): Promise<void> {
    if (this.vpnState !== 'Running') return;
    const res = await ClashicControlClient.fetchConnections();
    if (res.ok) {
      this.connections = res.snapshot.connections;
      this.connectionsUploadTotal = res.snapshot.uploadTotal;
      this.connectionsDownloadTotal = res.snapshot.downloadTotal;
    } else {
      this.showFeedback(`拉取连接失败：${formatControlError(res.error)}`);
    }
  }

  private async handleCloseConnection(id: string): Promise<void> {
    const res = await ClashicControlClient.closeConnection(id);
    if (res.ok) {
      await this.refreshConnections();
    } else {
      this.showFeedback(`断开连接失败：${formatControlError(res.error)}`);
    }
  }

  private async handleCloseAllConnections(): Promise<void> {
    const res = await ClashicControlClient.closeAllConnections();
    if (res.ok) {
      this.connections = [];
      await this.refreshConnections();
      this.showFeedback('已清空全部活跃连接');
    } else {
      this.showFeedback(`清空连接失败：${formatControlError(res.error)}`);
    }
  }

  private startLogsPolling(): void {
    this.stopLogsPolling();
    if (this.logsPaused || this.currentTab !== SETTINGS_TAB || this.vpnState !== 'Running') return;
    this.logsPollTimer = setInterval((): void => {
      if (!this.logsPaused && this.currentTab === SETTINGS_TAB && this.vpnState === 'Running') {
        void this.refreshLogs(this.logsFilterLevel);
      } else {
        this.stopLogsPolling();
      }
    }, 3000);
  }

  private stopLogsPolling(): void {
    if (this.logsPollTimer >= 0) {
      clearInterval(this.logsPollTimer);
      this.logsPollTimer = -1;
    }
  }

  private async refreshLogs(level: string): Promise<void> {
    if (this.vpnState !== 'Running') return;
    const res = await ClashicControlClient.fetchLogs(level, 100, 3000);
    if (res.ok) {
      this.logsWindowOnly = res.result.windowOnly;
      if (res.result.entries.length > 0) {
        this.logs = res.result.entries;
      }
    }
  }

  private async handleRunRuleMatch(host: string, dstPort: number, network: string): Promise<void> {
    this.ruleMatchBusy = true;
    this.ruleMatchError = '';
    try {
      const res = await ClashicControlClient.matchRule({ host, dstPort, network });
      if (res.ok) {
        this.ruleMatchResult = res.result;
      } else {
        this.ruleMatchResult = null;
        this.ruleMatchError = formatControlError(res.error);
      }
    } finally {
      this.ruleMatchBusy = false;
    }
  }

  private statusAccent(): string {
    if (this.vpnState === 'Running') return '#65E6B6';
    if (this.vpnState === 'Error') return '#FFCD85';
    return '#A9E3EF';
  }

  private vpnStateLabel(): string {
    switch (this.vpnState) {
      case 'Running': return '已连接';
      case 'PreparingVpn': return '正在申请 VPN…';
      case 'TunReady': return 'TUN 已就绪…';
      case 'CoreStarting': return '正在启动内核…';
      case 'Switching': return '正在切换配置…';
      case 'Stopping': return '正在停止…';
      case 'Error': return '连接异常';
      default: return '未连接';
    }
  }

  private primaryButtonLabel(): string {
    if (this.vpnState === 'Running') return '断开连接';
    if (this.vpnState === 'PreparingVpn' || this.vpnState === 'TunReady' || this.vpnState === 'CoreStarting') return '取消连接';
    if (this.profiles.length === 0) return '导入配置';
    return '连接';
  }

  private contentMaxWidth(): number {
    if (this.breakpoint === 'lg') return 1080;
    if (this.breakpoint === 'md') return 780;
    return 600;
  }

  private horizontalPadding(): number {
    if (this.breakpoint === 'lg') return 32;
    if (this.breakpoint === 'md') return 24;
    return 16;
  }

  @Builder
  AmbientBackdrop() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column().width('100%').height('100%').backgroundColor(CLASHIC_CANVAS)
      Circle().width(340).height(340).fill(CLASHIC_AMBIENT_ORB_A).blur(90).translate({ x: 96, y: -96 })
      Circle().width(280).height(280).fill(CLASHIC_AMBIENT_ORB_B).blur(80).position({ x: -90, y: '58%' })
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.None)
  }

  @Builder
  PageTitle(title: string, subtitle?: string) {
    Column({ space: 4 }) {
      Text(title).width('100%').fontSize(this.breakpoint === 'lg' ? 32 : 34)
        .fontWeight(FontWeight.Bold).fontColor(CLASHIC_TEXT).letterSpacing(-0.4)
      if (subtitle && subtitle.length > 0) {
        Text(subtitle).width('100%').fontSize(13).fontColor(CLASHIC_MUTED)
      }
    }.width('100%').padding({ left: 2, right: 2, top: 6, bottom: 2 })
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
              Text(`mortis · ${this.vpnState}`).fontSize(13).fontWeight(FontWeight.Medium).fontColor('#C9EFF4')
            }
            Text(this.vpnStateLabel()).width('100%').fontSize(27).fontWeight(FontWeight.Bold).fontColor('#F3FCFF')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Stack() {
            Circle().width(62).height(62).fill('#2868DFE7').border({ width: 0.75, color: '#45B8F3FA' })
            SymbolGlyph($r('sys.symbol.lock_shield_fill')).fontSize(31).fontColor([this.statusAccent()])
          }.width(62).height(62)
        }.width('100%')

        Text(this.activeProfileName ? `活动配置：${this.activeProfileName}` : '尚未导入配置，导入后即可一键连接。')
          .width('100%').fontSize(14).lineHeight(22).fontColor('#D9EFF4')

        Button(this.primaryButtonLabel(), { type: ButtonType.Capsule })
          .width('100%').constraintSize({ minHeight: 50 })
          .fontSize(16).fontWeight(FontWeight.Bold).fontColor('#0F3742')
          .backgroundColor('#F2FCFE')
          .onClick((): void => { void this.handleToggleVpn(); })
      }.width('100%').alignItems(HorizontalAlign.Start).padding(22)
    }.width('100%').borderRadius(CLASHIC_RADIUS_HERO).clip(true)
    .border({ width: 0.75, color: CLASHIC_HERO_BORDER })
    .linearGradient({ angle: 122, colors: [['#0D3440', 0], ['#0B5A66', 1]] })
    .shadow({ radius: 22, color: CLASHIC_SHADOW, offsetY: 8 })
  }

  @Builder
  ErrorBanner() {
    if (this.lastErrorText.length > 0) {
      Row({ space: 10 }) {
        Text(this.lastErrorText).fontSize(13).fontColor(CLASHIC_TEXT).layoutWeight(1)
        Button('清除', { type: ButtonType.Capsule }).height(30).fontSize(12)
          .fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
          .onClick((): void => {
            ClashicControlClient.clearError();
            this.syncSnapshot();
          })
      }.width('100%').padding(12).borderRadius(CLASHIC_RADIUS_INNER)
      .backgroundColor(CLASHIC_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
    }
  }

  private activeGroupType(): string {
    const found = this.controllerGroups.find((g: ControllerProxyInfo): boolean => g.name === this.activeProxyGroup);
    if (found && found.type && found.type.length > 0) {
      return found.type;
    }
    return 'Selector';
  }

  @Builder
  MetricTile(label: string, value: string, highlight: boolean) {
    Column({ space: 4 }) {
      Text(label).fontSize(11).fontColor(CLASHIC_MUTED).width('100%')
      Text(value)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(highlight ? CLASHIC_BRAND : CLASHIC_TEXT)
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .padding(12)
    .borderRadius(CLASHIC_RADIUS_INNER)
    .backgroundColor(CLASHIC_TINT)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  HomeStatusGrid() {
    Column({ space: 10 }) {
      Text('运行架构与状态').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT).width('100%')
      Row({ space: 10 }) {
        this.MetricTile('数据面内核', 'mutsumi v1.3.1', false)
        this.MetricTile('控制面', 'mortis (ArkTS)', false)
      }.width('100%')
      Row({ space: 10 }) {
        this.MetricTile('状态机阶段', this.vpnState, true)
        this.MetricTile('测速代际', `#${this.delayGeneration}`, false)
      }.width('100%')
      if (this.activeConfigPath.length > 0) {
        Column({ space: 3 }) {
          Text('活动配置路径').fontSize(11).fontColor(CLASHIC_MUTED)
          Text(this.activeConfigPath).fontSize(12).fontColor(CLASHIC_SECONDARY)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ top: 2 })
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%').padding(16)
    .borderRadius(CLASHIC_RADIUS_CARD)
    .backgroundColor(CLASHIC_CARD)
    .border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  QuickProfileCard() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Row() { SymbolGlyph($r('sys.symbol.folder_fill')).fontSize(21).fontColor([CLASHIC_BRAND]) }
          .width(44).height(44).justifyContent(FlexAlign.Center)
          .backgroundColor(CLASHIC_TINT).borderRadius(CLASHIC_RADIUS_ICON)
        Column({ space: 4 }) {
          Text('当前配置').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT).width('100%')
          Text(this.profiles.length > 0 ? `${this.nodeCount} 个节点 · ${this.groupCount} 个策略组 · ${this.ruleCount} 条规则` : '点击导入配置')
            .fontSize(13).fontColor(CLASHIC_SECONDARY).width('100%')
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([CLASHIC_MUTED])
      }.width('100%').padding(14)
    }.width('100%').padding(0).borderRadius(CLASHIC_RADIUS_CARD)
    .backgroundColor(CLASHIC_CARD).border({ width: 0.5, color: CLASHIC_SURFACE_BORDER })
    .onClick((): void => this.switchTab(CONFIG_TAB))
  }

  @Builder
  ImportRow(title: string, icon: Resource, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Row() { SymbolGlyph(icon).fontSize(19).fontColor([CLASHIC_BRAND]) }
          .width(36).height(36).borderRadius(CLASHIC_RADIUS_ICON_SM)
          .backgroundColor(CLASHIC_TINT).justifyContent(FlexAlign.Center)
        Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([CLASHIC_MUTED])
      }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 })
    }.width('100%').padding(0).borderRadius(CLASHIC_RADIUS_INNER).backgroundColor(CLASHIC_CANVAS)
    .onClick(action)
  }

  @Builder
  ImportSheet() {
    Column({ space: 10 }) {
      if (this.importMode === 'readme') {
        ClashicReadmeImport({
          onBack: (): void => { this.importMode = 'menu'; },
          onImported: (result: ImportResultDto): void => {
            this.importSheetVisible = false;
            this.importMode = 'menu';
            this.syncSnapshot();
            this.showFeedback(`README 订阅导入成功（${result.panelType ?? 'panel'}，${result.byteSize ?? 0} B）。`);
          }
        })
      } else if (this.importMode === 'url') {
        Text('订阅链接 / 节点 URI / YAML').width('100%').fontSize(16).fontWeight(FontWeight.Medium).fontColor(CLASHIC_TEXT)
        TextInput({ placeholder: 'https:// / clash:// / vless:// / YAML', text: this.importDraft })
          .width('100%').height(48).borderRadius(CLASHIC_RADIUS_INNER)
          .backgroundColor(CLASHIC_CANVAS).fontColor(CLASHIC_TEXT)
          .onChange((v: string) => { this.importDraft = v; })
          .onSubmit((): void => { void this.handleImportPayload(this.importDraft, '订阅配置'); })
        Row({ space: 10 }) {
          Button('返回', { type: ButtonType.Capsule }).height(44).layoutWeight(1)
            .fontColor(CLASHIC_BRAND).backgroundColor(CLASHIC_TINT)
            .onClick((): void => { this.importMode = 'menu'; })
          Button('导入', { type: ButtonType.Capsule }).height(44).layoutWeight(2)
            .backgroundColor(CLASHIC_BRAND).fontColor(CLASHIC_BRAND_ON)
            .enabled(this.importDraft.trim().length > 0 && !this.busy)
            .onClick((): void => { void this.handleImportPayload(this.importDraft, '订阅配置'); })
        }.width('100%')
      } else {
        this.ImportRow('配置文件（≤16 MiB）', $r('sys.symbol.folder'), (): void => { void this.handleImportFile(); })
        this.ImportRow('订阅链接 / URI / YAML', $r('sys.symbol.network_acceleration'), (): void => { this.importMode = 'url'; })
        this.ImportRow('README / 面板登录', $r('sys.symbol.list_bullet'), (): void => { this.importMode = 'readme'; })
        this.ImportRow('扫描二维码', $r('sys.symbol.qrcode'), (): void => { void this.handleImportQr(); })
      }
    }.width('100%').padding({ left: 20, right: 20, top: 8, bottom: 24 }).alignItems(HorizontalAlign.Start)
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
          SymbolGlyph(icon).fontSize(20).fontColor([this.currentTab === index ? CLASHIC_BRAND : CLASHIC_SECONDARY])
          Text(title).fontSize(15).fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.currentTab === index ? CLASHIC_BRAND : CLASHIC_TEXT).layoutWeight(1)
        }.width('100%').padding({ left: 14, right: 14, top: 11, bottom: 11 })
      } else {
        Column({ space: 4 }) {
          SymbolGlyph(icon).fontSize(21).fontColor([this.currentTab === index ? CLASHIC_BRAND : CLASHIC_SECONDARY])
          Text(title).fontSize(11).fontColor(this.currentTab === index ? CLASHIC_BRAND : CLASHIC_SECONDARY)
        }.width('100%').padding({ top: 10, bottom: 10 }).justifyContent(FlexAlign.Center)
      }
    }.width('100%').padding(0).borderRadius(CLASHIC_RADIUS_INNER)
    .backgroundColor(this.currentTab === index ? CLASHIC_TINT : Color.Transparent)
    .onClick((): void => this.switchTab(index))
  }

  @Builder
  PageBody(tab: number) {
    Scroll() {
      Column({ space: 14 }) {
        if (tab === CONNECTION_TAB) {
          this.PageTitle('CLASHIC', 'mutsumi v1.3.1 · mortis control plane')
          this.ConnectionCard()
          this.ErrorBanner()
          this.QuickProfileCard()
          this.HomeStatusGrid()
        } else if (tab === CONFIG_TAB) {
          this.PageTitle('配置')
          ClashicConfig({
            profiles: this.profiles,
            activeProfileId: this.activeProfileId,
            nodeCount: this.nodeCount,
            groupCount: this.groupCount,
            ruleCount: this.ruleCount,
            statusMessage: this.statusMessage,
            busy: this.busy,
            refreshingId: this.refreshingId,
            onImport: (): void => this.openImportSheet(),
            onSwitch: (id: string): void => this.handleSwitchProfile(id),
            onRefresh: (id: string): void => { void this.handleRefreshProfile(id); },
            onDelete: (id: string): void => this.handleDeleteProfile(id)
          })
        } else if (tab === NODES_TAB) {
          this.PageTitle('节点')
          ClashicNodes({
            profileReady: this.profiles.length > 0,
            selectorGroups: this.selectorGroups,
            activeGroup: this.activeProxyGroup,
            activeGroupType: this.activeGroupType(),
            nodes: this.nodes,
            selectedNode: this.selectedNode,
            probeUrl: DEFAULT_PROBE_URL,
            statusMessage: this.statusMessage,
            testing: this.testingDelays,
            onImport: (): void => { this.switchTab(CONFIG_TAB); this.openImportSheet(); },
            onSelectGroup: (name: string): void => this.handleSelectGroup(name),
            onSelectNode: (name: string): void => this.handleSelectNode(name),
            onTestAll: (): void => this.handleTestAll(),
            onRestoreAuto: (): void => this.handleRestoreAuto(),
            onRefreshGroups: (): void => { void this.syncControllerProxies(); }
          })
        } else {
          this.PageTitle('设置')
          ClashicSettings({
            routeMode: this.routeMode,
            logLevel: this.logLevel,
            hasError: this.lastErrorText.length > 0,
            kernelRunning: this.vpnState === 'Running',
            kernelHostVersion: this.kernelHostVersion,
            kernelVersion: this.kernelVersion,
            kernelXhttpText: this.kernelXhttpText,
            kernelSchemaVersion: this.kernelSchemaVersion,
            memoryInuseBytes: this.memoryInuseBytes,
            memoryLimitBytes: this.memoryLimitBytes,
            geoUpdating: this.geoUpdating,
            geoStatusText: this.geoStatusText,
            connections: this.connections,
            connectionsUploadTotal: this.connectionsUploadTotal,
            connectionsDownloadTotal: this.connectionsDownloadTotal,
            logs: this.logs,
            logsFilterLevel: this.logsFilterLevel,
            logsPaused: this.logsPaused,
            logsWindowOnly: this.logsWindowOnly,
            ruleMatchBusy: this.ruleMatchBusy,
            ruleMatchError: this.ruleMatchError,
            ruleMatchResult: this.ruleMatchResult,
            onRouteModeChange: (mode: string): void => {
              void this.handleRouteModeChange(mode);
            },
            onLogLevelChange: (level: string): void => {
              this.logLevel = level;
              this.showFeedback(`日志级别已设为 ${level}`);
            },
            onRefreshGroups: (): void => {
              void this.syncControllerProxies();
              this.showFeedback('正在刷新策略组与节点');
            },
            onClearError: (): void => {
              ClashicControlClient.clearError();
              this.syncSnapshot();
              this.showFeedback('已清除错误状态');
            },
            onRefreshTelemetry: (): void => {
              void this.refreshTelemetry();
            },
            onUpdateGeo: (): void => {
              void this.handleUpdateGeoDatabases();
            },
            onRefreshConnections: (): void => {
              void this.refreshConnections();
            },
            onCloseConnection: (id: string): void => {
              void this.handleCloseConnection(id);
            },
            onCloseAllConnections: (): void => {
              void this.handleCloseAllConnections();
            },
            onRefreshLogs: (level: string): void => {
              void this.refreshLogs(level);
              if (!this.logsPaused) {
                this.startLogsPolling();
              }
            },
            onChangeLogsLevel: (level: string): void => {
              this.logsFilterLevel = level;
              void this.refreshLogs(level);
            },
            onToggleLogsPaused: (): void => {
              this.logsPaused = !this.logsPaused;
              if (this.logsPaused) {
                this.stopLogsPolling();
              } else {
                this.startLogsPolling();
                void this.refreshLogs(this.logsFilterLevel);
              }
            },
            onClearLogs: (): void => {
              this.logs = [];
            },
            onRunRuleMatch: (host: string, dstPort: number, network: string): void => {
              void this.handleRunRuleMatch(host, dstPort, network);
            }
          })
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: this.contentMaxWidth() })
      .padding({
        left: this.horizontalPadding(),
        right: this.horizontalPadding(),
        top: Math.max(16, this.topInset + 8),
        bottom: this.breakpoint === 'sm' ? Math.max(108, this.bottomInset + 92) : Math.max(32, this.bottomInset + 20)
      })
    }.width('100%').height('100%').scrollBar(BarState.Off).align(Alignment.Top)
  }

  build() {
    Stack() {
      this.AmbientBackdrop()
      if (this.breakpoint === 'sm') {
        Tabs({ barPosition: BarPosition.End, index: this.currentTab, controller: this.tabsController }) {
          TabContent() { this.PageBody(CONNECTION_TAB) }.tabBar(this.TabIcon('连接', $r('sys.symbol.lock_shield'), CONNECTION_TAB))
          TabContent() { this.PageBody(CONFIG_TAB) }.tabBar(this.TabIcon('配置', $r('sys.symbol.folder'), CONFIG_TAB))
          TabContent() { this.PageBody(NODES_TAB) }.tabBar(this.TabIcon('节点', $r('sys.symbol.list_bullet'), NODES_TAB))
          TabContent() { this.PageBody(SETTINGS_TAB) }.tabBar(this.TabIcon('设置', $r('sys.symbol.gearshape'), SETTINGS_TAB))
        }
        .barBackgroundColor(CLASHIC_CARD)
        .onChange((index: number) => { this.currentTab = index; })
      } else {
        Row() {
          Column({ space: 8 }) {
            this.SidebarNavItem('连接', $r('sys.symbol.lock_shield'), CONNECTION_TAB)
            this.SidebarNavItem('配置', $r('sys.symbol.folder'), CONFIG_TAB)
            this.SidebarNavItem('节点', $r('sys.symbol.list_bullet'), NODES_TAB)
            this.SidebarNavItem('设置', $r('sys.symbol.gearshape'), SETTINGS_TAB)
          }
          .width(this.breakpoint === 'lg' ? 220 : 84)
          .height('100%')
          .padding({ left: 12, right: 12, top: Math.max(16, this.topInset + 8), bottom: 16 })
          .backgroundColor(CLASHIC_CARD)
          .border({ width: { right: 0.5 }, color: CLASHIC_SURFACE_BORDER })

          Column() { this.PageBody(this.currentTab) }.layoutWeight(1).height('100%')
        }.width('100%').height('100%')
      }
    }
    .width('100%').height('100%')
    .bindSheet($$this.importSheetVisible, this.ImportSheet(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      backgroundColor: CLASHIC_CARD
    })
  }
}
