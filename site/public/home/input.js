// A button of the mouse, its line, its row in the window and its text light up together.
import { playButton } from './play.js';

const GONE = Symbol('left the screen');

// Runs the steps while el is on screen. They stop when it leaves and start again when it is back.
const play = (el, steps, threshold = .25) => {
  let run = 0;
  const io = new IntersectionObserver(([e]) => {
    const me = ++run; if (!e.isIntersecting) return;
    const wait = (ms) => new Promise((go, stop) => setTimeout(() => (me === run ? go() : stop(GONE)), ms));
    steps(wait).catch((e) => { if (e !== GONE) console.error(e); });
  }, { threshold });
  io.observe(el);
  return () => { run++; io.disconnect(); };
};

// Shows one item after the other. It waits while it is paused and while the pointer is over an item. show(i) paints item i.
const tour = (el, count, show, ms = 4200) => {
  let now = 0, paused = calm, t = 0; show(0);
  const stop = play(el, async (wait) => { for (;;) { await wait(100); if (!paused && !el.querySelector('[data-i]:hover') && (t += 100) >= ms) { t = 0; show(now = (now + 1) % count); } } });
  return { pick(i) { paused = true; t = 0; show(now = i); }, hold(on) { paused = on; if (!on) t = Math.max(t, ms - 600); }, stop };   // Play answers soon
};

export const mount = (root) => {
  const box = $('.ic-link', root), all = $$('[data-i]', box);
  const t = tour(box, 3, (i) => all.forEach((e) => { const on = +e.dataset.i === i; if (e.tagName === 'BUTTON') e.setAttribute('aria-pressed', on); else e.classList.toggle('on', on); }), 2800);
  const p = playButton($('.ic-in', box), t.hold, { paused: calm });
  box.addEventListener('click', (e) => { const b = e.target.closest('[data-i]'); if (b) { t.pick(+b.dataset.i); p.set(true); } });
  return () => { p.off(); t.stop(); };
};
