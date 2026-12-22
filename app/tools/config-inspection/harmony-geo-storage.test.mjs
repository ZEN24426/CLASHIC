import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';

const source = readFileSync(new URL('../../entry/src/main/ets/runtime/HarmonyGeoStorage.ets', import.meta.url), 'utf8')
  .replace(/^import .*;\s*$/gm, '')
  .replaceAll('export class ', 'class ')
  .replace(/ implements [A-Za-z]+/, '');
const code = stripTypeScriptTypes(source, { mode: 'strip' });

function fixture() {
  const files = new Map();
  const calls = [];
  const requests = [];
  const response = { current: { responseCode: 200, result: new ArrayBuffer(0) } };
  let directory = false, symlinkDirectory = false, failRenameOnce = false, partialWrite = false;
  const fs = {
    OpenMode: { CREATE: 0o100, READ_WRITE: 0o2, TRUNC: 0o1000, NOFOLLOW: 0o400000 },
    async lstat(path) {
      calls.push(['lstat', path]);
      const isDirectory = path.endsWith('/clashic-geo') && (directory || symlinkDirectory);
      return { isDirectory: () => isDirectory && !symlinkDirectory, isSymbolicLink: () => symlinkDirectory };
    },
    async mkdir(path) { calls.push(['mkdir', path]); directory = true; },
    async unlink(path) { calls.push(['unlink', path]); files.delete(path.endsWith('.tmp') ? 'temp' : path); },
    async open(path, flags) { calls.push(['open', path, flags]); return { fd: 42 }; },
    async write(fd, buffer) {
      const bytes = new Uint8Array(buffer);
      calls.push(['write', fd, bytes.length]);
      if (partialWrite) return bytes.length - 1;
      const previous = files.get('temp') ? new Uint8Array(files.get('temp')) : new Uint8Array(0);
      const merged = new Uint8Array(previous.length + bytes.length);
      merged.set(previous); merged.set(bytes, previous.length);
      files.set('temp', merged);
      return bytes.length;
    },
    async fsync(fd) { calls.push(['fsync', fd]); },
    async close(file) { calls.push(['close', file.fd]); },
    async rename(oldPath, newPath) {
      calls.push(['rename', oldPath, newPath]);
      if (failRenameOnce && files.has(newPath)) { failRenameOnce = false; throw new Error('exists'); }
      const data = files.get('temp');
      if (data === undefined) throw new Error('missing temp');
      files.delete('temp');
      files.set(newPath, data);
    }
  };
  const http = {
    RequestMethod: { GET: 'GET' },
    HttpDataType: { ARRAY_BUFFER: 2 },
    ResponseCode: { OK: 200 },
    createHttp() {
      const record = { options: undefined, destroyed: false };
      requests.push(record);
      return {
        async request(url, options) { record.url = url; record.options = options; return response.current; },
        destroy() { record.destroyed = true; }
      };
    }
  };
  class Reader {
    constructor(dir) { this.dir = dir; }
    async read(size) {
      const data = files.get(this.dir.replace(/\/+$/, '') + '/clashic-geo/geoip.dat');
      if (data === undefined || data.length !== size) throw new Error('geo unavailable');
      return new Uint8Array(data);
    }
  }
  const classes = new Function('fs', 'http', 'HarmonyLocalGeoReader', `${code}; return { HarmonyGeoDownloader, HarmonyGeoSlot };`)(fs, http, Reader);
  return {
    ...classes, files, calls, requests,
    setDirectory: v => { directory = v; },
    setSymlink: v => { symlinkDirectory = v; },
    failNextRename: () => { failRenameOnce = true; },
    setPartialWrite: v => { partialWrite = v; },
    setResponse: value => { response.current = value; }
  };
}

test('install writes, fsyncs and renames the complete asset into the fixed slot', async () => {
  const f = fixture(); f.setDirectory(true);
  const data = new Uint8Array(150000).fill(7);
  await new f.HarmonyGeoSlot('/app/files').install(data);
  const final = f.files.get('/app/files/clashic-geo/geoip.dat');
  assert.equal(final.length, data.length);
  assert.ok(final.every(x => x === 7));
  assert.equal(f.files.has('temp'), false);
  assert.equal(f.calls.filter(c => c[0] === 'fsync').length, 1);
  assert.deepEqual(f.calls.filter(c => c[0] === 'rename')[0],
    ['rename', '/app/files/clashic-geo/geoip.dat.tmp', '/app/files/clashic-geo/geoip.dat']);
  assert.equal(f.calls.filter(c => c[0] === 'write').length, 3);
});

