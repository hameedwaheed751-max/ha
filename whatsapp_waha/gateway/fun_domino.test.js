'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const { rules, DominoError } = require('./fun_domino');

const round = (o) => ({ boneyard: [], chain: [], root: 0, turn: 0, passes: 0, ...o });

function throwsCode(fn, status, code) {
  assert.throws(fn, (e) => {
    assert.ok(e instanceof DominoError, `not a DominoError: ${e}`);
    assert.equal(e.status, status);
    assert.equal(e.code, code);
    return true;
  });
}

test('rules: deal gives 7 and 7 with 14 in the pile from the full set', () => {
  const r = rules.dealRound(Math.random);
  assert.equal(r.hands[0].length, 7);
  assert.equal(r.hands[1].length, 7);
  assert.equal(r.boneyard.length, 14);
  const all = [...r.hands[0], ...r.hands[1], ...r.boneyard].map(([a, b]) => `${Math.min(a, b)}${Math.max(a, b)}`);
  assert.equal(new Set(all).size, 28);
  assert.deepEqual(r.chain, []);
  assert.equal(r.passes, 0);
  assert.equal(r.root, 0);
});

test('rules: the starter holds the highest double, else the highest pips', () => {
  for (let i = 0; i < 50; i += 1) {
    const r = rules.dealRound(Math.random);
    const rank = (h) => h.reduce((m, [a, b]) => Math.max(m, a === b ? 100 + a : a + b), -1);
    const expected = rank(r.hands[1]) > rank(r.hands[0]) ? 1 : 0;
    assert.equal(r.turn, expected);
  }
});

test('rules: playing on the left flips the tile to match and bumps root', () => {
  let r = round({ hands: [[[3, 5], [1, 1]], [[5, 2], [6, 6]]], boneyard: [[0, 0]] });
  r = rules.applyMove(r, 0, { action: 'play', tile: [3, 5], end: 'right' });
  assert.deepEqual(r.chain, [[3, 5]]);
  assert.equal(r.turn, 1);
  r = rules.applyMove(r, 1, { action: 'play', tile: [5, 2], end: 'right' });
  assert.deepEqual(r.chain, [[3, 5], [5, 2]]);
  const r2 = round({ hands: [[[3, 4]], [[0, 0]]], chain: [[3, 5]] });
  const after = rules.applyMove(r2, 0, { action: 'play', tile: [3, 4], end: 'left' });
  assert.deepEqual(after.chain, [[4, 3], [3, 5]]);
  assert.equal(after.root, 1);
});

test('rules: equal ends offer the right end only', () => {
  const r = round({ hands: [[[4, 1]], [[0, 0]]], chain: [[4, 2], [2, 4]] });
  assert.deepEqual(rules.endsFor(r, [4, 1]), ['right']);
  assert.deepEqual(rules.endsFor(round({ hands: [[], []] }), [4, 1]), ['right']);
  assert.deepEqual(rules.endsFor(round({ hands: [[], []], chain: [[3, 5]] }), [3, 5]), ['left', 'right']);
  assert.deepEqual(rules.endsFor(round({ hands: [[], []], chain: [[3, 5]] }), [0, 1]), []);
});

test('rules: draw only when stuck, and the turn stays', () => {
  const stuck = round({ hands: [[[0, 1]], [[6, 6]]], chain: [[3, 5]], boneyard: [[2, 2], [3, 3]] });
  assert.equal(rules.canDraw(stuck, 0), true);
  const r = rules.applyMove(stuck, 0, { action: 'draw' });
  assert.equal(r.hands[0].length, 2);
  assert.equal(r.boneyard.length, 1);
  assert.equal(r.turn, 0);
  const notStuck = round({ hands: [[[5, 1]], [[6, 6]]], chain: [[3, 5]], boneyard: [[2, 2]] });
  assert.equal(rules.canDraw(notStuck, 0), false);
  throwsCode(() => rules.applyMove(notStuck, 0, { action: 'draw' }), 400, 'illegal_move');
});

test('rules: pass only when stuck with an empty pile', () => {
  const r0 = round({ hands: [[[0, 1]], [[6, 6]]], chain: [[3, 5]], boneyard: [[2, 2]] });
  assert.equal(rules.canPass(r0, 0), false);
  throwsCode(() => rules.applyMove(r0, 0, { action: 'pass' }), 400, 'illegal_move');
  const r = rules.applyMove({ ...r0, boneyard: [] }, 0, { action: 'pass' });
  assert.equal(r.turn, 1);
  assert.equal(r.passes, 1);
});

