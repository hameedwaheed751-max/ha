'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const { MemoryDb } = require('./portal_db');
const { SportsError } = require('./sports_feed');
const { createPredictions, PredictionError, weekOf, pointsFor } = require('./predictions');

const MIN = 60 * 1000;
const HOUR = 60 * MIN;
// الأربعاء 16 كانون الأول 2026، 12:00 بتوقيت بغداد. سبت الأسبوع: 12 كانون الأول.
const NOW = Date.parse('2026-12-16T09:00:00Z');
const WEEK = '2026-12-12';

function match(id, { at = NOW + 2 * HOUR, status = 'TIMED', home = null, away = null } = {}) {
  return {
    id,
    competition: 'PL',
    utc_date: new Date(at).toISOString(),
    status,
    minute: null,
    home: { id: 1, name: 'Arsenal FC', short_name: 'Arsenal', tla: 'ARS' },
    away: { id: 2, name: 'Chelsea FC', short_name: 'Chelsea', tla: 'CHE' },
    score: { home, away },
  };
}

function setup(list = [match(1), match(2)]) {
  const db = new MemoryDb();
  let clock = NOW;
  const feed = { list, down: false };
  const sports = {
    matches: async () => {
      if (feed.down) throw new SportsError(503, 'sports_unavailable');
      return JSON.parse(JSON.stringify(feed.list));
    },
  };
  const p = createPredictions({ db, sports, now: () => clock });
  return {
    db,
    p,
    feed,
    advance: (ms) => {
      clock += ms;
    },
  };
}

const ali = { accountId: 'acc-ali', agentUid: 'agent-a', name: 'علي' };
const sara = { accountId: 'acc-sara', agentUid: 'agent-a', name: 'سارة' };
const other = { accountId: 'acc-x', agentUid: 'agent-b', name: 'غريب' };

async function rejects(promise, status, code) {
  await assert.rejects(promise, (e) => e instanceof PredictionError && e.status === status && e.code === code);
}

test('weekOf: السبت بداية الأسبوع بتوقيت بغداد', () => {
  assert.equal(weekOf(NOW), WEEK);
  // الجمعة 18 كانون الأول 23:59 بغداد = 20:59 UTC
  assert.equal(weekOf(Date.parse('2026-12-18T20:59:00Z')), WEEK);
  // السبت 19 كانون الأول 00:00 بغداد = الجمعة 21:00 UTC
  assert.equal(weekOf(Date.parse('2026-12-18T21:00:00Z')), '2026-12-19');
});

test('pointsFor: 3 للنتيجة، 1 للفائز أو التعادل، 0 غير ذلك', () => {
  assert.equal(pointsFor({ home: 2, away: 1 }, { home: 2, away: 1 }), 3);
  assert.equal(pointsFor({ home: 3, away: 0 }, { home: 2, away: 1 }), 1);
  assert.equal(pointsFor({ home: 1, away: 1 }, { home: 0, away: 0 }), 1);
  assert.equal(pointsFor({ home: 0, away: 1 }, { home: 2, away: 1 }), 0);
});

test('submit يحفظ التوقّع ويمكن تعديله قبل البداية', async () => {
  const { p } = setup();
  assert.deepEqual(await p.submit(ali, 1, { home: 2, away: 1 }), { match_id: 1, home: 2, away: 1 });
  await p.submit(ali, 1, { home: 0, away: 0 });
  const b = await p.board(ali);
  const m = b.matches.find((x) => x.id === 1);
  assert.deepEqual(m.pick, { home: 0, away: 0 });
  assert.equal(m.open, true);
  assert.equal(m.points, null);
});

test('submit يرفض بعد البداية وأثناء اللعب', async () => {
  const { p, advance, feed } = setup();
  advance(2 * HOUR);
  await rejects(p.submit(ali, 1, { home: 1, away: 0 }), 409, 'prediction_closed');
  feed.list = [match(1, { at: NOW + 3 * HOUR, status: 'IN_PLAY' })];
  await rejects(p.submit(ali, 1, { home: 1, away: 0 }), 409, 'prediction_closed');
});

test('submit يرفض أهدافاً غير صالحة ومباراة غير معروفة', async () => {
  const { p } = setup();
  for (const bad of [{ home: -1, away: 0 }, { home: 1.5, away: 0 }, { home: 21, away: 0 }, { home: '2', away: 0 }, {}]) {
    await rejects(p.submit(ali, 1, bad), 400, 'validation_failed');
  }
  await rejects(p.submit(ali, 99, { home: 1, away: 0 }), 404, 'unknown_match');
});

