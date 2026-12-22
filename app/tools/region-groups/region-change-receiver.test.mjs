import test from 'node:test';
import assert from 'node:assert/strict';
import { RegionChangeReceiver } from '../../entry/src/main/ets/runtime/RegionChangeReceiver.ts';

const defer = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };
const tick = () => new Promise(r => setImmediate(r));

test('uses authority only and acknowledges after policy application', async () => {
  const calls = [];
  const receiver = new RegionChangeReceiver({
    async readAuthoritative() { calls.push('read'); return ['hk']; },
    async apply(value) { calls.push(`apply:${value.join(',')}`); return 'applied'; },
    async acknowledge(token) { calls.push(`ack:${token}`); },
    async requestStop() { calls.push('stop'); }
  });
  assert.equal(receiver.signal(1), true); assert.equal(await receiver.waitIdle(), true);
  assert.deepEqual(calls, ['read', 'apply:hk', 'ack:1']);
  assert.equal(receiver.signal(0), false); assert.equal(receiver.signal(2 ** 31), false);
});

test('newer signals during a slow read converge on the latest authoritative state', async () => {
  let state = ['hk'], reads = 0; const gate = defer(), calls = [];
  const receiver = new RegionChangeReceiver({
    async readAuthoritative() { reads++; if (reads === 1) { const old = state; await gate.promise; return old; } return state; },
    async apply(value) { calls.push(`apply:${value.join(',')}`); return 'applied'; },
    async acknowledge(token) { calls.push(`ack:${token}`); }, async requestStop() { calls.push('stop'); }
  });
  receiver.signal(1); while (reads === 0) await tick();
  state = ['jp']; receiver.signal(2); receiver.signal(3); gate.resolve();
  assert.equal(await receiver.waitIdle(), true);
  assert.deepEqual(calls, ['apply:hk', 'apply:jp', 'ack:3']);
});

test('read, apply, pending or acknowledgement failure requests stop without claiming success', async () => {
  for (const failure of ['read', 'pending', 'apply', 'ack']) {
    let stops = 0, acks = 0;
    const receiver = new RegionChangeReceiver({
      async readAuthoritative() { if (failure === 'read') throw Error('private'); return ['hk']; },
      async apply() { if (failure === 'apply') throw Error('private'); return failure === 'pending' ? 'pending' : 'applied'; },
      async acknowledge() { acks++; if (failure === 'ack') throw Error('private'); },
      async requestStop() { stops++; }
    });
    receiver.signal(1); assert.equal(await receiver.waitIdle(), false);
    assert.equal(stops, 1); assert.equal(acks, failure === 'ack' ? 1 : 0);
    assert.equal(receiver.signal(2), false);
  }
});

test('close invalidates late read without applying or acknowledging', async () => {
  const gate = defer(); let entered = false, applied = 0, acked = 0;
  const receiver = new RegionChangeReceiver({
    async readAuthoritative() { entered = true; await gate.promise; return ['hk']; },
    async apply() { applied++; return 'applied'; }, async acknowledge() { acked++; }, async requestStop() {}
  });
  receiver.signal(1); while (!entered) await tick(); receiver.close(); gate.resolve();
  assert.equal(await receiver.waitIdle(), false); assert.equal(applied, 0); assert.equal(acked, 0);
});
