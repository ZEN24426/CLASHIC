import assert from 'node:assert/strict';
import { test } from 'node:test';
import { requestReadmeSubscription } from '../../entry/src/main/ets/subscription/ReadmePanel.ts';

const origin = 'https://panel.example.com';
const otherOrigin = 'https://downloads.example.net';
const email = 'reader@example.net';
const password = 'kept + & private';
const parser = { parse: (value, base) => new URL(value, base) };
const v2Login = origin + '/api/v1/passport/auth/login';
const v2Info = origin + '/api/v1/user/getSubscribe';
const ssLogin = origin + '/auth/login';
const ssUser = origin + '/user';

function response(status, body, cookies = []) {
  return { status, body: typeof body === 'string' ? body : JSON.stringify(body), cookies };
}

function mock(...replies) {
  const calls = [];
  return {
    calls,
    transport: {
      async send(url, method, headers, body) {
        calls.push({ url, method, headers, body });
        const next = replies[calls.length - 1];
        if (next instanceof Error) throw next;
        assert.ok(next, 'unexpected network call');
        return next;
      }
    }
  };
}

function run(scenario, site = origin, isCurrent) {
  return requestReadmeSubscription(site, email, password, parser, scenario.transport, isCurrent);
}

test('V2Board credentials and authorization stay on the chosen origin; returned URLs are previewed only', async () => {
  const fixtureUrl = otherOrigin + '/download?fixture=preview';
  const scenario = mock(
    response(200, { data: { token: 'fallback-token', auth_data: 'Bearer fixture-auth' } }),
    response(200, { data: { subscribe_url: fixtureUrl } })
  );
  assert.deepEqual(await run(scenario), { url: fixtureUrl, host: 'downloads.example.net', panel: 'V2Board' });
  assert.deepEqual(scenario.calls, [
    { url: v2Login, method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }) },
    { url: v2Info, method: 'GET', headers: { Authorization: 'Bearer fixture-auth' }, body: '' },
  ]);
});

test('V2Board uses an encoded token on the approved origin after successful subscription lookup', async () => {
  const token = 'a+b/?=&';
  const scenario = mock(response(200, { data: token }), response(200, { data: {} }));
  assert.deepEqual(await run(scenario, origin + '/'), {
    url: origin + '/api/v1/client/subscribe?token=a%2Bb%2F%3F%3D%26',
    host: 'panel.example.com', panel: 'V2Board',
  });
  assert.equal(scenario.calls[1].headers.Authorization, token);
  assert.equal(scenario.calls.length, 2);
});

test('Xboard uses the same V2Board endpoints with its explicit success envelope', async () => {
  const fixtureUrl = otherOrigin + '/download?token=fixture';
  const scenario = mock(
    response(200, {
      status: 'success', message: '操作成功',
      data: { token: 'fixture-token', auth_data: 'Bearer fixture-auth' }, error: null,
    }),
    response(200, { status: 'success', message: '操作成功', data: { subscribe_url: fixtureUrl }, error: null })
  );
  assert.deepEqual(await run(scenario), { url: fixtureUrl, host: 'downloads.example.net', panel: 'V2Board' });
  assert.deepEqual(scenario.calls.map(call => call.url), [v2Login, v2Info]);
  assert.deepEqual(scenario.calls[1].headers, { Authorization: 'Bearer fixture-auth' });
});

test('a clearly absent V2Board route permits SSPanel form login, same-origin cookies and same-origin link only', async () => {
  const scenario = mock(
    response(404, { message: 'Not Found' }),
    response(200, { ret: 1 }, ['session=fixture; Path=/; HttpOnly', 'user=example; Secure',
      'ignored=x\r\nAuthorization: injected']),
    response(200, '<a href="https://elsewhere.example.net/link/notours">ignore</a>' +
      '<input value="/link/accepted-token">'),
  );
  assert.deepEqual(await run(scenario), {
    url: origin + '/link/accepted-token', host: 'panel.example.com', panel: 'SSPanel',
  });
  assert.deepEqual(scenario.calls.map(call => [call.url, call.method]), [
    [v2Login, 'POST'], [ssLogin, 'POST'], [ssUser, 'GET']
  ]);
  assert.deepEqual(Object.fromEntries(new URLSearchParams(scenario.calls[1].body)),
    { email, passwd: password, remember_me: 'on' });
  assert.deepEqual(scenario.calls[2].headers, { Cookie: 'session=fixture; user=example' });
});

test('foreign or insecure SSPanel links cannot become same-origin token links', async () => {
  const scenario = mock(response(405, 'missing route'), response(200, { ret: 1 }, ['s=a; Path=/']),
    response(200, '<a href="//elsewhere.example.net/link/foreign">first</a>' +
      '<a href="http://panel.example.com/link/insecure">second</a>'));
  await assert.rejects(run(scenario), { name: 'ReadmePanelError', message: 'unsupported' });
  assert.deepEqual(scenario.calls.map(call => call.url), [v2Login, ssLogin, ssUser]);
});

