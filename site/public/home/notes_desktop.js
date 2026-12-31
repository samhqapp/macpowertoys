// The desktop of the Notes part: the tabs at the screen edge, the notes, and three small still pictures. Uses $, $$, calm, el and clamp from page.js.
import { D, TINTS, SHEETS, note } from './notes_note.js';

const APPLE = '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M12.152 6.896c-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701"/></svg>';
const catPic = '<u class="nx-cat"><i></i></u>';

/* A picture of another app's window. Drag it anywhere on the desktop. */
const windowPic = () => el('picture', '', `<source type="image/avif" srcset="${D}browser.avif"><img class="nx-win wait" src="${D}browser.webp" width="1644" height="1084" alt="A browser window with a page about a walk around a lake" loading="lazy" draggable="false">`);

/* The desktop. o: edge, at (0 to 1 along the edge, or one value for each edge), open (the number of a note). */
export const desktop = (box, o = {}) => {
  const stop = new AbortController(), S = { signal: stop.signal };
  box.classList.add('nx'); Object.assign(box.dataset, { edge: o.edge || 'top', size: o.size || 'm' }); const start = (v) => o.at?.[v] ?? .5; let along = start(box.dataset.edge);
  {
    const m = el('div', 'nx-mb', `<span>${APPLE}<b>Finder</b><i>File</i><i>Edit</i><i>View</i><i>Go</i><i>Window</i><i>Help</i></span><span><svg viewBox="0 0 28 14" aria-hidden="true"><rect x=".6" y="1.6" width="23" height="10.8" rx="3.4" fill="none" stroke="currentColor" stroke-opacity=".55" stroke-width="1"/><rect x="2.2" y="3.2" width="16" height="7.6" rx="2" fill="currentColor"/><path d="M25 5.2c.9.3 1.5 1 1.5 1.8s-.6 1.5-1.5 1.8z" fill="currentColor" fill-opacity=".6"/></svg><svg class="w" viewBox="0 0 18 14" aria-hidden="true"><path d="M1.2 5.2a11.2 11.2 0 0 1 15.6 0M4 8.1a7.2 7.2 0 0 1 10 0" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"/><path d="M9 13 6.7 10.7a3.3 3.3 0 0 1 4.6 0z" fill="currentColor"/></svg><time></time></span>`); m.setAttribute('aria-hidden', 'true'); box.append(m);
    const tick = () => { $('time', m).textContent = new Date().toLocaleString('en-US', { weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }).replace(/,/g, '').replace(' at ', ' '); }; tick(); const t = setInterval(tick, 10000); stop.signal.addEventListener('abort', () => clearInterval(t));
  }
  const strip = box.appendChild(el('div', 'nx-tabs')), host = box.appendChild(el('div', 'nx-host')); strip.setAttribute('role', 'group'); strip.setAttribute('aria-label', 'Notes');
  const N = SHEETS.map((s) => Object.assign(note(s), { open: false, pinned: false, x: 0, y: 0 })), subs = new Set(), small = matchMedia('(max-width: 760px)');
  let cur = 0, z = 1, moving = false;
  const tabs = N.map((n, i) => { const b = el('button', 'nx-tab', `<span>${n.name}</span>`); b.type = 'button'; b.style.setProperty('--t', TINTS[n.tint][0]); strip.append(b); return b; });
  const say = () => { for (const f of subs) f(); };
  const mark = () => tabs.forEach((b, i) => b.setAttribute('aria-expanded', N[i].open));
  const put = (n) => { if (n.pinned) n.e.style.setProperty('--max', box.clientHeight - 58 + 'px'); n.x = clamp(n.x, 10, Math.max(10, box.clientWidth - n.e.offsetWidth - 10)); n.y = clamp(n.y, 10, Math.max(10, box.clientHeight - n.e.offsetHeight - 10)); n.e.style.left = n.x + 'px'; n.e.style.top = n.y + 'px'; };   // a note stays whole on the desktop, also when it grows
  const rel = (e) => { const a = e.getBoundingClientRect(), b = box.getBoundingClientRect(); return { x: a.left - b.left, y: a.top - b.top, w: a.width, h: a.height }; };
  const side = () => box.dataset.edge === 'left' || box.dataset.edge === 'right';
  const layStrip = () => { strip.style.setProperty('--o', along); const s = rel(strip), top = box.dataset.edge === 'top'; $$('.nx-mb > span', box).forEach((g) => { const m = rel(g); g.classList.toggle('under', top && s.x < m.x + m.w + 8 && s.x + s.w > m.x - 8); }); };   // tabs that come over the menus hide them
  const home = (n) => {
    const W = box.clientWidth, H = box.clientHeight, w = n.e.offsetWidth, mid = (len, all) => along * (all - len) + len / 2, gap = 14, deep = side() ? Math.max(...tabs.map((b) => b.firstChild.offsetWidth + (small.matches ? 18 : 28))) : small.matches ? 40 : 34;
    n.e.style.setProperty('--max', H - deep - gap * 2 + 'px'); const h = n.e.offsetHeight;
    if (side()) { n.y = clamp(mid(strip.offsetHeight, H) - h / 2, 44, Math.max(44, H - h - 16)); n.x = box.dataset.edge === 'left' ? deep + gap : W - deep - gap - w; }
    else { n.x = clamp(mid(strip.offsetWidth, W) - w / 2, 16, Math.max(16, W - w - 16)); n.y = box.dataset.edge === 'top' ? deep + gap : H - deep - gap - h; }
    put(n);
  };
  const front = (n) => { cur = N.indexOf(n); n.e.style.zIndex = ++z; };
  const close = (n, now) => { if (!n.open) return; n.open = false; pin(n, false); if (now || calm) n.e.remove(); else { n.e.classList.add('bye'); setTimeout(() => { if (!n.open) n.e.remove(); }, 170); } };
  const pin = (n, on) => { n.pinned = on; const b = $('.nx-pin', n.e); b.setAttribute('aria-pressed', on); b.textContent = on ? 'Pinned' : 'Pin'; };
  const show = (i, at) => {
    const n = N[i]; N.forEach((m) => { if (m !== n && !m.pinned) close(m, true); });
    if (!n.open) { n.open = true; n.e.classList.remove('bye', 'nx-open'); host.append(n.e); }
    if (at) { const w = n.e.offsetWidth; n.x = at[0] < 0 ? box.clientWidth + at[0] - w : at[0] <= 1 ? at[0] * (box.clientWidth - w) : at[0]; n.y = at[1]; put(n); pin(n, true); } else if (!n.pinned) home(n);
    front(n); const t = rel(tabs[i]); n.e.style.transformOrigin = `${t.x + t.w / 2 - n.x}px ${t.y + t.h / 2 - n.y}px`; n.e.offsetWidth; n.e.classList.add('nx-open'); mark(); say();                 // it grows out of its tab
  };
  const hide = () => { const any = N.some((n) => n.open && !n.pinned); N.forEach((n) => !n.pinned && close(n)); if (any) { mark(); say(); } };
  const again = () => { N.forEach((n) => { if (n.open) n.pinned ? put(n) : home(n); }); say(); };
  const glide = (run) => { const was = rel(strip), open = N.filter((n) => n.open); open.forEach((n) => { n.e.classList.remove('nx-open'); n.e.classList.add('glide'); }); run(); layStrip(); again(); const now = rel(strip); if (!calm) strip.animate([{ transform: `translate(${was.x + was.w / 2 - now.x - now.w / 2}px, ${was.y + was.h / 2 - now.y - now.h / 2}px)`, opacity: .4 }, { transform: 'none', opacity: 1 }], { duration: 300, easing: 'cubic-bezier(.2, .8, .2, 1)' }); setTimeout(() => { open.forEach((n) => n.e.classList.remove('glide')); say(); }, 340); };

  /* Tabs: move the pointer to a tab to open its note, or drag the tabs to another edge. */
  let hover = 0, grab = null, skip = false;
  tabs.forEach((b, i) => {
    b.addEventListener('pointerenter', (e) => { if (e.pointerType !== 'mouse' || moving || e.buttons) return; clearTimeout(hover); hover = setTimeout(() => { if (!N[i].open) show(i); }, 70); });
    b.addEventListener('pointerleave', () => clearTimeout(hover));
    b.addEventListener('click', () => { if (skip) return; clearTimeout(hover); show(i); });
    b.addEventListener('keydown', (e) => { const d = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key]; if (!d) return; e.preventDefault(); const k = (i + d + tabs.length) % tabs.length; tabs[k].focus({ preventScroll: true }); show(k); });
  });
  strip.addEventListener('pointerdown', (e) => { if (e.button) return; skip = false; grab = [e.clientX, e.clientY, e.pointerId]; });
  addEventListener('pointermove', (e) => {
    if (!grab || e.pointerId !== grab[2]) return; if (!e.buttons) return drop();                       // the button came up outside the window
    if (!moving && Math.hypot(e.clientX - grab[0], e.clientY - grab[1]) < 8) return;
    if (!moving) { moving = true; clearTimeout(hover); box.classList.add('drag'); }
    const b = box.getBoundingClientRect(), x = clamp(e.clientX - b.left, 0, b.width), y = clamp(e.clientY - b.top, 0, b.height), d = { top: y, bottom: b.height - y, left: x, right: b.width - x }, near = Object.keys(d).reduce((a, k) => (d[k] < d[a] - (k === box.dataset.edge ? 0 : 6) ? k : a), box.dataset.edge);
    const v = near === 'left' || near === 'right', set = () => { box.dataset.edge = near; const len = v ? strip.offsetHeight : strip.offsetWidth, L = v ? b.height : b.width; along = L > len ? clamp(((v ? y : x) - len / 2) / (L - len), 0, 1) : .5; };
    if (near !== box.dataset.edge) glide(set); else { set(); layStrip(); again(); }
  }, S);
  const drop = () => { if (!grab) return; grab = null; if (moving) { moving = false; skip = true; setTimeout(() => { skip = false; }, 0); box.classList.remove('drag'); say(); } };
  addEventListener('pointerup', drop, S); addEventListener('pointercancel', drop, S);

  /* Notes: move one by its header, pin it, close it with a click on the desktop. */
  N.forEach((n) => {
    const h = $('header', n.e); let from = null;
    n.e.addEventListener('pointerdown', () => { if (cur !== N.indexOf(n) || +n.e.style.zIndex < z) { front(n); say(); } });
    n.e.addEventListener('focusin', () => { if (cur !== N.indexOf(n)) { front(n); say(); } });
    h.addEventListener('pointerdown', (e) => { if (e.button || e.target.closest('button')) return; e.preventDefault(); document.activeElement?.blur?.(); h.setPointerCapture(e.pointerId); from = [e.clientX - n.x, e.clientY - n.y]; n.e.classList.add('held'); });
    h.addEventListener('pointermove', (e) => { if (!from) return; const x = e.clientX - from[0], y = e.clientY - from[1]; if (!n.pinned && Math.hypot(x - n.x, y - n.y) < 3) return; if (!n.pinned) pin(n, true); n.x = x; n.y = y; put(n); say(); });
    h.addEventListener('lostpointercapture', () => { from = null; n.e.classList.remove('held'); });
    $('.nx-pin', n.e).addEventListener('click', () => { pin(n, !n.pinned); say(); });
  });
  box.addEventListener('click', (e) => { if (!skip && !e.target.closest('.nx-note, .nx-tabs, .nx-float, .nx-more')) hide(); });
  box.addEventListener('keydown', (e) => { if (e.key === 'Escape') { hide(); tabs[cur].focus({ preventScroll: true }); } });

  const api = {
    box, strip, N, tabs, show, hide, say, rel, pin, on: (f) => { subs.add(f); f(); }, signal: stop.signal, stop: () => stop.abort(),
    get cur() { return N[cur]; }, get edge() { return box.dataset.edge; }, get opened() { return N.filter((n) => n.open); },
    edge_(v, at = start(v)) { if (v === box.dataset.edge && at === along) return; glide(() => { box.dataset.edge = v; along = at; }); },
    look(v) { box.classList.toggle('dark', v === 'dark'); say(); }, tuck(on) { box.classList.toggle('tuck', on); again(); }, size(v) { box.dataset.size = v; again(); },
    tint(t) { N[cur].color(t); tabs[cur].style.setProperty('--t', TINTS[t][0]); say(); },
  };
  layStrip(); new ResizeObserver(() => { layStrip(); again(); }).observe(box);
  const grow = new ResizeObserver((list) => { list.forEach(({ target }) => { const n = N.find((m) => m.e === target); if (n.open) put(n); }); say(); }); N.forEach((n) => grow.observe(n.e));
  [].concat(o.open ?? []).forEach((i) => (Array.isArray(i) ? show(i[0], i[1]) : show(i)));
  return api;
};

