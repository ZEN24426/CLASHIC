import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';
import { RestrictedStartWorkflow } from '../../entry/src/main/ets/runtime/RestrictedStartWorkflow.ts';
import { VaultTransaction } from '../../entry/src/main/ets/vault/VaultTransaction.ts';
import { decodeResourcePlan, decodePlanWithoutGeo } from '../../entry/src/main/ets/runtime/ResourcePlanBinary.ts';

const enc = s => new TextEncoder().encode(s);
const defer = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return {promise,resolve}; };
const tick = () => new Promise(r => setImmediate(r));
class Files { records=new Map(); async read(n){return this.records.has(n)?this.records.get(n).slice():null;} async replace(n,b){this.records.set(n,b.slice());} }
class Cipher {
  key=randomBytes(32); async hasKey(){return true;} async createKey(){throw Error('must not replace');}
  async seal(kind,b){const iv=randomBytes(12),c=createCipheriv('aes-256-gcm',this.key,iv);c.setAAD(Buffer.from(kind));return new Uint8Array(Buffer.concat([iv,c.update(b),c.final(),c.getAuthTag()]));}
  async open(kind,b){const x=Buffer.from(b),c=createDecipheriv('aes-256-gcm',this.key,x.subarray(0,12));c.setAAD(Buffer.from(kind));c.setAuthTag(x.subarray(-16));return new Uint8Array(Buffer.concat([c.update(x.subarray(12,-16)),c.final()]));}
}
async function setup(options={}) {
  const tracked=[], files=new Files(), vault=new VaultTransaction(files,new Cipher());
  assert.equal((await vault.save(enc('synthetic-private-config'))).status,'saved');
  for (const v of files.records.values()) assert.equal(Buffer.from(v).includes('synthetic-private-config'),false);
  const keep = b => { tracked.push(b); return b; };
  const reader={async load(){const v=await vault.load();if(v.status!=='ready')throw Error('missing');return keep(v.data);}};
  const planner={async plan(){return {resources:[{name:keep(enc('one')),location:keep(enc('https://one.invalid/rules')),behavior:'domain'},{name:keep(enc('two')),location:keep(enc('https://two.invalid/rules')),behavior:'ipcidr'}],...(options.geo?{geo:{location:keep(enc('https://geo.invalid/data')),digest:keep(new Uint8Array(32).fill(8)),expectedSize:4}}:{})};}};
  const fetcher={calls:0,cancels:0,epochs:[],cancelEpoch:undefined,async fetchResource(_request,epoch){this.calls++;this.epochs.push(epoch);return keep(enc('payload: [fixture.test]'));},async fetchGeo(_request,epoch){this.epochs.push(epoch);return keep(new Uint8Array([1,2,3,4]));},async cancel(epoch){this.cancels++;this.cancelEpoch=epoch;}};
  const native={calls:0,cancels:0,async epoch(){return '17';},async cancel(){this.cancels++;},async submit(epoch,doc,resources,geo,digest){this.calls++;assert.equal(epoch,'17');assert.equal(new TextDecoder().decode(doc),'synthetic-private-config');assert.equal(resources.length,2);if(options.geo){assert.equal(geo.length,4);assert.equal(digest.length,32);}return true;}};
  const deadline={fire:()=>{},arm(fn,ms){assert.equal(ms,120000);this.fire=fn;return ()=>{};}};
  return {tracked,files,reader,planner,fetcher,native,deadline};
}
function wiped(items){for(const b of items)assert.ok(b.every(v=>v===0));}

function binaryPlan(flags=0){
  const out=[72,82,80,1,flags,2];
  for(const [kind,name,url] of [[1,'one','https://one.invalid/rules'],[2,'two','https://two.invalid/rules']]){
    const n=enc(name),u=enc(url);out.push(kind,n.length>>8,n.length&255,u.length>>8,u.length&255,...n,...u);
  }
  return new Uint8Array(out);
}
test('bounded binary native plan transfers owned entries and wipes the source',async()=>{
  const input=binaryPlan(),decoded=decodeResourcePlan(input);assert.equal(decoded.needsGeo,false);assert.equal(decoded.resources[1].behavior,'ipcidr');assert.ok(input.every(v=>v===0));
  for(const e of decoded.resources){e.name.fill(0);e.location.fill(0);}
  for(const bad of [new Uint8Array([1]),binaryPlan().slice(0,-1),new Uint8Array([...binaryPlan(),1])]) { assert.throws(()=>decodeResourcePlan(bad));assert.ok(bad.every(v=>v===0)); }
  const geoPlan=binaryPlan(1);assert.throws(()=>decodePlanWithoutGeo(geoPlan));assert.ok(geoPlan.every(v=>v===0));
  const x=await setup(), flow=new RestrictedStartWorkflow(x.fetcher,x.native);
  x.planner.plan=async()=>{const raw=binaryPlan();x.tracked.push(raw);const plan=decodeResourcePlan(raw);for(const e of plan.resources)x.tracked.push(e.name,e.location);return {resources:plan.resources};};
  assert.equal(await flow.start(x.reader,x.planner,x.deadline),'submitted');wiped(x.tracked);
});

