// Accessibility, link, JSON-LD, small-screen and file-size checks for site/public. No dependencies, no browser.
// usage: node site/scripts/verify_site.mjs
// It reads the source files only. Layout, tab order and screen reader output still need a look in a browser.
import { spawnSync } from 'node:child_process';
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, posix, relative, sep } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { Script } from 'node:vm';

const SITE = 'https://macpowertoys.samhq.app';
const REPO = 'https://github.com/samhqapp/macpowertoys';
const ELSEWHERE = new Set(['/patchnotes']); // Served by the shared website, not from this folder.
const BUDGET_KB = { webp: 750, png: 60, jpg: 150, svg: 10, mp4: 1500, html: 40, css: 25, js: 20 };
// The home page holds the text of eight tools and its search data. The launch film loads only when it plays.
// Color Picker reads its colors from single pixels of the photo, and a smaller file changes them.
const BUDGET_KB_OF = { 'index.html': 60, 'assets/home/notes_film.mp4': 15000, 'assets/home/color/cove.webp': 820 };

// The lightest colors that text can sit on, measured from rendered pages at 11 screen sizes from 320 to 3440 px wide.
// Measure again after a change to .bg in site.css or to the wallpaper.
const PAGE = [87, 86, 89];
const WHITE = [255, 255, 255];
// The home page (home/*.css) lies on another wallpaper. This is its lightest 20 px area in the color it starts with, at 7 screen sizes from 320 to 3440 px.
// While the hero shows Input Control, the page turns green and that area is [24, 100, 76]: --soft then has 4.0:1 there.
const HOME = [130, 47, 81];
// These sheets draw app windows and desktops, pictures of other apps with their own colors, so the page colors do not apply.
const DRAWN = new Set(['mac', 'mac_apps', 'keys', 'notes', 'color', 'ruler', 'text', 'window'].map((n) => `home/${n}.css`));

const HERE = dirname(fileURLToPath(import.meta.url));

// Below 4.5:1 as designed: the quiet "Not listed" in the comparison has 3.3:1.
const KNOWN = new Set(['.part.p-compare .unlisted']);

export function loadSite(root = join(HERE, '..', 'public')) {
  const files = new Map();
  for (const entry of readdirSync(root, { recursive: true, withFileTypes: true })) {
    if (!entry.isFile()) continue;
    const full = join(entry.parentPath, entry.name);
    files.set(relative(root, full).split(sep).join('/'), readFileSync(full));
  }
  return { files, readme: readFileSync(join(root, '..', '..', 'README.md'), 'utf8') };
}

// ---- HTML: a small tree, enough for the hand-written pages of this site ----

