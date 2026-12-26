// Accessibility, link, JSON-LD, small-screen and file-size checks for site/public. No dependencies, no browser.
// usage: node site/scripts/verify_site.mjs
// It reads the source files only. Layout, tab order and screen reader output still need a look in a browser.
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, posix, relative, sep } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { Script } from 'node:vm';

const SITE = 'https://macpowertoys.samhq.app';
const REPO = 'https://github.com/samhqapp/macpowertoys';
const ELSEWHERE = new Set(['/patchnotes']); // Served by the shared website, not from this folder.
const BUDGET_KB = { webp: 750, png: 60, svg: 10, html: 40, css: 25, js: 20 };

// The lightest colors that text can sit on, measured from rendered pages at 11 screen sizes from 320 to 3440 px wide.
// Measure again after a change to .bg in site.css or to the wallpaper.
const PAGE = [87, 86, 89];
const CARD = [30, 30, 33]; // The top of a tool tile, #1e1e21.
const WHITE = [255, 255, 255];

const HERE = dirname(fileURLToPath(import.meta.url));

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

// ---- CSS: flat rules, with the @media condition that wraps each one ----

function cssRules(css) {
  const rules = [];
  const read = (body, media) => {
    let i = 0;
    while (i < body.length) {
      const open = body.indexOf('{', i);
      if (open < 0) return;
      let end = open + 1;
      for (let depth = 1; depth && end < body.length; end++) depth += { '{': 1, '}': -1 }[body[end]] ?? 0;
      const head = clean(body.slice(i, open)), inner = body.slice(open + 1, end - 1);
      if (/^@media/.test(head)) read(inner, head);
      else if (!head.startsWith('@')) rules.push({ media, selectors: head.split(/,(?![^(]*\))/).map(clean), props: declarations(inner) });
      i = end;
    }
  };
  read(css.replace(/\/\*[\s\S]*?\*\//g, ''), '');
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
  checkCss(css, add);

  for (const name of names.filter((n) => n.endsWith('.js'))) {
    const source = text(name);
    try { new Script(source, { filename: name }); } catch (e) { add(name, e.message); }
    // bento.js builds image paths from icon file names and capture folder names.
    if (name !== 'bento.js') continue;
    for (const m of source.matchAll(/'([\w-]+\.webp)'/g)) resolve(name, `/assets/tools/${m[1]}`);
    for (const m of source.matchAll(/\['[^']+', '([\w-]+)'\]/g)) resolve(name, `/assets/captures/${m[1]}/still@2x.webp`);
  }

  for (const [name, bytes] of files) {
    const limit = BUDGET_KB[posix.extname(name).slice(1)];
    if (limit && bytes.length > limit * 1024) add(name, `${Math.ceil(bytes.length / 1024)} KB is over the ${limit} KB limit`);
    if (name.startsWith('assets/') && !used.has(name)) add(name, 'no page, stylesheet or script uses this file');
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
      if (!label && !visible) add(name, `${what} has no accessible name`);
      if (label && !label.toLowerCase().includes(visible.toLowerCase())) add(name, `${what} is labeled "${label}" but shows "${visible}"`);
    }
    if (n.tag === 'th' && !a.scope) add(name, 'a table header has no scope');
    if (n.tag === 'link' && a.rel === 'canonical') continue;
    for (const ref of [a.href, a.src]) if (ref !== undefined && !/^(mailto|data):/.test(ref)) resolve(name, ref);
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
  const tile = rules.find((r) => r.selectors.includes('.bento') && !r.media)?.props ?? {};
  const color = (value = '') => hexColor(value.replace(/^var\((--[\w-]+)\)$/, (_, v) => vars[v] ?? tile[v] ?? ''));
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
      const back = r.name === 'mid.css' ? CARD : pill ? mix(WHITE, icon ? 0.06 : 0.1, PAGE) : PAGE;
      need(`${r.name} ${s}`, front, back, icon ? 3 : 4.5);
    }
  }
  // Under the pointer a tile gets up to 22% of its tint and 5% of white. #f9d98c, the ruler tile, is the lightest tint.
  const lit = rules.find((r) => r.selectors.includes('.t:hover') && r.props['--sub'])?.props['--sub'] ?? tile['--sub'];
  if (lit) need('mid.css .t:hover', color(lit), mix(WHITE, 0.05, mix([249, 217, 140], 0.22, CARD)), 4.5);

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

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { errors, pages, files } = verify(loadSite());
  console.log(errors.length ? errors.join('\n') : `site verified: ${pages} pages, ${files} files, 0 errors`);
  process.exitCode = errors.length ? 1 : 0;
}
