import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
const source = readFileSync(new URL('../../entry/src/main/ets/runtime/CoreHealthNative.ets', import.meta.url), 'utf8');
const body = stripTypeScriptTypes(source.slice(source.indexOf('export class CoreHealthNative')), {mode:'strip'}).replace('export class', 'class');
let calls = [];
let result = 1;
let rejection = '';
const core = {
  async checkHealthAtEpochAsync(...args) { calls.push(['check', ...args]); if (rejection) throw Error(rejection); return result; },
  async cancelHealthAtEpochAsync(...args) { calls.push(['cancel', ...args]); return result; }
};
const Health = new Function('coreInfo', body + ';return CoreHealthNative;')(core);
const api = new Health();
assert.equal(await api.check('17', 0, 1), true);
assert.deepEqual(calls.pop(), ['check', '17', 0, 1]);
assert.equal(await api.check('17', 255, 60000), true);
assert.deepEqual(calls.pop(), ['check', '17', 255, 60000]);
result = 0;
assert.equal(await api.cancel('17'), false);
assert.deepEqual(calls.pop(), ['cancel', '17']);
for (const epoch of ['', '01', '-1', '1x', '1'.repeat(21)]) {
  await assert.rejects(api.check(epoch, 0, 1), /health unavailable/);
  await assert.rejects(api.cancel(epoch), /health unavailable/);
}
for (const index of [-1, 256, 1.5, NaN, Infinity]) await assert.rejects(api.check('17', index, 1), /health unavailable/);
for (const timeout of [0, 60001, 1.5, NaN, Infinity]) await assert.rejects(api.check('17', 0, timeout), /health unavailable/);
assert.deepEqual(calls, []);
const steps=[]; const diagnosed=new Health(step=>steps.push(step));
result=0; assert.equal(await diagnosed.check('17',0,1),false);
result=19; assert.equal(await diagnosed.check('17',0,1),false);
result=21; assert.equal(await diagnosed.check('17',0,1),false);
for (const native of [22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38]) { result=native; assert.equal(await diagnosed.check('17',0,1),false); }
result=39; assert.equal(await diagnosed.check('17',0,1),false);
result=1; assert.equal(await diagnosed.check('17',0,1),true);
assert.deepEqual(steps,[250,269,271,272,273,274,275,276,277,278,279,280,281,282,283,284,285,286,287,288,250]);
steps.length=0;
for (const [message,code] of [['invalid health arguments',240],['health unavailable',241],['synthetic detail',242]]) {
  rejection=message; assert.equal(await diagnosed.check('17',0,1),false);
  assert.equal(steps.pop(),code);
}
console.log('health wrapper boundary tests passed');
