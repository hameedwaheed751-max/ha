'use strict';

// توقّع النتيجة في ركن الترفيه لـ«مشترك نت».
// يتحقق من وقت البداية ونتيجة المباراة من sports_feed فقط (لا من التطبيق)، ويحفظ
// أرقاماً صغيرة تحت subscriberPortal/. الترتيب أسبوعي (السبت→الجمعة بتوقيت بغداد)
// بين مشتركي صاحب الشبكة نفسه، بالاسم الأول فقط.

const { SportsError } = require('./sports_feed');

const PORTAL = 'subscriberPortal';
const MIN = 60 * 1000;
const DAY = 24 * 60 * MIN;
const BAGHDAD_OFFSET = 3 * 60 * MIN;
const KEEP_WEEKS = 5;
const TOP = 20;
const MAX_GOALS = 20;
const OPEN = new Set(['SCHEDULED', 'TIMED']);
const FINAL = new Set(['FINISHED', 'AWARDED']);
const MATCH_ID = /^\d{1,12}$/;
const NETWORK_TTL = MIN;
const SETTLE_EVERY = 5 * MIN;

class PredictionError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

// تاريخ سبت الأسبوع (بتوقيت بغداد) الذي يقع فيه الوقت المعطى.
function weekOf(ms) {
  const local = Math.floor((ms + BAGHDAD_OFFSET) / DAY) * DAY;
  const day = new Date(local).getUTCDay(); // 6 = السبت
  const back = (day + 1) % 7;
  return new Date(local - back * DAY).toISOString().slice(0, 10);
}

const sign = (n) => Math.sign(n);

// «بـ3 نقاط»، «بنقطة واحدة»، «بنقطتين»، «بـ12 نقطة».
function withPoints(n) {
  if (n === 1) return 'بنقطة واحدة';
  if (n === 2) return 'بنقطتين';
  const r = n % 100;
  return r >= 3 && r <= 10 ? `بـ${n} نقاط` : `بـ${n} نقطة`;
}

function pointsFor(pick, score) {
  if (pick.home === score.home && pick.away === score.away) return 3;
  return sign(pick.home - pick.away) === sign(score.home - score.away) ? 1 : 0;
}

const goals = (v) => Number.isInteger(v) && v >= 0 && v <= MAX_GOALS;

function isFinal(m) {
  return Boolean(m) && FINAL.has(m.status)
    && Number.isInteger(m.score?.home) && Number.isInteger(m.score?.away);
}

function stored(m) {
  return {
    id: m.id,
    competition: m.competition,
    utc_date: m.utc_date,
    status: m.status,
    home: m.home,
    away: m.away,
    score: { home: m.score?.home ?? null, away: m.score?.away ?? null },
  };
}

