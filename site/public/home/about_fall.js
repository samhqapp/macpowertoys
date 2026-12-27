// Rounded squares that fall into a tray with round corners. The tray is 100 x 100 with its middle at 0, 0 and is open at the top.
// Fixed steps and no random numbers: the pile is the same every time. Position based: move, push out of contacts, read the speed back.
const S = 20, R = 4.5, C = S / 2 - R, WALL = 48.6, CORNER = 23, IN = WALL - CORNER;
const H = 1 / 480, G = 190, INV = 6 / (S * S), MU = .5;
const AT = [[-9, .5], [14, -.6], [-24, .25], [4, .9], [25, -.3], [-15, -.8], [12, .4], [-27, -.35], [27, .7], [0, -.25]];
const EVERY = .43; // seconds between two icons. Another number makes another pile: look at the film again after a change.
export const pile = () => {
  const all = AT.map(([x, a], i) => ({ x, y: -62, a, vx: -x * .35, vy: 20, w: a * 1.6, from: i * EVERY })); let t = 0;
  const point = (b, i, a = b.a, x = b.x, y = b.y) => { const u = i & 1 ? C : -C, v = i & 2 ? C : -C, c = Math.cos(a), s = Math.sin(a); return [x + u * c - v * s, y + u * s + v * c]; };
  const push = (b, rx, ry, nx, ny, d) => { b.x += nx * d; b.y += ny * d; b.a += (rx * ny - ry * nx) * d * INV; };
  const mass = (rx, ry, nx, ny) => 1 + (rx * ny - ry * nx) ** 2 * INV;
  // Contact at p with normal n (away from o, or from the tray when o is null).
  const hit = (b, o, p, nx, ny, depth, i) => {
    const rx = p[0] - b.x, ry = p[1] - b.y, ox = o && p[0] - o.x, oy = o && p[1] - o.y;
    const l = depth / (mass(rx, ry, nx, ny) + (o ? mass(ox, oy, nx, ny) : 0)); push(b, rx, ry, nx, ny, l); if (o) push(o, ox, oy, nx, ny, -l);
    const q = point(b, i), was = point(b, i, b.pa, b.px, b.py); let mx = q[0] - was[0], my = q[1] - was[1];
    if (o) { const da = o.a - o.pa; mx -= o.x - o.px - da * oy; my -= o.y - o.py + da * ox; }
    const slip = mx * -ny + my * nx, f = Math.max(-MU * l, Math.min(MU * l, -slip / 2)); push(b, rx, ry, -ny, nx, f); if (o) push(o, ox, oy, -ny, nx, -f);
  };
  const step = () => {
    t += H; const live = all.filter((b) => t >= b.from);
    for (const b of live) { b.px = b.x; b.py = b.y; b.pa = b.a; b.vy += G * H; b.x += b.vx * H; b.y += b.vy * H; b.a += b.w * H; }
    for (let n = 0; n < 3; n++) for (const b of live) for (let i = 0; i < 4; i++) {
      let p = point(b, i); const cx = Math.max(-IN, Math.min(IN, p[0])), cy = Math.min(IN, p[1]), dx = cx - p[0], dy = cy - p[1], d = Math.hypot(dx, dy);
      if (d > CORNER - R) { hit(b, null, p, dx / d, dy / d, d - CORNER + R, i); p = point(b, i); }
      for (const o of live) {
        if (o === b || (o.x - b.x) ** 2 + (o.y - b.y) ** 2 > 2 * S * S) continue;
        const c = Math.cos(o.a), s = Math.sin(o.a), ex = p[0] - o.x, ey = p[1] - o.y, u = ex * c + ey * s, v = ey * c - ex * s, qu = Math.max(-C, Math.min(C, u)), qv = Math.max(-C, Math.min(C, v));
        let fu = u - qu, fv = v - qv, f = Math.hypot(fu, fv); if (f >= 2 * R) continue;
        if (f < 1e-6) { f = -Math.min(C - Math.abs(u), C - Math.abs(v)); if (C - Math.abs(u) < C - Math.abs(v)) { fu = Math.sign(u) || 1; fv = 0; } else { fu = 0; fv = Math.sign(v) || 1; } } else { fu /= f; fv /= f; }
        hit(b, o, p, fu * c - fv * s, fu * s + fv * c, 2 * R - f, i); p = point(b, i);
      }
    }
    for (const b of live) { const k = .9992; b.vx = (b.x - b.px) / H * k; b.vy = (b.y - b.py) / H * k; b.w = (b.a - b.pa) / H * .998; }
  };
  return { all, point, get t() { return t; }, to(end) { while (t < end) step(); } };
};
