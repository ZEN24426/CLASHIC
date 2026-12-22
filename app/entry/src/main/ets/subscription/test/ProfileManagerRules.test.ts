import { ProfileManager } from '../ProfileManager';
import { ProfileRegistry } from '../ProfileRegistry';
import { ConfigInspectionWorkflow } from '../ConfigInspectionWorkflow';
import type { VpnPanelClient } from '../../vpn/VpnPanelController';
import type { VpnControlClientState } from '../../vpn/VpnControlClient';
import { common } from '@kit.AbilityKit';
import { MAX_SAVED_PROFILE_BYTES } from '../../vault/VaultTransaction';
import type { SubscriptionProfile, TrafficInfo } from '../ProfileModel';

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

const VPN_CONNECTED_STATES: readonly string[] = ['starting', 'reported-active', 'stopping'];

function isVpnConnected(state: string): boolean {
  return VPN_CONNECTED_STATES.includes(state);
}

function makeClient(state: VpnControlClientState): VpnPanelClient {
  return {
    state,
    currentId: undefined,
    reset: (): boolean => true,
    stop: async (): Promise<VpnControlClientState> => state,
    refresh: async (): Promise<VpnControlClientState> => state,
  };
}

assertTrue(isVpnConnected('starting') === true, 'starting is connected');
assertTrue(isVpnConnected('reported-active') === true, 'reported-active is connected');
assertTrue(isVpnConnected('stopping') === true, 'stopping is connected');
assertTrue(isVpnConnected('idle') === false, 'idle not connected');
assertTrue(isVpnConnected('cancelled') === false, 'cancelled not connected');
assertTrue(isVpnConnected('unavailable') === false, 'unavailable not connected');
assertTrue(isVpnConnected('uncertain') === false, 'uncertain not connected');

async function run(): Promise<void> {
  const dummyContext: common.Context = {} as unknown as common.Context;
  const registry: ProfileRegistry = new ProfileRegistry('/data/test', dummyContext);
  const inspection: ConfigInspectionWorkflow = new ConfigInspectionWorkflow();

  const managerConnected: ProfileManager = new ProfileManager(registry, makeClient('starting'), inspection);
  const managerIdle: ProfileManager = new ProfileManager(registry, makeClient('idle'), inspection);

  assertTrue(typeof managerConnected.importConfig === 'function', 'importConfig exists (规则9)');
  assertTrue(typeof managerConnected.switchActive === 'function', 'switchActive exists');
  assertTrue(typeof managerConnected.deleteConfig === 'function', 'deleteConfig exists');
  assertTrue(typeof managerConnected.listConfigs === 'function', 'listConfigs exists');
  assertTrue(typeof managerConnected.getActiveConfig === 'function', 'getActiveConfig exists');
  assertTrue(typeof managerConnected.getContent === 'function', 'getContent exists');
  assertTrue(typeof managerConnected.refreshTraffic === 'function', 'refreshTraffic exists');

  for (const state of VPN_CONNECTED_STATES) {
    const m: ProfileManager = new ProfileManager(registry, makeClient(state as VpnControlClientState), inspection);
    const result = await m.switchActive('any-id');
    assertEqual(result.status, 'vpn-connected', `switchActive ${state} rejected (规则5b)`);
  }

  const idleStates: readonly VpnControlClientState[] = ['idle', 'cancelled', 'unavailable', 'uncertain'];
  for (const state of idleStates) {
    const m: ProfileManager = new ProfileManager(registry, makeClient(state), inspection);
    const result = await m.switchActive('invalid-id');
    assertEqual(result.status, 'not-found', `switchActive ${state} invalid id not-found (规则5a)`);
  }

  const deleteResult = await managerIdle.deleteConfig('invalid-id');
  assertEqual(deleteResult.status, 'not-found', 'deleteConfig invalid id not-found (规则6)');

  const emptyContent: Uint8Array = new Uint8Array(0);
  const emptyResult = await managerIdle.importConfig(emptyContent, 'https://example.com', 'direct', 'test', undefined);
  assertEqual(emptyResult.status, 'invalid-content', 'importConfig empty content invalid-content (规则9)');

  const tooLarge: Uint8Array = new Uint8Array(MAX_SAVED_PROFILE_BYTES + 1);
  tooLarge.fill(1);
  const largeResult = await managerIdle.importConfig(tooLarge, 'https://example.com', 'direct', 'test', undefined);
  assertEqual(largeResult.status, 'too-large', 'importConfig too-large rejected (规则9)');

  const managerNames: string[] = Object.getOwnPropertyNames(ProfileManager.prototype)
    .filter((name: string): boolean => name !== 'constructor');
  assertEqual(managerNames.includes('overwrite'), false, 'no overwrite method (规则10 禁止静默覆盖)');
  assertEqual(managerNames.includes('replace'), false, 'no replace method (规则10)');
  assertEqual(managerNames.includes('saveExisting'), false, 'no saveExisting method (规则10)');
  assertEqual(managerNames.includes('updateContent'), false, 'no updateContent method (规则10)');
  assertTrue(managerNames.includes('importConfig'), 'importConfig is the only import path (规则10)');

  const traffic: TrafficInfo = { upload: 100, download: 50, total: 1000, expire: 1700000000, fetchedAt: Date.now(), available: true };
  const refreshResult: boolean = await managerIdle.refreshTraffic('invalid-id', traffic);
  assertFalse(refreshResult, 'refreshTraffic invalid id returns false (5.3.1 规则4)');

  const listResult = await managerIdle.listConfigs();
  assertTrue(Array.isArray(listResult), 'listConfigs returns array (4.4 规则3)');

  const activeResult = await managerIdle.getActiveConfig();
  assertEqual(activeResult, undefined, 'getActiveConfig empty returns undefined (5.2.3 异常4)');

  const getContentResult = await managerIdle.getContent('invalid-id');
  assertEqual(getContentResult, undefined, 'getContent invalid returns undefined');

  console.log(`ProfileManager rule tests: ${passed} passed, ${failed} failed`);
}

run().catch((e: Error): void => {
  console.error(`ProfileManager test error: ${e.message}`);
  console.log(`ProfileManager rule tests: ${passed} passed, ${failed} failed`);
});
