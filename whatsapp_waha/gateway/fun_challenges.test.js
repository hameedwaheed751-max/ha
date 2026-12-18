'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const { MemoryDb } = require('./portal_db');
const { createChallenges, ChallengeError } = require('./fun_challenges');

const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const NOW = Date.parse('2026-12-17T09:00:00Z');
const QS = [0, 5, 9, 12, 40, 77, 100, 150, 200, 438];

const ali = { accountId: 'acc-ali', name: 'علي' };
const sara = { accountId: 'acc-sara', name: 'سارة' };
const omar = { accountId: 'acc-omar', name: 'عمر' };

function setup({ random = Math.random } = {}) {
  const db = new MemoryDb();
  let clock = NOW;
  const notices = [];
  const c = createChallenges({
    db,
    now: () => clock,
    random,
    notify: async (accountId, n) => notices.push({ accountId, ...n }),
  });
  return { db, c, notices, advance: (ms) => { clock += ms; } };
}

async function rejects(promise, status, code) {
  await assert.rejects(promise, (e) => {
    assert.ok(e instanceof ChallengeError, `not a ChallengeError: ${e}`);
    assert.equal(e.code, code);
    assert.equal(e.status, status);
    return true;
  });
}

test('create returns a six-letter code that expires in seven days', async () => {
  const { c } = setup();
  const r = await c.create(ali, { questions: QS, score: 8 });
  assert.match(r.code, /^[A-HJ-NP-Z2-9]{6}$/);
  assert.equal(r.expires_at, new Date(NOW + 7 * DAY).toISOString());
});

test('create rejects anything but ten distinct question numbers and a score of 0..10', async () => {
  const { c } = setup();
  const bad = [
    { questions: QS.slice(0, 9), score: 5 },
    { questions: [...QS.slice(0, 9), 0], score: 5 },
    { questions: [...QS.slice(0, 9), -1], score: 5 },
    { questions: [...QS.slice(0, 9), 10000], score: 5 },
    { questions: [...QS.slice(0, 9), 1.5], score: 5 },
    { questions: 'x', score: 5 },
    { questions: QS, score: 11 },
    { questions: QS, score: -1 },
    { questions: QS, score: '5' },
  ];
  for (const body of bad) await rejects(c.create(ali, body), 400, 'validation_failed');
});

test('a code collision picks another code', async () => {
  // أول رمزين متطابقان، ثم رمز مختلف.
  const seq = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5];
  let i = 0;
  const { c } = setup({ random: () => seq[i++ % seq.length] });
  const a = await c.create(ali, { questions: QS, score: 1 });
  const b = await c.create(sara, { questions: QS, score: 2 });
  assert.notEqual(a.code, b.code);
});

test('lookup accepts the code in any case and never reveals the owner score', async () => {
  const { c } = setup();
  const { code } = await c.create(ali, { questions: QS, score: 8 });
  const info = await c.lookup(sara, ` ${code.toLowerCase()} `);
  assert.deepEqual(info, { code, owner_name: 'علي', questions: QS });
});

test('lookup refuses the owner, unknown codes, expired and taken challenges', async () => {
  const { c, advance } = setup();
  const { code } = await c.create(ali, { questions: QS, score: 8 });
  await rejects(c.lookup(ali, code), 409, 'own_challenge');
  await rejects(c.lookup(sara, 'ZZZZZZ'), 404, 'challenge_not_found');
  await rejects(c.lookup(sara, 'bad!'), 404, 'challenge_not_found');
  await c.answer(sara, code, { score: 6 });
  await rejects(c.lookup(omar, code), 409, 'challenge_taken');
  const late = await c.create(ali, { questions: QS, score: 3 });
  advance(7 * DAY + 1);
  await rejects(c.lookup(sara, late.code), 410, 'challenge_expired');
});

