// Helpers of the comparison (look: compare.css).
import { FEATURES, US, RIVALS, SETS } from './compare_data.js';
import { PERF } from './compare_performance.js';
export { FEATURES, US, RIVALS, SETS };

const NONE = ['unlisted', 'Not listed'], WORD = { yes: 'Yes', part: 'Partly', no: 'No', unlisted: '' };
const app = (id) => RIVALS.find((r) => r.id === id);
const cell = (a, f) => a.cells[f] || NONE;
export const nick = (a) => a.short || a.name;
// The first amount in the price, for small headers: "$15 one time with ..." gives "$15". The full words are always in the price row.
export const amount = (a) => a.tag || /^(Free|\$[\d.]+)/.exec(a.price)?.[0] || 'Not listed';
// The exact price words in two tones: "$35 one time" and then the conditions.
const brief = (a) => a.price.split(/;|,| with | on | for | plus /)[0];
export const price = (a) => { const b = brief(a), rest = a.price.slice(b.length).replace(/^[;, ]+/, ''); return `<span class="pr"><b>${b}</b>${rest ? ` <small>${rest}</small>` : ''}</span>`; };
// LOOSE icons are not a rounded square: a dark tile gives them the shape of the others. PALE icons are mostly white: they get darker.
const LOOSE = ['amphetamine', 'googledrive', 'macmousefix', 'protoys'], PALE = ['vorssaint', 'sip', 'textsniper', 'lungo', 'keepingyouawake'];
export const icon = (a, size) => `<img${LOOSE.includes(a.id) ? ' class="loose"' : PALE.includes(a.id) ? ' class="pale"' : ''} src="${a === US ? '/assets/home/app.webp' : `/assets/home/compare/${a.id}.webp`}" width="${size}" height="${size}" alt="" draggable="false" loading="lazy">`;
const NOTE = `Facts about the other apps come from their makers' own pages, December 2026. "Not listed" means that those pages do not mention it. Design is our own rating. Performance is our summary of public reports and measurements. Click a performance value to see why. Tools is our count of the separate tools on those pages. Prices are US prices without tax. <a href="/powertoys-for-mac">See&nbsp;MacPowerToys next to Microsoft PowerToys</a>.`;

const svg = (body) => `<svg class="ic" viewBox="0 0 16 16" aria-hidden="true">${body}</svg>`;
const MARK = {
  yes: svg('<path d="m3 8.6 3.2 3.2L13 4.8"/>'),
  part: svg('<circle cx="8" cy="8" r="5"/><path d="M8 3a5 5 0 0 0 0 10z" fill="currentColor" stroke="none"/>'),
  no: svg('<path d="m4.2 4.2 7.6 7.6M11.8 4.2l-7.6 7.6"/>'),
  unlisted: '',
};
export const words = (a, f) => { const [s, t] = cell(a, f); return `<span class="v ${s}">${MARK[s]}<span>${WORD[s] ? `<span class="vh">${WORD[s]}: </span>` : ''}${t}</span></span>`; };
export const dots = (a) => `<span class="rate"><span class="vh">${a.design * 2} of 10</span>${Array.from({ length: 10 }, (_, i) => `<i${i < a.design * 2 ? ' class="on"' : ''}></i>`).join('')}</span>`;
// The words open a small box with the reason and its source (tips).
export const speed = (a) => { const [s, t] = PERF[a.id]; return `<button type="button" class="v ${s} why" data-why="${a.id}" aria-haspopup="dialog">${MARK[s]}<span>${WORD[s] && a !== US ? `<span class="vh">${WORD[s]}: </span>` : ''}<u>${t}</u></span></button>`; };
// One box for the whole table. The browser closes it on Escape and on a click outside; it also closes when the page or the table scrolls.
export const tips = (root) => {
  const tip = Object.assign(document.createElement('div'), { className: 'c2-tip', popover: 'auto' }); root.append(tip);
  const shut = () => tip.matches(':popover-open') && tip.hidePopover();
  const open = (e) => {
    const b = e.target.closest('.why'); if (!b || b.closest('[data-drag]')) return; // the click that ends a drag opens nothing
    const [, , why, link, name] = PERF[b.dataset.why], a = b.dataset.why === 'us' ? US : app(b.dataset.why);
    tip.innerHTML = `<b>${a.name}</b><p>${why}</p>${link ? `<a href="${link}" target="_blank" rel="noopener">${name}</a>` : ''}`; tip.showPopover({ source: b });
    const r = b.getBoundingClientRect(), w = tip.offsetWidth, h = tip.offsetHeight, below = r.bottom + 8;
    tip.style.left = Math.max(12, Math.min(r.left, document.documentElement.clientWidth - w - 12)) + 'px'; tip.style.top = (below + h > innerHeight - 12 ? Math.max(12, r.top - h - 8) : below) + 'px';
  };
  root.addEventListener('click', open); addEventListener('scroll', shut, { passive: true, capture: true }); addEventListener('resize', shut);
  return () => { root.removeEventListener('click', open); removeEventListener('scroll', shut, { capture: true }); removeEventListener('resize', shut); tip.remove(); };
};
export const count = (a) => `<b class="num">${a.count}</b>`;
export const ARROWS = `<button type="button" aria-label="Show earlier apps">${svg('<path d="M10 3 5 8l5 5"/>')}</button><button type="button" aria-label="Show more apps">${svg('<path d="m6 3 5 5-5 5"/>')}</button>`;

