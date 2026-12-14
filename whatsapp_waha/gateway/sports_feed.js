'use strict';

// مباريات الدوريات الأوروبية لـ«مشترك نت» من football-data.org (الخطة المجانية).
// الجلب عند الطلب فقط مع تخزين صغير في الذاكرة: طلب واحد للخدمة يخدم كل المشتركين،
// والمفتاح يبقى هنا ولا يصل التطبيق.

const BASE_URL = 'https://api.football-data.org/v4';
const SPORTS_COMPETITIONS = ['PL', 'PD', 'SA', 'BL1', 'FL1', 'CL'];
const LIVE = new Set(['IN_PLAY', 'PAUSED', 'EXTRA_TIME', 'PENALTY_SHOOTOUT']);
const MIN = 60 * 1000;
const DAY = 24 * 60 * MIN;
const BAGHDAD_OFFSET = 3 * 60 * MIN;
const LIVE_TTL = 2 * MIN;
const QUIET_TTL = 30 * MIN;
const STANDINGS_TTL = 30 * MIN;
const SOON = 15 * MIN;
const RETRY_AFTER = MIN;

class SportsError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

const unavailable = () => new SportsError(503, 'sports_unavailable');

// بداية يوم بغداد (بالـ UTC) الذي يقع فيه الوقت المعطى.
function baghdadDayStart(ms) {
  return Math.floor((ms + BAGHDAD_OFFSET) / DAY) * DAY - BAGHDAD_OFFSET;
}

const utcDate = (ms) => new Date(ms).toISOString().slice(0, 10);
const num = (v) => (Number.isFinite(v) ? v : null);

function trimTeam(t) {
  return {
    id: num(t?.id),
    name: String(t?.name || ''),
    short_name: String(t?.shortName || t?.name || ''),
    tla: String(t?.tla || ''),
  };
}

function trimMatch(m) {
  return {
    id: m.id,
    competition: String(m.competition?.code || ''),
    utc_date: String(m.utcDate || ''),
    status: String(m.status || ''),
    minute: num(m.minute),
    home: trimTeam(m.homeTeam),
    away: trimTeam(m.awayTeam),
    score: { home: num(m.score?.fullTime?.home), away: num(m.score?.fullTime?.away) },
  };
}

function trimRow(r) {
  return {
    position: num(r.position),
    team: trimTeam(r.team),
    played: num(r.playedGames),
    won: num(r.won),
    draw: num(r.draw),
    lost: num(r.lost),
    goals_for: num(r.goalsFor),
    goals_against: num(r.goalsAgainst),
    goal_difference: num(r.goalDifference),
    points: num(r.points),
  };
}

function createSportsFeed({ token, fetchImpl = fetch, now = Date.now, timeoutMs = 10000 } = {}) {
  const key = String(token || '').trim();
  const enabled = key.length > 0;

  async function get(pathAndQuery) {
    const res = await fetchImpl(`${BASE_URL}${pathAndQuery}`, {
      headers: { 'X-Auth-Token': key },
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (!res.ok) throw new Error(`football-data status ${res.status}`);
    return res.json();
  }

  // ذاكرة واحدة لكل مفتاح: { value, expires, inflight }.
  const cache = new Map();

  async function cached(name, load, ttlOf) {
    const entry = cache.get(name) || {};
    cache.set(name, entry);
    if (entry.value !== undefined && now() < entry.expires) return entry.value;
    if (entry.value === undefined && now() < (entry.failedUntil || 0)) throw unavailable();
    if (!entry.inflight) {
      entry.inflight = (async () => {
        try {
          const value = await load();
          entry.value = value;
          entry.expires = now() + ttlOf(value);
          return value;
        } catch (error) {
          console.error(`sports feed ${name} failed:`, error?.message || error);
          if (entry.value !== undefined) {
            // لا نعيد المحاولة مع كل مشترك أثناء العطل (حد الخدمة 10 طلبات في الدقيقة).
            entry.expires = now() + RETRY_AFTER;
            return entry.value;
          }
          entry.failedUntil = now() + RETRY_AFTER;
          throw unavailable();
        } finally {
          entry.inflight = null;
        }
      })();
    }
    return entry.inflight;
  }

  function matchesTtl(list) {
    const t = now();
    const busy = list.some((m) => {
      if (LIVE.has(m.status)) return true;
      const kickoff = Date.parse(m.utc_date);
      return ['SCHEDULED', 'TIMED'].includes(m.status) && kickoff - t <= SOON && kickoff + 3 * 60 * MIN > t;
    });
    return busy ? LIVE_TTL : QUIET_TTL;
  }

  async function matches() {
    if (!enabled) throw unavailable();
    // المفتاح يحمل يوم بغداد: بعد منتصف الليل تتحرك النافذة (أمس/اليوم/غداً) فوراً.
    const today = baghdadDayStart(now());
    const name = `matches:${today}`;
    for (const k of cache.keys()) {
      if (k.startsWith('matches:') && k !== name && !cache.get(k).inflight) cache.delete(k);
    }
    return cached(
      name,
      async () => {
        const from = today - DAY;
        const to = today + 2 * DAY;
        const query = new URLSearchParams({
          competitions: SPORTS_COMPETITIONS.join(','),
          dateFrom: utcDate(from),
          dateTo: utcDate(to + DAY),
        });
        const body = await get(`/matches?${query.toString().replace(/%2C/g, ',')}`);
        return (body?.matches || [])
          .map(trimMatch)
          .filter((m) => {
            const kickoff = Date.parse(m.utc_date);
            return kickoff >= from && kickoff < to;
          })
          .sort((a, b) => Date.parse(a.utc_date) - Date.parse(b.utc_date));
      },
      matchesTtl,
    );
  }

  async function standings(code) {
    const competition = String(code || '').toUpperCase();
    if (!SPORTS_COMPETITIONS.includes(competition)) throw new SportsError(404, 'unknown_competition');
    if (!enabled) throw unavailable();
    return cached(
      `standings:${competition}`,
      async () => {
        const body = await get(`/competitions/${competition}/standings`);
        const groups = body?.standings || [];
        const total = groups.find((g) => g.type === 'TOTAL') || groups[0];
        return (total?.table || []).map(trimRow);
      },
      () => STANDINGS_TTL,
    );
  }

  return { enabled, matches, standings };
}

module.exports = { createSportsFeed, SportsError, SPORTS_COMPETITIONS };
