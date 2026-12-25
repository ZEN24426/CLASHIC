import configInspection from 'libclashic_config_inspection.so';
import { ProfileRegistry } from './ProfileRegistry';
import type { VpnPanelClient } from '../vpn/VpnPanelController';
import { ConfigInspectionWorkflow, InspectionAdapters, InspectionReader, InspectionResult } from './ConfigInspectionWorkflow';
import { MemoryInspectionReader } from './RemoteConfigImport';
import { validInspection } from './InspectionShape';
import {
  SubscriptionProfile, TrafficInfo, PanelType
} from './ProfileModel';
import { MAX_SAVED_PROFILE_BYTES } from '../vault/VaultTransaction';

export type ImportResult = { status: 'saved' | 'too-large' | 'invalid-content' | 'storage-full' | 'uncertain'; id?: string };
export type RefreshConfigResult = {
  status: 'updated' | 'not-found' | 'no-url' | 'too-large' | 'invalid-content' | 'save-failed';
  wasActive?: boolean;
};
export type SwitchResult = { status: 'switched' | 'vpn-connected' | 'not-found' };
export type DeleteResult = { status: 'deleted' | 'protected' | 'not-found' };

const VPN_CONNECTED_STATES: readonly string[] = ['starting', 'reported-active', 'stopping'];

function isVpnConnected(state: string): boolean {
  return VPN_CONNECTED_STATES.includes(state);
}

export class ProfileManager {
  private readonly registry: ProfileRegistry;
  private readonly client: VpnPanelClient;
  private readonly inspection: ConfigInspectionWorkflow;

  constructor(registry: ProfileRegistry, client: VpnPanelClient, inspection: ConfigInspectionWorkflow) {
    this.registry = registry;
    this.client = client;
    this.inspection = inspection;
  }

  private async checkBytes(bytes: Uint8Array): Promise<InspectionResult> {
    const result = JSON.parse(await configInspection.check(bytes.buffer)) as InspectionResult;
    if (!validInspection(result)) throw new Error('invalid inspection result');
    return result;
  }

  private makeAdapters(content: Uint8Array): InspectionAdapters {
    return {
      open: (): Promise<InspectionReader | null> => Promise.resolve(new MemoryInspectionReader(content)),
      check: (bytes: Uint8Array): Promise<InspectionResult> => this.checkBytes(bytes)
    };
  }

  async importConfig(content: Uint8Array, url: string, panelType: PanelType, name: string,
    traffic: TrafficInfo | undefined): Promise<ImportResult> {
    try {
      const outcome = await this.inspection.inspect(this.makeAdapters(content), MAX_SAVED_PROFILE_BYTES);
      if (outcome.status === 'too-large') return { status: 'too-large' };
      if (outcome.status !== 'checked' || outcome.value === undefined) return { status: 'invalid-content' };
      if (outcome.value.code === 0) return { status: 'invalid-content' };
      const now = Date.now();
      const profile: SubscriptionProfile = {
        id: '', url, panelType, name,
        content: undefined, active: false, createdAt: now, updatedAt: now
      };
      const added = await this.registry.add(profile, content, traffic);
      switch (added.status) {
        case 'saved': return { status: 'saved', id: added.id };
        case 'uncertain': return { status: 'storage-full' };
        default: return { status: 'uncertain' };
      }
    } finally { content.fill(0); }
  }

  async switchActive(id: string): Promise<SwitchResult> {
    if (isVpnConnected(this.client.state)) return { status: 'vpn-connected' };
    const ok = await this.registry.setActive(id);
    return ok ? { status: 'switched' } : { status: 'not-found' };
  }

  async deleteConfig(id: string): Promise<DeleteResult> {
    const existing = await this.registry.get(id);
    if (existing === undefined) return { status: 'not-found' };
    if (existing.active && isVpnConnected(this.client.state)) return { status: 'protected' };
    const ok = await this.registry.delete(id);
    return ok ? { status: 'deleted' } : { status: 'not-found' };
  }

  async listConfigs(): Promise<SubscriptionProfile[]> {
    return await this.registry.list();
  }

  async getActiveConfig(): Promise<SubscriptionProfile | undefined> {
    const list = await this.registry.list();
    return list.find((p: SubscriptionProfile): boolean => p.active);
  }

  async getContent(id: string): Promise<Uint8Array | undefined> {
    return await this.registry.getContent(id);
  }

  async getTraffic(id: string): Promise<TrafficInfo | undefined> {
    return await this.registry.getTraffic(id);
  }

  async refreshTraffic(id: string, traffic: TrafficInfo | undefined): Promise<boolean> {
    return await this.registry.setTraffic(id, traffic);
  }

  async refreshConfig(id: string, content: Uint8Array, traffic: TrafficInfo | undefined): Promise<RefreshConfigResult> {
    try {
      const existing = await this.registry.get(id);
      if (existing === undefined) return { status: 'not-found' };
      const trimmedUrl = existing.url.trim();
      if (!trimmedUrl.startsWith('https://') && !trimmedUrl.startsWith('http://')) {
        return { status: 'no-url' };
      }
      const outcome = await this.inspection.inspect(this.makeAdapters(content), MAX_SAVED_PROFILE_BYTES);
      if (outcome.status === 'too-large') return { status: 'too-large' };
      if (outcome.status !== 'checked' || outcome.value === undefined) return { status: 'invalid-content' };
      if (outcome.value.code === 0) return { status: 'invalid-content' };
      const ok = await this.registry.updateProfile(id, content, traffic);
      if (!ok) return { status: 'save-failed' };
      return { status: 'updated', wasActive: existing.active };
    } finally { content.fill(0); }
  }
}
