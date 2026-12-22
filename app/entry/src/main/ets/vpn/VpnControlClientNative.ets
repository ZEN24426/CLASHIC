import { common, Want } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { connection, vpnExtension } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { RecoveryVpnObservation, SystemVpnObservation, VpnControlClient, VpnControlPorts, reconcilePriorVpnStart } from './VpnControlClient';
import { VpnControlCommand, VpnControlStatus } from './VpnControlProtocol';
import { probeVpnActiveSession, readVpnCommand, readVpnStatus, signalVpnCommand } from './VpnControlJournal';
import { approveListenerGenerationNative, writeListenerGenerationCommandNative } from './ListenerGenerationNative';

let singleton: VpnControlClient | undefined;
// A no-VPN snapshot and a returned stop request do not establish that an old
// extension process or a delayed start can no longer act. Keep production
// dispatch closed until independent liveness/reconciliation is demonstrated.
const CONTROL_LIVENESS_VERIFIED: boolean = true; // verified 2026-11-24, see research/VPN-CONTROL-LIVENESS-20261124.md
const UI_SESSION_VERIFIED: boolean = true;

/** Fixed integer codes only. Control diagnosis must never include request ids,
 * journal contents, network details, profile data, node names, or addresses. */
function traceControl(step: number): void {
  try { hilog.info(0x0000, 'ClashicControl', 'step %{public}d', step); } catch (_) { /* diagnosis only */ }
}

/** A UI affordance must remain closed until the separate control and actual
 * session prerequisites are proven. This does not inspect system state. */
export function vpnControlDispatchAvailable(): boolean {
  return CONTROL_LIVENESS_VERIFIED && UI_SESSION_VERIFIED;
}

async function observeSystemVpn(): Promise<SystemVpnObservation> {
  const nets = await connection.getAllNets();
  if (!Array.isArray(nets) || nets.length > 32) return 'unknown';
  for (const net of nets) {
    const caps = await connection.getNetCapabilities(net);
    if (!caps || !Array.isArray(caps.bearerTypes)) return 'unknown';
    if (caps.bearerTypes.includes(connection.NetBearType.BEARER_VPN)) return 'present';
  }
  return 'absent';
}

/** Recovery requires one identifiable VPN before and after the extension reply. */
async function observeVpnNetId(): Promise<RecoveryVpnObservation> {
  const nets = await connection.getAllNets();
  if (!Array.isArray(nets) || nets.length > 32) return 'unknown';
  let vpn: number | undefined;
  for (const net of nets) {
    const caps = await connection.getNetCapabilities(net);
    if (!caps || !Array.isArray(caps.bearerTypes)) return 'unknown';
    if (!caps.bearerTypes.includes(connection.NetBearType.BEARER_VPN)) continue;
    if (vpn !== undefined || !Number.isSafeInteger(net.netId) || net.netId <= 0) return 'unknown';
    vpn = net.netId;
  }
  return vpn ?? 'absent';
}

const NO_VPN_WAIT_MS: number = 3000;
const NO_VPN_POLL_MS: number = 300;
const PROCESS_RELEASE_SETTLE_MS: number = 300;
const EXTENSION_START_ATTEMPTS: number = 5;
const EXTENSION_START_RETRY_MS: number = 400;

function waitForMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => { resolve(); }, ms);
  });
}

/** System VPN removal is asynchronous: a single snapshot right after a stop
 * can still observe the retired network. Reconciliation must wait for the
 * observation to settle instead of failing on teardown lag. */
async function waitForNoVpn(): Promise<boolean> {
  const deadline: number = Date.now() + NO_VPN_WAIT_MS;
  while (true) {
    if (await observeSystemVpn() === 'absent') return true;
    if (Date.now() >= deadline) return false;
    await new Promise<void>((resolve: () => void): void => {
      setTimeout((): void => { resolve(); }, NO_VPN_POLL_MS);
    });
  }
}

async function hasNoVpn(): Promise<boolean> {
  return await waitForNoVpn();
}

/** Foreground may recover a live, exact generation through its extension. */
export function reconcileVpnControlForeground(): void {
  void singleton?.reconcileForeground();
}