const cleanup = () => { const all = []; return { add: (f) => all.push(f), on: (t, e, f, o) => { t.addEventListener(e, f, o); all.push(() => t.removeEventListener(e, f, o)); }, stop: () => all.splice(0).forEach((f) => f()) }; };

// Draws now and after every change of the set. draw(apps, life, set) gets a fresh "life" whose listeners end before the next drawing.
// set.use(n) shows another set.
export const start = (root, draw) => {
  const life = cleanup(); let part = cleanup(), no = 1;
  const note = root.querySelector('.cnote'); if (note) note.innerHTML = NOTE;
  const go = () => { part.stop(); part = cleanup(); draw(SETS[no - 1].ids.map(app), part, { no, use: (n) => { no = n; go(); } }); };
  // Sticky headers stand right under the page's top bar.
  const under = () => root.style.setProperty('--bar', Math.max(0, Math.round(document.querySelector('.nv').getBoundingClientRect().bottom)) + 'px');
  life.on(window, 'resize', under);
  under(); go();
  return () => { part.stop(); life.stop(); root.style.removeProperty('--bar'); };
};

// Sideways scrolling: arrows, mouse drag, and a header strip that follows. The state is in data-start and data-end on the box.
export const slide = (life, { box, body, head, nav, step }) => {
  const calm = matchMedia('(prefers-reduced-motion: reduce)').matches, [back, next] = nav ? nav.querySelectorAll('button') : [];
  const see = () => {
    const x = body.scrollLeft, max = body.scrollWidth - body.clientWidth; if (head) head.scrollLeft = x;
    box.toggleAttribute('data-start', x < 2); box.toggleAttribute('data-end', x > max - 2);
    if (nav) { back.disabled = x < 2; next.disabled = x > max - 2; }
  };
  const go = (d) => { const s = step(), n = Math.max(1, Math.floor(body.clientWidth / s) - 1); body.scrollTo({ left: (Math.round(body.scrollLeft / s) + d * Math.min(3, n)) * s, behavior: calm ? 'auto' : 'smooth' }); };
  if (nav) { life.on(back, 'click', () => go(-1)); life.on(next, 'click', () => go(1)); }
  life.on(body, 'scroll', see, { passive: true });
  if (head) life.on(head, 'wheel', (e) => { if (Math.abs(e.deltaX) > Math.abs(e.deltaY)) { e.preventDefault(); body.scrollLeft += e.deltaX; } }, { passive: false });
  let from = null;
  for (const t of [body, head].filter(Boolean)) {
    life.on(t, 'pointerdown', (e) => { if (e.pointerType === 'mouse' && e.button === 0 && !e.target.closest('a, button:not(.why)')) { e.preventDefault(); from = [e.clientX, body.scrollLeft, body.scrollWidth - body.clientWidth]; } });
  }
  life.on(window, 'pointermove', (e) => { if (!from) return; const d = e.clientX - from[0]; if (Math.abs(d) > 3) { box.setAttribute('data-drag', ''); box.setAttribute('data-pulled', ''); const to = from[1] - d, over = to - Math.max(0, Math.min(from[2], to)); body.scrollLeft = to; box.style.setProperty('--pull', `${Math.max(-48, Math.min(48, -over / 3))}px`); } });
  const drop = () => { if (!from) return; from = null; box.removeAttribute('data-pulled'); box.style.removeProperty('--pull'); if (!box.hasAttribute('data-drag')) return; const s = step(); body.scrollTo({ left: Math.round(body.scrollLeft / s) * s, behavior: calm ? 'auto' : 'smooth' }); setTimeout(() => box.removeAttribute('data-drag'), 320); };
  life.on(window, 'pointerup', drop); life.on(window, 'pointercancel', drop);
  const size = new ResizeObserver(see); size.observe(body); life.add(() => size.disconnect()); see();
};

// Marks the box while its header is stuck under the bar. --over is the space above the header that the header's own color must fill,
// so that no rows show around a top bar that floats.
export const stuck = (life, box, head) => {
  const see = () => { const top = parseFloat(getComputedStyle(head).top) || 0, r = box.getBoundingClientRect(); box.toggleAttribute('data-stuck', r.top < top - 1 && r.bottom > top + 1); box.style.setProperty('--over', Math.max(0, Math.min(top, top - r.top)) + 'px'); };
  life.on(window, 'scroll', see, { passive: true }); see();
};
