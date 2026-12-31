// The documents, the windows, the pointer, the frame and the time line.
import { caps } from './keys.js';
import { icon } from './mac.js';
export const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
const ease = (p) => (p < .5 ? 4 * p * p * p : 1 - (-2 * p + 2) ** 3 / 2);
const T = '\t';

// box: the part that gets framed, in percent of the picture (left, top, width, height). lines: exactly what is printed there.
// put: how the picture lies in the 560 x 580 window (width, left, top).
export const DOCS = {
  receipt: { name: 'Receipt', to: 'Spreadsheet', file: 'IMG_2417.heic', size: [1700, 2038], put: [700, -60, -82], box: [17.5, 38.5, 42.2, 16.4], alt: 'A shop receipt on a kitchen table',
    lines: ['Mascarpone 500 g' + T + '4.80', 'Savoiardi 200 g x2' + T + '5.20', 'Eggs, free range 12' + T + '3.95', 'Ground coffee 250 g' + T + '6.40', 'Marsala 37.5 cl' + T + '8.75', 'Caster sugar 1 kg' + T + '1.65'] },
  contract: { name: 'Contract', to: 'Email', file: 'Lease scan, page 3.pdf', size: [1600, 2069], put: [610, -25, -42], box: [10.8, 25.3, 78.8, 10], alt: 'A scanned page of a rental contract with a stamp and signatures',
    lines: ["8. Ending the tenancy early. The Tenant may end this agreement before the end date by giving the Landlord two months' notice in writing. The Landlord must return the full deposit within 10 days after the Tenant leaves."] },
  sign: { name: 'Sign', to: 'Message', file: 'IMG_2431.heic', size: [1500, 2128], put: [870, -310, -548], box: [50.9, 62.7, 38.2, 18.6], alt: 'A sign on a pillar in a car park',
    lines: ['Zone A, bay 14', '£95 per month', '', 'Call Dana Whitlock', '020 7946 0182'] }, // the app keeps the gap between two groups of lines
  label: { name: 'Parcel label', to: 'Tracking page', file: 'IMG_2440.heic', size: [1600, 1330], put: [740, -92, -24], box: [32.6, 78.4, 40.2, 6.9], alt: 'A shipping label on a cardboard box',
    lines: ['TW 4829 1730 5562 GB'] },
  tag: { name: 'Wi-Fi card', to: 'Wi-Fi password', file: 'IMG_2452.heic', size: [1239, 1975], put: [580, -10, -176], box: [28.4, 50.5, 52.8, 5.9], alt: 'A brown paper card with the Wi-Fi password of a cafe',
    lines: ['oat-flat-white-27'] },
};
// The camera comes as close as 1.5 times the size a document has in its window, and the smaller file is that wide.
const pic = (id) => { const { size: [w, h], put } = DOCS[id], close = put[0] * 1.5; return `<picture><source type="image/avif" srcset="/assets/home/text/${id}_${close}.avif ${close}w, /assets/home/text/${id}.avif ${w}w" sizes="${close}px"><img loading="lazy" src="/assets/home/text/${id}.webp" width="${w}" height="${h}" alt="" draggable="false" class="wait"></picture>`; };

const ic = (d) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
const I = {
  plus: ic('<path d="M12 5v14M5 12h14"/>'), table: ic('<rect x="3.500" y="4.500" width="17" height="15" rx="2"/><path d="M3.500 9.500h17M3.500 14.500h17M10 9.500v10"/>'),
  lines: ic('<path d="M4 6h16M4 12h11M4 18h16"/>'), join: ic('<path d="M4 6h16M4 12h16M4 18h16"/>'), copy: ic('<rect x="8.500" y="8.500" width="12" height="12" rx="2.500"/><path d="M15.500 8.500V6A2.500 2.500 0 0 0 13 3.500H6A2.500 2.500 0 0 0 3.500 6v7A2.500 2.500 0 0 0 6 15.500h2.500"/>'), pin: ic('<path d="M12 17v4.500M8.500 3.500h7l-.8 6.500 3.300 3.500V17H6v-3.500L9.300 10z"/>'), edit: ic('<path d="M11.500 4.500H6A2.500 2.500 0 0 0 3.500 7v11A2.500 2.500 0 0 0 6 20.500h11a2.500 2.500 0 0 0 2.500-2.500v-5.500M18.500 3.500l2 2L12 14l-3 .8.8-3z"/>'), x: ic('<path d="m6 6 12 12M18 6 6 18"/>'),
};
// The windows are the Mac windows of ../_mac: its frame, lights, toolbar and glass groups. Only the content is drawn here.
const win = (cls, bar, body) => `<div class="x-win mw-win mw-dark mw-app-viewer ${cls}">${bar}${body}<div class="mw-lights"><i></i><i></i><i></i></div></div>`;
const grp = (...n) => `<div class="mw-g">${n.map((k) => `<span>${icon(k, 17)}</span>`).join('')}</div>`;
const tools = (title, ...groups) => `<div class="mw-tb"><div class="mw-ttl mw-after"><b>${title}</b></div>${groups.join('')}</div>`;