test('a failed replace preserves the installed slot and a fresh attempt can replace it', async () => {
  const f = fixture(); f.setDirectory(true);
  f.files.set('/app/files/clashic-geo/geoip.dat', new Uint8Array([1, 2, 3]));
  f.failNextRename();
  await assert.rejects(new f.HarmonyGeoSlot('/app/files').install(new Uint8Array([9, 9])));
  assert.deepEqual([...f.files.get('/app/files/clashic-geo/geoip.dat')], [1, 2, 3]);
  assert.equal(f.files.has('temp'), false);
  await new f.HarmonyGeoSlot('/app/files').install(new Uint8Array([9, 9]));
  assert.deepEqual([...f.files.get('/app/files/clashic-geo/geoip.dat')], [9, 9]);
  assert.equal(f.calls.filter(c => c[0] === 'rename').length, 2);
  assert.equal(f.calls.some(c => c[0] === 'unlink' && c[1] === '/app/files/clashic-geo/geoip.dat'), false);
});

test('partial writes, symlinked directories and bad buffers are rejected without a slot', async () => {
  const partial = fixture(); partial.setDirectory(true); partial.setPartialWrite(true);
  await assert.rejects(new partial.HarmonyGeoSlot('/app/files').install(new Uint8Array([1])));
  assert.equal(partial.files.has('/app/files/clashic-geo/geoip.dat'), false);

  const linked = fixture(); linked.setDirectory(true); linked.setSymlink(true);
  await assert.rejects(new linked.HarmonyGeoSlot('/app/files').install(new Uint8Array([1])));
  assert.equal(linked.calls.some(c => c[0] === 'open'), false);
  assert.equal(linked.calls.some(c => c[0] === 'unlink'), false);

  const f = fixture(); f.setDirectory(true);
  const slot = new f.HarmonyGeoSlot('/app/files');
  await assert.rejects(slot.install(new Uint8Array(0)));
  await assert.rejects(slot.install(new Uint8Array([1, 2, 3]).subarray(1)));
  assert.throws(() => new f.HarmonyGeoSlot('/app/../other'));
});

test('the downloader rejects non-https and unbounded sizes before any request', async () => {
  const f = fixture();
  const downloader = new f.HarmonyGeoDownloader();
  await assert.rejects(downloader.download('http://plain.invalid/x', 1));
  await assert.rejects(downloader.download('https://ok.invalid/x', 33 * 1024 * 1024));
  await assert.rejects(downloader.download('https://ok.invalid/x', 0));
  assert.equal(f.requests.length, 0);
});

test('the downloader returns an owned copy, sets bounds and destroys the request', async () => {
  const f = fixture();
  const body = new Uint8Array([5, 6, 7]);
  f.setResponse({ responseCode: 200, result: body.buffer.slice(0) });
  const data = await new f.HarmonyGeoDownloader().download('https://ok.invalid/x', 3);
  assert.deepEqual([...data], [5, 6, 7]);
  data[0] = 0;
  assert.equal(body[0], 5);
  const record = f.requests[0];
  assert.equal(record.destroyed, true);
  assert.equal(record.options.maxLimit, 3);
  assert.equal(record.options.maxRedirects, 5);
  assert.equal(record.options.connectTimeout, 15000);
  assert.equal(record.options.readTimeout, 300000);
  assert.equal(record.options.usingCache, false);
});

test('the downloader rejects non-200 responses and length mismatches', async () => {
  const f = fixture();
  const downloader = new f.HarmonyGeoDownloader();
  f.setResponse({ responseCode: 302, result: new ArrayBuffer(3) });
  await assert.rejects(downloader.download('https://ok.invalid/x', 3));
  f.setResponse({ responseCode: 200, result: new ArrayBuffer(2) });
  await assert.rejects(downloader.download('https://ok.invalid/x', 3));
  f.setResponse({ responseCode: 200, result: 'text' });
  await assert.rejects(downloader.download('https://ok.invalid/x', 3));
  assert.ok(f.requests.every(r => r.destroyed));
});
