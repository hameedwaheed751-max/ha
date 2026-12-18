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
