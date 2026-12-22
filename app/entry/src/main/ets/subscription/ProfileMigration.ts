import { SubscriptionProfile, generateProfileId } from './ProfileModel';
import { ProfileRegistry } from './ProfileRegistry';
import { VaultTransaction } from '../vault/VaultTransaction';

export type MigrationResult = { status: 'migrated' | 'already' | 'no-source' | 'failed' };

export class ProfileMigration {
  private readonly legacyVault: VaultTransaction;
  private readonly registry: ProfileRegistry;

  constructor(registry: ProfileRegistry, legacyVault: VaultTransaction) {
    this.legacyVault = legacyVault;
    this.registry = registry;
  }

  async migrate(): Promise<MigrationResult> {
    const existing = await this.registry.list();
    if (existing.length > 0) return { status: 'already' };
    const vault = this.legacyVault;
    const loaded = await vault.load();
    if (loaded.status !== 'ready' || loaded.data === undefined || loaded.data.length === 0) {
      if (loaded.data !== undefined) loaded.data.fill(0);
      return { status: 'no-source' };
    }
    const data = loaded.data;
    try {
      const id = generateProfileId();
      const now = Date.now();
      const profile: SubscriptionProfile = {
        id, url: '', panelType: 'direct', name: '已迁移配置',
        active: true, createdAt: now, updatedAt: now
      };
      const added = await this.registry.add(profile, data, undefined);
      if (added.status !== 'saved' || added.id === undefined) return { status: 'failed' };
      const activated = await this.registry.setActive(added.id);
      if (!activated) return { status: 'failed' };
      return { status: 'migrated' };
    } finally { data.fill(0); }
  }
}
