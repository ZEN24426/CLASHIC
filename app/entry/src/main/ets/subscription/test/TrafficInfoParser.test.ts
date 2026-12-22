import { TrafficInfoParser } from '../TrafficInfoParser';

let passed: number = 0;
let failed: number = 0;

function assertEqual<T>(actual: T, expected: T, label: string): void {
  if (actual === expected) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected ${expected}, got ${actual}`); }
}

function assertUndefined(actual: unknown, label: string): void {
  if (actual === undefined) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected undefined, got ${actual}`); }
}

const parser: TrafficInfoParser = new TrafficInfoParser();

const valid = parser.parse('upload=100; download=50; total=1000; expire=1700000000');
if (valid !== undefined) {
  assertEqual(valid.upload, 100, 'upload');
  assertEqual(valid.download, 50, 'download');
  assertEqual(valid.total, 1000, 'total');
  assertEqual(valid.expire, 1700000000, 'expire');
  assertEqual(valid.available, true, 'available');
} else { failed++; console.error('FAIL: valid header returned undefined'); }

assertUndefined(parser.parse(undefined), 'undefined header');
assertUndefined(parser.parse(''), 'empty header');
assertUndefined(parser.parse('upload=100; download=50; total=1000'), 'missing expire');
assertUndefined(parser.parse('upload=abc; download=50; total=1000; expire=1700000000'), 'non-numeric upload');
assertUndefined(parser.parse('upload=-1; download=50; total=1000; expire=1700000000'), 'negative upload');
assertUndefined(parser.parse('upload=100; download=50; total=1000; expire=abc'), 'non-numeric expire');
assertUndefined(parser.parse('garbage'), 'garbage header');
assertUndefined(parser.parse('upload=100; download=50; total=1000; expire=1700000000; extra=1'), 'extra field ignored');

const zero = parser.parse('upload=0; download=0; total=0; expire=0');
if (zero !== undefined) {
  assertEqual(zero.available, true, 'zero values available');
} else { failed++; console.error('FAIL: zero values returned undefined'); }

console.log(`TrafficInfoParser tests: ${passed} passed, ${failed} failed`);
