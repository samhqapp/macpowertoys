// The version and the download on the page come from one release, or both stay as they are in the HTML.
// usage: node --test site/scripts/worker_release.test.mjs
import assert from 'node:assert/strict';
import { test } from 'node:test';
import worker from '../worker/src/index.js';

const DMG = { name: 'MacPowerToys-9.9.9.dmg', state: 'uploaded', size: 123,
  browser_download_url: 'https://github.com/samhqapp/macpowertoys/releases/download/v9.9.9/MacPowerToys-9.9.9.dmg' };
const pair = [['[data-version]', '9.9.9'], ['a[data-download]', DMG.browser_download_url], ['[data-stars]', '100']];

async function rewritten(release, cache = {}) {
  const changes = [], real = globalThis.fetch;
  globalThis.fetch = async (url) => Response.json(url.endsWith('/releases/latest') ? release : { stargazers_count: 100 });
  globalThis.caches = { default: {
    match: async () => cache.value && Response.json(cache.value),
    put: async (_, response) => { cache.value = await response.json(); },
  } };
  globalThis.HTMLRewriter = class {
    on(selector, { element }) {
      element({ setInnerContent: (text) => changes.push([selector, text]), setAttribute: (_, link) => changes.push([selector, link]) });
      return this;
    }
    transform(res) { return res; }
  };
  try {
    const pending = [];
    await worker.fetch(new Request('https://macpowertoys.samhq.app/'),
      { ASSETS: { fetch: async () => new Response('', { headers: { 'Content-Type': 'text/html' } }) } }, { waitUntil(p) { pending.push(p); } });
    await Promise.all(pending);
  } finally { globalThis.fetch = real; }
  return changes;
}

test('a finished release sets the version and the download', async () => {
  const cache = {};
  const old = { ...DMG, name: 'MacPowerToys-9.9.8.dmg', browser_download_url: DMG.browser_download_url.replaceAll('9.9.9', '9.9.8') };
  assert.deepEqual(await rewritten({ tag_name: 'v9.9.9', assets: [old, DMG] }, cache), pair);
  assert.deepEqual(await rewritten(null, cache), pair);
});

for (const [reason, asset] of Object.entries({
  name: { name: 'other.dmg' },
  repository: { browser_download_url: DMG.browser_download_url.replace('samhqapp', 'other') },
  tag: { browser_download_url: DMG.browser_download_url.replace('v9.9.9', 'v9.9.8') },
  filename: { browser_download_url: DMG.browser_download_url + '.zip' },
  pending: { state: 'starter' }, empty: { size: 0 }, invalid: { size: '1' },
})) {
  test('rejects a bad ' + reason + ' on GitHub and in cache', async () => {
    const dmg = { ...DMG, ...asset };
    const release = { tag_name: 'v9.9.9', assets: [dmg] };
    assert.deepEqual(await rewritten(release), [pair[2]]);
    assert.deepEqual(await rewritten(null, { value: { tag: release.tag_name, dmg, stars: '100' } }), [pair[2]]);
  });
}

test('rejects an unprefixed tag and legacy cache entries', async () => {
  assert.deepEqual(await rewritten({ tag_name: '9.9.9', assets: [DMG] }), [pair[2]]);
  assert.deepEqual(await rewritten(null, { value: { version: '9.9.9' } }), []);
  assert.deepEqual(await rewritten(null, { value: { version: '9.9.8', dmg: DMG.browser_download_url } }), []);
});

test('a release without its download changes neither', async () => {
  assert.deepEqual(await rewritten({ tag_name: 'v9.9.9', assets: [] }), [['[data-stars]', '100']]);
});
