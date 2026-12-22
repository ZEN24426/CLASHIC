import { VpnSystem } from '../vpn/VpnSession';
import { common } from '@kit.AbilityKit';
import { HuksVaultReader, CoreResourcePlanner, RuntimeDeadline } from './RestrictedStartAdapters';
import { createRestrictedSessionCoordinator } from './RestrictedSessionFactory';
import { CoordinatedResult, RestrictedSessionCoordinator } from './RestrictedSessionCoordinator';
import { RegionId } from '../subscription/RegionGroups';
import { ProfileRegionPolicy } from './ProfileRegionPolicy';
import { RegionPolicySession } from './RegionPreferenceFollower';
import configInspection from 'libclashic_config_inspection.so';
import { SessionLocalGeo } from './SessionLocalGeo';
import { NodeRuntimeSession } from './NodeRuntimeSession';
import { nodeProfileIdentity } from './NodeProfileIdentity';
import { applyCoreSettingsOverlayBytes, readAuthoritativeCoreSettings } from '../subscription/CoreSettingsPreferences';

/** Inactive application entry point. The factory's readiness gates are closed.
 * A caller receives fixed classifications only; errors and configuration bytes
 * are never returned or logged here. Not wired to a UI or VPN ability. */
export class RestrictedSessionEntrypoint implements RegionPolicySession {
  readonly nodeRuntime: NodeRuntimeSession;
  private coordinator: RestrictedSessionCoordinator;
  private regions: ProfileRegionPolicy;
  private filesDir: string;
  private context: common.Context;
  private listenerConsent: boolean;
  private geo: SessionLocalGeo | undefined;
  private startInFlight: boolean = false;
  private attempted: boolean = false;
  private trace: ((step: number) => void) | undefined;
  constructor(system: VpnSystem, filesDir: string, context: common.Context, listenerConsent: boolean = false, geo?: SessionLocalGeo,
    trace?: (step: number) => void) {
    if (typeof listenerConsent !== 'boolean') throw new Error('session unavailable');
    this.listenerConsent = listenerConsent;
    this.geo = geo;
    this.trace = trace;
    this.coordinator = createRestrictedSessionCoordinator(system, listenerConsent, geo, trace);
    this.filesDir = filesDir;
    this.context = context;
    this.nodeRuntime = new NodeRuntimeSession(context);
    this.regions = new ProfileRegionPolicy({
      names: async (profile: Uint8Array): Promise<string[]> => {
        const identity = nodeProfileIdentity(profile).catch((): string => '');
        try {
          const names: string[] = await configInspection.getNodeNames(profile.buffer as ArrayBuffer);
          this.nodeRuntime.capture(await identity, names);
          return names;
        } finally {
          // The profile observer clears the borrowed span on return, including
          // when the separate native node-name check has failed.
          await identity;
        }
      }
    }, { replace: async (names: string[]): Promise<'pending' | 'applied' | 'unavailable'> => this.coordinator.setDisabledNodes(names) });
  }
  /** Patch the stored core settings into the launch document. The overlay is
   * a convenience only: any failure keeps the saved document unchanged. */
  private async overlayCoreSettings(doc: Uint8Array): Promise<Uint8Array> {
    this.trace?.(50);
    try {
      const settings = await readAuthoritativeCoreSettings(this.context);
      if (settings === undefined) return doc;
      const patched = applyCoreSettingsOverlayBytes(doc, settings);
      if (patched === undefined) return doc;
      this.trace?.(51);
      return patched;
    } catch (_) {
      this.trace?.(52);
      return doc;
    }
  }
  async start(groupIndex: number, timeoutMs: number, disabled: RegionId[]): Promise<CoordinatedResult> {
    if (this.startInFlight) return 'busy';
    if (this.attempted || !Array.isArray(disabled)) return 'unavailable';
    this.attempted = true; this.startInFlight = true;
    this.trace?.(30);
    try {
      const selection = disabled.slice();
      const result = await this.coordinator.start(new HuksVaultReader(this.filesDir,
          (doc: Uint8Array): Promise<Uint8Array> => this.overlayCoreSettings(doc)),
        new CoreResourcePlanner(this.listenerConsent, this.geo, this.trace),
        new RuntimeDeadline(), groupIndex, timeoutMs,
        async (profile: Uint8Array): Promise<boolean> => this.regions.prepare(profile, selection),
        async (epoch: string): Promise<void> => this.nodeRuntime.prepare(epoch));
      if (result !== 'active') this.regions.close();
      return result;
    } catch (_) { this.trace?.(39); this.regions.close(); return 'uncertain'; }
    finally { this.startInFlight = false; }
  }
  /** Updates are mapped only against the actual profile captured at start. */
  async setDisabledRegions(disabled: RegionId[]): Promise<'pending' | 'applied' | 'unavailable'> {
    const hadProfile = this.regions.hasProfile();
    const result = await this.regions.setRegions(disabled);
    if (result === 'unavailable' && (hadProfile || this.startInFlight)) {
      this.regions.close();
      try { await this.coordinator.cancel(); } catch (_) { /* cleanup remains unverified */ }
    }
    return result;
  }
  async cancel(): Promise<'cancelled' | 'uncertain'> {
    this.regions.close();
    this.nodeRuntime.close();
    try { await this.coordinator.cancel(); return 'cancelled'; }
    catch (_) { return 'uncertain'; }
  }
}


