import { common } from '@kit.AbilityKit';
import { commonEventManager } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { VpnControlCommand, VpnControlStatus, parseVpnCommand, parseVpnStatus, validVpnCommand, validVpnRequestId,
  validVpnStatus } from './VpnControlProtocol';
import { NodeRequest, NodeStatus, parseNodeRequest, parseNodeStatus, validNodeRequest, validNodeStatus } from './NodeRuntimeProtocol';

const STORE = 'clashic_vpn_control_gskv_v1';
const COMMAND = 'command_v1';
const STATUS = 'status_v1';
const NODE_REQUEST = 'node_request_v1';
const NODE_STATUS = 'node_status_v1';
const EVENT = '.VPN_CONTROL_V1';
const ACTIVE_QUERY = '.VPN_ACTIVE_QUERY_V1';
const ACTIVE_REPLY = '.VPN_ACTIVE_REPLY_V1';
const ACTIVE_PROBE_TIMEOUT_MS = 2000;
let journalTail: Promise<void> = Promise.resolve();

function bundle(context: common.Context): string {
  const name = context.getApplicationContext().applicationInfo.name;
  if (!name || name.length > 255) throw new Error('VPN control unavailable');
  return name;
}
async function store(context: common.Context): Promise<preferences.Preferences> {
  if (!preferences.isStorageTypeSupported(preferences.StorageType.GSKV)) throw new Error('VPN control unavailable');
  const options: preferences.Options = { name: STORE, storageType: preferences.StorageType.GSKV };
  // GSKV change notifications were not delivered to a long-lived extension
  // instance (device evidence 2026-11-27: a UI-written stop command was never
  // observed by the running extension, while a fresh instance saw current
  // data). Drop the in-process cached instance so every access pulls the
  // current service state.
  await preferences.removePreferencesFromCache(context.getApplicationContext(), options);
  return await preferences.getPreferences(context.getApplicationContext(), options);
}

/** Keep another read or write from evicting a Preferences instance while a
 * journal operation still uses it. Each process still reopens the GSKV store
 * to see the other writer's updates. Callbacks only use the supplied handle. */
function withJournal<T>(context: common.Context, use: (value: preferences.Preferences) => Promise<T>): Promise<T> {
  const task = journalTail.then(async (): Promise<T> => use(await store(context)));
  journalTail = task.then((): void => {}, (): void => {});
  return task;
}

export async function readVpnCommand(context: common.Context): Promise<VpnControlCommand | undefined> {
  return await withJournal(context, async (p: preferences.Preferences): Promise<VpnControlCommand | undefined> => {
    if (!await p.has(COMMAND)) return undefined;
    const value = await p.get(COMMAND, '');
    if (typeof value !== 'string') throw new Error('VPN control unavailable');
    const parsed = parseVpnCommand(value);
    if (parsed === undefined) throw new Error('VPN control unavailable');
    return parsed;
  });
}
export async function writeVpnCommand(context: common.Context, value: VpnControlCommand): Promise<void> {
  if (!validVpnCommand(value)) throw new Error('VPN control unavailable');
  const canonical: VpnControlCommand = { version: 2, id: value.id, action: value.action,
    groupIndex: value.groupIndex, timeoutMs: value.timeoutMs, listenerConsent: value.listenerConsent };
  await withJournal(context, (p: preferences.Preferences): Promise<void> => p.put(COMMAND, JSON.stringify(canonical)));
}
export async function readVpnStatus(context: common.Context): Promise<VpnControlStatus | undefined> {
  return await withJournal(context, async (p: preferences.Preferences): Promise<VpnControlStatus | undefined> => {
    if (!await p.has(STATUS)) return undefined;
    const value = await p.get(STATUS, '');
    if (typeof value !== 'string') throw new Error('VPN control unavailable');
    const parsed = parseVpnStatus(value);
    if (parsed === undefined) throw new Error('VPN control unavailable');
    return parsed;
  });
}
export async function writeVpnStatus(context: common.Context, value: VpnControlStatus): Promise<void> {
  if (!validVpnStatus(value)) throw new Error('VPN control unavailable');
  const canonical: VpnControlStatus = { version: 1, id: value.id, phase: value.phase };
  await withJournal(context, (p: preferences.Preferences): Promise<void> => p.put(STATUS, JSON.stringify(canonical)));
}

export async function readNodeRequest(context: common.Context): Promise<NodeRequest | undefined> {
  return await withJournal(context, async (p: preferences.Preferences): Promise<NodeRequest | undefined> => {
    if (!await p.has(NODE_REQUEST)) return undefined;
    const value = await p.get(NODE_REQUEST, '');
    return typeof value === 'string' ? parseNodeRequest(value) : undefined;
  });
}

