import { fileIo } from '@kit.CoreFileKit';
import { makeError } from './types';
import type { ControlError, CorePaths, StorageBackend } from './types';

function ensureDir(dirPath: string): void {
  try {
    if (!fileIo.accessSync(dirPath)) {
      fileIo.mkdirSync(dirPath, true);
    }
  } catch (_) {
    try { fileIo.mkdirSync(dirPath, true); } catch (__) { /* already exists */ }
  }
}

function writeAtomicFile(targetPath: string, data: Uint8Array): ControlError | null {
  const tmpPath = `${targetPath}.tmp`;
  let file: fileIo.File | undefined;
  try {
    file = fileIo.openSync(tmpPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    const slice = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
    fileIo.writeSync(file.fd, slice);
    fileIo.fsyncSync(file.fd);
    fileIo.closeSync(file);
    file = undefined;
    if (fileIo.accessSync(targetPath)) {
      try { fileIo.unlinkSync(targetPath); } catch (_) { /* ignore */ }
    }
    fileIo.renameSync(tmpPath, targetPath);
    return null;
  } catch (err) {
    if (file !== undefined) {
      try { fileIo.closeSync(file); } catch (_) { /* ignore */ }
    }
    try { if (fileIo.accessSync(tmpPath)) fileIo.unlinkSync(tmpPath); } catch (_) { /* ignore */ }
    const e = err as Error;
    return makeError('STORAGE_FS_WRITE_ERROR', 'Atomic file write failed', e?.message ?? String(err));
  }
}

/**
 * Native HarmonyOS @kit.CoreFileKit StorageBackend.
 * Writes vault files under ${filesDir}/clashic_vault/ and atomically mirrors
 * the active YAML (up to 16 MiB) into ${filesDir}/clashic_core/config.yaml so
 * ClashicVpnAbility / HuksVaultReader immediately picks up the latest config.
 */
export class OhosStorageBackend implements StorageBackend {
  readonly filesDir: string;
  readonly vaultDir: string;
  readonly coreHomeDir: string;
  readonly activeConfigPath: string;

  constructor(filesDir: string) {
    this.filesDir = filesDir;
    this.vaultDir = `${filesDir}/clashic_vault`;
    this.coreHomeDir = `${filesDir}/clashic_core`;
    this.activeConfigPath = `${this.coreHomeDir}/config.yaml`;
    ensureDir(this.filesDir);
    ensureDir(this.vaultDir);
    ensureDir(this.coreHomeDir);
  }

  private fullPath(key: string): string {
    const safe = key.replace(/[\\/]/g, '_').replace(/\.\./g, '_');
    return `${this.vaultDir}/${safe}`;
  }

  writeAtomic(key: string, data: Uint8Array): ControlError | null {
    ensureDir(this.vaultDir);
    return writeAtomicFile(this.fullPath(key), data);
  }

  read(key: string): Uint8Array | null {
    const path = this.fullPath(key);
    let file: fileIo.File | undefined;
    try {
      if (!fileIo.accessSync(path)) return null;
      const stat = fileIo.statSync(path);
      if (stat.size <= 0) return new Uint8Array(0);
      file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const buf = new ArrayBuffer(stat.size);
      const readLen = fileIo.readSync(file.fd, buf);
      return readLen > 0 ? new Uint8Array(buf, 0, readLen) : null;
    } catch (_) {
      return null;
    } finally {
      if (file !== undefined) {
        try { fileIo.closeSync(file); } catch (_) { /* ignore */ }
      }
    }
  }

  delete(key: string): ControlError | null {
    const path = this.fullPath(key);
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
      return null;
    } catch (err) {
      const e = err as Error;
      return makeError('STORAGE_FS_DELETE_ERROR', 'File delete failed', e?.message ?? String(err));
    }
  }

  listKeys(prefix: string): string[] {
    try {
      const names = fileIo.listFileSync(this.vaultDir);
      return prefix ? names.filter((n: string): boolean => n.startsWith(prefix)) : names;
    } catch (_) {
      return [];
    }
  }

  contains(key: string): boolean {
    try {
      return fileIo.accessSync(this.fullPath(key));
    } catch (_) {
      return false;
    }
  }

  writeActiveCoreConfig(data: Uint8Array): ControlError | null {
    ensureDir(this.coreHomeDir);
    return writeAtomicFile(this.activeConfigPath, data);
  }

  getCorePaths(): CorePaths {
    return {
      activeConfigPath: this.activeConfigPath,
      coreHomeDir: this.coreHomeDir,
      vaultDir: this.vaultDir
    };
  }
}
