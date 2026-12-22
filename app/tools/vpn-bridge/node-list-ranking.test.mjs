import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';

const source = readFileSync(new URL('../../entry/src/main/ets/pages/ClashicNodes.ets', import.meta.url), 'utf8');
const helpers = source.slice(source.indexOf('  private measuredDelay('), source.indexOf('  private canTest('));
const code = stripTypeScriptTypes(`class Page { ${helpers} }`);
const Page = new Function(`${code}\nreturn Page;`)();

test('a measured node outside the active policy group follows every selectable measured node', () => {
  const readings = [
    { id: 'other-group', state: 'measured', delayMs: 1, selectable: false },
    { id: 'first', state: 'measured', delayMs: 7, selectable: true },
    { id: 'untested', state: 'untested', selectable: false },
    { id: 'second', state: 'measured', delayMs: 7, selectable: true },
    { id: 'unreachable', state: 'unreachable', selectable: false },
    { id: 'off', state: 'disabled', selectable: false }
  ];
  const page = Object.assign(new Page(), {
    groups: [{ label: 'Region', enabled: true, nodes: readings.map(({ id }) => ({ id, name: id })) }],
    nodeReadings: readings, readingsByNode: new Map(), activeNodeConfirmed: true,
    latencyLimit: 10, selectionAllowed: true, pendingNodeId: '', pendingTestNodeId: ''
  });
  const order = () => page.rankedNodes().map(row => row.node.id);
  assert.deepEqual(order(), ['first', 'second', 'other-group', 'untested', 'unreachable', 'off']);
  assert.equal(page.selectionLabel('other-group', true), '当前不可选');
  page.latencyLimit = 1;
  assert.deepEqual(order(), ['first']);
  page.activeNodeConfirmed = false;
  assert.deepEqual(order(), ['other-group']);
});
