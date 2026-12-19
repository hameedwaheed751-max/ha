'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { rules, TawlaError, createTawlaGames, TARGET } = require('./fun_tawla');
const { MemoryDb } = require('./portal_db');

// ---------------------------------------------------------------------------
// القواعد: الأمثلة المشتركة مع التطبيق

function positionOf(c) {
  const points = new Array(24).fill(0);
  for (const [k, v] of Object.entries(c.points)) points[Number(k) - 1] = v;
  return { points, bar: [...c.bar], off: [...c.off] };
}

const cases = JSON.parse(fs.readFileSync(path.join(__dirname, 'fun_tawla.cases.json'), 'utf8')).cases;

test('rules: every case in fun_tawla.cases.json', () => {
  assert.ok(cases.length >= 12);
  for (const c of cases) {
    const pos = positionOf(c);
    const turns = rules.legalTurns(pos, c.player, c.dice);
    const keys = [...new Set(turns.map((t) => rules.keyOf(rules.applyTurn(pos, c.player, t))))].sort();
    assert.deepEqual(keys, [...c.results].sort(), c.name);
    assert.equal(Math.max(...turns.map((t) => t.length)), c.max_steps, c.name);
  }
});

test('rules: the cases match the app copy', (t) => {
  const app = 'C:/Mushtaraknet/test/fixtures/tawla_cases.json';
  if (!fs.existsSync(app)) return t.skip('app repo not here');
  assert.deepEqual(JSON.parse(fs.readFileSync(app, 'utf8')).cases, cases);
});

test('rules: encode/decode keep the position', () => {
  const p = rules.initial();
  assert.equal(rules.keyOf(rules.decode(rules.encode(p))), rules.keyOf(p));
  assert.equal(TARGET, 3);
});

// ---------------------------------------------------------------------------
// خدمة الألعاب

const SEC = 1000;
const HOUR = 60 * 60 * SEC;
const DAY = 24 * HOUR;
const NOW = Date.parse('2026-12-19T09:00:00Z');
const ali = { accountId: 'acc-ali', name: 'علي' };
const sara = { accountId: 'acc-sara', name: 'سارة' };
const omar = { accountId: 'acc-omar', name: 'عمر' };

/// random يعطي الزهر المطلوب من [dice] بالترتيب، وإلا قيماً ثابتة البذرة.
function setup() {
  const db = new MemoryDb();
  let clock = NOW;
  const notices = [];
  const pushes = [];
  const dice = [];
  let seed = 7;
  const random = () => {
    if (dice.length) return (dice.shift() - 1) / 6 + 0.01;
    seed = (seed * 1664525 + 1013904223) >>> 0;
    return seed / 0x100000000;
  };
  const g = createTawlaGames({
    db,
    now: () => clock,
    notify: async (accountId, n) => notices.push({ accountId, ...n }),
    push: async (accountId, n) => pushes.push({ accountId, ...n }),
    random,
  });
  return { db, g, notices, pushes, dice, advance: (ms) => { clock += ms; } };
}

async function rejects(promise, status, code) {
  await assert.rejects(promise, (e) => {
    assert.ok(e instanceof TawlaError, `not a TawlaError: ${e}`);
    assert.equal(e.code, code);
    assert.equal(e.status, status);
    return true;
  });
}

/// مباراة بدأت وعلي يبدأ بـ 6-1.
async function started() {
  const s = setup();
  const { code } = await s.g.create(ali);
  s.dice.push(6, 1);
  await s.g.join(sara, code);
  return { ...s, code };
}

/// يضع وضعاً وزهراً ودوراً في السجل مباشرة.
async function place(s, { pos, turn = 0, dice = [1, 2], scores = { p0: 0, p1: 0 } }) {
  const key = `subscriberPortal/tawlaGames/${s.code}`;
  const r = await s.db.get(key);
  await s.db.set(key, { ...r, round: { pos: rules.encode(pos), turn, dice }, scores });
  return (await s.db.get(key)).version;
}

const sparse = (points, bar = [0, 0], off = [0, 0]) => positionOf({ points, bar, off });

