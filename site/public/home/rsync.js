import { slider, minutes, words, driveDone, WEEK, seen, calm, SIZE } from './rsync_slider.js';
import { playButton } from './play.js';

// 20 tiles of 10 GB each. clips.mp4 holds all of them in one film (4 across, 5 down), so one decoder plays them all.
// clips.webp holds its first picture: the dim tiles, and the fallback when the film cannot play.
const PHOTOS = [6, 12], LONG = ['3:20', '6:42', '2:14', '5:26', '4:05', '8:31', '', '12:48', '2:36', '5:17', '3:52', '14:06', '', '9:24', '7:10', '2:52', '4:48', '3:07', '6:15', '11:30'];
const TILES = 20, ACROSS = 4, W = 320, H = 180, GB = SIZE / 1000 / TILES;
// One round, in ms: Cloud Sync copies everything (21 ms for a minute, so fewer files at the same time really take longer), the result stays,
// the days run until the Google Drive app is ready too, both stay, the color goes away and it starts again.
const MINUTE = 21, REST = 900, DAYS = 2600, END = 1400, BACK = 350;
const clamp01 = (x) => Math.max(0, Math.min(1, x)), smooth = (x) => x * x * (3 - 2 * x);
const file = (name) => `/assets/home/rsync/${name}`;

// When each tile starts and ends, as parts of the whole copy. n files run at the same time, and a finished one makes room for the next. No two take the same time, and all n are busy until the end.
const plan = (n) => {
  const long = Array.from({ length: TILES }, (_, k) => 1 + .3 * Math.sin(k * 2.4 + 1)), lane = Array(n).fill(0), free = Array(n).fill(0);
  long.forEach((l, k) => { lane[k % n] += l; });
  return long.map((l, k) => { const from = free[k % n]; return [from / lane[k % n], (free[k % n] = from + l) / lane[k % n]]; });
};

export const mount = (root) => {
  const q = (s) => root.querySelector(s), box = q('.rs-hour');
  const film = Object.assign(document.createElement('video'), { muted: true, loop: true, playsInline: true, preload: 'none', className: 'rs-film', tabIndex: -1 }), poster = new Image();
  film.setAttribute('aria-hidden', 'true'); box.append(film);

  const side = (pics) => {
    const tiles = Array.from({ length: TILES }, (_, k) => {
      const i = document.createElement('i'), b = document.createElement('b');
      i.style.setProperty('--x', `${k % ACROSS / 3 * 100}%`); i.style.setProperty('--y', `${Math.floor(k / ACROSS) * 25}%`);
      b.textContent = PHOTOS.includes(k) ? 'Photos' : LONG[k]; i.append(b); pics.append(i); return i;
    });
    const canvas = document.createElement('canvas'), g = canvas.getContext('2d'); pics.append(canvas);
    let at = [];
    const size = () => {
      const d = Math.min(2, devicePixelRatio || 1), clip = new Path2D();
      canvas.width = Math.round(pics.clientWidth * d); canvas.height = Math.round(pics.clientHeight * d);
      at = tiles.map((i) => [i.offsetLeft, i.offsetTop, i.offsetWidth, i.offsetHeight].map((v) => v * d));
      at.forEach((r) => clip.roundRect(...r, 6 * d)); g.clip(clip);
    };
    const paint = (parts, src) => {
      g.clearRect(0, 0, canvas.width, canvas.height);
      parts.forEach((p, k) => {
        const i = tiles[k], full = p === 1; i.p = p; if (i.full !== full) i.classList.toggle('in', i.full = full);
        if (!p || !src || !at.length) return;
        const [x, y, w, h] = at[k];
        g.drawImage(src, k % ACROSS * W, Math.floor(k / ACROSS) * H, W * p, H, x, y, w * p, h);
      });
    };
    return { size, paint };
  };
  const few = side(q('[data-few]')), many = side(q('[data-many]')), hand = q('.rs-hand'), arc = q('.rs-arc');
  const text = (el, s) => { if (el.textContent !== s) el.textContent = s; };
  const copied = (parts) => { const gb = parts.reduce((a, b) => a + b) * GB; return gb < 9.95 ? gb.toFixed(1) : String(Math.round(gb)); };
  let need = minutes(5), times = plan(5), at = 0, last = 0, raf = 0, paused = calm, near = false, shown = false;

  const draw = () => {
    const run = need * MINUTE, done = clamp01(at / run), days = smooth(clamp01((at - run - REST) / DAYS));
    const min = need * done + (WEEK - need) * days, hours = min / 60, turns = need / 60;
    const src = film.readyState > 1 && !film.error ? film : poster.complete && poster.naturalWidth ? poster : null;
    const fast = times.map(([a, b]) => clamp01((done - a) / (b - a))), slow = fast.map((_, k) => clamp01(driveDone(min) * TILES - k));    // the Google Drive app copies one file at a time
    many.paint(fast, src); few.paint(slow, src);
    text(q('[data-gb]'), copied(fast)); text(q('[data-slow]'), copied(slow));
    text(q('[data-min]'), min < .5 ? '0 min' : !days ? words(Math.round(min)) : hours < 23.5 ? `${Math.round(hours)} hours` : `${Math.floor(hours / 24 + .03)} day${hours < 47.2 ? '' : 's'}`);
    box.style.setProperty('--left', 1 - smooth(clamp01((at - run - REST - DAYS - END) / BACK)));
    hand.style.rotate = `${(turns * done + (Math.ceil(turns) + 4 - turns) * days) * 360}deg`;    // one turn is one hour, then it only shows that the days go by
    arc.style.strokeDashoffset = 1 - Math.min(1, hours);
  };
  const tick = (now) => { at = (at + Math.min(50, Math.max(0, now - last))) % (need * MINUTE + REST + DAYS + END + BACK); last = now; draw(); raf = requestAnimationFrame(tick); };
  const load = () => { if (!film.src) { film.preload = 'auto'; film.src = file('clips.mp4'); } };
  const run = () => {
    cancelAnimationFrame(raf); raf = 0;
    if (!shown || paused) return film.pause();
    load(); film.play().catch(() => {});                               // no film: the still pictures stay
    last = performance.now(); raf = requestAnimationFrame(tick);
  };

  const offNear = seen(box, (on) => {
    if (!on || near) return;
    near = true; box.classList.add('near'); poster.onload = draw; poster.onerror = () => { poster.onerror = null; poster.src = file('clips.webp'); }; poster.src = file('clips.avif');
    if (!calm) load();
  }, 0, '800px');
  const offSeen = seen(box, (on) => { shown = on; run(); }, .15);
  const fit = new ResizeObserver(() => { few.size(); many.size(); draw(); }); fit.observe(q('[data-few]')); fit.observe(q('[data-many]'));
  const button = playButton(box, (on) => { paused = on; run(); }, { paused });
  // Another number of files starts the copy again. While it is paused, the still shows the moment when Cloud Sync is ready.
  const quit = slider(root, (n, m) => { need = m; times = plan(n); at = paused ? need * MINUTE : 0; q('[data-many]').setAttribute('aria-label', `Cloud Sync: 200 GB copied after ${words(m)}`); draw(); });
  return () => { shown = false; run(); offNear(); offSeen(); fit.disconnect(); button.off(); quit(); poster.onload = poster.onerror = null; film.removeAttribute('src'); film.load(); film.remove(); };
};