// notify(accountId, {title, body}): إشعار داخل التطبيق + فوري (لا يرمي).
function createPredictions({ db, sports, now = Date.now, notify = null }) {
  const paths = {
    network: (week, agentUid) => `${PORTAL}/predictions/${week}/${agentUid}`,
    picks: (week, agentUid, accountId) => `${PORTAL}/predictions/${week}/${agentUid}/${accountId}/picks`,
    matches: (week) => `${PORTAL}/predictionMatches/${week}`,
    weeks: () => `${PORTAL}/predictionWeeks`,
  };

  async function feed() {
    try {
      return await sports.matches();
    } catch (error) {
      if (error instanceof SportsError) return null;
      throw error;
    }
  }

  const isOpen = (m) => OPEN.has(m.status) && now() < Date.parse(m.utc_date);

  // Firebase لا يحفظ القيم الفارغة ويرتّب المفاتيح: نقارن الحقول التي تتغيّر فقط.
  const changed = (old, next) => old.status !== next.status || old.utc_date !== next.utc_date
    || (old.score?.home ?? null) !== next.score.home || (old.score?.away ?? null) !== next.score.away;

  // ترتيب الشبكة مخزّن دقيقة (يُلغى عند أي توقّع جديد)، والتسوية مرة كل 5 دقائق.
  const networkCache = new Map();
  let lastSettle = -Infinity;
  async function networkOf(week, agentUid) {
    const key = `${week}/${agentUid}`;
    const hit = networkCache.get(key);
    if (hit && now() < hit.expires) return hit.value;
    const value = await db.get(paths.network(week, agentUid));
    networkCache.set(key, { value, expires: now() + NETWORK_TTL });
    for (const [k, v] of networkCache) if (now() >= v.expires) networkCache.delete(k);
    return value;
  }

  async function submit(member, matchId, body) {
    const id = String(matchId ?? '');
    if (!MATCH_ID.test(id)) throw new PredictionError(404, 'unknown_match');
    const home = body?.home;
    const away = body?.away;
    if (!goals(home) || !goals(away)) throw new PredictionError(400, 'validation_failed');
    const list = await feed();
    if (!list) throw new PredictionError(503, 'sports_unavailable');
    const m = list.find((x) => String(x.id) === id);
    if (!m) throw new PredictionError(404, 'unknown_match');
    if (!isOpen(m)) throw new PredictionError(409, 'prediction_closed');
    const week = weekOf(Date.parse(m.utc_date));
    const base = `predictions/${week}/${member.agentUid}/${member.accountId}`;
    await db.update(PORTAL, {
      [`${base}/name`]: member.name,
      [`${base}/picks/${id}`]: { home, away, at: new Date(now()).toISOString() },
      [`predictionMatches/${week}/${id}`]: stored(m),
      [`predictionWeeks/${week}`]: true,
      // فهرس صغير للتذكيرات: من يلعب، وفي أي شبكة.
      [`predictionPlayers/${member.accountId}`]: { agentUid: member.agentUid, week: weekOf(now()) },
    });
    networkCache.delete(`${week}/${member.agentUid}`);
    return { match_id: m.id, home, away };
  }

  // يحفظ ما تغيّر من حالة المباريات المتوقَّعة، ويحذف الأسابيع القديمة.
  async function settle(list) {
    const current = list === undefined ? await feed() : list;
    const weeks = Object.keys((await db.get(paths.weeks())) || {});
    const oldest = new Date(Date.parse(weekOf(now())) - KEEP_WEEKS * 7 * DAY).toISOString().slice(0, 10);
    const patch = {};
    for (const week of weeks) {
      if (week < oldest) {
        patch[`predictions/${week}`] = null;
        patch[`predictionMatches/${week}`] = null;
        patch[`predictionWeeks/${week}`] = null;
        continue;
      }
      if (!current) continue;
      const saved = (await db.get(paths.matches(week))) || {};
      for (const m of current) {
        const old = saved[String(m.id)];
        if (!old) continue;
        const next = stored(m);
        if (changed(old, next)) patch[`predictionMatches/${week}/${m.id}`] = next;
      }
    }
    if (Object.keys(patch).length) await db.update(PORTAL, patch);
  }

  async function board(member) {
    const list = await feed();
    if (list && now() - lastSettle >= SETTLE_EVERY) {
      lastSettle = now();
      await settle(list);
    }
    const week = weekOf(now());
    const [network, saved] = await Promise.all([
      networkOf(week, member.agentUid),
      db.get(paths.matches(week)),
    ]);
    const rows = rankRows(network, knownFor(week, saved, list));
    const mine = rows.find((r) => r.accountId === member.accountId);
    const lastWeek = await lastWeekWinner(week, member.agentUid, list);

    // توقّعاتي في كل أسبوع تظهر مبارياته في القائمة (النافذة قد تعبر السبت).
    // + مباريات الأسبوع التي توقّعتها وخرجت من النافذة (أو كل المحفوظ إن تعطّلت الخدمة).
    const inFeed = new Set((list || []).map((m) => String(m.id)));
    const shown = [
      ...(list || []),
      ...Object.values(saved || {}).filter((m) =>
        !inFeed.has(String(m.id)) && network?.[member.accountId]?.picks?.[String(m.id)]),
    ].sort((a, b) => Date.parse(a.utc_date) - Date.parse(b.utc_date));
    const picksByWeek = {};
    for (const w of new Set(shown.map((m) => weekOf(Date.parse(m.utc_date))))) {
      picksByWeek[w] = w === week
        ? network?.[member.accountId]?.picks || {}
        : (await db.get(paths.picks(w, member.agentUid, member.accountId))) || {};
    }
    return respond({ week, rows, mine, lastWeek, shown, picksByWeek, list, member });
  }

  // نتائج الأسبوع: المحفوظ، وفوقه أحدث حالة من الخدمة لمباريات هذا الأسبوع.
  function knownFor(week, saved, list) {
    const known = { ...(saved || {}) };
    for (const m of list || []) {
      if (known[String(m.id)] || weekOf(Date.parse(m.utc_date)) === week) known[String(m.id)] = stored(m);
    }
    return known;
  }

  // فائز الأسبوع الماضي في الشبكة (يتغيّر نادراً: مخزّن 10 دقائق).
  const lastWeekCache = new Map();
  async function lastWeekWinner(week, agentUid, list) {
    const prev = new Date(Date.parse(`${week}T00:00:00Z`) - 7 * DAY).toISOString().slice(0, 10);
    const key = `${prev}/${agentUid}`;
    const hit = lastWeekCache.get(key);
    if (hit && now() < hit.expires) return hit.value;
    const [network, saved] = await Promise.all([
      db.get(paths.network(prev, agentUid)),
      db.get(paths.matches(prev)),
    ]);
    // بالتعادل على الأول: «علي وسارة» (حتى ثلاثة أسماء، ثم «و N آخرين»).
    const tops = rankRows(network, knownFor(prev, saved, list)).filter((r) => r.rank === 1);
    let value = null;
    if (tops.length && tops[0].points > 0) {
      const names = tops.slice(0, 3).map((r) => r.name).join(' و');
      const more = tops.length - 3;
      value = { name: more > 0 ? `${names} و${more} آخرين` : names, points: tops[0].points };
    }
    lastWeekCache.set(key, { value, expires: now() + 10 * MIN });
    for (const [k, v] of lastWeekCache) if (now() >= v.expires) lastWeekCache.delete(k);
    return value;
  }

  function rankRows(network, known) {
    const rows = Object.entries(network || {}).map(([accountId, entry]) => {
      let points = 0;
      let exact = 0;
      for (const [id, pick] of Object.entries(entry?.picks || {})) {
        const m = known[id];
        if (!isFinal(m)) continue;
        const p = pointsFor(pick, m.score);
        points += p;
        if (p === 3) exact += 1;
      }
      const name = typeof entry?.name === 'string' && entry.name.trim() ? entry.name.trim() : 'مشترك';
      return { accountId, name, points, exact };
    });
    rows.sort((a, b) => b.points - a.points || b.exact - a.exact || (a.accountId < b.accountId ? -1 : 1));
    let rank = 0;
    rows.forEach((r, i) => {
      if (i === 0 || r.points !== rows[i - 1].points) rank = i + 1;
      r.rank = rank;
    });
    return rows;
  }

  function respond({ week, rows, mine, lastWeek, shown, picksByWeek, list, member }) {
    const matches = shown.map((m) => {
      const pick = picksByWeek[weekOf(Date.parse(m.utc_date))][String(m.id)] || null;
      return {
        ...m,
        pick: pick ? { home: pick.home, away: pick.away } : null,
        points: pick && isFinal(m) ? pointsFor(pick, m.score) : null,
        open: Boolean(list) && isOpen(m),
      };
    });

    return {
      week,
      matches,
      me: { points: mine ? mine.points : 0, rank: mine ? mine.rank : null },
      leaderboard: rows.slice(0, TOP).map((r) => ({
        rank: r.rank,
        name: r.name,
        points: r.points,
        me: r.accountId === member.accountId,
      })),
      last_week: lastWeek,
    };
  }

  // --- التذكيرات ---
  const REMIND_AHEAD = 2 * 60 * MIN;
  const baghdadHour = () => new Date(now() + BAGHDAD_OFFSET).getUTCHours();
  const baghdadDate = () => new Date(now() + BAGHDAD_OFFSET).toISOString().slice(0, 10);

  // مرة واحدة لكل مفتاح: يعيد true إن لم يُرسل من قبل.
  async function once(accountId, slot, value) {
    const r = await db.transaction(`${PORTAL}/predictionNotices/${accountId}/${slot}`, (current) =>
      (current === value ? undefined : value));
    return r.committed;
  }

  // ما أُرسل في هذه العملية: لا نعيد المعاملات كل نصف ساعة.
  let weeklyDone = null;
  const reminded = { date: '', ids: new Set() };

  async function runNotices() {
    if (!notify) return 0;
    let sent = 0;
    const players = Object.entries((await db.get(`${PORTAL}/predictionPlayers`)) || {});
    const oldest = new Date(Date.parse(weekOf(now())) - KEEP_WEEKS * 7 * DAY).toISOString().slice(0, 10);
    const stale = {};
    for (const [accountId, p] of players) if (!p?.week || p.week < oldest) stale[`predictionPlayers/${accountId}`] = null;
    if (Object.keys(stale).length) await db.update(PORTAL, stale);
    const active = players.filter(([id]) => !stale[`predictionPlayers/${id}`]);
    const hour = baghdadHour();

    // نتيجة الأسبوع الماضي: يوم السبت بعد العاشرة صباحاً.
    const week = weekOf(now());
    const prev = new Date(Date.parse(`${week}T00:00:00Z`) - 7 * DAY).toISOString().slice(0, 10);
    if (baghdadDate() === week && hour >= 10 && weeklyDone !== prev) {
      const saved = await db.get(paths.matches(prev));
      const known = knownFor(prev, saved, null);
      for (const agentUid of new Set(active.map(([, p]) => p.agentUid))) {
        const rows = rankRows(await db.get(paths.network(prev, agentUid)), known);
        for (const r of rows) {
          if (!(await once(r.accountId, 'week', prev))) continue;
          await notify(r.accountId, {
            title: '🏆 انتهى أسبوع التوقّعات',
            body: r.points > 0
              ? `مرتبتك في شبكتك: #${r.rank} من ${rows.length} ${withPoints(r.points)}. أسبوع جديد بدأ، توقّع الآن!`
              : 'شاركت في توقّعات الأسبوع الماضي. أسبوع جديد بدأ، جرّب حظك مرة أخرى!',
          });
          sent += 1;
        }
      }
      weeklyDone = prev;
    }

    // تذكير قبل المباراة: مرة يومياً، من 9 صباحاً إلى 11 ليلاً.
    if (hour >= 9 && hour < 23) {
      const list = await feed();
      const soon = (list || []).filter((m) => isOpen(m) && Date.parse(m.utc_date) - now() <= REMIND_AHEAD);
      if (soon.length) {
        const today = baghdadDate();
        if (reminded.date !== today) Object.assign(reminded, { date: today, ids: new Set() });
        // من لعب هذا الأسبوع أو الماضي فقط (لا من ترك منذ أسابيع).
        for (const [accountId, p] of active) {
          if (p.week < prev || reminded.ids.has(accountId)) continue;
          let missing = false;
          for (const m of soon) {
            const net = await networkOf(weekOf(Date.parse(m.utc_date)), p.agentUid);
            if (!net?.[accountId]?.picks?.[String(m.id)]) missing = true;
          }
          if (!missing) continue;
          reminded.ids.add(accountId);
          if (!(await once(accountId, 'remind', today))) continue;
          await notify(accountId, {
            title: '⚽ مباراة بعد قليل',
            body: 'مباريات اليوم تبدأ قريباً. ضع توقّعك قبل البداية واكسب النقاط!',
          });
          sent += 1;
        }
      }
    }
    return sent;
  }

  return { board, submit, settle: () => settle(), runNotices };
}

module.exports = { createPredictions, PredictionError, weekOf, pointsFor };
