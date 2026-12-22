import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { stripTypeScriptTypes } from 'node:module';
import { LocalGeoResource } from '../../entry/src/main/ets/runtime/LocalGeoResource.ts';
import { SessionLocalGeo } from '../../entry/src/main/ets/runtime/SessionLocalGeo.ts';
import { decodePlanWithoutGeo } from '../../entry/src/main/ets/runtime/ResourcePlanBinary.ts';
import { RestrictedStartWorkflow } from '../../entry/src/main/ets/runtime/RestrictedStartWorkflow.ts';

const source = readFileSync(new URL('../../entry/src/main/ets/runtime/RestrictedStartAdapters.ets', import.meta.url), 'utf8')
  .replace(/^import .*;\s*$/gm, '').replaceAll('export class ', 'class ');
const code = stripTypeScriptTypes(source, { mode: 'strip' });
const enc = text => new TextEncoder().encode(text);
const digest = data => new Uint8Array(createHash('sha256').update(data).digest());
const nativePlan = needsGeo => {
  const name=enc('fixture'), url=enc('https://fixture.invalid/rules');
  return new Uint8Array([72,82,80,1,needsGeo ? 1 : 0,1,1,0,name.length,0,url.length,...name,...url]);
};
const tick = () => new Promise(resolve => setImmediate(resolve));
function adapters(coreInfo) {
  return new Function('coreInfo', 'decodePlanWithoutGeo', 'SessionLocalGeo', `${code}; return { CoreResourcePlanner, CoreProtectedRuleFetcher };`)(coreInfo,decodePlanWithoutGeo,SessionLocalGeo);
}

test('default planner remains closed for GEO and injected local source reaches real workflow', async () => {
  const geo=enc('synthetic geo'), pin=digest(geo), returned=[]; let submitted=false;
  const core={async planRuleResourcesAsync(){ return nativePlan(true).buffer; },async fetchProtectedRuleAsync(){ const x=enc('synthetic payload'); returned.push(x); return x.buffer; },async cancelProtectedRuleFetchAsync(){ return 1; }};
  const {CoreResourcePlanner,CoreProtectedRuleFetcher}=adapters(core);
  await assert.rejects(new CoreResourcePlanner(false).plan(enc('doc'),'17'));
  const local=new SessionLocalGeo(new LocalGeoResource(geo.length,pin),{async read(){ const x=geo.slice(); returned.push(x); return x; }},{async sha256(data){ return digest(data); }});
  const planner=new CoreResourcePlanner(true,local), fetcher=new CoreProtectedRuleFetcher(local);
  const flow=new RestrictedStartWorkflow(fetcher,{async epoch(){return '17';},async cancel(){},async submit(_e,doc,entries,data,expected){
    submitted=true; assert.deepEqual(data,geo); assert.deepEqual(expected,pin); returned.push(doc,entries[0].name,entries[0].data,data,expected); return true;
  }});
  assert.equal(await flow.start({async load(){return enc('synthetic profile');}},planner,{arm(){return ()=>{};}}),'submitted');
  assert.equal(submitted,true);
  for(const data of returned) assert.ok(data.every(x=>x===0));
});

test('cancellation immediately freezes GEO and waits for a late reader before completing', async () => {
  const geo=enc('synthetic geo'); let release, entered=false, source;
  const local=new SessionLocalGeo(new LocalGeoResource(geo.length,digest(geo)),{async read(){entered=true; await new Promise(r=>{release=r;}); source=geo.slice(); return source;}},{async sha256(data){return digest(data);}});
  const request=local.plan(nativePlan(true)).geo;
  const task=local.fetch(request); while(!entered) await tick();
  let stopped=false; const stopping=local.cancel().then(()=>{stopped=true;});
  const latePlan=nativePlan(false); assert.throws(()=>local.plan(latePlan)); assert.ok(latePlan.every(x=>x===0));
  await assert.rejects(local.fetch(request));
  await tick(); assert.equal(stopped,false);
  release(); await assert.rejects(task); await stopping;
  assert.ok(source.every(x=>x===0));
});

