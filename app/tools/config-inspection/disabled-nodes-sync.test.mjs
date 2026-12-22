import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DisabledNodesSync } from '../../entry/src/main/ets/runtime/DisabledNodesSync.ts';

const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };
const tick = () => new Promise(resolve => setImmediate(resolve));
test('initial selection is applied only to the bound epoch', async () => {
 const calls=[]; const s=new DisabledNodesSync({async replace(epoch,names){calls.push([epoch,names]);return true}});
 assert.equal(s.setDesired(['h','t']),true); assert.equal(await s.flush(),false); assert.deepEqual(calls,[]);
 assert.equal(await s.bind('42'),true); assert.deepEqual(calls,[['42',['h','t']]]);
 assert.equal(await s.bind('43'),false);
});
test('updates are serialized and converge on the latest complete set', async () => {
 const calls=[], first=deferred(); let active=0,max=0;
 const s=new DisabledNodesSync({async replace(epoch,names){ active++; max=Math.max(max,active); calls.push([epoch,names]); if(calls.length===1) await first.promise; active--; return true; }});
 s.setDesired(['a']); const p=s.bind('8'); await tick();
 s.setDesired(['b']); const p2=s.flush(); s.setDesired(['c']); const p3=s.flush(); first.resolve();
 assert.equal(await p,true); assert.equal(await p2,true); assert.equal(await p3,true); assert.equal(max,1);
 assert.deepEqual(calls,[['8',['a']],['8',['c']]]);
});
test('invalid input and native rejection do not report success', async () => {
 const s=new DisabledNodesSync({async replace(){return false}});
 assert.equal(s.setDesired(['a','a']),false); assert.equal(s.setDesired(['a']),true);
 assert.equal(await s.bind('01'),false); assert.equal(await s.bind('1'),false); assert.equal(await s.flush(),false);
});
test('closing invalidates late native completion', async () => {
 const d=deferred(); const s=new DisabledNodesSync({async replace(){await d.promise;return true}});
 s.setDesired(['a']); const p=s.bind('3'); await tick(); s.close(); d.resolve();
 assert.equal(await p,false); assert.equal(s.setDesired([]),false); assert.equal(await s.flush(),false);
});

test('a stale epoch is never reported applied after a session change', async () => {
 let current='9'; const calls=[];
 const s=new DisabledNodesSync({async replace(epoch,names){calls.push([epoch,names]);return epoch===current}});
 assert.equal(s.setDesired(['a']),true); assert.equal(await s.bind('9'),true);
 current='10'; assert.equal(s.setDesired([]),true); assert.equal(await s.flush(),false);
 assert.deepEqual(calls,[['9',['a']],['9',[]]]);
});
