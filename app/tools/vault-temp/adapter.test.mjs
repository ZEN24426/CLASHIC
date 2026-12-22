import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { VaultTransaction } from '../../entry/src/main/ets/vault/VaultTransaction.ts';

const source = readFileSync(new URL('../../entry/src/main/ets/vault/HarmonyVaultFiles.ets', import.meta.url), 'utf8')
  .replace(/^import .*;\s*$/gm, '').replace('export class HarmonyVaultFiles', 'class HarmonyVaultFiles');
const code = stripTypeScriptTypes(source, { mode: 'strip' });

function fixture() {
  const disk = new Map(), handles = new Map(), calls = [];
  let nextFd = 10, shortWrite = false, kind = 'file', sequence = 0, randomFail = false, tokenOverride, failMarkerRename = false;
  const fs = {
    OpenMode: { READ_ONLY: 0, NOFOLLOW: 0o400000, NONBLOCK: 0o4000 },
    async mkdir() {}, async lstat() { return { isDirectory: () => true }; },
    async listFile(dir, options) { assert.equal(options.listNum, 128); return [...disk.keys()].filter(p => p.startsWith(dir + '/')).slice(0,128); },
    async open(path, mode) {
      calls.push(['open', path, mode]);
      if (!disk.has(path)) throw { code: 13900002 };
      const fd = nextFd++; handles.set(fd, { path, offset: 0 }); return { fd };
    },
    async stat(fd) { return { size: disk.get(handles.get(fd).path).length, isFile: () => kind === 'file' }; },
    async read(fd, buffer, options) {
      const h = handles.get(fd), bytes = disk.get(h.path), out = new Uint8Array(buffer);
      const length = options?.length ?? out.length;
      calls.push(['read', buffer, length]);
      const n = Math.min(length, bytes.length - h.offset);
      out.set(bytes.subarray(h.offset, h.offset + n)); h.offset += n; return n;
    },
    async write(fd, buffer) {
      const h = handles.get(fd), bytes = new Uint8Array(buffer).slice();
      disk.set(h.path, bytes); return shortWrite ? bytes.length - 1 : bytes.length;
    },
    async fsync(fd) { calls.push(['fsync', fd]); },
    async close(file) { const fd = typeof file === 'number' ? file : file.fd; calls.push(['close', fd]); handles.delete(fd); },
    async rename(from, to) { calls.push(['rename', from, to]); if (failMarkerRename && to.endsWith('/marker')) throw Error('rename failed'); disk.set(to, disk.get(from)); disk.delete(from); }
  };
  const native = { createVaultTemp(dir, name, token) {
    const path = `${dir}/${name}.tmp.${token}`; calls.push(['exclusive', path]);
    if (disk.has(path)) return -1;
    disk.set(path, new Uint8Array()); const fd = nextFd++; handles.set(fd, { path, offset: 0 }); return fd;
  }};
  const cryptoFramework = { createRandom() { return { async generateRandom(n) {
    assert.equal(n, 16); if (randomFail) throw Error('random unavailable');
    const data = new Uint8Array(16); data[15] = tokenOverride ?? ++sequence; return { data };
  }}; } };
  const Adapter = new Function('fs', 'configInspection', 'cryptoFramework', `${code}; return HarmonyVaultFiles;`)(fs, native, cryptoFramework);
  return { adapter: new Adapter('/app', 'profile'), disk, calls, setShortWrite: v => { shortWrite = v; }, setNonFile: () => { kind = 'fifo'; }, setToken: v => { tokenOverride = v; }, failRandom: () => { randomFail = true; }, setFailMarkerRename: v => { failMarkerRename = v; } };
}