/* Small still pictures of one feature, made from the same notes, tabs and wallpaper. */
export const tile = (t) => {
  t.inert = true; t.setAttribute('aria-hidden', 'true'); t.classList.add('nx', 'nx-tile'); t.dataset.size = 'm'; const add = (i, x, y, w, lines) => { const n = note([SHEETS[i][0], SHEETS[i][1], lines || SHEETS[i][2]]).e; Object.assign(n.style, { left: x, top: y, width: w || '' }); t.append(n); return n; };
  const tabs = (list, edge = 'top', on) => { t.dataset.edge = edge; const s = el('div', 'nx-tabs', list.map((i) => `<button type="button" class="nx-tab" tabindex="-1" aria-expanded="${i === on}" style="--t:${TINTS[SHEETS[i][1]][0]}"><span>${SHEETS[i][0]}</span></button>`).join('')); t.append(s); return s; };
  switch (t.dataset.tile) {
    case 'pin': { t.append(windowPic()); const n = add(2, 'calc(100% - 252px)', '46px', '232px', SHEETS[2][2].slice(3)); $('.nx-pin', n).textContent = 'Pinned'; $('.nx-pin', n).setAttribute('aria-pressed', 'true'); break; }
    case 'cat': tabs([0, 1, 2], 'top', 0).firstChild.insertAdjacentHTML('beforeend', catPic); add(0, 'max(92px, 100% - 280px)', '56px', 'min(260px, 100% - 104px)', SHEETS[0][2].slice(0, 3)); break;
    case 'photo': add(2, 'calc(50% - 124px)', '15px', '248px', [SHEETS[2][2][0], ['i']]); break;
  }
};
