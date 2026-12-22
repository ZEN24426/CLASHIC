import { test } from 'node:test';
import assert from 'node:assert/strict';
import { NO_HEALTH_GROUP, healthGroupOf, validInspection } from '../../entry/src/main/ets/subscription/InspectionShape.ts';

/** Consistent fixed contract: two proxies, one url-test group, two MATCH rules,
 * no providers. Indices mirror the core's category layout. */
function counts() {
  const c = new Array(70).fill(0);
  c[0] = 2; c[1] = 1; c[2] = 2; c[3] = 1; c[28] = 1; c[40] = 2;
  return c;
}

test('accepts an index only for a complete result with a health-check group', () => {
  const value = { code: 7, counts: counts(), health: 0 };
  assert.equal(validInspection(value), true);
  assert.equal(healthGroupOf(value), 0);
});

test('accepts a document without a health-check group as no index', () => {
  const c = counts();
  c[1] = 0; c[28] = 0; c[40] = 2;
  const value = { code: 7, counts: c, health: NO_HEALTH_GROUP };
  assert.equal(validInspection(value), true);
  assert.equal(healthGroupOf(value), NO_HEALTH_GROUP);
});

test('rejects an index the core did not report', () => {
  const without = { code: 7, counts: counts() };
  assert.equal(validInspection(without), false);
  assert.equal(healthGroupOf(without), NO_HEALTH_GROUP);
});

test('rejects an index that contradicts the group type counts', () => {
  const noGroups = { code: 7, counts: (() => { const c = counts(); c[28] = 0; return c; })(), health: 0 };
  assert.equal(validInspection(noGroups), false);
  assert.equal(healthGroupOf(noGroups), NO_HEALTH_GROUP);
});

test('rejects an index outside the ABI range or reported for another code', () => {
  for (const [code, health] of [[7, 256], [7, -2], [3, 0], [4, 1], [0, 0]]) {
    const value = { code, counts: counts(), health };
    assert.equal(validInspection(value), false, `code ${code} health ${health}`);
    assert.equal(healthGroupOf(value), NO_HEALTH_GROUP);
  }
});

test('keeps the seventy-count structural contract', () => {
  const short = { code: 7, counts: counts().slice(0, 69), health: -1 };
  assert.equal(validInspection(short), false);
  const outOfRange = { code: 7, counts: (() => { const c = counts(); c[0] = 10001; return c; })(), health: NO_HEALTH_GROUP };
  assert.equal(validInspection(outOfRange), false);
  const brokenSum = { code: 7, counts: (() => { const c = counts(); c[1] = 3; return c; })(), health: NO_HEALTH_GROUP };
  assert.equal(validInspection(brokenSum), false);
});

test('a rejected structure never carries an index even when one is present', () => {
  const value = { code: 3, counts: counts(), health: NO_HEALTH_GROUP };
  assert.equal(validInspection(value), true);
  assert.equal(healthGroupOf(value), NO_HEALTH_GROUP);
});
