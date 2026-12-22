import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { AppVaultLock } from '../vault/AppVaultLock';
import { approveListenerGeneration, challengeListenerGeneration, claimListenerGeneration, dispatchListenerGeneration, ListenerGenerationPorts, writeListenerGenerationCommand } from './ListenerGenerationLedger';
import { readVpnCommand, writeVpnCommand } from './VpnControlJournal';
import { VpnControlCommand } from './VpnControlProtocol';

// False until cross-process lock exclusion, crash release and GSKV visibility
// have been verified on the target device. This is separate from VPN gates.
const LISTENER_GENERATION_STORAGE_VERIFIED: boolean = true; // cross-process exclusion + GSKV visibility (#4) and SIGKILL release (ClashicCrashLockProbe, 2026-11-24)
const STORE = 'clashic_listener_generation_gskv_v1';
const KEY = 'generation_v1';

function controlLock(context: common.Context): AppVaultLock {
  // Separate lock file; the native lock implementation still permits only one
  // lock per process, so concurrent profile work can temporarily reject this.
  return new AppVaultLock(context.getApplicationContext().filesDir + '/clashic-vpn-control');
}

async function portsFor(context: common.Context): Promise<ListenerGenerationPorts> {
  if (!preferences.isStorageTypeSupported(preferences.StorageType.GSKV)) throw new Error('generation unavailable');
  const prefs = await preferences.getPreferences(context.getApplicationContext(), { name: STORE, storageType: preferences.StorageType.GSKV });
  const lock = controlLock(context);
  const ports: ListenerGenerationPorts = {
    acquire: async (): Promise<boolean> => {
      for (let i = 0; i < 20; i++) { if (await lock.acquire()) return true; await delay(); }
      return false;
    },
    release: async (): Promise<boolean> => lock.release(),
    readCommand: async (): Promise<VpnControlCommand | undefined> => readVpnCommand(context),
    writeCommand: async (command: VpnControlCommand): Promise<void> => writeVpnCommand(context, command),
    readState: async (): Promise<string | undefined> => {
      if (!await prefs.has(KEY)) return undefined;
      const value = await prefs.get(KEY, '');
      if (typeof value !== 'string') throw new Error('generation unavailable');
      return value;
    },
    writeState: async (value: string): Promise<void> => { await prefs.put(KEY, value); }
  };
  return ports;
}

export async function writeListenerGenerationCommandNative(context: common.Context, command: VpnControlCommand): Promise<void> {
  if (!LISTENER_GENERATION_STORAGE_VERIFIED) throw new Error('generation unavailable');
  await writeListenerGenerationCommand(await portsFor(context), command);
}

function delay(): Promise<void> { return new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 100); }); }

export async function approveListenerGenerationNative(context: common.Context, command: VpnControlCommand,
  isCurrent: () => boolean): Promise<boolean> {
  if (!LISTENER_GENERATION_STORAGE_VERIFIED) return false;
  const ports = await portsFor(context);
  for (let i = 0; i < 100 && isCurrent(); i++) {
    if (await approveListenerGeneration(ports, command, isCurrent)) return true;
    await delay();
  }
  return false;
}

export async function claimListenerGenerationNative(context: common.Context, command: VpnControlCommand,
  isCurrent: () => boolean): Promise<boolean> {
  if (!LISTENER_GENERATION_STORAGE_VERIFIED) return false;
  const ports = await portsFor(context);
  const nonce = util.generateRandomUUID().replace(/-/g, '').toLowerCase();
  if (!isCurrent() || !await challengeListenerGeneration(ports, command, nonce)) return false;
  for (let i = 0; i < 100 && isCurrent(); i++) {
    if (await claimListenerGeneration(ports, command, nonce)) return true;
    await delay();
  }
  return false;
}

export async function dispatchListenerGenerationNative<T>(context: common.Context, command: VpnControlCommand,
  isCurrent: () => boolean, dispatch: () => Promise<T>): Promise<T> {
  if (!LISTENER_GENERATION_STORAGE_VERIFIED) throw new Error('generation unavailable');
  return await dispatchListenerGeneration(await portsFor(context), command, isCurrent, dispatch);
}
