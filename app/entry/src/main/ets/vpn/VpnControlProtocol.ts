/** Only fixed classifications and request metadata are shared between app
 * processes. No configuration, node name, address or credential is stored. */
export interface VpnControlCommand {
  version: 2;
  id: string;
  action: 'start' | 'stop';
  groupIndex: number;
  timeoutMs: number;
  /** Immutable user choice; dispatch still requires durable generation proof. */
  listenerConsent: boolean;
}
export type VpnControlPhase = 'starting' | 'active' | 'cancelled' | 'unavailable' | 'uncertain';
export interface VpnControlStatus { version: 1; id: string; phase: VpnControlPhase; }

export function validVpnRequestId(value: unknown): value is string {
  return typeof value === 'string' && /^[a-f0-9]{32}$/.test(value);
}
export function validVpnCommand(value: VpnControlCommand): boolean {
  return !!value && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).length === 6 && value.version === 2 && validVpnRequestId(value.id) &&
    (value.action === 'start' || value.action === 'stop') && Number.isSafeInteger(value.groupIndex) &&
    value.groupIndex >= 0 && value.groupIndex <= 255 && Number.isSafeInteger(value.timeoutMs) &&
    value.timeoutMs >= 1 && value.timeoutMs <= 60000 && typeof value.listenerConsent === 'boolean';
}
export function validVpnStatus(value: VpnControlStatus): boolean {
  return !!value && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).length === 3 && value.version === 1 && validVpnRequestId(value.id) &&
    (value.phase === 'starting' || value.phase === 'active' || value.phase === 'cancelled' ||
      value.phase === 'unavailable' || value.phase === 'uncertain');
}
/** Reject duplicate keys, alternate spellings and unbounded input. */
export function parseVpnCommand(text: string): VpnControlCommand | undefined {
  if (typeof text !== 'string' || text.length === 0 || text.length > 256) return undefined;
  try {
    const raw = JSON.parse(text) as VpnControlCommand;
    // Preserve an existing canonical v1 journal without changing it on disk.
    // Old records never authorized a listener override.
    if (raw && raw.version as number === 1) {
      const legacy = raw as unknown as { version: number; id: string; action: 'start' | 'stop'; groupIndex: number; timeoutMs: number };
      const canonicalLegacy = { version: 1, id: legacy.id, action: legacy.action,
        groupIndex: legacy.groupIndex, timeoutMs: legacy.timeoutMs };
      if (Object.keys(legacy).length !== 5 || JSON.stringify(canonicalLegacy) !== text) return undefined;
      const migrated: VpnControlCommand = { version: 2, id: legacy.id, action: legacy.action,
        groupIndex: legacy.groupIndex, timeoutMs: legacy.timeoutMs, listenerConsent: false };
      return validVpnCommand(migrated) ? migrated : undefined;
    }
    if (!validVpnCommand(raw)) return undefined;
    const canonical: VpnControlCommand = { version: 2, id: raw.id, action: raw.action,
      groupIndex: raw.groupIndex, timeoutMs: raw.timeoutMs, listenerConsent: raw.listenerConsent };
    return JSON.stringify(canonical) === text ? canonical : undefined;
  } catch (_) { return undefined; }
}
export function parseVpnStatus(text: string): VpnControlStatus | undefined {
  if (typeof text !== 'string' || text.length === 0 || text.length > 160) return undefined;
  try {
    const raw = JSON.parse(text) as VpnControlStatus;
    if (!validVpnStatus(raw)) return undefined;
    const canonical: VpnControlStatus = { version: 1, id: raw.id, phase: raw.phase };
    return JSON.stringify(canonical) === text ? canonical : undefined;
  } catch (_) { return undefined; }
}