test('submit يرفض بـ 503 إن تعطّلت خدمة الرياضة', async () => {
  const { p, feed } = setup();
  feed.down = true;
  await rejects(p.submit(ali, 1, { home: 1, away: 0 }), 503, 'sports_unavailable');
});

test('board يحسب النقاط بعد الانتهاء والترتيب بالتعادل', async () => {
  const { p, feed, advance } = setup([match(1), match(2)]);
  const carl = { accountId: 'acc-c', agentUid: 'agent-a', name: 'كرار' };
  await p.submit(ali, 1, { home: 2, away: 1 }); // 3
  await p.submit(sara, 1, { home: 2, away: 1 }); // 3
  await p.submit(carl, 1, { home: 1, away: 0 }); // 1
  await p.submit(other, 1, { home: 2, away: 1 }); // شبكة أخرى
  await p.submit(ali, 2, { home: 1, away: 1 }); // مؤجّلة: لا تُحتسب
  advance(4 * HOUR);
  feed.list = [match(1, { status: 'FINISHED', home: 2, away: 1 }), match(2, { status: 'POSTPONED' })];
  const b = await p.board(ali);
  assert.equal(b.week, WEEK);
  assert.deepEqual(b.me, { points: 3, rank: 1 });
  assert.deepEqual(
    b.leaderboard.map((r) => [r.rank, r.name, r.points, r.me]),
    [[1, 'علي', 3, true], [1, 'سارة', 3, false], [3, 'كرار', 1, false]],
  );
  assert.equal(b.matches.find((m) => m.id === 1).points, 3);
  assert.equal(b.matches.find((m) => m.id === 2).points, null);
  assert.equal(b.matches.find((m) => m.id === 1).open, false);
});

test('board: أعلى 20 ومكان المشترك خارجها', async () => {
  const { p, feed, advance } = setup([match(1)]);
  for (let i = 0; i < 22; i += 1) {
    await p.submit({ accountId: `acc-${i}`, agentUid: 'agent-a', name: `م${i}` }, 1, { home: 2, away: 1 });
  }
  await p.submit(ali, 1, { home: 0, away: 3 });
  advance(4 * HOUR);
  feed.list = [match(1, { status: 'FINISHED', home: 2, away: 1 })];
  const b = await p.board(ali);
  assert.equal(b.leaderboard.length, 20);
  assert.equal(b.leaderboard.some((r) => r.me), false);
  assert.deepEqual(b.me, { points: 0, rank: 23 });
});

test('board: مشترك بلا توقّعات بلا مرتبة', async () => {
  const { p } = setup();
  const b = await p.board(ali);
  assert.deepEqual(b.me, { points: 0, rank: null });
  assert.deepEqual(b.leaderboard, []);
  assert.equal(b.matches.length, 2);
});

test('نتيجة محفوظة تُحتسب بعد خروج المباراة من نافذة الخدمة', async () => {
  const { p, feed, advance } = setup([match(1)]);
  await p.submit(ali, 1, { home: 2, away: 1 });
  advance(4 * HOUR);
  feed.list = [match(1, { status: 'FINISHED', home: 2, away: 1 })];
  await p.settle();
  feed.list = [];
  advance(10 * MIN);
  const b = await p.board(ali);
  assert.deepEqual(b.me, { points: 3, rank: 1 });
  assert.equal(b.matches.find((m) => m.id === 1).points, 3);
});

test('board يعمل والخدمة معطّلة، بمباريات الأسبوع المحفوظة', async () => {
  const { p, feed } = setup([match(1), match(2)]);
  await p.submit(ali, 1, { home: 2, away: 1 });
  feed.down = true;
  const b = await p.board(ali);
  assert.deepEqual(b.matches.map((m) => m.id), [1]);
  assert.equal(b.matches[0].open, false);
  assert.deepEqual(b.me, { points: 0, rank: 1 });
});

test('settle يحذف الأسابيع الأقدم من 5 أسابيع', async () => {
  const { p, db, advance } = setup([match(1)]);
  await p.submit(ali, 1, { home: 2, away: 1 });
  assert.ok(await db.get(`subscriberPortal/predictions/${WEEK}`));
  advance(6 * 7 * 24 * HOUR);
  await p.settle();
  assert.equal(await db.get(`subscriberPortal/predictions/${WEEK}`), null);
  assert.equal(await db.get(`subscriberPortal/predictionMatches/${WEEK}`), null);
  assert.equal(await db.get(`subscriberPortal/predictionWeeks/${WEEK}`), null);
});

