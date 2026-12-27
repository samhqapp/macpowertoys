// The example of the Cloud Sync part: one 200 GB folder. time = size / (speed per file x files), until the connection is full.
export const SIZE = 200000, EACH = 7, MOST = 35, DRIVE = 0.33;      // MB, MB/s for one file, MB/s at most, MB/s of the Google Drive app
const speed = (n) => Math.min(n * EACH, MOST);
const near = (m, step) => Math.round(m / step) * step;
export const minutes = (n) => { const m = SIZE / speed(n) / 60; return near(m, m >= 115 ? 20 : 5); };    // "about": 7 h 56 min is 8 hours
export const WEEK = near(SIZE / DRIVE / 60, 60);                    // 7 days, in minutes
export const driveDone = (min) => min / WEEK;                       // the part the Google Drive app has copied after so many minutes

const pad = (n) => String(n).padStart(2, '0');
export const words = (m) => { const h = Math.floor(m / 60), r = m % 60; return r ? (h ? `${h} h ` : '') + `${r} min` : `${h} hour${h > 1 ? 's' : ''}`; };
const big = (m) => words(m).replace(/ ?(h|min|hours?)\b/g, '<small>$1</small>');
const says = (n) => n > 5 ? `${MOST} MB/s. More files do not help.` : `${n} file${n > 1 ? 's' : ''} × ${EACH} MB/s = ${n * EACH} MB/s`;

const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;

// Runs cb(true/false) when the part comes on or goes off the screen. Returns a function that stops it.
export const seen = (el, cb, threshold = .35, rootMargin = '0px') => { const o = new IntersectionObserver((all) => cb(all.at(-1).isIntersecting), { threshold, rootMargin }); o.observe(el); return () => o.disconnect(); };

// Joins the slider to every place that shows its result. show(n, minutes) draws the rest.
export const slider = (root, show = () => {}) => {
  const r = root.querySelector('.rs-range'), all = (k) => root.querySelectorAll(`[data-${k}]`);
  const set = () => {
    const n = +r.value, m = minutes(n);
    r.style.setProperty('--p', (n - 1) / 7);
    all('time').forEach((e) => { e.innerHTML = big(m); });
    all('says').forEach((e) => { e.textContent = says(n); });
    all('n').forEach((e) => { e.textContent = n; });
    all('tick').forEach((e) => e.classList.toggle('on', +e.dataset.tick === n));
    r.setAttribute('aria-valuetext', `${n} file${n > 1 ? 's' : ''}, ${words(m)}`);
    show(n, m);
  };
  r.addEventListener('input', set);
  set();
  return () => r.removeEventListener('input', set);
};
export { calm };
