import { test } from 'node:test';
import assert from 'node:assert/strict';
import { VaultRecoveryWorkflow } from '../../entry/src/main/ets/vault/VaultRecoveryWorkflow.ts';

test('recovery assessment is made only under the lock and releases it', async () => {
  const flow = new VaultRecoveryWorkflow(); let held = false, calls = 0;
  const lock = { async acquire() { held=true; return true; }, async release() { held=false; return true; } };
  const vault = { async inspectRecovery() { assert.equal(held,true); calls++; return {status:'candidates', candidates:2}; } };
  assert.deepEqual(await flow.inspect(lock,vault), {status:'candidates', candidates:2});
  assert.equal(held,false); assert.equal(calls,1);
});
test('failed acquire, assessment or release yields no verified result', async () => {
  const flow = new VaultRecoveryWorkflow(); let calls = 0;
  const vault = { async inspectRecovery() { calls++; return {status:'ready',candidates:0}; } };
  assert.deepEqual(await flow.inspect({async acquire(){return false}, async release(){throw Error()}},vault), {status:'unavailable',candidates:0});
  assert.equal(calls,0);
  assert.deepEqual(await flow.inspect({async acquire(){return true}, async release(){return false}},vault), {status:'unavailable',candidates:0});
  assert.deepEqual(await flow.inspect({async acquire(){return true}, async release(){return true}}, {async inspectRecovery(){throw Error()}}), {status:'unavailable',candidates:0});
});