// يحاكي Firebase: لا يحفظ الحقول الفارغة ويعيد المفاتيح مرتّبة.
function firebaseLike(db) {
  const strip = (v) => {
    if (v === null || typeof v !== 'object') return v;
    const out = {};
    for (const k of Object.keys(v).sort()) {
      const x = strip(v[k]);
      if (x !== null && x !== undefined) out[k] = x;
    }
    return Object.keys(out).length ? out : null;
  };
  const counts = { updates: 0, gets: {} };
  return {
    counts,
    get: async (path) => {
      counts.gets[path] = (counts.gets[path] || 0) + 1;
      return strip(await db.get(path));
    },
    set: (p, v) => db.set(p, v),
    update: (p, patch) => {
      counts.updates += 1;
      return db.update(p, patch);
    },
    transaction: (p, fn) => db.transaction(p, fn),
  };
}

test('settle لا يكتب شيئاً إن لم تتغيّر المباريات (Firebase يحذف القيم الفارغة)', async () => {
  const fb = firebaseLike(new MemoryDb());
  const sports = { matches: async () => [match(1)] };
  let clock = NOW;
  const p = createPredictions({ db: fb, sports, now: () => clock });
  await p.submit(ali, 1, { home: 1, away: 0 });
  const before = fb.counts.updates;
  await p.settle();
  clock += 10 * MIN;
  await p.settle();
  assert.equal(fb.counts.updates, before);
});

test('board يخزّن الترتيب دقيقة ويقيّد التسوية، والتوقّع الجديد يلغي التخزين', async () => {
  const fb = firebaseLike(new MemoryDb());
  const sports = { matches: async () => [match(1), match(2)] };
  let clock = NOW;
  const p = createPredictions({ db: fb, sports, now: () => clock });
  await p.submit(ali, 1, { home: 1, away: 0 });
  const net = `subscriberPortal/predictions/${WEEK}/agent-a`;
  const weeks = 'subscriberPortal/predictionWeeks';
  await p.board(ali);
  await p.board(sara);
  assert.equal(fb.counts.gets[net], 1);
  assert.equal(fb.counts.gets[weeks], 1);
  await p.submit(sara, 2, { home: 0, away: 0 });
  const b = await p.board(sara);
  assert.equal(fb.counts.gets[net], 2);
  assert.equal(b.leaderboard.length, 2);
  clock += 6 * MIN;
  await p.board(ali);
  assert.equal(fb.counts.gets[weeks], 2);
});

test('board يعرض فائز الأسبوع الماضي في الشبكة', async () => {
  const DAY = 24 * HOUR;
  // الجمعة 11 كانون الأول 20:00 بغداد: الأسبوع السابق (سبت 5 كانون الأول).
  const lastFriday = Date.parse('2026-12-11T17:00:00Z');
  const { p, feed, advance } = setup([match(5, { at: lastFriday })]);
  advance(lastFriday - NOW - DAY); // قبل المباراة بيوم
  await p.submit(ali, 5, { home: 2, away: 1 });
  await p.submit(sara, 5, { home: 1, away: 0 });
  await p.submit(other, 5, { home: 2, away: 1 });
  advance(DAY + 3 * HOUR);
  feed.list = [match(5, { at: lastFriday, status: 'FINISHED', home: 2, away: 1 })];
  await p.settle();
  advance(NOW - lastFriday - 3 * HOUR); // عُدنا إلى الأربعاء
  feed.list = [];
  const b = await p.board(sara);
  assert.equal(b.week, WEEK);
  assert.deepEqual(b.last_week, { name: 'علي', points: 3 });
});

test('board بلا فائز للأسبوع الماضي إن لم يكسب أحد نقطة', async () => {
  const { p } = setup();
  const b = await p.board(ali);
  assert.equal(b.last_week, null);
});

function withNotify(list, start = NOW) {
  const db = new MemoryDb();
  let clock = start;
  const feed = { list };
  const sent = [];
  const p = createPredictions({
    db,
    sports: { matches: async () => JSON.parse(JSON.stringify(feed.list)) },
    now: () => clock,
    notify: async (accountId, msg) => { sent.push([accountId, msg.title]); },
  });
  return { p, db, feed, sent, advance: (ms) => { clock += ms; } };
}

test('runNotices يذكّر مرة يومياً من توقّع سابقاً ولم يتوقّع مباراة قريبة', async () => {
  // مباراة 1 بعد 30 ساعة (للتسجيل)، ومباراة 2 بعد ساعة ونصف.
  const { p, sent, feed } = withNotify([match(1, { at: NOW + 30 * HOUR }), match(2, { at: NOW + 90 * MIN })]);
  await p.submit(ali, 1, { home: 1, away: 0 });
  await p.submit(sara, 1, { home: 1, away: 0 });
  await p.submit(sara, 2, { home: 0, away: 0 });
  await p.runNotices();
  assert.deepEqual(sent, [['acc-ali', '⚽ مباراة بعد قليل']]);
  await p.runNotices();
  // مباراة جديدة قريبة: سارة لم تتوقّعها فتُذكَّر، وعلي ذُكّر اليوم فلا يتكرر.
  feed.list.push(match(3, { at: NOW + 100 * MIN }));
  await p.runNotices();
  assert.deepEqual(sent, [['acc-ali', '⚽ مباراة بعد قليل'], ['acc-sara', '⚽ مباراة بعد قليل']]);
});

