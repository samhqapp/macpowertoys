// The film of "One app instead of ten": one clock t, and every frame follows from it. Ten icons fall, each name is cut when its icon lands, the tray shuts, then it opens with the eight tools.
import { playButton } from './play.js';
import { pile } from './about_fall.js';
const START = .3, CUT = .74, SHUT = 5.4, OPEN = 6.5, END = 9.2; // seconds; CUT = from the start of a fall to its cut
export const mount = (root) => {
  const part = root.querySelector('.ten'), tray = part.querySelector('.tr-b'), icons = [...part.querySelectorAll('.tr-o li')], names = [...part.querySelectorAll('.tr-l li')];
  // With reduced motion the markup is the still: every name cut, the tray open with the eight tools.
  let paused = matchMedia('(prefers-reduced-motion: reduce)').matches, seen = false, raf = 0, last = 0, t = 0, p = null;
  const draw = () => {
    if (t < SHUT + .5) { p.to(t); p.all.forEach((b, i) => { icons[i].style.transform = `translate(${b.x}cqw, ${b.y}cqw) rotate(${b.a}rad)`; icons[i].style.opacity = t < b.from ? 0 : 1; }); }
    names.forEach((li, i) => li.classList.toggle('is-off', t < p.all[i].from + CUT));
    tray.classList.add('is-run'); tray.classList.toggle('is-shut', t >= SHUT && t < OPEN); tray.classList.toggle('is-open', t >= OPEN);
  };
  const begin = () => { p = pile(); t = START; draw(); };
  const frame = (now) => { t += Math.min(.04, (now - last) / 1000); last = now; if (t >= END) begin(); else draw(); raf = requestAnimationFrame(frame); };
  const update = () => {
    cancelAnimationFrame(raf); const go = seen && !paused; if (go && !p) begin();
    part.getAnimations({ subtree: true }).forEach((a) => (go ? a.play() : a.pause())); // a half-drawn line stops too
    if (go) { last = performance.now(); raf = requestAnimationFrame(frame); }
  };
  if (!paused) begin();
  const button = playButton(part.querySelector('.film'), (now) => { paused = now; update(); }, { paused });
  const io = new IntersectionObserver((e) => { const now = e.at(-1).isIntersecting; if (now !== seen) { seen = now; update(); } }, { threshold: .3 }); io.observe(tray);
  return () => { io.disconnect(); cancelAnimationFrame(raf); button.off(); };
};
