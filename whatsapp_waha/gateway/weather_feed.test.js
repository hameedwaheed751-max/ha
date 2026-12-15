'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createWeatherFeed, WeatherError, WEATHER_GOVERNORATES } = require('./weather_feed');

const H = 60 * 60 * 1000;
// 2026-12-15 10:00 بغداد = 07:00 UTC.
const NOW = Date.parse('2026-12-15T07:00:00Z');

function entry(iso, temp, sym1, sym6) {
  const data = { instant: { details: { air_temperature: temp } } };
  if (sym1) data.next_1_hours = { summary: { symbol_code: sym1 } };
  if (sym6) data.next_6_hours = { summary: { symbol_code: sym6 } };
  return { time: iso, data };
}

// اليوم (بغداد 15 ديسمبر = 21:00Z 14 → 21:00Z 15) وغداً.
const sample = {
  properties: {
    meta: { updated_at: '2026-12-15T06:30:00Z' },
    timeseries: [
      entry('2026-12-15T07:00:00Z', 14.2, 'clearsky_day', 'fair_day'),
      entry('2026-12-15T12:00:00Z', 18.6, 'fair_day', 'partlycloudy_day'),
      entry('2026-12-15T18:00:00Z', 10.1, null, 'cloudy'),
      entry('2026-12-16T00:00:00Z', 7.4, null, 'cloudy'),
      entry('2026-12-16T06:00:00Z', 9.0, null, 'lightrain'),
      entry('2026-12-16T12:00:00Z', 20.3, null, 'rain'),
    ],
  },
};

function fakeFetch(responses) {
  const calls = [];
  const impl = async (url, opts) => {
    calls.push({ url, opts });
    const r = responses.length > 1 ? responses.shift() : responses[0];
    if (r instanceof Error) throw r;
    return {
      ok: r.status === undefined || r.status === 200,
      status: r.status ?? 200,
      headers: { get: (k) => (k.toLowerCase() === 'expires' ? r.expires ?? null : null) },
      json: async () => r.body ?? sample,
    };
  };
  return { impl, calls };
}

test('forecast shape and numbers from the sample', async () => {
  const { impl } = fakeFetch([{ expires: new Date(NOW + H).toUTCString() }]);
  const feed = createWeatherFeed({ fetchImpl: impl, now: () => NOW });
  const f = await feed.forecast('baghdad');
  assert.equal(f.governorate, 'baghdad');
  assert.equal(f.updated_at, '2026-12-15T06:30:00Z');
  assert.deepEqual(f.now, { temp: 14, symbol: 'clearsky_day' });
  assert.equal(f.days.length, 2);
  assert.deepEqual(f.days[0], { date: '2026-12-15', min: 10, max: 19, symbol: 'fair_day' });
  assert.deepEqual(f.days[1], { date: '2026-12-16', min: 7, max: 20, symbol: 'lightrain' });
});

test('request identifies itself and uses 4-decimal coordinates', async () => {
  const { impl, calls } = fakeFetch([{}]);
  const feed = createWeatherFeed({ fetchImpl: impl, now: () => NOW });
  await feed.forecast('basra');
  const url = new URL(calls[0].url);
  assert.equal(url.origin + url.pathname, 'https://api.met.no/weatherapi/locationforecast/2.0/compact');
  assert.equal(url.searchParams.get('lat'), '30.5085');
  assert.equal(url.searchParams.get('lon'), '47.7804');
  assert.match(calls[0].opts.headers['User-Agent'], /^MushtarakNetGateway\/1\.0 https:\/\/netagentiraq\.duckdns\.org$/);
  for (const g of WEATHER_GOVERNORATES) {
    assert.ok(String(g.lat).split('.')[1].length <= 4 && String(g.lng).split('.')[1].length <= 4, g.code);
  }
  assert.equal(WEATHER_GOVERNORATES.length, 18);
});

test('cached until Expires, clamped between 30 minutes and 2 hours', async () => {
  let t = NOW;
  const { impl, calls } = fakeFetch([{ expires: new Date(NOW + 10 * 60 * 1000).toUTCString() }]);
  const feed = createWeatherFeed({ fetchImpl: impl, now: () => t });
  await feed.forecast('baghdad');
  t = NOW + 29 * 60 * 1000;
  await feed.forecast('baghdad');
  assert.equal(calls.length, 1);
  t = NOW + 31 * 60 * 1000;
  await feed.forecast('baghdad');
  assert.equal(calls.length, 2);
});

test('long Expires is capped at 2 hours', async () => {
  let t = NOW;
  const { impl, calls } = fakeFetch([{ expires: new Date(NOW + 9 * H).toUTCString() }]);
  const feed = createWeatherFeed({ fetchImpl: impl, now: () => t });
  await feed.forecast('baghdad');
  t = NOW + 2 * H + 1000;
  await feed.forecast('baghdad');
  assert.equal(calls.length, 2);
});

test('serves the stale copy when MET Norway fails, retries after a minute', async () => {
  let t = NOW;
  const { impl, calls } = fakeFetch([{}, new Error('down'), new Error('down')]);
  const feed = createWeatherFeed({ fetchImpl: impl, now: () => t });
  const first = await feed.forecast('baghdad');
  t = NOW + 3 * H;
  assert.deepEqual(await feed.forecast('baghdad'), first);
  t += 30 * 1000;
  await feed.forecast('baghdad');
  assert.equal(calls.length, 2);
  t += 31 * 1000;
  await feed.forecast('baghdad');
  assert.equal(calls.length, 3);
});

test('no copy and failure gives 503 and backs off a minute', async () => {
  let t = NOW;
  const { impl, calls } = fakeFetch([{ status: 500 }]);
  const feed = createWeatherFeed({ fetchImpl: impl, now: () => t });
  await assert.rejects(feed.forecast('baghdad'), (e) => e instanceof WeatherError && e.status === 503 && e.code === 'weather_unavailable');
  await assert.rejects(feed.forecast('baghdad'), (e) => e.status === 503);
  assert.equal(calls.length, 1);
  t += 61 * 1000;
  await assert.rejects(feed.forecast('baghdad'));
  assert.equal(calls.length, 2);
});

test('unknown governorate is 404 without a request', async () => {
  const { impl, calls } = fakeFetch([{}]);
  const feed = createWeatherFeed({ fetchImpl: impl, now: () => NOW });
  await assert.rejects(feed.forecast('paris'), (e) => e.status === 404 && e.code === 'unknown_governorate');
  assert.equal(calls.length, 0);
});

test('concurrent requests share one fetch', async () => {
  const { impl, calls } = fakeFetch([{}]);
  const feed = createWeatherFeed({ fetchImpl: impl, now: () => NOW });
  await Promise.all([feed.forecast('najaf'), feed.forecast('najaf'), feed.forecast('najaf')]);
  assert.equal(calls.length, 1);
});
