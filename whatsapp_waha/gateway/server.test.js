'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const {
  createApp,
  isAuthorizedAccount,
  isAllowedEventType,
  isEligibleAgent,
  subscriptionEndMs,
  createAgentAuthorizer,
  JsonIdempotencyStore,
  loadConfig,
  sessionNameForUid,
} = require('./server');
const TEST_ADMIN_UID = 'uid-admin';

async function withServer(app, action) {
  const server = app.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  const address = server.address();
  try {
    await action(`http://127.0.0.1:${address.port}`);
  } finally {
    await new Promise((resolve, reject) =>
      server.close((error) => (error ? reject(error) : resolve())),
    );
  }
}

function createTempStore() {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'netagent-waha-test-'));
  return {
    filePath: path.join(directory, 'idempotency.json'),
    cleanup: () => fs.rmSync(directory, { recursive: true, force: true }),
  };
}

function testConfig(filePath, extra = {}) {
  return loadConfig({
    PORT: '0',
    WAHA_BASE_URL: 'http://waha:3000',
    WAHA_API_KEY: 'test-only-server-key-not-for-production',
    WAHA_IDEMPOTENCY_FILE: filePath,
    CORS_ALLOWED_ORIGINS: 'http://localhost:60518',
    ...extra,
  });
}

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function createWahaStub() {
  const sessions = new Map();
  const calls = [];
  const fetchImpl = async (input, options = {}) => {
    const url = new URL(input);
    const method = options.method || 'GET';
    const body = options.body ? JSON.parse(options.body) : null;
    calls.push({ method, url, body });

    const sessionMatch = url.pathname.match(/^\/api\/sessions\/([^/]+)$/);
    if (method === 'GET' && sessionMatch) {
      const session = decodeURIComponent(sessionMatch[1]);
      return sessions.has(session)
        ? jsonResponse(sessions.get(session))
        : jsonResponse({ error: 'not_found' }, 404);
    }

    if (method === 'POST' && url.pathname === '/api/sessions') {
      const { name } = body;
      if (sessions.has(name)) return jsonResponse({ error: 'already_exists' }, 409);
      sessions.set(name, { name, status: 'SCAN_QR_CODE' });
      return jsonResponse({ name, status: 'SCAN_QR_CODE' }, 201);
    }

    const sessionAction = url.pathname.match(
      /^\/api\/sessions\/([^/]+)\/(start|restart|logout)$/,
    );
    if (method === 'POST' && sessionAction) {
      const session = decodeURIComponent(sessionAction[1]);
      const action = sessionAction[2];
      if (!sessions.has(session)) return jsonResponse({ error: 'not_found' }, 404);
      const state = sessions.get(session);
      state.status = action === 'logout' ? 'STOPPED' : 'STARTING';
      return jsonResponse(state);
    }

    if (method === 'GET' && /^\/api\/[^/]+\/auth\/qr$/.test(url.pathname)) {
      return jsonResponse({ mimetype: 'image/png', data: 'cXItcGxhY2Vob2xkZXI=' });
    }

    if (method === 'POST' && url.pathname === '/api/sendText') {
      return jsonResponse({ id: 'waha-message-id' });
    }

    return jsonResponse({ error: 'not_found' }, 404);
  };
  return { calls, fetchImpl, sessions };
}

test('isAuthorizedAccount only checks that the Firebase account is usable', () => {
  for (const uid of ['uid-admin', 'uid-agent', 'uid-standard']) {
    assert.equal(isAuthorizedAccount({ disabled: false }, uid), true);
  }
});

// R1: the gateway serves only real agents, mirroring the app's own rule
// (AppStore.refreshSubscriptionStatus in lib/models.dart).
const NOW = Date.parse('2026-11-14T12:00:00Z');
const DAY = 24 * 60 * 60 * 1000;
const activeProfile = { role: 'agent', status: 'active' };
const eligible = (extra) => isEligibleAgent({
  authUser: { disabled: false },
  uid: 'uid-agent',
  adminUid: TEST_ADMIN_UID,
  now: NOW,
  profile: activeProfile,
  subscription: { plan: 'three_months', endDate: new Date(NOW + 10 * DAY).toISOString() },
  ...extra,
});

test('an active agent with an unexpired subscription is eligible', () => {
  assert.equal(eligible(), true);
});

test('the admin is eligible without an agent profile or subscription', () => {
  assert.equal(eligible({ uid: TEST_ADMIN_UID, profile: null, subscription: null }), true);
});

test('an expired subscription is rejected, including at the exact end instant', () => {
  assert.equal(eligible({ subscription: { plan: 'free_15_days', endDate: NOW - DAY } }), false);
  assert.equal(eligible({ subscription: { plan: 'three_months', endDate: NOW } }), false);
});

