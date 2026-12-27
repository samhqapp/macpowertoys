// Safari asks for parts of a film. The worker must answer them, and must leave everything else as it is.
// usage: node --test site/scripts/worker_range.test.mjs
import assert from 'node:assert/strict';
import { test } from 'node:test';
import worker from '../worker/src/index.js';

const FILM = Uint8Array.from({ length: 10 }, (_, i) => i);
const get = (range, type = 'video/mp4') => worker.fetch(
  new Request('https://macpowertoys.samhq.app/film.mp4', { headers: range ? { Range: range } : {} }),
  { ASSETS: { fetch: async () => new Response(FILM, { headers: { 'Content-Type': type, ETag: '"film"' } }) } }, {});

for (const [range, from, to] of [['bytes=0-1', 0, 1], ['bytes=4-', 4, 9], ['bytes=-3', 7, 9], ['bytes=8-99', 8, 9]]) {
  test(`answers ${range}`, async () => {
    const res = await get(range);
    assert.equal(res.status, 206);
    assert.equal(res.headers.get('Content-Range'), `bytes ${from}-${to}/10`);
    assert.equal(res.headers.get('Content-Length'), String(to - from + 1));
    assert.equal(res.headers.get('ETag'), '"film"');
    assert.deepEqual(new Uint8Array(await res.arrayBuffer()), FILM.slice(from, to + 1));
  });
}

test('refuses a part outside the film', async () => {
  for (const range of ['bytes=10-', 'bytes=5-2', 'bytes=-0']) {
    const res = await get(range);
    assert.equal(res.status, 416);
    assert.equal(res.headers.get('Content-Range'), 'bytes */10');
  }
});

test('sends the whole film without a range, and for one it does not know', async () => {
  for (const range of ['', 'bytes=0-1,4-5', 'bytes=-']) {
    const res = await get(range);
    assert.equal(res.status, 200);
    assert.equal(res.headers.get('Accept-Ranges'), 'bytes');
    assert.equal((await res.arrayBuffer()).byteLength, 10);
  }
});

test('leaves pictures alone', async () => {
  const res = await get('bytes=0-1', 'image/webp');
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('Accept-Ranges'), null);
});
