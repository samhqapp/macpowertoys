// A Mac desktop with live HTML windows (mac.js) that go to places by key, and the strip of window groups at the left edge.
// The screen has its own size in points (VW wide) and is shown smaller with CSS zoom, so the text is drawn sharp at its final size.
// A window that goes from place to place on the desktop takes MOVE ms and ends exactly there. To and from the strip it flies with a spring that has no bounce.
// A new target starts from where the window is, so a move can be interrupted at any moment.
import { browser, viewer, terminal, mail, notes, photos, calendar, menubar } from './mac.js';
import { editor } from './mac_editor.js';
import { recipe } from './window_recipe.js';

// Share of the free space beside the strip: x, y, width, height. "Wide" is 1660 px on a 2560 px display, as in the app.
// own: the app has no default keys for this place. The keys here are only an example of what a person can record.
const WIDE = .69;
export const PLACES = {
  left: { name: 'Left half', keys: ['ctrl', 'opt', 'cmd', 'left'], at: [0, 0, .5, 1] },
  right: { name: 'Right half', keys: ['ctrl', 'opt', 'cmd', 'right'], at: [.5, 0, .5, 1] },
  tl: { name: 'Top left', keys: ['ctrl', 'opt', 'up'], at: [0, 0, .5, .5] },
  tr: { name: 'Top right', keys: ['ctrl', 'opt', 'right'], at: [.5, 0, .5, .5] },
  bl: { name: 'Bottom left', keys: ['ctrl', 'opt', 'left'], at: [0, .5, .5, .5] },
  br: { name: 'Bottom right', keys: ['ctrl', 'opt', 'down'], at: [.5, .5, .5, .5] },
  max: { name: 'Maximize', keys: ['ctrl', 'opt', 'cmd', 'up'], at: [0, 0, 1, 1] },
  first: { name: 'First third', keys: ['ctrl', 'opt', '1'], own: true, at: [0, 0, 1 / 3, 1] },
  mid: { name: 'Center third', keys: ['ctrl', 'opt', '2'], own: true, at: [1 / 3, 0, 1 / 3, 1] },
  last: { name: 'Last third', keys: ['ctrl', 'opt', '3'], own: true, at: [2 / 3, 0, 1 / 3, 1] },
  two: { name: 'Two thirds', keys: ['ctrl', 'opt', '4'], own: true, at: [0, 0, 2 / 3, 1] },
  wl: { name: 'Wide left', keys: ['ctrl', 'cmd', 'left'], at: [0, 0, WIDE, 1] },
  wr: { name: 'Wide right', keys: ['ctrl', 'cmd', 'right'], at: [1 - WIDE, 0, WIDE, 1] },
  center: { name: 'Center half', keys: ['ctrl', 'cmd', 'up'], at: [.25, .2, .5, .6] },
};
// It is always Wednesday, June 10, 2026, 9:41 AM here, as in the Ruler film: the mails, notes, photos and the terminal log carry times of that morning.

// name: app, icon, window, first place on a large screen, first place on a phone
const WINS = {
  browser: ['Safari', 'a_safari.webp', () => browser({ url: 'longtable.example', page: recipe }),[.05, .05, .64, .78], [.04, .04, .78, .6]],
  editor: ['Code', 'a_code.svg', () => editor({ value: 48 }), [.3, .15, .62, .76], [.18, .34, .78, .6]],
  viewer: ['Preview', 'a_preview.webp', () => viewer(), [.55, .42, .4, .53]],
  terminal: ['Terminal', 'a_terminal.webp', () => terminal(), [.03, .5, .42, .44]],
  mail: ['Mail', 'a_mail.webp', () => mail(), [.05, .09, .6, .78], [.04, .08, .8, .7]],
  notes: ['Notes', 'a_notes.svg', () => notes(), [WIDE, 0, 1 - WIDE, 1], [.46, 0, .54, 1]],
  photos: ['Photos', 'a_photos.webp', () => photos(), [.09, .07, .82, .84], [.06, .08, .88, .8]],
  calendar: ['Calendar', 'a_calendar.webp', () => calendar(), [.08, .06, .82, .86], [.05, .08, .9, .82]],
};
// The first window of a group is in front.
const GROUPS = { site: ['browser', 'editor', 'viewer', 'terminal'], mail: ['mail', 'notes'], photos: ['photos'], calendar: ['calendar'] };
const names = Object.keys(WINS), IMG = '/assets/home/window/';

