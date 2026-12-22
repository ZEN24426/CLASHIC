import { fileIo as fs } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { GeoByteSource, GeoLocalSlot } from './GeoDataProvisioner';
import { HarmonyLocalGeoReader } from './HarmonyLocalGeoAdapter';

const MAX_BYTES = 32 * 1024 * 1024;
const CHUNK_BYTES = 64 * 1024;
const MAX_URL = 512;

function validDirectoryName(filesDir: string): boolean {
  return typeof filesDir === 'string' && filesDir.startsWith('/') && filesDir.length <= 4000 &&
    !filesDir.includes('\u0000') &&
    !filesDir.split('/').some((part: string): boolean => part === '.' || part === '..');
}

/** Fixed-host download of the pinned GEOIP asset. Only the transport is
 * provided here: content approval is the caller's exact size and SHA-256 pin,
 * and a single request is bounded and read into memory once. */
export class HarmonyGeoDownloader implements GeoByteSource {
  async download(url: string, expectedSize: number): Promise<Uint8Array> {
    if (typeof url !== 'string' || !url.startsWith('https://') || url.length > MAX_URL ||
      !Number.isSafeInteger(expectedSize) || expectedSize < 1 || expectedSize > MAX_BYTES) {
      throw new Error('geo unavailable');
    }
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: false,
        connectTimeout: 15000,
        readTimeout: 300000,
        maxRedirects: 5,
        maxLimit: expectedSize
      });
      if (response.responseCode !== http.ResponseCode.OK || !(response.result instanceof ArrayBuffer)) {
        throw new Error('geo unavailable');
      }
      const body = response.result as ArrayBuffer;
      if (body.byteLength !== expectedSize) throw new Error('geo unavailable');
      return new Uint8Array(body.slice(0));
    } finally {
      request.destroy();
    }
  }
}

/** Fixed private slot: <filesDir>/clashic-geo/geoip.dat. Reads go through the
 * existing nofollow reader. Installs write a fresh sibling temp file, fsync it
 * and rename it over the slot, so the extension never observes partial data. */
export class HarmonyGeoSlot implements GeoLocalSlot {
  private readonly reader: HarmonyLocalGeoReader;
  private readonly directory: string;
  private readonly finalPath: string;
  private readonly tempPath: string;

  constructor(filesDir: string) {
    if (!validDirectoryName(filesDir)) throw new Error('geo unavailable');
    const base = filesDir.replace(/\/+$/, '');
    this.directory = base + '/clashic-geo';
    this.finalPath = this.directory + '/geoip.dat';
    this.tempPath = this.directory + '/geoip.dat.tmp';
    this.reader = new HarmonyLocalGeoReader(filesDir);
  }

  read(expectedSize: number): Promise<Uint8Array> {
    return this.reader.read(expectedSize);
  }

  async install(data: Uint8Array): Promise<void> {
    if (!(data instanceof Uint8Array) || data.length < 1 || data.length > MAX_BYTES ||
      data.byteOffset !== 0 || data.byteLength !== data.buffer.byteLength) {
      throw new Error('geo unavailable');
    }
    let file: fs.File | undefined;
    let tempOpened = false;
    try {
      await this.ensureDirectory();
      try { await fs.unlink(this.tempPath); } catch (_) { /* absent or failed; open below fails closed */ }
      file = await fs.open(this.tempPath,
        fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC | fs.OpenMode.NOFOLLOW);
      tempOpened = true;
      let offset = 0;
      for (let calls = 0; calls < 8192 && offset < data.length; calls++) {
        const n = Math.min(CHUNK_BYTES, data.length - offset);
        const chunk = new Uint8Array(n);
        try {
          chunk.set(data.subarray(offset, offset + n));
          const written = await fs.write(file.fd, chunk.buffer);
          if (!Number.isSafeInteger(written) || written !== n) throw new Error('geo unavailable');
          offset += n;
        } finally {
          chunk.fill(0);
        }
      }
      if (offset !== data.length) throw new Error('geo unavailable');
      await fs.fsync(file.fd);
      const closing = file;
      file = undefined;
      await fs.close(closing);
      await fs.rename(this.tempPath, this.finalPath);
    } catch (_) {
      if (file !== undefined) { try { await fs.close(file); } catch (_) { /* cleanup only */ } }
      if (tempOpened) { try { await fs.unlink(this.tempPath); } catch (_) { /* cleanup only */ } }
      throw new Error('geo unavailable');
    }
  }

  private async ensureDirectory(): Promise<void> {
    let stat: fs.Stat;
    try {
      stat = await fs.lstat(this.directory);
    } catch (_) {
      try { await fs.mkdir(this.directory); } catch (_) { /* raced with another install */ }
      stat = await fs.lstat(this.directory);
    }
    if (stat.isSymbolicLink() || !stat.isDirectory()) throw new Error('geo unavailable');
  }
}