export const docWin = (id) => { const d = DOCS[id], [w, x, y] = d.put; return win('x-doc', tools(d.file, grp('minus.magnifyingglass', 'plus.magnifyingglass'), grp('rotate.left'), grp('square.and.arrow.up')), `<div class="x-pic">${pic(id).replace('<img', `<img style="width:${w}px;left:${x}px;top:${y}px"`)}</div>`); };

const cell = (r) => { const [a, b] = r.split(T); return `<span>${a}</span><span>${b}</span>`; };
// The place where the text goes. data-at: where the pointer clicks. data-in: what the paste brings. data-look: what the camera shows.
export const DEST = {
  receipt: () => win('x-sheet', tools('Cooking class costs', grp('tablecells', 'line.3.horizontal.decrease'), grp('square.and.arrow.up')), `<div class="x-cols"><span></span><span>A</span><span>B</span><span>C</span></div>
<div class="x-cells" data-look>${['<b>Item</b><b>Price (£)</b><b>Date</b>', '<span>Room hire</span><span>45.00</span><span>12 Nov</span>', '<span>Printed recipe cards</span><span>12.60</span><span>13 Nov</span>'].map((r, i) => `<div><i>${i + 1}</i>${r}</div>`).join('')}
${DOCS.receipt.lines.map((r, i) => `<div${i ? '' : ' data-at'}><i>${i + 4}</i>${r.split(T).map((c) => `<span class="x-v" data-in>${c}</span>`).join('')}<span></span></div>`).join('')}
<div class="x-sum"><i>10</i><span>Total</span><span class="x-tot"><em>57.60</em><em>88.35</em></span><span></span></div></div>`),
  contract: () => win('x-mail', tools('Moving out in February', grp('paperclip', 'textformat'), grp('paperplane').replace('mw-g', 'mw-g x-go')), `<p class="x-f"><span>To:</span><em>Margaret Ellwood</em></p><p class="x-f"><span>Subject:</span>Moving out in February</p>
<div class="x-body" data-look><p>Hi Margaret,</p><p>I would like to leave the flat on 28 February. Our contract says:</p><p class="x-slot" data-at><q data-in>${DOCS.contract.lines[0]}</q></p><p>Is this email enough, or do you need a signed letter?</p><p>Tomas</p></div>`),
  sign: () => win('x-chat', tools('Jonas', grp('video')), `<div class="x-log" data-look><p class="x-them">Did you find a parking space near the office?</p><p class="x-me">Yes, I saw a sign today</p><p class="x-me x-new" data-in>${DOCS.sign.lines.join('<br>')}</p><p class="x-them x-late">Great, I will call her now</p><div class="x-type" data-at><span>${I.plus}</span><p><u>Message</u><s>${DOCS.sign.lines.join('<br>')}</s></p></div></div>`),
  label: () => win('x-web', `<div class="mw-tb mw-saf-tb"><div>${grp('chevron.left', 'chevron.right').replace('mw-g', 'mw-g x-nav')}</div><div class="mw-g mw-url">${icon('text.justify.left', 13)}<b>tidewaterparcel.example</b>${icon('arrow.clockwise', 13)}</div><div>${grp('square.on.square')}</div></div>`, `<div class="x-page"><p class="x-logo">Tidewater Parcel</p><div data-look><h4>Track a parcel</h4><div class="x-find"><p class="x-field" data-at><u>Tracking number</u><b data-in>${DOCS.label.lines[0]}</b></p><b class="x-btn">Track</b></div><div class="x-res x-late"><p><b>Arrives tomorrow</b><span>Left the sorting center at 06:20</span></p><i class="x-way"><u></u></i></div></div></div>`),
  tag: () => `<div class="x-alert" data-look><img src="/assets/home/text/wifi.svg" width="64" height="64" alt=""><b>The Wi-Fi network "Lumen Coffee" requires a password.</b><div class="x-pw"><span>Password</span><p class="x-field" data-at><b data-in>${DOCS.tag.lines[0]}</b></p></div><p class="x-chk"><i></i>Show password</p><div class="x-two"><b>Cancel</b><b class="x-def">Join</b></div></div>`,
};

