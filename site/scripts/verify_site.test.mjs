// Breaks a copy of the site in memory, one defect at a time, and expects verify_site.mjs to name it.
// usage: node --test site/scripts/verify_site.test.mjs
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { contrast, loadSite, verify } from './verify_site.mjs';

const site = loadSite();

test('the site has no errors', () => assert.deepEqual(verify(site).errors, []));

test('contrast matches the WCAG reference values', () => {
  assert.equal(contrast([0, 0, 0], [255, 255, 255]).toFixed(1), '21.0');
  assert.equal(contrast([119, 119, 119], [255, 255, 255]).toFixed(2), '4.48');
});

const CASES = [
  ['skip link', 'ruler.html', '<a class="skip" href="#main">Skip to content</a>', '', /does not skip to <main>/],
  ['landmark', 'awake.html', /<(\/?)main/g, '<$1div', /0 <main> landmarks/],
  ['alt text', 'ruler.html', /(<figure><img[^>]*) alt="[^"]*"/, '$1', /no alt on/],
  ['button name', 'index.html', 'aria-label="Menu"', '', /<button> m-b has no accessible name/],
  ['label mismatch', 'terms.html', '<a class="gh-cta"', '<a class="gh-cta" aria-label="Source code"', /but shows/],
  ['zoom block', 'terms.html', 'initial-scale=1', 'initial-scale=1, maximum-scale=1', /blocks zoom/],
  ['page link', 'index.html', 'href="/privacy"', 'href="/privacies"', /broken link \/privacies/],
  ['input label', 'index.html', '<label for="rs-n">', '<label>', /rs-n has no accessible name/],
  ['phone picture', 'index.html', 'srcset="/assets/home/awake/on_phone.webp"', 'srcset="/assets/home/awake/on_phones.webp"', /broken link .*on_phones/],
  ['film picture', 'index.html', 'poster="/assets/home/notes_film.jpg"', 'poster="/assets/home/notes_films.jpg"', /broken link .*films\.jpg/],
  ['anchor link', 'awake.html', 'href="/#tools"', 'href="/#tool"', /no id for \/#tool/],
  ['README anchor', 'terms.html', 'macpowertoys#credits', 'macpowertoys#credit', /README.md has no anchor/],
  ['JSON-LD syntax', 'ruler.html', '"@graph":[', '"@graph":[,', /JSON-LD does not parse/],
  ['JSON-LD field', 'ruler.html', '"priceCurrency":"USD",', '', /Offer has no priceCurrency/],
  ['text contrast', 'site.css', '--muted:#cdcdd3', '--muted:#a1a1aa', /\.lead: contrast is 2\.8/],
  ['focus fill', 'site.css', 'background:var(--ink)!important', 'background:#606060!important', /focus-visible fill: contrast/],
  ['small screen', 'site.css', '.brew code{min-width:0;overflow:hidden;text-overflow:ellipsis;', '.brew code{', /\.brew: nowrap text cannot shrink/],
  ['script syntax', 'site.js', '(function () {', '(function () {{', /site\.js: /],
  ['module syntax', 'home/nav.js', 'export const mount', 'export const const mount', /home\/nav\.js: SyntaxError/],
  ['module import', 'home/ruler.js', "'./mac.js'", "'./macs.js'", /home\/ruler\.js: broken link \/home\/macs\.js/],
  ['picture in a script', 'home/color.js', 'color/cove.webp', 'color/coves.webp', /broken link .*coves/],
  ['home page contrast', 'home/base.css', '--soft: #c4c2ca', '--soft: #a4a2aa', /home\/base\.css dd: contrast is/],
  ['home page focus', 'home/base.css', '.dl:is(:hover, :focus-visible)', '.dl:is(:hover)', /keyboard focus does not/],
];

for (const [name, file, from, to, expected] of CASES) {
  test(`finds a broken ${name}`, () => {
    const before = site.files.get(file).toString('utf8').replaceAll('\r\n', '\n'), after = before.replace(from, to);
    assert.notEqual(after, before, 'the test did not change the file');
    const { errors } = verify({ ...site, files: new Map(site.files).set(file, Buffer.from(after)) });
    assert.match(errors.join('\n'), expected);
  });
}

test('finds a file over its size limit and a file nothing uses', () => {
  const files = new Map(site.files).set('assets/extra.webp', Buffer.alloc(800 * 1024));
  const report = verify({ ...site, files }).errors.join('\n');
  assert.match(report, /800 KB is over the 750 KB limit/);
  assert.match(report, /no page, stylesheet or script uses this file/);
});
