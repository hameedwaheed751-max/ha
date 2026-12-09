'use strict';

// الفاحص المحلّي لأجهزة «قائمة الأجهزة» — يشتغل على جهاز دائم التشغيل داخل
// شبكة الشركة (حيث تُوصَل الأجهزة). يقرأ قائمة أجهزتك من Firebase، يفحص كل
// جهاز (اتصال TCP) ويقرأ تفاصيل Ubiquiti/airMAX (CCQ/نويز…)، ثم يكتب الحالة
// في Firebase فيعرضها التطبيق. يعتمد على Node فقط، بلا مكتبات خارجية.
//
// التشغيل:  node agent.js
// الإعداد:  config.json بجانب هذا الملف (انظر config.example.json).

const fs = require('node:fs');
const path = require('node:path');
const net = require('node:net');
const http = require('node:http');
const https = require('node:https');
const crypto = require('node:crypto');

// إعدادات المشروع العامة (نفس قيم التطبيق — ليست سرّية).
const API_KEY = 'AIzaSyBMcV1XkILsjalRqZtJl7xAuUu3yJd2u30';
const DB_URL = 'https://wakeiq-4b97b-default-rtdb.europe-west1.firebasedatabase.app';

let CFG = {};
let POLL_MS = 60000;
let PORTS = [443, 80, 8291, 22];
let FAILURE_THRESHOLD = 2;
let decrypt = null;

let auth = null; // { idToken, refreshToken, uid, expiresAt }
const prevStatus = {}; // id -> last written status (للعتبة والانتقالات)

// يُشغَّل فقط عند `node agent.js` مباشرة، فيبقى قابلاً للاستيراد في الاختبار.
if (require.main === module) {
  CFG = loadConfig();
  POLL_MS = Math.max(30, Number(CFG.pollSeconds) || 60) * 1000;
  PORTS = Array.isArray(CFG.ports) && CFG.ports.length ? CFG.ports : [443, 80, 8291, 22];
  FAILURE_THRESHOLD = Number(CFG.failureThreshold) || 2;
  decrypt = buildDecryptor(CFG);
  main().catch((e) => {
    log('fatal', e?.message || e);
    process.exit(1);
  });
}

module.exports = { sanitizeHost, nextStatus, parseAirMax, toNum };

async function main() {
  log('info', 'بدء الفاحص المحلّي…');
  await signIn();
  log('info', `تسجيل الدخول نجح (uid=${auth.uid}). الفحص كل ${POLL_MS / 1000}s`);
  await tick();
  setInterval(() => tick().catch((e) => log('error', `دورة فشلت: ${e?.message || e}`)), POLL_MS);
}

// ---------- الدورة ----------
async function tick() {
  await ensureToken();
  const devices = (await rtdbGet(`agents/${auth.uid}/networkDevices`)) || {};
  const ids = Object.keys(devices);
  let online = 0;
  for (const id of ids) {
    const dev = devices[id];
    if (!dev || typeof dev !== 'object') continue;
    const host = sanitizeHost(dev.host);
    if (!host) continue;
    const result = await probe(host, dev.port);
    if (result.ok) online += 1;
    const patch = nextStatus(prevStatus[id], result);
    if (result.ok && `${dev.vendor || ''}` === 'ubiquiti' && dev.username && dev.secretPassword && decrypt) {
      patch.metrics = await readUbiquiti(host, dev).catch((e) => ({
        error: `خطأ قراءة التفاصيل: ${e?.message || 'غير معروف'}`,
        fetchedAt: Date.now(),
      }));
    }
    await rtdbPatch(`agents/${auth.uid}/networkDeviceStatus/${id}`, patch);
    prevStatus[id] = patch;
  }
  log('info', `فُحِص ${ids.length} جهاز — واصل ${online}`);
}

function nextStatus(prev, result) {
  const prevKnown = prev && typeof prev.online === 'boolean';
  const prevOnline = prevKnown ? prev.online === true : false;
  let failCount = prev && Number.isFinite(prev.failCount) ? prev.failCount : 0;
  let onlineState = prevOnline;
  if (result.ok) {
    failCount = 0;
    onlineState = true;
  } else {
    failCount += 1;
    if (failCount >= FAILURE_THRESHOLD) onlineState = false;
  }
  const flipped = !prevKnown || onlineState !== prevOnline;
  return {
    online: onlineState,
    latencyMs: result.ok ? result.latencyMs : null,
    lastCheckedAt: Date.now(),
    lastChangeAt: flipped ? Date.now() : (prev && prev.lastChangeAt) || Date.now(),
    failCount,
  };
}