test('fetcher cancellation invokes native stop and joins in-flight local read', async () => {
  const geo=enc('synthetic geo'); let release, entered=false, nativeStops=0;
  const local=new SessionLocalGeo(new LocalGeoResource(geo.length,digest(geo)),{async read(){entered=true; await new Promise(r=>{release=r;}); return geo.slice();}},{async sha256(data){return digest(data);}});
  const {CoreProtectedRuleFetcher}=adapters({async cancelProtectedRuleFetchAsync(){nativeStops++;return 1;}});
  const fetcher=new CoreProtectedRuleFetcher(local); const req=local.plan(nativePlan(true)).geo;
  const pending=fetcher.fetchGeo(req,'9'); while(!entered) await tick();
  let done=false; const stopped=fetcher.cancel('9').then(()=>{done=true;});
  await assert.rejects(fetcher.fetchGeo(req,'9'));
  await tick(); assert.equal(nativeStops,1); assert.equal(done,false);
  release(); await assert.rejects(pending); await stopped;
});

test('native cancellation exception still closes and joins local GEO', async () => {
  const geo=enc('synthetic geo'); let release, entered=false;
  const local=new SessionLocalGeo(new LocalGeoResource(geo.length,digest(geo)),{async read(){entered=true; await new Promise(r=>{release=r;}); return geo.slice();}},{async sha256(data){return digest(data);}});
  const {CoreProtectedRuleFetcher}=adapters({cancelProtectedRuleFetchAsync(){throw new Error('synthetic');}});
  const fetcher=new CoreProtectedRuleFetcher(local); const req=local.plan(nativePlan(true)).geo;
  const pending=fetcher.fetchGeo(req,'9'); while(!entered) await tick();
  let done=false; const stopped=fetcher.cancel('9').catch(()=>{done=true;});
  await tick(); assert.equal(done,false); await assert.rejects(local.fetch(req));
  release(); await assert.rejects(pending); await stopped; assert.equal(done,true);
});

test('transient native transport classes retry within the bounded attempt count', async () => {
  for (const code of [182,216,217,218,222]) {
    let calls=0; const steps=[]; const payload=enc('synthetic payload');
    const {CoreProtectedRuleFetcher}=adapters({async fetchProtectedRuleAsync(){
      calls++; if(calls<3) throw Error(`native fixed failure ${code}`); return payload.buffer;
    }});
    const fetcher=new CoreProtectedRuleFetcher(undefined,step=>steps.push(step));
    const req={behavior:'domain',location:enc('https://fixture.invalid/rules')};
    const result=await fetcher.fetchResource(req,'9');
    assert.equal(calls,3); assert.deepEqual([...result], [...payload]);
    assert.deepEqual(steps,[203,code,203,code,203,206]);
    result.fill(0); payload.fill(0);
  }
});

test('non-transient native rejection is not retried', async () => {
  for (const code of [183,204]) {
    let calls=0;
    const {CoreProtectedRuleFetcher}=adapters({async fetchProtectedRuleAsync(){calls++;throw Error(`native fixed failure ${code}`);}});
    const fetcher=new CoreProtectedRuleFetcher();
    const req={behavior:'domain',location:enc('https://fixture.invalid/rules')};
    await assert.rejects(fetcher.fetchResource(req,'9'));
    assert.equal(calls,1);
  }
});

test('fixed HTTP server failures retry without retrying terminal status classes', async () => {
  let calls=0; const steps=[]; const payload=enc('synthetic payload');
  const {CoreProtectedRuleFetcher}=adapters({async fetchProtectedRuleAsync(){
    calls++; if(calls<3) throw Error('native fixed failure 222'); return payload.buffer;
  }});
  const fetcher=new CoreProtectedRuleFetcher(undefined,step=>steps.push(step));
  const req={behavior:'domain',location:enc('https://fixture.invalid/rules')};
  const result=await fetcher.fetchResource(req,'9');
  assert.equal(calls,3); assert.deepEqual(steps,[203,222,203,222,203,206]);
  result.fill(0); payload.fill(0);
});

test('cancellation rejects new rule requests and wipes a late native result', async () => {
  let release, entered=false; const returned=enc('private fixture'); let calls=0;
  const {CoreProtectedRuleFetcher}=adapters({async fetchProtectedRuleAsync(){calls++;entered=true;await new Promise(r=>{release=r;});return returned.buffer;},async cancelProtectedRuleFetchAsync(){return 1;}});
  const fetcher=new CoreProtectedRuleFetcher(); const req={behavior:'domain',location:enc('https://fixture.invalid/rules')};
  const pending=fetcher.fetchResource(req,'9'); while(!entered) await tick();
  const stop=fetcher.cancel('9'); await assert.rejects(fetcher.fetchResource(req,'9'));
  await stop; assert.equal(calls,1); release(); await assert.rejects(pending);
  assert.ok(returned.every(x=>x===0));
});
