import test from 'node:test';
import assert from 'node:assert/strict';
import { writeListenerGenerationCommand, challengeListenerGeneration, approveListenerGeneration, claimListenerGeneration, dispatchListenerGeneration } from '../../entry/src/main/ets/vpn/ListenerGenerationLedger.ts';
import { VpnControlClient, reconcilePriorVpnStart } from '../../entry/src/main/ets/vpn/VpnControlClient.ts';
import { VpnExtensionControl } from '../../entry/src/main/ets/vpn/VpnExtensionControl.ts';

const command = (id = '1234567890abcdef1234567890abcdef', action = 'start') => ({version:2,id,action,groupIndex:1,timeoutMs:1000,listenerConsent:true});
const nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
function storage() {
  const s = { lock:false, command:undefined, state:undefined, failRelease:false, writeHook:undefined };
  const ports = () => ({
    async acquire() { if (s.lock) return false; s.lock=true; return true; },
    async release() { s.lock=false; return !s.failRelease; },
    async readCommand() { return s.command && {...s.command}; },
    async writeCommand(value) { s.command={...value}; },
    async readState() { return s.state; },
    async writeState(value) { s.state=value; if (s.writeHook) await s.writeHook(value); }
  });
  return {s,ports};
}

test('only live UI approval of a fresh extension challenge permits one claim', async () => {
  const {s,ports}=storage(); const c=command();
  s.command=c; // legacy stale command without state never grants approval
  assert.equal(await challengeListenerGeneration(ports(),c,nonce),false);
  await writeListenerGenerationCommand(ports(),c);
  assert.equal(await challengeListenerGeneration(ports(),c,nonce),true);
  assert.equal(await challengeListenerGeneration(ports(),c,'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'),false);
  assert.equal(await claimListenerGeneration(ports(),c,nonce),false);
  assert.equal(await approveListenerGeneration(ports(),c,()=>true),true);
  assert.equal(await claimListenerGeneration(ports(),c,'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'),false);
  const outcomes=await Promise.all(Array.from({length:16},()=>claimListenerGeneration(ports(),c,nonce)));
  assert.equal(outcomes.filter(Boolean).length,1);
  assert.equal(await claimListenerGeneration(ports(),c,nonce),false);
  assert.equal(JSON.parse(s.state).phase,'claimed');
});

test('stop makes old pending, challenged or approved generations unusable after restart', async () => {
  for (const phase of ['pending','challenged','approved']) {
    const {ports}=storage(); const c=command(); await writeListenerGenerationCommand(ports(),c);
    if (phase!=='pending') assert.equal(await challengeListenerGeneration(ports(),c,nonce),true);
    if (phase==='approved') assert.equal(await approveListenerGeneration(ports(),c,()=>true),true);
    await writeListenerGenerationCommand(ports(),command(c.id,'stop'));
    assert.equal(await challengeListenerGeneration(ports(),c,nonce),false);
    assert.equal(await approveListenerGeneration(ports(),c,()=>true),false);
    assert.equal(await claimListenerGeneration(ports(),c,nonce),false);
  }
});

test('unapproved and migrated legacy starts also require a live challenge', async () => {
  const {s,ports}=storage(); const c={...command(),listenerConsent:false}; s.command=c;
  assert.equal(await challengeListenerGeneration(ports(),c,nonce),false);
  await writeListenerGenerationCommand(ports(),c);
  assert.equal(await challengeListenerGeneration(ports(),c,nonce),true);
  assert.equal(await approveListenerGeneration(ports(),c,()=>true),true);
  assert.equal(await claimListenerGeneration(ports(),c,nonce),true);
  assert.equal(await claimListenerGeneration(ports(),c,nonce),false);
});

test('terminal state written before dispatch prevents any session start', async () => {
  const {ports}=storage(); const c=command(); let dispatched=0;
  await writeListenerGenerationCommand(ports(),c);
  assert.equal(await challengeListenerGeneration(ports(),c,nonce),true);
  assert.equal(await approveListenerGeneration(ports(),c,()=>true),true);
  assert.equal(await claimListenerGeneration(ports(),c,nonce),true);
  await writeListenerGenerationCommand(ports(),command(c.id,'stop'));
  await assert.rejects(dispatchListenerGeneration(ports(),c,()=>true,async()=>{dispatched++;}));
  assert.equal(dispatched,0);
});