test('SSPanel HTML query separators are decoded once before reviewing the link', async () => {
  const scenario = mock(response(404, 'missing route'), response(200, { ret: 1 }, ['s=a; Path=/']),
    response(200, '<input value="/link/token?clash=1&amp;emoji=0&#38;udp=1&#x26;name=a&amp;amp;b">'));
  assert.deepEqual(await run(scenario), {
    url: origin + '/link/token?clash=1&emoji=0&udp=1&name=a&amp;b',
    host: 'panel.example.com', panel: 'SSPanel',
  });
  assert.deepEqual(scenario.calls.map(call => call.url), [v2Login, ssLogin, ssUser]);
});

test('redirects and known auth failures stop without another credential request', async () => {
  for (const refusal of [
    response(301, ''), response(307, ''), response(401, { message: password }),
    response(403, {}), response(429, {}), response(200, { message: password }),
    response(404, { message: 'invalid account' }),
  ]) {
    const scenario = mock(refusal);
    await assert.rejects(run(scenario), { name: 'ReadmePanelError', message: 'rejected' });
    assert.equal(scenario.calls.length, 1);
  }
});

test('explicit panel failure or a conflicting error cannot authorize any follow-up or fallback', async () => {
  const data = { token: 'fixture-token' };
  for (const refusal of [
    response(200, { status: 'fail', data, error: null }),
    response(200, { status: 'success', data, error: password }),
    response(200, { status: 'success', data }),
    response(200, { status: 'success', success: false, data, error: null }),
    response(404, { status: 'fail', message: 'Not Found', data, error: null }),
    response(405, { message: 'Method Not Allowed', error: password }),
  ]) {
    const scenario = mock(refusal);
    await assert.rejects(run(scenario), { name: 'ReadmePanelError', message: 'rejected' });
    assert.deepEqual(scenario.calls.map(call => call.url), [v2Login]);
  }
  const scenario = mock(response(200, { data }),
    response(200, { status: 'fail', data: { subscribe_url: otherOrigin + '/download' }, error: null }));
  await assert.rejects(run(scenario), { name: 'ReadmePanelError', message: 'rejected' });
  assert.deepEqual(scenario.calls.map(call => call.url), [v2Login, v2Info]);
});

test('a failed V2Board subscription lookup never falls through to another password attempt', async () => {
  const scenario = mock(response(200, { data: { token: 'fixture' } }), response(404, {}));
  await assert.rejects(run(scenario), { name: 'ReadmePanelError', message: 'rejected' });
  assert.deepEqual(scenario.calls.map(call => call.url), [v2Login, v2Info]);
});

test('an invalid supplied URL is rejected instead of fetched or masked by token fallback', async () => {
  for (const address of ['http://panel.example.com/link/x', 'https://127.0.0.1/link/x',
    'https://user@downloads.example.net/link/x', '/link/relative']) {
    const scenario = mock(response(200, { data: { token: 'fallback-secret' } }),
      response(200, { data: { subscribe_url: address } }));
    await assert.rejects(run(scenario), { name: 'ReadmePanelError', message: 'rejected' });
    assert.deepEqual(scenario.calls.map(call => call.url), [v2Login, v2Info]);
  }
});

test('invalid selected origins, credentials, and authorization header values fail closed', async () => {
  for (const site of ['http://panel.example.com', 'https://panel.example.com/anything',
    'https://panel.example.com/?foo=bar', 'https://user@panel.example.com', 'https://panel.local']) {
    const scenario = mock();
    await assert.rejects(run(scenario, site), { name: 'ReadmePanelError', message: 'invalid-site' });
    assert.equal(scenario.calls.length, 0);
  }
  const noPassword = mock();
  await assert.rejects(requestReadmeSubscription(origin, email, '', parser, noPassword.transport),
    { name: 'ReadmePanelError', message: 'invalid-credentials' });
  assert.equal(noPassword.calls.length, 0);
  const hostile = mock(response(200, { data: { auth_data: 'hello\r\ninjected: value' } }));
  await assert.rejects(run(hostile), { name: 'ReadmePanelError', message: 'rejected' });
  assert.equal(hostile.calls.length, 1);
});

test('transport errors never disclose their detail and stale requests cannot send follow-up authentication', async () => {
  const failed = mock(new Error(password));
  await assert.rejects(run(failed), { name: 'ReadmePanelError', message: 'network' });
  assert.equal(failed.calls.length, 1);
  await assert.rejects(run(mock(), origin, () => false), { name: 'ReadmePanelError', message: 'cancelled' });

  let current = true;
  const pending = mock(response(200, { data: { token: 'fixture' } }));
  const started = run(pending, origin, () => current);
  current = false;
  await assert.rejects(started, { name: 'ReadmePanelError', message: 'cancelled' });
  assert.equal(pending.calls.length, 1);
});
