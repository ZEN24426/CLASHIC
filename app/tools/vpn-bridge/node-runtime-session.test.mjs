import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import * as protocol from '../../entry/src/main/ets/vpn/NodeRuntimeProtocol.ts';

const source = readFileSync(new URL('../../entry/src/main/ets/runtime/NodeRuntimeSession.ets', import.meta.url), 'utf8')
  .replace(/^import [\s\S]*?;\r?$/gm, '')
  .replace('export class', 'class');
const constants = ['NODE_AUTOMATIC', 'NODE_BATCH_PROBE_TIMEOUT_MS', 'NODE_DISABLED', 'NODE_PROBE', 'NODE_PROBE_ALL',
  'NODE_SELECTION_KEY', 'NODE_SELECT', 'NODE_SNAPSHOT',
  'indexNativeNodeRoster', 'parseNativeNodeSnapshot', 'validNodeProfile'];
const load = new Function('util', 'makeSelectorJournal', 'CoreNodeRuntimeNative', ...constants,
  `${stripTypeScriptTypes(source)}\nreturn NodeRuntimeSession;`);

async function startRuntime(initialState, retryState, startupPending) {
  const calls = [];
  let fallback;
  let attached = false;
  let node;
  let active = 'automatic';
  let manual = '';
  const setChosen = (status) => {
    const selectable = status === 'measured';
    node = { name: 'chosen', status, delayMs: selectable ? 78 : 0, selectable };
  };
  const automatic = { name: 'automatic', status: 'measured', delayMs: 26, selectable: true };
  setChosen(initialState);
  const native = {
    call: async (epoch, operation, name, timeout) => {
      calls.push([epoch, operation, name, timeout]);
      if (!attached && operation === protocol.NODE_SNAPSHOT) return undefined;
      if (operation === protocol.NODE_PROBE) {
        if (fallback) await fallback;
        setChosen(retryState);
      } else if (operation === protocol.NODE_SELECT) {
        if (name === 'chosen' && !node.selectable) return undefined;
        active = name;
        manual = name;
      } else if (operation === protocol.NODE_AUTOMATIC) {
        active = 'automatic';
        manual = '';
      }
      const data = new TextEncoder().encode(JSON.stringify({
        effective: active, manual, startupPending, nodes: [automatic, node],
      }));
      return data.buffer;
    },
  };
  const Session = load({ TextDecoder: { create: () => ({ decodeToString: bytes => new TextDecoder().decode(bytes) }) } },
    () => ({ read: async () => ({ entries: [
      { group: protocol.NODE_SELECTION_KEY, selected: 'chosen' },
    ] }) }), native, ...constants.map(name => protocol[name]));
  const runtime = new Session({});
  runtime.capture('a'.repeat(64), ['automatic', 'chosen']);
  await runtime.prepare('9');
  const preparation = calls.splice(0);
  attached = true;
  return {
    calls,
    preparation,
    runtime,
    setChosen,
    setPending: value => { startupPending = value; },
    setFallback: value => { fallback = value; },
    snapshot: () => runtime.run(protocol.NODE_SNAPSHOT, -1),
    operations: () => calls.map(call => call[1]),
  };
}

test('a verified saved node is applied during preparation', async () => {
  const { operations, preparation, snapshot } = await startRuntime('measured', 'measured', true);
  assert.deepEqual(preparation, [['9', protocol.NODE_SELECT, 'chosen', 0]]);
  assert.equal((await snapshot()).manual, 1);
  assert.ok(!operations().includes(protocol.NODE_PROBE));
});

test('pending startup preserves the automatic snapshot and restores as soon as the preferred node is proven', async () => {
  const { operations, setChosen, snapshot } = await startRuntime('untested', 'measured', true);
  assert.equal((await snapshot()).effective, 0);
  assert.equal((await snapshot()).startupPending, true);
  assert.deepEqual(operations(), [protocol.NODE_SNAPSHOT, protocol.NODE_SNAPSHOT]);
  setChosen('measured');
  const current = await snapshot();
  assert.equal(current.effective, 1);
  assert.equal(current.manual, 1);
  assert.equal(current.startupPending, true);
  assert.equal(current.delays[1], 78);
  assert.ok(!operations().includes(protocol.NODE_PROBE));
});

test('fallback waits for startup completion and keeps the route visible before the one-off probe', async () => {
  const { operations, setPending, snapshot } = await startRuntime('untested', 'measured', true);
  assert.equal((await snapshot()).manual, -1);
  assert.equal((await snapshot()).manual, -1);
  assert.ok(!operations().includes(protocol.NODE_PROBE));
  setPending(false);
  assert.equal((await snapshot()).manual, 1);
  await snapshot();
  assert.deepEqual(operations().filter(op => op !== protocol.NODE_SNAPSHOT), [protocol.NODE_PROBE, protocol.NODE_SELECT]);
});

test('reconnect keeps the automatic path for a disabled node or one that fails the protected retry', async () => {
  const disabled = await startRuntime('disabled', 'measured', true);
  assert.equal((await disabled.snapshot()).effective, 0);
  disabled.setPending(false);
  assert.equal((await disabled.snapshot()).delays[1], protocol.NODE_DISABLED);
  assert.ok(!disabled.operations().includes(protocol.NODE_PROBE));
  const failed = await startRuntime('unreachable', 'unreachable');
  assert.equal((await failed.snapshot()).manual, -1);
  assert.ok(!failed.operations().includes(protocol.NODE_PROBE));
  assert.equal((await failed.snapshot()).effective, 0);
  assert.equal((await failed.snapshot()).manual, -1);
  assert.deepEqual(failed.operations().filter(op => op !== protocol.NODE_SNAPSHOT), [protocol.NODE_PROBE]);
});

test('an explicit node or automatic choice supersedes the saved startup preference', async () => {
  for (const [operation, index] of [[protocol.NODE_SELECT, 0], [protocol.NODE_AUTOMATIC, -1]]) {
    const { operations, runtime, setChosen, setPending, snapshot } = await startRuntime('untested', 'measured', true);
    assert.equal((await snapshot()).manual, -1);
    assert.equal((await runtime.run(operation, index)).manual, index);
    setChosen('measured');
    setPending(false);
    assert.equal((await snapshot()).manual, index);
    assert.deepEqual(operations().filter(op => op !== protocol.NODE_SNAPSHOT), [operation]);
  }
});

test('an explicit request during the fallback prevents a later saved-node selection', async () => {
  const { calls, runtime, setFallback, snapshot } = await startRuntime('untested', 'measured', false);
  assert.equal((await snapshot()).effective, 0);
  const gate = Promise.withResolvers();
  setFallback(gate.promise);
  const probing = snapshot();
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(calls.some(([, op]) => op === protocol.NODE_PROBE));
  assert.equal((await runtime.run(protocol.NODE_AUTOMATIC, -1)).manual, -1);
  gate.resolve();
  assert.equal(await probing, undefined);
  assert.ok(!calls.some(([, op]) => op === protocol.NODE_SELECT));
});
