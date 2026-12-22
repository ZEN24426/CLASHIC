import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { AppVaultLock } from '../vault/AppVaultLock';
import { HarmonyVaultFiles } from '../vault/HarmonyVaultFiles';
import { HuksCipher } from '../vault/HuksCipher';
import { VaultTransaction } from '../vault/VaultTransaction';
import { SelectorCodec, SelectorJournal } from './SelectorJournal';

/** Same sandbox and cross-process lock as the profile, but distinct key and
 * files. Construction does not read, create, or alter any persisted value. */
export function makeSelectorJournal(context: common.Context): SelectorJournal {
  const root = context.getApplicationContext().filesDir;
  const codec: SelectorCodec = {
    encode: (text: string): Uint8Array => new util.TextEncoder().encodeInto(text),
    decode: (bytes: Uint8Array): string => util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(bytes)
  };
  return new SelectorJournal(new AppVaultLock(root), new VaultTransaction(new HarmonyVaultFiles(root, 'selector'), new HuksCipher('selector')), codec);
}