// ---------- الفحص (TCP على منافذ الإدارة) ----------
function sanitizeHost(value) {
  let host = typeof value === 'string' ? value.trim() : '';
  if (!host) return '';
  host = host.replace(/^https?:\/\//i, '').split('/')[0].split(':')[0];
  return /^[a-zA-Z0-9.-]+$/.test(host) && host.length <= 255 ? host : '';
}

function tcpConnect(host, port, timeoutMs = 4000) {
  return new Promise((resolve) => {
    const start = Date.now();
    let done = false;
    const finish = (ok) => {
      if (done) return;
      done = true;
      try { socket.destroy(); } catch (_) { /* تجاهل */ }
      resolve({ ok, latencyMs: ok ? Date.now() - start : null });
    };
    const socket = net.connect({ host, port });
    socket.setTimeout(timeoutMs);
    socket.once('connect', () => finish(true));
    socket.once('timeout', () => finish(false));
    socket.once('error', () => finish(false));
  });
}

async function probe(host, configuredPort) {
  const ports = [];
  const p = Number(configuredPort);
  if (Number.isInteger(p) && p > 0) ports.push(p);
  for (const def of PORTS) if (!ports.includes(def)) ports.push(def);
  for (const port of ports) {
    const r = await tcpConnect(host, port);
    if (r.ok) return r;
  }
  return { ok: false, latencyMs: null };
}

// ---------- قراءة Ubiquiti/airMAX ----------
async function readUbiquiti(host, dev) {
  let password;
  try {
    password = decrypt(dev.secretPassword);
  } catch (_) {
    return { error: 'تعذّر فكّ كلمة المرور', fetchedAt: Date.now() };
  }
  const r = await fetchUbiquiti(host, `${dev.username}`, password);
  return r.metrics || { error: r.error || 'خطأ', fetchedAt: Date.now() };
}

function deviceRequest(opts) {
  return new Promise((resolve, reject) => {
    const lib = opts.scheme === 'http' ? http : https;
    const req = lib.request(
      { host: opts.host, path: opts.path, method: opts.method || 'GET', headers: opts.headers || {}, rejectUnauthorized: false, timeout: opts.timeoutMs || 8000 },
      (res) => {
        let data = '';
        res.on('data', (c) => { data += c; if (data.length > 2e6) req.destroy(); });
        res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: data }));
      },
    );
    req.on('timeout', () => req.destroy(new Error('timeout')));
    req.on('error', reject);
    if (opts.body) req.write(opts.body);
    req.end();
  });
}

const cookieOf = (sc) => (Array.isArray(sc) ? sc : sc ? [sc] : []).map((c) => String(c).split(';')[0]).join('; ');

async function fetchUbiquiti(host, username, password, scheme = 'https') {
  try {
    const first = await deviceRequest({ scheme, host, path: '/', method: 'GET' });
    const cookie = cookieOf(first.headers['set-cookie']);
    const form = `username=${encodeURIComponent(username)}&password=${encodeURIComponent(password)}&uri=%2Fstatus.cgi`;
    const login = await deviceRequest({
      scheme, host, path: '/login.cgi', method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'Content-Length': Buffer.byteLength(form), ...(cookie ? { Cookie: cookie } : {}) },
      body: form,
    });
    const session = cookieOf(login.headers['set-cookie']) || cookie;
    const statusRes = await deviceRequest({ scheme, host, path: '/status.cgi', method: 'GET', headers: session ? { Cookie: session } : {} });
    let json;
    try { json = JSON.parse(statusRes.body); } catch (_) { return { error: 'فشل تسجيل الدخول أو رد غير متوقع' }; }
    return { metrics: parseAirMax(json) };
  } catch (e) {
    return { error: `تعذّر الوصول: ${e?.code || e?.message || 'خطأ'}` };
  }
}

function toNum(v) {
  if (typeof v === 'number' && Number.isFinite(v)) return v;
  const m = /-?\d+(\.\d+)?/.exec(`${v ?? ''}`);
  return m ? parseFloat(m[0]) : null;
}

function parseAirMax(json) {
  const w = json && json.wireless && typeof json.wireless === 'object' ? json.wireless : {};
  const ccq = toNum(w.ccq);
  const noise = toNum(w.noisef != null ? w.noisef : w.noise);
  const dist = toNum(w.distance);
  const m = { fetchedAt: Date.now() };
  if (ccq != null) m.ccqPercent = Math.round((ccq / 10) * 10) / 10;
  const sig = toNum(w.signal); if (sig != null) m.signalDbm = sig;
  if (noise != null) m.noiseDbm = noise;
  const rssi = toNum(w.rssi); if (rssi != null) m.rssi = rssi;
  const tx = toNum(w.txrate != null ? w.txrate : w.tx_rate); if (tx != null) m.txRateMbps = tx;
  const rx = toNum(w.rxrate != null ? w.rxrate : w.rx_rate); if (rx != null) m.rxRateMbps = rx;
  if (dist != null) m.distanceKm = Math.round((dist / 1000) * 10) / 10;
  if (typeof w.essid === 'string' && w.essid) m.essid = w.essid;
  return m;
}

