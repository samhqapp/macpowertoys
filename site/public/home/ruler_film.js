import { playButton } from './play.js';
// Draws the app's two rulers and its space marks, and plays the film from a script. 1 px on the desk is 1 point of a Mac screen.
const T = 40;                                                              // the rulers are 40 points thick
const FONT = '"Helvetica Neue", Helvetica, Arial, sans-serif';
const overRuler = ([x, y], [zx, zy], [hl, vl]) => (x >= zx - T && x <= zx + hl && y >= zy - T && y <= zy) || (x >= zx - T && x <= zx && y >= zy && y <= zy + vl);
// The last 16.5 points of a ruler resize it, over its full thickness.
const overGrip = ([x, y], [zx, zy], [hl, vl]) => (y >= zy - T && y <= zy && x <= zx + hl && x >= zx + hl - 16.5 ? 'ew' : x >= zx - T && x <= zx && y <= zy + vl && y >= zy + vl - 16.5 ? 'ns' : '');

// v: { ox, oy, z, d } is where the picture sits in the view (css px), its zoom, and the pixels per css px.
const drawRulers = (g, v, { zero: [zx, zy], len: [hl, vl], mark }) => {
  const k = v.z * v.d, X = (n) => Math.round(n * k + v.ox * v.d), Y = (n) => Math.round(n * k + v.oy * v.d), W = g.canvas.width, H = g.canvas.height, one = Math.max(1, Math.round(k));
  const L = X(zx - T), Tp = Y(zy - T), x0 = X(zx), y0 = Y(zy), R = X(zx + hl), B = Y(zy + vl);
  const shape = new Path2D(`M${L} ${Tp}H${R}V${y0}H${x0}V${B}H${L}Z`);
  g.save(); g.shadowColor = 'rgba(0,0,0,.42)'; g.shadowBlur = 16 * k; g.shadowOffsetY = 5 * k; g.fillStyle = '#F8DA8B'; g.fill(shape); g.restore();
  g.save(); g.clip(shape); g.strokeStyle = 'rgba(0,0,0,.25)'; g.lineWidth = one * 2; g.stroke(shape);

  const m = mark && [mark[0] - zx, mark[1] - zy], onH = m && m[0] >= 0 && m[0] <= hl, onV = m && m[1] >= 0 && m[1] <= vl;
  const numH = 13 * k, below = onV && Y(zy + m[1]) + 4 * k + numH < B - 18 * k, nv = onV && (below ? Y(zy + m[1]) + 4 * k : Y(zy + m[1]) - 4 * k - numH);
  g.textBaseline = 'middle';
  for (const side of [0, 1]) {
    const from = side ? y0 : x0, len = side ? vl : hl, max = side ? H : W, at = side ? Y : X, z = side ? zy : zx;
    for (let i = 0; i <= len - 2; i += 2) {
      const a = i ? at(z + i) : from; if (a < -60 * k) continue; if (a > max + 60 * k) break;
      const big = i % 50 === 0, l = Math.round((big ? 10 : i % 10 === 0 ? 8 : 5) * k);
      g.fillStyle = '#8E6A00'; side ? g.fillRect(x0 - l, a - one, l, one) : g.fillRect(a - one, y0 - l, one, l);
      if (!big) continue;
      g.fillStyle = '#735300'; g.font = `400 ${11 * k}px ${FONT}`;
      if (!side) { g.textAlign = 'center'; g.fillText(i, a - one / 2, y0 - 16.5 * k); }
      else if (!onV || a + 7 * k < nv || a - 7 * k > nv + numH) { g.textAlign = 'right'; g.fillText(i, x0 - 13 * k, a); }
    }
  }
  // The grips at the two free ends. A grip has its own yellow ground, so a number that slides under it is covered. It hides while the reading line is over it.
  const p = (n) => Math.round(n * k), pairs = [['rgba(0,0,0,.15)', 0], ['rgba(255,255,255,.25)', 1]], gripH = !onH || m[0] < hl - 16.5, gripV = !onV || m[1] < vl - 16.5;
  g.fillStyle = '#F8DA8B'; if (gripH) g.fillRect(R - p(16.5), Tp + p(2.5), p(14), p(15)); if (gripV) g.fillRect(L + p(2.5), B - p(17.5), p(15), p(14));
  for (let i = 0; i < 4; i++) for (const [c, o] of pairs) { g.fillStyle = c; if (gripH) g.fillRect(R - p(5 + i * 3) - o * one, Tp + p(4), one, p(12)); if (gripV) g.fillRect(L + p(4), B - p(6 + i * 3) - o * one, p(12), one); }
  g.fillStyle = '#8E6A00'; g.textAlign = 'left'; g.font = `400 ${11 * k}px ${FONT}`; g.fillText('px', L + 8 * k, Tp + 11 * k);
  g.font = `500 ${13 * k}px ${FONT}`;
  if (onH) { const a = X(zx + m[0]), w = g.measureText(m[0]).width, right = a + 5 * k + w < Math.min(R - 20 * k, W); g.fillStyle = 'rgba(50,35,0,.8)'; g.fillRect(a - one, Tp, one, y0 - Tp); g.fillStyle = '#2b1e00'; g.textAlign = right ? 'left' : 'right'; g.fillText(m[0], right ? a + 5 * k : a - 6 * k, Tp + 11 * k); }
  if (onV) { const a = Y(zy + m[1]); g.fillStyle = 'rgba(50,35,0,.8)'; g.fillRect(L, a - one, x0 - L, one); g.fillStyle = '#2b1e00'; g.textAlign = 'left'; g.fillText(m[1], L + 5 * k, nv + numH / 2 + k * .5); }
  g.restore();
};

