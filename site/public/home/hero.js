// The hero: the film, the list of tools and the picture that takes the shape of each tool. Uses $, $$, calm, el and clamp from page.js.

// One spring for every movement. It can change its target at any time and keeps its speed.
const spring = (from, paint, k = 190, c = 24) => {
  let x = [...from], to = [...from], s = from.map(() => 0), raf = 0, last = 0;
  const step = (dt) => { for (let n = 0; n < 4; n++) x.forEach((v, i) => { s[i] += (k * (to[i] - v) - c * s[i]) * dt / 4; x[i] += s[i] * dt / 4; }); };
  const tick = (t) => {
    step(Math.max(.001, Math.min(.034, (t - last) / 1000))); last = t;
    const live = x.some((v, i) => Math.abs(to[i] - v) > .05 || Math.abs(s[i]) > .6);
    if (!live) { x = [...to]; s = s.map(() => 0); }
    raf = live ? requestAnimationFrame(tick) : 0; paint(x);
  };
  return {
    to(v, now) { to = [...v]; if (now || calm) { cancelAnimationFrame(raf); raf = 0; x = [...v]; s = s.map(() => 0); paint(x); } else if (!raf) { last = performance.now(); raf = requestAnimationFrame(tick); } },
    get goal() { return to; }, step, get at() { return x; }, aim(v) { to = [...v]; },
  };
};

/* ---------- Window Control: three groups of windows ---------- */
const GROUPS = [['Trip', '#F3BC55', [['Lake trip', 6, 8, 54, 66], ['Photos', 44, 30, 50, 60, 'pic']]], ['Budget', '#5FCBA8', [['Budget', 5, 10, 56, 74], ['Bank', 52, 22, 42, 56], ['Receipts', 34, 48, 40, 44]]], ['Writing', '#F47C66', [['Draft', 14, 7, 62, 82], ['Sources', 60, 34, 36, 52]]]];
const desk = (box) => {
  let on = 0; const sets = GROUPS.map(([name, color, wins], g) => {
    const b = el('button', 'dg', `<span>${name}</span>`); b.type = 'button'; b.style.setProperty('--g', color); b.setAttribute('aria-label', `Show the group ${name}`); box.append(b);
    b.addEventListener('click', () => { on = g; place(); });
    return { b, wins: wins.map(([title, x, y, w, h, cls]) => { const e = el('div', `dw ${cls || ''}`, `<u><i></i><i></i><i></i>${title}</u>${'<s></s>'.repeat(5)}`); e.style.setProperty('--g', color); box.append(e); const o = { e, home: [x, y, w, h] }; e.addEventListener('pointerdown', () => { const l = sets[g].wins; l.push(l.splice(l.indexOf(o), 1)[0]); place(); }); return o; }) };
  });
  const place = () => {
    const W = box.clientWidth, H = box.clientHeight; if (!W) return;
    const strip = clamp(W * .13, 68, 104), slot = Math.min(112, (H - 40) / 3), top = (H - slot * 3) / 2, [dy, dw, dh] = slot < 80 ? [2, 3, Math.max(9, slot - 38)] : [12, 6, slot - 62];   // on a phone the groups are lower
    sets.forEach(({ b, wins }, g) => {
      Object.assign(b.style, { top: top + g * slot + 'px', height: slot - 8 + 'px', width: strip - 6 + 'px' }); b.setAttribute('aria-pressed', g === on);
      wins.forEach((o, i) => {
        const pad = 10, L = strip + 4, aw = W - L - pad, ah = H - pad * 2, r = o.home;
        const box4 = g === on ? [L + r[0] / 100 * aw, pad + r[1] / 100 * ah, r[2] / 100 * aw, r[3] / 100 * ah] : [(strip - 6) / 2 - 24 + (i - (wins.length - 1) / 2) * 9, top + g * slot + dy + i * dw, 44, dh];
        o.e.classList.toggle('in', g !== on); o.e.style.zIndex = (g === on ? 20 : 41) + i; ['left', 'top', 'width', 'height'].forEach((k, n) => { o.e.style[k] = box4[n] + 'px'; });
      });
    });
  };
  new ResizeObserver(place).observe(box); place();
};
$$('[data-desk]').forEach(desk);