test('accounts without the agent role or an active status are rejected', () => {
  assert.equal(eligible({ profile: null }), false);
  assert.equal(eligible({ profile: { status: 'active' } }), false);
  assert.equal(eligible({ profile: { role: 'agent', status: 'pending' } }), false);
});

test('an empty or "free" plan is rejected even with a future end date', () => {
  const endDate = NOW + 10 * DAY;
  assert.equal(eligible({ subscription: { plan: '', endDate } }), false);
  assert.equal(eligible({ subscription: { plan: 'free', endDate } }), false);
  assert.equal(eligible({ subscription: null }), false);
});

test('without an end date the plan length from the start date is used', () => {
  const recent = { plan: 'free_15_days', startDate: NOW - 5 * DAY };
  const old = { plan: 'free_15_days', startDate: NOW - 20 * DAY };
  assert.equal(eligible({ subscription: recent }), true);
  assert.equal(eligible({ subscription: old }), false);
  assert.equal(eligible({ subscription: { plan: 'unknown_plan', startDate: NOW - DAY } }), false);
  assert.equal(eligible({ subscription: { plan: 'three_months' } }), false);
});

test('a disabled Firebase account is rejected even with a valid subscription', () => {
  assert.equal(eligible({ authUser: { disabled: true } }), false);
  assert.equal(eligible({ uid: TEST_ADMIN_UID, authUser: { disabled: true } }), false);
});

test('subscriptionEndMs accepts ISO strings and millisecond numbers', () => {
  assert.equal(subscriptionEndMs({ plan: 'one_year', endDate: '2026-12-01T00:00:00.000Z' }),
    Date.parse('2026-12-01T00:00:00.000Z'));
  assert.equal(subscriptionEndMs({ plan: 'one_year', endDate: 1790000000000 }), 1790000000000);
  assert.equal(subscriptionEndMs({ plan: 'six_months', startDate: 0 }), 183 * DAY);
});

test('disabled, missing, or invalid Firebase accounts are rejected', () => {
  assert.equal(isAuthorizedAccount({ disabled: true }, 'uid-disabled'), false);
  assert.equal(isAuthorizedAccount(null, 'uid-missing'), false);
  assert.equal(isAuthorizedAccount({ disabled: false }, ''), false);
  assert.equal(isAuthorizedAccount({ disabled: false }, 'invalid/uid'), false);
});

test('Gateway accepts all event types emitted by the WAHA dispatcher', () => {
  for (const eventType of [
    'subscription_activated',
    'subscription_renewed',
    'debt_reminder',
    'debt_paid',
    'expiry_3days',
    'subscription_expired',
    'general_message',
    'broadcast',
    'payment_approved',
    'payment_rejected',
  ]) {
    assert.equal(isAllowedEventType(eventType), true, eventType);
  }
  assert.equal(isAllowedEventType('manual_campaign'), false);
});

test('session names are opaque, deterministic, and distinct for every verified UID', () => {
  const first = sessionNameForUid('uid-agent-a');
  assert.equal(first, sessionNameForUid('uid-agent-a'));
  assert.notEqual(first, sessionNameForUid('uid-agent-b'));
  assert.match(first, /^netagent_[a-f0-9]{40}$/);
  assert.equal(first.includes('uid-agent-a'), false);
});

test('agent session creation ignores client UID, agentKey, and session values', async () => {
  const temp = createTempStore();
  const waha = createWahaStub();
  let authorizedUid;
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async () => ({ uid: 'uid-agent-a' }),
    authorizeAccount: async (uid) => {
      authorizedUid = uid;
      return true;
    },
    fetchImpl: waha.fetchImpl,
  });

  try {
    await withServer(app, async (baseUrl) => {
      const response = await fetch(
        `${baseUrl}/api/waha/session/start?uid=uid-agent-b&session=central`,
        {
          method: 'POST',
          headers: {
            Authorization: 'Bearer valid-agent-token',
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({
            uid: 'uid-agent-b',
            agentKey: 'forged-agent-key',
            session: 'central',
          }),
        },
      );
      assert.equal(response.status, 200);
      assert.deepEqual(await response.json(), {
        success: true,
        status: 'SCAN_QR_CODE',
      });
    });

    const name = sessionNameForUid('uid-agent-a');
    const creation = waha.calls.find((call) => call.url.pathname === '/api/sessions');
    assert.equal(authorizedUid, 'uid-agent-a');
    assert.deepEqual(creation.body, { name, config: {} });
    assert.equal(waha.sessions.has('central'), false);
  } finally {
    temp.cleanup();
  }
});

