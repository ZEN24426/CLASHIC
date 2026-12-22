import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';
import { VaultTransaction } from '../../entry/src/main/ets/vault/VaultTransaction.ts';

class MemoryFiles {
  records = new Map(); fault = '';
  async read(name) { const value = this.records.get(name); return value ? value.slice() : null; }
  async replace(name, data) {
    if (this.fault === 'before-'+name) throw Error('synthetic failure');
    this.records.set(name, data.slice());
    if (this.fault === 'after-'+name) throw Error('synthetic failure');
  }
}
class AesCipher {
  key; creates = 0;
  async hasKey() { return this.key !== undefined; }
  async createKey() { if (this.key) throw Error('no overwrite'); this.key = randomBytes(32); this.creates++; }
  async seal(kind, bytes) {
    if (!this.key) throw Error('missing key');
    const nonce = randomBytes(12), aes = createCipheriv('aes-256-gcm', this.key, nonce);
    aes.setAAD(Buffer.from(kind)); const enc = Buffer.concat([aes.update(bytes), aes.final()]);
    return new Uint8Array(Buffer.concat([nonce, enc, aes.getAuthTag()]));
  }
  async open(kind, bytes) {
    if (!this.key || bytes.length < 28) throw Error('invalid');
    const value = Buffer.from(bytes), aes = createDecipheriv('aes-256-gcm', this.key, value.subarray(0,12));
    aes.setAAD(Buffer.from(kind)); aes.setAuthTag(value.subarray(value.length-16));
    return new Uint8Array(Buffer.concat([aes.update(value.subarray(12,-16)), aes.final()]));
  }
}
const encode = s => new TextEncoder().encode(s);
const decode = b => new TextDecoder().decode(b);

test('two encrypted slots commit through a sealed marker and survive a new instance', async () => {
  const files = new MemoryFiles(), cipher = new AesCipher(), first = new VaultTransaction(files, cipher);
  assert.equal((await first.load()).status, 'empty');
  assert.equal((await first.save(encode('synthetic-first'))).status, 'saved');
  assert.equal(decode((await first.load()).data), 'synthetic-first');
  assert.equal((await first.save(encode('synthetic-second'))).status, 'saved');
  const loaded = await new VaultTransaction(files, cipher).load();
  assert.equal(loaded.status, 'ready'); assert.equal(decode(loaded.data), 'synthetic-second');
  for (const value of files.records.values()) assert.equal(Buffer.from(value).includes('synthetic'), false);
  assert.equal(cipher.creates, 1);
});

test('failed marker replacement preserves previous commit or yields an explicitly uncertain outcome', async () => {
  const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
  assert.equal((await vault.save(encode('old'))).status, 'saved');
  files.fault = 'before-marker'; assert.equal((await vault.save(encode('new'))).status, 'failed'); files.fault = '';
  assert.equal(decode((await vault.load()).data), 'old');
  files.fault = 'after-marker'; assert.equal((await vault.save(encode('new'))).status, 'failed'); files.fault = '';
  assert.equal(decode((await vault.load()).data), 'new');
});

test('loads only the authenticated slot, while saves still check the inactive target', async () => {
  const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
  assert.equal((await vault.save(encode('first'))).status, 'saved');
  const reads = [];
  const read = files.read.bind(files);
  files.read = async name => {
    reads.push(name);
    if (name === 'b') throw Error('inactive slot unavailable');
    return read(name);
  };
  assert.equal(decode((await vault.load()).data), 'first');
  assert.deepEqual(reads, ['marker', 'a']);
  reads.length = 0;
  assert.equal((await vault.save(encode('second'))).status, 'failed');
  assert.deepEqual(reads, ['marker', 'b']);
  files.read = read;
  assert.equal(decode((await vault.load()).data), 'first');
});

test('successful replace is not reported saved unless the committed marker and slot read back correctly', async () => {
  for (const fault of ['lost-marker', 'damaged-marker', 'damaged-payload', 'read-error']) {
    const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
    assert.equal((await vault.save(encode('old'))).status, 'saved');
    const replace = files.replace.bind(files), read = files.read.bind(files);
    let committed = false;
    files.replace = async (name, bytes) => {
      if (name === 'marker' && fault === 'lost-marker') { committed = true; return; }
      await replace(name, bytes);
      if (name === 'b' && fault === 'damaged-payload') files.records.get(name)[12] ^= 1;
      if (name === 'marker') {
        committed = true;
        if (fault === 'damaged-marker') files.records.get(name)[12] ^= 1;
      }
    };
    files.read = async name => {
      if (committed && fault === 'read-error') throw Error('synthetic post-commit read failure');
      return read(name);
    };
    assert.equal((await vault.save(encode('new'))).status, 'failed', fault);
    files.read = read;
    if (fault === 'lost-marker') assert.equal(decode((await vault.load()).data), 'old');
    if (fault === 'read-error') assert.equal(decode((await vault.load()).data), 'new');
    if (fault === 'damaged-marker' || fault === 'damaged-payload') assert.equal((await vault.load()).status, 'corrupt');
  }
});