/* ---------- Hero: one picture that takes the shape of each tool ---------- */
{
  const room = $('.room'), main = $('.main'), views = $$('.view'), root = document.documentElement;
  new IntersectionObserver(([entry]) => room.classList.toggle('visible', entry.isIntersecting)).observe(room);
  let id = 'notes', home = [0, 0, 0, 0], late = 0;
  const box = spring(home, ([x, y, w, h]) => { main.style.transform = `translate(${x}px, ${y}px)`; main.style.width = w + 'px'; main.style.height = h + 'px'; }, 150, 20);
  const RIGHT = ['color', 'text', 'input'];                       // these stand in front of a second window
  const size = () => {
    const v = views.find((e) => e.dataset.view === id), { width: W, height: H } = room.getBoundingClientRect(), w0 = +v.dataset.w, h0 = +v.dataset.h; let w = Math.min(w0, W), h = Math.min(h0, H);
    if (id === 'notes') { w = W; h = H; } else if (id !== 'ruler' && id !== 'window') h = Math.min(H, w * h0 / w0);
    Object.assign(v.style, { width: w + 'px', height: h + 'px' });
    const side = RIGHT.includes(id) && innerWidth > 1180;
    home = side ? [W - w, H - h, w, h] : [(W - w) / 2, (H - h) / 2, w, h];
  };
  const open = (next, now) => {
    const same = next === id; id = next; clearTimeout(late);
    $$('.sa').forEach((s) => { const on = s.dataset.tool === id; s.classList.toggle('on', on); $('button', s).setAttribute('aria-pressed', on); if (on) { const c = s.style.getPropertyValue('--c'); main.style.setProperty('--c', c); root.style.setProperty('--dye', c); } });
    $$('.back').forEach((b) => b.classList.toggle('on', b.dataset.for === id));
    const v = views.find((e) => e.dataset.view === id);
    if (!same || now) { v.hidden = false; v.offsetWidth; views.forEach((e) => e.classList.toggle('on', e === v)); late = setTimeout(() => views.forEach((e) => { e.hidden = e !== v; }), calm ? 0 : 200); }
    size(); box.to(home, now);
  };
  // The hero never stands still: the film, then each tool for 4 s, then the film again. A picked tool stays for 8 s after the last touch, then the film comes back. A film that the visitor paused stays paused.
  const film = $('.film', room), video = $('video', film), IDS = views.map((v) => v.dataset.view); let turn = 0;
  const later = (next, ms) => { clearTimeout(turn); turn = setTimeout(() => { const r = room.getBoundingClientRect(); if (r.bottom < 120 || r.top > innerHeight - 120) return later(next, 1000); if (!film.hasAttribute('data-held')) go(next); }, ms); };
  const start = () => { video.currentTime = 0; video.play().catch(() => {}); };
  const go = (next) => { open(next); if (next === 'notes') start(); else later(IDS[IDS.indexOf(next) + 1] || 'notes', 4000); };
  const NOTES_AT = 20;                                            // the second where the film shows Notes
  const pick = (next) => { clearTimeout(turn); open(next); if (next !== 'notes') later('notes', 8000); else { video.currentTime = NOTES_AT; if (!film.hasAttribute('data-held')) video.play().catch(() => {}); } };
  video.loop = false; video.addEventListener('ended', () => later(IDS[1], 0));
  for (const n of ['pointerdown', 'keydown']) $('.stage').addEventListener(n, () => { if (id !== 'notes') later('notes', 8000); });
  document.addEventListener('click', (e) => { const b = e.target.closest('[data-open]'); if (!b) return; pick(b.dataset.open); });
  let was = room.clientWidth; new ResizeObserver(() => { if (room.clientWidth === was) return; was = room.clientWidth; size(); box.to(home, true); }).observe(room);
  open('notes', true);
  // The pictures of the other tools wait until the page has loaded.
  addEventListener('load', () => $$(innerWidth > 1180 ? 'img' : '.view img', room).forEach((i) => { i.loading = 'eager'; })); // no .back below that width (page.css)
}
