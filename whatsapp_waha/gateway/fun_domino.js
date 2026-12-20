'use strict';

const crypto = require('node:crypto');

// «دومينو مع صديق» في ركن الترفيه لـ«مشترك نت»: مباراة بالأدوار بين مشتركَين حتى 101.
// السيرفر يحمل الأحجار ويتحقق من كل حركة، ولا يرى كل لاعب إلا أحجاره وعدد أحجار خصمه.
// القواعد مطابقة لـ DominoRound في lib/features/fun/domino/domino.dart في التطبيق.
// اللاعب 0 صاحب اللعبة و1 صديقه. الحجر [a, b].

const HAND_SIZE = 7;

class DominoError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

const illegal = () => new DominoError(400, 'illegal_move');

function dominoSet() {
  const out = [];
  for (let a = 0; a <= 6; a += 1) for (let b = a; b <= 6; b += 1) out.push([a, b]);
  return out;
}

const pips = ([a, b]) => a + b;
const handPips = (hand) => hand.reduce((s, t) => s + pips(t), 0);
const has = ([a, b], n) => a === n || b === n;
const other = ([a, b], n) => (a === n ? b : a);
const same = (x, y) => (x[0] === y[0] && x[1] === y[1]) || (x[0] === y[1] && x[1] === y[0]);
const isTile = (t) =>
  Array.isArray(t) && t.length === 2 && t.every((n) => Number.isInteger(n) && n >= 0 && n <= 6);

function firstStarter(hands) {
  const rank = (h) => h.reduce((m, t) => Math.max(m, t[0] === t[1] ? 100 + t[0] : pips(t)), -1);
  return rank(hands[1]) > rank(hands[0]) ? 1 : 0;
}

// [starter] الفائز بالجولة السابقة، وإلا صاحب أكبر دبل.
function dealRound(random, starter = null) {
  const tiles = dominoSet();
  for (let i = tiles.length - 1; i > 0; i -= 1) {
    const j = Math.min(i, Math.floor(random() * (i + 1)));
    [tiles[i], tiles[j]] = [tiles[j], tiles[i]];
  }
  const hands = [tiles.slice(0, HAND_SIZE), tiles.slice(HAND_SIZE, HAND_SIZE * 2)];
  const turn = starter === 0 || starter === 1 ? starter : firstStarter(hands);
  return { hands, boneyard: tiles.slice(HAND_SIZE * 2), chain: [], root: 0, turn, passes: 0 };
}

const endsOf = (r) => (r.chain.length ? [r.chain[0][0], r.chain[r.chain.length - 1][1]] : null);

function endsFor(r, tile) {
  const e = endsOf(r);
  if (!e) return ['right'];
  const [l, rt] = e;
  if (l === rt) return has(tile, rt) ? ['right'] : [];
  const out = [];
  if (has(tile, l)) out.push('left');
  if (has(tile, rt)) out.push('right');
  return out;
}

const canPlay = (r, p) => r.hands[p].some((t) => endsFor(r, t).length > 0);
const isFinished = (r) => r.hands[0].length === 0 || r.hands[1].length === 0 || r.passes >= 2;
const canDraw = (r, p) => !isFinished(r) && r.turn === p && !canPlay(r, p) && r.boneyard.length > 0;
const canPass = (r, p) => !isFinished(r) && r.turn === p && !canPlay(r, p) && r.boneyard.length === 0;

function winnerOf(r) {
  if (r.hands[0].length === 0) return 0;
  if (r.hands[1].length === 0) return 1;
  if (r.passes < 2) return null;
  const a = handPips(r.hands[0]);
  const b = handPips(r.hands[1]);
  return a < b ? 0 : b < a ? 1 : null;
}

const copy = (r) => ({
  hands: r.hands.map((h) => h.map((t) => [...t])),
  boneyard: r.boneyard.map((t) => [...t]),
  chain: r.chain.map((t) => [...t]),
  root: r.root,
  turn: r.turn,
  passes: r.passes,
});

