import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { OwnedVpnBackend, isOwnedVpnCreateNotDispatchedFor } from '../../entry/src/main/ets/vpn/OwnedVpnBackend.ts';
import { TunConnection, assertSystemTunStartBlocked } from '../../entry/src/main/ets/vpn/TunConnection.ts';
import { VpnSession } from '../../entry/src/main/ets/vpn/VpnSession.ts';
import { ProcessProtection, assertProcessProtectionSetupBlocked } from '../../entry/src/main/ets/vpn/ProcessProtection.ts';

function deferred() { let resolve, reject; const promise = new Promise((a, b) => { resolve = a; reject = b; }); return { promise, resolve, reject }; }
function fixture(overrides = {}) {
  const calls = []; const id = 'vpn-test-id';
  const connection = {
    async protectProcessNet() { calls.push('protect'); },
    async generateVpnId() { calls.push('id'); return id; },
    async create(config) { calls.push(['create', config.vpnId]); return 9; },
    async destroy(value) { calls.push(['destroy', value]); }, ...overrides
  };
  const backend = new OwnedVpnBackend(() => { calls.push('connection'); return connection; }, value => ({ vpnId: value }));
  const tun = new TunConnection(() => {}, backend);
  const engine = { async prepare() { calls.push('prepare'); await backend.prepareProtection(async value => value.protectProcessNet()); }, async attach(fd) { calls.push(['attach', fd]); },
    requestCancel() { calls.push('cancel'); }, async stop() { calls.push('stop'); } };
  return { calls, id, connection, backend, tun, engine, session: new VpnSession(tun, engine) };
}

test('real session ordering uses one generated identity and destroys only that identity', async () => {
  const f = fixture(); await f.session.start(); assert.equal(f.session.state, 'active');
  assert.deepEqual(f.calls, ['prepare', 'connection', 'protect', 'id', ['create', f.id], ['attach', 9]]);
  await f.session.stop();
  assert.ok(f.calls.indexOf('stop') < f.calls.findIndex(x => Array.isArray(x) && x[0] === 'destroy'));
  assert.deepEqual(f.calls.filter(Array.isArray).filter(x => x[0] === 'destroy'), [['destroy', f.id]]);
  assert.equal(f.tun.state, 'closed'); assert.equal(f.backend.state, 'closed');
  await assert.rejects(f.session.start());
});

test('generation failure is proved pre-dispatch and cannot trigger destroy', async () => {
  const f = fixture({ async generateVpnId() { f.calls.push('id-failed'); throw new Error('private detail'); } });
  await assert.rejects(f.session.start(), /not dispatched/); assert.equal(f.tun.state, 'idle'); assert.equal(f.session.state, 'idle');
  assert.equal(f.calls.includes('stop'), true); assert.equal(f.calls.some(x => Array.isArray(x) && x[0] === 'create'), false);
  assert.equal(f.calls.some(x => Array.isArray(x) && x[0] === 'destroy'), false);
});

test('invalid ID or mismatched config fails before system create', async () => {
  for (const generate of [async () => '', async () => '\u0000', async () => 'a'.repeat(257)]) {
    const f = fixture({ generateVpnId: generate }); await assert.rejects(f.session.start(), /not dispatched/);
    assert.equal(f.calls.some(x => Array.isArray(x) && (x[0] === 'create' || x[0] === 'destroy')), false);
  }
  let called = false;
  const backend = new OwnedVpnBackend(() => ({ async protectProcessNet() {}, async generateVpnId() { return 'expected'; }, async create() { called = true; return 9; }, async destroy() {} }),
    () => ({ vpnId: 'different' }));
  await backend.prepareProtection(async value => value.protectProcessNet());
  const tun = new TunConnection(() => {}, backend); await assert.rejects(tun.create(), /not dispatched/); assert.equal(called, false);
});

test('system create rejection retains unknown ownership and never blindly destroys', async () => {
  const f = fixture({ async create() { f.calls.push('create-rejected'); throw new Error('could include config'); } });
  await assert.rejects(f.session.start(), /cleanup is required/);
  assert.equal(f.tun.state, 'uncertain'); assert.equal(f.backend.state, 'uncertain');
  assert.equal(f.calls.some(x => Array.isArray(x) && x[0] === 'destroy'), false);
  await assert.rejects(f.tun.destroy(), /ownership/);
});