test('rules: two passes block; lower pips wins and equal pips is a draw', () => {
  let r = round({ hands: [[[0, 1]], [[6, 6]]], chain: [[3, 5]] });
  r = rules.applyMove(r, 0, { action: 'pass' });
  assert.equal(rules.isFinished(r), false);
  r = rules.applyMove(r, 1, { action: 'pass' });
  assert.equal(rules.isFinished(r), true);
  assert.equal(rules.winnerOf(r), 0);
  const tie = round({ hands: [[[0, 2]], [[1, 1]]], chain: [[3, 5]], passes: 2 });
  assert.equal(rules.winnerOf(tie), null);
  const done = round({ hands: [[], [[1, 1]]], chain: [[3, 5]] });
  assert.equal(rules.winnerOf(done), 0);
  assert.equal(rules.isFinished(done), true);
});

test('rules: playing the last tile ends the round and keeps the turn', () => {
  const r = rules.applyMove(round({ hands: [[[5, 1]], [[6, 6]]], chain: [[3, 5]] }), 0, {
    action: 'play', tile: [1, 5], end: 'right',
  });
  assert.equal(rules.isFinished(r), true);
  assert.equal(rules.winnerOf(r), 0);
  assert.equal(r.turn, 0);
});

test('rules: a tile not in hand, a wrong end or a bad action is illegal and changes nothing', () => {
  const r = round({ hands: [[[3, 4]], [[0, 0]]], chain: [[3, 5]] });
  const before = JSON.stringify(r);
  throwsCode(() => rules.applyMove(r, 0, { action: 'play', tile: [2, 2], end: 'left' }), 400, 'illegal_move');
  throwsCode(() => rules.applyMove(r, 0, { action: 'play', tile: [3, 4], end: 'right' }), 400, 'illegal_move');
  throwsCode(() => rules.applyMove(r, 0, { action: 'play', tile: [3, 4], end: 'up' }), 400, 'illegal_move');
  throwsCode(() => rules.applyMove(r, 0, { action: 'play', tile: 'x', end: 'left' }), 400, 'illegal_move');
  throwsCode(() => rules.applyMove(r, 0, { action: 'jump' }), 400, 'illegal_move');
  assert.equal(JSON.stringify(r), before);
});

test('rules: moving out of turn is refused', () => {
  const r = round({ hands: [[[3, 4]], [[5, 0]]], chain: [[3, 5]] });
  throwsCode(() => rules.applyMove(r, 1, { action: 'play', tile: [5, 0], end: 'right' }), 409, 'not_your_turn');
});

// ---------------------------------------------------------------------------
// خدمة الألعاب

const { MemoryDb } = require('./portal_db');
const { createDominoGames } = require('./fun_domino');

const SEC = 1000;
const HOUR = 60 * 60 * SEC;
const DAY = 24 * HOUR;
const NOW = Date.parse('2026-12-18T09:00:00Z');
const ali = { accountId: 'acc-ali', name: 'علي' };
const sara = { accountId: 'acc-sara', name: 'سارة' };
const omar = { accountId: 'acc-omar', name: 'عمر' };

function setup() {
  const db = new MemoryDb();
  let clock = NOW;
  const notices = [];
  const pushes = [];
  const g = createDominoGames({
    db,
    now: () => clock,
    notify: async (accountId, n) => notices.push({ accountId, ...n }),
    push: async (accountId, n) => pushes.push({ accountId, ...n }),
  });
  return { db, g, notices, pushes, advance: (ms) => { clock += ms; } };
}

async function rejects(promise, status, code) {
  await assert.rejects(promise, (e) => {
    assert.ok(e instanceof DominoError, `not a DominoError: ${e}`);
    assert.equal(e.code, code);
    assert.equal(e.status, status);
    return true;
  });
}

const memberOf = (p) => (p === 0 ? ali : sara);

// أول حركة مسموحة للاعب الذي عليه الدور.
function nextMove(view) {
  const r = { hands: [view.my_hand, []], chain: view.chain, boneyard: [], root: view.root, turn: 0, passes: 0 };
  for (const t of view.my_hand) {
    const ends = rules.endsFor(r, t);
    if (ends.length) return { action: 'play', tile: t, end: ends[0] };
  }
  return { action: view.can_draw ? 'draw' : 'pass' };
}

