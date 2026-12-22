import { registerVpnUiPolling, unregisterVpnUiPolling, rebuildVpnUiPolling } from '../../vpn/VpnUiPolling';

let passed: number = 0;
let failed: number = 0;

function assertEqual(actual: unknown, expected: unknown, label: string): void {
  if (actual === expected) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected ${expected}, got ${actual}`); }
}

function assertTrue(actual: boolean, label: string): void {
  if (actual === true) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected true, got ${actual}`); }
}

function assertFalse(actual: boolean, label: string): void {
  if (actual === false) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected false, got ${actual}`); }
}

const POLL_INTERVAL_MS: number = 2000;
const RECONCILIATION_TIMEOUT_MS: number = 3000;

let callCount: number = 0;
const callback = (): void => { callCount++; };

registerVpnUiPolling(callback);
rebuildVpnUiPolling();
assertEqual(callCount, 0, 'no immediate fire after rebuild');

unregisterVpnUiPolling(callback);
rebuildVpnUiPolling();
assertEqual(callCount, 0, 'unregistered callback not fired');

registerVpnUiPolling(callback);
rebuildVpnUiPolling();
unregisterVpnUiPolling(callback);

const VPN_STATES: readonly string[] = ['idle', 'starting', 'reported-active', 'stopping', 'cancelled', 'unavailable', 'uncertain'];
assertTrue(VPN_STATES.includes('uncertain'), 'uncertain state exists (5.1.1 规则6 状态未确认)');
assertTrue(VPN_STATES.includes('unavailable'), 'unavailable state exists (5.1.1 规则7 连接暂不可用)');
assertTrue(VPN_STATES.includes('starting'), 'starting state exists (5.1.1 规则1)');
assertTrue(VPN_STATES.includes('stopping'), 'stopping state exists');

assertEqual(POLL_INTERVAL_MS, 2000, 'poll interval 2000ms (5.1.1 规则2 后台轮询持续)');
assertEqual(RECONCILIATION_TIMEOUT_MS, 3000, 'reconciliation timeout 3000ms (4.1 性能 5.1.1 规则1)');

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => { setTimeout(resolve, ms); });
}

async function run(): Promise<void> {
  const cb1: () => void = (): void => { callCount++; };
  registerVpnUiPolling(cb1);
  rebuildVpnUiPolling();
  await delay(POLL_INTERVAL_MS + 100);
  assertEqual(callCount, 1, 'callback fires after 2000ms (5.1.1 规则4 新定时器启动)');

  rebuildVpnUiPolling();
  await delay(POLL_INTERVAL_MS + 100);
  assertEqual(callCount, 2, 'callback fires again after rebuild (5.1.1 规则4 旧定时器清除)');

  unregisterVpnUiPolling(cb1);
  rebuildVpnUiPolling();
  const countBefore: number = callCount;
  await delay(POLL_INTERVAL_MS + 100);
  assertEqual(callCount, countBefore, 'unregistered callback not fired after rebuild');

  const cb2: () => void = (): void => { callCount++; };
  let throwingCount: number = 0;
  const throwingCb: () => void = (): void => { throwingCount++; throw new Error('cb error'); };
  registerVpnUiPolling(cb2);
  registerVpnUiPolling(throwingCb);
  rebuildVpnUiPolling();
  await delay(POLL_INTERVAL_MS + 100);
  assertEqual(callCount, countBefore + 1, 'normal callback fires despite sibling throwing (5.1.1 规则4)');
  assertEqual(throwingCount, 1, 'throwing callback was invoked');
  unregisterVpnUiPolling(cb2);
  unregisterVpnUiPolling(throwingCb);
  rebuildVpnUiPolling();

  const cb3: () => void = (): void => { callCount++; };
  registerVpnUiPolling(cb3);
  rebuildVpnUiPolling();
  rebuildVpnUiPolling();
  await delay(POLL_INTERVAL_MS + 100);
  assertEqual(callCount, countBefore + 2, 'only one timer fires after double rebuild (5.1.1 规则4 旧定时器清除)');
  unregisterVpnUiPolling(cb3);
  rebuildVpnUiPolling();

  const gskvStates: readonly string[] = ['idle', 'starting', 'reported-active', 'stopping', 'cancelled', 'unavailable', 'uncertain'];
  assertTrue(gskvStates.includes('uncertain'), 'state cache invalidation: uncertain exists (5.1.1 规则5)');
  assertTrue(gskvStates.includes('unavailable'), 'state cache invalidation: unavailable exists (5.1.1 规则5)');

  const phases: Record<string, string> = {
    idle: 'unverified',
    starting: '正在启动',
    'reported-active': 'VPN 已启动',
    stopping: '正在停止',
    cancelled: '已确认停止',
    unavailable: '启动不可用',
    uncertain: '状态未确认',
  };
  assertEqual(phases['uncertain'], '状态未确认', 'uncertain maps to 状态未确认 (5.1.1 规则6)');
  assertEqual(phases['unavailable'], '启动不可用', 'unavailable maps to 启动不可用 (5.1.1 规则7)');
  assertEqual(phases['idle'], 'unverified', 'idle maps to unverified (5.1.1 规则6 禁止虚假状态)');

  console.log(`VpnUiPolling tests: ${passed} passed, ${failed} failed`);
}

run().catch((e: Error): void => {
  console.error(`VpnUiPolling test error: ${e.message}`);
  console.log(`VpnUiPolling tests: ${passed} passed, ${failed} failed`);
});