test('decrypts synthetic profile and submits only after all injected HTTPS resources arrive',async()=>{
  const x=await setup({geo:true}), flow=new RestrictedStartWorkflow(x.fetcher,x.native);
  assert.equal(await flow.start(x.reader,x.planner,x.deadline),'submitted');
  assert.equal(x.fetcher.calls,2);assert.deepEqual(x.fetcher.epochs,['17','17','17']);assert.equal(x.native.calls,1);wiped(x.tracked);
  for(const v of x.files.records.values())assert.equal(Buffer.from(v).includes('synthetic-private-config'),false);
});

test('GEO overlaps protected providers while provider admission remains serial and publication joins both', async () => {
  const x = await setup({ geo: true }), traces = [];
  const flow = new RestrictedStartWorkflow(x.fetcher, x.native, step => {
    traces.push(step);
    if (step === 450) throw Error('trace unavailable');
  });
  const geoEntered = defer(), firstEntered = defer(), geoGate = defer(), providerGate = defer();
  const fetchGeo = x.fetcher.fetchGeo, fetchResource = x.fetcher.fetchResource;
  let providers = 0, settled = false;
  x.fetcher.fetchGeo = async function(...args) {
    geoEntered.resolve();
    await geoGate.promise;
    return fetchGeo.apply(this, args);
  };
  x.fetcher.fetchResource = async function(...args) {
    if (++providers === 1) { firstEntered.resolve(); await providerGate.promise; }
    return fetchResource.apply(this, args);
  };
  const start = flow.start(x.reader, x.planner, x.deadline).then(result => { settled = true; return result; });
  await Promise.all([geoEntered.promise, firstEntered.promise]);
  assert.equal(providers, 1);
  geoGate.resolve();
  await tick();
  assert.equal(providers, 1);
  assert.deepEqual(traces, [10, 11, 13, 15, 14, 400, 450]);
  assert.equal(settled, false);
  assert.equal(x.native.calls, 0);
  providerGate.resolve();
  assert.equal(await start, 'submitted');
  assert.equal(providers, 2);
  assert.equal(x.native.calls, 1);
  wiped(x.tracked);
});

test('a failed provider joins and clears a late GEO body before releasing the workflow', async () => {
  const x = await setup({ geo: true }), flow = new RestrictedStartWorkflow(x.fetcher, x.native);
  const geoEntered = defer(), geoGate = defer();
  const fetchGeo = x.fetcher.fetchGeo;
  x.fetcher.fetchGeo = async function(...args) {
    geoEntered.resolve();
    await geoGate.promise;
    return fetchGeo.apply(this, args);
  };
  x.fetcher.fetchResource = async () => { throw Error('provider failed'); };
  let settled = false;
  const start = flow.start(x.reader, x.planner, x.deadline).then(result => { settled = true; return result; });
  await geoEntered.promise;
  await tick();
  assert.equal(settled, false);
  assert.equal(await flow.start(x.reader, x.planner, x.deadline), 'busy');
  geoGate.resolve();
  assert.equal(await start, 'unavailable');
  assert.equal(x.native.calls, 0);
  wiped(x.tracked);
});

test('a failed GEO task stops further provider admission without losing the active provider body', async () => {
  const x = await setup({ geo: true }), flow = new RestrictedStartWorkflow(x.fetcher, x.native);
  const entered = defer(), providerGate = defer(), geoGate = defer();
  const fetchResource = x.fetcher.fetchResource;
  x.fetcher.fetchGeo = async () => { await geoGate.promise; throw Error('GEO failed'); };
  x.fetcher.fetchResource = async function(...args) {
    entered.resolve();
    await providerGate.promise;
    return fetchResource.apply(this, args);
  };
  const start = flow.start(x.reader, x.planner, x.deadline);
  await entered.promise;
  geoGate.resolve();
  await tick();
  providerGate.resolve();
  assert.equal(await start, 'unavailable');
  assert.equal(x.fetcher.calls, 1);
  assert.equal(x.native.calls, 0);
  wiped(x.tracked);
});

test('timeout with GEO and a provider in flight cancels both and joins both buffers', async () => {
  const x = await setup({ geo: true }), flow = new RestrictedStartWorkflow(x.fetcher, x.native);
  const geoGate = defer(), providerGate = defer(), geoEntered = defer(), providerEntered = defer();
  const fetchGeo = x.fetcher.fetchGeo, fetchResource = x.fetcher.fetchResource;
  x.fetcher.fetchGeo = async function(...args) {
    geoEntered.resolve();
    await geoGate.promise;
    return fetchGeo.apply(this, args);
  };
  x.fetcher.fetchResource = async function(...args) {
    providerEntered.resolve();
    await providerGate.promise;
    return fetchResource.apply(this, args);
  };
  let settled = false;
  const start = flow.start(x.reader, x.planner, x.deadline).then(result => { settled = true; return result; });
  await Promise.all([geoEntered.promise, providerEntered.promise]);
  x.deadline.fire();
  providerGate.resolve();
  await tick();
  assert.equal(settled, false);
  assert.equal(x.fetcher.cancels, 1);
  assert.equal(x.native.cancels, 1);
  geoGate.resolve();
  assert.equal(await start, 'cancelled');
  assert.equal(x.native.calls, 0);
  wiped(x.tracked);
});