// التطبيق الجديد يطلب وقت التفكير عند الإنشاء والانضمام.
async function started() {
  const s = setup();
  const { code } = await s.g.create(ali, { clock: true });
  await s.g.join(sara, code, { clock: true });
  const v0 = await s.g.view(ali, code);
  return { ...s, code, starter: v0.my_turn ? 0 : 1 };
}

test('games: create gives a code; join deals 7 each and pushes the owner', async () => {
  const { g, pushes, notices, advance } = setup();
  const created = await g.create(ali);
  assert.match(created.code, /^[0-9]{6}$/);
  assert.equal(created.expires_at, new Date(NOW + 7 * DAY).toISOString());
  const waiting = await g.view(ali, created.code);
  assert.equal(waiting.state, 'waiting');
  assert.deepEqual(waiting.my_hand, []);
  // علي ترك شاشة الانتظار منذ أكثر من 20 ثانية ⇒ يصله إشعار البداية.
  advance(30 * SEC);
  const v = await g.join(sara, ` ${created.code.toLowerCase()} `);
  assert.equal(v.state, 'playing');
  assert.equal(v.me, 1);
  assert.equal(v.my_hand.length, 7);
  assert.equal(v.their_count, 7);
  assert.equal(v.boneyard_count, 14);
  assert.equal(v.opponent_name, 'علي');
  assert.equal(v.version, 1);
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].accountId, 'acc-ali');
  assert.equal(pushes[0].title, 'بدأت لعبة الدومينو مع سارة');
  assert.equal(notices.length, 0);
});

test('games: own, taken, unknown and expired codes are refused', async () => {
  const { g, advance } = setup();
  const { code } = await g.create(ali);
  await rejects(g.join(ali, code), 409, 'own_game');
  await rejects(g.join(sara, 'ZZZZZZ'), 404, 'game_not_found');
  await rejects(g.join(sara, 'bad'), 404, 'game_not_found');
  await g.join(sara, code);
  await rejects(g.join(omar, code), 409, 'game_taken');
  const late = await g.create(ali);
  advance(7 * DAY);
  await rejects(g.join(sara, late.code), 410, 'game_expired');
});

test('games: a sixth active game is refused for owner and friend', async () => {
  const { g } = setup();
  for (let i = 0; i < 5; i += 1) await g.create(ali);
  await rejects(g.create(ali), 429, 'too_many_games');
  const codes = [];
  for (let i = 0; i < 5; i += 1) codes.push((await g.create(omar)).code);
  for (let i = 0; i < 4; i += 1) await g.join(sara, codes[i]);
  await g.create(sara);
  await rejects(g.join(sara, codes[4]), 429, 'too_many_games');
});

test('games: a view never shows the other hand or the pile', async () => {
  const { g, code, db } = await started();
  const v = await g.view(ali, code);
  const record = await db.get(`subscriberPortal/dominoGames/${code}`);
  assert.deepEqual(v.my_hand, record.round.hands[0]);
  const text = JSON.stringify(v);
  for (const t of record.round.hands[1]) assert.ok(!text.includes(JSON.stringify(t)) || v.my_hand.some((m) => same(m, t)));
  assert.equal(v.boneyard, undefined);
  assert.equal(v.hands, undefined);
  assert.equal(v.their_count, 7);
});

const same = (x, y) => (x[0] === y[0] && x[1] === y[1]) || (x[0] === y[1] && x[1] === y[0]);

test('games: a stranger cannot see a game', async () => {
  const { g, code } = await started();
  await rejects(g.view(omar, code), 404, 'game_not_found');
  await rejects(g.move(omar, code, { action: 'pass', version: 1 }), 404, 'game_not_found');
});

test('games: a move with an old version is stale and not applied twice', async () => {
  const { g, code, starter } = await started();
  const me = memberOf(starter);
  const v = await g.view(me, code);
  const move = { ...nextMove(v), version: v.version };
  const after = await g.move(me, code, move);
  assert.equal(after.version, 2);
  assert.equal(after.my_hand.length, 6);
  await rejects(g.move(me, code, move), 409, 'stale_game');
  assert.equal((await g.view(me, code)).my_hand.length, 6);
});