// The small card that the app shows in the corner of the screen when the text is copied.
// Its first button shows how the lines are copied: as printed, joined into one paragraph, or as a table.
const count = (id) => DOCS[id].lines.filter(Boolean).length;
export const result = (id) => `<div class="x-res-card"><div class="x-well"><p class="x-read"><i></i>Reading text…</p><div class="x-txt${id === 'receipt' ? ' x-tab' : ''}">${id === 'receipt' ? DOCS.receipt.lines.slice(0, 5).map(cell).join('') : DOCS[id].lines.join('<br>')}</div></div><div class="x-foot"><span>${count(id) === 1 ? 'Copied 1 line' : `Copied ${count(id)} lines`}</span>${id === 'receipt' ? I.table : id === 'contract' ? I.join : I.lines}${I.copy}${I.pin}${I.edit}${I.x}</div></div>`;

const ARROW = '<svg class="x-arrow" viewBox="0 0 28 32" width="28" height="32"><path d="M4 2.500v20.300l4.700-4.500 3 7.100 3.900-1.650-3-6.950 6.550-.1z" fill="#000" stroke="#fff" stroke-width="1.700" stroke-linejoin="round"/></svg>';
const CROSS = '<svg class="x-cross" viewBox="0 0 36 36" width="36" height="36" fill="none" stroke-linecap="round"><path d="M1 18h12M23 18h12M18 1v12M18 23v12" stroke="#000" stroke-opacity=".78" stroke-width="4"/><path d="M1 18h12M23 18h12M18 1v12M18 23v12" stroke="#fff" stroke-width="2"/></svg>';
export const POINTER = `<div class="x-cur">${ARROW}${CROSS}</div>`;
export const SHADE = '<div class="x-shade"><div class="x-frame"><b></b></div></div>';
export const KEYS = `<div class="x-keys kc-row">${caps('shift cmd 2')}</div><div class="x-keys x-kv kc-row">${caps('cmd V')}</div>`;

// Time that runs only while the box is on the screen and hold(true) does not stop it. clear() drops everything that still waits.
export const clock = (box) => {
  let seen = false, held = false, raf = 0, last = 0; const jobs = new Set();
  const tick = (now) => { raf = 0; const dt = Math.min(50, now - last); last = now; for (const j of [...jobs]) j(dt); wake(false); };
  const wake = (fresh = true) => { if (raf || !seen || held || !jobs.size) return; if (fresh) last = performance.now(); raf = requestAnimationFrame(tick); };
  const io = new IntersectionObserver(([e]) => { seen = e.isIntersecting; if (seen) wake(); else { cancelAnimationFrame(raf); raf = 0; } }, { threshold: .15 }); io.observe(box);
  const tween = (ms, fn, curve = ease) =>new Promise((done) => { let t = 0; const j = (dt) => { t += dt; const p = Math.min(1, t / ms); fn(curve(p)); if (p === 1) { jobs.delete(j); done(); } }; jobs.add(j); wake(); });
  const hold = (on) => { held = on; cancelAnimationFrame(raf); raf = 0; wake(); };
  return { tween, hold, wait: (ms) => tween(ms, () => {}), clear: () => jobs.clear(), stop: () => { jobs.clear(); io.disconnect(); cancelAnimationFrame(raf); raf = 0; } };
};

