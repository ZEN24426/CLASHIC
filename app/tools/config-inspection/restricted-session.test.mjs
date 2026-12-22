import { test } from 'node:test';
import assert from 'node:assert/strict';
import { RestrictedStartWorkflow } from '../../entry/src/main/ets/runtime/RestrictedStartWorkflow.ts';
import { RestrictedSessionCoordinator } from '../../entry/src/main/ets/runtime/RestrictedSessionCoordinator.ts';
import { VpnSession } from '../../entry/src/main/ets/vpn/VpnSession.ts';
import { DisabledNodesSync } from '../../entry/src/main/ets/runtime/DisabledNodesSync.ts';
import { disabledNodeNames } from '../../entry/src/main/ets/subscription/RegionGroups.ts';
const encode = s => new TextEncoder().encode(s);
const defer = () => { let resolve; const promise = new Promise(r => {resolve=r}); return {promise,resolve}; };
const tick = () => new Promise(r=>setImmediate(r));
function fixture({allowed=true,sessionAllowed=true,selection}={}) {
  const calls=[]; const bytes=[]; const tracked=s=>{const v=encode(s);bytes.push(v);return v};
  const vault={async load(){calls.push('load');return tracked('synthetic-doc')}};
  const planner={async plan(){calls.push('plan');return {resources:[{name:tracked('synthetic-provider'),location:tracked('https://synthetic.invalid/a'),behavior:'domain'}]}}};
  const fetcher={async fetchResource(){calls.push('fetch');return tracked('synthetic-body')},async fetchGeo(){throw Error()},async cancel(){calls.push('fetch-cancel')}};
  const native={epochValue:'17',async epoch(){calls.push('epoch');return this.epochValue},async submit(){calls.push('submit');return true},async cancel(){calls.push('native-cancel')}};
  const deadline={arm(){return ()=>{}}};
  const health={async check(){calls.push('health');return true},async cancel(){calls.push('health-cancel');return true}};
  const system={async create(){calls.push('tun-create');return 7},async destroy(){calls.push('tun-destroy')}};
  const engine={async prepare(){calls.push('prepare')},async attach(){calls.push('attach')},requestCancel(){calls.push('engine-cancel')},async stop(){calls.push('engine-stop')}};
  const session=new VpnSession(system,engine);
  const readiness={assertPreparationAllowed(){if(!allowed)throw Error('unavailable')},assertSessionAllowed(){if(!sessionAllowed)throw Error('unavailable')}};
  const flow=new RestrictedStartWorkflow(fetcher,native);
  const coordinator=new RestrictedSessionCoordinator(flow,native,health,session,{bindPublishedEpoch(epoch){assert.equal(epoch,"17")}},readiness,selection);
  return {calls,bytes,vault,planner,fetcher,native,deadline,health,system,engine,session,flow,coordinator};
}
const start = x=>x.coordinator.start(x.vault,x.planner,x.deadline,0,1000);
const wiped=x=>x.bytes.forEach(b=>assert.ok(b.every(v=>v===0)));
test('closed readiness makes no calls to storage, health, core or session',async()=>{const x=fixture({allowed:false});assert.equal(await start(x),'unavailable');assert.deepEqual(x.calls,[]);assert.equal(await start(x),'unavailable')});
test('synthetic workflow uses real VpnSession only after bundle and health; stops in order',async()=>{const x=fixture();assert.equal(await start(x),'active');wiped(x);assert.ok(x.calls.indexOf('submit')<x.calls.indexOf('health'));assert.ok(x.calls.indexOf('health')<x.calls.indexOf('prepare'));assert.equal(x.session.state,'active');await x.coordinator.cancel();assert.equal(x.session.state,'idle');assert.ok(x.calls.indexOf('engine-stop')<x.calls.indexOf('tun-destroy'));assert.equal(await start(x),'unavailable')});
test('missing resource and stale epoch never reach health or session',async()=>{const x=fixture();x.fetcher.fetchResource=async()=>{throw Error('fixture private data')};assert.equal(await start(x),'unavailable');assert.ok(!x.calls.includes('submit'));assert.ok(!x.calls.includes('tun-create'));wiped(x);const y=fixture();let n=0;y.native.epoch=async()=>++n===1?'17':'18';assert.equal(await start(y),'uncertain');assert.ok(!y.calls.includes('health'));assert.ok(!y.calls.includes('tun-create'));assert.ok(y.calls.includes('native-cancel'));wiped(y)});
test('session gate blocks published config before TUN',async()=>{const x=fixture({sessionAllowed:false});assert.equal(await start(x),'uncertain');assert.ok(x.calls.includes('health'));assert.ok(x.calls.includes('native-cancel'));assert.ok(!x.calls.includes('tun-create'));wiped(x)});
test('cancel while health is blocked requests cancellation and waits for actual return',async()=>{const x=fixture(),gate=defer();let entered=false,done=false;x.health.check=async()=>{entered=true;await gate.promise;return true};const p=start(x);while(!entered)await tick();let cancelFailed=false;const c=x.coordinator.cancel().then(()=>{done=true},()=>{done=true;cancelFailed=true});await tick();assert.equal(done,false);assert.equal(await start(x),'busy');assert.ok(x.calls.includes('health-cancel'));assert.ok(!x.calls.includes('tun-create'));gate.resolve();assert.equal(await p,'uncertain');await c;assert.equal(done,true);assert.equal(cancelFailed,true);assert.ok(!x.calls.includes('tun-create'));wiped(x)});
test('cancel during session prepare waits for VpnSession cleanup and never creates TUN',async()=>{const x=fixture(),gate=defer();let entered=false;x.engine.prepare=async()=>{entered=true;await gate.promise};const p=start(x);while(!entered)await tick();const c=assert.rejects(x.coordinator.cancel(),/cleanup unverified/);await tick();assert.ok(x.calls.includes('engine-cancel'));gate.resolve();assert.equal(await p,'uncertain');await c;assert.ok(!x.calls.includes('tun-create'));assert.ok(x.calls.includes('engine-stop'));wiped(x)});
test('immediate cancellation prevents work before readiness',async()=>{const x=fixture();const p=start(x);const c=x.coordinator.cancel();assert.equal(await p,'cancelled');await c;assert.deepEqual(x.calls,[])});
test('failed health and failed cancellation never claim active',async()=>{const x=fixture();x.health.check=async()=>false;x.native.cancel=async()=>{x.calls.push('native-cancel');throw Error('synthetic failure')};assert.equal(await start(x),'uncertain');assert.ok(!x.calls.includes('tun-create'));wiped(x)});
test('pending failed engine stop retains TUN and reports cleanup unverified',async()=>{const x=fixture();x.engine.stop=async()=>{x.calls.push('engine-stop');throw Error('synthetic failure')};assert.equal(await start(x),'active');await assert.rejects(x.coordinator.cancel(),/cleanup unverified/);assert.equal(x.session.state,'cleanup-required');assert.ok(!x.calls.includes('tun-destroy'));assert.equal(await start(x),'unavailable')});

