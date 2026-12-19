'use strict';

const crypto = require('node:crypto');

// «طاولي مع صديق» في ركن الترفيه لـ«مشترك نت»: الطاولي العادي بالأدوار حتى 3 نقاط.
// السيرفر يرمي الزهر ويتحقق من كل دور. القواعد مطابقة لـ lib/features/fun/tawla/tawla.dart
// في التطبيق، والأمثلة المشتركة في fun_tawla.cases.json تضمن التطابق.
//
// التخزين مطلق بترقيم اللاعب 0 (صاحب اللعبة): points[i] للبيت i+1 من جهته، موجب لأحجاره
// وسالب لأحجار اللاعب 1. الخطوات بترقيم اللاعب المتحرّك: 1–24، و25 البار، و0 الإخراج.

const BAR = 25;
const OFF = 0;
const CHECKERS = 15;
const TARGET = 3;

class TawlaError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

// ---------------------------------------------------------------------------
// القواعد

function initial() {
  const points = new Array(24).fill(0);
  for (const [point, n] of [[24, 2], [13, 5], [8, 3], [6, 5]]) {
    points[point - 1] = n;
    points[25 - point - 1] = -n;
  }
  return { points, bar: [0, 0], off: [0, 0] };
}

const absOf = (player, rel) => (player === 0 ? rel : 25 - rel);
const signOf = (player) => (player === 0 ? 1 : -1);

function own(pos, player, rel) {
  const v = pos.points[absOf(player, rel) - 1] * signOf(player);
  return v > 0 ? v : 0;
}

function theirs(pos, player, rel) {
  const v = pos.points[absOf(player, rel) - 1] * signOf(player);
  return v < 0 ? -v : 0;
}

function allHome(pos, player) {
  if (pos.bar[player] > 0) return false;
  for (let rel = 7; rel <= 24; rel += 1) if (own(pos, player, rel) > 0) return false;
  return true;
}

function stepFor(pos, player, from, die) {
  if (pos.bar[player] > 0 && from !== BAR) return null;
  if (from === BAR) {
    if (pos.bar[player] === 0) return null;
  } else if (own(pos, player, from) === 0) return null;
  const target = from - die;
  if (target >= 1) {
    if (theirs(pos, player, target) >= 2) return null;
    return [from, target];
  }
  if (!allHome(pos, player)) return null;
  if (target < 0) {
    for (let rel = from + 1; rel <= 6; rel += 1) if (own(pos, player, rel) > 0) return null;
  }
  return [from, OFF];
}

function applyStep(pos, player, [from, to]) {
  const points = [...pos.points];
  const bar = [...pos.bar];
  const off = [...pos.off];
  const sign = signOf(player);
  if (from === BAR) bar[player] -= 1;
  else points[absOf(player, from) - 1] -= sign;
  if (to === OFF) off[player] += 1;
  else {
    const i = absOf(player, to) - 1;
    if (points[i] === -sign) {
      points[i] = 0;
      bar[1 - player] += 1;
    }
    points[i] += sign;
  }
  return { points, bar, off };
}

const applyTurn = (pos, player, steps) => steps.reduce((p, s) => applyStep(p, player, s), pos);

function keyOf(pos) {
  const pts = [];
  pos.points.forEach((v, i) => {
    if (v !== 0) pts.push(`${i + 1}:${v}`);
  });
  return `${pts.join(',')}|${pos.bar[0]},${pos.bar[1]}|${pos.off[0]},${pos.off[1]}`;
}

// كل الأدوار الكاملة بعد قاعدتي أقصى عدد والزهرة الأكبر، بكل ترتيباتها.
function maximal(pos, player, dice) {
  const out = [];
  const walk = (p, left, steps, used) => {
    let moved = false;
    const tried = new Set();
    left.forEach((die, i) => {
      if (tried.has(die)) return;
      tried.add(die);
      const rest = left.filter((_, j) => j !== i);
      for (let from = BAR; from >= 1; from -= 1) {
        const s = stepFor(p, player, from, die);
        if (!s) continue;
        moved = true;
        walk(applyStep(p, player, s), rest, [...steps, s], [...used, die]);
      }
    });
    if (!moved) out.push({ steps, used });
  };
  const all = dice[0] === dice[1] ? [dice[0], dice[0], dice[0], dice[0]] : [dice[0], dice[1]];
  walk(pos, all, [], []);
  const longest = Math.max(0, ...out.map((s) => s.steps.length));
  let kept = out.filter((s) => s.steps.length === longest);
  if (longest === 1 && dice[0] !== dice[1]) {
    const big = Math.max(dice[0], dice[1]);
    const withBig = kept.filter((s) => s.used[0] === big);
    if (withBig.length) kept = withBig;
  }
  return kept;
}

