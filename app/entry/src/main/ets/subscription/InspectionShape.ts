import type { InspectionResult } from './ConfigInspectionWorkflow';

/** Returned when the document offers no group a restricted health check can
 * target, and when the result itself is not the fixed structural contract. */
export const NO_HEALTH_GROUP: number = -1;

/** The offline check returns exactly seventy category counts plus one health
 * group index. The index is produced by the core from the controlled group set
 * in UTF-8 byte order; it is never derived from a node's region, a group name
 * or the position of a group in the document. A non-negative index is only
 * reported for a complete structural result whose group type counts prove a
 * health-checkable group exists. */
export function validInspection(value: InspectionResult): boolean {
  if (!value || !Number.isSafeInteger(value.code) || value.code < 0 || value.code > 7 ||
    !Array.isArray(value.counts) || value.counts.length !== 70) return false;
  const health: number | undefined = value.health;
  if (typeof health !== 'number' || !Number.isSafeInteger(health) ||
    health < NO_HEALTH_GROUP || health > 255) return false;
  const c = value.counts;
  if (!c.every((v: number): boolean => Number.isSafeInteger(v) && v >= 0 && v <= 10000)) return false;
  let ruleTotal = 0;
  for (let i = 32; i < 70; i++) ruleTotal += c[i];
  if (!(c[3] <= c[0] && c[7] + c[8] + c[9] + c[10] === c[5] &&
    c[11] + c[12] + c[13] + c[14] === c[5] && c[15] + c[16] + c[17] + c[18] === c[5] &&
    c[20] <= c[19] && c[21] <= c[19] && c[23] <= c[5] && c[24] + c[25] + c[26] === c[7] &&
    c[27] + c[28] + c[29] + c[30] + c[31] === c[1] && ruleTotal === c[2])) return false;
  const healthGroups = c[28] + c[29];
  if (health === NO_HEALTH_GROUP) return healthGroups === 0 || value.code !== 7;
  return value.code === 7 && healthGroups >= 1;
}

/** The index to send with a start request, or NO_HEALTH_GROUP when the result
 * cannot name a health-checkable group. Callers must not substitute their own
 * guess for a missing value. */
export function healthGroupOf(value: InspectionResult): number {
  if (!validInspection(value)) return NO_HEALTH_GROUP;
  const health: number | undefined = value.health;
  return typeof health === 'number' ? health : NO_HEALTH_GROUP;
}