test('crash or failed release leaves a non-reusable state and missing live UI cannot approve', async () => {
  const {s,ports}=storage(); const c=command(); await writeListenerGenerationCommand(ports(),c);
  assert.equal(await challengeListenerGeneration(ports(),c,nonce),true);
  assert.equal(await approveListenerGeneration(ports(),c,()=>false),false);
  assert.equal(await challengeListenerGeneration(ports(),c,'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'),false);
  assert.equal(await approveListenerGeneration(ports(),c,()=>true),true);
  s.failRelease=true; assert.equal(await claimListenerGeneration(ports(),c,nonce),false);
  s.failRelease=false; assert.equal(await claimListenerGeneration(ports(),c,nonce),false);
});

test('cancellation while approval writes terminal before releasing lock', async () => {
  const {s,ports}=storage(); const c=command(); await writeListenerGenerationCommand(ports(),c);
  assert.equal(await challengeListenerGeneration(ports(),c,nonce),true);
  let unblock, entered; const enteredP=new Promise(r=>entered=r); const hold=new Promise(r=>unblock=r);
  let alive=true; s.writeHook=async v=>{if(JSON.parse(v).phase==='approved'){entered();await hold;}};
  const approving=approveListenerGeneration(ports(),c,()=>alive); await enteredP; alive=false; unblock();
  assert.equal(await approving,false); assert.equal(JSON.parse(s.state).phase,'terminal');
  assert.equal(await claimListenerGeneration(ports(),c,nonce),false);
});

test('one monotonic record supports more than 128 reconciled generations', async () => {
  const {s,ports}=storage();
  for(let i=1;i<=140;i++) { const id=i.toString(16).padStart(32,'0'); await writeListenerGenerationCommand(ports(),command(id)); await writeListenerGenerationCommand(ports(),command(id,'stop')); }
  assert.equal(JSON.parse(s.state).sequence,140); assert.equal(JSON.parse(s.state).phase,'terminal');
});

test('reconciling a self-cancelled start retires its claimed generation before the next start', async () => {
  const { s, ports } = storage();
  const previous = command();
  const next = command('bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb');
  await writeListenerGenerationCommand(ports(), previous);
  assert.equal(await challengeListenerGeneration(ports(), previous, nonce), true);
  assert.equal(await approveListenerGeneration(ports(), previous, () => true), true);
  assert.equal(await claimListenerGeneration(ports(), previous, nonce), true);
  await assert.rejects(writeListenerGenerationCommand(ports(), next));

  const operations = [];
  assert.equal(await reconcilePriorVpnStart({
    enabled: true,
    async hasNoVpn() { operations.push('snapshot'); return true; },
    async readCommand() { return s.command; },
    async readStatus() { return { version: 1, id: previous.id, phase: 'cancelled' }; },
    async writeCommand(stop) {
      operations.push('journal');
      assert.deepEqual(stop, { ...previous, action: 'stop' });
      await writeListenerGenerationCommand(ports(), stop);
    },
    async signalStop() { operations.push('signal'); },
    async stopExtension() {
      operations.push('extension');
      assert.equal(JSON.parse(s.state).phase, 'terminal');
    },
    trace() {}
  }), true);
  assert.deepEqual(operations, ['snapshot', 'journal', 'signal', 'extension', 'snapshot']);
  await writeListenerGenerationCommand(ports(), next);
  assert.equal(JSON.parse(s.state).sequence, 2);
  assert.equal(s.command.id, next.id);
});