test('games: create gives a 6-digit code and a waiting view', async () => {
  const { g } = setup();
  const created = await g.create(ali);
  assert.match(created.code, /^[0-9]{6}$/);
  assert.equal(created.expires_at, new Date(NOW + 7 * DAY).toISOString());
  const v = await g.view(ali, created.code);
  assert.equal(v.state, 'waiting');
  assert.equal(v.my_turn, false);
  assert.equal(v.dice, null);
});

test('games: join rolls the opening, the higher starts with both dice', async () => {
  const s = setup();
  const { code } = await s.g.create(ali);
  s.dice.push(3, 3, 2, 5);
  s.advance(30 * SEC);
  const v = await s.g.join(sara, code);
  assert.equal(v.state, 'playing');
  assert.equal(v.me, 1);
  assert.equal(v.my_turn, true);
  assert.deepEqual(v.dice, [5, 2]);
  assert.equal(v.opponent_name, 'علي');
  const initial = rules.initial().points;
  assert.deepEqual(v.points, initial);
  assert.deepEqual([v.my_bar, v.their_bar, v.my_off, v.their_off], [0, 0, 0, 0]);
  assert.equal(s.pushes.length, 1);
  assert.equal(s.pushes[0].accountId, 'acc-ali');
  assert.equal(s.pushes[0].title, 'بدأت مباراة الطاولي مع سارة');
  const owner = await s.g.view(ali, code);
  assert.deepEqual(owner.points, initial);
  assert.equal(owner.my_turn, false);
  assert.deepEqual(owner.dice, [5, 2]);
});

test('games: a legal turn is applied and dice are rolled for the other player', async () => {
  const s = await started();
  const v0 = await s.g.view(ali, s.code);
  assert.deepEqual(v0.dice, [6, 1]);
  s.advance(30 * SEC);
  s.dice.push(3, 2);
  const v = await s.g.move(ali, s.code, { steps: [[13, 7], [8, 7]], version: v0.version });
  assert.equal(v.my_turn, false);
  assert.equal(v.points[6], 2);
  assert.equal(v.points[12], 4);
  assert.equal(v.points[7], 2);
  assert.deepEqual(v.last, { by: 'me', steps: [[13, 7], [8, 7]], dice: [6, 1] });
  const other = await s.g.view(sara, s.code);
  assert.equal(other.my_turn, true);
  assert.deepEqual(other.dice, [3, 2]);
  assert.deepEqual(other.last, { by: 'them', steps: [[13, 7], [8, 7]], dice: [6, 1] });
  // بيت علي 7 هو بيت سارة 18.
  assert.equal(other.points[17], -2);
  assert.deepEqual(s.pushes.at(-1), { accountId: 'acc-sara', title: 'دورك في الطاولي مع علي', body: 'الزهر 3 و2، العب دورك' });
});

test('games: no push when the other player is watching', async () => {
  const s = await started();
  const v0 = await s.g.view(ali, s.code);
  await s.g.view(sara, s.code);
  const before = s.pushes.length;
  await s.g.move(ali, s.code, { steps: [[13, 7], [8, 7]], version: v0.version });
  assert.equal(s.pushes.length, before);
});

test('games: an illegal turn or one with fewer steps is refused and nothing changes', async () => {
  const s = await started();
  const v0 = await s.g.view(ali, s.code);
  await rejects(s.g.move(ali, s.code, { steps: [[13, 6]], version: v0.version }), 400, 'illegal_move');
  await rejects(s.g.move(ali, s.code, { steps: [[13, 7]], version: v0.version }), 400, 'illegal_move');
  await rejects(s.g.move(ali, s.code, { steps: [[13, 'x']], version: v0.version }), 400, 'validation_failed');
  await rejects(s.g.move(ali, s.code, { steps: [], version: v0.version }), 400, 'illegal_move');
  const v = await s.g.view(ali, s.code);
  assert.equal(v.version, v0.version);
  assert.deepEqual(v.points, v0.points);
});

test('games: not your turn, and a stale version, are refused', async () => {
  const s = await started();
  const v0 = await s.g.view(ali, s.code);
  await rejects(s.g.move(sara, s.code, { steps: [[13, 7], [8, 7]], version: v0.version }), 409, 'not_your_turn');
  await rejects(s.g.move(ali, s.code, { steps: [[13, 7], [8, 7]], version: v0.version - 1 }), 409, 'stale_game');
});

