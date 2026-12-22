import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import configInspection from 'libclashic_config_inspection.so';
import { VaultFile, VaultFiles } from './VaultTransaction';

function directoryScopeFor(scope: string): string {
  if (scope === 'profile' || scope === 'selftest' || scope === 'selector') return scope;
  if (typeof scope !== 'string' || scope.length === 0) throw new Error('vault file unavailable');
  if (scope.startsWith('/') || scope.startsWith('\\')) throw new Error('vault file unavailable');
  if (scope.includes('..') || scope.includes('\\')) throw new Error('vault file unavailable');
  for (let i = 0; i < scope.length; i++) {
    const code = scope.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) throw new Error('vault file unavailable');
  }
  return scope;
}

// Fixed private filenames in this isolated probe. No user-selectable path.
export class HarmonyVaultFiles implements VaultFiles {
  private directory: string;
  constructor(filesDir: string, scope: string) {
    this.directory = filesDir + '/clashic-vault/' + directoryScopeFor(scope);
  }

  private async ensureDirectory(): Promise<void> {
    try { await fs.mkdir(this.directory, true); }
    catch (error) { if ((error as BusinessError).code !== 13900015) throw new Error('vault directory unavailable'); }
    const stat = await fs.lstat(this.directory);
    if (!stat.isDirectory()) throw new Error('vault directory unavailable');
  }

  private path(name: VaultFile): string {
    if (name !== 'marker' && name !== 'a' && name !== 'b') throw new Error('vault file unavailable');
    return this.directory + '/' + name;
  }

  async read(name: VaultFile): Promise<Uint8Array | null> {
    await this.ensureDirectory();
    let file: fs.File;
    try { file = await fs.open(this.path(name), fs.OpenMode.READ_ONLY | fs.OpenMode.NOFOLLOW | fs.OpenMode.NONBLOCK); }
    catch (error) {
      if ((error as BusinessError).code === 13900002) return null;
      throw new Error('vault file unavailable');
    }
    let output: Uint8Array | undefined = undefined;
    let chunk: Uint8Array | undefined = undefined;
    let extra: Uint8Array | undefined = undefined;
    let closeAttempted: boolean = false;
    try {
      const stat = await fs.stat(file.fd);
      if (!stat.isFile()) throw new Error('vault file unavailable');
      const size = stat.size;
      if (!Number.isSafeInteger(size) || size < 0 || size > 256 * 1024 + 64) throw new Error('vault file unavailable');
      output = new Uint8Array(size);
      chunk = new Uint8Array(Math.min(16 * 1024, size));
      let total = 0;
      for (let calls = 0; calls < 1024 && total < size; calls++) {
        const length = Math.min(chunk.length, size - total);
        const n = await fs.read(file.fd, chunk.buffer, { length });
        if (!Number.isSafeInteger(n) || n <= 0 || n > length) throw new Error('vault file unavailable');
        output.set(chunk.subarray(0, n), total);
        total += n;
      }
      if (total !== size) throw new Error('vault file unavailable');
      extra = new Uint8Array(1);
      if (await fs.read(file.fd, extra.buffer) !== 0) throw new Error('vault file unavailable');
      closeAttempted = true;
      await fs.close(file);
      return output;
    } catch (_) {
      if (output !== undefined) output.fill(0);
      if (!closeAttempted) { try { await fs.close(file); } catch (_) {} }
      throw new Error('vault file unavailable');
    } finally {
      chunk?.fill(0);
      extra?.fill(0);
    }
  }

  async replace(name: VaultFile, bytes: Uint8Array): Promise<void> {
    await this.ensureDirectory();
    if (bytes.length === 0 || bytes.length > 256 * 1024 + 64) throw new Error('vault write unavailable');
    const destination = this.path(name);
    let fd: number = -1;
    let random: Uint8Array | undefined = undefined;
    const copy = bytes.slice();
    try {
      // Keep interrupted transactions for diagnosis but put a bounded limit
      // on future writes; never delete an unknown or uncommitted record.
      const entries = await fs.listFile(this.directory, { recursion: false, listNum: 128 });
      if (entries.length >= 128) throw new Error('vault directory full');
      random = (await cryptoFramework.createRandom().generateRandom(16)).data;
      if (random.length !== 16) throw new Error('vault random unavailable');
      let token = '';
      const hex = '0123456789abcdef';
      for (let i = 0; i < random.length; i++) token += hex.charAt((random[i] >> 4) & 15) + hex.charAt(random[i] & 15);
      const temporary = destination + '.tmp.' + token;
      // A fresh cryptographic token and exclusive creation avoid reusing or
      // truncating any previously interrupted write, including legacy names.
      fd = configInspection.createVaultTemp(this.directory, name, token);
      if (!Number.isSafeInteger(fd) || fd < 0) throw new Error('vault write unavailable');
      const count = await fs.write(fd, copy.buffer);
      if (count !== copy.length) throw new Error('vault write unavailable');
      await fs.fsync(fd);
      const closing = fd; fd = -1;
      await fs.close(closing);
      await fs.rename(temporary, destination);
    } catch (_) {
      if (fd >= 0) { const closing = fd; fd = -1; try { await fs.close(closing); } catch (_) {} }
      // A failed or interrupted write remains available for diagnosis. Never
      // delete a pre-existing or unexpectedly replaced temporary path here.
      throw new Error('vault write unavailable');
    } finally { if (random !== undefined) random.fill(0); copy.fill(0); }
  }
}