// The marks for the space between two edges. m: { axis: 0 sideways or 1 up and down, cross: the place of the line on the other axis, ends: [first, second] }
const drawMark = (g, v, { axis, cross, ends }) => {
  const k = v.z * v.d, lo = Math.min(...ends), hi = Math.max(...ends), o = [v.ox * v.d, v.oy * v.d];
  // The edge lines sit inside the space, so the mark is exactly as long as its number.
  const parts = [[lo, cross, hi - lo, 1], [lo, cross - 6, 1, 13], [hi - 1, cross - 6, 1, 13]].map(([a, c, l, t]) => (axis ? [c, a, t, l] : [a, c, l, t]));
  const lines = (out) => { const p = new Path2D(); for (const [x, y, w, h] of parts) { const x0 = Math.round((x - out) * k + o[0]), y0 = Math.round((y - out) * k + o[1]); p.rect(x0, y0, Math.round((x + w + out) * k + o[0]) - x0, Math.round((y + h + out) * k + o[1]) - y0); } return p; };
  g.font = `600 ${11 * k}px -apple-system, BlinkMacSystemFont, "SF Pro Text", Inter, sans-serif`;
  const text = `${hi - lo} px`, w = Math.ceil(Math.max(g.measureText(text).width, g.measureText('Copied').width) / k) + 16, mid = (lo + hi) / 2, x = axis ? cross + 13 : Math.round(mid - w / 2), y = axis ? Math.round(mid - 10) : cross - 32;
  const label = (out) => { const p = new Path2D(); p.roundRect((x - out) * k + o[0], (y - out) * k + o[1], (w + 2 * out) * k, (20 + 2 * out) * k, (5 + out) * k); return p; };
  const fill = (path, color, shadow) => { g.save(); if (shadow) { g.shadowColor = 'rgba(0,0,0,.5)'; g.shadowBlur = 2 * k; } g.fillStyle = color; g.fill(path); g.restore(); };
  fill(lines(1), '#fff', true); fill(lines(0), '#C23B30'); fill(label(1), '#fff', true); fill(label(0), '#C23B30');
  g.fillStyle = '#fff'; g.textAlign = 'center'; g.textBaseline = 'alphabetic'; g.fillText(text, (x + w / 2) * k + o[0], (y + 13.9) * k + o[1]);
};

const ease = (t) => t * t * t * (t * (t * 6 - 15) + 10), mix = (a, b, t) => a.map((v, i) => v + (b[i] - v) * t);
const size = ([a, b], [c, d]) => Math.hypot(c - a, d - b);

// The camera: the middle of a box on the desk, and its size as a logarithm, so a zoom has an even speed.
const camOf = (b) => [b.x + b.w / 2, b.y + b.h / 2, Math.log(b.w), Math.log(b.h)];

