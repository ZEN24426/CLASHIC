import { resourceManager } from '@kit.LocalizationKit';
import { GeoByteSource } from './GeoDataProvisioner';

const MAX_BYTES = 32 * 1024 * 1024;

/** Reads the HAP-bundled rawfile copy of the pinned GEOIP snapshot. Used as
 * an offline, deterministic source before the network URLs; the provisioner
 * still verifies size and digest against the pin, and the native loader
 * re-verifies its own copy before publication. The URL parameter of
 * download() is ignored (a marker is passed by the provisioner). */
export class HarmonyBundledGeoSource implements GeoByteSource {
  private readonly manager: resourceManager.ResourceManager;

  constructor(manager: resourceManager.ResourceManager) {
    this.manager = manager;
  }

  async download(_url: string, expectedSize: number): Promise<Uint8Array> {
    if (!Number.isSafeInteger(expectedSize) || expectedSize < 1 || expectedSize > MAX_BYTES) {
      throw new Error('geo unavailable');
    }
    const raw = await this.manager.getRawFileContent('geoip.dat');
    if (!(raw instanceof Uint8Array) || raw.length !== expectedSize) {
      if (raw instanceof Uint8Array) raw.fill(0);
      throw new Error('geo unavailable');
    }
    // Return an exact-size, offset-0 copy the provisioner can clear safely.
    const data = new Uint8Array(raw.length);
    data.set(raw);
    raw.fill(0);
    return data;
  }
}
