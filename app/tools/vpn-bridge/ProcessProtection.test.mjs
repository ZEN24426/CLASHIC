import { strict as assert } from 'node:assert';
import { test } from 'node:test';
import { ProcessProtection } from '../../entry/src/main/ets/vpn/ProcessProtection.ts';

function deferred() {
  let resolve;
  const promise = new Promise((ok) => { resolve = ok; });
  return { promise, resolve };
}

test('core start and load gates are open after device evidence and still track protection state', async () => {
  const gate = new ProcessProtection();
  const protection = deferred();
  assert.doesNotThrow(() => gate.assertCoreStartAllowed());
  assert.doesNotThrow(() => gate.assertCoreLoadAllowed());
  const start = gate.establish(() => protection.promise);
  assert.equal(gate.state, 'pending');
  protection.resolve();
  await start;
  assert.equal(gate.state, 'requested');
  assert.doesNotThrow(() => gate.assertCoreStartAllowed());
  assert.doesNotThrow(() => gate.assertCoreLoadAllowed());
  gate.close();
  assert.doesNotThrow(() => gate.assertCoreStartAllowed());
});

test('failure blocks use and cannot be retried by the same gate', async () => {
  const gate = new ProcessProtection();
  await assert.rejects(gate.establish(() => Promise.reject(new Error('system error'))), /failed/);
  assert.equal(gate.state, 'failed');
  assert.doesNotThrow(() => gate.assertCoreStartAllowed());
  await assert.rejects(gate.establish(() => Promise.resolve()), /not idle/);
});

test('concurrent protection is refused and closing during the call invalidates it', async () => {
  const gate = new ProcessProtection();
  const protection = deferred();
  const start = gate.establish(() => protection.promise);
  await assert.rejects(gate.establish(() => Promise.resolve()), /not idle/);
  gate.close();
  protection.resolve();
  await assert.rejects(start, /invalidated/);
  assert.equal(gate.state, 'closed');
  assert.doesNotThrow(() => gate.assertCoreStartAllowed());
});

test('a synchronous exception from the system adapter also fails closed', async () => {
  const gate = new ProcessProtection();
  await assert.rejects(gate.establish(() => { throw new Error('unavailable'); }), /failed/);
  assert.equal(gate.state, 'failed');
});