test('admin session creation is identity-scoped and does not require an agent profile', async () => {
  const temp = createTempStore();
  const waha = createWahaStub();
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async () => ({ uid: TEST_ADMIN_UID }),
    authorizeAccount: async (uid) =>
      isAuthorizedAccount({ disabled: false }, uid),
    fetchImpl: waha.fetchImpl,
  });

  try {
    await withServer(app, async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/waha/session/start`, {
        method: 'POST',
        headers: { Authorization: 'Bearer valid-admin-token' },
      });
      assert.equal(response.status, 200);
    });
    assert.equal(waha.sessions.has(sessionNameForUid(TEST_ADMIN_UID)), true);
    assert.equal(waha.sessions.has(sessionNameForUid('uid-agent-a')), false);
  } finally {
    temp.cleanup();
  }
});

test('all session-management routes reject an ineligible agent before calling WAHA', async () => {
  const temp = createTempStore();
  const waha = createWahaStub();
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async () => ({ uid: 'uid-ineligible' }),
    authorizeAccount: async () => false,
    fetchImpl: waha.fetchImpl,
  });
  const requests = [
    { path: '/api/waha/session/start', method: 'POST' },
    { path: '/api/waha/session/status', method: 'GET' },
    { path: '/api/waha/session/qr', method: 'GET' },
    { path: '/api/waha/session/reconnect', method: 'POST' },
    { path: '/api/waha/session/disconnect', method: 'POST' },
    {
      path: '/api/waha/send',
      method: 'POST',
      headers: { 'Idempotency-Key': 'activation:subscriber-a:event-1' },
      body: { to: '07900000000', text: 'test', eventType: 'subscription_activated' },
    },
  ];

  try {
    await withServer(app, async (baseUrl) => {
      for (const request of requests) {
        const response = await fetch(`${baseUrl}${request.path}`, {
          method: request.method,
          headers: {
            Authorization: 'Bearer ineligible-agent-token',
            ...(request.body ? { 'Content-Type': 'application/json' } : {}),
            ...request.headers,
          },
          ...(request.body ? { body: JSON.stringify(request.body) } : {}),
        });
        assert.equal(response.status, 403, request.path);
      }
    });
    assert.equal(waha.calls.length, 0);
  } finally {
    temp.cleanup();
  }
});

test('two users are isolated across status, QR, reconnect, disconnect, and send', async () => {
  const temp = createTempStore();
  const waha = createWahaStub();
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async (token) => ({ uid: token }),
    authorizeAccount: async () => true,
    fetchImpl: waha.fetchImpl,
  });
  const userA = sessionNameForUid('uid-agent-a');
  const userB = sessionNameForUid('uid-agent-b');
  let callsBeforeUserB = 0;

  try {
    await withServer(app, async (baseUrl) => {
      for (const uid of ['uid-agent-a', 'uid-agent-b']) {
        const response = await fetch(`${baseUrl}/api/waha/session/start`, {
          method: 'POST',
          headers: { Authorization: `Bearer ${uid}` },
        });
        assert.equal(response.status, 200);
      }

      waha.sessions.get(userA).status = 'SCAN_QR_CODE';
      waha.sessions.get(userA).me = { id: '964700000001@c.us' };
      waha.sessions.get(userB).status = 'WORKING';
      waha.sessions.get(userB).me = { id: '964700000002@c.us' };
      callsBeforeUserB = waha.calls.length;

      const status = await fetch(
        `${baseUrl}/api/waha/session/status?session=${userA}&uid=uid-agent-a`,
        { headers: { Authorization: 'Bearer uid-agent-b' } },
      );
      assert.deepEqual(await status.json(), {
        success: true,
        status: 'WORKING',
        phoneNumber: '964700000002',
      });

      const qr = await fetch(`${baseUrl}/api/waha/session/qr?session=${userA}`, {
        headers: { Authorization: 'Bearer uid-agent-b' },
      });
      assert.equal(qr.status, 409);
      assert.equal(
        waha.calls.some((call) => call.url.pathname === `/api/${userA}/auth/qr`),
        false,
      );

      const reconnect = await fetch(`${baseUrl}/api/waha/session/reconnect`, {
        method: 'POST',
        headers: { Authorization: 'Bearer uid-agent-b' },
        body: JSON.stringify({ session: userA, uid: 'uid-agent-a' }),
      });
      assert.equal(reconnect.status, 200);

      waha.sessions.get(userB).status = 'WORKING';
      const send = await fetch(`${baseUrl}/api/waha/send`, {
        method: 'POST',
        headers: {
          Authorization: 'Bearer uid-agent-b',
          'Content-Type': 'application/json',
          'Idempotency-Key': 'activation:subscriber-b:event-1',
        },
        body: JSON.stringify({
          to: '07900000000',
          text: 'Test message',
          eventType: 'subscription_activated',
          uid: 'uid-agent-a',
          agentKey: 'forged-agent-key',
          session: userA,
        }),
      });
      assert.equal(send.status, 200);
      const sendCall = waha.calls.find((call) => call.url.pathname === '/api/sendText');
      assert.equal(sendCall.body.session, userB);

      const disconnect = await fetch(`${baseUrl}/api/waha/session/disconnect`, {
        method: 'POST',
        headers: { Authorization: 'Bearer uid-agent-b' },
        body: JSON.stringify({ session: userA }),
      });
      assert.equal(disconnect.status, 200);
    });

    // User B's requests name user A's session but must never reach it.
    assert.equal(waha.sessions.get(userA).status, 'SCAN_QR_CODE');
    assert.equal(waha.sessions.get(userB).status, 'STOPPED');
    assert.ok(
      waha.calls
        .slice(callsBeforeUserB)
        .every((call) => !call.url.pathname.includes(userA) && call.body?.session !== userA),
    );
    const sessionRequestPaths = waha.calls
      .filter((call) => call.url.pathname.startsWith('/api/sessions/'))
      .map((call) => decodeURIComponent(call.url.pathname.split('/')[3]));
    assert.ok(sessionRequestPaths.every((session) => session === userA || session === userB));
    assert.equal(sessionRequestPaths.includes('central'), false);
  } finally {
    temp.cleanup();
  }
});

test('QR is returned only while the authenticated user session awaits scanning', async () => {
  const temp = createTempStore();
  const waha = createWahaStub();
  const session = sessionNameForUid('uid-agent-a');
  waha.sessions.set(session, { name: session, status: 'SCAN_QR_CODE' });
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async () => ({ uid: 'uid-agent-a' }),
    authorizeAccount: async () => true,
    fetchImpl: waha.fetchImpl,
  });

  try {
    await withServer(app, async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/waha/session/qr`, {
        headers: { Authorization: 'Bearer valid-agent-token' },
      });
      assert.equal(response.status, 200);
      assert.equal(response.headers.get('cache-control'), 'no-store');
      assert.deepEqual(await response.json(), {
        success: true,
        mimetype: 'image/png',
        data: 'cXItcGxhY2Vob2xkZXI=',
      });
    });
    assert.ok(waha.calls.some(
      (call) => call.url.pathname === `/api/${session}/auth/qr`,
    ));
  } finally {
    temp.cleanup();
  }
});

