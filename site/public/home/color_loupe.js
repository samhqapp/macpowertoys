// The drop loupe of the Color Picker part, and the clock of its tour.
import { hex } from './color_math.js';
const clampTo = (v, a, b) => Math.max(a, Math.min(b, v)), node = (tag, cls) => Object.assign(document.createElement(tag), { className: cls });
export const still = matchMedia('(prefers-reduced-motion: reduce)').matches;

/* ---------- Time that only runs while the part is on the screen ---------- */
export const player = (watch, play) => {
  let on = false, hold = false, dead = false, begun = false, raf = 0, last = 0; const jobs = new Set();
  const tick = (t) => {
    const dt = Math.min(50, t - last); last = t;
    for (const j of [...jobs]) { j.t += dt; const p = Math.min(1, j.t / j.ms); j.f(p); if (p === 1) { jobs.delete(j); j.done(); } }
    raf = 0; queueMicrotask(wake);
  };
  const wake = () => { if (!raf && on && !hold && !dead && jobs.size) { raf = requestAnimationFrame(tick); if (performance.now() - last > 100) last = performance.now(); } };
  const tween = (ms, f = () => {}) => new Promise((done) => { if (!dead) { jobs.add({ t: 0, ms, f, done }); wake(); } });
  const io = new IntersectionObserver(([e]) => { on = e.isIntersecting; if (on && !begun) { begun = true; play(tween); } wake(); }, { threshold: .3 }); io.observe(watch);
  return { tween, hold(v) { hold = v; wake(); }, get held() { return hold; }, stop() { dead = true; jobs.clear(); cancelAnimationFrame(raf); io.disconnect(); } };
};
const ease = (p) => p < .5 ? 4 * p ** 3 : 1 - (2 - 2 * p) ** 3 / 2;

/* ---------- The loupe: a drop with 5 pixels across. The ring at its tip is the pixel you pick. ---------- */
const W = { lobes: 2, phase: .35, amp: .1, hz: 4.2, decay: 4, squash: .2, axis: .5, sq: 3.1, pull: .7 };
const outline = (R, th, w, sq, pull, drag) => {
  const ax = th + Math.PI / 4 + W.axis, ca = Math.cos(ax), sa = Math.sin(ax), al = 1 + sq, ac = 1 / al, ct = Math.cos(th), st = Math.sin(th);
  const kk = R - .8 * R * (1 - .35 * Math.max(pull, 0)), tip = (pull > 0 ? .22 : .07) * R * pull, inset = kk - (kk - .02 * R) / Math.SQRT2, a = R - inset, o = [a * ct - a * st, a * st + a * ct];
  const warp = (x, y) => { const u = x * ca + y * sa, n = y * ca - x * sa, f = Math.min(Math.hypot(x, y) / (1.7 * R), 1); return [u * al * ca - n * ac * sa + drag[0] * f, u * al * sa + n * ac * ca + drag[1] * f]; };
  const put = (x, y) => warp(x * ct - y * st + o[0], x * st + y * ct + o[1]), pts = [put(0, -R)];
  for (let i = 0; i <= 12; i++) { const t = -Math.PI / 2 - i / 12 * Math.PI / 2; pts.push(put(-R + kk + kk * Math.cos(t) - tip, -R + kk + kk * Math.sin(t) - tip)); }
  for (let i = 0; i <= 96; i++) { const t = Math.PI - i / 96 * 1.5 * Math.PI, r = R * (1 + w * Math.cos(W.lobes * (t - W.phase)) * Math.sin(i / 96 * Math.PI) ** 2); pts.push(put(r * Math.cos(t), r * Math.sin(t))); }
  return { pts, mid: warp(...o) };
};