test('a failed coordinator stop can retry the same ordered cleanup without overlap', async () => {
 const x = fixture();
 const retry = defer();
 let attempts = 0;
 x.engine.stop = async () => {
  x.calls.push('engine-stop');
  if (++attempts === 1) throw Error('unverified stop');
  await retry.promise;
 };
 assert.equal(await start(x), 'active');
 const initial = x.coordinator.cancel();
 assert.equal(x.coordinator.cancel(), initial);
 await assert.rejects(initial, /cleanup unverified/);
 assert.equal(x.session.state, 'cleanup-required');
 assert.ok(!x.calls.includes('tun-destroy'));
 const second = x.coordinator.cancel();
 assert.equal(x.coordinator.cancel(), second);
 await tick();
 assert.equal(attempts, 2);
 assert.ok(!x.calls.includes('tun-destroy'));
 retry.resolve();
 await second;
 assert.equal(x.session.state, 'idle');
 assert.deepEqual(x.calls.slice(-2), ['engine-stop', 'tun-destroy']);
});

test('workflow receipt reaches restricted packet engine and VpnSession without legacy launch', async () => {
 const { RestrictedBundlePacketEngine } = await import('../../entry/src/main/ets/vpn/RestrictedBundlePacketEngine.ts');
 const x = fixture();
 const calls = [];
 const binding = {
  assertReady() {},
  async lifecycleEpoch() { return '17'; },
  async startRestrictedTun(fd, epoch) { calls.push([fd, epoch]); return 1; },
  async cancelLifecycle() { return '18'; },
  async stopChecked(epoch) { calls.push(['stop', epoch]); return 0; }
 };
 const engine = new RestrictedBundlePacketEngine(binding, 1000);
 const session = new VpnSession({ async create() { return 11; }, async destroy() { calls.push('destroy'); } }, engine);
 const flow = new RestrictedStartWorkflow(x.fetcher, x.native);
 const coordinator = new RestrictedSessionCoordinator(flow, x.native, x.health, session, engine, {
  assertPreparationAllowed() {}, assertSessionAllowed() {}
 });
 assert.equal(await coordinator.start(x.vault, x.planner, x.deadline, 0, 1000), 'active');
 await coordinator.cancel();
 assert.equal(session.state, 'idle');
 assert.deepEqual(calls, [[11, '17'], ['stop', '18'], 'destroy']);
 wiped(x);
});


