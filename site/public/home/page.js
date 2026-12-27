// Shared by every part: short names, the sound button of the film, the copy buttons and the scroll bar of the page.
const $ = (s, e = document) => e.querySelector(s), $$ = (s, e = document) => [...e.querySelectorAll(s)];
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches, touch = matchMedia('(hover: none)').matches;
const el = (tag, cls, html = '') => Object.assign(document.createElement(tag), { className: cls, innerHTML: html });
const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
const fit = (cv) => { const d = Math.min(2, devicePixelRatio || 1), w = cv.clientWidth, h = cv.clientHeight; cv.width = w * d; cv.height = h * d; const g = cv.getContext('2d'); g.setTransform(d, 0, 0, d, 0, 0); return [g, w, h]; };

$$('.film:has(video)').forEach((box) => {
  const v = $('video', box), pill = $('.film-s', box), b = $('button', pill), label = $('span', b), vol = $('input', pill);
  let chosen = false, held = calm, hint = false, small = false, raf = 0, wide = 0, pause = null, shown;
  const play = () => v.play().catch((e) => { if (e.name === 'NotAllowedError') { held = true; show(); } });   // the browser refused: the button says Play
  const show = () => {
    const on = !v.muted; if (pause && shown !== held) pause.set(shown = held);   // only on a change: a new icon under the pointer would swallow the click
    box.toggleAttribute('data-held', held); pill.classList.toggle('loud', on); pill.classList.toggle('small', small && !hint);
    label.textContent = on ? 'Mute' : hint ? 'Click for sound' : 'Sound';
    b.setAttribute('aria-label', label.textContent);
    vol.style.setProperty('--v', (on ? vol.value : 0) + '%');
  };
  const mute = (on) => { cancelAnimationFrame(raf); v.muted = on; show(); };
  const level = () => (touch ? 1 : vol.value / 100);
  const loud = () => {
    const t0 = performance.now();
    chosen = true; held = hint = false; v.volume = .01; mute(false);
    const up = (t) => { const p = Math.max(.04, Math.min(1, (t - t0) / 800)); v.volume = level() * p; if (p < 1) raf = requestAnimationFrame(up); };
    raf = requestAnimationFrame(up);
    v.play().catch(() => { chosen = false; mute(true); play(); });
  };
  const hold = (on) => { held = on; if (on) v.pause(); else play(); show(); };
  const sound = () => { if (!v.muted) { chosen = true; return mute(true); } if (vol.value === '0') vol.value = 25; loud(); };
  const press = () => (held ? hold(false) : sound()); // a click on the picture never stops the film: only Pause does
  v.addEventListener('click', press);
  v.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); press(); } });
  b.addEventListener('click', sound);
  vol.addEventListener('input', () => { chosen = true; mute(vol.value === '0'); v.volume = level(); });
  box.addEventListener('pointerenter', (e) => { if (chosen || v.paused || e.pointerType !== 'mouse') return; hint = true; show(); });
  box.addEventListener('pointerleave', () => { hint = false; show(); });
  for (const n of ['playing', 'seeked']) v.addEventListener(n, show);
  v.addEventListener('playing', () => { wide ||= setTimeout(() => { small = true; show(); }, 3200); });
  new IntersectionObserver(([e]) => { if (!e.isIntersecting) v.pause(); else if (!held) play(); }, { threshold: .15 }).observe(box);
  import('/home/play.js').then((m) => { pause = m.playButton(box, hold, { paused: shown = held }); });
  show();
});

const copyText = async (text) => {
  try { await navigator.clipboard.writeText(text); } catch {
    const t = Object.assign(document.createElement('textarea'), { value: text, style: 'position:fixed;opacity:0' });
    document.body.append(t); t.select(); const ok = document.execCommand('copy'); t.remove(); if (!ok) return false;
  }
  return true;
};
document.addEventListener('click', async (e) => {
  const b = e.target.closest('[data-copy]'); if (!b) return;
  if (!await copyText(b.dataset.copy)) { const c = $('code', b); if (c) getSelection().selectAllChildren(c); return; }
  b.classList.add('done'); clearTimeout(b._t); b._t = setTimeout(() => b.classList.remove('done'), 1500);
});

(() => {
  const k = document.body.appendChild(Object.assign(document.createElement('div'), { className: 'knob', ariaHidden: 'true' })), root = document.documentElement;
  let t, y0 = null, s0;
  const fit = () => { const h = innerHeight, all = root.scrollHeight, len = Math.max(48, h * h / all - 6); k.style.height = len + 'px'; k.style.transform = `translateY(${3 + (h - len - 6) * (scrollY / Math.max(1, all - h))}px)`; return (all - h) / (h - len - 6); };
  const show = () => { fit(); k.classList.add('show'); clearTimeout(t); t = setTimeout(() => y0 === null && k.classList.remove('show'), 2000); };
  addEventListener('scroll', show, { passive: true }); addEventListener('resize', fit);
  addEventListener('pointermove', (e) => { if (y0 !== null) scrollTo({ top: s0 + (e.clientY - y0) * fit(), behavior: 'instant' }); else if (e.clientX > innerWidth - 14) show(); }, { passive: true });
  k.addEventListener('pointerdown', (e) => { e.preventDefault(); k.setPointerCapture(e.pointerId); y0 = e.clientY; s0 = scrollY; });
  k.addEventListener('pointerup', () => { y0 = null; show(); });
  fit();
})();
