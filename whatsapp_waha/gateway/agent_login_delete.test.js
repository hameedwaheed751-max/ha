'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { createApp, loadConfig } = require('./server');

const ADMIN = 'uid-admin';

async function withApp({ caller, agentLoginAdmin }, action) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'netagent-login-del-'));
  const app = createApp({
    config: loadConfig({
      PORT: '0',
      WAHA_BASE_URL: 'http://waha:3000',
      WAHA_API_KEY: 'test-only-server-key-not-for-production',
      WAHA_IDEMPOTENCY_FILE: path.join(dir, 'idem.json'),
      CORS_ALLOWED_ORIGINS: 'http://localhost:60518',
      NETAGENT_ADMIN_UID: ADMIN,
      UPLOADS_DIR: path.join(dir, 'uploads'),
    }),
    verifyIdToken: async () => ({ uid: caller }),
    authorizeAccount: async () => true,
    agentLoginAdmin,
  });
  const server = app.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  try {
    const base = `http://127.0.0.1:${server.address().port}`;
    await action((uid) =>
      fetch(`${base}/api/v1/admin/agents/${uid}/login`, {
        method: 'DELETE',
        headers: { Authorization: 'Bearer t' },
      }),
    );
  } finally {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

function fakeAdmin({ exists = false } = {}) {
  const deleted = [];
  return {
    deleted,
    agentDataExists: async () => exists,
    deleteLogin: async (uid) => deleted.push(uid),
  };
}

test('المدير يحذف حساب دخول وكيل حُذفت بياناته', async () => {
  const admin = fakeAdmin();
  await withApp({ caller: ADMIN, agentLoginAdmin: admin }, async (del) => {
    const res = await del('agent1');
    assert.equal(res.status, 200);
    assert.deepEqual(await res.json(), { success: true });
  });
  assert.deepEqual(admin.deleted, ['agent1']);
});

test('غير المدير لا يحذف', async () => {
  const admin = fakeAdmin();
  await withApp({ caller: 'agent2', agentLoginAdmin: admin }, async (del) => {
    assert.equal((await del('agent1')).status, 403);
  });
  assert.deepEqual(admin.deleted, []);
});

test('لا يُحذف حساب وكيل ما زالت بياناته موجودة', async () => {
  const admin = fakeAdmin({ exists: true });
  await withApp({ caller: ADMIN, agentLoginAdmin: admin }, async (del) => {
    const res = await del('agent1');
    assert.equal(res.status, 409);
    assert.equal((await res.json()).error, 'agent_data_exists');
  });
  assert.deepEqual(admin.deleted, []);
});

test('لا يحذف المدير حسابه ولا معرفاً غير صالح', async () => {
  const admin = fakeAdmin();
  await withApp({ caller: ADMIN, agentLoginAdmin: admin }, async (del) => {
    assert.equal((await del(ADMIN)).status, 400);
    assert.equal((await del('a.b%2Fc')).status, 400);
  });
  assert.deepEqual(admin.deleted, []);
});

test('بلا صلاحيات الخادم يرجع 503', async () => {
  await withApp({ caller: ADMIN, agentLoginAdmin: null }, async (del) => {
    assert.equal((await del('agent1')).status, 503);
  });
});
