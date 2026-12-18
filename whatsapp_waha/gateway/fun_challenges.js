'use strict';

// «تحدَّ صديقاً» في ركن الترفيه لـ«مشترك نت»: صاحب التحدّي يجيب على 10 أسئلة من
// بنك التطبيق (بأرقامها)، ويرسل الرمز لصديقه، فيجيب الصديق على الأسئلة نفسها.
// الأسئلة وإجاباتها في التطبيق، فالسيرفر يحفظ الأرقام والنتائج ويتحقق من مداها فقط.
// رمز واحد لصديق واحد، وينتهي بعد 7 أيام. الاسم الأول فقط.

const PORTAL = 'subscriberPortal';
const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const EXPIRES_MS = 7 * DAY;
const KEEP_MS = 30 * DAY;
const QUESTIONS = 10;
const MAX_QUESTION = 9999;
const DAILY_LIMIT = 20;
const LIST_LIMIT = 20;
const CODE_LENGTH = 6;
const CODE_TRIES = 5;
// بلا I وO وأرقام 0 و1 كي لا تختلط عند الكتابة.
const ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const CODE_PATTERN = /^[A-HJ-NP-Z2-9]{6}$/;

class ChallengeError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

const isScore = (v) => Number.isInteger(v) && v >= 0 && v <= QUESTIONS;

function validQuestions(v) {
  if (!Array.isArray(v) || v.length !== QUESTIONS) return false;
  if (!v.every((q) => Number.isInteger(q) && q >= 0 && q <= MAX_QUESTION)) return false;
  return new Set(v).size === QUESTIONS;
}

const normalizeCode = (code) => String(code ?? '').trim().toUpperCase();

// من منظور [mine] مقابل [theirs].
const outcomeOf = (mine, theirs) => (mine > theirs ? 'win' : mine < theirs ? 'lose' : 'draw');
const OUTCOME_AR = { win: 'فزت 🎉', lose: 'خسرت', draw: 'تعادل' };

