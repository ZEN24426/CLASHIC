import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';
import { SelectorJournal } from '../../entry/src/main/ets/runtime/SelectorJournal.ts';
import { VaultTransaction } from '../../entry/src/main/ets/vault/VaultTransaction.ts';

const codec={encode:s=>new TextEncoder().encode(s),decode:b=>new TextDecoder('utf-8',{fatal:true}).decode(b)};
const profile='a'.repeat(64), otherProfile='b'.repeat(64);
class Files {
  records=new Map(); fault='';
  async read(n){const v=this.records.get(n);return v ? v.slice() : null;}
  async replace(n,b){if(this.fault==='before-'+n)throw Error();this.records.set(n,b.slice());if(this.fault==='after-'+n)throw Error();}
}
class Cipher {
  key;
  async hasKey(){return !!this.key;}
  async createKey(){if(this.key)throw Error();this.key=randomBytes(32);}
  async seal(kind,bytes){const n=randomBytes(12), c=createCipheriv('aes-256-gcm',this.key,n);c.setAAD(Buffer.from(kind));const b=Buffer.concat([c.update(bytes),c.final()]);return new Uint8Array(Buffer.concat([n,b,c.getAuthTag()]));}
  async open(kind,bytes){const b=Buffer.from(bytes), d=createDecipheriv('aes-256-gcm',this.key,b.subarray(0,12));d.setAAD(Buffer.from(kind));d.setAuthTag(b.subarray(-16));return new Uint8Array(Buffer.concat([d.update(b.subarray(12,-16)),d.final()]));}
}
class Lock {
  held=false; failRelease=false;
  async acquire(){if(this.held)return false;this.held=true;return true;}
  async release(){this.held=false;return !this.failRelease;}
}
function fixture(){const f=new Files(), c=new Cipher(), lock=new Lock();return {f,c,lock,make:()=>new SelectorJournal(lock,new VaultTransaction(f,c),codec)};}

test('encrypted journal preserves other groups and restores fixed and automatic selections', async () => {
  const f=fixture(), first=f.make();
  assert.equal((await first.read(profile)).status,'empty');
  assert.equal(await first.set(profile,'策略一','节点甲'),'saved');
  assert.equal(await first.set(profile,'策略二',''),'saved');
  assert.equal(await first.set(profile,'策略一','节点乙'),'saved');
  const loaded=await f.make().read(profile);
  assert.equal(loaded.status,'ready');
  assert.deepEqual(loaded.entries,[{group:'策略一',selected:'节点乙'},{group:'策略二',selected:''}]);
  assert.deepEqual((await first.read(otherProfile)).entries,[]);
  assert.equal(await first.set(otherProfile,'策略一','不同节点'),'saved');
  assert.equal((await first.read(profile)).entries[0].selected,'节点乙');
  for(const raw of f.f.records.values()) assert.equal(Buffer.from(raw).includes(Buffer.from('策略')),false);
});

test('contended writers cannot overwrite one another and can retry without data loss', async () => {
  const f=fixture(), a=f.make(), b=f.make(); let release, entered=false;
  const before=f.f.replace.bind(f.f);
  f.f.replace=async (...args)=>{if(!entered){entered=true;await new Promise(r=>{release=r;});}return before(...args);};
  const pending=a.set(profile,'first','alpha'); while(!entered) await new Promise(r=>setImmediate(r));
  assert.equal(await b.set(profile,'second','beta'),'unavailable');
  release();assert.equal(await pending,'saved');assert.equal(await b.set(profile,'second','beta'),'saved');
  assert.deepEqual((await a.read(profile)).entries,[{group:'first',selected:'alpha'},{group:'second',selected:'beta'}]);
});

test('a corrupt or unavailable existing journal is preserved and never reset', async () => {
  const f=fixture(), journal=f.make(); assert.equal(await journal.set(profile,'group','first'),'saved');
  f.f.records.get('marker')[0] ^= 1;
  const snapshot=[...f.f.records].map(([k,v])=>[k,Buffer.from(v).toString('hex')]);
  assert.equal((await journal.read(profile)).status,'unavailable'); assert.equal(await journal.set(profile,'group','second'),'unavailable');
  assert.deepEqual([...f.f.records].map(([k,v])=>[k,Buffer.from(v).toString('hex')]),snapshot);
});

test('failed commit and failed unlock stay uncertain and never claim a saved selection', async () => {
  const f=fixture(), journal=f.make(); assert.equal(await journal.set(profile,'group','first'),'saved');
  f.f.fault='after-marker'; assert.equal(await journal.set(profile,'group','second'),'uncertain'); f.f.fault='';
  assert.equal((await journal.read(profile)).entries[0].selected,'second');
  f.lock.failRelease=true; assert.equal(await journal.set(profile,'group','third'),'uncertain'); assert.equal((await journal.read(profile)).status,'unavailable');
});

test('invalid entries, malformed UTF-8 and noncanonical records fail closed', async () => {
  const f=fixture(), journal=f.make();
  for(const [a,b] of [['', 'x'],['a\u0000b','x'],['a','\u0080'],['\ud800','x'],['a'.repeat(513),'x']]) assert.equal(await journal.set(profile,a,b),'invalid');
  assert.equal(await journal.set('bad','g','x'),'invalid'); assert.equal((await journal.read('bad')).status,'unavailable');
  const vault=new VaultTransaction(f.f,f.c);
  for(const raw of [new Uint8Array([0xff]),codec.encode(`{"version":1,"entries":[{"profile":"${profile}","group":"g","selected":"a"},{"profile":"${profile}","group":"g","selected":"b"}]}`),codec.encode('{"entries":[],"version":1}')]) {
    assert.equal((await vault.save(raw)).status,'saved'); assert.equal((await journal.read(profile)).status,'unavailable');
  }
});