test('missing and invalid Firebase authentication are rejected before authorization', async () => {
  const temp = createTempStore();
  let authorizeCalled = false;
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async (token) => {
      if (token !== 'valid-token') throw new Error('invalid token');
      return { uid: 'uid-agent-a' };
    },
    authorizeAccount: async () => {
      authorizeCalled = true;
      return true;
    },
  });

  try {
    await withServer(app, async (baseUrl) => {
      const missing = await fetch(`${baseUrl}/api/waha/session/status`);
      assert.equal(missing.status, 401);
      const invalid = await fetch(`${baseUrl}/api/waha/session/status`, {
        headers: { Authorization: 'Bearer invalid-token' },
      });
      assert.equal(invalid.status, 401);
    });
    assert.equal(authorizeCalled, false);
  } finally {
    temp.cleanup();
  }
});

test('Firebase authorization lookup failures return 503', async () => {
  const temp = createTempStore();
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async () => ({ uid: 'uid-agent-a' }),
    authorizeAccount: async () => {
      throw new Error('Firebase unavailable');
    },
  });
  try {
    await withServer(app, async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/waha/session/status`, {
        headers: { Authorization: 'Bearer valid-agent-token' },
      });
      assert.equal(response.status, 503);
    });
  } finally {
    temp.cleanup();
  }
});

test('CORS allows the configured app origin and rejects unconfigured origins', async () => {
  const temp = createTempStore();
  const app = createApp({
    config: testConfig(temp.filePath, {
      CORS_ALLOWED_ORIGINS:
        'http://localhost:60518,https://wakeel-unel.onrender.com',
    }),
    verifyIdToken: async () => ({ uid: 'uid-agent-a' }),
    authorizeAccount: async () => true,
  });
  try {
    await withServer(app, async (baseUrl) => {
      const allowed = await fetch(`${baseUrl}/api/waha/session/start`, {
        method: 'OPTIONS',
        headers: {
          Origin: 'http://localhost:60518',
          'Access-Control-Request-Method': 'POST',
          'Access-Control-Request-Headers': 'authorization,content-type',
        },
      });
      assert.equal(allowed.status, 204);
      assert.equal(
        allowed.headers.get('access-control-allow-origin'),
        'http://localhost:60518',
      );
      assert.match(allowed.headers.get('access-control-allow-headers'), /Authorization/i);

      const renderPreflight = await fetch(`${baseUrl}/api/waha/send`, {
        method: 'OPTIONS',
        headers: {
          Origin: 'https://wakeel-unel.onrender.com',
          'Access-Control-Request-Method': 'POST',
          'Access-Control-Request-Headers':
            'authorization,content-type,idempotency-key',
        },
      });
      assert.equal(renderPreflight.status, 204);
      assert.equal(
        renderPreflight.headers.get('access-control-allow-origin'),
        'https://wakeel-unel.onrender.com',
      );
      assert.match(renderPreflight.headers.get('access-control-allow-methods'), /POST/i);
      for (const header of ['Authorization', 'Content-Type', 'Idempotency-Key']) {
        assert.match(
          renderPreflight.headers.get('access-control-allow-headers'),
          new RegExp(header, 'i'),
        );
      }

      const denied = await fetch(`${baseUrl}/api/waha/session/start`, {
        method: 'OPTIONS',
        headers: {
          Origin: 'https://untrusted.example',
          'Access-Control-Request-Method': 'POST',
        },
      });
      assert.equal(denied.status, 403);
      assert.equal(denied.headers.get('access-control-allow-origin'), null);
    });
  } finally {
    temp.cleanup();
  }
});

test('CORS configuration rejects wildcard origins', () => {
  assert.throws(
    () => testConfig('unused', { CORS_ALLOWED_ORIGINS: '*' }),
    /exact HTTP\(S\) origins/,
  );
});

test('same idempotency key returns stored success without a second WAHA send', async () => {
  const temp = createTempStore();
  const waha = createWahaStub();
  const session = sessionNameForUid('uid-agent-a');
  waha.sessions.set(session, { name: session, status: 'WORKING' });
  let sendCount = 0;
  const fetchImpl = async (input, options = {}) => {
    if (new URL(input).pathname === '/api/sendText') {
      sendCount += 1;
      return jsonResponse({ id: `message-${sendCount}` });
    }
    return waha.fetchImpl(input, options);
  };
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async () => ({ uid: 'uid-agent-a' }),
    authorizeAccount: async () => true,
    fetchImpl,
  });
  const request = {
    method: 'POST',
    headers: {
      Authorization: 'Bearer valid-agent-token',
      'Content-Type': 'application/json',
      'Idempotency-Key': 'debt:subscriber-a:event-1',
    },
    body: JSON.stringify({
      to: '07900000000',
      text: 'Debt reminder',
      eventType: 'debt_reminder',
    }),
  };

  try {
    await withServer(app, async (baseUrl) => {
      const first = await fetch(`${baseUrl}/api/waha/send`, request);
      const second = await fetch(`${baseUrl}/api/waha/send`, request);
      assert.equal(first.status, 200);
      assert.equal(second.status, 200);
      assert.deepEqual(await second.json(), { success: true, messageId: 'message-1' });
    });
    assert.equal(sendCount, 1);
  } finally {
    temp.cleanup();
  }
});

test('unresolved idempotent sends are never automatically retried', async () => {
  const temp = createTempStore();
  const store = new JsonIdempotencyStore(temp.filePath);
  const first = await store.reserve({
    uid: 'uid-agent-a',
    idempotencyKey: 'expiry:subscriber-a:event-1',
    requestDigest: 'digest-a',
  });
  assert.equal(first.state, 'reserved');
  await store.complete(first.storeKey, 'unknown', { success: false });
  const second = await store.reserve({
    uid: 'uid-agent-a',
    idempotencyKey: 'expiry:subscriber-a:event-1',
    requestDigest: 'digest-a',
  });
  assert.equal(second.state, 'unknown');
  temp.cleanup();
});

test('idempotency entries of any status older than 30 days are dropped on start and daily', async () => {
  const temp = createTempStore();
  const day = 24 * 60 * 60 * 1000;
  let now = Date.parse('2026-11-03T12:00:00Z');
  const at = (daysAgo) => new Date(now - daysAgo * day).toISOString();
  fs.writeFileSync(temp.filePath, JSON.stringify({
    old: { status: 'sent', createdAt: at(40), updatedAt: at(31) },
    oldRejected: { status: 'rejected', createdAt: at(40), updatedAt: at(31) },
    oldUnknown: { status: 'unknown', createdAt: at(400), updatedAt: at(400) },
    oldProcessing: { status: 'processing', createdAt: at(400) },
    recentlyUpdated: { status: 'sent', createdAt: at(40), updatedAt: at(29) },
    fresh: { status: 'processing', createdAt: at(1) },
    undated: { status: 'sent' },
  }));
  try {
    const store = new JsonIdempotencyStore(temp.filePath, { now: () => now });
    assert.deepEqual(
      Object.keys(JSON.parse(fs.readFileSync(temp.filePath, 'utf8'))).sort(),
      ['fresh', 'recentlyUpdated', 'undated'],
    );

    // Two days later the next send prunes what has aged past 30 days.
    now += 2 * day;
    const reserve = (key) => store.reserve({
      uid: 'uid-agent-a',
      idempotencyKey: key,
      requestDigest: 'digest-a',
    });
    await reserve('expiry:subscriber-a:event-2');
    const kept = JSON.parse(fs.readFileSync(temp.filePath, 'utf8'));
    assert.equal('recentlyUpdated' in kept, false);
    assert.deepEqual(
      Object.keys(kept).filter((key) => key.length < 20).sort(),
      ['fresh', 'undated'],
    );
    assert.equal(Object.keys(kept).length, 3);
  } finally {
    temp.cleanup();
  }
});

test('a request WAHA rejected may be retried, an unresolved one may not', async () => {
  const temp = createTempStore();
  try {
    const store = new JsonIdempotencyStore(temp.filePath);
    const reserve = (key) => store.reserve({ uid: 'uid-agent-a', idempotencyKey: key, requestDigest: 'digest-a' });

    const rejected = await reserve('expiry:subscriber-a:event-1');
    await store.complete(rejected.storeKey, 'rejected', { success: false });
    const retry = await reserve('expiry:subscriber-a:event-1');
    assert.equal(retry.state, 'reserved');
    await store.complete(retry.storeKey, 'sent', { success: true, messageId: 'm1' });
    assert.deepEqual(await reserve('expiry:subscriber-a:event-1'), {
      state: 'sent',
      response: { success: true, messageId: 'm1' },
    });

    const pending = await reserve('expiry:subscriber-a:event-2');
    assert.equal(pending.state, 'reserved');
    assert.equal((await reserve('expiry:subscriber-a:event-2')).state, 'unknown', 'still processing');
  } finally {
    temp.cleanup();
  }
});

test('createAgentAuthorizer reads profile and subscription and applies the rule', async () => {
  const reads = [];
  const authorize = createAgentAuthorizer({
    adminUid: TEST_ADMIN_UID,
    now: () => NOW,
    getUser: async (uid) => ({ uid, disabled: false }),
    readAgent: async (uid) => {
      reads.push(uid);
      if (uid === 'uid-expired') {
        return { profile: activeProfile, subscription: { plan: 'free_15_days', endDate: NOW - DAY } };
      }
      return { profile: activeProfile, subscription: { plan: 'three_months', endDate: NOW + DAY } };
    },
  });
  assert.equal(await authorize('uid-agent'), true);
  assert.equal(await authorize('uid-expired'), false);
  assert.equal(await authorize(TEST_ADMIN_UID), true);
  assert.deepEqual(reads, ['uid-agent', 'uid-expired']);
});

test('createAgentAuthorizer rejects unknown users and caches decisions briefly', async () => {
  let clock = NOW;
  let reads = 0;
  const authorize = createAgentAuthorizer({
    adminUid: TEST_ADMIN_UID,
    cacheMs: 60000,
    now: () => clock,
    getUser: async (uid) => {
      if (uid === 'uid-missing') {
        const error = new Error('missing');
        error.code = 'auth/user-not-found';
        throw error;
      }
      return { uid, disabled: false };
    },
    readAgent: async () => {
      reads += 1;
      return { profile: activeProfile, subscription: { plan: 'three_months', endDate: NOW + DAY } };
    },
  });
  assert.equal(await authorize('uid-missing'), false);
  await authorize('uid-agent');
  await authorize('uid-agent');
  assert.equal(reads, 1);
  clock += 61000;
  await authorize('uid-agent');
  assert.equal(reads, 2);
});

test('createAgentAuthorizer lets database errors propagate (gateway answers 503)', async () => {
  const authorize = createAgentAuthorizer({
    adminUid: TEST_ADMIN_UID,
    getUser: async (uid) => ({ uid, disabled: false }),
    readAgent: async () => { throw new Error('database unavailable'); },
  });
  await assert.rejects(authorize('uid-agent'), /database unavailable/);
});

test('a refusal is cached only briefly so a brand-new agent is served within seconds', async () => {
  let clock = NOW;
  let profile = null; // الحساب أُنشئ للتو ولم تُكتب عقدة الوكيل بعد
  const authorize = createAgentAuthorizer({
    adminUid: TEST_ADMIN_UID,
    now: () => clock,
    getUser: async (uid) => ({ uid, disabled: false }),
    readAgent: async () => ({
      profile,
      subscription: { plan: 'free_15_days', startDate: NOW },
    }),
  });
  assert.equal(await authorize('uid-new-agent'), false);
  profile = activeProfile; // مسار التجربة كتب الدور والاشتراك
  clock += 6000;
  assert.equal(await authorize('uid-new-agent'), true);
});

// --- «مشترك نت»: الوحدة مطفأة افتراضياً، وعند تفعيلها تمر مسارات الوكيل بفحص R1 نفسه ---

test('the subscriber portal is off by default and needs a pepper to turn on', () => {
  const temp = createTempStore();
  try {
    assert.equal(testConfig(temp.filePath).subscriberPortal.enabled, false);
    assert.throws(
      () => testConfig(temp.filePath, { SUBSCRIBER_PORTAL_ENABLED: 'true' }),
      /SUBSCRIBER_PORTAL_PEPPER/,
    );
    const on = testConfig(temp.filePath, {
      SUBSCRIBER_PORTAL_ENABLED: 'true',
      SUBSCRIBER_PORTAL_PEPPER: 'x'.repeat(32),
    });
    assert.equal(on.subscriberPortal.enabled, true);
    assert.equal(on.subscriberPortal.firebaseProjectId, '');
  } finally {
    temp.cleanup();
  }
});

test('subscriber portal routes do not exist unless the portal is passed in', async () => {
  const temp = createTempStore();
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async () => ({ uid: 'uid-agent-a' }),
    authorizeAccount: async () => true,
    fetchImpl: createWahaStub().fetchImpl,
  });
  try {
    await withServer(app, async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/v1/agent/subscriber-links`, {
        headers: { Authorization: 'Bearer valid-agent-token' },
      });
      assert.equal(response.status, 404);
    });
  } finally {
    temp.cleanup();
  }
});