// الأدوار القانونية، واحد لكل وضع ناتج. لا حركة ممكنة = [[]].
function legalTurns(pos, player, dice) {
  const seen = new Set();
  const out = [];
  for (const s of maximal(pos, player, dice)) {
    const k = keyOf(applyTurn(pos, player, s.steps));
    if (seen.has(k)) continue;
    seen.add(k);
    out.push(s.steps);
  }
  return out;
}

const sameSteps = (a, b) => a.length === b.length && a.every((s, i) => s[0] === b[i][0] && s[1] === b[i][1]);

function isLegalTurn(pos, player, dice, steps) {
  return maximal(pos, player, dice).some((s) => sameSteps(s.steps, steps));
}

const roundWinner = (pos) => (pos.off[0] >= CHECKERS ? 0 : pos.off[1] >= CHECKERS ? 1 : null);
const roundPoints = (pos, winner) => (pos.off[1 - winner] === 0 ? 2 : 1);

const encode = (pos) => `${pos.points.join(',')}|${pos.bar.join(',')}|${pos.off.join(',')}`;

function decode(text) {
  const [pts, bar, off] = String(text || '').split('|');
  const ints = (s, n) => {
    const v = String(s || '').split(',').map((x) => Number.parseInt(x, 10) || 0);
    return v.length === n ? v : new Array(n).fill(0);
  };
  return { points: ints(pts, 24), bar: ints(bar, 2), off: ints(off, 2) };
}

const rules = {
  initial, legalTurns, applyStep, applyTurn, isLegalTurn, roundWinner, roundPoints, keyOf, encode, decode,
};

// ---------------------------------------------------------------------------
// الخدمة

const PORTAL = 'subscriberPortal';
const SECOND = 1000;
const HOUR = 60 * 60 * SECOND;
const DAY = 24 * HOUR;
const WAIT_MS = 7 * DAY;
const IDLE_MS = 48 * HOUR;
// وقت التفكير: لكل دور 30 ثانية مجانية، ثم رصيد 5 دقائق للمباراة كلها.
const TURN_FREE_MS = 30 * SECOND;
const BANK_MS = 5 * 60 * SECOND;
const WATCHING_MS = 20 * SECOND;
const KEEP_MS = 30 * DAY;
const ACTIVE_LIMIT = 5;
const LIST_LIMIT = 20;
const CODE_LENGTH = 6;
const CODE_TRIES = 5;
const CODE_PATTERN = /^[0-9]{6}$/;

const OUTCOME_AR = { win: 'فزت 🎉', lose: 'خسرت' };
const REASON_AR = { resign: 'انسحاب', timeout: 'انتهى وقت التفكير' };

const normalizeCode = (code) => String(code ?? '').trim();
// Firebase يحذف المصفوفات الفارغة وقد يرجع المصفوفة كائناً بمفاتيح رقمية.
const list = (v) => (Array.isArray(v) ? v : v && typeof v === 'object' ? Object.values(v) : []);
const diceOf = (v) => {
  const d = list(v).map(Number);
  return d.length === 2 && d.every((x) => Number.isInteger(x) && x >= 1 && x <= 6) ? d : null;
};
const stepsOf = (v) => list(v).map((s) => list(s).map(Number));

function roundOf(record) {
  const r = record?.round;
  if (!r) return null;
  return { pos: decode(r.pos), turn: r.turn === 1 ? 1 : 0, dice: diceOf(r.dice) };
}

// رصيد اللاعبين، أو null لمباراة قديمة بلا رصيد.
function banksOf(record) {
  const c = record?.clock;
  if (!c || !Number.isFinite(c.p0) || !Number.isFinite(c.p1)) return null;
  return [c.p0, c.p1];
}