// يرجع جولة جديدة بعد الحركة، أو يرمي DominoError بلا تغيير في [r].
function applyMove(r, p, move) {
  if (isFinished(r)) throw new DominoError(409, 'game_over');
  if (r.turn !== p) throw new DominoError(409, 'not_your_turn');
  const action = move?.action;
  const next = copy(r);
  if (action === 'play') {
    const tile = move.tile;
    if (!isTile(tile)) throw illegal();
    const i = next.hands[p].findIndex((t) => same(t, tile));
    if (i < 0 || !endsFor(r, tile).includes(move.end)) throw illegal();
    const e = endsOf(r);
    if (!e) next.chain.push([...next.hands[p][i]]);
    else if (move.end === 'left') {
      next.chain.unshift([other(tile, e[0]), e[0]]);
      next.root += 1;
    } else next.chain.push([e[1], other(tile, e[1])]);
    next.hands[p].splice(i, 1);
    next.passes = 0;
    if (!isFinished(next)) next.turn = 1 - p;
    return next;
  }
  if (action === 'draw') {
    if (!canDraw(r, p)) throw illegal();
    next.hands[p].push(next.boneyard.pop());
    return next;
  }
  if (action === 'pass') {
    if (!canPass(r, p)) throw illegal();
    next.passes += 1;
    if (!isFinished(next)) next.turn = 1 - p;
    return next;
  }
  throw illegal();
}

// نقاط الفائز بالجولة: مجموع أحجار خصمه، و0 عند التعادل.
function roundPoints(r) {
  const w = winnerOf(r);
  return w === null ? 0 : handPips(r.hands[1 - w]);
}

const rules = { dealRound, endsFor, applyMove, canDraw, canPass, isFinished, winnerOf, handPips, roundPoints };

// ---------------------------------------------------------------------------
// خدمة الألعاب

const PORTAL = 'subscriberPortal';
const SECOND = 1000;
const HOUR = 60 * 60 * SECOND;
const DAY = 24 * HOUR;
const WAIT_MS = 7 * DAY;
const IDLE_MS = 48 * HOUR;
const WATCHING_MS = 20 * SECOND;
const KEEP_MS = 30 * DAY;
const ACTIVE_LIMIT = 5;
const LIST_LIMIT = 20;
const TARGET = 101;
// وقت التفكير: 30 ثانية مجانية لكل فعل، ثم رصيد 5 دقائق لكل لاعب في المباراة.
const TURN_FREE_MS = 30 * SECOND;
const BANK_MS = 5 * 60 * SECOND;
const REACT_GAP_MS = 3 * SECOND;
// إيموجيات وعبارات ثابتة يعرضها التطبيق؛ لا نص حرّ.
const REACTIONS = new Set([
  'laugh', 'cool', 'fire', 'angry', 'clap', 'think', 'cry', 'monkey',
  'hurry', 'easy', 'nice', 'luck', 'wait', 'locked',
]);
const CODE_LENGTH = 6;
const CODE_TRIES = 5;
// رمز من 6 أرقام. الرموز القديمة بالأحرف (بلا I وO و0 و1) تبقى مقبولة حتى تنتهي ألعابها.
const ALPHABET = '0123456789';
const CODE_PATTERN = /^(?:[0-9]{6}|[A-HJ-NP-Z2-9]{6})$/;

const OUTCOME_AR = { win: 'فزت 🎉', lose: 'خسرت', draw: 'تعادل' };
const REASON_AR = {
  domino: 'انتهت الأحجار',
  blocked: 'اللعبة مقفولة',
  timeout: 'انتهى وقت التفكير',
  resign: 'انسحاب',
};

const normalizeCode = (code) => String(code ?? '').trim().toUpperCase();
// Firebase يحذف المصفوفات الفارغة وقد يرجع المصفوفة كائناً بمفاتيح رقمية.
const list = (v) => (Array.isArray(v) ? v.filter(Boolean) : v && typeof v === 'object' ? Object.values(v) : []);

function roundOf(record) {
  const r = record?.round;
  if (!r) return null;
  return {
    hands: [list(r.hands?.[0]), list(r.hands?.[1])],
    boneyard: list(r.boneyard),
    chain: list(r.chain),
    root: r.root || 0,
    turn: r.turn || 0,
    passes: r.passes || 0,
  };
}

