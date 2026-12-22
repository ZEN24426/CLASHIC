import { test } from 'node:test';
import assert from 'node:assert/strict';
import { RestrictedBundlePacketEngine } from '../../entry/src/main/ets/vpn/RestrictedBundlePacketEngine.ts';
import { VpnSession } from '../../entry/src/main/ets/vpn/VpnSession.ts';
const defer=()=>{let resolve;const promise=new Promise(r=>resolve=r);return {promise,resolve}};
const tick=()=>new Promise(r=>setImmediate(r));
function fixture(){
 const calls=[];const bindings={epoch:'17',async lifecycleEpoch(){calls.push('epoch');return this.epoch},assertReady(){calls.push('ready')},async startRestrictedTun(fd,epoch){calls.push(['restricted-tun',fd,epoch]);return this.epoch===epoch?1:0},async cancelLifecycle(){calls.push('cancel');this.epoch='18';return '18'},async stopChecked(){calls.push('stop');return 0}};
 const engine=new RestrictedBundlePacketEngine(bindings,1000);
 const system={async create(){calls.push('create');return 9},async destroy(){calls.push('destroy')}};
 return {calls,bindings,engine,system,session:new VpnSession(system,engine)};
}
test('bundle receipt flows to restricted attach without legacy launch and stops in order', async () => {
 const x = fixture();
 x.engine.bindPublishedEpoch('17');
 await x.session.start();
 assert.deepEqual(x.calls, ['ready', 'epoch', 'create', ['restricted-tun', 9, '17']]);
 assert.equal(x.session.state, 'active');
 await x.session.stop();
 assert.equal(x.session.state, 'idle');
 assert.deepEqual(x.calls.slice(-3), ['cancel', 'stop', 'destroy']);
});
test('missing or old epoch rejects before TUN creation',async()=>{const x=fixture();await assert.rejects(x.session.start());assert.ok(!x.calls.includes('create'));const y=fixture();y.engine.bindPublishedEpoch('17');y.bindings.epoch='18';await assert.rejects(y.session.start());assert.ok(!y.calls.includes('create'));assert.ok(!y.calls.some(Array.isArray))});
test('atomic restricted attach rejects a changed epoch and retains TUN on unverified stop', async () => {
 const x = fixture();
 x.engine.bindPublishedEpoch('17');
 x.system.create = async () => { x.calls.push('create'); x.bindings.epoch = '18'; return 9; };
 x.bindings.stopChecked = async () => { x.calls.push('stop'); return 2; };
 await assert.rejects(x.session.start(), /cleanup is required/);
 assert.ok(x.calls.some(v => Array.isArray(v) && v[2] === '17'));
 assert.equal(x.session.state, 'cleanup-required');
 assert.ok(!x.calls.includes('destroy'));
});
test('cancel during pending epoch lookup prevents TUN and never reuses receipt', async () => {
 const x = fixture(), gate = defer();
 let entered = false;
 x.bindings.lifecycleEpoch = async () => { entered = true; await gate.promise; return '17'; };
 x.engine.bindPublishedEpoch('17');
 const start = x.session.start();
 while (!entered) await tick();
 const stop = x.session.stop();
 await tick();
 gate.resolve();
 await assert.rejects(start, /bundle unavailable/);
 await stop;
 assert.ok(!x.calls.includes('create'));
 assert.throws(() => x.engine.bindPublishedEpoch('17'));
 assert.ok(!x.calls.includes('destroy'));
});
test('receipt can only be bound once and never accepts invalid epoch',()=>{const x=fixture();assert.throws(()=>x.engine.bindPublishedEpoch('01'));assert.throws(()=>x.engine.bindPublishedEpoch('18446744073709551616'));x.engine.bindPublishedEpoch('17');assert.throws(()=>x.engine.bindPublishedEpoch('18'))});