test('cancel between publication and receipt observation invalidates the publication',async()=>{
 const x=fixture(),gate=defer();let delivered=false;const original=x.flow.startWithReceipt.bind(x.flow);
 x.flow.startWithReceipt=async(...args)=>{const receipt=await original(...args);delivered=true;await gate.promise;return receipt};
 const p=start(x);while(!delivered)await tick();const cancel=assert.rejects(x.coordinator.cancel(),/cleanup unverified/);await tick();assert.ok(!x.calls.includes('health'));gate.resolve();assert.equal(await p,'uncertain');await cancel;assert.ok(x.calls.includes('native-cancel'));assert.ok(!x.calls.includes('tun-create'));wiped(x);
});
test('uncertain native publication without cancellation invalidates lifecycle',async()=>{
 const x=fixture();x.native.submit=async()=>{x.calls.push('submit');throw Error('synthetic private error')};
 assert.equal(await start(x),'uncertain');assert.ok(x.calls.includes('native-cancel'));assert.ok(!x.calls.includes('health'));assert.ok(!x.calls.includes('tun-create'));wiped(x);
});
test('invalid submitted receipt never claims unavailable or reaches health',async()=>{
 const x=fixture();x.flow.startWithReceipt=async()=>({status:'submitted',epoch:'01'});
 assert.equal(await start(x),'uncertain');assert.ok(x.calls.includes('native-cancel'));assert.ok(!x.calls.includes('health'));assert.ok(!x.calls.includes('tun-create'));
});
test('cancellation failure is observable as uncertainty even before publication',async()=>{
 const x=fixture(),gate=defer();let entered=false;x.fetcher.fetchResource=async()=>{entered=true;await gate.promise;return new Uint8Array([1])};x.fetcher.cancel=async()=>{throw Error('private')};
 const p=start(x);while(!entered)await tick();const cancel=assert.rejects(x.coordinator.cancel(),/cleanup unverified/);gate.resolve();assert.equal(await p,'uncertain');await cancel;assert.ok(!x.calls.includes('submit'));assert.ok(!x.calls.includes('tun-create'));wiped(x);
});
test('malformed and out-of-range epochs reject before profile or resource access',async()=>{
 for(const epoch of ['01','18446744073709551616','-1']){
  const x=fixture();x.native.epoch=async()=>epoch;assert.equal(await start(x),'unavailable');
  assert.ok(!x.calls.includes('load'));assert.ok(!x.calls.includes('plan'));assert.ok(!x.calls.includes('fetch'));assert.ok(!x.calls.includes('submit'));assert.ok(!x.calls.includes('tun-create'));
 }
});

test('disabled region nodes apply before health and can update the active epoch',async()=>{
 const order=[]; const selection=new DisabledNodesSync({async replace(epoch,names){order.push([epoch,names]);return true}});
 const x=fixture({selection}); x.health.check=async()=>{order.push('health');return true};
 assert.equal(await x.coordinator.setDisabledNodes(['h']), 'pending');
 assert.equal(await start(x),'active'); assert.deepEqual(order,[['17',['h']],'health']);
 assert.equal(await x.coordinator.setDisabledNodes(['h','t']),'applied');
 assert.deepEqual(order.at(-1),['17',['h','t']]);
});
test('failure to apply disabled nodes blocks health and TUN',async()=>{
 const selection=new DisabledNodesSync({async replace(){return false}}); const x=fixture({selection});
 assert.equal(await x.coordinator.setDisabledNodes(['h']),'pending');
 assert.equal(await start(x),'uncertain'); assert.ok(!x.calls.includes('health')); assert.ok(!x.calls.includes('tun-create')); assert.ok(x.calls.includes('native-cancel'));
});

test('region choices converge before and during a live epoch without stale success',async()=>{
 let active='17';const calls=[]; const selection=new DisabledNodesSync({async replace(epoch,names){calls.push([epoch,names]);return epoch===active}});
 const x=fixture({selection});const nodes=[{id:'h1',name:'香港 01'},{id:'j1',name:'日本 01'},{id:'h2',name:'香港 02'}];
 assert.equal(await x.coordinator.setDisabledNodes(disabledNodeNames(nodes,['hk'])),'pending');
 assert.equal(await start(x),'active');assert.deepEqual(calls[0],['17',['香港 01','香港 02']]);
 assert.equal(await x.coordinator.setDisabledNodes(disabledNodeNames(nodes,['jp'])),'applied');assert.deepEqual(calls[1],['17',['日本 01']]);
 assert.equal(await x.coordinator.setDisabledNodes(disabledNodeNames(nodes,[])),'applied');assert.deepEqual(calls[2],['17',[]]);
 active='18';assert.equal(await x.coordinator.setDisabledNodes(disabledNodeNames(nodes,['hk'])),'unavailable');assert.deepEqual(calls[3],['17',['香港 01','香港 02']]);assert.ok(x.calls.includes('engine-stop'));assert.ok(x.calls.includes('tun-destroy'));
});

