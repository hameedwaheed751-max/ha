'use strict';

// خدمة «مشترك نت» داخل البوابة (قرار D7). مطفأة افتراضياً، ولا تلمس أي مسار قائم.
// كل ما تكتبه تحت العقدة الجديدة subscriberPortal/، وتقرأ من agents/** فقط.
// العقد الكامل في C:\Mushtaraknet\docs\SUBSCRIBER_API.md.

const crypto = require('node:crypto');
const { SportsError } = require('./sports_feed');
const { WeatherError } = require('./weather_feed');
const { PredictionError } = require('./predictions');
const { ChallengeError } = require('./fun_challenges');
const { DominoError } = require('./fun_domino');
const { TawlaError } = require('./fun_tawla');
const express = require('express');

const PORTAL = 'subscriberPortal';
const INVITATION_TTL_MS = 48 * 60 * 60 * 1000;
const CODE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
const CODE_LENGTH = 8;
const ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
const IDEMPOTENCY_PATTERN = /^[A-Za-z0-9_-]{8,128}$/;
const OPEN_RENEWAL = new Set(['pending', 'approved', 'processing']);
const LEDGER_TYPES = new Set(['subscription', 'renewal', 'payment', 'debt', 'settlement', 'discount', 'addition']);
const CONNECTIONS = new Set(['online', 'offline', 'unknown']);
const MAX_LEDGER_ENTRIES = 40;
const MAX_CATALOG_PACKAGES = 60;
const MAX_ANNOUNCEMENTS_PER_DAY = 3;
const MAX_ANNOUNCEMENT_LENGTH = 500;

class PortalError extends Error {
  constructor(status, code, message = '') {
    super(message || code);
    this.status = status;
    this.code = code;
  }
}

const fail = (status, code, message) => {
  throw new PortalError(status, code, message);
};

function normalizePhone(value) {
  let phone = String(value || '').replace(/\D/g, '');
  if (phone.startsWith('00')) phone = phone.slice(2);
  if (phone.startsWith('9640')) phone = `964${phone.slice(4)}`;
  else if (phone.startsWith('0')) phone = `964${phone.slice(1)}`;
  else if (phone.length === 10 && phone.startsWith('7')) phone = `964${phone}`;
  return phone;
}

// حساب «الهاتف وكلمة المرور» في مشروع mushtarak-net معرّفه الداخلي
// <964…>@phone.mushtarak.net. الربط يقارن هذا الرقم برقم المشترك عند الوكيل.
const ACCOUNT_EMAIL_PATTERN = /^(964\d{9,11})@phone\.mushtarak\.net$/i;

function accountPhoneFromToken(decoded) {
  if (decoded && typeof decoded.phone_number === 'string' && decoded.phone_number) {
    return normalizePhone(decoded.phone_number);
  }
  const match = ACCOUNT_EMAIL_PATTERN.exec(String(decoded?.email || ''));
  return match ? match[1] : '';
}

// الاسم الأول للترتيب. رقم هاتف أو اسم مستخدم لاتيني (يكتبه الوكيل أحياناً بدل الاسم) لا يظهر.
// «عبد» و«أبو» و«أم» تبقى مع الكلمة التالية: «عبد الرحمن»، «أبو علي».
const NAME_PREFIXES = new Set(['عبد', 'أبو', 'ابو', 'أم', 'ام']);
const nameWord = (w) => Boolean(w) && !/[0-9_@+]/.test(w) && /[\u0600-\u06FF]/.test(w);

function displayFirstName(value) {
  const words = String(value || '').trim().split(/\s+/);
  const first = words[0] || '';
  if (!nameWord(first)) return 'مشترك';
  const name = NAME_PREFIXES.has(first) && nameWord(words[1]) ? `${first} ${words[1]}` : first;
  return name.slice(0, 24);
}

function normalizeCode(value) {
  return String(value || '').toUpperCase().replace(/[\s-]/g, '');
}

function text(value, max = 120) {
  return typeof value === 'string' ? value.trim().slice(0, max) : '';
}

function amount(value) {
  const n = Number(value);
  return Number.isFinite(n) ? Math.round(n) : 0;
}

function isoOrNull(value) {
  if (typeof value !== 'string' || !value.trim()) return null;
  return Number.isNaN(Date.parse(value)) ? null : value.trim().slice(0, 40);
}

function listOf(value) {
  if (!value) return [];
  return Array.isArray(value) ? value.filter(Boolean) : Object.values(value).filter(Boolean);
}

function entriesOf(value) {
  return value && typeof value === 'object' ? Object.entries(value) : [];
}

function requireId(value) {
  const id = String(value || '');
  if (!ID_PATTERN.test(id)) fail(400, 'validation_failed');
  return id;
}

function sanitizeLedgerEntry(entry) {
  if (!entry || typeof entry !== 'object') return null;
  const id = String(entry.id || '');
  const date = isoOrNull(entry.date);
  if (!ID_PATTERN.test(id) || !date) return null;
  return {
    id,
    date,
    type: LEDGER_TYPES.has(entry.type) ? entry.type : 'addition',
    amount: amount(entry.amount),
    description: text(entry.description),
    balance_after: entry.balance_after === null || entry.balance_after === undefined
      ? null
      : amount(entry.balance_after),
    pending: entry.pending === true,
  };
}

// الملخص يحسبه تطبيق الوكيل بكود Dart نفسه (D5-ب)؛ الخادم يقبل الحقول المعروفة فقط.
function sanitizeSummary(body, nowIso) {
  if (!body || typeof body !== 'object') fail(400, 'validation_failed');
  const finance = body.finance && typeof body.finance === 'object' ? body.finance : null;
  return {
    subscriber_name: text(body.subscriber_name),
    package_name: text(body.package_name),
    speed_label: text(body.speed_label, 40),
    price: amount(body.price),
    start_date: isoOrNull(body.start_date),
    end_date: isoOrNull(body.end_date),
    disabled: body.disabled === true,
    connection: CONNECTIONS.has(body.connection) ? body.connection : 'unknown',
    last_synced_at: isoOrNull(body.last_synced_at) || nowIso,
    finance: finance
      ? {
          balance_due: amount(finance.balance_due),
          total_charges: amount(finance.total_charges),
          total_paid: amount(finance.total_paid),
          entries: listOf(finance.entries)
            .slice(0, MAX_LEDGER_ENTRIES)
            .map(sanitizeLedgerEntry)
            .filter(Boolean),
        }
      : null,
    updated_at: nowIso,
  };
}