test('games: moving out of turn, illegal tiles and bad versions are refused', async () => {
  const { g, code, starter } = await started();
  const waiting = memberOf(1 - starter);
  await rejects(g.move(waiting, code, { action: 'pass', version: 1 }), 409, 'not_your_turn');
  const me = memberOf(starter);
  await rejects(g.move(me, code, { action: 'play', tile: [9, 9], end: 'right', version: 1 }), 400, 'illegal_move');
  await rejects(g.move(me, code, { action: 'pass' }), 400, 'validation_failed');
});

test('games: play hands the turn over and pushes the opponent unless they watch the game', async () => {
  const { g, code, starter, pushes, advance } = await started();
  pushes.length = 0;
  advance(30 * SEC);
  const me = memberOf(starter);
  const them = memberOf(1 - starter);
  let v = await g.view(me, code);
  v = await g.move(me, code, { ...nextMove(v), version: v.version });
  assert.equal(v.my_turn, false);
  assert.equal(pushes.length, 1);
  assert.equal(pushes[0].accountId, them.accountId);
  assert.equal(pushes[0].title, `دورك في الدومينو مع ${me.name}`);
});

test('games: no turn push to an opponent who looked at the game in the last 20 seconds', async () => {
  const { g, db, code, pushes, advance } = await started();
  await db.update(`subscriberPortal/dominoGames/${code}`, {
    round: { hands: [[[5, 1], [1, 2], [2, 3]], [[1, 4], [4, 4], [3, 3]]], boneyard: [[6, 6]], chain: [[3, 5]], root: 0, turn: 0, passes: 0 },
  });
  pushes.length = 0;
  await g.view(sara, code);
  advance(15 * SEC);
  let v = await g.move(ali, code, { action: 'play', tile: [5, 1], end: 'right', version: 1 });
  assert.equal(pushes.length, 0);
  // سارة تلعب، وعلي لم يفتح اللعبة منذ أكثر من 20 ثانية ⇒ إشعار لعلي.
  advance(25 * SEC);
  await g.move(sara, code, { action: 'play', tile: [1, 4], end: 'right', version: 2 });
  assert.deepEqual(pushes.map((p) => p.accountId), ['acc-ali']);
  v = await g.view(ali, code);
  assert.equal(v.my_turn, true);
});

test('games: a draw keeps the turn and pushes no one', async () => {
  const { g, db, code, pushes } = await started();
  await db.update(`subscriberPortal/dominoGames/${code}`, {
    round: { hands: [[[0, 1]], [[6, 6], [5, 5]]], boneyard: [[2, 2], [4, 4]], chain: [[3, 5]], root: 0, turn: 0, passes: 0 },
  });
  pushes.length = 0;
  const v = await g.move(ali, code, { action: 'draw', version: 1 });
  assert.equal(v.my_turn, true);
  assert.equal(v.my_hand.length, 2);
  assert.equal(v.boneyard_count, 1);
  assert.equal(pushes.length, 0);
});

test('games: playing the last tile ends the game and notifies both with their outcome', async () => {
  const { g, db, code, notices } = await started();
  await db.update(`subscriberPortal/dominoGames/${code}`, {
    scores: { p0: 90, p1: 40 },
    round: { hands: [[[5, 1]], [[6, 6], [5, 5]]], boneyard: [], chain: [[3, 5]], root: 0, turn: 0, passes: 0 },
  });
  const v = await g.move(ali, code, { action: 'play', tile: [5, 1], end: 'right', version: 1 });
  assert.equal(v.state, 'over');
  assert.deepEqual(v.result, { outcome: 'win', reason: 'domino' });
  assert.equal(v.my_score, 112);
  assert.equal(v.their_score, 40);
  const s = await g.view(sara, code);
  assert.deepEqual(s.result, { outcome: 'lose', reason: 'domino' });
  assert.equal(s.my_score, 40);
  assert.equal(notices.length, 2);
  const toAli = notices.find((n) => n.accountId === 'acc-ali');
  const toSara = notices.find((n) => n.accountId === 'acc-sara');
  assert.equal(toAli.title, 'انتهت لعبة الدومينو مع سارة');
  assert.match(toAli.body, /فزت/);
  assert.match(toAli.body, /112 – 40/);
  assert.match(toSara.body, /خسرت/);
  assert.match(toSara.body, /40 – 112/);
  await rejects(g.move(sara, code, { action: 'pass', version: 2 }), 409, 'game_over');
});