// notify(accountId, {title, body}): إشعار داخل التطبيق + فوري، لا يرمي.
function createChallenges({ db, now = Date.now, notify = null, random = Math.random }) {
  const paths = {
    challenge: (code) => `${PORTAL}/challenges/${code}`,
    all: () => `${PORTAL}/challenges`,
    index: (accountId) => `${PORTAL}/challengeIndex/${accountId}`,
    entry: (accountId, code) => `${PORTAL}/challengeIndex/${accountId}/${code}`,
  };
  const iso = (ms = now()) => new Date(ms).toISOString();

  function newCode() {
    let code = '';
    for (let i = 0; i < CODE_LENGTH; i += 1) {
      code += ALPHABET[Math.min(ALPHABET.length - 1, Math.floor(random() * ALPHABET.length))];
    }
    return code;
  }

  async function create(member, body) {
    const questions = body?.questions;
    const score = body?.score;
    if (!validQuestions(questions) || !isScore(score)) throw new ChallengeError(400, 'validation_failed');
    const index = (await db.get(paths.index(member.accountId))) || {};
    const since = now() - DAY;
    const today = Object.values(index).filter((e) => e?.role === 'owner' && Date.parse(e.at) > since);
    if (today.length >= DAILY_LIMIT) throw new ChallengeError(429, 'too_many_challenges');
    const createdAt = iso();
    const expiresAt = iso(now() + EXPIRES_MS);
    const record = {
      owner: member.accountId,
      ownerName: member.name || '',
      questions,
      ownerScore: score,
      createdAt,
      expiresAt,
    };
    for (let i = 0; i < CODE_TRIES; i += 1) {
      const code = newCode();
      const claim = await db.transaction(paths.challenge(code), (current) => (current ? undefined : record));
      if (!claim.committed) continue;
      await db.set(paths.entry(member.accountId, code), { role: 'owner', at: createdAt });
      return { code, expires_at: expiresAt };
    }
    throw new ChallengeError(503, 'challenges_unavailable');
  }

  // يرجع [code, record] صالحاً لهذا الصديق، أو يرمي.
  async function openFor(member, rawCode) {
    const code = normalizeCode(rawCode);
    if (!CODE_PATTERN.test(code)) throw new ChallengeError(404, 'challenge_not_found');
    const record = await db.get(paths.challenge(code));
    if (!record) throw new ChallengeError(404, 'challenge_not_found');
    if (record.owner === member.accountId) throw new ChallengeError(409, 'own_challenge');
    if (record.friend) throw new ChallengeError(409, 'challenge_taken');
    if (now() >= Date.parse(record.expiresAt)) throw new ChallengeError(410, 'challenge_expired');
    return [code, record];
  }

  async function lookup(member, rawCode) {
    const [code, record] = await openFor(member, rawCode);
    return { code, owner_name: record.ownerName || '', questions: record.questions };
  }

  async function answer(member, rawCode, body) {
    const score = body?.score;
    if (!isScore(score)) throw new ChallengeError(400, 'validation_failed');
    const [code, record] = await openFor(member, rawCode);
    const at = iso();
    const friend = { accountId: member.accountId, name: member.name || '', score, at };
    // أول من يجيب يأخذ التحدّي؛ الثاني في اللحظة نفسها يُرفض.
    const claim = await db.transaction(`${paths.challenge(code)}/friend`, (current) =>
      current ? undefined : friend,
    );
    if (!claim.committed) throw new ChallengeError(409, 'challenge_taken');
    await db.set(paths.entry(member.accountId, code), { role: 'friend', at });
    if (notify) {
      const name = member.name || 'صديقك';
      const ownerOutcome = outcomeOf(record.ownerScore, score);
      try {
        await notify(record.owner, {
          title: `انتهى تحدّيك مع ${name}`,
          body: `أنت ${record.ownerScore} · ${name} ${score}، ${OUTCOME_AR[ownerOutcome]}`,
        });
      } catch (error) {
        console.error('challenge notice failed:', error?.message || error);
      }
    }
    return {
      owner_name: record.ownerName || '',
      owner_score: record.ownerScore,
      my_score: score,
      outcome: outcomeOf(score, record.ownerScore),
    };
  }

  async function mine(member) {
    const index = (await db.get(paths.index(member.accountId))) || {};
    const recent = Object.entries(index)
      .filter(([, e]) => e && typeof e.at === 'string')
      .sort((a, b) => (a[1].at < b[1].at ? 1 : a[1].at > b[1].at ? -1 : 0))
      .slice(0, LIST_LIMIT);
    const out = [];
    for (const [code, entry] of recent) {
      const record = await db.get(paths.challenge(code));
      if (!record) continue;
      const owner = entry.role === 'owner';
      const friend = record.friend || null;
      let status;
      let myScore;
      let theirScore;
      let opponent;
      if (owner) {
        myScore = record.ownerScore;
        theirScore = friend ? friend.score : null;
        opponent = friend ? friend.name || '' : null;
        status = friend
          ? outcomeOf(myScore, theirScore)
          : now() >= Date.parse(record.expiresAt) ? 'expired' : 'waiting';
      } else {
        if (!friend || friend.accountId !== member.accountId) continue;
        myScore = friend.score;
        theirScore = record.ownerScore;
        opponent = record.ownerName || '';
        status = outcomeOf(myScore, theirScore);
      }
      out.push({
        code,
        role: owner ? 'owner' : 'friend',
        status,
        my_score: myScore,
        their_score: theirScore,
        opponent_name: opponent,
        created_at: record.createdAt,
      });
    }
    return out;
  }

  // يحذف التحدّيات الأقدم من 30 يوماً مع فهارس صاحبها وصديقها.
  async function prune() {
    const all = (await db.get(paths.all())) || {};
    const cutoff = now() - KEEP_MS;
    const patch = {};
    let removed = 0;
    for (const [code, record] of Object.entries(all)) {
      const created = Date.parse(record?.createdAt);
      if (!Number.isNaN(created) && created > cutoff) continue;
      patch[`challenges/${code}`] = null;
      if (record?.owner) patch[`challengeIndex/${record.owner}/${code}`] = null;
      if (record?.friend?.accountId) patch[`challengeIndex/${record.friend.accountId}/${code}`] = null;
      removed += 1;
    }
    if (removed) await db.update(PORTAL, patch);
    return removed;
  }

  return { create, lookup, answer, mine, prune };
}

module.exports = { createChallenges, ChallengeError, CODE_PATTERN };