function createSubscriberPortal({
  db,
  pepper,
  now = Date.now,
  randomBytes = crypto.randomBytes,
  isAgentEligible = async () => true,
  // يتطلب مفتاح خدمة mushtarak-net: { setPassword(phone, password) → bool,
  // sendPush(tokens, {title, body, data}) → {invalidTokens} }. بدونه: لا استعادة ولا إشعار فوري.
  accountAdmin = null,
  // إشعار الوكيل الفوري (agent_notifications.notify): لا يرمي أبداً.
  notifyAgent = async () => {},
}) {
  if (typeof pepper !== 'string' || pepper.length < 32) {
    throw new Error('SUBSCRIBER_PORTAL_PEPPER must be at least 32 characters.');
  }
  let sequence = 0;

  const iso = () => new Date(now()).toISOString();
  const hash = (value) => crypto.createHash('sha256').update(`${pepper}:${value}`).digest('hex');
  const shortHash = (value) => hash(value).slice(0, 24);
  // مرتّبة زمنياً: الوقت + عدّاد + عشوائي، فالترتيب بالمعرّف ترتيب بالإنشاء.
  const newId = () => {
    sequence = (sequence + 1) % 1679616;
    return `${now().toString(36).padStart(9, '0')}${sequence.toString(36).padStart(4, '0')}${randomBytes(6).toString('hex')}`;
  };
  const newCode = () => {
    let code = '';
    while (code.length < CODE_LENGTH) {
      for (const byte of randomBytes(CODE_LENGTH * 2)) {
        // رفض القيم خارج المضاعف الكامل حتى يبقى التوزيع منتظماً.
        if (byte < CODE_ALPHABET.length * 8 && code.length < CODE_LENGTH) {
          code += CODE_ALPHABET[byte % CODE_ALPHABET.length];
        }
      }
    }
    return code;
  };
  const maskPhone = (phone) => `${'•'.repeat(Math.max(phone.length - 2, 4))}${phone.slice(-2)}`;
  const linkIdFor = (agentUid, subscriberId) => shortHash(`link/${agentUid}/${subscriberId}`);
  const packageIdFor = (name) => shortHash(`package/${name}`).slice(0, 16);

  const paths = {
    agentInvitations: (agentUid) => `${PORTAL}/agents/${agentUid}/invitations`,
    invitation: (agentUid, id) => `${PORTAL}/agents/${agentUid}/invitations/${id}`,
    invitationIndex: (codeHash) => `${PORTAL}/invitationIndex/${codeHash}`,
    record: (agentUid, subscriberId) => `${PORTAL}/recordIndex/${agentUid}/${subscriberId}`,
    agentRecords: (agentUid) => `${PORTAL}/recordIndex/${agentUid}`,
    links: (accountId) => `${PORTAL}/links/${accountId}`,
    link: (accountId, linkId) => `${PORTAL}/links/${accountId}/${linkId}`,
    summary: (agentUid, subscriberId) => `${PORTAL}/summaries/${agentUid}/${subscriberId}`,
    settings: (agentUid) => `${PORTAL}/agents/${agentUid}/settings`,
    renewal: (agentUid, id) => `${PORTAL}/agents/${agentUid}/renewalRequests/${id}`,
    agentRenewals: (agentUid) => `${PORTAL}/agents/${agentUid}/renewalRequests`,
    openRenewal: (agentUid, subscriberId) => `${PORTAL}/agents/${agentUid}/openRenewals/${subscriberId}`,
    renewalCounter: (agentUid) => `${PORTAL}/agents/${agentUid}/renewalCounter`,
    renewalKey: (accountId, keyHash) => `${PORTAL}/renewalKeys/${accountId}/${keyHash}`,
    accountRenewals: (accountId) => `${PORTAL}/renewalsByAccount/${accountId}`,
    notifications: (accountId) => `${PORTAL}/notifications/${accountId}`,
    notification: (accountId, id) => `${PORTAL}/notifications/${accountId}/${id}`,
    devices: (accountId) => `${PORTAL}/devices/${accountId}`,
    device: (accountId, key) => `${PORTAL}/devices/${accountId}/${key}`,
    noticeSent: (accountId, key) => `${PORTAL}/expiryNotices/${accountId}/${key}`,
    allRecords: () => `${PORTAL}/recordIndex`,
    ticket: (agentUid, id) => `${PORTAL}/agents/${agentUid}/tickets/${id}`,
    agentTickets: (agentUid) => `${PORTAL}/agents/${agentUid}/tickets`,
    ticketCounter: (agentUid) => `${PORTAL}/agents/${agentUid}/ticketCounter`,
    accountTickets: (accountId) => `${PORTAL}/ticketsByAccount/${accountId}`,
    catalog: (agentUid) => `${PORTAL}/agents/${agentUid}/packages`,
    announcements: (agentUid) => `${PORTAL}/agents/${agentUid}/announcements`,
  };

  async function findRecord(agentUid, subscriberId) {
    const subscribers = listOf(await db.get(`agents/${agentUid}/subscribers`));
    return subscribers.find((s) => s && s.subscriberId === subscriberId) || null;
  }

  async function officeOf(agentUid) {
    const [settings, portalSettings] = await Promise.all([
      db.get(`agents/${agentUid}/settings`),
      db.get(paths.settings(agentUid)),
    ]);
    return {
      id: shortHash(`agent/${agentUid}`).slice(0, 16),
      office_name: text(settings?.officeName) || 'مكتب الوكيل',
      phone: text(settings?.officePhone, 30),
      address: text(settings?.officeAddress),
      // حساب الماستر الذي يكتبه الوكيل في «إعدادات المكتب» ليدفع عليه مشتركوه.
      master_account: text(settings?.masterAccount, 60),
      // محتوى باركود الماستر (نصّ يقرؤه وكيل نت من صورة الوكيل)، يرسمه مشترك نت.
      master_qr: text(settings?.masterQr, 1000),
      show_debt: portalSettings?.showDebt === true,
      allow_package_change: portalSettings?.allowPackageChange === true,
      lastSasSync: isoOrNull(settings?.lastSasSync),
    };
  }

  // --- الدعوات ---

  async function createInvitation(agentUid, subscriberIdInput) {
    const subscriberId = requireId(subscriberIdInput);
    const record = await findRecord(agentUid, subscriberId);
    if (!record) fail(404, 'subscription_not_found');
    const phone = normalizePhone(record.phone);
    if (phone.length < 10) fail(422, 'phone_missing');
    if (await db.get(paths.record(agentUid, subscriberId))) fail(409, 'record_already_linked');

    const patch = {};
    for (const [id, invitation] of entriesOf(await db.get(paths.agentInvitations(agentUid)))) {
      if (invitation.subscriberId === subscriberId && invitation.status === 'pending') {
        patch[`agents/${agentUid}/invitations/${id}/status`] = 'cancelled';
      }
    }
    const id = newId();
    const code = newCode();
    const token = randomBytes(18).toString('base64url');
    const createdAt = now();
    const invitation = {
      subscriberId,
      phoneHash: hash(`phone/${phone}`),
      codeHash: hash(`code/${code}`),
      tokenHash: hash(`token/${token}`),
      status: 'pending',
      createdAt: new Date(createdAt).toISOString(),
      expiresAt: new Date(createdAt + INVITATION_TTL_MS).toISOString(),
    };
    patch[`agents/${agentUid}/invitations/${id}`] = invitation;
    patch[`invitationIndex/${invitation.codeHash}`] = { agentUid, id };
    patch[`invitationIndex/${invitation.tokenHash}`] = { agentUid, id };
    await db.update(PORTAL, patch);
    return {
      id,
      subscriber_id: subscriberId,
      subscriber_name: text(record.name),
      code,
      link_token: token,
      masked_phone: maskPhone(phone),
      status: 'pending',
      expires_at: invitation.expiresAt,
    };
  }

  function invitationView(id, invitation) {
    const expired = invitation.status === 'pending' && Date.parse(invitation.expiresAt) <= now();
    return {
      id,
      subscriber_id: invitation.subscriberId,
      status: expired ? 'expired' : invitation.status,
      created_at: invitation.createdAt,
      expires_at: invitation.expiresAt,
      redeemed_at: invitation.redeemedAt || null,
    };
  }

  async function listInvitations(agentUid) {
    return entriesOf(await db.get(paths.agentInvitations(agentUid)))
      .map(([id, invitation]) => invitationView(id, invitation))
      .sort((a, b) => (a.id < b.id ? 1 : -1));
  }

  async function cancelInvitation(agentUid, idInput) {
    const id = requireId(idInput);
    let state = null;
    const result = await db.transaction(paths.invitation(agentUid, id), (current) => {
      state = current ? current.status : null;
      // null في أول استدعاء يعني «لا نسخة محلية» لا «غير موجود»: كتابة فارغة
      // يعيدها Firebase بالقيمة الحقيقية. undefined تُلغي المعاملة نهائياً.
      if (!current) return null;
      if (current.status !== 'pending') return undefined;
      return { ...current, status: 'cancelled' };
    });
    if (!state) fail(404, 'not_found');
    if (!result.committed) fail(409, 'invalid_state');
    return invitationView(id, result.value);
  }

  function checkInvitationUsable(invitation, accountId = null) {
    if (invitation.status === 'cancelled') fail(410, 'invitation_cancelled');
    if (invitation.status === 'redeemed') {
      if (accountId && invitation.redeemedBy === accountId) return;
      fail(409, 'invitation_used');
    }
    if (invitation.status !== 'pending') fail(404, 'invalid_code');
    if (Date.parse(invitation.expiresAt) <= now()) fail(410, 'invitation_expired');
  }

  async function resolveInvitation(input) {
    const raw = String(input || '').trim();
    if (!raw || raw.length > 64) fail(404, 'invalid_code');
    const candidates = [hash(`code/${normalizeCode(raw)}`), hash(`token/${raw}`)];
    for (const codeHash of candidates) {
      const pointer = await db.get(paths.invitationIndex(codeHash));
      if (!pointer) continue;
      const invitation = await db.get(paths.invitation(pointer.agentUid, pointer.id));
      if (invitation) return { agentUid: pointer.agentUid, id: pointer.id, invitation };
    }
    return fail(404, 'invalid_code');
  }

  async function validateInvitation(code) {
    const { agentUid, invitation } = await resolveInvitation(code);
    checkInvitationUsable(invitation);
    const record = await findRecord(agentUid, invitation.subscriberId);
    if (!record) fail(404, 'invalid_code');
    const office = await officeOf(agentUid);
    return {
      code: normalizeCode(code).length === CODE_LENGTH ? normalizeCode(code) : '',
      office_name: office.office_name,
      masked_phone: maskPhone(normalizePhone(record.phone)),
      expires_at: invitation.expiresAt,
    };
  }

  // يربط حساباً قائماً بالسجل الذي تحدده الدعوة؛ المعرّفات لا تأتي من العميل أبداً.
  async function linkExisting(identity, code) {
    const { agentUid, id, invitation } = await resolveInvitation(code);
    checkInvitationUsable(invitation, identity.accountId);
    const phone = normalizePhone(identity.phone);
    if (phone && hash(`phone/${phone}`) !== invitation.phoneHash) fail(403, 'phone_mismatch');
    const { subscriberId } = invitation;
    const linkedAt = iso();

    let claimedNow = false;
    const claim = await db.transaction(paths.record(agentUid, subscriberId), (current) => {
      if (current && current.accountId !== identity.accountId) return undefined;
      claimedNow = !current;
      return current || { accountId: identity.accountId, linkedAt };
    });
    if (!claim.committed) fail(409, 'record_already_linked');

    let redeemState = null;
    const redeem = await db.transaction(paths.invitation(agentUid, id), (current) => {
      redeemState = current ? current.status : null;
      if (!current) return null; // انظر cancelInvitation: ليست «غير موجودة».
      if (current.status === 'redeemed' && current.redeemedBy === identity.accountId) {
        return current;
      }
      if (current.status !== 'pending' || Date.parse(current.expiresAt) <= now()) {
        return undefined;
      }
      return { ...current, status: 'redeemed', redeemedAt: linkedAt, redeemedBy: identity.accountId };
    });
    if (!redeem.committed || !redeem.value) {
      if (claimedNow) await db.set(paths.record(agentUid, subscriberId), null);
      if (redeemState === 'redeemed') fail(409, 'invitation_used');
      if (redeemState === 'cancelled') fail(410, 'invitation_cancelled');
      fail(410, 'invitation_expired');
    }

    const linkId = linkIdFor(agentUid, subscriberId);
    await db.set(paths.link(identity.accountId, linkId), {
      agentUid,
      subscriberId,
      linkedAt: claim.value.linkedAt,
    });
    return { subscription_id: linkId };
  }

  // --- الاشتراك والمالية ---

  async function linksOf(accountId) {
    return entriesOf(await db.get(paths.links(accountId)));
  }

  async function getLink(accountId, subscriptionId) {
    const links = await linksOf(accountId);
    if (links.length === 0) fail(404, 'subscription_not_found');
    if (!subscriptionId) return { linkId: links[0][0], ...links[0][1] };
    const found = links.find(([linkId]) => linkId === subscriptionId);
    if (!found) fail(404, 'subscription_not_found');
    return { linkId: found[0], ...found[1] };
  }

  async function loadSubscription(link) {
    const [summary, office, subscribers] = await Promise.all([
      db.get(paths.summary(link.agentUid, link.subscriberId)),
      officeOf(link.agentUid),
      db.get(`agents/${link.agentUid}/subscribers`).then(listOf),
    ]);
    const record = subscribers.find((s) => s && s.subscriberId === link.subscriberId) || null;
    // حذفه الوكيل: ينتهي الربط ولا تبقى بيانات قديمة ظاهرة. قائمة فارغة كلياً لا
    // تُعامل كحذف، فقد تكون حفظاً ناقصاً لا قراراً من الوكيل.
    if (!record && subscribers.length > 0) {
      await detach(link.agentUid, link.subscriberId);
      return null;
    }
    const { lastSasSync, ...agent } = office;
    let fields;
    if (summary) {
      fields = {
        subscriber_name: summary.subscriber_name,
        package_name: summary.package_name,
        speed_label: summary.speed_label || null,
        price: summary.price,
        start_date: summary.start_date,
        end_date: summary.end_date,
        disabled: summary.disabled === true,
        connection: summary.connection || 'unknown',
        last_synced_at: summary.last_synced_at,
      };
    } else {
      // قبل أول ملخص من تطبيق الوكيل: الحقول الأساسية من السجل فقط، بلا مالية.
      if (!record) return null;
      fields = {
        subscriber_name: text(record.name),
        package_name: text(record.type),
        speed_label: null,
        price: amount(record.price),
        start_date: isoOrNull(record.startDate),
        end_date: isoOrNull(record.endDate),
        disabled: record.disabled === true,
        connection: 'unknown',
        last_synced_at: lastSasSync || link.linkedAt,
      };
    }
    // التطبيق لا يقبل تاريخاً فارغاً؛ السجل بلا تواريخ يظهر بتاريخ الربط.
    fields.start_date = fields.start_date || link.linkedAt;
    fields.end_date = fields.end_date || fields.start_date;
    fields.last_synced_at = fields.last_synced_at || link.linkedAt;
    return {
      subscription: {
        id: link.linkId,
        agent,
        line_label: '',
        package_id: packageIdFor(fields.package_name),
        note: '',
        ...fields,
      },
      summary,
      showDebt: agent.show_debt,
    };
  }

  async function subscriptionFor(accountId, subscriptionId) {
    const link = await getLink(accountId, subscriptionId);
    const loaded = await loadSubscription(link);
    if (!loaded) fail(404, 'subscription_not_found');
    return { link, ...loaded };
  }

  // للترتيب: صاحب الشبكة والاسم الأول فقط (لا رقم ولا اسم مستخدم).
  async function predictionMember(accountId, subscriptionId) {
    const { link, subscription } = await subscriptionFor(accountId, subscriptionId);
    return { accountId, agentUid: link.agentUid, name: displayFirstName(subscription.subscriber_name) };
  }

  async function me(identity) {
    const subscriptions = [];
    let firstLinkedAt = iso();
    for (const [linkId, link] of await linksOf(identity.accountId)) {
      if (link.linkedAt && link.linkedAt < firstLinkedAt) firstLinkedAt = link.linkedAt;
      const loaded = await loadSubscription({ linkId, ...link });
      if (loaded) subscriptions.push(loaded.subscription);
    }
    return {
      account: { id: identity.accountId, name: '', phone: identity.phone || '', created_at: firstLinkedAt },
      subscriptions,
    };
  }

  function sortedEntries(summary) {
    return [...(summary?.finance?.entries || [])].sort((a, b) =>
      a.date === b.date ? (a.id < b.id ? 1 : -1) : a.date < b.date ? 1 : -1,
    );
  }

  function financeOf({ summary, showDebt }) {
    if (!showDebt || !summary?.finance) {
      return {
        visible: false,
        balance_due: 0,
        total_charges: 0,
        total_paid: 0,
        last_payment: null,
        updated_at: summary?.updated_at || iso(),
      };
    }
    return {
      visible: true,
      balance_due: summary.finance.balance_due,
      total_charges: summary.finance.total_charges,
      total_paid: summary.finance.total_paid,
      last_payment: sortedEntries(summary).find((e) => e.type === 'payment') || null,
      updated_at: summary.updated_at,
    };
  }

  async function financeSummary(accountId, subscriptionId) {
    return financeOf(await subscriptionFor(accountId, subscriptionId));
  }

  async function transactions(accountId, { subscriptionId, limit, cursor, type }) {
    const loaded = await subscriptionFor(accountId, subscriptionId);
    if (!financeOf(loaded).visible) return { items: [], next_cursor: null };
    let items = sortedEntries(loaded.summary);
    if (type) items = items.filter((e) => e.type === type);
    const size = Math.min(Math.max(Number(limit) || 20, 1), 50);
    const start = Math.max(Number(cursor) || 0, 0);
    const page = items.slice(start, start + size);
    return { items: page, next_cursor: start + size < items.length ? String(start + size) : null };
  }

  // باقات الوكيل كما ينشرها تطبيقه (الاسم والسعر فقط).
  async function catalogOf(agentUid) {
    return listOf(await db.get(paths.catalog(agentUid))).filter((p) => p && p.name);
  }

  async function putCatalog(agentUid, body) {
    if (!body || !Array.isArray(body.packages)) fail(400, 'validation_failed');
    const seen = new Set();
    const items = [];
    for (const p of body.packages.slice(0, MAX_CATALOG_PACKAGES * 2)) {
      const name = text(p?.name, 60);
      const key = name.toLowerCase();
      if (!name || seen.has(key)) continue;
      seen.add(key);
      items.push({ name, price: amount(p?.price) });
      if (items.length >= MAX_CATALOG_PACKAGES) break;
    }
    await db.set(paths.catalog(agentUid), items);
    return { count: items.length };
  }

  // الباقة الحالية دائماً، ثم باقات الوكيل الأخرى؛ تُطلب فقط إن سمح الوكيل بالتغيير.
  async function packageOptions(link, subscription) {
    const current = {
      id: subscription.package_id,
      name: subscription.package_name,
      speed_label: subscription.speed_label,
      duration_days: 30,
      price: subscription.price,
      description: '',
      is_current: true,
      requestable: true,
    };
    const allowChange = subscription.agent.allow_package_change === true;
    const others = (await catalogOf(link.agentUid))
      .filter((p) => packageIdFor(p.name) !== current.id)
      .map((p) => ({
        id: packageIdFor(p.name),
        name: p.name,
        speed_label: '',
        duration_days: 30,
        price: p.price,
        description: '',
        is_current: false,
        requestable: allowChange,
      }));
    return [current, ...others];
  }

  async function packages(accountId, subscriptionId) {
    const { link, subscription } = await subscriptionFor(accountId, subscriptionId);
    return packageOptions(link, subscription);
  }

  // --- الإشعارات ---

  async function notify(accountId, { kind, title, body, important = false, subscriptionId = '', target = null }) {
    const id = newId();
    await db.set(paths.notification(accountId, id), {
      kind,
      title,
      body,
      created_at: iso(),
      read: false,
      important,
      subscription_id: subscriptionId,
      target,
    });
    await pushToDevices(accountId, {
      title,
      body,
      data: {
        kind,
        notification_id: id,
        subscription_id: subscriptionId,
        target_kind: target?.kind || '',
        target_id: target?.id || '',
      },
    });
  }

  // الإشعار الفوري لا يُفشل العملية أبداً: الإشعار محفوظ في التطبيق على أي حال.
  async function pushToDevices(accountId, message) {
    if (!accountAdmin?.sendPush) return;
    try {
      const devices = entriesOf(await db.get(paths.devices(accountId)));
      if (devices.length === 0) return;
      const { invalidTokens = [] } = await accountAdmin.sendPush(
        devices.map(([, d]) => d.token),
        message,
      );
      const dead = new Set(invalidTokens);
      const patch = {};
      for (const [key, d] of devices) if (dead.has(d.token)) patch[key] = null;
      if (Object.keys(patch).length) await db.update(paths.devices(accountId), patch);
    } catch (error) {
      console.error('subscriber push failed:', error?.message || error);
    }
  }

  async function registerDevice(accountId, { token, platform }) {
    const value = typeof token === 'string' ? token.trim() : '';
    if (value.length < 20 || value.length > 4096) fail(400, 'validation_failed');
    const existing = entriesOf(await db.get(paths.devices(accountId)));
    const patch = {
      [shortHash(`device/${value}`)]: {
        token: value,
        platform: text(platform, 20) || 'android',
        updatedAt: iso(),
      },
    };
    // خمسة أجهزة كحد أقصى لكل حساب: الأقدم يُحذف.
    const others = existing
      .filter(([key]) => key !== shortHash(`device/${value}`))
      .sort((a, b) => (a[1].updatedAt < b[1].updatedAt ? 1 : -1));
    for (const [key] of others.slice(4)) patch[key] = null;
    await db.update(paths.devices(accountId), patch);
    return null;
  }

  const preview = (value, max = 80) => {
    const t = String(value || '').replace(/s+/g, ' ').trim();
    return t.length > max ? `${t.slice(0, max - 1)}…` : t;
  };

  // --- استعادة كلمة المرور بدعوة من الوكيل ---

  async function resetPasswordWithInvitation({ code, phone, newPassword }) {
    if (!accountAdmin?.setPassword) fail(503, 'reset_unavailable');
    const { invitation } = await resolveInvitation(code);
    checkInvitationUsable(invitation);
    const normalized = normalizePhone(phone);
    if (!normalized || hash(`phone/${normalized}`) !== invitation.phoneHash) {
      fail(403, 'phone_mismatch');
    }
    const password = typeof newPassword === 'string' ? newPassword : '';
    if (password.length < 6 || password.length > 128) fail(400, 'validation_failed');
    if (!(await accountAdmin.setPassword(normalized, password))) fail(404, 'account_not_found');
    return null;
  }

  // --- تذكير انتهاء الاشتراك للمشتركين المربوطين ---
  // مرة قبل الانتهاء بثلاثة أيام، ومرة في اليوم الأخير، ومرة عند الانتهاء، لكل فترة اشتراك. الوكيل المنتهي
  // لا تُرسل تذكيرات مشتركيه حتى يجدد (قرار المالك 2026-11-14).
  async function runExpiryNotices() {
    let sent = 0;
    const DAY = 24 * 60 * 60 * 1000;
    for (const [agentUid, records] of entriesOf(await db.get(paths.allRecords()))) {
      if (!(await isAgentEligible(agentUid))) continue;
      for (const [subscriberId, record] of entriesOf(records)) {
        try {
          const linkId = linkIdFor(agentUid, subscriberId);
          const loaded = await loadSubscription({ linkId, agentUid, subscriberId, linkedAt: record.linkedAt });
          if (!loaded || loaded.subscription.disabled) continue;
          const { subscription } = loaded;
          const end = Date.parse(subscription.end_date);
          if (Number.isNaN(end)) continue;
          const left = end - now();
          let kind = null;
          let stage = null;
          if (left > 0 && left <= DAY) [kind, stage] = ['expirySoon', 'lastDay'];
          else if (left > 0 && left <= 3 * DAY) [kind, stage] = ['expirySoon', 'expirySoon'];
          else if (left <= 0 && left > -DAY) [kind, stage] = ['expired', 'expired'];
          if (!kind) continue;
          const key = shortHash(`notice/${linkId}/${subscription.end_date}/${stage}`);
          const claim = await db.transaction(paths.noticeSent(record.accountId, key), (current) =>
            current ? undefined : iso(),
          );
          if (!claim.committed) continue;
          await notify(record.accountId, stage === 'lastDay'
            ? {
                kind,
                title: 'اشتراكك ينتهي خلال يوم',
                body: `ينتهي اشتراك ${subscription.package_name} خلال أقل من يوم. اطلب التجديد من التطبيق.`,
                important: true,
                subscriptionId: linkId,
                target: { kind: 'subscription', id: linkId },
              }
            : kind === 'expirySoon'
            ? {
                kind,
                title: 'اشتراكك ينتهي قريباً',
                body: `ينتهي اشتراك ${subscription.package_name} في ${subscription.end_date.slice(0, 10)}. اطلب التجديد من التطبيق.`,
                important: true,
                subscriptionId: linkId,
                target: { kind: 'subscription', id: linkId },
              }
            : {
                kind,
                title: 'انتهى اشتراكك',
                body: 'اطلب التجديد من التطبيق أو تواصل مع وكيلك.',
                important: true,
                subscriptionId: linkId,
                target: { kind: 'subscription', id: linkId },
              });
          sent += 1;
        } catch (error) {
          console.error('expiry notice failed:', error?.message || error);
        }
      }
    }
    return sent;
  }

  async function notifications(accountId, limit = 50) {
    return entriesOf(await db.get(paths.notifications(accountId)))
      .sort((a, b) => (a[0] < b[0] ? 1 : -1))
      .slice(0, limit)
      .map(([id, n]) => ({ id, ...n }));
  }

  async function unreadCount(accountId) {
    return { count: entriesOf(await db.get(paths.notifications(accountId))).filter(([, n]) => !n.read).length };
  }

  async function markRead(accountId, idInput) {
    const id = requireId(idInput);
    if (!(await db.get(paths.notification(accountId, id)))) fail(404, 'not_found');
    await db.set(`${paths.notification(accountId, id)}/read`, true);
    return null;
  }

  async function markAllRead(accountId) {
    const patch = {};
    for (const [id, n] of entriesOf(await db.get(paths.notifications(accountId)))) {
      if (!n.read) patch[`${id}/read`] = true;
    }
    if (Object.keys(patch).length) await db.update(paths.notifications(accountId), patch);
    return null;
  }

  // --- التجديد ---

  function renewalView(id, r) {
    return {
      id,
      number: r.number,
      subscription_id: r.linkId,
      package_id: r.packageId,
      package_name: r.packageName,
      quoted_price: r.quotedPrice,
      status: r.status,
      created_at: r.createdAt,
      updated_at: r.updatedAt,
      history: listOf(r.history),
      reject_reason: r.rejectReason || '',
      new_end_date: r.newEndDate || null,
    };
  }

  function agentRenewalView(id, r) {
    return {
      ...renewalView(id, r),
      subscriber_id: r.subscriberId,
      subscriber_name: r.subscriberName,
      // تطبيق الوكيل يعتبر التجديد منفّذاً حين يتقدّم تاريخ الانتهاء عن هذا.
      previous_end_date: r.previousEndDate || null,
      current_package_name: r.currentPackageName || r.packageName,
      package_change: r.packageChange === true,
    };
  }

  async function renewalByKey(accountId, keyHash) {
    const pointer = await db.get(paths.renewalKey(accountId, keyHash));
    if (!pointer) return null;
    const request = await db.get(paths.renewal(pointer.agentUid, pointer.id));
    return request ? renewalView(pointer.id, request) : null;
  }

  async function createRenewal(identity, { subscriptionId, packageId, idempotencyKey }) {
    const { accountId } = identity;
    if (!IDEMPOTENCY_PATTERN.test(String(idempotencyKey || ''))) fail(400, 'validation_failed');
    const keyHash = hash(`renewal-key/${idempotencyKey}`).slice(0, 32);
    const existing = await renewalByKey(accountId, keyHash);
    if (existing) return existing;

    const { link, subscription } = await subscriptionFor(accountId, requireId(subscriptionId));
    // الاسم والسعر من بيانات الوكيل، وأي سعر يرسله التطبيق يُتجاهل.
    const chosen = (await packageOptions(link, subscription)).find(
      (p) => p.id === String(packageId || '') && p.requestable,
    );
    if (!chosen) fail(400, 'validation_failed');
    const packageChange = !chosen.is_current;
    if (!(await isAgentEligible(link.agentUid))) fail(409, 'agent_unavailable');

    const id = newId();
    const lock = await db.transaction(paths.openRenewal(link.agentUid, link.subscriberId), (current) =>
      current ? undefined : id,
    );
    if (!lock.committed) {
      const raced = await renewalByKey(accountId, keyHash);
      if (raced) return raced;
      fail(409, 'renewal_in_progress');
    }
    const counter = await db.transaction(paths.renewalCounter(link.agentUid), (n) => (Number(n) || 0) + 1);
    const at = iso();
    const request = {
      number: `R-${1000 + counter.value}`,
      accountId,
      linkId: link.linkId,
      subscriberId: link.subscriberId,
      subscriberName: subscription.subscriber_name,
      packageId: chosen.id,
      packageName: chosen.name,
      quotedPrice: chosen.price,
      currentPackageName: subscription.package_name,
      packageChange,
      previousEndDate: subscription.end_date,
      status: 'pending',
      createdAt: at,
      updatedAt: at,
      history: [{ status: 'pending', at, note: '' }],
      rejectReason: '',
      newEndDate: null,
    };
    await db.update(PORTAL, {
      [`agents/${link.agentUid}/renewalRequests/${id}`]: request,
      [`renewalKeys/${accountId}/${keyHash}`]: { agentUid: link.agentUid, id },
      [`renewalsByAccount/${accountId}/${id}`]: { agentUid: link.agentUid },
    });
    await notify(accountId, {
      kind: 'renewalReceived',
      title: 'وصل طلب التجديد',
      body: `طلبك ${request.number} لباقة ${request.packageName} وصل إلى ${subscription.agent.office_name}.`,
      subscriptionId: link.linkId,
      target: { kind: 'renewal', id },
    });
    await notifyAgent(link.agentUid, {
      title: packageChange ? 'طلب تغيير باقة' : 'طلب تجديد جديد',
      body: packageChange
        ? `${request.subscriberName}: من ${request.currentPackageName} إلى ${request.packageName} (${request.number}).`
        : `${request.subscriberName} طلب تجديد ${request.packageName} (${request.number}).`,
      data: { kind: 'renewal', id },
    });
    return renewalView(id, request);
  }

  async function accountRenewal(accountId, idInput) {
    const id = requireId(idInput);
    const pointer = await db.get(`${paths.accountRenewals(accountId)}/${id}`);
    if (!pointer) fail(404, 'not_found');
    const request = await db.get(paths.renewal(pointer.agentUid, id));
    if (!request || request.accountId !== accountId) fail(404, 'not_found');
    return { id, agentUid: pointer.agentUid, request };
  }

  async function listRenewals(accountId, subscriptionId) {
    const items = [];
    for (const [id, pointer] of entriesOf(await db.get(paths.accountRenewals(accountId)))) {
      const request = await db.get(paths.renewal(pointer.agentUid, id));
      if (request && (!subscriptionId || request.linkId === subscriptionId)) {
        items.push(renewalView(id, request));
      }
    }
    return items.sort((a, b) => (a.id < b.id ? 1 : -1));
  }

  async function getRenewal(accountId, id) {
    const found = await accountRenewal(accountId, id);
    return renewalView(found.id, found.request);
  }

  async function openRenewalFor(accountId, link) {
    const id = await db.get(paths.openRenewal(link.agentUid, link.subscriberId));
    if (!id) return null;
    const request = await db.get(paths.renewal(link.agentUid, id));
    return request && request.accountId === accountId ? renewalView(id, request) : null;
  }

  // انتقال حالة ذري. allowed: الحالات التي يُسمح بالانتقال منها.
  async function transition(agentUid, id, allowed, status, extra = {}, note = '') {
    let previous = null;
    const result = await db.transaction(paths.renewal(agentUid, id), (current) => {
      previous = current ? current.status : null;
      if (!current) return null; // انظر cancelInvitation: ليست «غير موجودة».
      if (!allowed.includes(current.status)) return undefined;
      const at = iso();
      return {
        ...current,
        ...extra,
        status,
        updatedAt: at,
        history: [...listOf(current.history), { status, at, note }],
      };
    });
    if (!previous) fail(404, 'not_found');
    if (!result.committed) fail(409, 'invalid_state');
    const request = result.value;
    if (!OPEN_RENEWAL.has(status)) {
      await db.transaction(paths.openRenewal(agentUid, request.subscriberId), (current) =>
        current === null || current === id ? null : undefined,
      );
    }
    return request;
  }

  async function cancelRenewal(accountId, idInput) {
    const { id, agentUid } = await accountRenewal(accountId, idInput);
    const request = await transition(agentUid, id, ['pending'], 'cancelled');
    return renewalView(id, request);
  }

  async function listAgentRenewals(agentUid, status) {
    return entriesOf(await db.get(paths.agentRenewals(agentUid)))
      .filter(([, r]) => !status || r.status === status)
      .map(([id, r]) => agentRenewalView(id, r))
      .sort((a, b) => (a.id < b.id ? 1 : -1));
  }

  async function decideRenewal(agentUid, idInput, { decision, reason }) {
    const id = requireId(idInput);
    if (decision === 'approve') {
      const request = await transition(agentUid, id, ['pending'], 'approved');
      await notify(request.accountId, {
        kind: 'renewalApproved',
        title: 'وافق الوكيل على طلبك',
        body: `طلب ${request.number} مقبول، وسيُفعَّل اشتراكك قريباً.`,
        subscriptionId: request.linkId,
        target: { kind: 'renewal', id },
      });
      return agentRenewalView(id, request);
    }
    if (decision === 'reject') {
      const why = text(reason, 200);
      if (!why) fail(400, 'validation_failed');
      const request = await transition(agentUid, id, ['pending', 'approved'], 'rejected', { rejectReason: why }, why);
      await notify(request.accountId, {
        kind: 'renewalRejected',
        title: 'رُفض طلب التجديد',
        body: why,
        important: true,
        subscriptionId: request.linkId,
        target: { kind: 'renewal', id },
      });
      return agentRenewalView(id, request);
    }
    return fail(400, 'validation_failed');
  }

  // يُستدعى من تطبيق الوكيل بعد التفعيل الفعلي فقط؛ لا يوجد «مكتمل» بلا تفعيل.
  async function renewalResult(agentUid, idInput, { result, newEndDate, note }) {
    const id = requireId(idInput);
    if (result === 'completed') {
      const end = isoOrNull(newEndDate);
      if (!end) fail(400, 'validation_failed');
      const request = await transition(agentUid, id, ['pending', 'approved', 'processing'], 'completed', { newEndDate: end }, text(note, 200));
      await notify(request.accountId, {
        kind: 'renewalCompleted',
        title: 'تم تجديد اشتراكك',
        body: `اشتراكك الجديد ساري حتى ${end.slice(0, 10)}.`,
        important: true,
        subscriptionId: request.linkId,
        target: { kind: 'renewal', id },
      });
      return agentRenewalView(id, request);
    }
    if (result === 'failed') {
      const request = await transition(agentUid, id, ['pending', 'approved', 'processing'], 'failed', {}, text(note, 200));
      await notify(request.accountId, {
        kind: 'system',
        title: 'تعذّر تنفيذ التجديد',
        body: `لم يكتمل طلب ${request.number}. تواصل مع وكيلك.`,
        important: true,
        subscriptionId: request.linkId,
        target: { kind: 'renewal', id },
      });
      return agentRenewalView(id, request);
    }
    return fail(400, 'validation_failed');
  }

  // --- الدعم الفني ---
  // التذكرة بين المشترك المربوط ووكيله فقط. حالاتها: open (بانتظار الوكيل)،
  // answered (ردّ الوكيل)، closed (أغلقها الوكيل؛ لا رسائل بعدها).

  const TICKET_CATEGORIES = new Set(['inquiry', 'connection', 'subscription', 'billing', 'help']);
  const MAX_OPEN_TICKETS = 5;
  const MAX_TICKET_MESSAGES = 100;

  function messageText(value) {
    const t = typeof value === 'string' ? value.trim().slice(0, 1000) : '';
    if (!t) fail(400, 'validation_failed');
    return t;
  }

  // بطاقة «فحص خدمتي» يرسلها تطبيق المشترك مع التذكرة، يعرضها NetAgent مرتبة.
  // نص فقط بأطوال محدودة؛ أي شيء آخر يُهمل ولا يمنع فتح التذكرة.
  const CARD_STATES = new Set(['ok', 'warning', 'failed', 'skipped', 'info']);
  function clip(value, max) {
    return typeof value === 'string' ? value.trim().slice(0, max) : '';
  }
  function netCheckCard(value) {
    if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
    const title = clip(value.title, 120);
    if (!title) return null;
    const rows = (Array.isArray(value.rows) ? value.rows : [])
      .filter((r) => r && typeof r === 'object' && !Array.isArray(r))
      .slice(0, 16)
      .map((r) => {
        const bar = typeof r.bar === 'number' && Number.isFinite(r.bar) ? Math.min(1, Math.max(0, r.bar)) : null;
        return {
          label: clip(r.label, 40),
          state: CARD_STATES.has(r.state) ? r.state : 'skipped',
          detail: clip(r.detail, 60),
          bar,
        };
      })
      .filter((r) => r.label);
    return { title, advice: clip(value.advice, 300), rows };
  }

  function ticketView(id, t) {
    return {
      id,
      number: t.number,
      subscription_id: t.linkId,
      category: t.category,
      status: t.status,
      created_at: t.createdAt,
      updated_at: t.updatedAt,
      messages: listOf(t.messages),
    };
  }

  function agentTicketView(id, t) {
    return {
      ...ticketView(id, t),
      subscriber_id: t.subscriberId,
      subscriber_name: t.subscriberName,
      // Firebase يحذف القيم الفارغة وقد يعيد القائمة ككائن.
      net_check: t.netCheck
        ? { ...t.netCheck, advice: t.netCheck.advice || '', rows: listOf(t.netCheck.rows).map((r) => ({ bar: null, ...r })) }
        : null,
    };
  }

  async function createTicket(accountId, { subscriptionId, category, description, netCheck }) {
    const { link, subscription } = await subscriptionFor(accountId, requireId(subscriptionId));
    if (!TICKET_CATEGORIES.has(category)) fail(400, 'validation_failed');
    const text0 = messageText(description);
    let open = 0;
    for (const [id, pointer] of entriesOf(await db.get(paths.accountTickets(accountId)))) {
      const t = await db.get(paths.ticket(pointer.agentUid, id));
      if (t && t.status !== 'closed') open += 1;
    }
    if (open >= MAX_OPEN_TICKETS) fail(409, 'too_many_tickets');
    const counter = await db.transaction(paths.ticketCounter(link.agentUid), (n) => (Number(n) || 0) + 1);
    const id = newId();
    const at = iso();
    const ticket = {
      number: `T-${100 + counter.value}`,
      accountId,
      linkId: link.linkId,
      subscriberId: link.subscriberId,
      subscriberName: subscription.subscriber_name,
      category,
      status: 'open',
      createdAt: at,
      updatedAt: at,
      messages: [{ from_subscriber: true, author: subscription.subscriber_name, text: text0, at }],
    };
    const card = netCheckCard(netCheck);
    if (card) ticket.netCheck = card;
    await db.update(PORTAL, {
      [`agents/${link.agentUid}/tickets/${id}`]: ticket,
      [`ticketsByAccount/${accountId}/${id}`]: { agentUid: link.agentUid },
    });
    await notifyAgent(link.agentUid, {
      title: 'تذكرة دعم جديدة',
      body: `${ticket.subscriberName}: ${preview(text0)}`,
      data: { kind: 'ticket', id },
    });
    return ticketView(id, ticket);
  }

  async function accountTicket(accountId, idInput) {
    const id = requireId(idInput);
    const pointer = await db.get(`${paths.accountTickets(accountId)}/${id}`);
    if (!pointer) fail(404, 'not_found');
    const ticket = await db.get(paths.ticket(pointer.agentUid, id));
    if (!ticket || ticket.accountId !== accountId) fail(404, 'not_found');
    return { id, agentUid: pointer.agentUid, ticket };
  }

  async function listTickets(accountId) {
    const items = [];
    for (const [id, pointer] of entriesOf(await db.get(paths.accountTickets(accountId)))) {
      const t = await db.get(paths.ticket(pointer.agentUid, id));
      if (t) items.push(ticketView(id, t));
    }
    return items.sort((a, b) => (a.id < b.id ? 1 : -1));
  }

  async function getTicket(accountId, id) {
    const found = await accountTicket(accountId, id);
    return ticketView(found.id, found.ticket);
  }

  // إضافة رسالة بمعاملة ذرية؛ allowed = الحالات المسموح الإضافة فيها.
  async function appendMessage(agentUid, id, message, status) {
    let previous = null;
    const result = await db.transaction(paths.ticket(agentUid, id), (current) => {
      previous = current ? current.status : null;
      if (!current) return null; // انظر cancelInvitation: ليست «غير موجودة».
      const messages = listOf(current.messages);
      if (current.status === 'closed' || messages.length >= MAX_TICKET_MESSAGES) return undefined;
      return { ...current, status, updatedAt: message.at, messages: [...messages, message] };
    });
    if (!previous) fail(404, 'not_found');
    if (!result.committed) fail(409, 'invalid_state');
    return result.value;
  }

  async function subscriberReply(accountId, idInput, textInput) {
    const { id, agentUid, ticket } = await accountTicket(accountId, idInput);
    const message = { from_subscriber: true, author: ticket.subscriberName, text: messageText(textInput), at: iso() };
    const updated = await appendMessage(agentUid, id, message, 'open');
    await notifyAgent(agentUid, {
      title: 'رد جديد من مشترك',
      body: `${ticket.subscriberName} (${ticket.number}): ${preview(message.text)}`,
      data: { kind: 'ticket', id },
    });
    return ticketView(id, updated);
  }

  async function listAgentTickets(agentUid, status) {
    return entriesOf(await db.get(paths.agentTickets(agentUid)))
      .filter(([, t]) => !status || t.status === status)
      .map(([id, t]) => agentTicketView(id, t))
      .sort((a, b) => (a.updated_at < b.updated_at ? 1 : -1));
  }

  async function agentReply(agentUid, idInput, textInput) {
    const id = requireId(idInput);
    const office = await officeOf(agentUid);
    const message = { from_subscriber: false, author: office.office_name, text: messageText(textInput), at: iso() };
    const ticket = await appendMessage(agentUid, id, message, 'answered');
    await notify(ticket.accountId, {
      kind: 'supportReply',
      title: `ردّ ${office.office_name} على تذكرتك`,
      body: message.text.slice(0, 120),
      subscriptionId: ticket.linkId,
      target: { kind: 'ticket', id },
    });
    return agentTicketView(id, ticket);
  }

  async function closeTicket(agentUid, idInput) {
    const id = requireId(idInput);
    let previous = null;
    const result = await db.transaction(paths.ticket(agentUid, id), (current) => {
      previous = current ? current.status : null;
      if (!current) return null;
      if (current.status === 'closed') return undefined;
      return { ...current, status: 'closed', updatedAt: iso() };
    });
    if (!previous) fail(404, 'not_found');
    if (!result.committed) fail(409, 'invalid_state');
    await notify(result.value.accountId, {
      kind: 'supportReply',
      title: `أُغلقت التذكرة ${result.value.number}`,
      body: 'إن بقيت المشكلة افتح تذكرة جديدة من التطبيق.',
      subscriptionId: result.value.linkId,
      target: { kind: 'ticket', id },
    });
    return agentTicketView(id, result.value);
  }

  // --- ملخصات وروابط الوكيل ---

  async function putSummary(agentUid, subscriberIdInput, body) {
    const subscriberId = requireId(subscriberIdInput);
    if (!(await db.get(paths.record(agentUid, subscriberId)))) fail(409, 'not_linked');
    const summary = sanitizeSummary(body, iso());
    await db.set(paths.summary(agentUid, subscriberId), summary);
    return { updated_at: summary.updated_at };
  }

  async function listAgentLinks(agentUid) {
    return entriesOf(await db.get(paths.agentRecords(agentUid))).map(([subscriberId, r]) => ({
      subscriber_id: subscriberId,
      linked_at: r.linkedAt,
    }));
  }

  // فك الربط من مكان واحد: بزر الوكيل، أو تلقائياً حين يحذف الوكيل المشترك.
  // يُغلق الطلب المفتوح ويحرر قفله، ويُشعر المشترك مرة واحدة. يُرجع false إن
  // لم يكن مربوطاً (أو سبقه طلب آخر لفك نفس الربط).
  // silent: بلا إشعار (حذف الحساب). onlyAccount: لا يُفك إلا ربط هذا الحساب.
  async function detach(agentUid, subscriberId, { silent = false, onlyAccount = null } = {}) {
    let removed = null;
    await db.transaction(paths.record(agentUid, subscriberId), (current) => {
      // آخر استدعاء يحمل القيمة الحقيقية (انظر cancelInvitation).
      if (current && onlyAccount && current.accountId !== onlyAccount) {
        removed = null;
        return current;
      }
      removed = current;
      return null;
    });
    if (!removed) return false;
    const openId = await db.get(paths.openRenewal(agentUid, subscriberId));
    if (openId) {
      try {
        await transition(agentUid, openId, ['pending', 'approved', 'processing'], 'cancelled', {}, 'انتهى ربط الاشتراك');
      } catch (_) {
        // الطلب أُغلق من قبل؛ القفل يُحرر أدناه على أي حال.
      }
    }
    const linkId = linkIdFor(agentUid, subscriberId);
    await db.update(PORTAL, {
      [`links/${removed.accountId}/${linkId}`]: null,
      [`summaries/${agentUid}/${subscriberId}`]: null,
      [`agents/${agentUid}/openRenewals/${subscriberId}`]: null,
    });
    if (silent) return true;
    await notify(removed.accountId, {
      kind: 'system',
      title: 'انتهى ربط اشتراكك',
      body: 'أنهى مكتبك ربط اشتراكك بالتطبيق. للاستفسار تواصل مع مكتبك، أو اطلب منه دعوة جديدة.',
      important: true,
    });
    return true;
  }

  // حذف حساب المشترك بطلبه (شرط Google Play). يبقى سجله وتاريخه عند الوكيل.
  async function deleteAccount(accountId) {
    if (!accountAdmin?.deleteUser) fail(503, 'delete_unavailable');
    for (const [, link] of entriesOf(await db.get(paths.links(accountId)))) {
      await detach(link.agentUid, link.subscriberId, { silent: true, onlyAccount: accountId });
    }
    const patch = {};
    for (const node of ['links', 'devices', 'notifications', 'renewalKeys', 'renewalsByAccount', 'ticketsByAccount', 'expiryNotices']) {
      patch[`${node}/${accountId}`] = null;
    }
    await db.update(PORTAL, patch);
    await accountAdmin.deleteUser(accountId);
    return null;
  }

  async function unlink(agentUid, subscriberIdInput) {
    const subscriberId = requireId(subscriberIdInput);
    if (!(await detach(agentUid, subscriberId))) fail(404, 'not_linked');
    return null;
  }

  async function getSettings(agentUid) {
    const settings = await db.get(paths.settings(agentUid));
    return {
      show_debt: settings?.showDebt === true,
      allow_package_change: settings?.allowPackageChange === true,
    };
  }

  // كل حقل اختياري (الإصدارات القديمة ترسل show_debt وحده)، لكن واحد على الأقل.
  async function putSettings(agentUid, body) {
    const patch = {};
    if (typeof body?.show_debt === 'boolean') patch.showDebt = body.show_debt;
    if (typeof body?.allow_package_change === 'boolean') patch.allowPackageChange = body.allow_package_change;
    if (Object.keys(patch).length === 0) fail(400, 'validation_failed');
    await db.update(paths.settings(agentUid), patch);
    return getSettings(agentUid);
  }

  // --- إعلان الوكيل لكل مشتركيه المربوطين ---

  async function announce(agentUid, body) {
    const message = typeof body?.text === 'string' ? body.text.trim() : '';
    if (!message || message.length > MAX_ANNOUNCEMENT_LENGTH) fail(400, 'validation_failed');
    const dayAgo = new Date(now() - 24 * 60 * 60 * 1000).toISOString();
    const recent = entriesOf(await db.get(paths.announcements(agentUid))).filter(([, a]) => a.at > dayAgo);
    if (recent.length >= MAX_ANNOUNCEMENTS_PER_DAY) fail(429, 'too_many_announcements');
    const office = await officeOf(agentUid);
    // حساب واحد قد يربط أكثر من اشتراك لدى نفس الوكيل: إشعار واحد له.
    const accounts = new Map();
    for (const [subscriberId, record] of entriesOf(await db.get(paths.agentRecords(agentUid)))) {
      if (record?.accountId && !accounts.has(record.accountId)) {
        accounts.set(record.accountId, linkIdFor(agentUid, subscriberId));
      }
    }
    const at = iso();
    await db.set(`${paths.announcements(agentUid)}/${newId()}`, { text: message, at, recipients: accounts.size });
    for (const [accountId, subscriptionId] of accounts) {
      await notify(accountId, {
        kind: 'agentMessage',
        title: office.office_name,
        body: message,
        important: true,
        subscriptionId,
      });
    }
    return { recipients: accounts.size };
  }

  async function listAnnouncements(agentUid) {
    return entriesOf(await db.get(paths.announcements(agentUid)))
      .sort((a, b) => (a[0] < b[0] ? 1 : -1))
      .slice(0, 20)
      .map(([id, a]) => ({ id, text: a.text, at: a.at, recipients: a.recipients || 0 }));
  }

  async function home(accountId, subscriptionId) {
    const loaded = await subscriptionFor(accountId, subscriptionId);
    return {
      subscription: loaded.subscription,
      finance: financeOf(loaded),
      notifications: await notifications(accountId, 5),
      open_renewal: await openRenewalFor(accountId, loaded.link),
    };
  }

  return {
    createInvitation,
    listInvitations,
    cancelInvitation,
    validateInvitation,
    linkExisting,
    me,
    home,
    predictionMember,
    // إشعارات ركن الترفيه: تفتح الركن عند اللمس. لا ترمي أبداً.
    notifyFun: async (accountId, { title, body }) => {
      try {
        await notify(accountId, { kind: 'system', title, body, target: { kind: 'fun', id: '' } });
      } catch (error) {
        console.error('fun notice failed:', error?.message || error);
      }
    },
    // إشعار فوري فقط لركن الترفيه (دور الدومينو): لا يُحفظ في صندوق الإشعارات. لا يرمي.
    pushFun: async (accountId, { title, body }) => {
      await pushToDevices(accountId, {
        title,
        body,
        data: { kind: 'system', notification_id: '', subscription_id: '', target_kind: 'fun', target_id: '' },
      });
    },
    subscription: async (accountId, id) => (await subscriptionFor(accountId, id)).subscription,
    packages,
    financeSummary,
    transactions,
    notifications,
    unreadCount,
    markRead,
    markAllRead,
    createRenewal,
    listRenewals,
    getRenewal,
    cancelRenewal,
    listAgentRenewals,
    decideRenewal,
    renewalResult,
    putSummary,
    listAgentLinks,
    unlink,
    getSettings,
    putSettings,
    putCatalog,
    announce,
    listAnnouncements,
    registerDevice,
    deleteAccount,
    resetPasswordWithInvitation,
    runExpiryNotices,
    createTicket,
    listTickets,
    getTicket,
    subscriberReply,
    listAgentTickets,
    agentReply,
    closeTicket,
  };
}

