import { VaultFile, VaultFiles } from './VaultTransaction';
export class HarmonyVaultFiles implements VaultFiles {
  constructor(filesDir: string, scope: string);
  read(name: VaultFile): Promise<Uint8Array | null>;
  replace(name: VaultFile, bytes: Uint8Array): Promise<void>;
}
