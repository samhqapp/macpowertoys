import { playButton } from './play.js';
import { item } from './color_math.js';
import { picker, player, still } from './color_loupe.js';
import { panel } from './color_panel.js';

export const mount = (root) => {
  const scene = root.querySelector('.scene'), pic = root.querySelector('.ck-photo'), narrow = innerWidth <= 920, phone = innerWidth <= 500;
  let run = 0, live = true, paused = still;   // live: the tour is under way (moving or paused)
  const pan = root.querySelector('.pan'), quick = panel(pan, { items: ['#E8B04A', '#2A9D8F', '#C8553D', '#1F2A44', '#EFE6D8'].map((h) => item(item(h).c)), onPickButton: () => { rest(); loupe.show(true); pic.focus({ preventScroll: true }); } });
  const loupe = picker(pic, { src: ['/assets/home/color/cove_1240.avif', '/assets/home/color/cove.avif', '/assets/home/color/cove.webp'], at: narrow ? [.3, .3] : [.26, .4], focus: [.35, .55], open: false, inset: narrow ? 0 : 404, floor: narrow && !phone ? 56 : 0, onPick: (c) => quick.add(c) });
  // The loupe picks colors by itself, again and again. The visitor's own pick, key or use of the panel ends the tour; Play starts it again.
  const stops = [...(narrow ? [[.387, .596], [.565, .632]] : innerWidth < 1080 ? [[.5, .411], [.387, .596], [.52, .76]] : [[.588, .411], [.387, .596], [.6, .72]]), [.32, .638], ...(narrow ? [] : [[.111, .562]])];
  const tour = async (tween) => {
    const me = ++run, on = () => me === run; live = true;
    await loupe.ready; loupe.show(true); await tween(900);
    for (let i = 0; on(); i = (i + 1) % stops.length) { await loupe.glide((ms, f) => tween(ms, (t) => { if (on()) f(t); }), loupe.spot(stops[i]), 1300); await tween(420); if (!on()) return; loupe.pick(); await tween(1100); }
  };
  const photo = root.querySelector('.photo'), film = player(photo, tour);
  const button = playButton(photo, (p) => { paused = p; film.hold(p); if (!p && !live) tour(film.tween); }, { paused });
  const rest = () => { run++; live = false; paused = true; button.set(true); };
  film.hold(paused);
  // The tour waits while the mouse is over the photo or the panel, so the mouse can also cross them on the way to the button.
  const mouse = (e) => { if (e.pointerType === 'mouse') film.hold(e.type === 'pointerenter' || paused); };
  for (const e of [pic, pan]) { e.addEventListener('pointerenter', mouse); e.addEventListener('pointerleave', mouse); }
  pic.addEventListener('click', rest); pic.addEventListener('keydown', (e) => { if (/^(Arrow|Enter$| $)/.test(e.key)) rest(); });
  for (const n of ['click', 'input']) pan.addEventListener(n, () => { if (!paused) rest(); });
  return () => { button.off(); film.stop(); loupe.stop(); };
};