test('enabled portal agent routes reject ineligible agents and serve eligible ones', async () => {
  const { MemoryDb } = require('./portal_db');
  const { createSubscriberPortal } = require('./subscriber_portal');
  const temp = createTempStore();
  const portal = createSubscriberPortal({ db: new MemoryDb({}), pepper: 'x'.repeat(32) });
  const eligible = new Set(['uid-agent-a']);
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async (token) => ({ uid: token }),
    authorizeAccount: async (uid) => eligible.has(uid),
    fetchImpl: createWahaStub().fetchImpl,
    subscriberPortal: portal,
  });
  try {
    await withServer(app, async (baseUrl) => {
      const get = (token, route) =>
        fetch(`${baseUrl}/api/v1${route}`, { headers: { Authorization: `Bearer ${token}` } });
      assert.equal((await get('uid-expired', '/agent/subscriber-links')).status, 403);
      const ok = await get('uid-agent-a', '/agent/subscriber-links');
      assert.equal(ok.status, 200);
      assert.deepEqual(await ok.json(), { success: true, data: [] });
      const me = await get('any', '/me');
      assert.equal(me.status, 503);
      assert.equal((await me.json()).error, 'auth_not_configured');
    });
  } finally {
    temp.cleanup();
  }
});

test('browser preflight allows PUT for the subscriber portal summary and settings routes', async () => {
  const temp = createTempStore();
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async () => ({ uid: 'uid-agent-a' }),
    authorizeAccount: async () => true,
    fetchImpl: createWahaStub().fetchImpl,
  });
  try {
    await withServer(app, async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/v1/agent/portal-settings`, {
        method: 'OPTIONS',
        headers: { Origin: 'http://localhost:60518', 'Access-Control-Request-Method': 'PUT' },
      });
      assert.equal(response.status, 204);
      assert.match(response.headers.get('access-control-allow-methods'), /\bPUT\b/);
    });
  } finally {
    temp.cleanup();
  }
});

test('the subscriber service key must belong to the subscriber project', () => {
  const { readSubscriberServiceAccount } = require('./server');
  const temp = createTempStore();
  const file = temp.filePath.replace('idempotency.json', 'sa.json');
  try {
    fs.writeFileSync(file, JSON.stringify({ type: 'service_account', project_id: 'wakeiq', private_key: 'k', client_email: 'e' }));
    assert.throws(() => readSubscriberServiceAccount(file, 'mushtarak-net'), /mushtarak-net/);
    fs.writeFileSync(file, JSON.stringify({ type: 'service_account', project_id: 'mushtarak-net', private_key: 'k', client_email: 'e' }));
    assert.equal(readSubscriberServiceAccount(file, 'mushtarak-net').project_id, 'mushtarak-net');
    fs.writeFileSync(file, 'not json');
    assert.throws(() => readSubscriberServiceAccount(file, 'mushtarak-net'), /service account/i);
  } finally {
    temp.cleanup();
  }
});

test('account admin resets by phone id and reports dead push tokens', async () => {
  const { createSubscriberAccountAdmin } = require('./server');
  const updated = [];
  const sent = [];
  const admin = createSubscriberAccountAdmin({
    auth: {
      getUserByEmail: async (email) => {
        if (email !== '9647701234567@phone.mushtarak.net') {
          const error = new Error('missing');
          error.code = 'auth/user-not-found';
          throw error;
        }
        return { uid: 'u1' };
      },
      updateUser: async (uid, changes) => updated.push([uid, changes.password]),
      deleteUser: async (uid) => {
        if (uid === 'gone') {
          const error = new Error('missing');
          error.code = 'auth/user-not-found';
          throw error;
        }
        updated.push(['deleted', uid]);
      },
    },
    messaging: {
      sendEachForMulticast: async (message) => {
        sent.push(message);
        return {
          responses: [
            { success: true },
            { success: false, error: { code: 'messaging/registration-token-not-registered' } },
            { success: false, error: { code: 'messaging/internal-error' } },
          ],
        };
      },
    },
  });
  assert.equal(await admin.setPassword('9647701234567', 'new-pass'), true);
  assert.deepEqual(updated, [['u1', 'new-pass']]);
  assert.equal(await admin.setPassword('9647800000000', 'x'), false);
  await admin.deleteUser('u1');
  assert.deepEqual(updated.at(-1), ['deleted', 'u1']);
  await admin.deleteUser('gone'); // حُذف من قبل: لا خطأ.
  const result = await admin.sendPush(['a', 'b', 'c'], { title: 'T', body: 'B', data: { kind: 'k' } });
  assert.deepEqual(result.invalidTokens, ['b']);
  assert.equal(sent[0].notification.title, 'T');
  assert.equal(sent[0].data.kind, 'k');
});

test('the agent push sender sends high-priority multicast and reports only dead tokens', async () => {
  const { createPushSender } = require('./server');
  const sent = [];
  const sender = createPushSender({
    sendEachForMulticast: async (message) => {
      sent.push(message);
      return {
        responses: [
          { success: false, error: { code: 'messaging/invalid-registration-token' } },
          { success: true },
        ],
      };
    },
  });
  assert.deepEqual(await sender.sendPush([], { title: 'T', body: 'B' }), { invalidTokens: [] });
  assert.equal(sent.length, 0);
  const result = await sender.sendPush(['x', 'y'], { title: 'T', body: 'B', data: { id: 7 } });
  assert.deepEqual(result.invalidTokens, ['x']);
  assert.equal(sent[0].android.priority, 'high');
  assert.equal(sent[0].data.id, '7');
});

test('agent device routes register and unregister for eligible agents only', async () => {
  const { MemoryDb } = require('./portal_db');
  const { createAgentNotifier } = require('./agent_notifications');
  const temp = createTempStore();
  const db = new MemoryDb({});
  const agentNotifier = createAgentNotifier({ db, adminUid: 'uid-admin' });
  const eligible = new Set(['uid-agent-a']);
  const app = createApp({
    config: testConfig(temp.filePath),
    verifyIdToken: async (token) => ({ uid: token }),
    authorizeAccount: async (uid) => eligible.has(uid),
    fetchImpl: createWahaStub().fetchImpl,
    agentNotifier,
  });
  try {
    await withServer(app, async (baseUrl) => {
      const post = (token, route, body) =>
        fetch(`${baseUrl}/api/v1${route}`, {
          method: 'POST',
          headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
          body: JSON.stringify(body),
        });
      const device = { token: 'fcm-token-aaaaaaaaaaaaaaaaaaaaaaaa', platform: 'android' };
      assert.equal((await post('uid-expired', '/agent/devices', device)).status, 403);
      const bad = await post('uid-agent-a', '/agent/devices', { token: 'x' });
      assert.equal(bad.status, 400);
      assert.equal((await bad.json()).error, 'validation_failed');
      assert.equal((await post('uid-agent-a', '/agent/devices', device)).status, 200);
      assert.equal(Object.keys(await db.get('agentPush/devices/uid-agent-a')).length, 1);
      assert.equal((await post('uid-agent-a', '/agent/devices/unregister', device)).status, 200);
      assert.equal(Object.keys((await db.get('agentPush/devices/uid-agent-a')) || {}).length, 0);
    });
  } finally {
    temp.cleanup();
  }
});

test('loadConfig reads the football-data token (empty by default)', () => {
  const store = createTempStore();
  try {
    assert.equal(testConfig(store.filePath).footballDataToken, '');
    assert.equal(testConfig(store.filePath, { FOOTBALL_DATA_TOKEN: ' abc ' }).footballDataToken, 'abc');
  } finally {
    store.cleanup();
  }
});
