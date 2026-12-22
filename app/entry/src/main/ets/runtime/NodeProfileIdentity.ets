import { HarmonyLocalGeoHasher } from './HarmonyLocalGeoAdapter';

/** Bind node indices and encrypted choices to the exact saved YAML bytes. */
export async function nodeProfileIdentity(bytes: Uint8Array): Promise<string> {
  const digest = await new HarmonyLocalGeoHasher().sha256(bytes);
  try {
    let hex = '';
    for (const value of digest) hex += value.toString(16).padStart(2, '0');
    return hex;
  } finally { digest.fill(0); }
}
