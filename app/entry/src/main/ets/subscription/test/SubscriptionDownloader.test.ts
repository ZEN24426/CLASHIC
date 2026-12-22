import { TrafficInfoParser } from '../TrafficInfoParser';
import { SubscriptionDownloader } from '../SubscriptionDownloader';

let passed: number = 0;
let failed: number = 0;

function assertEqual(actual: unknown, expected: unknown, label: string): void {
  if (actual === expected) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected ${expected}, got ${actual}`); }
}

const parser: TrafficInfoParser = new TrafficInfoParser();
const downloader: SubscriptionDownloader = new SubscriptionDownloader(parser);

assertEqual(downloader instanceof SubscriptionDownloader, true, 'downloader constructed');

console.log(`SubscriptionDownloader tests: ${passed} passed, ${failed} failed`);