export async function writeNodeRequest(context: common.Context, value: NodeRequest): Promise<void> {
  if (!validNodeRequest(value)) throw new Error('node request unavailable');
  await withJournal(context, (p: preferences.Preferences): Promise<void> => p.put(NODE_REQUEST, JSON.stringify(value)));
}

export async function readNodeStatus(context: common.Context): Promise<NodeStatus | undefined> {
  return await withJournal(context, async (p: preferences.Preferences): Promise<NodeStatus | undefined> => {
    if (!await p.has(NODE_STATUS)) return undefined;
    const value = await p.get(NODE_STATUS, '');
    return typeof value === 'string' ? parseNodeStatus(value) : undefined;
  });
}

export async function writeNodeStatus(context: common.Context, value: NodeStatus): Promise<void> {
  if (!validNodeStatus(value)) throw new Error('node status unavailable');
  await withJournal(context, (p: preferences.Preferences): Promise<void> => p.put(NODE_STATUS, JSON.stringify(value)));
}
function publishVpnEvent(name: string, suffix: string, payload?: string): Promise<void> {
  return new Promise<void>((resolve: () => void, reject: (error: Error) => void): void => {
    try {
      const options: commonEventManager.CommonEventPublishData = { bundleName: name };
      if (payload !== undefined) options.data = payload;
      commonEventManager.publish(name + suffix, options, (error): void => {
        if (error) reject(new Error('VPN control unavailable')); else resolve();
      });
    } catch (_) { reject(new Error('VPN control unavailable')); }
  });
}

/** The request ID scopes early cancellation. The command remains in GSKV. */
export async function signalVpnCommand(context: common.Context, id: string): Promise<void> {
  if (!validVpnRequestId(id)) throw new Error('VPN control unavailable');
  await publishVpnEvent(bundle(context), EVENT, id);
}

function detachVpnEvents(subscriber: commonEventManager.CommonEventSubscriber): void {
  try { commonEventManager.unsubscribe(subscriber); } catch (_) { /* best effort platform cleanup */ }
}

/** Prove that the extension for this bundle owns the old ID now. Subscription,
 * event delivery and the reply all share one deadline. */
export function probeVpnActiveSession(context: common.Context, id: string, nonce: string): Promise<boolean> {
  if (!validVpnRequestId(id) || !validVpnRequestId(nonce)) return Promise.resolve(false);
  const name = bundle(context);
  const reply = name + ACTIVE_REPLY;
  const query = id + '.' + nonce;
  return new Promise<boolean>((resolve: (matched: boolean) => void): void => {
    let subscriber: commonEventManager.CommonEventSubscriber | undefined;
    let finished = false;
    const finish = (matched: boolean): void => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      if (subscriber !== undefined) detachVpnEvents(subscriber);
      resolve(matched);
    };
    const timer = setTimeout((): void => finish(false), ACTIVE_PROBE_TIMEOUT_MS);
    const setup = async (): Promise<void> => {
      const pending = await commonEventManager.createSubscriber({ events: [reply], publisherBundleName: name });
      if (finished) { detachVpnEvents(pending); return; }
      subscriber = pending;
      await commonEventManager.subscribeToEvent(pending, (event: commonEventManager.CommonEventData): void => {
        if (event.event === reply && event.data === query) finish(true);
      });
      if (finished) { detachVpnEvents(pending); return; }
      await publishVpnEvent(name, ACTIVE_QUERY, query);
    };
    void setup().catch((): void => finish(false));
  });
}

export async function subscribeVpnCommands(context: common.Context, hint: (id: string | undefined) => void,
  activeSessionId: () => string | undefined): Promise<() => void> {
  const name = bundle(context);
  const stop = name + EVENT;
  const query = name + ACTIVE_QUERY;
  const subscriber = await commonEventManager.createSubscriber({ events: [stop, query], publisherBundleName: name });
  try {
    await commonEventManager.subscribeToEvent(subscriber, (data: commonEventManager.CommonEventData): void => {
      const payload = data.data;
      if (data.event === stop) {
        hint(validVpnRequestId(payload) ? payload : undefined);
        return;
      }
      if (data.event !== query || typeof payload !== 'string' || payload.length !== 65 || payload[32] !== '.') return;
      const id = payload.slice(0, 32);
      if (!validVpnRequestId(id) || !validVpnRequestId(payload.slice(33)) || activeSessionId() !== id) return;
      void publishVpnEvent(name, ACTIVE_REPLY, payload).catch((): void => {});
    });
  } catch (_) { detachVpnEvents(subscriber); throw new Error('VPN control unavailable'); }
  return (): void => detachVpnEvents(subscriber);
}
