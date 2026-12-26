import { VpnExtensionAbility } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SystemProtection } from './SystemProtection';
import { SystemTunConnection } from './SystemTunConnection';
import { VpnExtensionControl, ExtensionSession, ExtensionStartResult } from './VpnExtensionControl';
import { VpnControlCommand, VpnControlStatus } from './VpnControlProtocol';
import { readVpnCommand, subscribeVpnCommands, writeVpnStatus } from './VpnControlJournal';
import { readAuthoritativeRegionPreferences } from '../subscription/RegionPreferences';
import { RegionId } from '../subscription/RegionGroups';
import { subscribeRegionChanges } from '../subscription/RegionPreferenceSignals';
import { ProtectedSessionLaunch } from './ProtectedSessionLaunch';
import { claimListenerGenerationNative, dispatchListenerGenerationNative } from './ListenerGenerationNative';
import { SessionLocalGeo } from '../runtime/SessionLocalGeo';
import { LocalGeoResource } from '../runtime/LocalGeoResource';
import { HarmonyLocalGeoReader, HarmonyLocalGeoHasher } from '../runtime/HarmonyLocalGeoAdapter';
import { GEO_PIN_SIZE, GEO_PIN_SHA256 } from '../runtime/GeoPin';
import { NodeRuntimeMailbox } from './NodeRuntimeMailbox';
import type { NodeRuntimeAccess } from '../runtime/NodeRuntimeSession';
import { ClashicControlClient } from '../ClashicControlClient';
import { OhosStorageBackend } from '../control/OhosStorageBackend';
import { OhosHttpTransport } from '../control/OhosHttpTransport';

/**
 * The extension owns the system adapter and restricted-session coordinator.
 * Network and TUN authorization opened 2026-11-25 after the packet bridge and
 * protected upstream were verified on the target device.
 * See research/DATA-PLANE-GATES-20261125.md.
 */
export default class ClashicVpnAbility extends VpnExtensionAbility {
  private protection: SystemProtection = new SystemProtection();
  private tunAdapter: SystemTunConnection | undefined;
  private destroyed: boolean = false;
  private control: VpnExtensionControl | undefined;
  private unsubscribeControl: (() => void) | undefined;
  private unsubscribeRegions: (() => void) | undefined;
  private controlTimer: number = -1;
  private nodeRuntime: NodeRuntimeAccess | undefined;
  private nodeMailbox: NodeRuntimeMailbox | undefined;

  /** Fixed step codes only for start-path diagnosis (tag ClashicStart);
   * never configuration content, node names, or addresses. */
  private traceStart = (step: number): void => {
    try { hilog.info(0x0000, 'ClashicStart', 'step %{public}d', step); } catch (_) { /* diagnosis only */ }
  };

  /** Control-process lifecycle codes use a separate fixed range so a launch
   * failure before session creation cannot be mistaken for an attach failure. */
  private traceControl = (step: number): void => {
    try { hilog.info(0x0000, 'ClashicControl', 'step %{public}d', step); } catch (_) { /* diagnosis only */ }
  };

  /** The adapter is real, but its protection and TUN start gates remain closed. */
  private makeTunAdapter(): SystemTunConnection {
    if (this.destroyed || this.tunAdapter !== undefined) {
      throw new Error('VPN extension session unavailable');
    }
    this.tunAdapter = new SystemTunConnection(this.context, this.protection, this.traceStart);
    return this.tunAdapter;
  }

  onCreate(_want: Want): void {
    this.traceControl(100);
    void this.bindControl();
  }