// The numbers of the strip in the app: slot 82 px, turn 34 degrees, one camera at the middle of the screen.
const TILT = 34, CAMERA = 661, SLOT = 82, GAP = 16, EDGE = 17, BACK = 8, WIDEST = 128, BAND = 148;
const MOVE = 230, glide = (p) => 1 - (1 - p ** 1.35) ** 3;
export const calm = matchMedia('(prefers-reduced-motion: reduce)');
export const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const range = (v, a, b) => Math.min(b, Math.max(a, v));
const POINTER = '<svg class="wc-p" viewBox="0 0 24 32" width="24" height="32" aria-hidden="true"><path d="M3 2.500v21.300l5-4.700 3.300 7.700 4.100-1.700-3.300-7.600h6.900z" fill="#000" stroke="#fff" stroke-width="1.600" stroke-linejoin="round"/></svg>';

export function desk(box) {
  let groups = [], slots = [], active = 'site', phone = false, S = 1, W = 0, H = 0, K = 1, A = {}, cam = 0, q = 1, z = 20, raf = 0, last = 0, dead = false, held = null;
  box.classList.add('wc');
  box.innerHTML = `<div class="wc-in">${menubar({ menus: ['File', 'Edit', 'View', 'Window', 'Help'] })}<div class="wc-wins"></div><div class="wc-strip"></div></div>${POINTER}`;
  const inner = box.querySelector('.wc-in'), bar = box.querySelector('.mw-menubar'), title = bar.querySelector('b'), layer = box.querySelector('.wc-wins'), strip = box.querySelector('.wc-strip'), arrow = box.querySelector('.wc-p');
  bar.querySelector('.mw-batt').insertAdjacentHTML('beforebegin', '<i class="wc-g"></i>');
  const node = Object.fromEntries(names.map((n) => {
    const el = document.createElement('div'); el.className = 'wc-w'; el.setAttribute('aria-hidden', 'true'); el.innerHTML = WINS[n][2]() + '<i class="wc-d"></i>'; layer.append(el);
    return [n, { n, el, win: el.firstElementChild, dim: el.lastElementChild, at: WINS[n][3], c: null, v: { x: 0, y: 0, w: 0, h: 0, s: 0, r: 0, d: 0 }, to: null, w: 0, h: 0, k: 1 }];
  }));
  const home = (n) => (phone && WINS[n][4]) || WINS[n][3];
  const byId = (id) => groups.find((g) => g.id === id), groupOf = (n) => groups.find((g) => g.wins.includes(n)), used = () => groups.flatMap((g) => g.wins);
  const deal = () => { groups = Object.entries(GROUPS).map(([id, wins]) => ({ id, wins: wins.filter((n) => !phone || WINS[n][4]) })); };

  const snap = (v) => Math.round(v * q) / q;                  // whole pixels of the real screen
  const slotY = (i) => cam - (slots.length * SLOT + (slots.length - 1) * GAP) * K / 2 + i * (SLOT + GAP) * K;
  const measure = () => {
    const bw = box.clientWidth, bh = box.clientHeight; W = bw >= 1100 ? 1440 : bw >= 900 ? 1240 : bw >= 560 ? 1040 : 840;
    S = bw / W; H = bh / S; q = S * devicePixelRatio; K = phone ? 1.2 : 1.3;
    const top = snap(phone ? 52 : 30), band = snap(BAND * K); A = { x: band, y: top, w: W - band, h: H - top }; cam = top + A.h / 2;
    inner.style.cssText = `width:${W}px;height:${H}px;zoom:${S}`; box.classList.toggle('slim', phone);
  };

  // Where a window belongs right now: in its place on the desktop, or small and turned in its slot of the strip.
  const target = (n) => {
    const g = groupOf(n), i = slots.indexOf(g.id), [fx, fy, fw, fh] = node[n].at, x = snap(A.x + fx * A.w), y = snap(A.y + fy * A.h), w = snap(A.x + (fx + fw) * A.w) - x, h = snap(A.y + (fy + fh) * A.h) - y;
    if (i < 0) return { x, y, w, h, s: 1, r: 0, d: 0 };
    const small = (ww, hh) => Math.min(SLOT * K / hh, WIDEST * K / ww), depth = Math.min(2, g.wins.indexOf(n)), f = node[g.wins[0]].at, s = small(w, h) * .94 ** depth;
    const front = f[3] * A.h * small(f[2] * A.w, f[3] * A.h);
    return { x: (EDGE + BACK * depth) * K, y: slotY(i) + (SLOT * K + front) / 2 - h * s - BACK * .75 * K * depth, w, h, s, r: TILT, d: depth ? .34 : .06 };
  };
  const paint = (m) => {
    const c = m.c, st = m.el.style, slot = m.to || c; let { x, y, w, h } = c;
    // Near the size of the strip the window is laid out at its size in the strip (zoom k) and only turned. A large one that is shrunk by its transform gets steps on its edges.
    const k = h * c.s < SLOT * K * 1.7 ? (slot.r ? slot.s : m.k) : 1; if (k !== m.k) { m.k = k; st.zoom = k; m.el.classList.toggle('small', k < 1); }
    if (Math.abs(c.r) < .02 && Math.abs(c.s - 1) < .0005) {   // on the desktop both edges lie on whole pixels, so no edge trembles while the size changes
      const x1 = snap(x + w), y1 = snap(y + h); x = snap(x); y = snap(y); w = x1 - x; h = y1 - y; st.transform = `translate(${x}px,${y}px)`;
    } else { const a = cam - y; st.transform = `translate(${x / k}px,${(y + a) / k}px) perspective(${CAMERA * K / k}px) rotateY(${c.r}deg) translate(0,${-a / k}px) scale(${c.s / k})`; }
    if (w !== m.w || h !== m.h) { m.w = w; m.h = h; st.width = w + 'px'; st.height = h + 'px'; }
    m.dim.style.opacity = c.d;
  };
  const rest = (m) => { const g = groupOf(m.n); m.el.classList.toggle('gone', slots.includes(g.id) && g.wins.indexOf(m.n) > 2); };

  const tick = (t) => {
    raf = 0; const dt = Math.min(.034, (t - last) / 1000 || .016), steps = Math.ceil(dt / .004), h = dt / steps; last = t; let busy = false;
    for (const m of Object.values(node)) {
      if (!m.to) continue; let far = 0;
      if (m.from) {
        const p = range((t - m.t0) / MOVE, 0, 1), e = glide(p); far = 1 - p;
        for (const key in m.v) m.c[key] = m.from[key] + (m.to[key] - m.from[key]) * e;
      } else for (const key in m.v) {
        for (let i = 0; i < steps; i++) { m.v[key] += (230 * (m.to[key] - m.c[key]) - 30.4 * m.v[key]) * h; m.c[key] += m.v[key] * h; }
        const unit = 'xywh'.includes(key) ? 1 : key === 'r' ? 20 : 500; far = Math.max(far, Math.abs(m.to[key] - m.c[key]) * unit, Math.abs(m.v[key]) * unit * .05);
      }
      if (m.from ? !far : far < .35) { m.c = m.to; m.to = m.from = null; for (const key in m.v) m.v[key] = 0; paint(m); rest(m); } else { paint(m); busy = true; }
    }
    if (busy && !dead) raf = requestAnimationFrame(tick);
  };
  const send = (list) => {
    for (const n of list) { const m = node[n], to = target(n); m.el.classList.remove('gone'); if (calm.matches) { m.c = to; m.to = null; paint(m); rest(m); continue; }
      m.to = to; const flat = !to.r && Math.abs(m.c.r) < .02 && Math.abs(m.c.s - 1) < .0005;
      m.from = flat ? { ...m.c } : null; m.t0 = performance.now(); if (flat) for (const key in m.v) m.v[key] = 0;
    }
    if (!raf && !dead) { last = performance.now(); raf = requestAnimationFrame(tick); }
  };

  // The buttons of the strip. The pictures under them are the real windows; a button adds the icon of the app in front.
  const cards = () => {
    const had = [...strip.children].indexOf(document.activeElement);
    strip.replaceChildren(...slots.map((id, i) => {
      const b = document.createElement('button'), wins = byId(id).wins; b._id = id; b.type = 'button'; b.className = 'wc-c';
      b.setAttribute('aria-label', 'Show ' + wins.map((n) => WINS[n][0]).join(', ')); b.style.cssText = `left:0;top:${slotY(i) - GAP * K / 2}px;width:${BAND * K}px;height:${(SLOT + GAP) * K}px;--k:${K}`;
      b.innerHTML = `<img width="34" height="34" src="${IMG}${WINS[wins[0]][1]}" alt="" draggable="false">`; return b;
    }));
    if (had >= 0) strip.children[had]?.focus({ preventScroll: true });
  };
  const light = (id) => names.forEach((n) => node[n].el.classList.toggle('lit', !!id && groupOf(n)?.id === id && id !== active));
  // Which window is in front: the colors of the lights, the shadow and the name in the menu bar follow at once. All others look inactive, also those in the strip.
  const say = () => { const front = byId(active).wins[0]; title.textContent = WINS[front][0]; for (const n of used()) node[n].win.classList.toggle('mw-off', n !== front); };
  const raise = (n) => { const g = groupOf(n); g.wins = [n, ...g.wins.filter((x) => x !== n)]; node[n].el.style.zIndex = ++z; say(); };

  const layout = () => {
    if (!box.clientWidth) return; const was = [W, H].join(), small = box.clientWidth < 560;
    if (small !== phone || !groups.length) { phone = small; active = 'site'; deal(); slots = Object.keys(GROUPS).slice(1); for (const n of names) { node[n].at = home(n); node[n].el.hidden = !used().includes(n); } }
    measure(); if (was === [W, H].join()) return;
    cards(); for (const n of used()) { const m = node[n]; m.c = target(n); m.to = null; for (const key in m.v) m.v[key] = 0; paint(m); rest(m); }
  };

  // fresh: the windows of the group come back to where they were at the start.
  const go = (id, fresh = false) => {
    const i = slots.indexOf(id); if (i < 0) return; const out = active; slots[i] = out; active = id; light();
    if (fresh) byId(id).wins.forEach((n) => { node[n].at = home(n); });
    cards(); [...byId(id).wins].reverse().forEach(raise); send([...byId(id).wins, ...byId(out).wins]);
  };
  const join = (n, id) => {                                   // the group a window leaves must keep at least one window
    const from = groupOf(n), g = byId(id); if (!g || from === g || from.wins.length < 2) return false;
    from.wins = from.wins.filter((x) => x !== n); g.wins.push(n); node[n].at = home(n); node[n].el.style.zIndex = 1; cards(); send(g.wins); say(); return true;
  };
  const place = (key) => { const n = byId(active).wins[0]; node[n].at = PLACES[key].at; send([n]); };
  // After a visitor has moved windows to other groups, the film needs its own groups again.
  const reset = () => { const before = groups.map((g) => [...g.wins].sort().join()).join('|'), old = Object.fromEntries(groups.map((g) => [g.id, g.wins])); deal(); if (before !== groups.map((g) => [...g.wins].sort().join()).join('|')) { names.forEach((n) => { node[n].at = home(n); }); for (const g of groups) if (g.id === active) [...g.wins].reverse().forEach(raise); cards(); send(used()); say(); } else for (const g of groups) g.wins = old[g.id]; };

  // The visitor's mouse: drag a window, or drop it on a group.
  const spot = (e) => { const r = box.getBoundingClientRect(); return [(e.clientX - r.left) / S, (e.clientY - r.top) / S]; };
  const cardAt = ([x, y]) => (x < BAND * K ? slots.find((_, i) => y > slotY(i) - GAP * K / 2 && y < slotY(i) + (SLOT + GAP / 2) * K) : null);
  const click = (e) => { const c = e.target.closest('.wc-c'); if (c) go(c._id); };
  const down = (e) => {
    const el = e.target.closest('.wc-w'); if (!el || e.button || e.pointerType === 'touch') return; const m = Object.values(node).find((x) => x.el === el); if (groupOf(m.n).id !== active) return;
    e.preventDefault(); raise(m.n); if (m.to) return; held = { m, from: spot(e), x: m.c.x, y: m.c.y, moved: false }; box.setPointerCapture(e.pointerId);
  };
  const move = (e) => {
    if (!held) return; const { m } = held, p = spot(e), dx = p[0] - held.from[0], dy = p[1] - held.from[1]; if (!held.moved && Math.hypot(dx, dy) < 4) return; held.moved = true;
    m.c = { ...m.c, x: held.x + dx, y: Math.max(A.y, held.y + dy) }; paint(m); light(cardAt(p));
  };
  const up = (e) => {
    if (!held) return; const { m, moved } = held; held = null; light(); if (!moved) return; const id = cardAt(spot(e)); if (id && join(m.n, id)) return;
    const x = range(m.c.x, A.x + 60 - m.c.w, W - 60), y = range(m.c.y, A.y, H - 50); m.at = [(x - A.x) / A.w, (y - A.y) / A.h, m.at[2], m.at[3]]; send([m.n]);
  };
  const over = (e) => light(e.target.closest('.wc-c')?._id), out = () => light();
  box.addEventListener('click', click); box.addEventListener('pointerdown', down); box.addEventListener('pointermove', move); box.addEventListener('pointerup', up); box.addEventListener('pointercancel', up);
  strip.addEventListener('pointerover', over); strip.addEventListener('pointerout', out); strip.addEventListener('focusin', (e) => { if (e.target.matches(':focus-visible')) over(e); }); strip.addEventListener('focusout', out);

  layout(); [...slots, active].forEach((id) => [...byId(id).wins].reverse().forEach(raise)); const watch = new ResizeObserver(layout); watch.observe(box);
  return {
    go, place, raise, reset, light, get active() { return active; }, get phone() { return phone; }, has: (n) => byId(active).wins.includes(n),
    // The window is in front and already belongs in that place.
    in: (n, key) => byId(active).wins[0] === n && node[n].at === PLACES[key].at,
    arrow: (on) => arrow.classList.toggle('on', on),
    // The pointer of the film. x and y are shares of the screen; an id means the picture of that group.
    aim(to, ms) { const [x, y] = typeof to === 'string' ? [(EDGE + 52) * K, slotY(slots.indexOf(to)) + SLOT * K * .5] : [to[0] * W, to[1] * H]; arrow.style.transitionDuration = `${ms}ms, .25s`; arrow.style.transform = `translate(${x * S}px,${y * S}px)`; },
    stop() { dead = true; cancelAnimationFrame(raf); watch.disconnect(); },
  };
}
