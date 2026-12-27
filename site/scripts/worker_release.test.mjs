// The version and the download on the page come from one release, or both stay as they are in the HTML.
// usage: node --test site/scripts/worker_release.test.mjs
import assert from 'node:assert/strict';
import { test } from 'node:test';
import worker from '../worker/src/index.js';

const DMG = { name: 'MacPowerToys-9.9.9.dmg', browser_download_url: 'https://github.com/samhqapp/macpowertoys/releases/download/v9.9.9/MacPowerToys-9.9.9.dmg' };

async function rewritten(release) {
  const changes = [], real = globalThis.fetch;
  globalThis.fetch = async (url) => Response.json(url.endsWith('/releases/latest') ? release : { stargazers_count: 100 });
  globalThis.caches = { default: { match: async () => undefined, put: async () => {} } };
  globalThis.HTMLRewriter = class {
    on(selector, { element }) {
      element({ setInnerContent: (text) => changes.push([selector, text]), setAttribute: (_, link) => changes.push([selector, link]) });
      return this;
    }
    transform(res) { return res; }
  };
  try {
    await worker.fetch(new Request('https://macpowertoys.samhq.app/'),
      { ASSETS: { fetch: async () => new Response('', { headers: { 'Content-Type': 'text/html' } }) } }, { waitUntil() {} });
  } finally { globalThis.fetch = real; }
  return changes;
}

test('a finished release sets the version and the download', async () => {
  assert.deepEqual(await rewritten({ tag_name: 'v9.9.9', assets: [DMG] }),
    [['[data-version]', '9.9.9'], ['a[data-download]', DMG.browser_download_url], ['[data-stars]', '100']]);
});

test('a release without its download changes neither', async () => {
  assert.deepEqual(await rewritten({ tag_name: 'v9.9.9', assets: [] }), [['[data-stars]', '100']]);
});