// النقاط [صاحب اللعبة، الصديق]. السجلات القديمة بلا نقاط تبدأ من 0.
const scoresOf = (record) => [record?.scores?.p0 || 0, record?.scores?.p1 || 0];

// رصيد اللاعبين، أو null لمباراة قديمة بلا رصيد.
function banksOf(record) {
  const c = record?.clock;
  if (!c || !Number.isFinite(c.p0) || !Number.isFinite(c.p1)) return null;
  return [c.p0, c.p1];
}

function seatOf(record, accountId) {
  if (record?.owner?.accountId === accountId) return 0;
  if (record?.friend?.accountId === accountId) return 1;
  return -1;
}

function outcomeFor(result, p) {
  if (!result || result.reason === 'cancelled' || result.reason === 'expired') return null;
  if (result.winner === null || result.winner === undefined) return 'draw';
  return result.winner === p ? 'win' : 'lose';
}

// notify(accountId, {title, body}): صندوق الإشعارات + فوري. push(accountId, {title, body}): فوري فقط.
// عشوائية تشفيرية: لا يمكن توقّع التوزيع من الرموز.
const secureRandom = () => crypto.randomInt(0x100000000) / 0x100000000;

function createDominoGames({ db, now = Date.now, notify = null, push = null, random = secureRandom }) {
  const paths = {
    game: (code) => `${PORTAL}/dominoGames/${code}`,
    all: () => `${PORTAL}/dominoGames`,
    index: (accountId) => `${PORTAL}/dominoIndex/${accountId}`,
    entry: (accountId, code) => `${PORTAL}/dominoIndex/${accountId}/${code}`,
  };
  const iso = (ms = now()) => new Date(ms).toISOString();

  function newCode() {
    let code = '';
    for (let i = 0; i < CODE_LENGTH; i += 1) {
      code += ALPHABET[Math.min(ALPHABET.length - 1, Math.floor(random() * ALPHABET.length))];
    }
    return code;
  }

  // الإشعار لا يُفشل الحركة أبداً.
  async function safe(fn, accountId, message) {
    if (!fn || !accountId) return;
    try {
      await fn(accountId, message);
    } catch (error) {
      console.error('domino notice failed:', error?.message || error);
    }
  }

  const nameOf = (record, p) => (p === 0 ? record.owner?.name : record.friend?.name) || 'صديقك';
  const accountOf = (record, p) => (p === 0 ? record.owner?.accountId : record.friend?.accountId);

  async function announceEnd(record) {
    for (const p of [0, 1]) {
      const outcome = outcomeFor(record.result, p);
      if (!outcome) continue;
      await safe(notify, accountOf(record, p), {
        title: `انتهت لعبة الدومينو مع ${nameOf(record, 1 - p)}`,
        body: `${OUTCOME_AR[outcome]} · ${REASON_AR[record.result.reason] || ''} · النتيجة ${scoresOf(record)[p]} – ${scoresOf(record)[1 - p]}`,
      });
    }
  }

  // يطبّق [change] على اللعبة بمعاملة. change(current) يرجع السجل الجديد، أو undefined
  // لترك اللعبة كما هي، أو يرمي DominoError. Firebase قد يستدعيها بـ null أولاً: نرجع null
  // ليعيدها بالقيمة الحقيقية. يرجع السجل بعد المعاملة و[changed].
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
    if (result.committed && !result.value) throw new DominoError(404, 'game_not_found');
    return { record: result.value, changed: result.committed };
  }

  const watching = (record, p) => {
    const seen = Date.parse(record.seen?.[`p${p}`] || '');
    return !Number.isNaN(seen) && now() - seen <= WATCHING_MS;
  };

  const elapsed = (record) => Math.max(0, now() - Date.parse(record.lastMoveAt));
  // ما يُخصم من الرصيد: ما زاد على الثلاثين ثانية المجانية.
  const used = (record) => Math.max(0, elapsed(record) - TURN_FREE_MS);
  const outOfTime = (record) => {
    const banks = banksOf(record);
    const r = roundOf(record);
    return !!banks && !!r && used(record) > banks[r.turn];
  };
  const idle = (record) => record.state === 'playing' && (elapsed(record) >= IDLE_MS || outOfTime(record));
  const waitedOut = (record) => record.state === 'waiting' && now() >= Date.parse(record.expiresAt);

  // ينهي لعبة متوقفة 48 ساعة أو نفد وقت صاحب الدور، لصالح خصمه، ويرجع السجل الحالي.
  async function settle(code, record) {
    if (!idle(record)) return record;
    const { record: value, changed } = await mutate(code, (current) => {
      if (!idle(current)) return undefined;
      const r = roundOf(current);
      return {
        ...current,
        state: 'over',
        version: (current.version || 0) + 1,
        result: { winner: 1 - r.turn, reason: 'timeout' },
        endedAt: iso(),
      };
    });
    if (changed) await announceEnd(value);
    return value || record;
  }

  async function open(rawCode) {
    const code = normalizeCode(rawCode);
    if (!CODE_PATTERN.test(code)) throw new DominoError(404, 'game_not_found');
    const record = await db.get(paths.game(code));
    if (!record) throw new DominoError(404, 'game_not_found');
    return [code, record];
  }

  async function seated(member, rawCode) {
    const [code, found] = await open(rawCode);
    const p = seatOf(found, member.accountId);
    if (p < 0) throw new DominoError(404, 'game_not_found');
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

  function viewOf(code, record, p) {
    const r = roundOf(record);
    const playing = record.state === 'playing' && !!r;
    const out = {
      code,
      state: waitedOut(record) ? 'over' : record.state,
      me: p,
      my_hand: r ? r.hands[p] : [],
      their_count: r ? r.hands[1 - p].length : 0,
      chain: r ? r.chain : [],
      root: r ? r.root : 0,
      boneyard_count: r ? r.boneyard.length : 0,
      my_turn: playing && r.turn === p,
      can_draw: playing && rules.canDraw(r, p),
      can_pass: playing && rules.canPass(r, p),
      opponent_name: p === 0 ? record.friend?.name ?? null : record.owner?.name || '',
      version: record.version || 0,
      last: record.last || null,
      my_score: scoresOf(record)[p],
      their_score: scoresOf(record)[1 - p],
      target: TARGET,
      round_no: record.roundNo || 1,
      last_round: lastRoundFor(record.lastRound, p),
      clock: null,
      their_reaction: reactionOf(record, 1 - p),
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
    if (out.state === 'over' && result) out.result = { outcome: outcomeFor(result, p), reason: result.reason };
    return out;
  }

  function reactionOf(record, p) {
    const x = record.reactions?.[`p${p}`];
    return x && REACTIONS.has(x.id) ? { id: x.id, n: x.n || 0 } : null;
  }

  // ملخّص الجولة المنتهية من منظور [p]: يكشف اليدين. Firebase يحذف اليد الفارغة.
  function lastRoundFor(lr, p) {
    if (!lr) return null;
    const w = Number.isInteger(lr.winner) && lr.winner >= 0 ? lr.winner : null;
    return {
      no: lr.no || 1,
      outcome: w === null ? 'draw' : w === p ? 'win' : 'lose',
      reason: lr.reason,
      points: lr.points || 0,
      my_hand: list(lr.hands?.[p]),
      their_hand: list(lr.hands?.[1 - p]),
    };
  }

  async function markSeen(code, p) {
    try {
      await db.set(`${paths.game(code)}/seen/p${p}`, iso());
    } catch (error) {
      console.error('domino seen failed:', error?.message || error);
    }
  }

  // [opts.clock]: التطبيق الجديد يعرض وقت التفكير. لا وقت إلا إن طلبه اللاعبان،
  // فلا يخسر صاحب تطبيق قديم بوقت لا يراه.
  async function create(member, opts = {}) {
    if ((await activeCount(member.accountId)) >= ACTIVE_LIMIT) throw new DominoError(429, 'too_many_games');
    const createdAt = iso();
    const expiresAt = iso(now() + WAIT_MS);
    const record = {
      owner: { accountId: member.accountId, name: member.name || '' },
      state: 'waiting',
      createdAt,
      expiresAt,
      version: 0,
      timed: opts?.clock === true,
    };
    for (let i = 0; i < CODE_TRIES; i += 1) {
      const code = newCode();
      const claim = await db.transaction(paths.game(code), (current) => (current ? undefined : record));
      if (!claim.committed) continue;
      await db.set(paths.entry(member.accountId, code), { role: 'owner', at: createdAt });
      return { code, expires_at: expiresAt };
    }
    throw new DominoError(503, 'games_unavailable');
  }

  async function join(member, rawCode, opts = {}) {
    const [code, record] = await open(rawCode);
    if (record.owner?.accountId === member.accountId) throw new DominoError(409, 'own_game');
    if (record.friend?.accountId === member.accountId) return view(member, code);
    if (!record.friend && record.state === 'over') throw new DominoError(410, 'game_expired');
    if (record.friend || record.state !== 'waiting') throw new DominoError(409, 'game_taken');
    if (waitedOut(record)) throw new DominoError(410, 'game_expired');
    if ((await activeCount(member.accountId)) >= ACTIVE_LIMIT) throw new DominoError(429, 'too_many_games');
    const at = iso();
    const round = rules.dealRound(random);
    let again = false;
    const { record: value } = await mutate(code, (current) => {
      again = false;
      // طلب مكرّر من الصديق نفسه: اللعبة له أصلاً.
      if (current.friend?.accountId === member.accountId) {
        again = true;
        return undefined;
      }
      if (current.friend || current.state !== 'waiting') throw new DominoError(409, 'game_taken');
      if (now() >= Date.parse(current.expiresAt)) throw new DominoError(410, 'game_expired');
      return {
        ...current,
        friend: { accountId: member.accountId, name: member.name || '' },
        state: 'playing',
        round,
        roundNo: 1,
        scores: { p0: 0, p1: 0 },
        clock: current.timed === true && opts?.clock === true ? { p0: BANK_MS, p1: BANK_MS } : null,
        version: 1,
        joinedAt: at,
        lastMoveAt: at,
        seen: { ...(current.seen || {}), p1: at },
      };
    });
    if (again) return view(member, code);
    await db.set(paths.entry(member.accountId, code), { role: 'friend', at });
    const name = member.name || 'صديقك';
    // صاحب اللعبة على شاشة الانتظار يرى البداية بنفسه.
    if (!watching(value, 0)) {
      await safe(push, value.owner.accountId, {
        title: `بدأت لعبة الدومينو مع ${name}`,
        body: round.turn === 0 ? 'دورك، العب حجرك الأول' : `الدور على ${name}`,
      });
    }
    return viewOf(code, value, 1);
  }

  async function view(member, rawCode) {
    const [code, record, p] = await seated(member, rawCode);
    await markSeen(code, p);
    return viewOf(code, record, p);
  }

  async function move(member, rawCode, body) {
    const [code, record, p] = await seated(member, rawCode);
    if (!body || typeof body.action !== 'string' || !Number.isInteger(body.version)) {
      throw new DominoError(400, 'validation_failed');
    }
    if (record.state !== 'playing') throw new DominoError(409, 'game_over');
    let turnPassed = false;
    let newRound = false;
    const { record: value } = await mutate(code, (current) => {
      turnPassed = false;
      newRound = false;
      if (current.state !== 'playing') throw new DominoError(409, 'game_over');
      if (current.version !== body.version) throw new DominoError(409, 'stale_game');
      if (outOfTime(current)) throw new DominoError(409, 'game_over');
      const after = rules.applyMove(roundOf(current), p, body);
      const at = iso();
      const next = {
        ...current,
        round: after,
        version: current.version + 1,
        lastMoveAt: at,
        last: body.action === 'play'
          ? { by: p, action: 'play', tile: body.tile, end: body.end }
          : { by: p, action: body.action },
        seen: { ...(current.seen || {}), [`p${p}`]: at },
      };
      const banks = banksOf(current);
      if (banks) {
        banks[p] -= used(current);
        next.clock = { p0: banks[0], p1: banks[1] };
      }
      if (rules.isFinished(after)) {
        const w = rules.winnerOf(after);
        const reason = after.passes >= 2 ? 'blocked' : 'domino';
        const points = rules.roundPoints(after);
        const scores = scoresOf(current);
        if (w !== null) scores[w] += points;
        next.scores = { p0: scores[0], p1: scores[1] };
        next.lastRound = { no: current.roundNo || 1, winner: w === null ? -1 : w, reason, points, hands: after.hands };
        if (scores[0] >= TARGET || scores[1] >= TARGET) {
          next.state = 'over';
          next.result = { winner: scores[0] > scores[1] ? 0 : 1, reason };
          next.endedAt = at;
        } else {
          // الجولة التالية فوراً: يبدؤها الفائز، وعند التعادل صاحب أكبر دبل.
          next.round = rules.dealRound(random, w);
          next.roundNo = (current.roundNo || 1) + 1;
          newRound = true;
          turnPassed = next.round.turn !== p;
        }
      } else turnPassed = after.turn !== p;
      return next;
    });
    if (value.state === 'over') await announceEnd(value);
    else if (turnPassed) {
      if (!watching(value, 1 - p)) {
        await safe(push, accountOf(value, 1 - p), newRound
          ? { title: `جولة جديدة في الدومينو مع ${nameOf(value, p)}`, body: 'دورك، ابدأ الجولة' }
          : { title: `دورك في الدومينو مع ${nameOf(value, p)}`, body: 'افتح اللعبة والعب حركتك' });
      }
    }
    return viewOf(code, value, p);
  }

  async function resign(member, rawCode) {
    const [code, record, p] = await seated(member, rawCode);
    if (record.state === 'over' || waitedOut(record)) throw new DominoError(409, 'game_over');
    const { record: value } = await mutate(code, (current) => {
      if (current.state === 'over') throw new DominoError(409, 'game_over');
      const result = current.state === 'waiting'
        ? { winner: null, reason: 'cancelled' }
        : { winner: 1 - p, reason: 'resign' };
      return { ...current, state: 'over', result, version: (current.version || 0) + 1, endedAt: iso() };
    });
    if (value.result.reason === 'resign') await announceEnd(value);
    return viewOf(code, value, p);
  }

  // إيموجي أو عبارة من القائمة لخصمه. لا يغيّر النسخة، فلا يُفسد حركة جارية.
  async function react(member, rawCode, id) {
    const [code, record, p] = await seated(member, rawCode);
    if (typeof id !== 'string' || !REACTIONS.has(id)) throw new DominoError(400, 'validation_failed');
    if (!record.friend) throw new DominoError(409, 'game_not_started');
    const { record: value } = await mutate(code, (current) => {
      const key = `p${p}`;
      const prev = current.reactions?.[key];
      if (prev && now() - Date.parse(prev.at) < REACT_GAP_MS) throw new DominoError(429, 'too_fast');
      return {
        ...current,
        reactions: { ...(current.reactions || {}), [key]: { id, n: (prev?.n || 0) + 1, at: iso() } },
      };
    });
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
        created_at: record.createdAt,
      });
    }
    return { games };
  }

  // يحذف الألعاب التي مرّ 30 يوماً على آخر نشاط فيها، مع فهارس لاعبَيها.
  async function prune() {
    const all = (await db.get(paths.all())) || {};
    const cutoff = now() - KEEP_MS;
    const patch = {};
    let removed = 0;
    for (const [code, record] of Object.entries(all)) {
      const last = Date.parse(record?.endedAt || record?.lastMoveAt || record?.createdAt);
      if (!Number.isNaN(last) && last > cutoff) continue;
      patch[`dominoGames/${code}`] = null;
      if (record?.owner?.accountId) patch[`dominoIndex/${record.owner.accountId}/${code}`] = null;
      if (record?.friend?.accountId) patch[`dominoIndex/${record.friend.accountId}/${code}`] = null;
      removed += 1;
    }
    if (removed) await db.update(PORTAL, patch);
    return removed;
  }

  return { create, join, view, move, resign, react, mine, prune };
}

module.exports = { rules, DominoError, createDominoGames, CODE_PATTERN, TARGET };
