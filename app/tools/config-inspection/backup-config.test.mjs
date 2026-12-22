import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

test('vault path exclusions cover application and entry files in supported backup levels', async () => {
  const config = JSON.parse(await readFile(new URL('../../entry/src/main/resources/base/profile/backup_config.json', import.meta.url), 'utf8'));
  assert.equal(config.allowToBackupRestore,true);
  assert.equal(config.includes,undefined);
  for (const level of ['el1','el2','el5']) {
    for (const base of ['base/files','base/haps/entry/files']) {
      assert.ok(config.excludes.includes(`data/storage/${level}/${base}/clashic-vault/`));
    }
  }
});
