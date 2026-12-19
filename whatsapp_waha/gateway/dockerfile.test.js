'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

// الصورة تنسخ الملفات بأسمائها: وحدة محلية ناقصة توقف السيرفر عند التشغيل.
test('the Dockerfile copies every local module the server loads', () => {
  const copy = fs.readFileSync(path.join(__dirname, 'Dockerfile'), 'utf8')
    .split(/\r?\n/)
    .filter((l) => l.startsWith('COPY ') && !l.includes('package'))
    .flatMap((l) => l.slice(5).trim().split(/\s+/).slice(0, -1));
  const seen = new Set();
  const walk = (file) => {
    if (seen.has(file)) return;
    seen.add(file);
    const src = fs.readFileSync(path.join(__dirname, file), 'utf8');
    for (const [, name] of src.matchAll(/require\('\.\/([^']+)'\)/g)) {
      walk(name.endsWith('.js') ? name : `${name}.js`);
    }
  };
  walk('server.js');
  const missing = [...seen].filter((f) => !copy.includes(f));
  assert.deepEqual(missing, []);
});