// stage: where the loupe is drawn. pic: the box that shows the photo. src: the photo 1240 px wide, the full one, and the older format. inset, floor: the part at the right and at the bottom that something else covers. Positions are 0 to 1 of the photo box.
export const picker = (stage, { pic = stage, src, at = [.5, .5], focus = [.5, .5], open = true, inset = 0, floor = 0, onPick = () => {}, onUser = () => {} }) => {
  const small = innerWidth < 760, R = small ? 38 : 44, CELL = R * .4, K = R / 20, HALF = Math.ceil(R * 2.6 + 46), D = Math.min(2, devicePixelRatio || 1), N = 11, C = 5;
  const cv = node('canvas', 'ck-pic wait'), g = cv.getContext('2d', { willReadFrequently: true }), lens = node('canvas', 'ck-lens'), l = lens.getContext('2d'), img = new Image(); let dead = false;
  pic.prepend(cv); stage.append(lens); lens.width = lens.height = HALF * 2 * D; lens.style.cssText = `width:${HALF * 2}px;height:${HALF * 2}px`; lens.setAttribute('aria-hidden', 'true');
  let w = 0, h = 0, ox = 0, oy = 0, x = 0, y = 0, bx = 0, by = 0, vx = 0, vy = 0, s = 0, sv = 0, sTo = open ? 1 : 0, th = 0, tv = 0, thTo = 0, kicks = [], flood = -1e4, raf = 0, last = 0, cells = null, lim = [], color = [0, 0, 0], loaded = false, fitted = [0, 0, 1, 1];

  const place = () => { const a = pic.getBoundingClientRect(), b = stage.getBoundingClientRect(), k = a.width / (pic.offsetWidth || 1); ox = (a.left - b.left) / k; oy = (a.top - b.top) / k; };
  const size = () => {
    const nw = pic.clientWidth, nh = pic.clientHeight; if (!loaded || !nw || !nh) return; const fx = w ? x / w : at[0], fy = h ? y / h : at[1]; place();
    if (nw !== w || nh !== h) {
      w = nw; h = nh; cv.width = Math.round(w * D); cv.height = Math.round(h * D); const k = Math.max(cv.width / img.width, cv.height / img.height), iw = img.width * k, ih = img.height * k;
      fitted = [(cv.width - iw) * focus[0], (cv.height - ih) * focus[1], iw, ih]; g.imageSmoothingQuality = 'high'; g.drawImage(img, ...fitted);
    }
    move(fx * w, fy * h, true);
  };
  const move = (a, b, jump) => {
    if (!w) return; x = clampTo(a, 1, w - 2); y = clampTo(b, 1, h - 2); if (jump) { bx = x; by = y; vx = vy = 0; }
    const px = clampTo(Math.floor(x * D), 0, cv.width - 1), py = clampTo(Math.floor(y * D), 0, cv.height - 1); cells = g.getImageData(px - C, py - C, N, N).data; lim = [-px, cv.width - 1 - px, -py, cv.height - 1 - py]; const m = (C * N + C) * 4; color = [cells[m], cells[m + 1], cells[m + 2]];
    // Near the right and bottom edges the drop turns, so all of it stays inside.
    const reach = R * 2.42, right = x + ox + reach > stage.clientWidth - inset, low = y + oy + reach + 40 > stage.clientHeight - floor, want = right && low ? Math.PI : right ? Math.PI / 2 : low ? -Math.PI / 2 : 0, turn = Math.atan2(Math.sin(want - thTo), Math.cos(want - thTo));
    if (Math.abs(turn) > .01) { thTo += turn; if (jump) th = thTo; else kick(.6); }
    wake();
  };
  const kick = (n) => { if (!still) kicks.push([performance.now(), n]); wake(); };
  const wake = () => { if (!raf && !dead) { last = performance.now(); raf = requestAnimationFrame(tick); } };
  const tick = (t) => {
    const dt = clampTo((t - last) / 1000, .001, .034) / 4; last = t;
    for (let i = 0; i < 4; i++) { sv += (816 * (sTo - s) - 31 * sv) * dt; s += sv * dt; tv += (584 * (thTo - th) - 35 * tv) * dt; th += tv * dt; vx += (685 * (x - bx) - 26 * vx) * dt; bx += vx * dt; vy += (685 * (y - by) - 26 * vy) * dt; by += vy * dt; }
    if (still) { s = sTo; th = thTo; bx = x; by = y; sv = tv = vx = vy = 0; }
    kicks = kicks.filter((k) => t - k[0] < 1500); draw(t);
    raf = kicks.length || t - flood < 500 || Math.abs(sTo - s) + Math.abs(sv) > .004 || Math.abs(thTo - th) + Math.abs(tv) > .004 || Math.hypot(x - bx, y - by) + Math.hypot(vx, vy) > .2 ? requestAnimationFrame(tick) : 0;
  };
  const draw = (t) => {
    l.setTransform(1, 0, 0, 1, 0, 0); l.clearRect(0, 0, lens.width, lens.height); if (s < .02 || !cells) return;
    lens.style.transform = `translate(${Math.round((x + ox) * D) / D - HALF}px, ${Math.round((y + oy) * D) / D - HALF}px)`;
    let bulge = 0, sq = 0, pull = 0; for (const [t0, n] of kicks) { const q = Math.max(0, t - t0) / 1000 * 1.3, d = Math.exp(-W.decay * q) * n; bulge += W.amp * d * Math.sin(6.2832 * W.hz * q); sq += W.squash * d * Math.sin(6.2832 * W.sq * q); pull += W.pull * d * Math.sin(6.2832 * W.hz * q); }
    let dx = (bx - x) * .22, dy = (by - y) * .22; const m = Math.hypot(dx, dy), cap = .3 * R; if (m > cap) { dx *= cap / m; dy *= cap / m; }
    const { pts, mid } = outline(R, th, bulge, sq, pull, [dx, dy]), P = new Path2D(), X = (v) => (HALF + v * s) * D, k = K * s * D; pts.forEach(([a, b], i) => (i ? P.lineTo(X(a), X(b)) : P.moveTo(X(a), X(b)))); P.closePath();
    l.save(); l.shadowColor = 'rgba(0,0,0,.42)'; l.shadowBlur = 9 * k; l.shadowOffsetY = 3.5 * k; l.fillStyle = '#180916'; l.fill(P); l.restore();
    l.save(); l.clip(P);
    const e = (n, v) => Math.round((HALF + (v + (n - .5) * CELL) * s) * D);
    // Past the edge of the photo, a cell takes the nearest pixel.
    for (let j = -C; j <= C; j++) for (let i = -C; i <= C; i++) { const q = ((clampTo(j, lim[2], lim[3]) + C) * N + clampTo(i, lim[0], lim[1]) + C) * 4, a = e(i, mid[0]), b = e(j, mid[1]); l.fillStyle = `rgb(${cells[q]},${cells[q + 1]},${cells[q + 2]})`; l.fillRect(a, b, e(i + 1, mid[0]) - a, e(j + 1, mid[1]) - b); }
    l.fillStyle = 'rgba(0,0,0,.13)'; for (let i = -C + 1; i <= C; i++) { l.fillRect(e(i, mid[0]), e(-C, mid[1]), 1, N * CELL * s * D); l.fillRect(e(-C, mid[0]), e(i, mid[1]), N * CELL * s * D, 1); }
    const a = e(0, mid[0]), b = e(0, mid[1]), cw = e(1, mid[0]) - a, ch = e(1, mid[1]) - b; for (const [n, z, f] of [[2 * D, 3 * D, 'rgba(0,0,0,.34)'], [0, 2 * D, '#fff']]) { l.fillStyle = f; const p = new Path2D(); p.rect(a - z, b - z, cw + 2 * z, ch + 2 * z); p.rect(a - n, b - n, cw + 2 * n, ch + 2 * n); l.fill(p, 'evenodd'); }
    const fl = (t - flood) / 1000; if (fl < .5) { l.globalAlpha = clampTo(1.6 - fl * 3.4, 0, 1); l.fillStyle = hex(color); l.beginPath(); l.arc(X(0), X(0), clampTo(fl / .14, 0, 1) * 2.6 * R * s * D, 0, 7); l.fill(); l.globalAlpha = 1; }
    l.lineWidth = 4 * k; l.strokeStyle = 'rgba(255,255,255,.26)'; l.stroke(P); l.restore();
    // The frame: a dark plum edge joined with the ring around the hole.
    const top = Math.min(...pts.map((p) => p[1])), end = Math.max(...pts.map((p) => p[1])), f = l.createLinearGradient(0, X(top), 0, X(end)); f.addColorStop(0, '#5b3656'); f.addColorStop(.5, '#30152c'); f.addColorStop(1, '#180916');
    const ring = new Path2D(); ring.arc(X(0), X(0), 3.7 * k, 0, 7); l.lineJoin = 'round'; l.strokeStyle = 'rgba(255,255,255,.4)'; l.lineWidth = 2.3 * k + 1.5 * D; l.stroke(P); l.lineWidth = 1.5 * D; l.stroke(ring); l.strokeStyle = f; l.lineWidth = 2.3 * k; l.stroke(P); l.fillStyle = f; l.fill(ring);
    l.globalCompositeOperation = 'destination-out'; l.beginPath(); l.arc(X(0), X(0), 2 * k, 0, 7); l.fill(); l.globalCompositeOperation = 'source-over';
    l.strokeStyle = 'rgba(255,255,255,.3)'; l.lineWidth = D * .75; l.beginPath(); l.arc(X(0), X(0), 2 * k, 0, 7); l.stroke();
    // The pill with the value sits past the far edge of the body.
    const down = mid[1] >= 0 ? 1 : -1, fade = clampTo((s - .6) / .3, 0, 1) * Math.min(1, Math.abs(mid[1]) / (.5 * R)); if (!fade) return; const text = hex(color), H = 30 * D;
    l.font = `600 ${15 * D}px -apple-system, BlinkMacSystemFont, Inter, sans-serif`; l.fontVariantNumeric = 'tabular-nums'; const tw = l.measureText(text).width, pw = tw + 44 * D, cx = X(mid[0]), cy = X(down > 0 ? end : top) + down * (15 + 9) * D, L = Math.round(cx - pw / 2), T = Math.round(cy - H / 2);
    l.globalAlpha = fade; l.save(); l.shadowColor = 'rgba(0,0,0,.3)'; l.shadowBlur = 10 * D; l.shadowOffsetY = 2 * D; l.fillStyle = pic.matches(':focus-visible') ? '#1c1c1e' : '#fff'; l.beginPath(); l.roundRect(L, T, pw, H, H / 2); l.fill(); l.restore();
    l.fillStyle = text; l.beginPath(); l.arc(L + 15 * D, T + H / 2, 8 * D, 0, 7); l.fill(); l.strokeStyle = 'rgba(0,0,0,.16)'; l.lineWidth = D; l.stroke();
    l.fillStyle = pic.matches(':focus-visible') ? '#fff' : '#1a1a1a'; l.textBaseline = 'alphabetic'; l.fillText(text, L + 30 * D, T + H / 2 + 5.300 * D); l.globalAlpha = 1;
  };
  const pick = () => { flood = performance.now(); kick(.7); onPick([...color], [x + ox, y + oy]); };
  const off = []; const on = (e, n, f, o) => { e.addEventListener(n, f, o); off.push(() => e.removeEventListener(n, f, o)); };
  {
    const to = (e) => { const r = pic.getBoundingClientRect(); move(e.clientX - r.left, e.clientY - r.top); };
    on(pic, 'pointerenter', (e) => { if (e.pointerType === 'mouse') { place(); onUser(); sTo = 1; to(e); } }); on(pic, 'pointermove', (e) => { if (e.pointerType === 'mouse') to(e); });
    on(pic, 'click', (e) => { if (e.target.closest('button')) return; onUser(); sTo = 1; to(e); pick(); });
    on(pic, 'keydown', (e) => { const d = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key], n = e.shiftKey ? 12 : 1 / D; if (d) { e.preventDefault(); onUser(); move(x + d[0] * n, y + d[1] * n); } if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onUser(); pick(); } });
    on(pic, 'focus', wake); on(pic, 'blur', wake);
  }
  const ro = new ResizeObserver(size); const ready = new Promise((done) => { img.onload = () => { if (dead) return; loaded = true; size(); ro.observe(pic); ro.observe(stage); cv.className = 'ck-pic in'; done(); };
    img.onerror = () => { if (img.src.endsWith(src[2])) cv.className = 'ck-pic fail'; else img.src = src[2]; };
    new IntersectionObserver(([e], io) => { if (e.isIntersecting) { io.disconnect(); img.src = src[Math.max(pic.clientWidth, pic.clientHeight * 1.5) * D > 1300 ? 1 : 0]; } }, { rootMargin: '100% 0px' }).observe(pic); });   // the photo is large: it waits until the part is one screen away
  return {
    ready, pick, move: (a, b, jump) => move(a * w, b * h, jump), show(v) { sTo = v ? 1 : 0; if (v) { sv = 0; kick(1); } wake(); },
    // A point of the whole photo (0 to 1) as a point of the box, which shows only a part of it.
    spot: ([a, b]) => [(fitted[0] + a * fitted[2]) / cv.width, (fitted[1] + b * fitted[3]) / cv.height],
    glide(tween, [a, b], ms) { const [p, q] = [x / w, y / h], bow = Math.hypot(a - p, b - q) * .12; return tween(ms, (t) => { const k = ease(t); move((p + (a - p) * k) * w, (q + (b - q) * k - Math.sin(k * Math.PI) * bow) * h); }); },
    stop() { dead = true; cancelAnimationFrame(raf); ro.disconnect(); off.forEach((f) => f()); img.onload = null; cv.remove(); lens.remove(); },
  };
};
