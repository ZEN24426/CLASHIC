import test from 'node:test';
import assert from 'node:assert/strict';
import { ProfileRegionPolicy } from '../../entry/src/main/ets/runtime/ProfileRegionPolicy.ts';
import { RestrictedStartWorkflow } from '../../entry/src/main/ets/runtime/RestrictedStartWorkflow.ts';
import { RestrictedSessionCoordinator } from '../../entry/src/main/ets/runtime/RestrictedSessionCoordinator.ts';
import { DisabledNodesSync } from '../../entry/src/main/ets/runtime/DisabledNodesSync.ts';
import { VpnSession } from '../../entry/src/main/ets/vpn/VpnSession.ts';

const bytes = s => new TextEncoder().encode(s);
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };
const tick = () => new Promise(r => setImmediate(r));

test('profile snapshot maps startup and subsequent choices without accepting external names', async () => {
  const seen = [];
  const policy = new ProfileRegionPolicy({ async names(b) {
    assert.equal(new TextDecoder().decode(b), 'profile A');
    return ['香港 01', '日本 02', '香港 03'];
  } }, { async replace(names) { seen.push(names); return seen.length === 1 ? 'pending' : 'applied'; } });
  const choice = ['hk'];
  assert.equal(await policy.prepare(bytes('profile A'), choice), true);
  choice.push('jp');
  assert.deepEqual(seen[0], ['香港 01', '香港 03']);
  assert.equal(await policy.setRegions(['jp']), 'applied');
  assert.deepEqual(seen[1], ['日本 02']);
  assert.equal(await policy.setRegions([]), 'applied');
  assert.deepEqual(seen[2], []);
  assert.equal(await policy.setRegions(['not-a-region']), 'unavailable');
  assert.equal(seen.length, 3);
  policy.close();
  assert.equal(await policy.setRegions(['hk']), 'unavailable');
});

test('failure, duplicates and close during asynchronous inspection never publish a region selection', async () => {
  let sent = 0;
  const sink = { async replace() { sent++; return 'pending'; } };
  for (const names of [[], ['香港', '香港'], [''], Array(1001).fill('x')]) {
    const policy = new ProfileRegionPolicy({ async names() { return names; } }, sink);
    assert.equal(await policy.prepare(bytes('a'), ['hk']), false);
  }
  const gate = deferred();
  const policy = new ProfileRegionPolicy({ async names() { await gate.promise; return ['香港']; } }, sink);
  const pending = policy.prepare(bytes('a'), ['hk']);
  assert.equal(await policy.setRegions(['jp']), 'pending');
  policy.close(); gate.resolve();
  assert.equal(await pending, false);
  assert.equal(sent, 0);
});

test('changes during profile inspection and pending commit converge before publication', async () => {
  const inspection = deferred(), first = deferred();
  let entered = false; const sent = [];
  const policy = new ProfileRegionPolicy({ async names() {
    entered = true; await inspection.promise; return ['香港 01', '日本 01'];
  } }, { async replace(names) {
    sent.push(names); if (sent.length === 1) await first.promise; return 'pending';
  } });
  const action = policy.prepare(bytes('profile A'), ['hk']);
  while (!entered) await tick();
  assert.equal(await policy.setRegions(['jp']), 'pending');
  inspection.resolve();
  while (sent.length === 0) await tick();
  assert.deepEqual(sent[0], ['日本 01']);
  assert.equal(await policy.setRegions(['hk']), 'pending');
  first.resolve();
  assert.equal(await action, true);
  assert.deepEqual(sent, [['日本 01'], ['香港 01']]);
});

test('startup uses the same vault bytes and applies its disabled nodes before health and TUN', async () => {
  const calls = []; let copied;
  const vault = { async load() { return bytes('profile A'); } };
  const planner = { async plan(doc) { assert.equal(new TextDecoder().decode(doc), 'profile A'); return { resources: [{ name: bytes('r'), location: bytes('https://test.invalid/r'), behavior: 'domain' }] }; } };
  const fetcher = { async fetchResource() { return bytes('rules'); }, async cancel() {} };
  const native = { async epoch() { return '17'; }, async submit(_e, doc) { calls.push('submit'); assert.equal(new TextDecoder().decode(doc), 'profile A'); return true; }, async cancel() { calls.push('cancel'); } };
  const health = { async check() { calls.push('health'); return true; }, async cancel() { return true; } };
  const system = { async create() { calls.push('create'); return 7; }, async destroy() {} };
  const engine = { async prepare() {}, async attach() {}, requestCancel() {}, async stop() {} };
  const disabled = new DisabledNodesSync({ async replace(epoch, names) { calls.push(`disabled:${epoch}:${names.join(',')}`); return true; } });
  const session = new VpnSession(system, engine);
  const coordinator = new RestrictedSessionCoordinator(new RestrictedStartWorkflow(fetcher, native), native, health, session,
    { bindPublishedEpoch() {} }, { assertPreparationAllowed() {}, assertSessionAllowed() {} }, disabled);
  const policy = new ProfileRegionPolicy({ async names(b) { copied = b; b[0] = 0; return ['香港 01', '日本 01']; } },
    { replace: names => coordinator.setDisabledNodes(names) });
  const deadline = { arm() { return () => {}; } };
  assert.equal(await coordinator.start(vault, planner, deadline, 0, 1000, doc => policy.prepare(doc, ['hk'])), 'active');
  assert.ok(copied.every(v => v === 0));
  assert.ok(calls.indexOf('submit') < calls.indexOf('disabled:17:香港 01'));
  assert.ok(calls.indexOf('disabled:17:香港 01') < calls.indexOf('health'));
  assert.ok(calls.indexOf('health') < calls.indexOf('create'));
  await coordinator.cancel();
});

test('cancel while profile inspection is pending never submits or creates a TUN', async () => {
  const gate = deferred(); let entered = false, submits = 0, creates = 0;
  const native = { async epoch() { return '4'; }, async submit() { submits++; return true; }, async cancel() {} };
  const flow = new RestrictedStartWorkflow({ async cancel() {}, async fetchResource() { return bytes('r'); } }, native);
  const action = flow.startWithReceipt({ async load() { return bytes('profile'); } },
    { async plan() { return { resources: [{ name: bytes('r'), location: bytes('url'), behavior: 'domain' }] }; } },
    { arm() { return () => {}; } }, async () => { entered = true; await gate.promise; return true; });
  while (!entered) await tick();
  flow.cancel(); gate.resolve();
  assert.equal((await action).status, 'cancelled');
  assert.equal(submits, 0); assert.equal(creates, 0);
});