// Collects the moves of the film. Every value is a pure function of the time, so the film can stop and jump.
const write = (start, plan) => {
  let t = 0; const now = { p: start.pointer, z: start.zero, cam: camOf(start.open), show: [0], len: start.short }, seg = { p: [], z: [], cam: [], show: [], len: [] }, spaces = {}, ev = [], marks = {};
  const add = (key, to, d, bend = 0, at = t) => { seg[key].push({ a: at, b: at + d, from: now[key], to, bend }); now[key] = to; };
  const s = {
    wait: (d) => { t += d; },
    set: (key, value, at = 0) => ev.push({ t: t + at, key, value }),
    mark: (name) => { marks[name] = t; },
    go: (to, d = .16 + size(now.p, to) / 1900, bend = .045) => { add('p', to, d, bend); t += d; },
    // Take the rulers, carry them near the corner, then move the last few points slowly. The camera goes with them to its next box.
    carry: (to, shot, grab = [130, -21]) => {
      const began = t; s.go([now.z[0] + grab[0], now.z[1] + grab[1]]); t += .06; s.set('held', true); t += .06; s.look(shot, t - began + .25 + size(now.z, to) / 1700, began - t);
      const step = (n, d, bend) => { add('p', [n[0] + grab[0], n[1] + grab[1]], d, bend); add('z', n, d, bend); t += d; };
      step([to[0] + 9, to[1] - 7], .25 + size(now.z, to) / 1700, .05); t += .03;
      step(to, .25, 0); t += .06; s.set('held', false); t += .06;
    },
    // Take the free end of one ruler (0 across, 1 down) and pull it to a new length.
    pull: (axis, to, d) => {
      const end = (n) => (axis ? [now.z[0] - 21, now.z[1] + n - 8] : [now.z[0] + n - 8, now.z[1] - 21]); s.go(end(now.len[axis]), size(now.p, end(now.len[axis])) < 1 ? 0 : .26);
      add('p', end(to), d, 0); add('len', axis ? [now.len[0], to] : [to, now.len[1]], d); t += d;
    },
    // Point at the far corner.
    measure: (b) => { s.go([b.tr[0], b.y + Math.min(40, b.h * .3)], .42); t += .04; s.go(b.br, .28, 0); },
    // Shift and drag from one edge to the other: a mark with the size of that space.
    space: (name, axis, from, to, d) => {
      s.set('drag', true); s.go(from); t += .08; seg[name] = []; now[name] = [from[axis], from[axis]]; spaces[name] = { axis, cross: from[1 - axis] };
      add('p', axis ? [from[0], to] : [to, from[1]], d); add(name, [from[axis], to], d); t += d + .08; s.set('drag', false);
    },
    // A mark that is already there.
    place: (name, axis, cross, ends) => { seg[name] = [{ a: t, b: t, from: ends, to: ends }]; spaces[name] = { axis, cross, soft: true }; },
    clear: (...names) => { for (const name of names) spaces[name].out = t; },
    // Let the camera show a box of the desk.
    look: (b, d, at = 0) => add('cam', camOf(b), d, 0, t + at),
    show: (to, d) => { add('show', [to], d); t += d; },
    // Everything back to where the film starts, while the rulers are hidden.
    home: (d) => { add('p', start.pointer, d, .045); add('z', start.zero, d); add('len', start.short, d); t += d; },
  };
  plan(s);
  console.assert(size(now.p, start.pointer) + size(now.z, start.zero) === 0 && size(now.cam, camOf(start.open)) === 0 && now.show[0] === 0, 'the film ends where it starts');
  return { seg, spaces, ev: ev.sort((a, b) => a.t - b.t), marks, end: t };
};
const valueAt = (list, first, t) => {
  let v = first;
  for (const s of list) { if (t < s.a) break; if (t >= s.b) { v = s.to; continue; } const e = ease((t - s.a) / (s.b - s.a)); v = mix(s.from, s.to, e); if (s.bend) { const n = Math.sin(Math.PI * e) * s.bend; v = [v[0] + (s.to[1] - s.from[1]) * n, v[1] - (s.to[0] - s.from[0]) * n]; } break; }
  return v;
};

// Corners and size of a thing on the desk, in desk px, before any zoom.
export const boxOf = (world, e) => { let x = 0, y = 0; const w = e.offsetWidth, h = e.offsetHeight; for (let n = e; n && n !== world; n = n.offsetParent) { x += n.offsetLeft + (n === e ? 0 : n.clientLeft); y += n.offsetTop + (n === e ? 0 : n.clientTop); } return { x, y, w, h, tl: [x, y], tr: [x + w, y], br: [x + w, y + h], c: [x + w / 2, y + h / 2] }; };

const CURSORS = [['arrow', 32, 32], ['cross', 17, 17], ['open', 32, 32], ['closed', 32, 32], ['ew', 21, 15], ['ns', 15, 21]]
  .map(([n, w, h]) => `<img class="k-${n}" src="/assets/home/ruler/${n}.svg" width="${w}" height="${h}" alt="">`).join('');