test('resolved invalid fd is owned; engine stops before the exact-ID destroy', async () => {
  const f = fixture({ async create(config) { f.calls.push(['create', config.vpnId]); return -1; } });
  await assert.rejects(f.session.start(), /invalid TUN fd/);
  assert.ok(f.calls.indexOf('stop') < f.calls.findIndex(x => Array.isArray(x) && x[0] === 'destroy'));
  assert.deepEqual(f.calls.filter(Array.isArray).filter(x => x[0] === 'destroy'), [['destroy', f.id]]);
});

test('extension invalidation during ID generation prevents late system create', async () => {
  const id = deferred(); const entered = deferred();
  const f = fixture({ async generateVpnId() { entered.resolve(); return id.promise; } });
  const start = f.session.start(); const rejection = assert.rejects(start, /not dispatched/);
  await entered.promise; f.tun.invalidate(); const close = f.session.close(); id.resolve(f.id);
  await rejection; await close; assert.equal(f.tun.state, 'closed');
  assert.equal(f.calls.some(x => Array.isArray(x) && (x[0] === 'create' || x[0] === 'destroy' || x[0] === 'attach')), false);
});

test('direct session stop during ID generation also prevents late system create', async () => {
  const id = deferred(); const entered = deferred();
  const f = fixture({ async generateVpnId() { entered.resolve(); return id.promise; } });
  const start = f.session.start(); const rejection = assert.rejects(start, /not dispatched/);
  await entered.promise; const stop = f.session.stop(); id.resolve(f.id);
  await rejection; await stop; assert.equal(f.tun.state, 'closed'); assert.equal(f.session.state, 'closed');
  assert.equal(f.calls.some(x => Array.isArray(x) && (x[0] === 'create' || x[0] === 'destroy' || x[0] === 'attach')), false);
});

test('late successful create after extension invalidation is destroyed only after engine stops', async () => {
  const created = deferred(); const entered = deferred(); const stopped = deferred();
  const f = fixture({ async create(config) { f.calls.push(['create', config.vpnId]); entered.resolve(); return created.promise; } });
  f.engine.stop = async () => { f.calls.push('stop'); await stopped.promise; };
  const start = f.session.start(); const rejection = assert.rejects(start, /shutdown/); await entered.promise;
  f.tun.invalidate(); const close = f.session.close(); created.resolve(9);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.calls.some(x => Array.isArray(x) && (x[0] === 'destroy' || x[0] === 'attach')), false);
  stopped.resolve(); await rejection; await close;
  assert.deepEqual(f.calls.filter(Array.isArray).filter(x => x[0] === 'destroy'), [['destroy', f.id]]);
});

test('failed destruction retains identity and cannot blindly retry an uncertain outcome', async () => {
  let attempts = 0;
  const f = fixture({ async destroy(value) { f.calls.push(['destroy', value]); if (++attempts === 1) throw new Error('private'); } });
  await f.session.start(); await assert.rejects(f.session.stop(), /cleanup/);
  assert.equal(f.tun.state, 'uncertain'); assert.equal(f.backend.state, 'uncertain');
  await assert.rejects(f.session.stop(), /cleanup/); assert.equal(f.session.state, 'cleanup-required');
  assert.deepEqual(f.calls.filter(Array.isArray).filter(x => x[0] === 'destroy'), [['destroy', f.id]]);
});

test('another backend cannot forge the pre-dispatch ownership proof', async () => {
  const original = new OwnedVpnBackend(() => ({ async generateVpnId() { throw Error('failed'); } }), () => ({}));
  let proof; try { await original.create(); } catch (error) { proof = error; }
  let destroys = 0;
  const fake = { async create() { throw proof; }, async destroy() { destroys++; } };
  const tun = new TunConnection(() => {}, fake);
  const f = fixture(); const session = new VpnSession(tun, f.engine);
  await assert.rejects(session.start(), /cleanup is required/);
  assert.equal(tun.state, 'uncertain'); assert.equal(destroys, 0);
});

