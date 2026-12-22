import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { checkedUrl } from '../../entry/src/main/ets/subscription/SubscriptionMigration.ts';

// This is a small offline compatibility corpus, not an exhaustive IDNA test.
// Node's URL here is an oracle fixture, not the HarmonyOS implementation.
const corpus = JSON.parse(readFileSync(new URL('./idna-corpus.json', import.meta.url), 'utf8'));
const parser = { parse(value, base) { return new URL(value, base); } };

test('WHATWG reference and policy agree with the selected IDN safety corpus', () => {
  for (const item of corpus) {
    if (item.invalid) {
      assert.throws(() => checkedUrl(item.url, parser), undefined, item.url);
    } else {
      const value = checkedUrl(item.url, parser);
      assert.equal(value.hostname, item.hostname, item.url);
      assert.equal(value.origin, `https://${item.hostname}`, item.url);
      assert.equal(value.href, `https://${item.hostname}/`, item.url);
    }
  }
});
