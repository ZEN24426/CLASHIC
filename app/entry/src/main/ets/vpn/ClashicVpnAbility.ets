import { VpnExtensionAbility, connection } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import coreInfo from 'libclashic_core_info.so';
import { SystemProtection } from './SystemProtection';
import { SystemTunConnection } from './SystemTunConnection';
import { ClashicControlClient } from '../ClashicControlClient';
import { OhosStorageBackend } from '../control/OhosStorageBackend';
import { OhosHttpTransport } from '../control/OhosHttpTransport';
import { VpnControlCommand, VpnControlPhase, VpnControlStatus } from './VpnControlProtocol';
import { readVpnCommand, subscribeVpnCommands, writeVpnStatus } from './VpnControlJournal';

const TAG = 'ClashicVpn';
const DOMAIN = 0x0000;
const STOP_TIMEOUT_MS = 5000;

/**
 * VPN extension driven by the mortis control plane and the 10-symbol
 * mutsumi_embed.h NAPI bridge (libclashic_core_info.so).
 * Supports same-PID in-place reload via mutsumi_reload and network handoff
 * notifications via mutsumi_on_network_changed.
 */
export default class ClashicVpnAbility extends VpnExtensionAbility {
  private protection: SystemProtection = new SystemProtection();
  private tunAdapter: SystemTunConnection | undefined;
  private unsubscribeControl: (() => void) | undefined;
  private netConn: connection.NetConnection | undefined;
  private netConnInitialSeen: boolean = false;
  private controlTimer: number = -1;
  private destroyed: boolean = false;
  private activeEpoch: string = '';
  private activeSessionId: string = '';
  private activeReady: boolean = false;
  private activeRunId: number = 0;
  private activeProfileId: string = '';
  private activeTunFd: number = -1;
  private lastHandledSessionId: string = '';
  private busy: boolean = false;

  onCreate(_want: Want): void {
    hilog.info(DOMAIN, TAG, '[mortis-vpn] onCreate');
    void this.bootstrap();
  }

  private async bootstrap(): Promise<void> {
    const context = this.context;
    const filesDir = context.filesDir;
    if (!ClashicControlClient.hasConfiguredAdapters()) {
      ClashicControlClient.configureAdapters(new OhosStorageBackend(filesDir), new OhosHttpTransport());
    }
    ClashicControlClient.init(filesDir);

    this.registerNetworkObserver();

    try {
      const unsub = await subscribeVpnCommands(
        context,
        (_id: string | undefined): void => { void this.handleCommand(); },
        (): string | undefined => this.activeReady && this.activeSessionId.length > 0 ? this.activeSessionId : undefined
      );
      if (this.destroyed) { unsub(); return; }
      this.unsubscribeControl = unsub;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, '[mortis-vpn] subscribe failed: %{public}s', String(err));
    }

