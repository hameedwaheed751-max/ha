'use strict';

// «دومينو مع صديق» في ركن الترفيه لـ«مشترك نت»: جولة واحدة بالأدوار بين مشتركَين.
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

function dealRound(random) {
  const tiles = dominoSet();
  for (let i = tiles.length - 1; i > 0; i -= 1) {
    const j = Math.min(i, Math.floor(random() * (i + 1)));
    [tiles[i], tiles[j]] = [tiles[j], tiles[i]];
  }
  const hands = [tiles.slice(0, HAND_SIZE), tiles.slice(HAND_SIZE, HAND_SIZE * 2)];
  return { hands, boneyard: tiles.slice(HAND_SIZE * 2), chain: [], root: 0, turn: firstStarter(hands), passes: 0 };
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

const rules = { dealRound, endsFor, applyMove, canDraw, canPass, isFinished, winnerOf, handPips };

module.exports = { rules, DominoError };
