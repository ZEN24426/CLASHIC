import { test } from 'node:test';
import assert from 'node:assert/strict';
import { MAX_SELF_REPAIR_CYCLES, SELF_REPAIR_SCHEDULE_MS, VpnSelfRepair }
  from '../../entry/src/main/ets/vpn/VpnSelfRepair.ts';

const noRepair = { phase: 'cancelled', sessionCheckRetryable: false, wedged: false, reconnectReady: true };

test('schedule is the agreed immediate-then-backoff budget', () => {
  assert.deepEqual(SELF_REPAIR_SCHEDULE_MS, [0, 3000, 10000, 30000]);
  assert.equal(MAX_SELF_REPAIR_CYCLES, 10);
});

test('no connect intent means no repair for any phase', () => {
  const supervisor = new VpnSelfRepair();
  for (const phase of ['unverified', 'cancelled', 'unavailable', 'uncertain', 'stopping']) {
    assert.equal(supervisor.decide({ ...noRepair, phase }), undefined, phase);
  }
  assert.equal(supervisor.attemptsRemaining, 0);
  assert.equal(supervisor.givenUp, false);
});

test('a user stop suppresses repair until the next user connect', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  supervisor.noteUserDisconnect();
  assert.equal(supervisor.decide(noRepair), undefined);
  supervisor.noteUserConnect();
  const action = supervisor.decide(noRepair);
  assert.equal(action.kind, 'reconnect');
  assert.equal(action.attempt, 1);
});

test('cancelled with a ready start path reconnects immediately as attempt 1', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  const action = supervisor.decide(noRepair);
  assert.deepEqual(action, { kind: 'reconnect', delayMs: 0, attempt: 1, total: 4 });
});

test('unavailable and unverified behave like cancelled when start is ready', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  for (const phase of ['unavailable', 'unverified']) {
    supervisor.noteUserDisconnect();
    supervisor.noteUserConnect();
    const action = supervisor.decide({ ...noRepair, phase });
    assert.equal(action.kind, 'reconnect', phase);
  }
});

test('reconnect waits while the start path is not ready', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  assert.equal(supervisor.decide({ ...noRepair, reconnectReady: false }), undefined);
  assert.equal(supervisor.attemptsRemaining, 4);
});

test('retryable uncertain prefers the read-only session check', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  const action = supervisor.decide({ ...noRepair, phase: 'uncertain', sessionCheckRetryable: true, wedged: true });
  assert.equal(action.kind, 'session-check');
});

test('wedged uncertain without a request id forces reconciliation', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  const action = supervisor.decide({ ...noRepair, phase: 'uncertain', wedged: true });
  assert.equal(action.kind, 'reconcile');
});

test('settled stopping forces reconciliation instead of waiting forever', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  const action = supervisor.decide({ ...noRepair, phase: 'stopping', wedged: true });
  assert.equal(action.kind, 'reconcile');
});

test('unsettled stopping waits for the next observation', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  assert.equal(supervisor.decide({ ...noRepair, phase: 'stopping' }), undefined);
});

test('starting and reported-active never trigger repair', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  for (const phase of ['starting', 'reported-active']) {
    assert.equal(supervisor.decide({ ...noRepair, phase }), undefined, phase);
  }
});

test('dispatch consumes the schedule with the agreed backoff, then gives up', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  const seen = [];
  for (let i = 0; i < SELF_REPAIR_SCHEDULE_MS.length; i++) {
    const action = supervisor.decide(noRepair);
    assert.notEqual(action, undefined);
    assert.equal(action.delayMs, SELF_REPAIR_SCHEDULE_MS[i]);
    assert.equal(action.attempt, i + 1);
    seen.push(action.kind);
    supervisor.noteRepairDispatched();
  }
  assert.equal(supervisor.decide(noRepair), undefined);
  assert.equal(supervisor.givenUp, true);
  assert.equal(supervisor.attemptsRemaining, 0);
});

test('a confirmed active connection ends the incident and clears given-up', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  for (let i = 0; i < SELF_REPAIR_SCHEDULE_MS.length; i++) {
    supervisor.decide(noRepair);
    supervisor.noteRepairDispatched();
  }
  assert.equal(supervisor.givenUp, true);
  supervisor.noteConnectionEstablished();
  assert.equal(supervisor.givenUp, false);
  assert.equal(supervisor.attemptsRemaining, 4);
});

test('a reconnect that starts refreshes the incident budget but not the cycle cap', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  supervisor.decide(noRepair);
  supervisor.noteRepairDispatched();
  supervisor.noteRepairProgress();
  assert.equal(supervisor.attemptsRemaining, 4);
  supervisor.noteConnectionEstablished();
  supervisor.noteUserDisconnect();
  supervisor.noteUserConnect();
  assert.equal(supervisor.decide(noRepair).attempt, 1);
});

test('each drop restored by repair counts once toward the cycle cap', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  for (let cycle = 1; cycle <= MAX_SELF_REPAIR_CYCLES; cycle++) {
    assert.notEqual(supervisor.decide(noRepair), undefined, `cycle ${cycle}`);
    supervisor.noteRepairDispatched();
    supervisor.noteRepairProgress();
    supervisor.noteConnectionEstablished();
  }
  // the cap of restored incidents is reached: no new incident starts
  assert.equal(supervisor.decide(noRepair), undefined);
});

test('a user connect resets the cycle cap', () => {
  const supervisor = new VpnSelfRepair();
  supervisor.noteUserConnect();
  for (let cycle = 0; cycle < MAX_SELF_REPAIR_CYCLES; cycle++) {
    supervisor.noteRepairDispatched();
    supervisor.noteConnectionEstablished();
  }
  assert.equal(supervisor.decide(noRepair), undefined);
  supervisor.noteUserConnect();
  assert.notEqual(supervisor.decide(noRepair), undefined);
});

test('a custom schedule shortens the budget for focused tests', () => {
  const supervisor = new VpnSelfRepair([0, 100]);
  supervisor.noteUserConnect();
  assert.equal(supervisor.decide(noRepair).total, 2);
  supervisor.noteRepairDispatched();
  supervisor.noteRepairDispatched();
  assert.equal(supervisor.decide(noRepair), undefined);
});