    await this.handleCommand();
    this.controlTimer = setInterval((): void => {
      void this.handleCommand();
    }, 2000);
  }

  private registerNetworkObserver(): void {
    try {
      const conn = connection.createNetConnection();
      this.netConn = conn;
      conn.on('netAvailable', (): void => {
        if (!this.netConnInitialSeen) {
          this.netConnInitialSeen = true;
          return;
        }
        this.notifyCoreNetworkChanged('netAvailable');
      });
      conn.on('netCapabilitiesChange', (): void => {
        if (!this.netConnInitialSeen) {
          this.netConnInitialSeen = true;
          return;
        }
        this.notifyCoreNetworkChanged('netCapabilitiesChange');
      });
      conn.register((err): void => {
        if (err) {
          hilog.warn(DOMAIN, TAG, '[mortis-vpn] netConnection register failed: %{public}s', String(err));
        }
      });
    } catch (err) {
      hilog.warn(DOMAIN, TAG, '[mortis-vpn] netConnection init failed: %{public}s', String(err));
    }
  }

  private notifyCoreNetworkChanged(reason: string): void {
    if (!this.activeReady || this.destroyed) return;
    void coreInfo.onNetworkChangedAsync().then((ok: number): void => {
      hilog.info(DOMAIN, TAG, '[mortis-vpn] mutsumi_on_network_changed reason=%{public}s ok=%{public}d', reason, ok);
    }).catch((err: Error): void => {
      hilog.warn(DOMAIN, TAG, '[mortis-vpn] mutsumi_on_network_changed failed: %{public}s', err.message);
    });
  }

  private async publishStatus(phase: VpnControlPhase): Promise<void> {
    if (!this.activeSessionId) return;
    const status: VpnControlStatus = {
      version: 1,
      id: this.activeSessionId,
      phase
    };
    try {
      await writeVpnStatus(this.context, status);
    } catch (_) { /* status journal best-effort */ }
  }

  private async handleCommand(): Promise<void> {
    if (this.destroyed || this.busy) return;
    let cmd: VpnControlCommand | undefined;
    try {
      cmd = await readVpnCommand(this.context);
    } catch (_) {
      return;
    }
    if (!cmd) return;
    if (cmd.action === 'start' && cmd.id !== this.lastHandledSessionId && this.activeSessionId !== cmd.id) {
      this.lastHandledSessionId = cmd.id;
      if (this.activeReady && this.activeEpoch.length > 0 && this.activeTunFd >= 0 && this.tunAdapter !== undefined) {
        hilog.info(DOMAIN, TAG, '[mortis-vpn] in-place reload from %{public}s to %{public}s (tunFd=%{public}d)',
          this.activeSessionId, cmd.id, this.activeTunFd);
        await this.reloadSession(cmd.id);
      } else {
        if (this.activeSessionId.length > 0 || this.activeEpoch.length > 0 || this.tunAdapter !== undefined) {
          hilog.info(DOMAIN, TAG, '[mortis-vpn] restarting from %{public}s to %{public}s', this.activeSessionId, cmd.id);
          await this.cleanupTunAndCore();
        }
        await this.startSession(cmd.id);
      }
    } else if (cmd.action === 'stop' && cmd.id !== this.lastHandledSessionId && (this.activeSessionId.length > 0 || this.activeEpoch.length > 0)) {
      this.lastHandledSessionId = cmd.id;
      await this.stopSession();
    }
  }

  private async reloadSession(sessionId: string): Promise<void> {
    this.busy = true;
    const filesDir = this.context.filesDir;
    const coreHome = `${filesDir}/clashic-core`;
    const prevSessionId = this.activeSessionId;
    try {
      ClashicControlClient.reloadVaultIndex();
      const mirrorDiag = ClashicControlClient.refreshActiveCoreMirror();
      const paths = ClashicControlClient.getActiveProfilePath();
      const profileId = paths.activeProfileId ?? '';
      const reloadStart = Date.now();
      const ok: number = await coreInfo.reloadAtEpochAsync(coreHome, this.activeEpoch);
      const reloadMs = Date.now() - reloadStart;
      let statusJson = '';
      try { statusJson = await coreInfo.statusJsonAsync(); } catch (_) { /* best-effort */ }
      hilog.info(DOMAIN, TAG,
        '[mortis-vpn] mutsumi_reload ok=%{public}d reloadMs=%{public}d bytes=%{public}d profile=%{public}s tunFd=%{public}d epoch=%{public}s status=%{public}s',
        ok, reloadMs, mirrorDiag.byteLen, profileId, this.activeTunFd, this.activeEpoch, statusJson);
      if (ok === 1) {
        this.activeSessionId = sessionId;
        this.activeProfileId = profileId;
        await this.publishStatus('active');
      } else {
        hilog.error(DOMAIN, TAG, '[mortis-vpn] in-place reload failed; keeping previous session %{public}s', prevSessionId);
        this.activeSessionId = sessionId;
        await this.publishStatus('unavailable');
        this.activeSessionId = prevSessionId;
      }
    } catch (error) {
      const msg = error instanceof Error ? error.message : String(error);
      hilog.error(DOMAIN, TAG, '[mortis-vpn] in-place reload exception: %{public}s', msg);
      this.activeSessionId = sessionId;
      await this.publishStatus('unavailable');
      this.activeSessionId = prevSessionId;
    } finally {
      this.busy = false;
    }
  }

  private async startSession(sessionId: string): Promise<void> {
    this.busy = true;
    const filesDir = this.context.filesDir;
    ClashicControlClient.reloadVaultIndex();
    const mirrorDiag = ClashicControlClient.refreshActiveCoreMirror();
    hilog.info(DOMAIN, TAG, '[mortis-vpn] core mirror normalized removed=%{public}d xhttpHits=%{public}d bytes=%{public}d',
      mirrorDiag.removed, mirrorDiag.xhttpMatches, mirrorDiag.byteLen);
    const paths = ClashicControlClient.getActiveProfilePath();
    const profileId = paths.activeProfileId ?? '';
    const summary = ClashicControlClient.getActiveProfileSummary();
    const startReq = ClashicControlClient.beginStart(profileId || 'active');
    this.activeRunId = startReq.runId;
    this.activeProfileId = profileId;
    this.activeSessionId = sessionId;

    await this.publishStatus('starting');
    hilog.info(DOMAIN, TAG, '[mortis-vpn] start runId=%{public}d profile=%{public}s nodes=%{public}d groups=%{public}d rules=%{public}d home=%{public}s',
      this.activeRunId, profileId, summary.nodeCount, summary.groupCount, summary.ruleCount, paths.coreHomeDir ?? `${filesDir}/clashic-core`);

    try {
      this.protection = new SystemProtection();
      const tun = new SystemTunConnection(this.context, this.protection, (step: number): void => {
        hilog.info(DOMAIN, 'ClashicStart', 'step %{public}d', step);
      });
      this.tunAdapter = tun;
      await tun.prepareProtection();
      const epoch: string = await coreInfo.lifecycleEpochAsync();
      this.activeEpoch = epoch;
      ClashicControlClient.markCoreStarting(this.activeRunId);

      const coreHome = `${filesDir}/clashic-core`;
      const launchStart = Date.now();
      const launched: number = await coreInfo.launchAtEpochAsync(coreHome, 'clashic-mortis', epoch);
      hilog.info(DOMAIN, TAG, '[mortis-vpn] launchAtEpochAsync result=%{public}d epoch=%{public}s launchMs=%{public}d',
        launched, epoch, Date.now() - launchStart);
      if (launched !== 1) {
        const msg = `mutsumi 内核启动返回失败 (code=${launched})，请检查配置 YAML`;
        ClashicControlClient.failTransition(this.activeRunId, 'CORE_LAUNCH_FAILED', msg);
        await this.publishStatus('unavailable');
        await this.cleanupTunAndCore();
        return;
      }

      const tunFd = await tun.create();
      hilog.info(DOMAIN, TAG,
        '[mortis-vpn] tun created fd=%{public}d cfg=172.19.0.1/30 route=0.0.0.0/0 dns=172.19.0.2 mtu=1400 ipv4=true ipv6=false blocking=false',
        tunFd);
      if (!Number.isSafeInteger(tunFd) || tunFd < 0) {
        const msg = `TUN 创建返回无效 fd=${tunFd}`;
        ClashicControlClient.failTransition(this.activeRunId, 'VPN_TUN_FD_INVALID', msg);
        await this.publishStatus('unavailable');
        await this.cleanupTunAndCore();
        return;
      }

      const tunMark = ClashicControlClient.markTunReady(this.activeRunId, tunFd);
      if (!tunMark.ok) {
        await this.cleanupTunAndCore();
        await this.publishStatus('cancelled');
        return;
      }

      const tunStarted: number = await coreInfo.startTunAtEpochAsync(tunFd, epoch);
      hilog.info(DOMAIN, TAG, '[mortis-vpn] startTunAtEpochAsync result=%{public}d tunFd=%{public}d epoch=%{public}s',
        tunStarted, tunFd, epoch);
      if (tunStarted !== 1) {
        const msg = `TUN 接管内核失败 (code=${tunStarted})`;
        ClashicControlClient.failTransition(this.activeRunId, 'CORE_TUN_START_FAILED', msg);
        await this.publishStatus('unavailable');
        await this.cleanupTunAndCore();
        return;
      }

      this.activeTunFd = tunFd;
      this.activeReady = true;
      ClashicControlClient.completeCoreStart(this.activeRunId, profileId, tunFd);
      await this.publishStatus('active');
      let statusJson = '';
      try { statusJson = await coreInfo.statusJsonAsync(); } catch (_) { /* best-effort */ }
      hilog.info(DOMAIN, TAG, '[mortis-vpn] active runId=%{public}d tunFd=%{public}d epoch=%{public}s status=%{public}s',
        this.activeRunId, tunFd, epoch, statusJson);
    } catch (error) {
      const msg = error instanceof Error ? error.message : String(error);
      hilog.error(DOMAIN, TAG, '[mortis-vpn] start failed: %{public}s', msg);
      ClashicControlClient.failTransition(this.activeRunId, 'VPN_START_EXCEPTION', msg);
      await this.publishStatus('unavailable');
      await this.cleanupTunAndCore();
    } finally {
      this.busy = false;
    }
  }

  private async stopSession(): Promise<void> {
    this.busy = true;
    try {
      await this.cleanupTunAndCore();
      ClashicControlClient.stopVpn();
      await this.publishStatus('cancelled');
      hilog.info(DOMAIN, TAG, '[mortis-vpn] stopped');
    } finally {
      this.busy = false;
    }
  }

  private async cleanupTunAndCore(): Promise<void> {
    if (this.activeEpoch.length > 0) {
      const epoch = this.activeEpoch;
      this.activeEpoch = '';
      try { await coreInfo.stopCheckedAsync(epoch, STOP_TIMEOUT_MS); } catch (_) { /* best-effort */ }
    }
    if (this.tunAdapter !== undefined) {
      const tun = this.tunAdapter;
      this.tunAdapter = undefined;
      try { tun.invalidate(); } catch (_) { /* best-effort */ }
      try { await tun.destroy(); } catch (_) { /* best-effort */ }
    }
    try { this.protection.close(); } catch (_) { /* best-effort */ }
    this.activeTunFd = -1;
    this.activeReady = false;
    this.activeSessionId = '';
    this.activeRunId = 0;
  }

  onDestroy(): void {
    this.destroyed = true;
    if (this.controlTimer >= 0) { clearInterval(this.controlTimer); this.controlTimer = -1; }
    if (this.unsubscribeControl !== undefined) { this.unsubscribeControl(); this.unsubscribeControl = undefined; }
    if (this.netConn !== undefined) {
      const conn = this.netConn;
      this.netConn = undefined;
      try { conn.unregister((): void => {}); } catch (_) { /* best-effort */ }
    }
    void this.publishStatus('cancelled');
    void this.cleanupTunAndCore();
    hilog.info(DOMAIN, TAG, '[mortis-vpn] destroyed');
  }
}