// One stage: a wide desktop (the world) that a camera looks at. Everything in it is measured in world pixels.
export const makeStage = (stage, W, H, time, edge = 90) => {
  const world = stage.querySelector('.x-world'), cur = stage.querySelector('.x-cur'), shade = stage.querySelector('.x-shade'), frame = stage.querySelector('.x-frame'), num = frame?.querySelector('b');
  let cam = { x: W / 2, y: H / 2, s: 0 }, pos = [W / 2, H / 2], goal = null;
  const size = () => [stage.clientWidth, stage.clientHeight];
  const M = () => (innerWidth <= 760 ? edge : 0); // on a phone the camera may also show some wallpaper around the desktop
  const cover = () => { const [w, h] = size(), m = 2 * M(); return Math.max(w / (W + m), h / (H + m)); };
  const draw = () => {
    const [w, h] = size(), m = M(), s = Math.max(cam.s, cover()), x = Math.min(W + m - w / s / 2, Math.max(w / s / 2 - m, cam.x)), y = Math.min(H + m - h / s / 2, Math.max(h / s / 2 - m, cam.y));
    world.style.transform = `translate(${w / 2 - x * s}px, ${h / 2 - y * s}px) scale(${s})`; world.style.setProperty('--s', s);
  };
  // The camera that shows a rect (x, y, w, h), never closer than max.
  const aim = (r, max = 1.45) => { if (!r) return { x: W / 2, y: H / 2, s: cover() }; const [w, h] = size(); return { x: r[0] + r[2] / 2, y: r[1] + r[3] / 2, s: Math.max(cover(), Math.min(max, w / r[2], h / r[3])) }; };
  const look = (r, ms = 900, max) => { goal = [r, max]; const a = { ...cam, s: Math.max(cam.s, cover()) }, b = aim(r, max); const set = (p) => { cam = { x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p, s: a.s + (b.s - a.s) * p }; draw(); }; if (!ms) return set(1); return time.tween(ms, set); };
  const rect = (el) => { const b = el.getBoundingClientRect(), o = world.getBoundingClientRect(), s = o.width / W; return [(b.left - o.left) / s, (b.top - o.top) / s, b.width / s, b.height / s]; };
  const put = (x, y) => { pos = [x, y]; cur.style.transform = `translate(${x}px, ${y}px)`; };
  const move = (x, y, ms, on) => { const [a, b] = pos, d = Math.hypot(x - a, y - b), bend = Math.min(40, d * .08), nx = -(y - b) / (d || 1), ny = (x - a) / (d || 1); ms ||= 380 + d * .85; return time.tween(ms, (p) => { const k = on ? 0 : Math.sin(p * Math.PI) * bend; put(a + (x - a) * p + nx * k, b + (y - b) * p + ny * k); on?.(...pos); }); };
  const press = async () => { cur.classList.add('down'); await time.wait(130); cur.classList.remove('down'); };
  const box = (x, y, w, h) => { Object.assign(frame.style, { left: x + 'px', top: y + 'px', width: w + 'px', height: h + 'px' }); num.textContent = `${Math.round(w)} × ${Math.round(h)}`; };
  const region = (img, b) => { const r = rect(img); return [r[0] + r[2] * b[0] / 100, r[1] + r[3] * b[1] / 100, r[2] * b[2] / 100, r[3] * b[3] / 100]; };
  const aimMode = (on) => { shade.classList.toggle('on', on); cur.classList.toggle('cross', on); if (!on) { shade.classList.remove('drag'); cur.classList.remove('down'); } };
  const drag = async (r) => {
    await time.wait(50); shade.classList.add('drag'); box(r[0], r[1], 0, 0);
    await move(r[0] + r[2], r[1] + r[3], 620, (x, y) => box(r[0], r[1], Math.max(0, x - r[0]), Math.max(0, y - r[1]))); await time.wait(90);
  };
  const ro = new ResizeObserver(() => { if (goal) cam = aim(...goal); draw(); }); ro.observe(stage);
  return { H, look, rect, put, move, press, box, region, aimMode, drag, cam: () => cam, stop: () => ro.disconnect() };
};

// Key caps that go down one after the other.
export const keys = async (el, time) => { for (const k of el.children) k.classList.remove('hit'); el.classList.add('on'); await time.wait(110); for (const k of el.children) { k.classList.add('hit'); await time.wait(50); } await time.wait(140); el.classList.remove('on'); for (const k of el.children) k.classList.remove('hit'); };
