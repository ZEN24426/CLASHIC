import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readmeCandidates, findReadmeOrigins, discoverReadmeSites } from '../../entry/src/main/ets/subscription/ReadmeDiscovery.ts';

const parser = { parse(value) { return new URL(value); } };
const target = 'https://source.example.com/README.md';
const mirror = 'https://cdn.jsdelivr.net/gh/example/project@main/README.md';
const store = 'https://github.com/example/project';
const raw = 'https://raw.githubusercontent.com/example/project/main/README.md';
const cdns = (primary) => [primary, primary.replace('cdn.jsdelivr.net', 'fastly.jsdelivr.net'),
  primary.replace('cdn.jsdelivr.net', 'gcore.jsdelivr.net')];

test('resolves GitHub repository, file, directory and qualified raw URLs', () => {
  assert.deepEqual(readmeCandidates(' ' + store + '/ ', parser), [
    raw, ...cdns(mirror),
    'https://raw.githubusercontent.com/example/project/master/README.md',
    ...cdns('https://cdn.jsdelivr.net/gh/example/project@master/README.md')
  ]);
  assert.deepEqual(readmeCandidates(store + '/blob/release/docs/panels.md', parser), [
    'https://raw.githubusercontent.com/example/project/release/docs/panels.md',
    ...cdns('https://cdn.jsdelivr.net/gh/example/project@release/docs/panels.md')
  ]);
  assert.deepEqual(readmeCandidates(store + '/tree/release/docs/', parser), [
    'https://raw.githubusercontent.com/example/project/release/docs/README.md',
    ...cdns('https://cdn.jsdelivr.net/gh/example/project@release/docs/README.md')
  ]);
  assert.deepEqual(readmeCandidates(store + '/raw/main/README.md', parser), [raw, ...cdns(mirror)]);
  const qualified = 'https://raw.githubusercontent.com/example/project/refs/heads/main/README.md';
  assert.deepEqual(readmeCandidates(store + '/raw/refs/heads/main/README.md', parser), [qualified, ...cdns(mirror)]);
  assert.deepEqual(readmeCandidates(qualified, parser), [qualified, ...cdns(mirror)]);
  assert.deepEqual(readmeCandidates(raw, parser), [raw, ...cdns(mirror)]);
});

test('resolves Gitee and jsDelivr while retaining the exact direct HTTPS source', () => {
  const gitee = 'https://gitee.com/example/project';
  assert.deepEqual(readmeCandidates(gitee, parser), [gitee + '/raw/main/README.md', gitee + '/raw/master/README.md']);
  assert.deepEqual(readmeCandidates(gitee + '/blob/release/docs/Readme.md', parser), [gitee + '/raw/release/docs/Readme.md']);
  const pinned = 'https://fastly.jsdelivr.net/gh/example/project@main/README.md';
  assert.deepEqual(readmeCandidates(pinned, parser), [pinned, raw, mirror, cdns(mirror)[2]]);
  const cdnBase = 'https://cdn.jsdelivr.net/gh/example/project';
  assert.equal(readmeCandidates(cdnBase, parser)[0], cdnBase + '/README.md');
  assert.deepEqual(readmeCandidates(target, parser), [target]);
});

test('rejects incomplete, nonpublic or credential-bearing README sources', () => {
  for (const invalid of [
    'example/project', 'http://source.example.com/', 'https://wall.internal/README.md',
    'https://127.0.0.1/README.md', 'https://2130706433/README.md', 'https://[::1]/README.md',
    'https://user:password@source.example.com/README.md', 'https://@source.example.com/README.md',
    target + '?token=synthetic', target + '#intro', store + '/blob/main', store + '/issues',
    store + '/blob/main/a%2Fb.md', 'https://github.com/example'
  ]) {
    assert.deepEqual(readmeCandidates(invalid, parser), [], invalid);
  }
});

test('extracts unique HTTPS panel roots from mixed content and keeps names public', () => {
  const content = [
    'Portal: https://Panels.Example.COM/。',
    '[Panel B](https://backup.example.org)',
    '<a href="https://third.example.net:8443/">第三站</a>',
    'Repeated https://panels.example.com. and <https://backup.example.org/>',
    '![Badge](https://peeking-logo.example.com/)',
    '<img src="https://other-logo.example.com/">',
    '[![build](https://img.shields.io/example)](https://github.com/)',
    'https://discord.gg/ https://t.me/ https://www.facebook.com/ https://gitee.com/ https://cdn.jsdelivr.net/',
    'https://localhost/ https://panel.local/ https://router.internal/ https://127.1/ https://host.test/',
    'https://user:password@panel.example.com https://@empty.example.com https://0x7f000001/',
    'https://misleading.example.com(account)@other.example.org/',
    '[dot](https://oddball.example.com.) [IP](https://[::1]/)',
    'https://frag.example.com/#login https://search.example.com/?option=1 https://empty-query.example.com?',
    'https://bad-path.example.com/login https://normalize.example.com/login/.. https://backslash.example.com\\panel',
    'http://nested.example.com/#https://embedded.example.net/'
  ].join('\n');
  assert.deepEqual(findReadmeOrigins(content, parser), [
    'https://panels.example.com', 'https://backup.example.org', 'https://third.example.net:8443'
  ]);
});