test('match: a new game starts at 0 – 0 in round 1 with no last round', async () => {
  const { g, code } = await started();
  const v = await g.view(ali, code);
  assert.equal(v.my_score, 0);
  assert.equal(v.their_score, 0);
  assert.equal(v.target, 101);
  assert.equal(v.round_no, 1);
  assert.equal(v.last_round, null);
});

test('match: winning a round adds the opponent pips and deals the next round to the winner', async () => {
  const { g, db, code, notices } = await started();
  await db.update(`subscriberPortal/dominoGames/${code}`, {
    round: { hands: [[[5, 1]], [[6, 6], [5, 5]]], boneyard: [], chain: [[3, 5]], root: 0, turn: 0, passes: 0 },
  });
  const v = await g.move(ali, code, { action: 'play', tile: [5, 1], end: 'right', version: 1 });
  assert.equal(v.state, 'playing');
  assert.equal(v.my_score, 22);
  assert.equal(v.their_score, 0);
  assert.equal(v.round_no, 2);
  assert.equal(v.my_hand.length, 7);
  assert.equal(v.their_count, 7);
  assert.equal(v.boneyard_count, 14);
  assert.deepEqual(v.chain, []);
  assert.equal(v.my_turn, true);
  assert.deepEqual(v.last_round, {
    no: 1, outcome: 'win', reason: 'domino', points: 22, my_hand: [], their_hand: [[6, 6], [5, 5]],
  });
  const s = await g.view(sara, code);
  assert.equal(s.my_score, 0);
  assert.equal(s.their_score, 22);
  assert.equal(s.my_turn, false);
  assert.deepEqual(s.last_round, {
    no: 1, outcome: 'lose', reason: 'domino', points: 22, my_hand: [[6, 6], [5, 5]], their_hand: [],
  });
  assert.equal(notices.length, 0);
});

test('match: a blocked round with equal pips gives no points and the game goes on', async () => {
  const { g, db, code } = await started();
  await db.update(`subscriberPortal/dominoGames/${code}`, {
    scores: { p0: 30, p1: 12 },
    round: { hands: [[[0, 2]], [[1, 1]]], boneyard: [], chain: [[3, 5]], root: 0, turn: 0, passes: 1 },
  });
  const v = await g.move(ali, code, { action: 'pass', version: 1 });
  assert.equal(v.state, 'playing');
  assert.equal(v.my_score, 30);
  assert.equal(v.their_score, 12);
  assert.equal(v.round_no, 2);
  assert.equal(v.last_round.outcome, 'draw');
  assert.equal(v.last_round.reason, 'blocked');
  assert.equal(v.last_round.points, 0);
  const s = await g.view(sara, code);
  assert.equal(v.my_turn !== s.my_turn, true);
});

test('match: the round winner starts the next round', async () => {
  const { g, db, code, pushes, advance } = await started();
  await db.update(`subscriberPortal/dominoGames/${code}`, {
    round: { hands: [[[6, 6], [5, 5]], [[5, 1]]], boneyard: [], chain: [[3, 5]], root: 0, turn: 1, passes: 0 },
  });
  advance(30 * SEC);
  pushes.length = 0;
  const v = await g.move(sara, code, { action: 'play', tile: [5, 1], end: 'right', version: 1 });
  assert.equal(v.my_turn, true);
  assert.equal(v.my_score, 22);
  // سارة تبدأ الجولة الثانية بنفسها، فلا إشعار دور لعلي.
  assert.equal(pushes.length, 0);
});

test('codes: an old letter code still opens its game', async () => {
  const { g, db } = setup();
  await db.set('subscriberPortal/dominoGames/K7QM2P', {
    owner: { accountId: ali.accountId, name: ali.name },
    state: 'waiting',
    createdAt: new Date(NOW).toISOString(),
    expiresAt: new Date(NOW + DAY).toISOString(),
    version: 0,
  });
  const v = await g.join(sara, 'k7qm2p');
  assert.equal(v.state, 'playing');
  assert.equal(v.round_no, 1);
});

test('games: 48 idle hours end the game for the player not on turn', async () => {
  const { g, code, starter, notices, advance } = await started();
  advance(48 * HOUR);
  const waiting = memberOf(1 - starter);
  const v = await g.view(waiting, code);
  assert.equal(v.state, 'over');
  assert.deepEqual(v.result, { outcome: 'win', reason: 'timeout' });
  assert.deepEqual((await g.view(memberOf(starter), code)).result, { outcome: 'lose', reason: 'timeout' });
  assert.equal(notices.length, 2);
});