test('another VPN adapter cannot reuse a pre-dispatch proof minted for a different adapter', async () => {
  const original = fixture({ async generateVpnId() { throw Error('failed'); } });
  let proof; try { await original.tun.create(); } catch (error) { proof = error; }
  let destroyed = 0; const system = { async create() { throw proof; }, async destroy() { destroyed++; } };
  const f = fixture(); const session = new VpnSession(system, f.engine);
  await assert.rejects(session.start(), /cleanup is required/);
  assert.equal(session.state, 'cleanup-required'); assert.equal(destroyed, 0);
});

test('the same backend cannot replay an old pre-dispatch proof after a system create', async () => {
  let attempt = 0; let oldProof; let validAfterDispatch; let dispatched = 0;
  const connection = {
    async protectProcessNet() {},
    async generateVpnId() { if (++attempt === 1) throw Error('first failed'); return 'id'; },
    async create() {
      dispatched++;
      validAfterDispatch = isOwnedVpnCreateNotDispatchedFor(oldProof, backend);
      throw oldProof;
    },
    async destroy() { throw Error('must not destroy'); }
  };
  const backend = new OwnedVpnBackend(() => connection, id => ({ vpnId: id }));
  await backend.prepareProtection(async value => value.protectProcessNet());
  try { await backend.create(); } catch (error) { oldProof = error; }
  assert.ok(oldProof);
  const tun = new TunConnection(() => {}, backend); const f = fixture(); const session = new VpnSession(tun, f.engine);
  await assert.rejects(session.start(), /cleanup is required/);
  assert.equal(validAfterDispatch, false);
  assert.equal(dispatched, 1); assert.equal(tun.state, 'uncertain'); assert.equal(backend.state, 'uncertain');
});

test('a competing create cannot mint a no-dispatch proof while ID generation is pending', async () => {
  const id = deferred();
  const f = fixture({ async generateVpnId() { return id.promise; } });
  await f.backend.prepareProtection(connection => connection.protectProcessNet());
  const first = f.backend.create();
  await assert.rejects(f.backend.create(), error => {
    assert.equal(isOwnedVpnCreateNotDispatchedFor(error, f.backend), false);
    return true;
  });
  id.resolve(f.id);
  assert.equal(await first, 9);
  await f.backend.destroy();
});

test('system TUN tracing preserves the resolved-invalid-descriptor ownership proof', async () => {
  const path = new URL('../../entry/src/main/ets/vpn/SystemTunConnection.ets', import.meta.url);
  const source = readFileSync(path, 'utf8')
    .replace(/^import .*;\s*$/gm, '')
    .replace('export class ', 'class ');
  const code = stripTypeScriptTypes(source, { mode: 'strip' });
  const f = fixture({ async create(config) { f.calls.push(['create', config.vpnId]); return -1; } });
  const vpnExtension = { createVpnConnection: () => f.connection };
  const load = new Function('vpnExtension', 'TunConnection', 'OwnedVpnBackend', 'makeHarmonyVpnConfig',
    'assertSystemTunStartBlocked', 'assertProcessProtectionSetupBlocked', `${code}; return SystemTunConnection;`);
  const SystemTunConnection = load(vpnExtension, TunConnection, OwnedVpnBackend, vpnId => ({ vpnId }),
    assertSystemTunStartBlocked, assertProcessProtectionSetupBlocked);
  const protection = { close() {}, assertCoreStartAllowed() {}, establish(connection) { return connection.protectProcessNet(); } };
  const tun = new SystemTunConnection({}, protection, step => { f.calls.push(step); throw Error('trace failed'); });
  const engine = {
    prepare: () => tun.prepareProtection(),
    async attach() { f.calls.push('attach'); },
    requestCancel() {},
    async stop() { f.calls.push('stop'); }
  };
  const session = new VpnSession(tun, engine);
  await assert.rejects(session.start(), /invalid TUN fd after successful create/);
  assert.equal(session.state, 'closed');
  assert.deepEqual(f.calls, ['protect', 60, 'id', ['create', f.id], 61, 'stop', ['destroy', f.id]]);
});

