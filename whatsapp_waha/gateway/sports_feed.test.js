'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createSportsFeed, SportsError, SPORTS_COMPETITIONS } = require('./sports_feed');

const MIN = 60 * 1000;
// 2026-12-14 12:00 بتوقيت بغداد.
const T0 = Date.parse('2026-12-14T09:00:00Z');

function team(id, name, shortName, tla) {
  return { id, name, shortName, tla, crest: `https://crests.example/${id}.svg`, extra: 'x' };
}

function apiMatch(id, utcDate, status, { home = 1, away = 2, minute } = {}) {
  return {
    id,
    utcDate,
    status,
    minute,
    competition: { id: 2021, code: 'PL', name: 'Premier League' },
    homeTeam: team(57, 'Arsenal FC', 'Arsenal', 'ARS'),
    awayTeam: team(61, 'Chelsea FC', 'Chelsea', 'CHE'),
    score: { fullTime: { home: status === 'TIMED' ? null : home, away: status === 'TIMED' ? null : away } },
    referees: [],
  };
}

function fakeFetch(bodies) {
  const calls = [];
  let i = 0;
  const impl = async (url, init) => {
    calls.push({ url: String(url), headers: init?.headers || {} });
    const next = typeof bodies === 'function' ? bodies(calls.length) : bodies[Math.min(i++, bodies.length - 1)];
    if (next instanceof Error) throw next;
    const { status = 200, body } = next;
    return { ok: status >= 200 && status < 300, status, json: async () => body };
  };
  return { impl, calls };
}

function feedWith(bodies, clock = { t: T0 }) {
  const f = fakeFetch(bodies);
  const feed = createSportsFeed({ token: 'tok-123', fetchImpl: f.impl, now: () => clock.t });
  return { feed, calls: f.calls, clock };
}

test('competitions are the six European ones', () => {
  assert.deepEqual(SPORTS_COMPETITIONS, ['PL', 'PD', 'SA', 'BL1', 'FL1', 'CL']);
});

test('matches requests a Baghdad-wide window with the token and trims fields', async () => {
  const { feed, calls } = feedWith([
    { body: { matches: [apiMatch(1, '2026-12-14T17:00:00Z', 'FINISHED', { home: 2, away: 1 })] } },
  ]);
  const list = await feed.matches();
  assert.equal(calls.length, 1);
  const url = new URL(calls[0].url);
  assert.equal(url.origin + url.pathname, 'https://api.football-data.org/v4/matches');
  assert.equal(url.searchParams.get('competitions'), 'PL,PD,SA,BL1,FL1,CL');
  assert.equal(url.searchParams.get('dateFrom'), '2026-12-12');
  assert.equal(url.searchParams.get('dateTo'), '2026-12-16');
  assert.equal(calls[0].headers['X-Auth-Token'], 'tok-123');
  assert.deepEqual(list, [
    {
      id: 1,
      competition: 'PL',
      utc_date: '2026-12-14T17:00:00Z',
      status: 'FINISHED',
      minute: null,
      home: { id: 57, name: 'Arsenal FC', short_name: 'Arsenal', tla: 'ARS' },
      away: { id: 61, name: 'Chelsea FC', short_name: 'Chelsea', tla: 'CHE' },
      score: { home: 2, away: 1 },
    },
  ]);
});

test('matches outside Baghdad yesterday..tomorrow are dropped', async () => {
  const { feed } = feedWith([
    {
      body: {
        matches: [
          apiMatch(1, '2026-12-12T22:00:00Z', 'FINISHED'), // بغداد 13/12 = أمس → يبقى
          apiMatch(2, '2026-12-12T19:00:00Z', 'FINISHED'), // بغداد 12/12 → يُحذف
          apiMatch(3, '2026-12-15T20:00:00Z', 'TIMED'), // بغداد 15/12 23:00 = غداً → يبقى
          apiMatch(4, '2026-12-15T22:00:00Z', 'TIMED'), // بغداد 16/12 → يُحذف
        ],
      },
    },
  ]);
  assert.deepEqual((await feed.matches()).map((m) => m.id), [1, 3]);
});

test('quiet day: cached 30 minutes', async () => {
  const { feed, calls, clock } = feedWith([
    { body: { matches: [apiMatch(1, '2026-12-14T19:00:00Z', 'TIMED')] } },
  ]);
  await feed.matches();
  clock.t += 29 * MIN;
  await feed.matches();
  assert.equal(calls.length, 1);
  clock.t += 2 * MIN;
  await feed.matches();
  assert.equal(calls.length, 2);
});

test('a live match refreshes after 2 minutes', async () => {
  const { feed, calls, clock } = feedWith([
    { body: { matches: [apiMatch(1, '2026-12-14T08:30:00Z', 'IN_PLAY', { minute: 30 })] } },
  ]);
  await feed.matches();
  clock.t += 1 * MIN;
  await feed.matches();
  assert.equal(calls.length, 1);
  clock.t += 2 * MIN;
  await feed.matches();
  assert.equal(calls.length, 2);
});