test('GEO never starts for a malformed plan and an aliased GEO body never publishes', async () => {
  const malformed = await setup({ geo: true });
  const plan = malformed.planner.plan;
  malformed.planner.plan = async () => {
    const value = await plan();
    value.resources[1].name.set(value.resources[0].name);
    return value;
  };
  assert.equal(await new RestrictedStartWorkflow(malformed.fetcher, malformed.native)
    .start(malformed.reader, malformed.planner, malformed.deadline), 'unavailable');
  assert.deepEqual(malformed.fetcher.epochs, []);
  wiped(malformed.tracked);

  const aliased = await setup({ geo: true });
  const shared = Uint8Array.of(1, 2, 3, 4);
  aliased.tracked.push(shared);
  aliased.fetcher.fetchGeo = async () => shared;
  const fetchResource = aliased.fetcher.fetchResource;
  aliased.fetcher.fetchResource = async function(request, epoch) {
    return new TextDecoder().decode(request.name) === 'one' ? shared : fetchResource.call(this, request, epoch);
  };
  assert.equal(await new RestrictedStartWorkflow(aliased.fetcher, aliased.native)
    .start(aliased.reader, aliased.planner, aliased.deadline), 'unavailable');
  assert.equal(aliased.native.calls, 0);
  wiped(aliased.tracked);
});

test('a failed or incomplete resource never reaches the N-API mock',async()=>{
  for(const fail of ['second','duplicate','oversize','geo']){
    const x=await setup({geo:fail==='geo'}), flow=new RestrictedStartWorkflow(x.fetcher,x.native);
    if(fail==='second'){const old=x.fetcher.fetchResource;x.fetcher.fetchResource=async function(r){if(this.calls===1)throw Error('private');return old.call(this,r);};}
    if(fail==='duplicate'){const old=x.planner.plan;x.planner.plan=async()=>{const p=await old();p.resources[1].name.set(p.resources[0].name);return p;};}
    if(fail==='oversize') x.fetcher.fetchResource=async()=>{const b=new Uint8Array(4*1024*1024+1).fill(7);x.tracked.push(b);return b;};
    if(fail==='geo') x.fetcher.fetchGeo=async()=>{const b=new Uint8Array(3).fill(7);x.tracked.push(b);return b;};
    assert.equal(await flow.start(x.reader,x.planner,x.deadline),'unavailable');assert.equal(x.native.calls,0);wiped(x.tracked);
  }
});

test('timeout waits for a late resource, wipes it and prevents submission',async()=>{
  const x=await setup(), flow=new RestrictedStartWorkflow(x.fetcher,x.native), gate=defer();let entered=false,done=false;
  x.fetcher.fetchResource=async()=>{entered=true;await gate.promise;const b=enc('late-private');x.tracked.push(b);return b;};
  const action=flow.start(x.reader,x.planner,x.deadline).then(r=>{done=true;return r;});
  while(!entered)await tick();x.deadline.fire();await tick();assert.equal(done,false);assert.equal(await flow.start(x.reader,x.planner,x.deadline),'busy');
  gate.resolve();assert.equal(await action,'cancelled');assert.equal(x.native.calls,0);assert.equal(x.fetcher.cancels,1);assert.equal(x.fetcher.cancelEpoch,'17');assert.equal(x.native.cancels,1);wiped(x.tracked);
});

test('cancellation during native submission remains uncertain until cancellation completes',async()=>{
  const x=await setup(), flow=new RestrictedStartWorkflow(x.fetcher,x.native), submit=defer(), cancel=defer();let entered=false,done=false;
  x.native.submit=async()=>{entered=true;await submit.promise;return true;};x.native.cancel=async()=>{x.native.cancels++;await cancel.promise;};
  const action=flow.start(x.reader,x.planner,x.deadline).then(r=>{done=true;return r;});while(!entered)await tick();flow.cancel();submit.resolve();await tick();assert.equal(done,false);cancel.resolve();
  assert.equal(await action,'uncertain');assert.equal(x.native.cancels,1);wiped(x.tracked);
});

test('a failing native mock and cancelling while acquiring the epoch never claim submission',async()=>{
  const x=await setup(), flow=new RestrictedStartWorkflow(x.fetcher,x.native);x.native.submit=async()=>false;
  assert.equal(await flow.start(x.reader,x.planner,x.deadline),'unavailable');wiped(x.tracked);
  const y=await setup(), gate=defer(), next=new RestrictedStartWorkflow(y.fetcher,y.native);let entered=false;
  y.native.epoch=async()=>{entered=true;await gate.promise;return '17';};const action=next.start(y.reader,y.planner,y.deadline);while(!entered)await tick();next.cancel();gate.resolve();
  assert.equal(await action,'cancelled');assert.equal(y.native.calls,0);assert.equal(y.native.cancels,1);wiped(y.tracked);
});