test('games: an empty turn is accepted only when no move exists', async () => {
  const s = await started();
  const version = await place(s, { pos: sparse({ 8: 1, 19: -2, 20: -2 }, [1, 0]), dice: [6, 5] });
  s.dice.push(4, 4);
  const v = await s.g.move(ali, s.code, { steps: [], version });
  assert.equal(v.my_turn, false);
  assert.deepEqual(v.last, { by: 'me', steps: [], dice: [6, 5] });
  const other = await s.g.view(sara, s.code);
  assert.deepEqual(other.dice, [4, 4]);
});

test('games: winning a round adds 1, mars adds 2, and the winner starts the next', async () => {
  const s = await started();
  let version = await place(s, { pos: sparse({ 1: 1, 20: -12 }, [0, 0], [14, 3]), dice: [1, 2] });
  s.dice.push(4, 2);
  let v = await s.g.move(ali, s.code, { steps: [[1, 0]], version });
  assert.deepEqual([v.my_score, v.their_score, v.round_no], [1, 0, 2]);
  assert.deepEqual(v.last_round, { no: 1, outcome: 'win', points: 1, mars: false });
  assert.equal(v.my_turn, true);
  assert.deepEqual(v.dice, [4, 2]);
  assert.deepEqual(v.points, rules.initial().points);
  const lost = await s.g.view(sara, s.code);
  assert.deepEqual(lost.last_round, { no: 1, outcome: 'lose', points: 1, mars: false });

  version = await place(s, { pos: sparse({ 1: 1, 20: -15 }, [0, 0], [14, 0]), dice: [1, 2], scores: { p0: 0, p1: 0 } });
  v = await s.g.move(ali, s.code, { steps: [[1, 0]], version });
  assert.deepEqual(v.last_round.points, 2);
  assert.equal(v.last_round.mars, true);
  assert.equal(v.my_score, 2);
});

test('games: reaching 3 ends the match and notifies both', async () => {
  const s = await started();
  const version = await place(s, { pos: sparse({ 1: 1, 20: -12 }, [0, 0], [14, 3]), dice: [1, 2], scores: { p0: 2, p1: 1 } });
  const v = await s.g.move(ali, s.code, { steps: [[1, 0]], version });
  assert.equal(v.state, 'over');
  assert.deepEqual(v.result, { outcome: 'win', reason: 'score' });
  assert.equal(v.dice, null);
  assert.equal(v.my_turn, false);
  const other = await s.g.view(sara, s.code);
  assert.deepEqual(other.result, { outcome: 'lose', reason: 'score' });
  assert.deepEqual(s.notices.map((n) => [n.accountId, n.title]), [
    ['acc-ali', 'انتهت مباراة الطاولي مع سارة'],
    ['acc-sara', 'انتهت مباراة الطاولي مع علي'],
  ]);
  assert.equal(s.notices[0].body, 'فزت 🎉 · النتيجة 3 – 1');
  await rejects(s.g.move(ali, s.code, { steps: [], version: v.version }), 409, 'game_over');
});

test('games: resign ends the match for the other player', async () => {
  const s = await started();
  const v = await s.g.resign(sara, s.code);
  assert.equal(v.state, 'over');
  assert.deepEqual(v.result, { outcome: 'lose', reason: 'resign' });
  assert.deepEqual((await s.g.view(ali, s.code)).result, { outcome: 'win', reason: 'resign' });
});

test('games: 48h idle ends the match for the waiting player', async () => {
  const s = await started();
  s.advance(49 * HOUR);
  const v = await s.g.view(sara, s.code);
  assert.equal(v.state, 'over');
  assert.deepEqual(v.result, { outcome: 'win', reason: 'timeout' });
});

test('games: strangers, own games and taken games', async () => {
  const s = await started();
  await rejects(s.g.view(omar, s.code), 404, 'game_not_found');
  await rejects(s.g.join(omar, s.code), 409, 'game_taken');
  const { code } = await s.g.create(ali);
  await rejects(s.g.join(ali, code), 409, 'own_game');
  await rejects(s.g.view(ali, '12'), 404, 'game_not_found');
});

test('games: five active games limit', async () => {
  const { g } = setup();
  for (let i = 0; i < 5; i += 1) await g.create(ali);
  await rejects(g.create(ali), 429, 'too_many_games');
});