/* view: the element that shows the desk. o: { size: [w, h] of the desk, pointer, zero: the start, short: the length of the two rulers at the start, open: the first box the camera shows, plan(script), at, paused: go on from there, onSet(key, value), first: { key: value } }
   The key "cap" is the word at the bottom.
   The film opens at the mark "open"; with reduced motion it stands at the mark "still". */
export const film = (view, o) => {
  const world = view.querySelector('.rk-w'), cv = view.querySelector('canvas'), ptr = view.querySelector('.rk-ptr'), cap = view.querySelector('.rk-cap');
  ptr.innerHTML = CURSORS;
  const f = write(o, o.plan);
  const set = { held: false, drag: false, tool: 'ruler', ...o.first }, done = {};
  const [W, H] = o.size; let g, vw = 0, vh = 0, d = 1, t = o.at ?? (calm ? f.marks.still : f.marks.open), last = 0, raf = 0, held = o.paused ?? calm, seen = false;
  const p = (n) => valueAt(f.seg.p, o.pointer, n), z = (n) => valueAt(f.seg.z, o.zero, n);
  const paint = () => {
    if (!vw) return;
    const now = { ...set }; for (const e of f.ev) { if (e.t > t) break; now[e.key] = e.value; }
    for (const key in now) if (done[key] !== now[key]) { done[key] = now[key]; if (key === 'cap') { cap.dataset.on = now.cap ? 'yes' : 'no'; if (now.cap) cap.textContent = now.cap; } o.onSet?.(key, now[key]); }
    // The camera shows the whole box it is told to, and never the space outside the desk.
    const zero = z(t), at = p(t), len = valueAt(f.seg.len, o.short, t), show = valueAt(f.seg.show, [0], t)[0], [cx, cy, cw, ch] = valueAt(f.seg.cam, camOf(o.open), t), Z = Math.max(vw / W, vh / H, Math.min(vw / Math.exp(cw), vh / Math.exp(ch)));
    const put = (c, v, all) => clamp(v / 2 - c * Z, v - all * Z, 0), ox = Math.round(put(cx, vw, W) * d) / d, oy = Math.round(put(cy, vh, H) * d) / d;
    world.style.transform = `translate(${ox}px, ${oy}px) scale(${Z})`;
    const over = show > .5 && !now.drag && overRuler(at, zero, len), kind = (now.held ? 'closed' : over ? overGrip(at, zero, len) || 'open' : now.tool === 'ruler' ? 'cross' : now.tool), cz = Math.min(Z, 2) * 1.15;
    ptr.dataset.kind = kind; ptr.style.transform = `translate(${at[0] * Z + ox}px, ${at[1] * Z + oy}px) scale(${cz})`;
    g.setTransform(1, 0, 0, 1, 0, 0); g.clearRect(0, 0, cv.width, cv.height); g.globalAlpha = 1; cv.style.opacity = show;
    if (show) drawRulers(g, { ox, oy, z: Z, d }, { zero, len, mark: now.held || over ? null : at.map(Math.round) });
    if (show) for (const name in f.spaces) { const list = f.seg[name], { soft, out = Infinity } = f.spaces[name], ends = valueAt(list, list[0].from, t).map(Math.round); g.globalAlpha = clamp(Math.min(soft ? (t - list[0].a) / .15 : 1, 1 - (t - out) / .15), 0, 1); if (g.globalAlpha && t >= list[0].a && Math.abs(ends[1] - ends[0]) > 2) drawMark(g, { ox, oy, z: Z, d }, { ...f.spaces[name], ends }); }
  };
  const loop = (n) => { t += Math.min(.05, (n - last) / 1000); last = n; if (t >= f.end) t -= f.end; paint(); raf = requestAnimationFrame(loop); };
  const run = () => { cancelAnimationFrame(raf); raf = 0; if (seen && !held) { last = performance.now(); raf = requestAnimationFrame(loop); } };
  const button = playButton(view, (paused) => { held = paused; run(); }, { paused: held });
  const look = new IntersectionObserver(([e]) => { seen = e.isIntersecting; run(); }, { threshold: .12 }), measure = new ResizeObserver(() => { vw = view.clientWidth; vh = view.clientHeight; d = Math.min(2, devicePixelRatio || 1); [g] = fit(cv); paint(); });
  measure.observe(view); look.observe(view); run();
  return { state: () => ({ at: t, paused: held }), stop: () => { cancelAnimationFrame(raf); look.disconnect(); measure.disconnect(); button.off(); } };
};
