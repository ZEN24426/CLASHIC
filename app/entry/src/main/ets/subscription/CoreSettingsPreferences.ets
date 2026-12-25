import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { CoreSettings, CoreSettingsBackend, CoreSettingsStore, coreSettingsOverlayLines,
  parseCoreSettings, patchCoreYamlOverlay } from './CoreSettingsOverlay';
import { RetryableAsyncCache } from './RegionStartup';
import { MAX_SAVED_PROFILE_BYTES } from '../vault/VaultTransaction';
import { OhosStorageAdapter } from '../platform/ohos/OhosStorageAdapter';
import type { PlatformKeyValueHandle } from '../platform/PlatformRuntime';

const STORE = 'clashic_core_settings_gskv_v1';
const KEY = 'overlay_v1';
const shared = new RetryableAsyncCache<CoreSettingsStore>();

class PreferenceBackend implements CoreSettingsBackend {
  private value: PlatformKeyValueHandle;
  constructor(value: PlatformKeyValueHandle) { this.value = value; }

  async read(): Promise<string | undefined> {
    if (!await this.value.has(KEY)) return undefined;
    try {
      return await this.value.getString(KEY, '');
    } catch (_) {
      throw new Error('core settings unavailable');
    }
  }

  async write(value: string): Promise<void> { await this.value.putString(KEY, value); }
}

async function getShared(context: common.Context): Promise<PlatformKeyValueHandle> {
  const storage = new OhosStorageAdapter(context);
  if (!storage.isSharedStorageSupported()) throw new Error('core settings unavailable');
  return await storage.openKeyValueStore(STORE, true);
}

/** Called only from the UI writer process. */
export function getCoreSettingsStore(context: common.Context): Promise<CoreSettingsStore> {
  return shared.get(async (): Promise<CoreSettingsStore> =>
    new CoreSettingsStore(new PreferenceBackend(await getShared(context))));
}

/** Read the authoritative GSKV value on each launch. A missing key is a fresh
 * install: the profile launches as saved, without an overlay. A malformed or
 * unreadable value is an error the caller must surface. */
export async function readAuthoritativeCoreSettings(context: common.Context): Promise<CoreSettings | undefined> {
  const raw = await new PreferenceBackend(await getShared(context)).read();
  if (raw === undefined) return undefined;
  return parseCoreSettings(raw);
}

/** Patch the managed core keys into the launch document. Returns undefined
 * when the result would be invalid UTF-8 or exceed the launch document
 * budget; callers then launch the unpatched profile. */
export function applyCoreSettingsOverlayBytes(doc: Uint8Array, settings: CoreSettings): Uint8Array | undefined {
  try {
    const text = util.TextDecoder.create('utf-8', { fatal: false }).decodeToString(doc);
    const patched = patchCoreYamlOverlay(text, coreSettingsOverlayLines(settings));
    const bytes = new util.TextEncoder().encodeInto(patched);
    if (bytes.length === 0 || bytes.length > MAX_SAVED_PROFILE_BYTES) return undefined;
    return bytes;
  } catch (_) { return undefined; }
}