  /** Subscribe before the initial authoritative read so a stop sent during
   * startup cannot be lost. The real platform adapter remains gated. */
  private async bindControl(): Promise<void> {
    this.traceControl(101);
    try {
      const context = this.context;
      const pendingStopHints: Set<string> = new Set<string>();
      const unsubscribe = await subscribeVpnCommands(context, (id: string | undefined): void => {
        if (this.control !== undefined) this.control.hint(id);
        else if (id !== undefined && pendingStopHints.size < 8) pendingStopHints.add(id);
      }, (): string | undefined => this.control?.activeSessionId());
      this.traceControl(102);
      if (this.destroyed) { unsubscribe(); return; }
      this.unsubscribeControl = unsubscribe;
      // Cancel on an update until a verified live policy follower exists.
      const unsubscribeRegions = await subscribeRegionChanges(context, (_token: number): void => { this.control?.policyChanged(); });
      this.traceControl(103);
      if (this.destroyed) { unsubscribeRegions(); unsubscribe(); this.unsubscribeControl = undefined; return; }
      this.unsubscribeRegions = unsubscribeRegions;
      const filesDir = context.getApplicationContext().filesDir;
      let activeControlRunId: number = 0;
      if (ClashicControlClient.isAvailable()) {
        if (!ClashicControlClient.hasConfiguredAdapters()) {
          ClashicControlClient.configureAdapters(new OhosStorageBackend(filesDir), new OhosHttpTransport());
        }
        ClashicControlClient.init(filesDir);
        const snap = ClashicControlClient.getSnapshot();
        const pid = snap.selectedProfileId ?? snap.activeProfileId ?? '';
        hilog.info(0x0000, 'ClashicCB', '[ClashicCB] VpnAbility init filesDir=%{public}s active=%{public}s count=%{public}d',
          filesDir, pid, snap.profiles.length);
        if (pid.length > 0) {
          activeControlRunId = ClashicControlClient.beginStart(pid).runId;
        }
      }
      this.control = new VpnExtensionControl({
        readCommand: async (): Promise<VpnControlCommand | undefined> => readVpnCommand(context),
        writeStatus: async (status: VpnControlStatus): Promise<void> => writeVpnStatus(context, status),
        activeReady: (): void => {
          if (ClashicControlClient.isAvailable() && activeControlRunId > 0) {
            const snap = ClashicControlClient.getSnapshot();
            ClashicControlClient.completeCoreStart(activeControlRunId, snap.selectedProfileId ?? snap.activeProfileId ?? '');
          }
          void this.nodeMailbox?.poll();
        },
        readDisabled: async (): Promise<RegionId[]> => readAuthoritativeRegionPreferences(context),
        claimListenerGeneration: async (request: VpnControlCommand, isCurrent: () => boolean): Promise<boolean> => claimListenerGenerationNative(context, request, isCurrent),
        dispatchListenerGeneration: async (request: VpnControlCommand, isCurrent: () => boolean,
          dispatch: () => Promise<ExtensionStartResult>): Promise<ExtensionStartResult> => dispatchListenerGenerationNative(context, request, isCurrent, dispatch),
        makeSession: (): ExtensionSession => {
          const system = this.makeTunAdapter();
          return new ProtectedSessionLaunch({
            prepare: async (): Promise<void> => system.prepareProtection(),
            assertLoadAllowed: (): void => this.protection.assertCoreLoadAllowed(),
            loadFactory: async (): Promise<(listenerConsent: boolean) => ExtensionSession> => {
              const module = await import('../runtime/RestrictedSessionEntrypoint');
              return (listenerConsent: boolean): ExtensionSession => {
                // The UI process installs the pinned file in the shared app
                // sandbox before requesting a start. This process only reads
                // the fixed private slot; the resource plan still decides
                // whether the loaded configuration needs it.
                let geo: SessionLocalGeo | undefined;
                try {
                  geo = new SessionLocalGeo(new LocalGeoResource(GEO_PIN_SIZE, GEO_PIN_SHA256),
                    new HarmonyLocalGeoReader(filesDir), new HarmonyLocalGeoHasher());
                } catch (_) {
                  geo = undefined;
                }
                const session = new module.RestrictedSessionEntrypoint(system, filesDir, context,
                  listenerConsent, geo, this.traceStart);
                this.nodeRuntime = session.nodeRuntime;
                return session;
              };
            },
            invalidate: (): void => { system.invalidate(); this.protection.close(); },
            trace: this.traceStart
          });
        }
      }, this.traceControl);
      this.traceControl(104);
      this.nodeMailbox = new NodeRuntimeMailbox(context, (): string | undefined => this.control?.activeSessionId(),
        (): NodeRuntimeAccess | undefined => this.nodeRuntime, (): void => this.traceControl(211));
      if (pendingStopHints.size === 0) this.control.hint();
      else pendingStopHints.forEach((id: string): void => { this.control?.hint(id); });
      pendingStopHints.clear();
      this.traceControl(105);
      // Events may be lost while either process is suspended. Poll the journal
      // even when no notification arrived.
      this.controlTimer = setInterval((): void => {
        this.control?.hint();
        this.control?.policyHint();
        void this.nodeMailbox?.poll();
      }, 2000);
    } catch (_) {
      this.traceControl(106);
      if (this.unsubscribeControl !== undefined) { this.unsubscribeControl(); this.unsubscribeControl = undefined; }
      if (this.unsubscribeRegions !== undefined) { this.unsubscribeRegions(); this.unsubscribeRegions = undefined; }
      hilog.warn(0x0000, 'ClashicVpn', 'VPN control unavailable');
    }
  }

  onDestroy(): void {
    this.traceControl(107);
    this.destroyed = true;
    this.nodeMailbox = undefined;
    this.nodeRuntime = undefined;
    if (this.controlTimer >= 0) { clearInterval(this.controlTimer); this.controlTimer = -1; }
    if (this.unsubscribeControl !== undefined) { this.unsubscribeControl(); this.unsubscribeControl = undefined; }
    if (this.unsubscribeRegions !== undefined) { this.unsubscribeRegions(); this.unsubscribeRegions = undefined; }
    // Invalidate synchronously, then request ordered cleanup. onDestroy is void:
    // the platform may terminate this process before asynchronous cleanup ends.
    if (this.tunAdapter !== undefined) {
      this.tunAdapter.invalidate();
    }
    this.control?.close(); this.control = undefined;
    this.protection.close();
    hilog.info(0x0000, 'ClashicVpn', 'VPN extension destroyed');
  }
}
