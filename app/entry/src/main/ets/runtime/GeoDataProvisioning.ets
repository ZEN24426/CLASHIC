import { GeoDataProvisioner, GeoByteSource } from './GeoDataProvisioner';
import { GEO_PIN_SIZE, GEO_PIN_SHA256, GEO_SOURCE_URLS } from './GeoPin';
import { HarmonyLocalGeoHasher } from './HarmonyLocalGeoAdapter';
import { HarmonyGeoDownloader, HarmonyGeoSlot } from './HarmonyGeoStorage';

/** The UI verifies the private slot locally. After preflight passes, a
 * missing or altered slot can be repaired from the signed bundle or a
 * pinned download. The extension independently verifies the bytes it uses. */
let provisioner: GeoDataProvisioner | undefined;
let provisionerFilesDir: string = '';

export function getPinnedGeoProvisioner(filesDir: string, bundled: GeoByteSource): GeoDataProvisioner {
  if (typeof filesDir !== 'string' || !filesDir.startsWith('/') || filesDir.length > 4000) {
    throw new Error('geo unavailable');
  }
  if (provisioner === undefined || provisionerFilesDir !== filesDir) {
    provisioner = new GeoDataProvisioner(GEO_PIN_SIZE, GEO_PIN_SHA256, GEO_SOURCE_URLS,
      new HarmonyGeoDownloader(), new HarmonyGeoSlot(filesDir), new HarmonyLocalGeoHasher(), bundled);
    provisionerFilesDir = filesDir;
  }
  return provisioner;
}
