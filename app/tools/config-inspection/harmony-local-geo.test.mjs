import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { stripTypeScriptTypes } from 'node:module';

const source = readFileSync(new URL('../../entry/src/main/ets/runtime/HarmonyLocalGeoAdapter.ets', import.meta.url), 'utf8')
  .replace(/^import .*;\s*$/gm, '').replaceAll('export class ', 'class ');
const code = stripTypeScriptTypes(source, { mode: 'strip' });

function fixture(bytes = new Uint8Array([1, 2, 3])) {
  let data = bytes.slice(), offset = 0, kind = 'file', directory = true, failClose = false, truncate = false, append = false;
  const calls = [], reads = [];
  let readLimit = Infinity;
  const fs = {
    OpenMode: { READ_ONLY: 0, NOFOLLOW: 0o400000, NONBLOCK: 0o4000 },
    async lstat(path) { calls.push(['lstat', path]); return { isDirectory: () => directory }; },
    async open(path, flags) { calls.push(['open', path, flags]); return { fd: 42 }; },
    async stat(fd) { assert.equal(fd, 42); return { isFile: () => kind === 'file', size: bytes.length }; },
    async read(fd, buffer, options) {
      assert.equal(fd, 42); const out = new Uint8Array(buffer);
      reads.push(buffer);
      let n = Math.min(options?.length ?? out.length, data.length - offset, readLimit);
      if (truncate && offset > 0) n = 0;
      if (append && offset >= data.length && out.length) { out[0] = 9; return 1; }
      out.set(data.subarray(offset, offset + n)); offset += n; return n;
    },
    async close(file) { calls.push(['close', file.fd]); if (failClose) throw new Error('close failed'); }
  };
  const cryptoFramework = { createMd(name) {
    assert.equal(name, 'SHA256'); let input;
    return { async update(blob) { input = blob.data; }, async digest() { return { data: new Uint8Array(createHash('sha256').update(input).digest()) }; } };
  } };
  const classes = new Function('fs', 'cryptoFramework', `${code}; return { HarmonyLocalGeoReader, HarmonyLocalGeoHasher };`)(fs, cryptoFramework);
  return { ...classes, calls, reads, setReadLimit: v => { readLimit = v; },
    setDirectory: v => { directory = v; }, setKind: v => { kind = v; },
    setCloseFailure: v => { failClose = v; }, setTruncate: v => { truncate = v; }, setAppend: v => { append = v; } };
}

test('reads only the fixed private path using nofollow and checks exact EOF', async () => {
  const f = fixture(); const reader = new f.HarmonyLocalGeoReader('/app/files');
  assert.deepEqual(await reader.read(3), new Uint8Array([1, 2, 3]));
  assert.deepEqual(f.calls, [['lstat', '/app/files/clashic-geo'], ['open', '/app/files/clashic-geo/geoip.dat', 0o400000 | 0o4000], ['close', 42]]);
});
test('rejects directory traversal, non-directory, nonregular and wrong size', async () => {
  const f = fixture(); assert.throws(() => new f.HarmonyLocalGeoReader('/app/../other'));
  f.setDirectory(false); await assert.rejects(new f.HarmonyLocalGeoReader('/app').read(3));
  f.setDirectory(true); f.setKind('fifo'); await assert.rejects(new f.HarmonyLocalGeoReader('/app').read(3));
  f.setKind('file'); await assert.rejects(new f.HarmonyLocalGeoReader('/app').read(4));
  await assert.rejects(new f.HarmonyLocalGeoReader('/app').read(33 * 1024 * 1024));
});
test('rejects short input, appended input and close failure', async () => {
  const short = fixture(new Uint8Array(20000)); short.setReadLimit(1000); short.setTruncate(true);
  await assert.rejects(new short.HarmonyLocalGeoReader('/app').read(20000));
  const appended = fixture(); appended.setAppend(true); await assert.rejects(new appended.HarmonyLocalGeoReader('/app').read(3));
  const close = fixture(); close.setCloseFailure(true); await assert.rejects(new close.HarmonyLocalGeoReader('/app').read(3));
  assert.equal(close.calls.filter(x => x[0] === 'close').length, 1);
});
test('the pinned-size regular file is read into its returned buffer in one data read plus EOF', async () => {
  const input = new Uint8Array(16503149);
  input[input.length - 1] = 73;
  const f = fixture(input);
  const output = await new f.HarmonyLocalGeoReader('/app').read(input.length);
  assert.deepEqual(output, input);
  assert.deepEqual(f.reads.map(buffer => buffer.byteLength), [input.length, 1]);
  assert.equal(f.reads[0], output.buffer);
});
test('short reads preserve byte order and reuse one cleared scratch buffer', async () => {
  const input = Uint8Array.from({ length: 700193 }, (_, i) => i % 251);
  const f = fixture(input); f.setReadLimit(90001);
  const output = await new f.HarmonyLocalGeoReader('/app').read(input.length);
  assert.deepEqual(output, input);
  const intermediate = f.reads.slice(1, -1);
  assert.ok(intermediate.length > 2);
  assert.equal(new Set(intermediate).size, 1);
  assert.ok(new Uint8Array(intermediate[0]).every(value => value === 0));
});
test('platform SHA-256 adapter returns the expected digest without altering input', async () => {
  const f = fixture(); const data = new TextEncoder().encode('abc');
  const digest = await new f.HarmonyLocalGeoHasher().sha256(data);
  assert.equal(Buffer.from(digest).toString('hex'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
  assert.equal(new TextDecoder().decode(data), 'abc');
  await assert.rejects(new f.HarmonyLocalGeoHasher().sha256(new Uint8Array()));
});