const scoresOf = (record) => [record?.scores?.p0 || 0, record?.scores?.p1 || 0];

function seatOf(record, accountId) {
  if (record?.owner?.accountId === accountId) return 0;
  if (record?.friend?.accountId === accountId) return 1;
  return -1;
}

function outcomeFor(result, p) {
  if (!result || !Number.isInteger(result.winner)) return null;
  return result.winner === p ? 'win' : 'lose';
}

const secureRandom = () => crypto.randomInt(0x100000000) / 0x100000000;

function createTawlaGames({ db, now = Date.now, notify = null, push = null, random = secureRandom }) {
  const paths = {
    game: (code) => `${PORTAL}/tawlaGames/${code}`,
    all: () => `${PORTAL}/tawlaGames`,
    index: (accountId) => `${PORTAL}/tawlaIndex/${accountId}`,
    entry: (accountId, code) => `${PORTAL}/tawlaIndex/${accountId}/${code}`,
  };
  const iso = (ms = now()) => new Date(ms).toISOString();
  const die = () => Math.min(6, Math.floor(random() * 6) + 1);
  const roll = () => [die(), die()];

  function newCode() {
    let code = '';
    for (let i = 0; i < CODE_LENGTH; i += 1) code += String(Math.min(9, Math.floor(random() * 10)));
    return code;
  }

  // الإشعار لا يُفشل الحركة أبداً.
  async function safe(fn, accountId, message) {
    if (!fn || !accountId) return;
    try {
      await fn(accountId, message);
    } catch (error) {
      console.error('tawla notice failed:', error?.message || error);
    }
  }

  const nameOf = (record, p) => (p === 0 ? record.owner?.name : record.friend?.name) || 'صديقك';
  const accountOf = (record, p) => (p === 0 ? record.owner?.accountId : record.friend?.accountId);

  async function announceEnd(record) {
    for (const p of [0, 1]) {
      const outcome = outcomeFor(record.result, p);
      if (!outcome) continue;
      const s = scoresOf(record);
      const parts = [OUTCOME_AR[outcome], REASON_AR[record.result.reason], `النتيجة ${s[p]} – ${s[1 - p]}`];
      await safe(notify, accountOf(record, p), {
        title: `انتهت مباراة الطاولي مع ${nameOf(record, 1 - p)}`,
        body: parts.filter(Boolean).join(' · '),
      });
    }
  }

  // يطبّق [change] بمعاملة: يرجع السجل الجديد، أو undefined لتركه، أو يرمي TawlaError.
  async function mutate(code, change) {
    let failure = null;
    const result = await db.transaction(paths.game(code), (current) => {
      failure = null;
      if (current === null || current === undefined) return null;
      try {
        return change(current);
      } catch (error) {
        failure = error;
        return undefined;
      }
    });
    if (failure) throw failure;
    if (result.committed && !result.value) throw new TawlaError(404, 'game_not_found');
    return { record: result.value, changed: result.committed };
  }

  const watching = (record, p) => {
    const seen = Date.parse(record.seen?.[`p${p}`] || '');
    return !Number.isNaN(seen) && now() - seen <= WATCHING_MS;
  };
  const elapsed = (record) => Math.max(0, now() - Date.parse(record.lastMoveAt));
  // ما استهلكه صاحب الدور من رصيده حتى الآن.
  const used = (record) => Math.max(0, elapsed(record) - TURN_FREE_MS);
  const outOfTime = (record) => {
    const banks = banksOf(record);
    const r = roundOf(record);
    return !!banks && !!r && used(record) > banks[r.turn];
  };
  const idle = (record) => record.state === 'playing' && (elapsed(record) >= IDLE_MS || outOfTime(record));
  const waitedOut = (record) => record.state === 'waiting' && now() >= Date.parse(record.expiresAt);

  // ينهي مباراة متوقفة 48 ساعة، أو نفد فيها رصيد صاحب الدور، لصالح الآخر.
  async function settle(code, record) {
    if (!idle(record)) return record;
    const { record: value, changed } = await mutate(code, (current) => {
      if (!idle(current)) return undefined;
      return {
        ...current,
        state: 'over',
        version: (current.version || 0) + 1,
        result: { winner: 1 - roundOf(current).turn, reason: 'timeout' },
        endedAt: iso(),
      };
    });
    if (changed) await announceEnd(value);
    return value || record;
  }

  async function open(rawCode) {
    const code = normalizeCode(rawCode);
    if (!CODE_PATTERN.test(code)) throw new TawlaError(404, 'game_not_found');
    const record = await db.get(paths.game(code));
    if (!record) throw new TawlaError(404, 'game_not_found');
    return [code, record];
  }

  async function seated(member, rawCode) {
    const [code, found] = await open(rawCode);
    const p = seatOf(found, member.accountId);
    if (p < 0) throw new TawlaError(404, 'game_not_found');
    return [code, await settle(code, found), p];
  }

  async function activeCount(accountId) {
    const index = (await db.get(paths.index(accountId))) || {};
    let n = 0;
    for (const code of Object.keys(index)) {
      const record = await db.get(paths.game(code));
      if (!record) continue;
      if (record.state === 'playing' && !idle(record)) n += 1;
      else if (record.state === 'waiting' && !waitedOut(record)) n += 1;
    }
    return n;
  }

  // الوضع من جهة [p]: الفهرس 0 بيته 1، موجب لأحجاره.
  function sidePoints(pos, p) {
    if (p === 0) return [...pos.points];
    return pos.points.map((_, i) => -pos.points[23 - i] || 0);
  }

  function viewOf(code, record, p) {
    const r = roundOf(record);
    const over = record.state === 'over' || waitedOut(record);
    const playing = record.state === 'playing' && !!r && !over;
    const pos = r ? r.pos : initial();
    const scores = scoresOf(record);
    const out = {
      code,
      state: over ? 'over' : record.state,
      me: p,
      points: sidePoints(pos, p),
      my_bar: pos.bar[p],
      their_bar: pos.bar[1 - p],
      my_off: pos.off[p],
      their_off: pos.off[1 - p],
      my_turn: playing && r.turn === p,
      dice: playing ? r.dice : null,
      opponent_name: p === 0 ? record.friend?.name ?? null : record.owner?.name || '',
      version: record.version || 0,
      last: record.last
        ? { by: record.last.by === p ? 'me' : 'them', steps: stepsOf(record.last.steps), dice: diceOf(record.last.dice) }
        : null,
      my_score: scores[p],
      their_score: scores[1 - p],
      target: TARGET,
      round_no: record.roundNo || 1,
      last_round: record.lastRound
        ? {
          no: record.lastRound.no || 1,
          outcome: record.lastRound.winner === p ? 'win' : 'lose',
          points: record.lastRound.points || 1,
          mars: record.lastRound.points === 2,
        }
        : null,
      result: null,
      clock: null,
    };
    const banks = banksOf(record);
    if (playing && banks) {
      out.clock = {
        my_bank_ms: banks[p],
        their_bank_ms: banks[1 - p],
        turn_left_ms: Math.max(0, TURN_FREE_MS + banks[r.turn] - elapsed(record)),
        turn_free_ms: TURN_FREE_MS,
      };
    }
    if (record.state === 'waiting') out.expires_at = record.expiresAt;
    const result = waitedOut(record) ? { winner: null, reason: 'expired' } : record.result;
    if (over && result) out.result = { outcome: outcomeFor(result, p), reason: result.reason };
    return out;
  }

  async function markSeen(code, p) {
    try {
      await db.set(`${paths.game(code)}/seen/p${p}`, iso());
    } catch (error) {
      console.error('tawla seen failed:', error?.message || error);
    }
  }

  async function create(member) {
    if ((await activeCount(member.accountId)) >= ACTIVE_LIMIT) throw new TawlaError(429, 'too_many_games');
    const createdAt = iso();
    const expiresAt = iso(now() + WAIT_MS);
    const record = {
      owner: { accountId: member.accountId, name: member.name || '' },
      state: 'waiting',
      createdAt,
      expiresAt,
      version: 0,
    };
    for (let i = 0; i < CODE_TRIES; i += 1) {
      const code = newCode();
      const claim = await db.transaction(paths.game(code), (current) => (current ? undefined : record));
      if (!claim.committed) continue;
      await db.set(paths.entry(member.accountId, code), { role: 'owner', at: createdAt });
      return { code, expires_at: expiresAt };
    }
    throw new TawlaError(503, 'games_unavailable');
  }

  // رمية الافتتاح: زهرة لكل لاعب حتى تختلفا، والأعلى يبدأ بهما.
  function opening() {
    let a = die();
    let b = die();
    while (a === b) {
      a = die();
      b = die();
    }
    return { pos: encode(initial()), turn: a > b ? 0 : 1, dice: [Math.max(a, b), Math.min(a, b)] };
  }

  async function join(member, rawCode) {
    const [code, record] = await open(rawCode);
    if (record.owner?.accountId === member.accountId) throw new TawlaError(409, 'own_game');
    if (record.friend?.accountId === member.accountId) return view(member, code);
    if (!record.friend && record.state === 'over') throw new TawlaError(410, 'game_expired');
    if (record.friend || record.state !== 'waiting') throw new TawlaError(409, 'game_taken');
    if (waitedOut(record)) throw new TawlaError(410, 'game_expired');
    if ((await activeCount(member.accountId)) >= ACTIVE_LIMIT) throw new TawlaError(429, 'too_many_games');
    const at = iso();
    const round = opening();
    let again = false;
    const { record: value } = await mutate(code, (current) => {
      again = false;
      if (current.friend?.accountId === member.accountId) {
        again = true;
        return undefined;
      }
      if (current.friend || current.state !== 'waiting') throw new TawlaError(409, 'game_taken');
      if (now() >= Date.parse(current.expiresAt)) throw new TawlaError(410, 'game_expired');
      return {
        ...current,
        friend: { accountId: member.accountId, name: member.name || '' },
        state: 'playing',
        round,
        roundNo: 1,
        scores: { p0: 0, p1: 0 },
        clock: { p0: BANK_MS, p1: BANK_MS },
        version: 1,
        joinedAt: at,
        lastMoveAt: at,
        seen: { ...(current.seen || {}), p1: at },
      };
    });
    if (again) return view(member, code);
    await db.set(paths.entry(member.accountId, code), { role: 'friend', at });
    const name = member.name || 'صديقك';
    if (!watching(value, 0)) {
      await safe(push, value.owner.accountId, {
        title: `بدأت مباراة الطاولي مع ${name}`,
        body: round.turn === 0 ? `دورك، الزهر ${round.dice[0]} و${round.dice[1]}` : `الدور على ${name}`,
      });
    }
    return viewOf(code, value, 1);
  }

  async function view(member, rawCode) {
    const [code, record, p] = await seated(member, rawCode);
    await markSeen(code, p);
    return viewOf(code, record, p);
  }

  function parseSteps(steps) {
    if (!Array.isArray(steps) || steps.length > 4) return null;
    const out = [];
    for (const s of steps) {
      if (!Array.isArray(s) || s.length !== 2) return null;
      const [from, to] = s;
      if (!Number.isInteger(from) || !Number.isInteger(to) || from < 1 || from > 25 || to < 0 || to > 24) return null;
      out.push([from, to]);
    }
    return out;
  }

  async function move(member, rawCode, body) {
    const [code, record, p] = await seated(member, rawCode);
    const steps = parseSteps(body?.steps);
    if (!steps || !Number.isInteger(body?.version)) throw new TawlaError(400, 'validation_failed');
    if (record.state !== 'playing') throw new TawlaError(409, 'game_over');
    let newRound = false;
    const { record: value } = await mutate(code, (current) => {
      newRound = false;
      if (current.state !== 'playing') throw new TawlaError(409, 'game_over');
      if (current.version !== body.version) throw new TawlaError(409, 'stale_game');
      const r = roundOf(current);
      if (r.turn !== p) throw new TawlaError(409, 'not_your_turn');
      if (outOfTime(current)) throw new TawlaError(409, 'game_over');
      if (!r.dice || !isLegalTurn(r.pos, p, r.dice, steps)) throw new TawlaError(400, 'illegal_move');
      const after = applyTurn(r.pos, p, steps);
      const at = iso();
      const next = {
        ...current,
        version: current.version + 1,
        lastMoveAt: at,
        last: { by: p, steps, dice: r.dice },
        seen: { ...(current.seen || {}), [`p${p}`]: at },
      };
      const banks = banksOf(current);
      if (banks) {
        banks[p] -= used(current);
        next.clock = { p0: banks[0], p1: banks[1] };
      }
      const w = roundWinner(after);
      if (w === null) {
        next.round = { pos: encode(after), turn: 1 - p, dice: roll() };
        return next;
      }
      const points = roundPoints(after, w);
      const scores = scoresOf(current);
      scores[w] += points;
      next.scores = { p0: scores[0], p1: scores[1] };
      next.lastRound = { no: current.roundNo || 1, winner: w, points };
      if (scores[w] >= TARGET) {
        next.state = 'over';
        next.round = { pos: encode(after), turn: w, dice: r.dice };
        next.result = { winner: w, reason: 'score' };
        next.endedAt = at;
      } else {
        next.round = { pos: encode(initial()), turn: w, dice: roll() };
        next.roundNo = (current.roundNo || 1) + 1;
        newRound = true;
      }
      return next;
    });
    if (value.state === 'over') await announceEnd(value);
    else {
      const r = roundOf(value);
      if (!watching(value, r.turn)) {
        const dice = `الزهر ${r.dice[0]} و${r.dice[1]}`;
        await safe(push, accountOf(value, r.turn), newRound
          ? { title: `جولة جديدة في الطاولي مع ${nameOf(value, 1 - r.turn)}`, body: `${dice}، ابدأ الجولة` }
          : { title: `دورك في الطاولي مع ${nameOf(value, 1 - r.turn)}`, body: `${dice}، العب دورك` });
      }
    }
    return viewOf(code, value, p);
  }

  async function resign(member, rawCode) {
    const [code, record, p] = await seated(member, rawCode);
    if (record.state === 'over' || waitedOut(record)) throw new TawlaError(409, 'game_over');
    const { record: value } = await mutate(code, (current) => {
      if (current.state === 'over') throw new TawlaError(409, 'game_over');
      const result = current.state === 'waiting'
        ? { winner: null, reason: 'cancelled' }
        : { winner: 1 - p, reason: 'resign' };
      return { ...current, state: 'over', result, version: (current.version || 0) + 1, endedAt: iso() };
    });
    if (value.result.reason === 'resign') await announceEnd(value);
    return viewOf(code, value, p);
  }

  async function mine(member) {
    const index = (await db.get(paths.index(member.accountId))) || {};
    const recent = Object.entries(index)
      .filter(([, e]) => e && typeof e.at === 'string')
      .sort((a, b) => (a[1].at < b[1].at ? 1 : a[1].at > b[1].at ? -1 : 0))
      .slice(0, LIST_LIMIT);
    const games = [];
    for (const [code, entry] of recent) {
      const found = await db.get(paths.game(code));
      if (!found) continue;
      const p = seatOf(found, member.accountId);
      if (p < 0) continue;
      const record = await settle(code, found);
      const v = viewOf(code, record, p);
      games.push({
        code,
        role: entry.role === 'owner' ? 'owner' : 'friend',
        state: v.state,
        my_turn: v.my_turn,
        outcome: v.result?.outcome ?? null,
        reason: v.result?.reason ?? null,
        opponent_name: v.opponent_name,
        my_score: v.my_score,
        their_score: v.their_score,
        created_at: record.createdAt,
      });
    }
    return { games };
  }

  // يحذف المباريات التي مرّ 30 يوماً على آخر نشاط فيها، مع فهارس لاعبَيها.
  async function prune() {
    const all = (await db.get(paths.all())) || {};
    const cutoff = now() - KEEP_MS;
    const patch = {};
    let removed = 0;
    for (const [code, record] of Object.entries(all)) {
      const last = Date.parse(record?.endedAt || record?.lastMoveAt || record?.createdAt);
      if (!Number.isNaN(last) && last > cutoff) continue;
      patch[`tawlaGames/${code}`] = null;
      if (record?.owner?.accountId) patch[`tawlaIndex/${record.owner.accountId}/${code}`] = null;
      if (record?.friend?.accountId) patch[`tawlaIndex/${record.friend.accountId}/${code}`] = null;
      removed += 1;
    }
    if (removed) await db.update(PORTAL, patch);
    return removed;
  }

  return { create, join, view, move, resign, mine, prune };
}

module.exports = { rules, TawlaError, createTawlaGames, CODE_PATTERN, TARGET };