test('reads regular files with no-follow and nonblocking flags, and closes the descriptor', async () => {
  const f = fixture(); f.disk.set('/app/clashic-vault/profile/a', new Uint8Array([1,2,3]));
  assert.deepEqual(await f.adapter.read('a'), new Uint8Array([1,2,3]));
  assert.equal(f.calls.find(x => x[0] === 'open')[2], 0o400000 | 0o4000);
  assert.equal(f.calls.filter(x => x[0] === 'close').length, 1);
});
test('rejects nonregular reads before consuming data and closes the descriptor', async () => {
  const f = fixture(); f.disk.set('/app/clashic-vault/profile/a', new Uint8Array([1])); f.setNonFile();
  await assert.rejects(f.adapter.read('a')); assert.equal(f.calls.filter(x => x[0] === 'close').length, 1);
});
test('large records reuse a bounded read buffer and clear it before returning', async () => {
  const f = fixture();
  const data = new Uint8Array(20 * 1024).fill(9);
  f.disk.set('/app/clashic-vault/profile/a', data);
  assert.deepEqual(await f.adapter.read('a'), data);
  const reads = f.calls.filter(call => call[0] === 'read');
  assert.deepEqual(reads.map(call => call[2]), [16 * 1024, 4 * 1024, 1]);
  assert.equal(reads[0][1], reads[1][1]);
  assert.ok(new Uint8Array(reads[0][1]).every(value => value === 0));
});
test('legacy temporary content remains intact while a fresh replacement succeeds', async () => {
  const f = fixture(), path = '/app/clashic-vault/profile/a.tmp'; f.disk.set(path, new Uint8Array([9,8]));
  await f.adapter.replace('a', new Uint8Array([1,2,3]));
  assert.deepEqual(f.disk.get(path), new Uint8Array([9,8]));
  assert.deepEqual(f.disk.get('/app/clashic-vault/profile/a'), new Uint8Array([1,2,3]));
});
test('partial writes close once and preserve the temporary file for diagnosis', async () => {
  const f = fixture(); f.setShortWrite(true); await assert.rejects(f.adapter.replace('a', new Uint8Array([1,2,3])));
  assert.deepEqual(f.disk.get('/app/clashic-vault/profile/a.tmp.00000000000000000000000000000001'), new Uint8Array([1,2,3]));
  assert.equal(f.calls.filter(x => x[0] === 'close').length, 1);
  assert.equal(f.calls.some(x => x[0] === 'rename'), false);
});
test('after interrupted write, retry preserves stale bytes and replaces only the committed path', async () => {
  const f = fixture(), base='/app/clashic-vault/profile/'; f.disk.set(base+'a', new Uint8Array([7]));
  f.setShortWrite(true); await assert.rejects(f.adapter.replace('a', new Uint8Array([1,2,3])));
  assert.deepEqual(f.disk.get(base+'a'), new Uint8Array([7]));
  f.setShortWrite(false); await f.adapter.replace('a', new Uint8Array([4,5]));
  assert.deepEqual(f.disk.get(base+'a'), new Uint8Array([4,5]));
  assert.deepEqual(f.disk.get(base+'a.tmp.00000000000000000000000000000001'), new Uint8Array([1,2,3]));
});
test('random collision or RNG failure never replaces existing data', async () => {
  const f = fixture(), base='/app/clashic-vault/profile/'; f.disk.set(base+'a', new Uint8Array([7]));
  f.disk.set(base+'a.tmp.00000000000000000000000000000001', new Uint8Array([9])); f.setToken(1);
  await assert.rejects(f.adapter.replace('a', new Uint8Array([1])));
  assert.deepEqual(f.disk.get(base+'a'), new Uint8Array([7]));
  assert.deepEqual(f.disk.get(base+'a.tmp.00000000000000000000000000000001'), new Uint8Array([9]));
  f.failRandom(); await assert.rejects(f.adapter.replace('a', new Uint8Array([2])));
  assert.equal(f.calls.filter(x => x[0] === 'exclusive').length, 1);
});
test('bounded directory inventory stops before creating another temporary record', async () => {
  const f = fixture(), base='/app/clashic-vault/profile/';
  for (let i=0;i<128;i++) f.disk.set(base+'stale'+i, new Uint8Array([i & 255]));
  await assert.rejects(f.adapter.replace('a', new Uint8Array([1])));
  assert.equal(f.disk.size, 128); assert.equal(f.calls.some(x => x[0] === 'exclusive'), false);
});
test('interrupted transactional save preserves committed data and later save succeeds without deleting its temp', async () => {
  const f = fixture(); let key = false;
  const cipher = { async hasKey() { return key; }, async createKey() { key = true; },
    async seal(_kind, bytes) { return bytes.slice(); }, async open(_kind, bytes) { return bytes.slice(); } };
  const vault = new VaultTransaction(f.adapter, cipher);
  assert.equal((await vault.save(new Uint8Array([10,20]))).status, 'saved');
  f.setShortWrite(true);
  assert.equal((await vault.save(new Uint8Array([30,40]))).status, 'failed');
  assert.deepEqual((await vault.load()).data, new Uint8Array([10,20]));
  const stale = [...f.disk.keys()].find(p => /b\.tmp\./.test(p)); assert.ok(stale);
  const staleBytes = f.disk.get(stale).slice(); f.setShortWrite(false);
  assert.equal((await vault.save(new Uint8Array([50,60]))).status, 'saved');
  assert.deepEqual((await vault.load()).data, new Uint8Array([50,60]));
  assert.deepEqual(f.disk.get(stale), staleBytes);
});
test('failed marker replacement keeps old committed data and does not block a later transaction', async () => {
  const f = fixture(); let key = false;
  const cipher = { async hasKey() { return key; }, async createKey() { key = true; },
    async seal(_kind, bytes) { return bytes.slice(); }, async open(_kind, bytes) { return bytes.slice(); } };
  const vault = new VaultTransaction(f.adapter, cipher);
  assert.equal((await vault.save(new Uint8Array([1,2]))).status, 'saved');
  f.setFailMarkerRename(true); assert.equal((await vault.save(new Uint8Array([3,4]))).status, 'failed');
  assert.deepEqual((await vault.load()).data, new Uint8Array([1,2]));
  const leftover = [...f.disk.keys()].find(p => /marker\.tmp\./.test(p)); assert.ok(leftover);
  const original = f.disk.get(leftover).slice(); f.setFailMarkerRename(false);
  assert.equal((await vault.save(new Uint8Array([5,6]))).status, 'saved');
  assert.deepEqual((await vault.load()).data, new Uint8Array([5,6]));
  assert.deepEqual(f.disk.get(leftover), original);
});
test('successful replacement fsyncs and closes its exclusively created file before rename', async () => {
  const f = fixture(); await f.adapter.replace('marker', new Uint8Array([4,5]));
  assert.deepEqual(f.disk.get('/app/clashic-vault/profile/marker'), new Uint8Array([4,5]));
  assert.deepEqual(f.calls.map(x => x[0]), ['exclusive', 'fsync', 'close', 'rename']);
});