test('protection setup proceeds to the platform connection after device evidence', async () => {
  let connects = 0;
  const backend = new OwnedVpnBackend(() => { connects++; throw new Error('unexpected'); }, id => ({ vpnId: id }));
  const prepare = async () => { assertProcessProtectionSetupBlocked(); await backend.prepareProtection(async () => {}); };
  await assert.rejects(prepare(), /VPN protection outcome unavailable/);
  assert.equal(connects, 1); assert.equal(backend.state, 'uncertain');
});

test('backend requires completed protection before generating ID or creating VPN', async () => {
  const f = fixture(); await assert.rejects(f.tun.create(), /not dispatched/);
  assert.deepEqual(f.calls, []); assert.equal(f.backend.state, 'idle');
});

test('protection promise must settle before create and uses the identical connection', async () => {
  const gate = deferred(); const entered = deferred();
  const f = fixture({ async protectProcessNet() { f.calls.push('protect'); entered.resolve(); await gate.promise; } });
  const starting = f.session.start(); await entered.promise;
  assert.deepEqual(f.calls, ['prepare', 'connection', 'protect']);
  gate.resolve(); await starting;
  assert.equal(f.calls.filter(x => x === 'connection').length, 1);
  assert.ok(f.calls.indexOf('protect') < f.calls.indexOf('id'));
  await f.session.stop();
});

test('protection rejection never creates or destroys VPN and retains uncertain state', async () => {
  const f = fixture({ async protectProcessNet() { f.calls.push('protect'); throw new Error('private'); } });
  await assert.rejects(f.session.start(), /protection outcome unavailable/);
  assert.equal(f.backend.state, 'uncertain');
  assert.equal(f.calls.includes('id'), false);
  assert.equal(f.calls.some(x => Array.isArray(x) && (x[0] === 'create' || x[0] === 'destroy')), false);
  await assert.rejects(f.backend.prepareProtection(async () => {}), /unavailable/);
});

test('cancel during protection does not claim revocation or allow a late VPN create', async () => {
  const gate = deferred(); const entered = deferred(); const protection = new ProcessProtection();
  const f = fixture({ async protectProcessNet() { entered.resolve(); await gate.promise; } });
  f.engine.prepare = async () => f.backend.prepareProtection(async connection => protection.establish(() => connection.protectProcessNet()));
  const starting = f.session.start(); const rejected = assert.rejects(starting, /protection outcome unavailable/);
  await entered.promise; f.tun.invalidate(); protection.close(); const stopping = f.session.close(); gate.resolve();
  await rejected; await stopping; assert.equal(f.backend.state, 'uncertain');
  assert.equal(f.calls.includes('id'), false);
  assert.equal(f.calls.some(x => Array.isArray(x) && (x[0] === 'create' || x[0] === 'destroy')), false);
});

test('direct session stop closes the process gate while protection is in flight', async () => {
  const gate = deferred(); const entered = deferred(); const protection = new ProcessProtection(); let creates = 0; let closes = 0;
  const connection = { async protectProcessNet() { entered.resolve(); await gate.promise; },
    async generateVpnId() { return 'id'; }, async create() { creates++; return 9; }, async destroy() {} };
  const backend = new OwnedVpnBackend(() => connection, id => ({ vpnId: id }), () => { closes++; protection.close(); });
  const tun = new TunConnection(() => {}, backend);
  const engine = { async prepare() { await backend.prepareProtection(async value => protection.establish(() => value.protectProcessNet())); },
    async attach() {}, requestCancel() {}, async stop() {} };
  const session = new VpnSession(tun, engine);
  const start = session.start(); const rejected = assert.rejects(start, /protection outcome unavailable/);
  await entered.promise; const stop = session.stop();
  assert.equal(protection.state, 'closed'); assert.equal(closes, 1);
  gate.resolve(); await rejected; await stop;
  assert.equal(protection.state, 'closed'); assert.equal(backend.state, 'uncertain'); assert.equal(creates, 0);
});