const VOID = new Set(['area', 'base', 'br', 'col', 'hr', 'img', 'input', 'link', 'meta', 'source', 'wbr']);
const TOKEN = /<!--[\s\S]*?-->|<!doctype[^>]*>|<(\/?)([a-z][\w-]*)((?:"[^"]*"|'[^']*'|[^"'>])*)>|[^<]+|</gi;
const ATTR = /([^\s=\/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|(\S+)))?/g;

const ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', nbsp: ' ' };
const decode = (s) => s.replace(/&(amp|lt|gt|quot|nbsp);/g, (_, name) => ENTITIES[name]);

function parse(html, error) {
  const root = { tag: '#root', attrs: {}, children: [] };
  let at = root, match;
  TOKEN.lastIndex = 0;
  while ((match = TOKEN.exec(html))) {
    const [text, close, name, rawAttrs] = match;
    if (!name) {
      if (!text.startsWith('<!')) at.children.push({ text: decode(text) });
      continue;
    }
    const tag = name.toLowerCase();
    if (close) {
      if (at.tag === tag) at = at.parent;
      else error(`</${tag}> closes <${at.tag}>`);
      continue;
    }
    const attrs = {};
    for (const a of rawAttrs.matchAll(ATTR)) attrs[a[1].toLowerCase()] = decode(a[2] ?? a[3] ?? a[4] ?? '');
    const node = { tag, attrs, children: [], parent: at };
    at.children.push(node);
    if (tag === 'script' || tag === 'style') {
      const end = html.indexOf(`</${tag}>`, TOKEN.lastIndex);
      if (end < 0) return error(`<${tag}> never closes`), root;
      node.children.push({ text: html.slice(TOKEN.lastIndex, end) });
      TOKEN.lastIndex = end + tag.length + 3;
    } else if (!VOID.has(tag) && !/\/\s*$/.test(rawAttrs)) at = node;
  }
  if (at !== root) error(`<${at.tag}> never closes`);
  return root;
}

const walk = (node) => [node, ...(node.children ?? []).flatMap(walk)].filter((n) => n.tag);
const hidden = (n) => !!n?.tag && (n.attrs['aria-hidden'] === 'true' || hidden(n.parent));
const focusable = (n) => (n.tag === 'a' && 'href' in n.attrs) || 'tabindex' in n.attrs ||
  (['button', 'input', 'select', 'textarea'].includes(n.tag) && !('disabled' in n.attrs));
const clean = (s) => s.replace(/\s+/g, ' ').trim();

function textOf(node) {
  if (node.text !== undefined) return node.text;
  if (node.attrs['aria-hidden'] === 'true' || node.tag === 'svg') return '';
  if (node.tag === 'img') return node.attrs.alt ?? '';
  return node.children.map(textOf).join('');
}

// ---- CSS: every rule with its full selectors and the @media condition that wraps it. A nested rule gets the selector of its parent. ----

function cssRules(css) {
  const rules = [];
  const read = (body, media, parents, rule) => {
    let i = 0;
    while (i < body.length) {
      // The next thing is a declaration (it ends at ";") or a block (it starts at "{"). Text in brackets, such as url(data:...), counts as one piece.
      let at = i;
      for (let depth = 0; at < body.length && (depth || !';{'.includes(body[at])); at++) depth += { '(': 1, ')': -1 }[body[at]] ?? 0;
      if (body[at] !== '{') {
        if (rule) Object.assign(rule.props, declarations(body.slice(i, at)));
        i = at + 1;
        continue;
      }
      let end = at + 1;
      for (let depth = 1; depth && end < body.length; end++) depth += { '{': 1, '}': -1 }[body[end]] ?? 0;
      const head = clean(body.slice(i, at)), inner = body.slice(at + 1, end - 1);
      if (/^@(media|container|supports)/.test(head)) read(inner, head, parents, null);
      else if (!head.startsWith('@')) {
        const own = head.split(/,(?![^(]*\))/).map(clean);
        const selectors = !parents ? own : parents.flatMap((p) => own.map((s) => (s.includes('&') ? s.replaceAll('&', p) : `${p} ${s}`)));
        const next = { media, selectors, props: {} };
        rules.push(next);
        read(inner, media, selectors, next);
      }
      i = end;
    }
  };
  read(css.replace(/\/\*[\s\S]*?\*\//g, ''), '', null, null);
  return rules;
}

function declarations(body) {
  const props = {};
  for (const part of body.split(/;(?![^(]*\))/)) {
    const colon = part.indexOf(':');
    if (colon > 0) props[part.slice(0, colon).trim()] = part.slice(colon + 1).replace('!important', '').trim();
  }
  return props;
}

function hexColor(value) {
  const hex = /^#([0-9a-f]{3}|[0-9a-f]{6})$/i.exec(value)?.[1];
  return hex && (hex.length === 3 ? [...hex].map((c) => c + c) : hex.match(/../g)).map((c) => parseInt(c, 16));
}
const mix = (top, alpha, under) => under.map((v, i) => top[i] * alpha + v * (1 - alpha));
const linear = (v) => ((v /= 255) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
const light = (rgb) => 0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2]);
export function contrast(a, b) {
  const [hi, lo] = [light(a), light(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
}

// A classic script is parsed here. A module needs a Node process, so each text is checked once.
const parsed = new Map();
function syntaxError(source, name) {
  if (!/^(import|export) /m.test(source)) {
    try { new Script(source, { filename: name }); return ''; } catch (e) { return e.message; }
  }
  if (!parsed.has(source)) {
    const { status, stderr } = spawnSync(process.execPath, ['--input-type=module', '--check'], { input: source, encoding: 'utf8' });
    parsed.set(source, status ? /^\w*Error: .*$/m.exec(stderr)?.[0] ?? 'does not parse' : '');
  }
  return parsed.get(source);
}

// ---- The checks ----

export function verify({ files, readme }) {
  const errors = [];
  const add = (where, message) => errors.push(`${where}: ${message}`);
  const text = (name) => files.get(name).toString('utf8');
  const names = [...files.keys()];
  const used = new Set();

  const pages = new Map();
  for (const name of names.filter((n) => n.endsWith('.html'))) {
    const nodes = walk(parse(text(name), (message) => add(name, message)));
    pages.set(name, { nodes, ids: nodes.map((n) => n.attrs.id).filter(Boolean) });
  }

  // A link or file reference must reach a page, an id on that page, or a file.
  function resolve(from, ref) {
    const url = new URL(ref, `${SITE}/${from === 'index.html' ? '' : from}`);
    if (url.href.startsWith(`${REPO}#`)) {
      const id = url.hash.slice(1);
      const headings = [...readme.matchAll(/^#+ (.+)$/gm)].map((m) => m[1].toLowerCase().replace(/[^\w\- ]/g, '').replace(/ /g, '-'));
      if (!readme.includes(`id="${id}"`) && !headings.includes(id)) add(from, `README.md has no anchor for ${ref}`);
      return;
    }
    if (url.origin !== SITE || ELSEWHERE.has(url.pathname)) return;
    const path = decodeURIComponent(url.pathname).slice(1);
    const page = path === '' ? 'index.html' : pages.has(`${path}.html`) ? `${path}.html` : pages.has(path) ? path : null;
    if (!page) {
      if (files.has(path)) used.add(path);
      else add(from, `broken link ${ref}`);
    } else if (url.hash && !pages.get(page).ids.includes(url.hash.slice(1))) add(from, `no id for ${ref}`);
  }

  for (const [name, page] of pages) checkPage(name, page, add, resolve);

  const css = names.filter((n) => n.endsWith('.css')).flatMap((name) => {
    for (const m of text(name).matchAll(/url\(\s*["']?([^"')]+)/g)) if (!/^(data:|#)/.test(m[1])) resolve(name, m[1]);
    return cssRules(text(name)).map((rule) => ({ ...rule, name }));
  });
  checkCss(css.filter((r) => !r.name.startsWith('home/')), add);
  checkHomeCss(css.filter((r) => r.name.startsWith('home/')), add);

  for (const name of names.filter((n) => n.endsWith('.js'))) {
    const source = text(name);
    const problem = syntaxError(source, name);
    if (problem) add(name, problem);
    for (const m of source.matchAll(/['"`(](\/(?:home|assets)\/[\w./-]+\.\w+)['"`)]/g)) resolve(name, m[1]);
    for (const m of source.matchAll(/(?:from |import\()'\.\/([\w-]+\.js)'/g)) resolve(name, `/home/${m[1]}`);
  }
  // home.js starts one script for each part of the home page.
  const starter = files.has('home/home.js') ? text('home/home.js') : '';
  for (const m of (/PARTS = \[([^\]]*)\]/.exec(starter)?.[1] ?? '').matchAll(/'(\w+)'/g)) resolve('home/home.js', `/home/${m[1]}.js`);
  // Scripts that build a picture path name the folder and the file apart: "/assets/home/mac/" with 'c_lake' or `p_${n}`.
  const scripts = names.filter((n) => /^home\/.*\.js$/.test(n)).map(text);
  for (const name of names.filter((n) => n.startsWith('assets/home/') && !used.has(n))) {
    const base = posix.basename(name), stem = posix.basename(name, posix.extname(name));
    const listed = (word) => scripts.some((s) => [`'${word}'`, `"${word}"`, `\n  ${word}: {`, `}${word}`].some((p) => s.includes(p)));
    const folder = scripts.some((s) => s.includes(`/${posix.dirname(name)}/`));
    if (folder && (listed(base) || listed(stem) || scripts.some((s) => s.includes(`\`${stem.replace(/\d+$/, '')}\${(i`)))) used.add(name);
    // `/assets/home/ruler/print_${name}.webp` with 'dunes'
    for (const s of scripts) for (const [, before, after] of s.matchAll(/\/(assets\/home\/[\w/]*)\$\{[\w.]+\}([\w.]+)/g))
      if (name.startsWith(before) && name.endsWith(after) && listed(name.slice(before.length, -after.length))) used.add(name);
  }
  // A script can work out the width in a name: "receipt_1050.avif" is a size of "receipt.avif". `pictures.mjs --check` finds a size that is left over.
  for (const name of names) if (used.has(name.replace(/_\d+\.avif$/, '.avif'))) used.add(name);
  // The README of the repository shows some of the pictures.
  for (const m of readme.matchAll(/site\/public\/(assets\/[\w./@-]+)/g)) if (files.has(m[1])) used.add(m[1]);

  for (const [name, bytes] of files) {
    const limit = BUDGET_KB_OF[name] ?? BUDGET_KB[posix.extname(name).slice(1)];
    if (limit && bytes.length > limit * 1024) add(name, `${Math.ceil(bytes.length / 1024)} KB is over the ${limit} KB limit`);
    if (/^(assets|home)\//.test(name) && !name.endsWith('.txt') && !used.has(name)) add(name, 'no page, stylesheet or script uses this file');
  }
  return { errors, pages: pages.size, files: files.size };
}

function checkPage(name, { nodes, ids }, add, resolve) {
  const all = (tag) => nodes.filter((n) => n.tag === tag);
  const meta = (key) => all('meta').find((n) => n.attrs.name === key)?.attrs.content ?? '';

  if (!all('html')[0]?.attrs.lang) add(name, '<html> has no lang');
  if (!clean(textOf(all('title')[0] ?? { text: '' }))) add(name, 'no <title>');
  if (!meta('viewport').includes('width=device-width')) add(name, 'the viewport does not follow the device width');
  if (/user-scalable\s*=\s*(no|0)|maximum-scale/.test(meta('viewport'))) add(name, 'the viewport blocks zoom');
  for (const id of new Set(ids.filter((id, i) => ids.indexOf(id) !== i))) add(name, `two elements share the id ${id}`);

  // Landmarks, and a skip link as the first stop of the Tab key.
  if (all('main').length !== 1) add(name, `${all('main').length} <main> landmarks, expected 1`);
  if (!all('header').length) add(name, 'no <header> landmark');
  if (name !== '404.html' && !all('footer').length) add(name, 'no <footer> landmark');
  const labels = all('nav').map((n) => n.attrs['aria-label']);
  if (labels.some((l) => !l) || new Set(labels).size !== labels.length) add(name, 'every <nav> needs its own aria-label');
  const first = nodes.find(focusable), target = all('main')[0]?.attrs.id;
  if (!target || first?.attrs.href !== `#${target}`) add(name, 'the first link does not skip to <main>');
  if (all('h1').length !== 1) add(name, `${all('h1').length} <h1> headings, expected 1`);

  for (const n of nodes) {
    const a = n.attrs, what = `<${n.tag}> ${a.href ?? a.id ?? a.class ?? ''}`.trim();
    if (n.tag === 'img' && !('alt' in a)) add(name, `no alt on ${a.src}`);
    if (n.tag === 'img' && !(a.width && a.height)) add(name, `no width and height on ${a.src}`);
    if (Number(a.tabindex) > 0) add(name, `${what} has a positive tabindex`);
    if ('onclick' in a && !focusable(n)) add(name, `${what} takes a click but no keyboard focus`);
    if (focusable(n)) {
      const visible = clean(textOf({ ...n, attrs: {} })), label = clean(a['aria-label'] ?? '');
      if (hidden(n)) add(name, `${what} takes focus inside aria-hidden`);
      const tag = all('label').find((l) => a.id && l.attrs.for === a.id);
      if (!label && !visible && !(tag && clean(textOf(tag)))) add(name, `${what} has no accessible name`);
      if (label && !label.toLowerCase().includes(visible.toLowerCase())) add(name, `${what} is labeled "${label}" but shows "${visible}"`);
    }
    if (n.tag === 'th' && !a.scope) add(name, 'a table header has no scope');
    if (n.tag === 'link' && a.rel === 'canonical') continue;
    for (const ref of [a.href, a.src, a.poster, ...(a.srcset ?? '').split(',').map((s) => s.trim().split(/\s+/)[0] || undefined)]) if (ref !== undefined && !/^(mailto|data):/.test(ref)) resolve(name, ref);
    if (n.tag === 'script' && a.type === 'application/ld+json') checkSchema(name, n.children[0].text, add, resolve);
  }
}

const NEEDS = {
  SoftwareApplication: ['name', 'operatingSystem', 'applicationCategory', 'offers'],
  Offer: ['price', 'priceCurrency'],
  BreadcrumbList: ['itemListElement'],
  ListItem: ['position', 'name', 'item'],
  FAQPage: ['mainEntity'],
  Question: ['name', 'acceptedAnswer'],
  Answer: ['text'],
};

function checkSchema(name, source, add, resolve) {
  let data;
  try { data = JSON.parse(source); } catch (e) { return add(name, `JSON-LD does not parse: ${e.message}`); }
  if (data['@context'] !== 'https://schema.org') add(name, 'JSON-LD has no schema.org context');
  const visit = (value, top) => {
    if (typeof value === 'string') { if (value.startsWith(SITE)) resolve(name, value); return; }
    if (Array.isArray(value)) return value.forEach((v) => visit(v));
    if (!value || typeof value !== 'object') return;
    const type = value['@type'];
    if (!type && !(top && value['@graph'])) add(name, 'a JSON-LD object has no @type');
    for (const field of NEEDS[type] ?? []) if (value[field] === undefined || value[field] === '') add(name, `JSON-LD ${type} has no ${field}`);
    if (type === 'BreadcrumbList' && value.itemListElement?.some((item, i) => item.position !== i + 1)) add(name, 'breadcrumb positions are out of order');
    Object.values(value).forEach((v) => visit(v));
  };
  visit(data, true);
}

function checkCss(rules, add) {
  const vars = {};
  for (const r of rules) if (r.selectors.includes(':root') && !r.media) Object.assign(vars, r.props);
  const color = (value = '') => hexColor(value.replace(/^var\((--[\w-]+)\)$/, (_, v) => vars[v] ?? ''));
  const need = (where, front, back, ratio) => {
    const got = contrast(front, back);
    if (got < ratio) add(where, `contrast is ${got.toFixed(2)}:1, needs ${ratio}:1`);
  };

  // Text needs 4.5:1 and an icon 3:1 on the lightest spot behind it.
  for (const r of rules) {
    const front = color(r.props.color);
    if (!front) continue;
    for (const s of r.selectors) {
      if (/:focus-visible/.test(s)) continue; // checked below, on its own fill
      const icon = /button|\.ok$/.test(s), pill = /\.(brew|cmd|gh-cta)\b/.test(s);
      const back = pill ? mix(WHITE, icon ? 0.06 : 0.1, PAGE) : PAGE;
      need(`${r.name} ${s}`, front, back, icon ? 3 : 4.5);
    }
  }

  // Keyboard focus shows as a fill, so the fill must stand out from the page and keep its own text readable.
  for (const tag of ['a', 'button']) {
    const rule = rules.find((r) => !r.media && r.selectors.includes(`${tag}:focus-visible`));
    const fill = color(rule?.props.background ?? rule?.props['background-color']), front = color(rule?.props.color);
    if (!fill || !front) { add('site.css', `${tag}:focus-visible needs a solid background and a text color`); continue; }
    need(`site.css ${tag}:focus-visible fill`, fill, PAGE, 3);
    need(`site.css ${tag}:focus-visible text`, front, fill, 4.5);
  }

  // A line that cannot wrap must be able to shrink, or it pushes a phone page wider than the screen.
  const shrinks = (p) => p.overflow === 'hidden' && (p['text-overflow'] === 'ellipsis' || p.width === '1px');
  for (const r of rules.filter((x) => x.props['white-space'] === 'nowrap')) {
    for (const s of r.selectors) {
      if (s === '.word') continue; // The decorative footer wordmark is sized from the screen width.
      const ok = shrinks(r.props) || rules.some((x) => shrinks(x.props) && x.selectors.some((y) => y.startsWith(`${s} `)));
      if (!ok) add(`${r.name} ${s}`, 'nowrap text cannot shrink on a small screen');
    }
  }
}

// The home page: text on the wallpaper or on its own solid fill, and a fill for the keyboard wherever the pointer gets one.
function checkHomeCss(rules, add) {
  const vars = {};
  for (const r of rules) if (r.selectors.includes(':root') && !r.media) Object.assign(vars, r.props);
  const color = (value = '') => hexColor(value.replace(/^var\((--[\w-]+)\)$/, (_, v) => vars[v] ?? ''));
  for (const r of rules) {
    const front = color(r.props.color), own = r.props.background ?? r.props['background-color'];
    // Dark text lies on a fill in a tool color. That fill, a mix and a picture need a look in the browser.
    const card = rules.find((x) => hexColor(x.props.background) && x.selectors.some((s) => r.selectors[0].startsWith(`${s} `)));
    const back = own !== undefined ? color(own) : card ? color(card.props.background) : /--on\b/.test(r.props.color) ? null : HOME;
    if (!DRAWN.has(r.name) && !KNOWN.has(r.selectors[0]) && front && back) {
      // An icon, and the large plus sign of a headline, need 3:1.
      const got = contrast(front, back), ratio = /\.(ic|pi|plus)\b/.test(r.selectors[0]) ? 3 : 4.5;
      if (got < ratio) add(`${r.name} ${r.selectors[0]}`, `contrast is ${got.toFixed(2)}:1, needs ${ratio}:1`);
    }
    for (const s of r.selectors) if (own && /:hover/.test(s) && !/:focus/.test(s)) {
      const twins = [':focus-visible', ':focus'].map((f) => s.replace(':hover', f));
      if (!rules.some((x) => x.selectors.some((y) => twins.includes(y)))) add(`${r.name} ${s}`, 'the pointer gets a fill, but keyboard focus does not');
    }
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { errors, pages, files } = verify(loadSite());
  console.log(errors.length ? errors.join('\n') : `site verified: ${pages} pages, ${files} files, 0 errors`);
  process.exitCode = errors.length ? 1 : 0;
}