test('matching stale active records retire the exact old generation before the next start', async () => {
  for (const alreadyStopped of [false, true]) {
    const { s, ports } = storage();
    const previous = command();
    const stop = { ...previous, action: 'stop' };
    const next = command('bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb');
    await writeListenerGenerationCommand(ports(), previous);
    assert.equal(await challengeListenerGeneration(ports(), previous, nonce), true);
    assert.equal(await approveListenerGeneration(ports(), previous, () => true), true);
    assert.equal(await claimListenerGeneration(ports(), previous, nonce), true);
    if (alreadyStopped) await writeListenerGenerationCommand(ports(), stop);
    const calls = [];
    assert.equal(await reconcilePriorVpnStart({
      enabled: true,
      async hasNoVpn() { calls.push('no VPN'); return true; },
      async readCommand() { return s.command; },
      async readStatus() { return { version: 1, id: previous.id, phase: 'active' }; },
      async writeCommand(value) {
        calls.push('terminal stop');
        assert.deepEqual(value, stop);
        await writeListenerGenerationCommand(ports(), value);
      },
      async signalStop() {
        calls.push('signal');
        assert.equal(JSON.parse(s.state).phase, 'terminal');
        assert.deepEqual(s.command, stop);
      },
      async stopExtension() { calls.push('own extension stop'); },
      trace() {}
    }), true);
    assert.deepEqual(calls, ['no VPN', 'no VPN', 'terminal stop', 'signal', 'own extension stop', 'no VPN']);
    await writeListenerGenerationCommand(ports(), next);
    assert.equal(JSON.parse(s.state).sequence, 2);
    assert.equal(s.command.id, next.id);
  }
});

test('active-history recovery rejects a live VPN, an unknown snapshot, a stop failure, or a VPN appearing again', async () => {
  const previous = command();
  for (const sample of [
    { snapshots: [false], expected: ['snapshot'] },
    { snapshots: [true, false], expected: ['snapshot', 'snapshot'] },
    { snapshots: [true, undefined], expected: ['snapshot', 'snapshot'] },
    { snapshots: [true, true], stopFails: true, expected: ['snapshot', 'snapshot', 'journal', 'signal', 'extension'] },
    { snapshots: [true, true, false], expected: ['snapshot', 'snapshot', 'journal', 'signal', 'extension', 'snapshot'] },
  ]) {
    const calls = [];
    const remaining = [...sample.snapshots];
    assert.equal(await reconcilePriorVpnStart({
      enabled: true,
      async hasNoVpn() {
        calls.push('snapshot');
        const known = remaining.shift();
        if (known === undefined) throw new Error('snapshot unavailable');
        return known;
      },
      async readCommand() { return previous; },
      async readStatus() { return { version: 1, id: previous.id, phase: 'active' }; },
      async writeCommand(value) { calls.push('journal'); assert.deepEqual(value, { ...previous, action: 'stop' }); },
      async signalStop() { calls.push('signal'); },
      async stopExtension() { calls.push('extension'); if (sample.stopFails) throw new Error('stop unavailable'); },
      trace() {}
    }), false);
    assert.deepEqual(calls, sample.expected);
  }
});

test('prior-start reconciliation cannot replace a mismatched, malformed or unconfirmed journal', async () => {
  const previous = command();
  for (const status of [undefined, { version: 1, id: previous.id, phase: 'active', extra: true },
    { version: 1, id: nonce, phase: 'active' },
    { version: 1, id: nonce, phase: 'cancelled' }]) {
    const operations = [];
    assert.equal(await reconcilePriorVpnStart({
      enabled: true,
      async hasNoVpn() { return true; },
      async readCommand() { return previous; },
      async readStatus() { return status; },
      async writeCommand() { operations.push('journal'); },
      async signalStop() { operations.push('signal'); },
      async stopExtension() { operations.push('extension'); },
      trace() {}
    }), false);
    assert.deepEqual(operations, []);
  }
});

test('malformed state and sequence exhaustion reject instead of resetting history', async () => {
  const {s,ports}=storage(); const c=command();
  for (const bad of ['{}','{"version":1,"version":1}', '{"version":1,"sequence":0,"phase":"terminal","challenge":"","command":{}}']) {
    s.state=bad; await assert.rejects(writeListenerGenerationCommand(ports(),c));
    assert.equal(await challengeListenerGeneration(ports(),c,nonce),false);
  }
  s.state=JSON.stringify({version:1,sequence:Number.MAX_SAFE_INTEGER,phase:'terminal',challenge:'',command:c});
  await assert.rejects(writeListenerGenerationCommand(ports(),command('bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb')));
});