test('caps extraction and concurrent probes', async () => {
  const content = Array.from({ length: 27 }, (_, i) => 'https://panel-' + i + '.example.org').join('\n');
  const origins = findReadmeOrigins(content, parser);
  assert.equal(origins.length, 16);
  let active = 0;
  let peak = 0;
  const sites = await discoverReadmeSites(target, parser, {
    async read() { return content; },
    async probe() {
      peak = Math.max(peak, ++active);
      await Promise.resolve();
      active--;
      return true;
    }
  });
  assert.equal(peak, 4);
  assert.equal(sites.length, origins.length);
  assert.deepEqual(new Set(sites.map(site => site.origin)), new Set(origins));
});

test('uses later usable mirrors and keeps unreachable panels after ranked successes', async () => {
  const attempted = [];
  const sites = await discoverReadmeSites(store, parser, {
    async read(url) {
      attempted.push(url);
      if (url === raw) throw Error('synthetic private transport detail');
      if (url === mirror) return 'First reachable mirror has no supported panel links.';
      if (!url.includes('/master/')) return null;
      return 'https://slow.example.com:8443/ https://broken.example.com/ https://fast.example.com/';
    },
    async probe(origin) {
      if (origin.includes('broken')) throw Error('synthetic private probe detail');
      if (origin.includes('slow')) await new Promise(resolve => setTimeout(resolve, 20));
      return true;
    }
  });
  assert.deepEqual(attempted, [raw, ...cdns(mirror), 'https://raw.githubusercontent.com/example/project/master/README.md']);
  assert.deepEqual(sites.map(site => site.host), ['fast.example.com', 'slow.example.com:8443', 'broken.example.com']);
  assert.ok(sites[0].latency >= 0 && sites[1].latency > sites[0].latency);
  assert.equal(sites[2].latency, -1);
});

test('starts equivalent mirror reads together and keeps source priority', async () => {
  const invoked = [];
  const primary = Promise.withResolvers();
  const started = Promise.withResolvers();
  const sites = discoverReadmeSites(store, parser, {
    async read(url) {
      invoked.push(url);
      if (url === raw) return null;
      if (url === mirror) return primary.promise;
      if (url === cdns(mirror)[2]) started.resolve();
      return 'https://fallback.example.org/';
    },
    async probe() { return true; }
  });
  try {
    await Promise.race([started.promise, new Promise(resolve => setImmediate(resolve))]);
    assert.deepEqual(invoked, [raw, ...cdns(mirror)]);
  } finally {
    primary.resolve('https://preferred.example.org/');
  }
  assert.deepEqual((await sites).map(site => site.host), ['preferred.example.org']);
});

test('distinguishes an invalid source, all mirrors unavailable and a README without links', async () => {
  const failed = {
    async read() { throw Error('synthetic raw source detail'); },
    async probe() { assert.fail('must not probe'); }
  };
  await assert.rejects(discoverReadmeSites('http://source.example.com/', parser, failed), { message: 'invalid-source' });
  await assert.rejects(discoverReadmeSites(store, parser, failed), { message: 'source-unavailable' });
  assert.deepEqual(await discoverReadmeSites(target, parser, { ...failed, async read() { return ''; } }), []);
});

test('ignores stale mirror results and never schedules further probes after cancellation', async () => {
  let current = true;
  let reads = 0;
  assert.deepEqual(await discoverReadmeSites(store, parser, {
    async read() { reads++; current = false; return 'https://ready.example.com'; },
    async probe() { assert.fail('must not probe stale results'); }
  }, () => current), []);
  assert.equal(reads, 1);

  current = true;
  let probes = 0;
  const content = Array.from({ length: 6 }, (_, i) => 'https://panel-' + i + '.example.org').join('\n');
  assert.deepEqual(await discoverReadmeSites(target, parser, {
    async read() { return content; },
    async probe() {
      probes++;
      await Promise.resolve();
      current = false;
      return true;
    }
  }, () => current), []);
  assert.equal(probes, 4);
});