test('answer gives the result from the friend side and tells the owner', async () => {
  const { c, notices } = setup();
  const { code } = await c.create(ali, { questions: QS, score: 8 });
  const r = await c.answer(sara, code, { score: 6 });
  assert.deepEqual(r, { owner_name: 'علي', owner_score: 8, my_score: 6, outcome: 'lose' });
  assert.deepEqual(notices, [{
    accountId: 'acc-ali',
    title: 'انتهى تحدّيك مع سارة',
    body: 'أنت 8 · سارة 6، فزت 🎉',
  }]);
  await rejects(c.answer(sara, code, { score: 10 }), 409, 'challenge_taken');
  await rejects(c.answer(omar, code, { score: 10 }), 409, 'challenge_taken');
  assert.equal(notices.length, 1);
});

test('answer outcomes: win and draw, with matching notices', async () => {
  const { c, notices } = setup();
  const a = await c.create(ali, { questions: QS, score: 4 });
  assert.equal((await c.answer(sara, a.code, { score: 9 })).outcome, 'win');
  const b = await c.create(ali, { questions: QS, score: 7 });
  assert.equal((await c.answer(omar, b.code, { score: 7 })).outcome, 'draw');
  assert.deepEqual(notices.map((n) => n.body), ['أنت 4 · سارة 9، خسرت', 'أنت 7 · عمر 7، تعادل']);
});

test('answer validates the score and refuses the owner', async () => {
  const { c } = setup();
  const { code } = await c.create(ali, { questions: QS, score: 8 });
  await rejects(c.answer(sara, code, { score: 12 }), 400, 'validation_failed');
  await rejects(c.answer(ali, code, { score: 5 }), 409, 'own_challenge');
});

test('mine lists both sides newest first with their status', async () => {
  const { c, advance } = setup();
  const old = await c.create(ali, { questions: QS, score: 5 });
  advance(HOUR);
  const played = await c.create(ali, { questions: QS, score: 8 });
  await c.answer(sara, played.code, { score: 6 });
  advance(HOUR);
  const theirs = await c.create(omar, { questions: QS, score: 3 });
  await c.answer(ali, theirs.code, { score: 3 });
  advance(HOUR);
  const waiting = await c.create(ali, { questions: QS, score: 9 });

  const list = await c.mine(ali);
  assert.deepEqual(list.map((e) => [e.code, e.role, e.status, e.my_score, e.their_score, e.opponent_name]), [
    [waiting.code, 'owner', 'waiting', 9, null, null],
    [theirs.code, 'friend', 'draw', 3, 3, 'عمر'],
    [played.code, 'owner', 'win', 8, 6, 'سارة'],
    [old.code, 'owner', 'waiting', 5, null, null],
  ]);
  assert.deepEqual((await c.mine(sara)).map((e) => [e.role, e.status]), [['friend', 'lose']]);

  advance(7 * DAY);
  assert.equal((await c.mine(ali)).find((e) => e.code === old.code).status, 'expired');
});

test('mine shows at most twenty, and the twenty-first challenge in a day is refused', async () => {
  const { c, advance } = setup();
  for (let i = 0; i < 20; i += 1) await c.create(ali, { questions: QS, score: i % 11 });
  await rejects(c.create(ali, { questions: QS, score: 1 }), 429, 'too_many_challenges');
  assert.equal((await c.mine(ali)).length, 20);
  advance(DAY + 1);
  await c.create(ali, { questions: QS, score: 1 });
  assert.equal((await c.mine(ali)).length, 20);
});

test('prune deletes challenges older than thirty days with their index entries', async () => {
  const { c, db, advance } = setup();
  const old = await c.create(ali, { questions: QS, score: 5 });
  await c.answer(sara, old.code, { score: 2 });
  advance(31 * DAY);
  const fresh = await c.create(ali, { questions: QS, score: 5 });
  assert.equal(await c.prune(), 1);
  assert.equal(await db.get(`subscriberPortal/challenges/${old.code}`), null);
  assert.deepEqual(Object.keys(await db.get('subscriberPortal/challengeIndex/acc-ali')), [fresh.code]);
  assert.deepEqual(Object.keys((await db.get('subscriberPortal/challengeIndex/acc-sara')) || {}), []);
});