test('control client and extension exchange one live challenge before session start', async () => {
  const {s,ports}=storage(); let status; let called=0; const id=command().id;
  const until=async fn=>{for(let i=0;i<200&&!fn();i++)await new Promise(resolve=>setImmediate(resolve)); assert.ok(fn());};
  const extension=new VpnExtensionControl({
    async readCommand(){return s.command;},async writeStatus(v){status=v;},async readDisabled(){return [];},
    async claimListenerGeneration(c,isCurrent){
      if(!await challengeListenerGeneration(ports(),c,nonce))return false;
      for(let i=0;i<200&&isCurrent();i++){if(await claimListenerGeneration(ports(),c,nonce))return true;await new Promise(resolve=>setImmediate(resolve));}return false;
    },
    async dispatchListenerGeneration(c,isCurrent,dispatch){return await dispatchListenerGeneration(ports(),c,isCurrent,dispatch);},
    makeSession(){return {async start(_a,_b,_c,approved){called++;assert.equal(approved,true);return 'uncertain';},async cancel(){return 'cancelled';}};}
  });
  const client=new VpnControlClient({
    newId(){return id;},async reconcileStart(){return true;},async reconcileStop(){return true;},
    async writeCommand(c){await writeListenerGenerationCommand(ports(),c);},async startExtension(){extension.hint();},
    async confirmListenerGeneration(c,isCurrent){for(let i=0;i<200&&isCurrent();i++){if(await approveListenerGeneration(ports(),c,isCurrent))return true;await new Promise(resolve=>setImmediate(resolve));}return false;},
    async signalStop(request){extension.hint(request);},async readStatus(){return status;}
  });
  assert.equal(await client.start(1,1000,true),'starting');
  await until(()=>called===1); assert.equal(JSON.parse(s.state).phase,'claimed');
  extension.close();
});

test('contended stop signals cancellation before a blocked final dispatch can run', async () => {
  const {s,ports}=storage(); let status; let starts=0; let hints=0; const id=command().id;
  let unblock, entered; const hold=new Promise(r=>unblock=r); const enteredP=new Promise(r=>entered=r);
  const extension=new VpnExtensionControl({
    async readCommand(){return s.command;},async writeStatus(v){status=v;},async readDisabled(){return [];},
    async claimListenerGeneration(c,isCurrent){
      if(!await challengeListenerGeneration(ports(),c,nonce))return false;
      for(let i=0;i<200&&isCurrent();i++){if(await claimListenerGeneration(ports(),c,nonce))return true;await new Promise(resolve=>setImmediate(resolve));}return false;
    },
    async dispatchListenerGeneration(c,isCurrent,dispatch){
      const p=ports(); const read=p.readState; p.readState=async()=>{entered();await hold;return await read();};
      return await dispatchListenerGeneration(p,c,isCurrent,dispatch);
    },
    makeSession(){return {async start(){starts++;return 'active';},async cancel(){return 'cancelled';}};}
  });
  const client=new VpnControlClient({
    newId(){return id;},async reconcileStart(){return true;},async reconcileStop(){return false;},
    async writeCommand(c){await writeListenerGenerationCommand(ports(),c);},async startExtension(){extension.hint();},
    async confirmListenerGeneration(c,isCurrent){for(let i=0;i<200&&isCurrent();i++){if(await approveListenerGeneration(ports(),c,isCurrent))return true;await new Promise(resolve=>setImmediate(resolve));}return false;},
    async signalStop(request){hints++;extension.hint(request);},async readStatus(){return status;}
  });
  await client.start(1,1000,true); await enteredP;
  assert.equal(await client.stop(),'uncertain'); assert.ok(hints>=1);
  unblock(); for(let i=0;i<10;i++)await new Promise(resolve=>setImmediate(resolve));
  assert.equal(starts,0); extension.close();
});
