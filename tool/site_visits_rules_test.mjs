// Run: start the RTDB emulator on port 9123
//   java -jar ~/.cache/firebase/emulators/firebase-database-emulator-v4.11.2.jar --port 9123
// then: node tool/site_visits_rules_test.mjs database.rules.json
// Tests the `siteVisits` rules (عدّاد زيارات موقع التطبيقين wakeelnet.web.app):
// any visitor may only add one, never read, reset or delete; only the admin reads.
import { readFileSync } from 'node:fs';

const BASE = process.env.EMU_BASE || 'http://127.0.0.1:9123';
const NS = 'rulestest';
const ADMIN = 'wE10WciDVudIOJziBurjhBxpDfO2';
const rulesPath = process.argv[2];

const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const token = (uid) => uid === 'owner' ? 'owner' :
  `${b64({ alg: 'none', kid: 'fakekid', typ: 'JWT' })}.${b64({
    uid, sub: uid, user_id: uid, iat: 1, exp: 9999999999, auth_time: 1,
    firebase: { sign_in_provider: 'password', identities: {} },
    aud: 'rulestest', iss: 'https://securetoken.google.com/rulestest',
  })}.`;

async function req(method, path, uid, body) {
  const headers = {};
  let auth = '';
  if (uid === 'owner') headers.Authorization = 'Bearer owner';
  else if (uid) auth = `&auth=${token(uid)}`;
  const res = await fetch(`${BASE}/${path}.json?ns=${NS}${auth}`, {
    method, headers, body: body === undefined ? undefined : JSON.stringify(body),
  });
  return res.status;
}

async function value(path) {
  const res = await fetch(`${BASE}/${path}.json?ns=${NS}`, {
    headers: { Authorization: 'Bearer owner' },
  });
  return res.json();
}

let failures = 0;
async function check(name, expectOk, promise) {
  const status = await promise;
  const ok = status >= 200 && status < 300;
  const pass = ok === expectOk;
  if (!pass) failures++;
  console.log(`${pass ? 'PASS' : 'FAIL'} ${name} (HTTP ${status}, expected ${expectOk ? 'allowed' : 'denied'})`);
}
function expectEqual(name, actual, expected) {
  const pass = JSON.stringify(actual) === JSON.stringify(expected);
  if (!pass) failures++;
  console.log(`${pass ? 'PASS' : 'FAIL'} ${name} (got ${JSON.stringify(actual)}, expected ${JSON.stringify(expected)})`);
}

const rules = readFileSync(rulesPath, 'utf8');
const s = await fetch(`${BASE}/.settings/rules.json?ns=${NS}`, {
  method: 'PUT', headers: { Authorization: 'Bearer owner' }, body: rules,
});
if (!s.ok) { console.log('rules load failed', s.status, await s.text()); process.exit(1); }

await req('PUT', '', 'owner', {
  siteVisits: { total: 10, days: { '2026-12-25': 4 }, months: { '2026-12': 10 } },
});

const inc = { '.sv': { increment: 1 } };
const visit = (day, month) => ({
  total: inc, [`days/${day}`]: inc, [`months/${month}`]: inc,
});

// a visitor (no sign-in) counts one visit on a new day and an existing month
await check('visitor adds one visit', true,
  req('PATCH', 'siteVisits', null, visit('2026-12-26', '2026-12')));
expectEqual('counts went up by one', await value('siteVisits'), {
  days: { '2026-12-25': 4, '2026-12-26': 1 }, months: { '2026-12': 11 }, total: 11,
});

// increments again on the same day
await check('second visit same day', true,
  req('PATCH', 'siteVisits', null, visit('2026-12-26', '2026-12')));
expectEqual('day is now 2', await value('siteVisits/days/2026-12-26'), 2);

// cannot jump, reset, delete, or write text
await check('cannot add more than one', false,
  req('PATCH', 'siteVisits', null, { total: { '.sv': { increment: 5 } } }));
await check('cannot set the total directly', false,
  req('PUT', 'siteVisits/total', null, 999));
await check('cannot reset to zero', false,
  req('PUT', 'siteVisits/total', null, 0));
await check('cannot delete the total', false,
  req('DELETE', 'siteVisits/total', null));
await check('cannot delete a day', false,
  req('DELETE', 'siteVisits/days/2026-12-25', null));
await check('cannot delete everything', false,
  req('DELETE', 'siteVisits', null));
await check('cannot write text', false,
  req('PUT', 'siteVisits/days/2026-12-27', null, 'x'));
await check('cannot use a bad day key', false,
  req('PATCH', 'siteVisits', null, { 'days/hello': inc }));
await check('cannot use a bad month key', false,
  req('PATCH', 'siteVisits', null, { 'months/2026-1': inc }));
await check('cannot add other keys', false,
  req('PATCH', 'siteVisits', null, { spam: inc }));
await check('cannot write outside siteVisits', false,
  req('PUT', 'publicConfig/x', null, 1));

// where visitors come from: one known source, plus one
await check('visit counts its source', true,
  req('PATCH', 'siteVisits', null, { ...visit('2026-12-26', '2026-12'), 'sources/whatsapp': inc }));
expectEqual('source is 1', await value('siteVisits/sources/whatsapp'), 1);
await check('direct is a source', true,
  req('PATCH', 'siteVisits', null, { 'sources/direct': inc }));
await check('cannot use an unknown source', false,
  req('PATCH', 'siteVisits', null, { 'sources/evil': inc }));
await check('cannot jump a source', false,
  req('PUT', 'siteVisits/sources/google', null, 50));
await check('cannot delete a source', false,
  req('DELETE', 'siteVisits/sources/whatsapp', null));

// reading
await check('visitor cannot read', false, req('GET', 'siteVisits', null));
await check('another agent cannot read', false, req('GET', 'siteVisits', 'a1'));
await check('admin reads the counts', true, req('GET', 'siteVisits', ADMIN));

console.log(failures === 0 ? '\nALL PASS' : `\n${failures} FAILED`);
process.exit(failures === 0 ? 0 : 1);
