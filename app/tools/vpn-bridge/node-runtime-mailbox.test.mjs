import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SELECT, NODE_SNAPSHOT,
  sameNodeTelemetry } from '../../entry/src/main/ets/vpn/NodeRuntimeProtocol.ts';

const source = readFileSync(new URL('../../entry/src/main/ets/vpn/NodeRuntimeMailbox.ets', import.meta.url), 'utf8')
  .replace(/^import [\s\S]*?;\r?$/gm, '')
  .replace('export class', 'class');
const load = new Function('sameNodeTelemetry', 'Date', 'NODE_PROBE_ALL', 'NODE_REQUEST_WINDOW_MS', 'NODE_SNAPSHOT',
  'readNodeRequest', 'writeNodeStatus', `${stripTypeScriptTypes(source)}\nreturn NodeRuntimeMailbox;`).bind(undefined, sameNodeTelemetry);

test('passive routing updates preserve acknowledgement and ignore superseded sessions', async () => {
  let time = 1000;
  let session = 'session-a';
  let request;
  let effective = 0;
  const profile = 'profile-a';
  const calls = [];
  const writes = [];
  const Mailbox = load({ now: () => time }, NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SNAPSHOT, async () => request,
    async (_context, state) => { writes.push(state); });
  const runtime = {
    profile: () => profile,
    run: async (operation, index) => {
      calls.push([operation, index]);
      if (operation === NODE_SELECT) effective = index;
      return { effective, manual: effective === 0 ? -1 : 1, delays: [75, 86], selectable: '11' };
    },
  };
  const mailbox = new Mailbox({}, () => session, () => runtime);
  await mailbox.poll();
  request = { session, profile, id: 'select-node', operation: NODE_SELECT, index: 1, expires: time + 1000 };
  await mailbox.poll();
  assert.deepEqual(calls, [[NODE_SNAPSHOT, -1], [NODE_SELECT, 1]]);
  assert.equal(writes[1].effective, 1);

  time += 5000;
  await mailbox.poll();
  assert.equal(writes.length, 2);
  effective = -1;
  time += 5000;
  await mailbox.poll();
  assert.deepEqual(writes[2], { ...writes[1], effective: -1 });
  assert.equal(writes[2].request, request.id);
  assert.equal(writes[2].result, 1);

  const run = runtime.run;
  runtime.run = async (...args) => { session = undefined; return run(...args); };
  time += 5000;
  await mailbox.poll();
  assert.equal(writes.length, 3);
});

test('initial telemetry is retried and published before the mailbox waits for a node request', async () => {
  let requests = 0;
  let snapshots = 0;
  let attempts = 0;
  let committed = 0;
  const write = Promise.withResolvers();
  const request = Promise.withResolvers();
  const Mailbox = load({ now: () => 1000 }, NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SNAPSHOT, async () => {
    requests++;
    await request.promise;
    return undefined;
  }, async (_ctx, state) => {
    assert.equal(state.request, '');
    assert.equal(state.result, 0);
    if (++attempts === 1) throw Error('journal busy');
    write.resolve();
  });
  const mailbox = new Mailbox({}, () => 'session', () => ({
    profile: () => 'profile',
    run: async (operation) => {
      assert.equal(operation, NODE_SNAPSHOT);
      snapshots++;
      return { effective: 0, manual: -1, delays: [78], selectable: '1' };
    },
  }), () => committed++);
  const first = mailbox.poll();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(attempts, 1);
  assert.equal(requests, 0);
  assert.equal(committed, 0);
  await first;
  const retry = mailbox.poll();
  await write.promise;
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(committed, 1);
  assert.equal(snapshots, 1);
  assert.equal(requests, 1);
  request.resolve();
  await retry;
});

test('a first status write that completes after stop cannot wake or read the node request mailbox', async () => {
  let session = 'session';
  let wakes = 0;
  let requests = 0;
  const entered = Promise.withResolvers();
  const pending = Promise.withResolvers();
  const Mailbox = load({ now: () => 1000 }, NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SNAPSHOT,
    async () => { requests++; return undefined; }, async (_ctx, state) => {
      assert.equal(state.session, 'session');
      entered.resolve();
      await pending.promise;
    });
  const mailbox = new Mailbox({}, () => session, () => ({
    profile: () => 'profile',
    run: async () => ({ effective: 0, manual: -1, delays: [78], selectable: '1' }),
  }), () => wakes++);
  const first = mailbox.poll();
  await entered.promise;
  session = undefined;
  pending.resolve();
  await first;
  await mailbox.poll();
  assert.equal(wakes, 0);
  assert.equal(requests, 0);
});

