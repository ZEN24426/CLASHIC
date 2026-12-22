import { fileIo as fs } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { LocalGeoReader, LocalGeoHasher } from './LocalGeoResource';

const MAX_BYTES = 32 * 1024 * 1024;
const SHORT_READ_CHUNK = 256 * 1024;

/** Read only the fixed private slot. This adapter does not create or update
 * the resource, choose a pin, request permissions, or authorize a session. */
export class HarmonyLocalGeoReader implements LocalGeoReader {
  private directory: string;
  private path: string;
  constructor(filesDir: string) {
    if (typeof filesDir !== 'string' || !filesDir.startsWith('/') || filesDir.length > 4000 ||
      filesDir.includes('\u0000') || filesDir.split('/').some((part: string): boolean => part === '.' || part === '..')) {
      throw new Error('geo unavailable');
    }
    this.directory = filesDir.replace(/\/+$/, '') + '/clashic-geo';
    this.path = this.directory + '/geoip.dat';
  }

  async read(expectedSize: number): Promise<Uint8Array> {
    if (!Number.isSafeInteger(expectedSize) || expectedSize < 1 || expectedSize > MAX_BYTES) throw new Error('geo unavailable');
    let file: fs.File | undefined;
    let output: Uint8Array | undefined;
    let scratch: Uint8Array | undefined;
    let closeAttempted = false;
    try {
      // Final directory and file symlinks are rejected. Parent path races and
      // same-UID mutation still require an independently reviewed installer.
      const directory = await fs.lstat(this.directory);
      if (!directory.isDirectory()) throw new Error('geo unavailable');
      file = await fs.open(this.path, fs.OpenMode.READ_ONLY | fs.OpenMode.NOFOLLOW | fs.OpenMode.NONBLOCK);
      const stat = await fs.stat(file.fd);
      if (!stat.isFile() || stat.size !== expectedSize) throw new Error('geo unavailable');
      output = new Uint8Array(expectedSize);
      let total = await fs.read(file.fd, output.buffer);
      if (!Number.isSafeInteger(total) || total <= 0 || total > expectedSize) throw new Error('geo unavailable');
      if (total < expectedSize) {
        scratch = new Uint8Array(Math.min(SHORT_READ_CHUNK, expectedSize - total));
        for (let calls = 1; calls < 8192 && total < expectedSize; calls++) {
          const length = Math.min(scratch.length, expectedSize - total);
          const n = await fs.read(file.fd, scratch.buffer, { length });
          if (!Number.isSafeInteger(n) || n <= 0 || n > length) throw new Error('geo unavailable');
          output.set(scratch.subarray(0, n), total);
          total += n;
        }
      }
      if (total !== expectedSize) throw new Error('geo unavailable');
      const extra = new Uint8Array(1);
      try { if (await fs.read(file.fd, extra.buffer) !== 0) throw new Error('geo unavailable'); }
      finally { extra.fill(0); }
      const finalStat = await fs.stat(file.fd);
      if (!finalStat.isFile() || finalStat.size !== expectedSize) throw new Error('geo unavailable');
      closeAttempted = true;
      await fs.close(file);
      return output;
    } catch (_) {
      if (output !== undefined) output.fill(0);
      if (file !== undefined && !closeAttempted) { try { await fs.close(file); } catch (_) {} }
      throw new Error('geo unavailable');
    } finally { scratch?.fill(0); }
  }
}

/** Hashes only caller-owned bytes using the platform SHA-256 implementation.
 * Callers must prevent concurrent mutation and independently verify the pin. */
export class HarmonyLocalGeoHasher implements LocalGeoHasher {
  async sha256(data: Uint8Array): Promise<Uint8Array> {
    if (!(data instanceof Uint8Array) || data.length < 1 || data.length > MAX_BYTES) throw new Error('geo unavailable');
    try {
      const md = cryptoFramework.createMd('SHA256');
      await md.update({ data });
      const result = (await md.digest()).data;
      if (!(result instanceof Uint8Array) || result.length !== 32 || result.buffer === data.buffer) throw new Error('geo unavailable');
      return result;
    } catch (_) { throw new Error('geo unavailable'); }
  }
}
