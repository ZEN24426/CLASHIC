import { test } from 'node:test';
import assert from 'node:assert/strict';
import { NODE_AUTOMATIC, NODE_DISABLED, NODE_PROBE_ALL, NODE_SELECT, NODE_UNTESTED, NODE_UNREACHABLE,
  indexNativeNodeRoster, parseNativeNodeSnapshot, parseNodeRequest, parseNodeStatus,
  sameNodeReadings, sameNodeTelemetry } from '../../entry/src/main/ets/vpn/NodeRuntimeProtocol.ts';

const session = 'a'.repeat(32);
const id = 'b'.repeat(32);
const profile = 'c'.repeat(64);

test('node requests carry one exact session, profile, bounded index and expiry', () => {
  const selected = { session, profile, id, operation: NODE_SELECT, index: 0, expires: 1000 };
  assert.deepEqual(parseNodeRequest(JSON.stringify(selected)), selected);
  assert.equal(parseNodeRequest(JSON.stringify({ ...selected, index: 1000 })), undefined);
  assert.equal(parseNodeRequest(JSON.stringify({ ...selected, expires: -1 })), undefined);
  assert.equal(parseNodeRequest(JSON.stringify({ ...selected, nodeName: 'private' })), undefined);
  assert.deepEqual(parseNodeRequest(JSON.stringify({ ...selected, operation: NODE_AUTOMATIC, index: -1 })),
    { ...selected, operation: NODE_AUTOMATIC, index: -1 });
});

test('extension converts core telemetry to a compact index-only record in profile order', () => {
  const native = { effective: '节点乙', manual: '节点乙', nodes: [
    { name: '节点乙', status: 'measured', delayMs: 93, selectable: true },
    { name: '节点丁', status: 'unreachable', delayMs: 0, selectable: false },
    { name: '节点甲', status: 'disabled', delayMs: 0, selectable: true },
  ] };
  const names = ['节点甲', '节点乙', '节点丙', '节点丁'];
  const roster = indexNativeNodeRoster(names);
  const telemetry = parseNativeNodeSnapshot(JSON.stringify(native), roster);
  assert.deepEqual(telemetry, { effective: 1, manual: 1,
    delays: [NODE_DISABLED, 93, NODE_UNTESTED, NODE_UNREACHABLE], selectable: '0100' });
  const response = { ...telemetry, session, profile, request: id, result: 1 };
  const journalText = JSON.stringify(response);
  assert.doesNotMatch(journalText, /节点/);
  assert.deepEqual(parseNodeStatus(journalText), response);
  assert.equal(indexNativeNodeRoster(['节点甲', '节点甲']), undefined);
  assert.equal(parseNativeNodeSnapshot(JSON.stringify(native), indexNativeNodeRoster(['其他配置'])), undefined);
  assert.equal(parseNativeNodeSnapshot(JSON.stringify({ ...native, nodes: [native.nodes[0], native.nodes[0]] }), roster),
    undefined);
  assert.equal(parseNodeStatus(JSON.stringify({ ...response, effective: 5 })), undefined);
});

test('maximum positive latency snapshot still fits the private journal bound', () => {
  const snapshot = { session, profile, request: id, result: 1, effective: 999, manual: 999,
    delays: new Array(1000).fill(65535), selectable: '1'.repeat(1000) };
  assert.deepEqual(parseNodeStatus(JSON.stringify(snapshot)), snapshot);
});

test('a batch uses no node index and publishes a request-scoped running status', () => {
  const request = { session, profile, id, operation: NODE_PROBE_ALL, index: -1, expires: 1000 };
  assert.deepEqual(parseNodeRequest(JSON.stringify(request)), request);
  assert.equal(parseNodeRequest(JSON.stringify({ ...request, index: 0 })), undefined);
  const running = { session, profile, request: id, result: 3, effective: 0, manual: -1, delays: [93], selectable: '1' };
  assert.deepEqual(parseNodeStatus(JSON.stringify(running)), running);
  assert.equal(parseNodeStatus(JSON.stringify({ ...running, request: '' })), undefined);
});

test('startup readiness preserves untested nodes and exposes a bounded background flag', () => {
  const native = { effective: 'ready', manual: '', startupPending: true,
    nodes: [{ name: 'ready', status: 'measured', delayMs: 38, selectable: true }] };
  const nativeText = JSON.stringify(native);
  const roster = indexNativeNodeRoster(['ready', 'later']);
  const snapshot = parseNativeNodeSnapshot(nativeText, roster);
  assert.deepEqual(snapshot, { effective: 0, manual: -1, delays: [38, NODE_UNTESTED],
    selectable: '10', startupPending: true });
  const journal = { ...snapshot, session, profile, request: '', result: 0 };
  assert.deepEqual(parseNodeStatus(JSON.stringify(journal)), journal);
  assert.equal(parseNodeStatus(JSON.stringify({ ...journal, startupPending: 'yes' })), undefined);
  assert.equal(parseNodeStatus(JSON.stringify({ ...journal, foreign: true })), undefined);
  assert.equal(parseNativeNodeSnapshot(JSON.stringify({ ...native, startupPending: null }), roster), undefined);
});

test('telemetry equality ignores acknowledgements and retains every ordered reading and live state', () => {
  const initial = { session, profile, request: '', result: 0, effective: 0, manual: -1, delays: [38, 0, -2], selectable: '110' };
  const ack = { ...initial, request: id, result: 3, delays: [...initial.delays], startupPending: false };
  assert.equal(sameNodeTelemetry(initial, ack), true);
  assert.equal(sameNodeReadings(initial, { ...ack, effective: 1, manual: 1, startupPending: true }), true);
  assert.equal(sameNodeReadings(initial, { ...ack, selectable: '100' }), false);
  assert.equal(sameNodeReadings(initial, { ...ack, delays: [0, 38, -2] }), false);
  for (const change of [
    { effective: 1 }, { manual: 0 }, { startupPending: true }, { selectable: '100' },
    { delays: [0, 38, -2] }, { delays: [38, 0, -1] }, { delays: [38, 0] },
  ]) {
    assert.equal(sameNodeTelemetry(initial, { ...ack, ...change }), false);
  }
});
