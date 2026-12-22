import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { ProfileRegionPolicy } from '../../entry/src/main/ets/runtime/ProfileRegionPolicy.ts';

const source = readFileSync(new URL('../../entry/src/main/ets/runtime/RestrictedSessionEntrypoint.ets', import.meta.url), 'utf8');
const body = stripTypeScriptTypes(source.slice(source.indexOf('export class RestrictedSessionEntrypoint')), { mode: 'strip' }).replace('export class', 'class');
let starts = [], cancels = 0, fail = false, selections = [], startResult = 'unavailable', inspect = [];
let startGate;
class Vault { constructor(dir) { this.dir = dir; } }
class Planner {}
class Deadline {}
class NodeRuntimeSession {
  captured = [];
  profileKey = '';
  epoch = '';
  closed = false;
  capture(profileKey, names) { this.profileKey = profileKey; this.captured = [...names]; }
  async prepare(epoch) { this.epoch = epoch; }
  close() { this.closed = true; }
}
const factory = () => {
 let stopped = false;
 return {
  async start(...a) {
    starts.push(a);
    if (fail) throw Error('private');
    if (startGate) await startGate;
    if (stopped) return 'cancelled';
    if (startResult === 'active' && !await a[5](new TextEncoder().encode('saved-profile'))) return 'unavailable';
    if (startResult === 'active') await a[6]('3');
    return startResult;
  },
  async cancel() { cancels++; stopped = true; if (fail) throw Error('private'); },
  async setDisabledNodes(names) { if (fail) throw Error('private'); selections.push(names); return selections.length === 1 ? 'pending' : 'applied'; }
 }; };
const configInspection = { async getNodeNames() { return inspect; } };
const makeEntrypoint = new Function('HuksVaultReader', 'CoreResourcePlanner', 'RuntimeDeadline', 'createRestrictedSessionCoordinator',
  'ProfileRegionPolicy', 'configInspection', 'NodeRuntimeSession', 'nodeProfileIdentity', body + ';return RestrictedSessionEntrypoint');
const entrypointUsing = (inspection = configInspection, identity = async () => 'a'.repeat(64)) =>
  makeEntrypoint(Vault, Planner, Deadline, factory, ProfileRegionPolicy, inspection, NodeRuntimeSession, identity);
const Entry = entrypointUsing();
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };

test('entry constructs profile dependencies and returns fixed results', async () => {
  starts = []; cancels = 0; fail = false; startResult = 'unavailable';
  const entry = new Entry({}, 'synthetic-private-dir');
  assert.equal(await entry.start(2, 100, []), 'unavailable');
  assert.equal(starts.length, 1);
  assert.ok(starts[0][0] instanceof Vault);
  assert.ok(starts[0][1] instanceof Planner);
  assert.ok(starts[0][2] instanceof Deadline);
  assert.equal(starts[0][3], 2); assert.equal(starts[0][4], 100); assert.equal(typeof starts[0][5], 'function');
  assert.equal(await entry.cancel(), 'cancelled'); assert.equal(cancels, 1);
  assert.equal(entry.nodeRuntime.closed, true);
  fail = true; assert.equal(await new Entry({}, 'x').start(2, 100, []), 'uncertain');
});

test('entry binds disabled regions to actual saved profile and refuses arbitrary node lists', async () => {
  fail = false; selections = []; startResult = 'active';
  inspect = ['香港 01', '日本 01', '香港 02'];
  const entry = new Entry({}, 'synthetic-dir');
  assert.equal(await entry.setDisabledRegions(['hk']), 'unavailable');
  assert.equal(await entry.start(2, 100, ['hk']), 'active');
  assert.deepEqual(entry.nodeRuntime.captured, inspect);
  assert.equal(entry.nodeRuntime.profileKey, 'a'.repeat(64));
  assert.equal(entry.nodeRuntime.epoch, '3');
  assert.deepEqual(selections[0], ['香港 01', '香港 02']);
  assert.equal(await entry.setDisabledRegions(['jp']), 'applied');
  assert.deepEqual(selections[1], ['日本 01']);
  assert.equal(await entry.setDisabledRegions(['missing']), 'unavailable');
  assert.equal(selections.length, 2);
  assert.equal(entry.setDisabledNodes, undefined);
});

test('roster and optional digest share the exact profile and both settle before binding the region policy', async () => {
  fail = false; selections = []; startResult = 'active';
  const hashing = deferred(), listing = deferred(), releaseHash = deferred();
  let profile, listed;
  const ParallelEntry = entrypointUsing({ async getNodeNames(bytes) { listed = bytes; listing.resolve(); return ['日本 01']; } },
    async bytes => { profile = bytes; hashing.resolve(); await releaseHash.promise; throw new Error('digest unavailable'); });
  const entry = new ParallelEntry({}, 'synthetic-dir');
  const start = entry.start(0, 100, ['jp']);
  await Promise.all([hashing.promise, listing.promise]);
  assert.equal(profile.buffer, listed);
  assert.deepEqual(selections, []);
  assert.equal(entry.nodeRuntime.epoch, '');
  releaseHash.resolve();
  assert.equal(await start, 'active');
  assert.deepEqual(selections, [['日本 01']]);
  assert.equal(entry.nodeRuntime.profileKey, '');
});

test('a rejected roster still joins its in-flight digest without exposing a partial profile', async () => {
  fail = false; selections = []; startResult = 'active';
  const releaseHash = deferred(), listing = deferred();
  let done = false;
  const ParallelEntry = entrypointUsing({ async getNodeNames() { listing.resolve(); throw new Error('invalid roster'); } },
    async () => { await releaseHash.promise; return 'a'.repeat(64); });
  const entry = new ParallelEntry({}, 'synthetic-dir');
  const start = entry.start(0, 100, []).then(result => { done = true; return result; });
  await listing.promise;
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(done, false);
  assert.deepEqual(selections, []);
  releaseHash.resolve();
  assert.equal(await start, 'unavailable');
  assert.deepEqual(entry.nodeRuntime.captured, []);
  assert.equal(entry.nodeRuntime.epoch, '');
});

test('a concurrent or repeated start cannot clear the active profile binding', async () => {
  fail = false; selections = []; startResult = 'active'; inspect = ['香港 01'];
  let release; startGate = new Promise(resolve => { release = resolve; });
  const entry = new Entry({}, 'synthetic-dir');
  const first = entry.start(0, 100, ['hk']);
  assert.equal(await entry.start(0, 100, []), 'busy');
  release(); assert.equal(await first, 'active'); startGate = undefined;
  assert.equal(await entry.start(0, 100, []), 'unavailable');
  assert.equal(await entry.setDisabledRegions([]), 'applied');
  assert.deepEqual(selections, [['香港 01'], []]);
});

test('an invalid update while starting invalidates the session', async () => {
  fail = false; selections = []; cancels = 0; startResult = 'active'; inspect = ['香港 01'];
  let release; startGate = new Promise(resolve => { release = resolve; });
  const entry = new Entry({}, 'synthetic-dir');
  const first = entry.start(0, 100, []);
  assert.equal(await entry.setDisabledRegions(['invalid-region']), 'unavailable');
  assert.equal(cancels, 1);
  release(); assert.equal(await first, 'cancelled'); startGate = undefined;
  assert.equal(selections.length, 0);
});
