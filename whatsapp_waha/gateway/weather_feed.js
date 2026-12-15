'use strict';

// طقس محافظات العراق لـ«مشترك نت» من MET Norway (api.met.no، CC BY 4.0).
// شروطهم: لا يتصل التطبيق مباشرة، بل عبر خادم يخزّن النتيجة ولا يعيد الطلب قبل Expires،
// مع User-Agent يعرّف الخدمة. طلب واحد لكل محافظة يخدم كل المشتركين.

const BASE_URL = 'https://api.met.no/weatherapi/locationforecast/2.0/compact';
const USER_AGENT = 'MushtarakNetGateway/1.0 https://netagentiraq.duckdns.org';
const MIN = 60 * 1000;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;
const BAGHDAD_OFFSET = 3 * HOUR;
const MIN_TTL = 30 * MIN;
const MAX_TTL = 2 * HOUR;
const RETRY_AFTER = MIN;

// الرموز والإحداثيات نفسها في التطبيق (lib/features/fun/prayer/governorates.dart).
const WEATHER_GOVERNORATES = [
  { code: 'baghdad', lat: 33.3152, lng: 44.3661 },
  { code: 'basra', lat: 30.5085, lng: 47.7804 },
  { code: 'nineveh', lat: 36.335, lng: 43.1189 },
  { code: 'erbil', lat: 36.1911, lng: 44.0092 },
  { code: 'sulaymaniyah', lat: 35.5613, lng: 45.4302 },
  { code: 'duhok', lat: 36.8669, lng: 42.9503 },
  { code: 'kirkuk', lat: 35.4681, lng: 44.3922 },
  { code: 'diyala', lat: 33.7466, lng: 44.6437 },
  { code: 'anbar', lat: 33.4206, lng: 43.3078 },
  { code: 'salahaddin', lat: 34.6071, lng: 43.6782 },
  { code: 'babil', lat: 32.4637, lng: 44.4196 },
  { code: 'karbala', lat: 32.616, lng: 44.0249 },
  { code: 'najaf', lat: 32.0259, lng: 44.3462 },
  { code: 'qadisiyah', lat: 31.9929, lng: 44.9255 },
  { code: 'wasit', lat: 32.5128, lng: 45.8182 },
  { code: 'maysan', lat: 31.8356, lng: 47.144 },
  { code: 'dhiqar', lat: 31.0439, lng: 46.2573 },
  { code: 'muthanna', lat: 31.3099, lng: 45.2806 },
];

class WeatherError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

const unavailable = () => new WeatherError(503, 'weather_unavailable');

function baghdadDayStart(ms) {
  return Math.floor((ms + BAGHDAD_OFFSET) / DAY) * DAY - BAGHDAD_OFFSET;
}

const temp = (e) => e?.data?.instant?.details?.air_temperature;
const sym1 = (e) => e?.data?.next_1_hours?.summary?.symbol_code;
const sym6 = (e) => e?.data?.next_6_hours?.summary?.symbol_code;

function summarize(code, body, nowMs) {
  const series = (body?.properties?.timeseries || [])
    .map((e) => ({ t: Date.parse(e.time), e }))
    .filter((x) => Number.isFinite(x.t) && Number.isFinite(temp(x.e)))
    .sort((a, b) => a.t - b.t);
  if (series.length === 0) throw new Error('empty forecast');
  const current = series.find((x) => x.t + HOUR > nowMs) || series[series.length - 1];
  const today = baghdadDayStart(nowMs);
  const days = [];
  for (const start of [today, today + DAY]) {
    const inDay = series.filter((x) => x.t >= start && x.t < start + DAY);
    if (inDay.length === 0) continue;
    const temps = inDay.map((x) => temp(x.e));
    // رمز النهار: من توقّع الساعات الست للعنصر الأقرب إلى 09:00 بغداد (06:00 UTC).
    const noonish = start + BAGHDAD_OFFSET + 6 * HOUR;
    const withSym = inDay.filter((x) => sym6(x.e) || sym1(x.e));
    const pick = withSym.reduce(
      (best, x) => (!best || Math.abs(x.t - noonish) < Math.abs(best.t - noonish) ? x : best),
      null,
    );
    days.push({
      date: new Date(start + BAGHDAD_OFFSET).toISOString().slice(0, 10),
      min: Math.round(Math.min(...temps)),
      max: Math.round(Math.max(...temps)),
      symbol: String((pick && (sym6(pick.e) || sym1(pick.e))) || ''),
    });
  }
  return {
    governorate: code,
    updated_at: String(body?.properties?.meta?.updated_at || ''),
    now: {
      temp: Math.round(temp(current.e)),
      symbol: String(sym1(current.e) || sym6(current.e) || ''),
    },
    days,
  };
}

function createWeatherFeed({ fetchImpl = fetch, now = Date.now, timeoutMs = 10000 } = {}) {
  const cache = new Map();

  async function load(g) {
    const url = `${BASE_URL}?lat=${g.lat.toFixed(4)}&lon=${g.lng.toFixed(4)}`;
    const res = await fetchImpl(url, {
      headers: { 'User-Agent': USER_AGENT, Accept: 'application/json' },
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (!res.ok) throw new Error(`met.no status ${res.status}`);
    const expires = Date.parse(res.headers?.get?.('expires') || '');
    const ttl = Number.isFinite(expires) ? expires - now() : MIN_TTL;
    return { value: summarize(g.code, await res.json(), now()), ttl: Math.min(MAX_TTL, Math.max(MIN_TTL, ttl)) };
  }

  async function forecast(codeInput) {
    const code = String(codeInput || '').toLowerCase();
    const g = WEATHER_GOVERNORATES.find((x) => x.code === code);
    if (!g) throw new WeatherError(404, 'unknown_governorate');
    const entry = cache.get(code) || {};
    cache.set(code, entry);
    if (entry.value !== undefined && now() < entry.expires) return entry.value;
    if (entry.value === undefined && now() < (entry.failedUntil || 0)) throw unavailable();
    if (!entry.inflight) {
      entry.inflight = (async () => {
        try {
          const { value, ttl } = await load(g);
          entry.value = value;
          entry.expires = now() + ttl;
          return value;
        } catch (error) {
          console.error(`weather feed ${code} failed:`, error?.message || error);
          if (entry.value !== undefined) {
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

  return { forecast };
}

module.exports = { createWeatherFeed, WeatherError, WEATHER_GOVERNORATES };