test('games: idle games also end when listed', async () => {
  const { g, starter, advance } = await started();
  advance(49 * HOUR);
  const { games } = await g.mine(memberOf(starter));
  assert.equal(games[0].state, 'over');
  assert.equal(games[0].outcome, 'lose');
});

test('games: resign gives the win to the other; resign while waiting cancels', async () => {
  const { g, code, notices } = await started();
  const v = await g.resign(sara, code);
  assert.deepEqual(v.result, { outcome: 'lose', reason: 'resign' });
  assert.deepEqual((await g.view(ali, code)).result, { outcome: 'win', reason: 'resign' });
  assert.equal(notices.length, 2);
  await rejects(g.resign(sara, code), 409, 'game_over');
  const w = await g.create(ali);
  const c = await g.resign(ali, w.code);
  assert.equal(c.state, 'over');
  assert.deepEqual(c.result, { outcome: null, reason: 'cancelled' });
  await rejects(g.join(sara, w.code), 410, 'game_expired');
});

test('games: mine lists newest first with turn and outcome', async () => {
  const { g, advance } = setup();
  const a = await g.create(ali);
  advance(HOUR);
  const b = await g.create(sara);
  await g.join(ali, b.code);
  const { games } = await g.mine(ali);
  assert.equal(games.length, 2);
  assert.equal(games[0].code, b.code);
  assert.equal(games[0].role, 'friend');
  assert.equal(games[0].state, 'playing');
  assert.equal(games[0].opponent_name, 'سارة');
  assert.equal(typeof games[0].my_turn, 'boolean');
  assert.equal(games[1].code, a.code);
  assert.equal(games[1].state, 'waiting');
  assert.equal(games[1].opponent_name, null);
});

test('games: prune drops games older than 30 days with their indexes', async () => {
  const { g, db, advance } = setup();
  const { code } = await g.create(ali);
  await g.join(sara, code);
  advance(31 * DAY);
  const fresh = await g.create(omar);
  assert.equal(await g.prune(), 1);
  assert.equal(await db.get(`subscriberPortal/dominoGames/${code}`), null);
  assert.equal(await db.get(`subscriberPortal/dominoIndex/acc-ali/${code}`), null);
  assert.equal(await db.get(`subscriberPortal/dominoIndex/acc-sara/${code}`), null);
  assert.ok(await db.get(`subscriberPortal/dominoGames/${fresh.code}`));
});

test('fix: a repeated join from the same friend returns the game instead of game_taken', async () => {
  const { g, db } = setup();
  const { code } = await g.create(ali);
  const before = await db.get(`subscriberPortal/dominoGames/${code}`);
  await g.join(sara, code);
  // الطلب الثاني قرأ اللعبة قبل أن يلتزم الأول.
  const realGet = db.get.bind(db);
  let stale = true;
  db.get = async (path) => {
    if (stale && path === `subscriberPortal/dominoGames/${code}`) {
      stale = false;
      return before;
    }
    return realGet(path);
  };
  const v = await g.join(sara, code);
  db.get = realGet;
  assert.equal(v.state, 'playing');
  assert.equal(v.me, 1);
});

test('fix: joining a cancelled game says the code expired', async () => {
  const { g } = setup();
  const { code } = await g.create(ali);
  await g.resign(ali, code);
  await rejects(g.join(sara, code), 410, 'game_expired');
});

test('fix: no start push while the owner watches the waiting screen, and the owner seen time survives the join', async () => {
  const { g, db, pushes } = setup();
  const { code } = await g.create(ali);
  await g.view(ali, code);
  await g.join(sara, code);
  assert.equal(pushes.length, 0);
  const record = await db.get(`subscriberPortal/dominoGames/${code}`);
  assert.ok(record.seen.p0);
  assert.ok(record.seen.p1);
});

test('fix: prune keeps a game that is still being played', async () => {
  const { g, db, advance } = setup();
  const { code } = await g.create(ali);
  advance(6 * DAY);
  await g.join(sara, code);
  advance(25 * DAY);
  await db.update(`subscriberPortal/dominoGames/${code}`, { lastMoveAt: new Date(NOW + 31 * DAY - HOUR).toISOString() });
  assert.equal(await g.prune(), 0);
  assert.ok(await db.get(`subscriberPortal/dominoGames/${code}`));
});

