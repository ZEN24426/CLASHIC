import { validVpnRequestId } from './VpnControlProtocol.ts';

export const NODE_SNAPSHOT = 1;
export const NODE_PROBE = 2;
export const NODE_SELECT = 3;
export const NODE_AUTOMATIC = 4;
export const NODE_PROBE_ALL = 5;
export const NODE_UNTESTED = -1;
export const NODE_UNREACHABLE = -2;
export const NODE_DISABLED = -3;
export const NODE_SELECTION_KEY = 'Clashic default proxy';
export const MAX_NODE_COUNT = 1000;
export const NODE_REQUEST_WINDOW_MS = 8000;
export const NODE_BATCH_RESULT_WINDOW_MS = 30000;
export const NODE_BATCH_PROBE_TIMEOUT_MS = 3000;

export interface NodeRequest {
  session: string;
  profile: string;
  id: string;
  operation: number;
  index: number;
  expires: number;
}

export interface NodeSnapshot {
  effective: number;
  manual: number;
  delays: number[];
  selectable: string;
  startupPending?: boolean;
}

export interface NodeStatus extends NodeSnapshot {
  session: string;
  profile: string;
  request: string;
  result: number;
}

/** Compare validated telemetry for the same profile, independently of acknowledgement. */
export function sameNodeTelemetry(previous: NodeSnapshot, next: NodeSnapshot): boolean {
  return previous.effective === next.effective && previous.manual === next.manual &&
    (previous.startupPending === true) === (next.startupPending === true) &&
    sameNodeReadings(previous, next);
}

export function sameNodeReadings(previous: NodeSnapshot, next: NodeSnapshot): boolean {
  return previous.selectable === next.selectable && previous.delays.length === next.delays.length &&
    previous.delays.every((delay: number, index: number): boolean => delay === next.delays[index]);
}

interface NativeNode {
  name: string;
  status: string;
  delayMs: number;
  selectable: boolean;
}

interface NativeSnapshot {
  effective: string;
  manual: string;
  nodes: NativeNode[];
  startupPending?: boolean;
}

export function validNodeProfile(value: unknown): value is string {
  return typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
}

function validIndex(index: number, count: number, allowNone: boolean): boolean {
  return Number.isSafeInteger(index) && index >= (allowNone ? -1 : 0) && index < count;
}

export function validNodeRequest(value: NodeRequest): boolean {
  return !!value && typeof value === 'object' && !Array.isArray(value) && Object.keys(value).length === 6 &&
    validVpnRequestId(value.session) && validNodeProfile(value.profile) && validVpnRequestId(value.id) &&
    Number.isSafeInteger(value.expires) && value.expires > 0 &&
    (((value.operation === NODE_AUTOMATIC || value.operation === NODE_PROBE_ALL) && value.index === -1) ||
      ((value.operation === NODE_SELECT || value.operation === NODE_PROBE) && validIndex(value.index, MAX_NODE_COUNT, false)));
}

export function validNodeStatus(value: NodeStatus): boolean {
  return !!value && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).length === (value.startupPending === undefined ? 8 : 9) &&
    (value.startupPending === undefined || typeof value.startupPending === 'boolean') &&
    validVpnRequestId(value.session) && validNodeProfile(value.profile) &&
    (value.request === '' ? value.result === 0 : validVpnRequestId(value.request) &&
      (value.result === 1 || value.result === 2 || value.result === 3)) &&
    Array.isArray(value.delays) && value.delays.length > 0 && value.delays.length <= MAX_NODE_COUNT &&
    value.delays.every((delay: number): boolean => Number.isSafeInteger(delay) && delay >= NODE_DISABLED && delay <= 65535) &&
    typeof value.selectable === 'string' && value.selectable.length === value.delays.length && /^[01]+$/.test(value.selectable) &&
    validIndex(value.effective, value.delays.length, true) && validIndex(value.manual, value.delays.length, true);
}

export function parseNodeRequest(text: string): NodeRequest | undefined {
  if (typeof text !== 'string' || text.length > 256) return undefined;
  try {
    const value = JSON.parse(text) as NodeRequest;
    return validNodeRequest(value) ? value : undefined;
  } catch (_) { return undefined; }
}

export function parseNodeStatus(text: string): NodeStatus | undefined {
  if (typeof text !== 'string' || text.length > 7500) return undefined;
  try {
    const value = JSON.parse(text) as NodeStatus;
    return validNodeStatus(value) ? value : undefined;
  } catch (_) { return undefined; }
}

/** Bind names to the exact profile order once per extension session. */
export function indexNativeNodeRoster(names: string[]): Map<string, number> | undefined {
  if (names.length === 0 || names.length > MAX_NODE_COUNT) return undefined;
  const indexes = new Map<string, number>();
  for (let i = 0; i < names.length; i++) indexes.set(names[i], i);
  return indexes.size === names.length ? indexes : undefined;
}

/** Convert the native reply to the index-only cross-process journal format. */
export function parseNativeNodeSnapshot(text: string, indexes: Map<string, number>): NodeSnapshot | undefined {
  const count = indexes.size;
  if (text.length > 1024 * 1024 || count === 0 || count > MAX_NODE_COUNT) return undefined;
  try {
    const value = JSON.parse(text) as NativeSnapshot;
    if (!value || typeof value.effective !== 'string' || typeof value.manual !== 'string' ||
      (value.startupPending !== undefined && typeof value.startupPending !== 'boolean') ||
      !Array.isArray(value.nodes) || value.nodes.length > count) return undefined;
    const effective = value.effective === '' ? -1 : indexes.get(value.effective);
    const manual = value.manual === '' ? -1 : indexes.get(value.manual);
    if (effective === undefined || manual === undefined) return undefined;
    const delays = new Array<number>(count).fill(NODE_UNTESTED);
    const selectable = new Array<string>(count).fill('0');
    const seen = new Uint8Array(count);
    for (const node of value.nodes) {
      if (!node || typeof node.name !== 'string' || typeof node.selectable !== 'boolean' ||
        !Number.isSafeInteger(node.delayMs) || node.delayMs < 0 || node.delayMs > 65535) return undefined;
      const index = indexes.get(node.name);
      if (index === undefined || seen[index] !== 0) return undefined;
      seen[index] = 1;
      switch (node.status) {
        case 'measured': delays[index] = node.delayMs; break;
        case 'unreachable': delays[index] = NODE_UNREACHABLE; break;
        case 'disabled': delays[index] = NODE_DISABLED; break;
        case 'untested': break;
        default: return undefined;
      }
      if (node.selectable && node.status !== 'disabled') selectable[index] = '1';
    }
    const snapshot: NodeSnapshot = { effective, manual, delays, selectable: selectable.join('') };
    if (value.startupPending !== undefined) snapshot.startupPending = value.startupPending;
    return snapshot;
  } catch (_) { return undefined; }
}