test('runNotices لا يذكّر إن لم تكن مباراة خلال ساعتين', async () => {
  const { p, sent } = withNotify([match(1, { at: NOW + 5 * HOUR })]);
  await p.submit(ali, 1, { home: 1, away: 0 });
  await p.runNotices();
  assert.deepEqual(sent, []);
});

test('runNotices يرسل نتيجة الأسبوع الماضي يوم السبت مرة واحدة', async () => {
  const lastFriday = Date.parse('2026-12-11T17:00:00Z');
  const { p, sent, feed, advance } = withNotify([match(5, { at: lastFriday })], lastFriday - 2 * HOUR);
  await p.submit(ali, 5, { home: 2, away: 1 });
  await p.submit(sara, 5, { home: 1, away: 1 });
  advance(4 * HOUR);
  feed.list = [match(5, { at: lastFriday, status: 'FINISHED', home: 2, away: 1 })];
  await p.settle();
  // السبت 12 كانون الأول 11:00 بغداد.
  advance(Date.parse('2026-12-12T08:00:00Z') - (lastFriday + 2 * HOUR));
  feed.list = [];
  await p.runNotices();
  await p.runNotices();
  assert.deepEqual(sent.sort(), [
    ['acc-ali', '🏆 انتهى أسبوع التوقّعات'],
    ['acc-sara', '🏆 انتهى أسبوع التوقّعات'],
  ]);
});

test('runNotices لا يذكّر من لم يلعب هذا الأسبوع أو الماضي', async () => {
  const DAY = 24 * HOUR;
  const { p, sent, feed, advance } = withNotify([match(1, { at: NOW - 14 * DAY + HOUR })], NOW - 14 * DAY);
  await p.submit(ali, 1, { home: 1, away: 0 });
  advance(14 * DAY);
  feed.list = [match(2, { at: NOW + 90 * MIN })];
  await p.runNotices();
  assert.deepEqual(sent, []);
});

test('نتيجة الأسبوع بعربية صحيحة، ولا تُعاد المعاملات بعد الإرسال', async () => {
  const lastFriday = Date.parse('2026-12-11T17:00:00Z');
  const db = new MemoryDb();
  let tx = 0;
  const counted = Object.create(db);
  counted.transaction = (path, fn) => { tx += 1; return db.transaction(path, fn); };
  let clock = lastFriday - 2 * HOUR;
  const feed = { list: [match(5, { at: lastFriday })] };
  const bodies = {};
  const p = createPredictions({
    db: counted,
    sports: { matches: async () => JSON.parse(JSON.stringify(feed.list)) },
    now: () => clock,
    notify: async (id, msg) => { bodies[id] = msg.body; },
  });
  await p.submit(ali, 5, { home: 2, away: 1 }); // 3
  await p.submit(sara, 5, { home: 0, away: 1 }); // 0
  clock += 4 * HOUR;
  feed.list = [match(5, { at: lastFriday, status: 'FINISHED', home: 2, away: 1 })];
  await p.settle();
  clock = Date.parse('2026-12-12T08:00:00Z');
  feed.list = [];
  await p.runNotices();
  assert.match(bodies['acc-ali'], /#1 من 2 بـ3 نقاط/);
  assert.match(bodies['acc-sara'], /^شاركت في توقّعات الأسبوع الماضي/);
  const after = tx;
  clock += 30 * MIN;
  await p.runNotices();
  assert.equal(tx, after);
});

test('فائز الأسبوع الماضي بالتعادل يذكر الفائزين معاً', async () => {
  const DAY = 24 * HOUR;
  const lastFriday = Date.parse('2026-12-11T17:00:00Z');
  const { p, feed, advance } = setup([match(5, { at: lastFriday })]);
  advance(lastFriday - NOW - DAY);
  await p.submit(ali, 5, { home: 2, away: 1 });
  await p.submit(sara, 5, { home: 2, away: 1 });
  advance(DAY + 3 * HOUR);
  feed.list = [match(5, { at: lastFriday, status: 'FINISHED', home: 2, away: 1 })];
  await p.settle();
  advance(NOW - lastFriday - 3 * HOUR);
  feed.list = [];
  const b = await p.board(ali);
  assert.deepEqual(b.last_week, { name: 'علي وسارة', points: 3 });
});