test('one batch reports running before probing and replaces the delays without changing the selection', async () => {
  const session = 'session-a';
  const profile = 'profile-a';
  const request = { session, profile, id: 'probe-all', operation: NODE_PROBE_ALL, index: -1, expires: 2000 };
  const writes = [];
  const Mailbox = load({ now: () => 1000 }, NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SNAPSHOT,
    async () => request, async (_ctx, state) => { writes.push(state); });
  const original = { effective: 0, manual: 0, delays: [700, -2], selectable: '10' };
  let batches = 0;
  const mailbox = new Mailbox({}, () => session, () => ({
    profile: () => profile,
    run: async (operation, index) => {
      assert.equal(index, -1);
      if (operation === NODE_SNAPSHOT) return original;
      assert.equal(operation, NODE_PROBE_ALL);
      assert.equal(writes.at(-1).result, 3);
      assert.deepEqual(writes.at(-1).delays, original.delays);
      batches++;
      return { ...original, delays: [140, 98], selectable: '11' };
    },
  }));
  await mailbox.poll();
  await mailbox.poll();
  assert.equal(batches, 1);
  assert.deepEqual(writes.map(value => value.result), [0, 3, 1]);
  assert.deepEqual(writes[2], { ...writes[1], result: 1, delays: [140, 98], selectable: '11' });
});

test('a rejected batch publishes terminal failure and keeps the previous routing snapshot', async () => {
  const request = { session: 'session-a', profile: 'profile-a', id: 'probe-all', operation: NODE_PROBE_ALL, index: -1,
    expires: 2000 };
  const writes = [];
  const Mailbox = load({ now: () => 1000 }, NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SNAPSHOT,
    async () => request, async (_ctx, state) => { writes.push(state); });
  const mailbox = new Mailbox({}, () => request.session, () => ({
    profile: () => request.profile,
    run: async (operation) => {
      if (operation === NODE_PROBE_ALL) throw new Error('unavailable');
      return { effective: 0, manual: 0, delays: [140], selectable: '1' };
    },
  }));
  await mailbox.poll();
  assert.deepEqual(writes.map(value => value.result), [0, 3, 2]);
  assert.deepEqual(writes[2], { ...writes[1], result: 2 });
});

test('a batch that expires while publishing its running status never starts native probes', async () => {
  let time = 1000;
  let batches = 0;
  const request = { session: 'session-a', profile: 'profile-a', id: 'expired-batch', operation: NODE_PROBE_ALL,
    index: -1, expires: 2000 };
  const writes = [];
  const pending = Promise.withResolvers();
  const Mailbox = load({ now: () => time }, NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SNAPSHOT, async () => request,
    async (_ctx, state) => {
      writes.push(state);
      if (state.result === 3) await pending.promise;
    });
  const mailbox = new Mailbox({}, () => request.session, () => ({
    profile: () => request.profile,
    run: async (operation) => {
      if (operation === NODE_PROBE_ALL) batches++;
      return { effective: 0, manual: 0, delays: [140], selectable: '1' };
    },
  }));
  const polling = mailbox.poll();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(writes.map(value => value.result), [0, 3]);
  time = request.expires + 1;
  pending.resolve();
  await polling;
  await mailbox.poll();
  assert.equal(batches, 0);
  assert.deepEqual(writes[2], { ...writes[1], result: 2 });
  assert.equal(writes.length, 3);
});

test('startup polling reports background completion promptly without a selection change', async () => {
  let time = 1000;
  let pending = true;
  let polls = 0;
  const writes = [];
  const Mailbox = load({ now: () => time }, NODE_PROBE_ALL, NODE_REQUEST_WINDOW_MS, NODE_SNAPSHOT,
    async () => undefined, async (_ctx, state) => { writes.push(state); });
  const mailbox = new Mailbox({}, () => 'one', () => ({
    profile: () => 'profile',
    run: async (operation) => {
      assert.equal(operation, NODE_SNAPSHOT);
      polls++;
      return { effective: 0, manual: -1, delays: [98, pending ? -1 : 105], selectable: pending ? '10' : '11',
        startupPending: pending };
    },
  }));
  await mailbox.poll();
  time += 1000;
  await mailbox.poll();
  assert.equal(polls, 2);
  assert.equal(writes.length, 1);
  pending = false;
  time += 1000;
  await mailbox.poll();
  assert.deepEqual(writes[1], { ...writes[0], delays: [98, 105], selectable: '11', startupPending: false });
  time += 1000;
  await mailbox.poll();
  assert.equal(polls, 3);
});
