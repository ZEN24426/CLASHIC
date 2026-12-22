import type { TrafficInfo } from './ProfileModel';

const TRAFFIC_FIELDS: readonly string[] = ['upload', 'download', 'total', 'expire'];

function parseNonNegativeInteger(value: string): number | undefined {
  if (!/^\d+$/.test(value)) return undefined;
  const n = Number(value);
  if (!Number.isSafeInteger(n) || n < 0) return undefined;
  return n;
}

/** Providers send very different subscription-userinfo headers: some omit
 * expire or total, some append unknown keys or non key=value segments. Parse
 * every recognizable field, default the rest to 0 (0 means unknown) and keep
 * the result usable instead of discarding it when one field is missing. */
export class TrafficInfoParser {
  parse(headerValue: string | undefined): TrafficInfo | undefined {
    if (headerValue === undefined || headerValue.length === 0) return undefined;
    const fields: Record<string, number> = {};
    let recognized: number = 0;
    const segments = headerValue.split(';');
    for (const segment of segments) {
      const trimmed = segment.trim();
      if (trimmed.length === 0) continue;
      const eq = trimmed.indexOf('=');
      if (eq <= 0) continue;
      const key = trimmed.slice(0, eq).trim();
      const raw = trimmed.slice(eq + 1).trim();
      if (key.length === 0 || raw.length === 0) continue;
      if (!TRAFFIC_FIELDS.includes(key)) continue;
      const value = parseNonNegativeInteger(raw);
      if (value === undefined) continue;
      fields[key] = value;
      recognized++;
    }
    if (recognized === 0) return undefined;
    return {
      upload: fields['upload'] !== undefined ? fields['upload'] : 0,
      download: fields['download'] !== undefined ? fields['download'] : 0,
      total: fields['total'] !== undefined ? fields['total'] : 0,
      expire: fields['expire'] !== undefined ? fields['expire'] : 0,
      fetchedAt: Date.now(),
      available: true
    };
  }
}