// ---------------------------------------------------------------------------
// وقت التفكير والإيموجي

const MIN = 60 * SEC;
const gamePath = (code) => `subscriberPortal/dominoGames/${code}`;

test('clock: 5:00 each, the first 30 s of a turn are free, then the bank pays', async () => {
  const { g, code, starter, advance } = await started();
  const me = memberOf(starter);
  let v = await g.view(me, code);
  assert.deepEqual(v.clock, { my_bank_ms: 5 * MIN, their_bank_ms: 5 * MIN, turn_left_ms: 5 * MIN + 30 * SEC, turn_free_ms: 30 * SEC });
  advance(40 * SEC);
  v = await g.view(me, code);
  assert.equal(v.clock.turn_left_ms, 5 * MIN - 10 * SEC);
  await g.move(me, code, { ...nextMove(v), version: v.version });
  const other = await g.view(memberOf(1 - starter), code);
  assert.equal(other.clock.their_bank_ms, 5 * MIN - 10 * SEC);
  assert.equal(other.clock.my_bank_ms, 5 * MIN);
});

test('clock: running out of time loses the match', async () => {
  const { g, code, starter, advance, notices } = await started();
  advance(30 * SEC + 5 * MIN + SEC);
  const other = await g.view(memberOf(1 - starter), code);
  assert.equal(other.state, 'over');
  assert.deepEqual(other.result, { outcome: 'win', reason: 'timeout' });
  assert.equal(other.clock, null);
  assert.equal(notices.length, 2);
  assert.match(notices.find((n) => n.accountId === memberOf(starter).accountId).body, /انتهى وقت التفكير/);
});

test('clock: a move after the time ran out is refused', async () => {
  const { g, code, starter, advance } = await started();
  const me = memberOf(starter);
  const v = await g.view(me, code);
  advance(30 * SEC + 5 * MIN + SEC);
  await rejects(g.move(me, code, { ...nextMove(v), version: v.version }), 409, 'game_over');
});

test('clock: off unless both players use the new app', async () => {
  for (const [owner, friend] of [[{}, { clock: true }], [{ clock: true }, {}], [undefined, undefined]]) {
    const { g, advance } = setup();
    const { code } = await g.create(ali, owner);
    await g.join(sara, code, friend);
    advance(10 * MIN);
    const v = await g.view(ali, code);
    assert.equal(v.state, 'playing');
    assert.equal(v.clock, null);
  }
});

test('clock: an old game without a bank has no clock', async () => {
  const { g, db, code, advance } = await started();
  await db.update(gamePath(code), { clock: null });
  advance(10 * MIN);
  const v = await g.view(ali, code);
  assert.equal(v.state, 'playing');
  assert.equal(v.clock, null);
});

test('react: the opponent sees it with a growing number, and the version stays', async () => {
  const { g, code, advance } = await started();
  let v = await g.view(sara, code);
  assert.equal(v.their_reaction, null);
  const version = v.version;
  await g.react(ali, code, 'laugh');
  v = await g.view(sara, code);
  assert.deepEqual(v.their_reaction, { id: 'laugh', n: 1 });
  assert.equal(v.version, version);
  assert.equal((await g.view(ali, code)).their_reaction, null);
  advance(3 * SEC);
  await g.react(ali, code, 'hurry');
  assert.deepEqual((await g.view(sara, code)).their_reaction, { id: 'hurry', n: 2 });
});

test('react: unknown ids, flooding, unstarted games and strangers are refused', async () => {
  const { g, code, advance } = await started();
  await rejects(g.react(ali, code, 'swear'), 400, 'validation_failed');
  await rejects(g.react(ali, code, undefined), 400, 'validation_failed');
  await g.react(ali, code, 'fire');
  advance(2 * SEC);
  await rejects(g.react(ali, code, 'fire'), 429, 'too_fast');
  await g.react(sara, code, 'cool');
  await rejects(g.react(omar, code, 'cool'), 404, 'game_not_found');
  const waiting = await g.create(ali);
  await rejects(g.react(ali, waiting.code, 'cool'), 409, 'game_not_started');
});

test('react: still allowed after the match ends', async () => {
  const { g, code } = await started();
  await g.resign(ali, code);
  await g.react(sara, code, 'nice');
  assert.deepEqual((await g.view(ali, code)).their_reaction, { id: 'nice', n: 1 });
});