test('tampering, missing key, orphan and missing slot fail closed without regenerating keys', async () => {
  for (const damage of ['marker', 'a', 'key', 'missing-slot']) {
    const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
    assert.equal((await vault.save(encode('synthetic'))).status, 'saved');
    if (damage === 'key') cipher.key = undefined;
    else if (damage === 'missing-slot') files.records.delete('a');
    else files.records.get(damage)[12] ^= 1;
    assert.equal((await vault.load()).status, damage === 'key' ? 'key-missing' : 'corrupt');
    assert.equal((await vault.save(encode('replacement'))).status, damage === 'key' ? 'key-missing' : 'corrupt');
    assert.equal(cipher.creates, 1);
  }
  const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
  await cipher.createKey(); files.records.set('a', new Uint8Array([1]));
  assert.equal((await vault.load()).status, 'orphan');
  assert.equal((await vault.save(encode('replacement'))).status, 'orphan');
});

test('rejects invalid data and concurrent operations', async () => {
  const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
  assert.equal((await vault.save(new Uint8Array())).status, 'invalid');
  assert.equal((await vault.save(new Uint8Array(48*1024+1))).status, 'invalid');
  let release; const wait = new Promise(resolve => { release = resolve; });
  const read = files.read.bind(files); files.read = async name => { await wait; return read(name); };
  const first = vault.save(encode('synthetic'));
  assert.equal((await vault.load()).status, 'busy'); release();
  assert.equal((await first).status, 'saved');
});

test('round-trips a synthetic 48 KiB payload in the host model', async () => {
  const data = new Uint8Array(48*1024);
  for (let i = 0; i < data.length; i++) data[i] = (i*31+17)&255;
  const vault = new VaultTransaction(new MemoryFiles(), new AesCipher());
  assert.equal((await vault.save(data)).status, 'saved');
  const loaded = await vault.load();
  assert.equal(loaded.status, 'ready'); assert.deepEqual(loaded.data, data);
  loaded.data.fill(0); data.fill(0);
});

test('interrupted first commit is never mistaken for an empty store', async () => {
  for (const fault of ['before-marker', 'after-a']) {
    const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
    files.fault = fault;
    assert.equal((await vault.save(encode('first'))).status, 'failed');
    files.fault = '';
    assert.equal((await vault.load()).status, 'orphan');
    assert.equal((await vault.save(encode('replacement'))).status, 'orphan');
    assert.equal(cipher.creates, 1);
  }
});

test('read errors and a revision mismatch never overwrite committed data', async () => {
  const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
  assert.equal((await vault.save(encode('old'))).status, 'saved');
  const oldMarker = files.records.get('marker').slice();
  const oldSlot = files.records.get('a').slice();
  const read = files.read.bind(files);
  files.read = async name => { if (name === 'a') throw Error('read unavailable'); return read(name); };
  assert.equal((await vault.save(encode('new'))).status, 'failed');
  files.read = read;
  assert.deepEqual(files.records.get('marker'), oldMarker);
  assert.deepEqual(files.records.get('a'), oldSlot);
  const wrongRevision = new Uint8Array([0, 0, 0, 2, 0]);
  files.records.set('marker', await cipher.seal('marker', wrongRevision));
  assert.equal((await vault.load()).status, 'corrupt');
  assert.equal((await vault.save(encode('new'))).status, 'corrupt');
  assert.deepEqual(files.records.get('a'), oldSlot);
});


test('recovery assessment authenticates candidates without mutating files or creating keys', async () => {
  const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
  files.fault = 'before-marker';
  assert.equal((await vault.save(encode('first'))).status, 'failed'); files.fault = '';
  const before = new Map([...files.records].map(([name,bytes]) => [name, bytes.slice()]));
  const assessed = await vault.inspectRecovery();
  assert.deepEqual(assessed, {status:'candidates', candidates:1});
  assert.equal(cipher.creates, 1);
  assert.deepEqual(files.records, before);
  assert.equal((await vault.save(encode('replacement'))).status, 'orphan');
});

test('recovery assessment does not choose between two authenticated slots and fails closed', async () => {
  const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
  assert.equal((await vault.save(encode('first'))).status, 'saved');
  assert.equal((await vault.save(encode('second'))).status, 'saved');
  files.records.get('marker')[12] ^= 1;
  const before = new Map([...files.records].map(([name,bytes]) => [name, bytes.slice()]));
  assert.deepEqual(await vault.inspectRecovery(), {status:'candidates', candidates:2});
  assert.deepEqual(files.records, before);
  files.records.get('a')[12] ^= 1; files.records.get('b')[12] ^= 1;
  assert.deepEqual(await vault.inspectRecovery(), {status:'no-verified-candidates', candidates:0});
  cipher.key = undefined;
  assert.deepEqual(await vault.inspectRecovery(), {status:'key-missing', candidates:0});
  assert.equal(cipher.creates,1);
});

test('healthy or empty recovery assessment does not return configuration plaintext', async () => {
  const files = new MemoryFiles(), cipher = new AesCipher(), vault = new VaultTransaction(files, cipher);
  assert.deepEqual(await vault.inspectRecovery(), {status:'empty', candidates:0});
  assert.equal((await vault.save(encode('synthetic-secret'))).status, 'saved');
  assert.deepEqual(await vault.inspectRecovery(), {status:'ready', candidates:0});
});