test('a match starting within 15 minutes refreshes after 2 minutes', async () => {
  const { feed, calls, clock } = feedWith([
    { body: { matches: [apiMatch(1, '2026-12-14T09:10:00Z', 'TIMED')] } },
  ]);
  await feed.matches();
  clock.t += 3 * MIN;
  await feed.matches();
  assert.equal(calls.length, 2);
});

test('concurrent requests share one upstream call', async () => {
  const { feed, calls } = feedWith([{ body: { matches: [] } }]);
  await Promise.all([feed.matches(), feed.matches(), feed.matches()]);
  assert.equal(calls.length, 1);
});

test('upstream failure after success serves the stale copy', async () => {
  const { feed, clock } = feedWith([
    { body: { matches: [apiMatch(1, '2026-12-14T19:00:00Z', 'TIMED')] } },
    { status: 500, body: {} },
    new Error('network down'),
  ]);
  await feed.matches();
  clock.t += 31 * MIN;
  assert.deepEqual((await feed.matches()).map((m) => m.id), [1]);
  clock.t += 31 * MIN;
  assert.deepEqual((await feed.matches()).map((m) => m.id), [1]);
});

test('upstream failure with nothing cached is sports_unavailable', async () => {
  const { feed } = feedWith([{ status: 429, body: {} }]);
  await assert.rejects(feed.matches(), (e) => e instanceof SportsError && e.status === 503 && e.code === 'sports_unavailable');
});

test('standings takes the TOTAL table and caches per competition', async () => {
  const row = (position, t) => ({
    position,
    team: t,
    playedGames: 15,
    won: 10,
    draw: 3,
    lost: 2,
    points: 33,
    goalsFor: 30,
    goalsAgainst: 12,
    goalDifference: 18,
  });
  const { feed, calls, clock } = feedWith([
    {
      body: {
        standings: [
          { type: 'HOME', table: [row(9, team(1, 'X', 'X', 'XXX'))] },
          { type: 'TOTAL', table: [row(1, team(57, 'Arsenal FC', 'Arsenal', 'ARS'))] },
        ],
      },
    },
  ]);
  const table = await feed.standings('PL');
  assert.equal(new URL(calls[0].url).pathname, '/v4/competitions/PL/standings');
  assert.deepEqual(table, [
    {
      position: 1,
      team: { id: 57, name: 'Arsenal FC', short_name: 'Arsenal', tla: 'ARS' },
      played: 15,
      won: 10,
      draw: 3,
      lost: 2,
      goals_for: 30,
      goals_against: 12,
      goal_difference: 18,
      points: 33,
    },
  ]);
  clock.t += 29 * MIN;
  await feed.standings('PL');
  assert.equal(calls.length, 1);
  await feed.standings('PD');
  assert.equal(calls.length, 2);
});

test('unknown competition is rejected without calling upstream', async () => {
  const { feed, calls } = feedWith([{ body: {} }]);
  await assert.rejects(feed.standings('XYZ'), (e) => e instanceof SportsError && e.status === 404 && e.code === 'unknown_competition');
  assert.equal(calls.length, 0);
});

test('without a token the feed is disabled and never calls upstream', async () => {
  const f = fakeFetch([{ body: {} }]);
  const feed = createSportsFeed({ token: '', fetchImpl: f.impl });
  assert.equal(feed.enabled, false);
  await assert.rejects(feed.matches(), (e) => e.code === 'sports_unavailable');
  await assert.rejects(feed.standings('PL'), (e) => e.code === 'sports_unavailable');
  assert.equal(f.calls.length, 0);
});

test('after a failure the feed waits a minute before retrying upstream', async () => {
  const { feed, calls, clock } = feedWith([
    { body: { matches: [] } },
    { status: 500, body: {} },
    { body: { matches: [] } },
  ]);
  await feed.matches();
  clock.t += 31 * MIN;
  await feed.matches();
  assert.equal(calls.length, 2);
  clock.t += 30 * 1000;
  await feed.matches();
  assert.equal(calls.length, 2);
  clock.t += 31 * 1000;
  await feed.matches();
  assert.equal(calls.length, 3);
});

test('with nothing cached, a failure also blocks retries for a minute', async () => {
  const { feed, calls, clock } = feedWith([{ status: 500, body: {} }, { body: { matches: [] } }]);
  await assert.rejects(feed.matches());
  clock.t += 30 * 1000;
  await assert.rejects(feed.matches(), (e) => e.code === 'sports_unavailable');
  assert.equal(calls.length, 1);
  clock.t += 31 * 1000;
  assert.deepEqual(await feed.matches(), []);
  assert.equal(calls.length, 2);
});

test('the matches window moves at Baghdad midnight even inside the cache time', async () => {
  // 23:50 بغداد.
  const clock = { t: Date.parse('2026-12-14T20:50:00Z') };
  const { feed, calls } = feedWith([{ body: { matches: [] } }, { body: { matches: [] } }], clock);
  await feed.matches();
  clock.t += 20 * MIN; // 00:10 بغداد، اليوم التالي
  await feed.matches();
  assert.equal(calls.length, 2);
  assert.equal(new URL(calls[1].url).searchParams.get('dateFrom'), '2026-12-13');
});