function createSubscriberPortalRouter({
  portal,
  requireAgent,
  authenticateSubscriber,
  publicRateLimit = (_req, _res, next) => next(),
  accountRateLimit = (_req, _res, next) => next(),
  sports = null,
  weather = null,
  predictions = null,
  challenges = null,
  domino = null,
  tawla = null,
}) {
  const router = express.Router();

  const handle = (fn) => async (req, res) => {
    try {
      const data = await fn(req);
      res.status(200).json({ success: true, data: data === undefined ? null : data });
    } catch (error) {
      if (error instanceof PortalError || error instanceof SportsError || error instanceof WeatherError
        || error instanceof PredictionError || error instanceof ChallengeError
        || error instanceof DominoError
        || error instanceof TawlaError) {
        return res.status(error.status).json({ success: false, error: error.code });
      }
      const requestId = crypto.randomBytes(6).toString('hex');
      console.error(`subscriber portal error ${requestId}:`, error?.message || error);
      return res.status(500).json({ success: false, error: 'server_error', request_id: requestId });
    }
  };

  async function requireSubscriber(req, res, next) {
    if (typeof authenticateSubscriber !== 'function') {
      return res.status(503).json({ success: false, error: 'auth_not_configured' });
    }
    let identity;
    try {
      identity = await authenticateSubscriber(req);
    } catch (_) {
      identity = null;
    }
    if (!identity || !ID_PATTERN.test(String(identity.accountId || ''))) {
      return res.status(401).json({ success: false, error: 'unauthorized' });
    }
    req.subscriber = { accountId: identity.accountId, phone: identity.phone || '' };
    req.agentUid = undefined;
    req.rateKey = `subscriber:${identity.accountId}`;
    return next();
  }

  const account = (req) => req.subscriber.accountId;
  const sub = [requireSubscriber, accountRateLimit];

  // --- مسارات الوكيل (توكن وكيل نت + فحص R1 الحالي) ---
  router.post('/agent/subscriber-invitations', requireAgent, handle((req) =>
    portal.createInvitation(req.agentUid, req.body?.subscriber_id)));
  router.get('/agent/subscriber-invitations', requireAgent, handle((req) =>
    portal.listInvitations(req.agentUid)));
  router.post('/agent/subscriber-invitations/:id/cancel', requireAgent, handle((req) =>
    portal.cancelInvitation(req.agentUid, req.params.id)));
  router.get('/agent/subscriber-links', requireAgent, handle((req) =>
    portal.listAgentLinks(req.agentUid)));
  router.delete('/agent/subscriber-links/:subscriberId', requireAgent, handle((req) =>
    portal.unlink(req.agentUid, req.params.subscriberId)));
  router.put('/agent/subscriber-summaries/:subscriberId', requireAgent, handle((req) =>
    portal.putSummary(req.agentUid, req.params.subscriberId, req.body)));
  router.get('/agent/portal-settings', requireAgent, handle((req) =>
    portal.getSettings(req.agentUid)));
  router.put('/agent/portal-settings', requireAgent, handle((req) =>
    portal.putSettings(req.agentUid, req.body)));
  router.put('/agent/portal-packages', requireAgent, handle((req) =>
    portal.putCatalog(req.agentUid, req.body)));
  router.post('/agent/announcements', requireAgent, handle((req) =>
    portal.announce(req.agentUid, req.body)));
  router.get('/agent/announcements', requireAgent, handle((req) =>
    portal.listAnnouncements(req.agentUid)));
  router.get('/agent/renewal-requests', requireAgent, handle((req) =>
    portal.listAgentRenewals(req.agentUid, typeof req.query.status === 'string' ? req.query.status : '')));
  router.post('/agent/renewal-requests/:id/decision', requireAgent, handle((req) =>
    portal.decideRenewal(req.agentUid, req.params.id, req.body || {})));
  router.post('/agent/renewal-requests/:id/result', requireAgent, handle((req) =>
    portal.renewalResult(req.agentUid, req.params.id, {
      result: req.body?.result,
      newEndDate: req.body?.new_end_date,
      note: req.body?.note,
    })));

  // --- مسارات المشترك ---
  router.post('/subscriber/invitations/validate', publicRateLimit, handle((req) =>
    portal.validateInvitation(req.body?.code)));
  // بلا حساب: الدعوة الصالحة مع رقم المشترك نفسه هما الإثبات. نفس حد التخمين.
  router.post('/subscriber/account/reset-password', publicRateLimit, handle((req) =>
    portal.resetPasswordWithInvitation({
      code: req.body?.code,
      phone: req.body?.phone,
      newPassword: req.body?.new_password,
    })));
  router.post('/subscriber/devices', ...sub, handle((req) =>
    portal.registerDevice(account(req), { token: req.body?.token, platform: req.body?.platform })));
  router.post('/subscriber/account/link-existing', ...sub, handle((req) =>
    portal.linkExisting(req.subscriber, req.body?.code)));
  router.get('/me', ...sub, handle((req) => portal.me(req.subscriber)));
  router.delete('/subscriber/account', ...sub, handle((req) => portal.deleteAccount(account(req))));

  const subscriptionId = (req) =>
    typeof req.query.subscription_id === 'string' ? req.query.subscription_id : '';
  router.get('/subscriber/home', ...sub, handle((req) => portal.home(account(req), subscriptionId(req))));
  router.get('/subscriber/subscription', ...sub, handle((req) =>
    portal.subscription(account(req), subscriptionId(req))));
  router.get('/subscriber/packages', ...sub, handle((req) => portal.packages(account(req), subscriptionId(req))));
  router.get('/subscriber/finance/summary', ...sub, handle((req) =>
    portal.financeSummary(account(req), subscriptionId(req))));
  router.get('/subscriber/finance/transactions', ...sub, handle((req) =>
    portal.transactions(account(req), {
      subscriptionId: subscriptionId(req),
      limit: req.query.limit,
      cursor: req.query.cursor,
      type: typeof req.query.type === 'string' ? req.query.type : '',
    })));
  router.post('/subscriber/renewals', ...sub, handle((req) =>
    portal.createRenewal(req.subscriber, {
      subscriptionId: req.body?.subscription_id,
      packageId: req.body?.package_id,
      idempotencyKey: req.headers['idempotency-key'],
    })));
  router.get('/subscriber/renewals', ...sub, handle((req) =>
    portal.listRenewals(account(req), subscriptionId(req))));
  router.get('/subscriber/renewals/:id', ...sub, handle((req) => portal.getRenewal(account(req), req.params.id)));
  router.post('/subscriber/renewals/:id/cancel', ...sub, handle((req) =>
    portal.cancelRenewal(account(req), req.params.id)));
  // الطقس: محافظات العراق من MET Norway (مخزّن مؤقتاً في weather_feed).
  router.get('/subscriber/weather/:code', ...sub, handle(async (req) => {
    if (!weather) throw new WeatherError(503, 'weather_unavailable');
    return weather.forecast(String(req.params.code || '').toLowerCase());
  }));

  // توقّع النتيجة: الترتيب الأسبوعي بين مشتركي صاحب الشبكة نفسه.
  const predictionsOf = () => {
    if (!predictions) throw new PredictionError(503, 'predictions_unavailable');
    return predictions;
  };
  router.get('/subscriber/predictions', ...sub, handle(async (req) => {
    const module = predictionsOf();
    return module.board(await portal.predictionMember(account(req), subscriptionId(req)));
  }));
  router.put('/subscriber/predictions/:matchId', ...sub, handle(async (req) => {
    const module = predictionsOf();
    const member = await portal.predictionMember(account(req), subscriptionId(req));
    return module.submit(member, req.params.matchId, { home: req.body?.home, away: req.body?.away });
  }));

  // «تحدَّ صديقاً»: أي مشترك مربوط، بالاسم الأول فقط.
  const challengesOf = () => {
    if (!challenges) throw new ChallengeError(503, 'challenges_unavailable');
    return challenges;
  };
  const challenger = async (req) => {
    const m = await portal.predictionMember(account(req), subscriptionId(req));
    return { accountId: m.accountId, name: m.name };
  };
  router.post('/subscriber/challenges', ...sub, handle(async (req) => {
    const module = challengesOf();
    return module.create(await challenger(req), { questions: req.body?.questions, score: req.body?.score });
  }));
  router.get('/subscriber/challenges', ...sub, handle(async (req) => {
    const module = challengesOf();
    return { challenges: await module.mine(await challenger(req)) };
  }));
  router.get('/subscriber/challenges/:code', ...sub, handle(async (req) => {
    const module = challengesOf();
    return module.lookup(await challenger(req), req.params.code);
  }));
  router.post('/subscriber/challenges/:code/answer', ...sub, handle(async (req) => {
    const module = challengesOf();
    return module.answer(await challenger(req), req.params.code, { score: req.body?.score });
  }));

  // «دومينو مع صديق»: جولة بالأدوار، والسيرفر يحمل الأحجار.
  const dominoOf = () => {
    if (!domino) throw new DominoError(503, 'games_unavailable');
    return domino;
  };
  router.post('/subscriber/domino', ...sub, handle(async (req) =>
    dominoOf().create(await challenger(req), { clock: req.body?.clock === true })));
  router.get('/subscriber/domino', ...sub, handle(async (req) => dominoOf().mine(await challenger(req))));
  router.get('/subscriber/domino/:code', ...sub, handle(async (req) =>
    dominoOf().view(await challenger(req), req.params.code)));
  router.post('/subscriber/domino/:code/join', ...sub, handle(async (req) =>
    dominoOf().join(await challenger(req), req.params.code, { clock: req.body?.clock === true })));
  router.post('/subscriber/domino/:code/move', ...sub, handle(async (req) => {
    const b = req.body || {};
    return dominoOf().move(await challenger(req), req.params.code, {
      action: b.action, tile: b.tile, end: b.end, version: b.version,
    });
  }));
  router.post('/subscriber/domino/:code/resign', ...sub, handle(async (req) =>
    dominoOf().resign(await challenger(req), req.params.code)));
  router.post('/subscriber/domino/:code/react', ...sub, handle(async (req) =>
    dominoOf().react(await challenger(req), req.params.code, req.body?.id)));

  // «طاولي مع صديق»: بالأدوار حتى 3 نقاط، والسيرفر يرمي الزهر ويتحقق من كل دور.
  const tawlaOf = () => {
    if (!tawla) throw new TawlaError(503, 'games_unavailable');
    return tawla;
  };
  router.post('/subscriber/tawla', ...sub, handle(async (req) => tawlaOf().create(await challenger(req))));
  router.get('/subscriber/tawla', ...sub, handle(async (req) => tawlaOf().mine(await challenger(req))));
  router.get('/subscriber/tawla/:code', ...sub, handle(async (req) =>
    tawlaOf().view(await challenger(req), req.params.code)));
  router.post('/subscriber/tawla/:code/join', ...sub, handle(async (req) =>
    tawlaOf().join(await challenger(req), req.params.code)));
  router.post('/subscriber/tawla/:code/move', ...sub, handle(async (req) => {
    const b = req.body || {};
    return tawlaOf().move(await challenger(req), req.params.code, { steps: b.steps, version: b.version });
  }));
  router.post('/subscriber/tawla/:code/resign', ...sub, handle(async (req) =>
    tawlaOf().resign(await challenger(req), req.params.code)));

  // الرياضة: مباريات الدوريات الأوروبية وترتيبها (مخزّنة مؤقتاً في sports_feed).
  const sportsFeed = () => {
    if (!sports) throw new SportsError(503, 'sports_unavailable');
    return sports;
  };
  router.get('/subscriber/sports/matches', ...sub, handle(async () =>
    ({ matches: await sportsFeed().matches() })));
  router.get('/subscriber/sports/standings/:code', ...sub, handle(async (req) => {
    const competition = String(req.params.code || '').toUpperCase();
    return { competition, table: await sportsFeed().standings(competition) };
  }));

  router.get('/subscriber/support/tickets', ...sub, handle((req) => portal.listTickets(account(req))));
  router.get('/subscriber/support/tickets/:id', ...sub, handle((req) => portal.getTicket(account(req), req.params.id)));
  router.post('/subscriber/support/tickets', ...sub, handle((req) =>
    portal.createTicket(account(req), {
      subscriptionId: req.body?.subscription_id,
      category: req.body?.category,
      description: req.body?.description,
      netCheck: req.body?.net_check,
    })));
  router.post('/subscriber/support/tickets/:id/messages', ...sub, handle((req) =>
    portal.subscriberReply(account(req), req.params.id, req.body?.text)));
  router.get('/agent/support-tickets', requireAgent, handle((req) =>
    portal.listAgentTickets(req.agentUid, typeof req.query.status === 'string' ? req.query.status : '')));
  router.post('/agent/support-tickets/:id/messages', requireAgent, handle((req) =>
    portal.agentReply(req.agentUid, req.params.id, req.body?.text)));
  router.post('/agent/support-tickets/:id/close', requireAgent, handle((req) =>
    portal.closeTicket(req.agentUid, req.params.id)));
  router.get('/subscriber/notifications', ...sub, handle((req) => portal.notifications(account(req))));
  router.get('/subscriber/notifications/unread-count', ...sub, handle((req) => portal.unreadCount(account(req))));
  router.post('/subscriber/notifications/read-all', ...sub, handle((req) => portal.markAllRead(account(req))));
  router.post('/subscriber/notifications/:id/read', ...sub, handle((req) =>
    portal.markRead(account(req), req.params.id)));

  return router;
}

module.exports = {
  createSubscriberPortal,
  createSubscriberPortalRouter,
  normalizeCode,
  displayFirstName,
  accountPhoneFromToken,
  sanitizeSummary,
  PortalError,
};