// ---------- Firebase (REST) ----------
function postJson(url, payload) {
  return new Promise((resolve, reject) => {
    const body = JSON.stringify(payload);
    const u = new URL(url);
    const req = https.request(
      { host: u.host, path: u.pathname + u.search, method: 'POST', headers: { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) } },
      (res) => { let d = ''; res.on('data', (c) => (d += c)); res.on('end', () => resolve({ status: res.statusCode, body: d })); },
    );
    req.on('error', reject);
    req.write(body);
    req.end();
  });
}

async function signIn() {
  const res = await postJson(
    `https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${API_KEY}`,
    { email: CFG.email, password: CFG.password, returnSecureToken: true },
  );
  const j = JSON.parse(res.body || '{}');
  if (res.status !== 200 || !j.idToken) {
    throw new Error(`فشل تسجيل الدخول: ${j.error?.message || res.status}`);
  }
  auth = { idToken: j.idToken, refreshToken: j.refreshToken, uid: j.localId, expiresAt: Date.now() + (Number(j.expiresIn) || 3600) * 1000 };
}

async function ensureToken() {
  // رمز الدخول صالح ساعة؛ قبل انتهائه بـ 5 دقائق نعيد تسجيل الدخول (الأبسط والأوثق).
  if (auth && Date.now() < auth.expiresAt - 5 * 60 * 1000) return;
  await signIn();
}

function rtdbGet(p) {
  return new Promise((resolve, reject) => {
    const u = new URL(`${DB_URL}/${p}.json?auth=${auth.idToken}`);
    https.get(u, (res) => {
      let d = '';
      res.on('data', (c) => (d += c));
      res.on('end', () => {
        if (res.statusCode !== 200) return reject(new Error(`قراءة فشلت (${res.statusCode})`));
        try { resolve(JSON.parse(d)); } catch (_) { resolve(null); }
      });
    }).on('error', reject);
  });
}

function rtdbPatch(p, data) {
  return new Promise((resolve, reject) => {
    const body = JSON.stringify(data);
    const u = new URL(`${DB_URL}/${p}.json?auth=${auth.idToken}`);
    const req = https.request(
      { host: u.host, path: u.pathname + u.search, method: 'PATCH', headers: { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) } },
      (res) => { let d = ''; res.on('data', (c) => (d += c)); res.on('end', () => (res.statusCode === 200 ? resolve() : reject(new Error(`كتابة فشلت (${res.statusCode}): ${d.slice(0, 120)}`)))); },
    );
    req.on('error', reject);
    req.write(body);
    req.end();
  });
}

// ---------- أدوات ----------
function loadConfig() {
  const file = path.join(__dirname, 'config.json');
  if (!fs.existsSync(file)) {
    console.error('لا يوجد config.json — انسخ config.example.json إلى config.json واملأه.');
    process.exit(1);
  }
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (e) {
    console.error('config.json غير صالح:', e.message);
    process.exit(1);
  }
}

function buildDecryptor(cfg) {
  let pem = '';
  if (cfg.privateKeyFile) {
    const kf = path.isAbsolute(cfg.privateKeyFile) ? cfg.privateKeyFile : path.join(__dirname, cfg.privateKeyFile);
    try { pem = fs.readFileSync(kf, 'utf8').trim(); } catch (_) { pem = ''; }
  } else if (cfg.privateKeyBase64) {
    pem = String(cfg.privateKeyBase64).trim();
  }
  if (pem && !pem.includes('BEGIN')) {
    try { const d = Buffer.from(pem, 'base64').toString('utf8'); if (d.includes('BEGIN')) pem = d; } catch (_) { /* تجاهل */ }
  }
  pem = pem.replace(/\\n/g, '\n');
  let key = null;
  if (pem) { try { key = crypto.createPrivateKey(pem); } catch (e) { log('warn', `مفتاح التشفير غير صالح: ${e.message}`); } }
  if (!key) { log('warn', 'بلا مفتاح خاص — لن تُقرأ تفاصيل Ubiquiti (واصل/مقطوع فقط).'); return null; }
  return (b64) => crypto.privateDecrypt({ key, padding: crypto.constants.RSA_PKCS1_OAEP_PADDING }, Buffer.from(String(b64 || ''), 'base64')).toString('utf8');
}

function log(level, msg) {
  console.log(`[${new Date().toISOString()}] ${level.toUpperCase()}: ${msg}`);
}
