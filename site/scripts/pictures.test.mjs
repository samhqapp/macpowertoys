// usage: node --test 'site/scripts/*.test.mjs'
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const script = readFileSync(join(import.meta.dirname, '..', 'public', 'pictures.js'), 'utf8');

// Just enough of a page: one picture with an AVIF source, a WebP source for phones, and the img.
function page({ width = '1500', sourceSize = { width: '568', height: '536' }, ...state } = {}) {
  const on = {}, sources = [];
  const element = (attrs) => ({ ...attrs, getAttribute: (n) => attrs[n] ?? null, hasAttribute: (n) => n in attrs });
  for (const type of ['image/avif', undefined]) { const s = element({ type, ...sourceSize, srcset: 'x' }); s.remove = () => sources.splice(sources.indexOf(s), 1); sources.push(s); }
  const box = { querySelectorAll: (q) => sources.filter((s) => !q.includes('avif') || s.type === 'image/avif') };
  const classes = new Set(), classList = { add: (c) => classes.add(c), remove: (c) => classes.delete(c), contains: (c) => classes.has(c) };
  const img = Object.assign(element({ width, height: '1020' }), { tagName: 'IMG', src: 'https://x/a.webp', naturalWidth: 0, complete: false, currentSrc: '', classList, closest: () => box, ...state });
  const root = new Set();
  runInNewContext(script, { document: { documentElement: { classList: root }, images: [img], addEventListener: (name, f) => { on[name] = () => f({ target: img }); } } });
  return { img, sources, on, root, state: () => [...classes].join(' ') };
}

test('a picture waits, then comes in', () => {
  const p = page();
  assert.equal(p.state(), 'wait');
  p.on.load();
  assert.equal(p.state(), 'in');
});

test('a picture that is already there stays as it is', () => assert.equal(page({ naturalWidth: 1500 }).state(), ''));

test('a browser that skipped AVIF blanks a failed WebP on the first error', () => {
  const p = page({ currentSrc: 'https://x/a.webp?alternate=a.avif' });
  p.on.error();
  assert.equal(p.state(), 'fail');
  assert.equal(p.root.has('no-avif'), false);
  assert.equal(p.sources.length, 2);
  assert.match(decodeURIComponent(p.img.src), /width="1500" height="1020"/);
  for (const source of p.sources) assert.match(source.srcset, /^data:image\/svg\+xml,/);
});

test('a source without its own size keeps the shape of the img', () => {
  const p = page({ sourceSize: {}, currentSrc: 'https://x/a.webp' });
  p.on.error();
  assert.equal(p.sources.length, 2);
  for (const source of p.sources) assert.match(decodeURIComponent(source.srcset), /width="1500" height="1020"/);
});

test('without the AVIF it asks for the older format, and then keeps the empty shape', () => {
  const p = page({ currentSrc: 'https://x/a.avif?v=2' });
  assert.equal(p.root.has('no-avif'), false);
  p.on.error();
  assert.equal(p.root.has('no-avif'), true); // the backgrounds ask for it too
  assert.equal(p.sources.length, 1);
  assert.equal(p.state(), 'wait');
  p.img.currentSrc = p.img.src;
  p.on.error();
  assert.equal(p.state(), 'fail');
  assert.match(decodeURIComponent(p.img.src), /width="1500" height="1020"/);
  assert.match(decodeURIComponent(p.sources[0].srcset), /width="568" height="536"/);
  p.on.load(); // the empty picture itself
  assert.equal(p.state(), 'fail');
});

test('a picture that failed before the script ran is found', () => {
  assert.equal(page({ complete: true, currentSrc: 'https://x/a.avif' }).sources.length, 1);
  assert.equal(page({ complete: true, currentSrc: 'https://x/a.webp' }).state(), 'fail');
});

test('an icon never shows a surface', () => {
  const p = page({ width: '56' });
  assert.equal(p.state(), '');
  p.on.error(); p.on.error();
  assert.equal(p.state(), '');
  assert.match(p.img.src, /^data:/);
});

test('a picture that nobody can see yet waits without moving', () => {
  const css = readFileSync(join(import.meta.dirname, '..', 'public', 'home', 'base.css'), 'utf8');
  // From the start of a line, so a rule inside @media (prefers-reduced-motion) does not count.
  const still = [...css.matchAll(/^(\..*)\{ animation: none; \}/gm)].map((m) => m[1]).join();
  for (const place of ['.part:not(.near) .wait', '.room:not(.visible) .wait', '.room :is(.view, .back):not(.on) .wait']) assert.ok(still.includes(place), place);
});

test('every AVIF file is there, and none is left over', () => {
  const { status, stderr } = spawnSync(process.execPath, [join(import.meta.dirname, 'pictures.mjs'), '--check'], { encoding: 'utf8' });
  assert.equal(status, 0, stderr);
});