test('games: mine lists my games with the turn and scores', async () => {
  const s = await started();
  const { games } = await s.g.mine(ali);
  assert.equal(games.length, 1);
  assert.equal(games[0].code, s.code);
  assert.equal(games[0].state, 'playing');
  assert.equal(games[0].my_turn, true);
  assert.equal(games[0].opponent_name, 'سارة');
  assert.deepEqual([games[0].my_score, games[0].their_score], [0, 0]);
});

test('games: prune removes games idle for 30 days', async () => {
  const s = await started();
  s.advance(31 * DAY);
  assert.equal(await s.g.prune(), 1);
  assert.equal(await s.db.get(`subscriberPortal/tawlaGames/${s.code}`), null);
});

// ---------------------------------------------------------------------------
// وقت التفكير: 30 ثانية لكل دور، ثم رصيد 5 دقائق للمباراة.

const MIN = 60 * SEC;

test('clock: a new match gives both players 5 minutes, and the view counts the turn down', async () => {
  const s = await started();
  let v = await s.g.view(ali, s.code);
  assert.deepEqual(v.clock, { my_bank_ms: 5 * MIN, their_bank_ms: 5 * MIN, turn_left_ms: 5 * MIN + 30 * SEC, turn_free_ms: 30 * SEC });
  s.advance(40 * SEC);
  v = await s.g.view(sara, s.code);
  assert.equal(v.clock.turn_left_ms, 5 * MIN - 10 * SEC);
  assert.equal(v.clock.their_bank_ms, 5 * MIN);
});

test('clock: the free 30 seconds cost nothing, and time over it comes off the mover', async () => {
  const s = await started();
  s.advance(20 * SEC);
  s.dice.push(3, 2);
  let v = await s.g.move(ali, s.code, { steps: [[13, 7], [8, 7]], version: 1 });
  assert.equal(v.clock.my_bank_ms, 5 * MIN);
  // سارة تفكّر 90 ثانية: 60 منها من رصيدها.
  s.advance(90 * SEC);
  const turn = await s.g.view(sara, s.code);
  s.dice.push(1, 2);
  v = await s.g.move(sara, s.code, { steps: rules.legalTurns(sparseFromView(turn), 0, turn.dice)[0], version: turn.version });
  assert.equal(v.clock.my_bank_ms, 4 * MIN);
  assert.equal(v.clock.their_bank_ms, 5 * MIN);
  assert.equal(v.clock.turn_left_ms, 5 * MIN + 30 * SEC);
});

test('clock: running out of time loses the match for whoever has the turn', async () => {
  const s = await started();
  s.advance(5 * MIN + 31 * SEC);
  const v = await s.g.view(sara, s.code);
  assert.equal(v.state, 'over');
  assert.deepEqual(v.result, { outcome: 'win', reason: 'timeout' });
  assert.equal(v.clock, null);
  assert.ok(s.notices.some((n) => n.accountId === 'acc-ali' && n.body.includes('انتهى وقت التفكير')));
});

test('clock: a move sent after the time ran out is refused and the match ends', async () => {
  const s = await started();
  s.advance(6 * MIN);
  await rejects(s.g.move(ali, s.code, { steps: [[13, 7], [8, 7]], version: 1 }), 409, 'game_over');
  const v = await s.g.view(ali, s.code);
  assert.deepEqual(v.result, { outcome: 'lose', reason: 'timeout' });
});

test('clock: an old match without a clock keeps the 48 hour rule only', async () => {
  const s = await started();
  const key = `subscriberPortal/tawlaGames/${s.code}`;
  const r = await s.db.get(key);
  delete r.clock;
  await s.db.set(key, r);
  s.advance(HOUR);
  const v = await s.g.view(sara, s.code);
  assert.equal(v.state, 'playing');
  assert.equal(v.clock, null);
  s.dice.push(3, 2);
  const moved = await s.g.move(ali, s.code, { steps: [[13, 7], [8, 7]], version: 1 });
  assert.equal(moved.clock, null);
});

/// الوضع من عرض اللاعب كأنه لاعب 0.
function sparseFromView(v) {
  return { points: [...v.points], bar: [v.my_bar, v.their_bar], off: [v.my_off, v.their_off] };
}