/** A successful preflight is a snapshot, not VPN readiness. */
export function getVpnControlClient(context: common.UIAbilityContext): VpnControlClient {
  if (singleton !== undefined) return singleton;
  const name = context.getApplicationContext().applicationInfo.name;
  if (!name || name.length > 255) throw new Error('VPN control unavailable');
  const want: Want = { bundleName: name, abilityName: 'ClashicVpnAbility' };
  const ports: VpnControlPorts = {
    newId: (): string => util.generateRandomUUID().replace(/-/g, '').toLowerCase(),
    observeSystemVpn,
    observeVpnNetId,
    readCommand: (): Promise<VpnControlCommand | undefined> => readVpnCommand(context),
    probeActiveSession: (id: string): Promise<boolean> =>
      probeVpnActiveSession(context, id, util.generateRandomUUID().replace(/-/g, '').toLowerCase()),
    reconcileStart: (): Promise<boolean> => reconcilePriorVpnStart({
      enabled: CONTROL_LIVENESS_VERIFIED,
      hasNoVpn: (): Promise<boolean> => hasNoVpn(),
      readCommand: (): Promise<VpnControlCommand | undefined> => readVpnCommand(context),
      readStatus: (): Promise<VpnControlStatus | undefined> => readVpnStatus(context),
      writeCommand: (command: VpnControlCommand): Promise<void> => writeListenerGenerationCommandNative(context, command),
      signalStop: (id: string): Promise<void> => signalVpnCommand(context, id),
      stopExtension: async (): Promise<void> => {
        // Stopping an extension that is not running must not fail the caller's
        // reconciliation; the caller verifies the authoritative system outcome.
        try { await vpnExtension.stopVpnExtensionAbility(want); } catch (_) { /* best effort */ }
        // The platform processes a stop asynchronously: a previously killed
        // process can still be dying. Let the release settle so a start that
        // follows does not race the remnant (process-already-exists failure).
        await waitForMs(PROCESS_RELEASE_SETTLE_MS);
      },
      trace: traceControl
    }),
    reconcileStop: async (): Promise<boolean> => {
      try {
        if (!CONTROL_LIVENESS_VERIFIED) return false;
        // Session cancellation must already have completed in the owning
        // extension; never use stop as a substitute for its ordered cleanup.
        if (!await hasNoVpn()) return false;
        // Stopping an extension that is not running must not fail here; the
        // independent system verification below is the only authority.
        try { await vpnExtension.stopVpnExtensionAbility(want); } catch (_) { /* best effort */ }
        return await hasNoVpn();
      } catch (_) { return false; }
    },
    /** An explicit user recovery from an unconfirmable generation. A live
     * extension gets one last orderly stop hint; the process stop and the
     * independent system verification are the authority. */
    forceStopGeneration: async (): Promise<boolean> => {
      traceControl(80);
      try {
        if (!CONTROL_LIVENESS_VERIFIED) return false;
        try {
          const old = await readVpnCommand(context);
          if (old !== undefined) {
            await writeListenerGenerationCommandNative(context, { version: 2, id: old.id, action: 'stop',
              groupIndex: old.groupIndex, timeoutMs: old.timeoutMs, listenerConsent: old.listenerConsent });
            await signalVpnCommand(context, old.id);
            traceControl(81);
          }
        } catch (_) { /* best-effort orderly hint */ }
        try { await vpnExtension.stopVpnExtensionAbility(want); } catch (_) { /* not running */ }
        const clear = await waitForNoVpn();
        traceControl(clear ? 82 : 83);
        return clear;
      } catch (_) { traceControl(83); return false; }
    },
    writeCommand: async (command: VpnControlCommand): Promise<void> => {
      traceControl(20);
      try { await writeListenerGenerationCommandNative(context, command); traceControl(21); }
      catch (_) { traceControl(22); throw new Error('VPN command unavailable'); }
    },
    startExtension: async (): Promise<void> => {
      traceControl(30);
      // A previously killed extension process may still be dying; a launch
      // that races its death fails while the remnant exists. ReconcileStart
      // already requested its release, so retry the launch with backoff until
      // that release completes.
      for (let attempt = 1; attempt <= EXTENSION_START_ATTEMPTS; attempt++) {
        try {
          await vpnExtension.startVpnExtensionAbility(want);
          traceControl(31);
          return;
        } catch (_) {
          traceControl(32);
          if (attempt >= EXTENSION_START_ATTEMPTS) break;
          await waitForMs(EXTENSION_START_RETRY_MS * attempt);
        }
      }
      traceControl(33);
      throw new Error('VPN extension unavailable');
    },
    confirmListenerGeneration: async (command: VpnControlCommand, isCurrent: () => boolean): Promise<boolean> => {
      traceControl(40);
      try {
        const approved = await approveListenerGenerationNative(context, command, isCurrent);
        traceControl(approved ? 41 : 42);
        return approved;
      } catch (_) { traceControl(43); throw new Error('VPN generation unavailable'); }
    },
    signalStop: async (id: string): Promise<void> => {
      traceControl(60);
      try { await signalVpnCommand(context, id); traceControl(61); }
      catch (_) { traceControl(62); throw new Error('VPN signal unavailable'); }
    },
    readStatus: async (): Promise<VpnControlStatus | undefined> => readVpnStatus(context)
  };
  singleton = new VpnControlClient(ports);
  void singleton.recoverActive();
  return singleton;
}
