import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

export type PanelType = 'V2Board' | 'SSPanel' | 'direct' | 'file' | 'qr';

export interface SubscriptionProfile {
  id: string;
  url: string;
  panelType: PanelType;
  name: string;
  content?: Uint8Array;
  active: boolean;
  createdAt: number;
  updatedAt: number;
}

export interface TrafficInfo {
  upload: number;
  download: number;
  total: number;
  expire: number;
  fetchedAt: number;
  available: boolean;
}

export interface ProfileMetadata {
  id: string;
  url: string;
  panelType: PanelType;
  name: string;
  active: boolean;
  createdAt: number;
  updatedAt: number;
  traffic?: TrafficInfo;
  revision: number;
}

export interface ProfileIndex {
  version: 1;
  profiles: ProfileMetadata[];
  activeId: string | null;
}

export const PROFILE_STORE_NAME: string = 'clashic_profiles_v1';
export const PROFILE_INDEX_KEY: string = 'profiles_v1';
export const PROFILE_INDEX_VERSION = 1;
export const MAX_PROFILES: number = 16;

const PROFILE_ID_PATTERN: RegExp = /^[a-f0-9]{32}$/;
const STORAGE_KEY_PATTERN: RegExp = /^[a-f0-9]{64}$/;

export function validProfileId(id: string): boolean {
  return typeof id === 'string' && PROFILE_ID_PATTERN.test(id);
}

export function validStorageKey(key: string): boolean {
  return typeof key === 'string' && STORAGE_KEY_PATTERN.test(key);
}

export function generateProfileId(): string {
  return util.generateRandomUUID().replace(/-/g, '').toLowerCase();
}

export function deriveStorageKey(profileId: string): string {
  if (!validProfileId(profileId)) throw new Error('profile id unavailable');
  const md = cryptoFramework.createMd('SHA256');
  md.updateSync({ data: new util.TextEncoder().encodeInto(profileId) });
  const result = md.digestSync();
  const digest = result.data;
  if (!(digest instanceof Uint8Array) || digest.length !== 32) throw new Error('profile key unavailable');
  try {
    let hex = '';
    for (const value of digest) hex += value.toString(16).padStart(2, '0');
    return hex;
  } finally { digest.fill(0); }
}

export function metadataFromProfile(profile: SubscriptionProfile): ProfileMetadata {
  return {
    id: profile.id,
    url: profile.url,
    panelType: profile.panelType,
    name: profile.name,
    active: profile.active,
    createdAt: profile.createdAt,
    updatedAt: profile.updatedAt,
    traffic: undefined,
    revision: 1
  };
}

export function profileFromMetadata(meta: ProfileMetadata): SubscriptionProfile {
  return {
    id: meta.id,
    url: meta.url,
    panelType: meta.panelType,
    name: meta.name,
    active: meta.active,
    createdAt: meta.createdAt,
    updatedAt: meta.updatedAt
  };
}
