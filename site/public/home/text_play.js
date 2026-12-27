// One example from start to end, in 5 to 6 seconds: keys, shade, frame, result card, paste.
import { DOCS, keys } from './text_stage.js';
const STATES = ['clicked', 'pasted', 'fresh', 'sent', 'done'];
const FADE = 250; // a scene needs this long to leave or to come in (.x-scene in text.css)
export const reset = (scene) => scene.classList.remove(...STATES);
const pad = ([x, y, w, h], a, b = a) => [x - a, y - b, w + 2 * a, h + 2 * b];
const mid = ([x, y, w, h]) => [x + w / 2, y + h / 2];
const source = (scene) => scene.querySelector('.x-pic img');

// The last picture, for people who asked for less motion.
export const still = ({ st, scene, id, stage, card, focus }) => {
  const r = st.region(source(scene), DOCS[id].box), near = focus ? focus(scene) : null;
  scene.classList.add('clicked', 'pasted', 'done'); if (scene.querySelector('.x-type')) scene.classList.add('sent'); card.classList.add('got'); card.classList.toggle('on', !near && stage.clientWidth > 1064); // below that the card would lie on the window
  st.aimMode(false); st.look(near, 0); st.put(r[0] + r[2], r[1] + r[3]);
};

// The old scene leaves first. While the desktop is empty, the camera and the pointer go back to their start. Then the new scene comes in.
export const enter = async ({ st, time, scene, scenes, tight, first }) => {
  const doc = st.rect(scene.querySelector('.x-doc')), at = [doc[0] + doc[2] * .74, doc[1] + doc[3] * .86], view = tight ? pad(doc, 14) : null;
  if (first) { st.look(view, 0); st.put(...at); } else { scenes.forEach((s) => s.classList.add('off')); st.look(view, 2 * FADE); st.move(...at, 2 * FADE); await time.wait(FADE); }
  reset(scene); scene.classList.remove('off'); await time.wait(first ? 100 : FADE + 50);
};

export const play = async ({ st, time, scene, id, stage, card, tight }) => {
  const q = (s) => scene.querySelector(s), near = tight ? 1.35 : 1.5;
  await keys(stage.querySelector('.x-keys:not(.x-kv)'), time); st.aimMode(true); await time.wait(60);
  // On a smaller stage the camera stays as far away as on the full one, so the same part of the paper is in the picture.
  const r = st.region(source(scene), DOCS[id].box), close = tight ? 1 : 1.5 * Math.min(1, stage.clientWidth / 1240);
  await Promise.all([st.look(pad(r, tight ? 42 : 90, tight ? 50 : 90), 580, close), st.move(r[0], r[1], 540)]);
  await st.drag(r);
  st.aimMode(false); card.classList.add('on'); await time.wait(220); card.classList.add('got'); await time.wait(tight ? 300 : 900);
  // From the text straight to the window where it goes
  const a = st.rect(q('[data-at]')), to = [a[0] + Math.min(a[2] * .3, 130), a[1] + Math.min(a[3] / 2, 22)];
  card.classList.remove('on');   // it leaves first, so it never lies on that window
  await Promise.all([st.look(pad(st.rect(q('[data-look]').closest('.x-win, .x-alert')), tight ? 12 : 44), 720, near), st.move(...to, 720)]);
  await st.press(); scene.classList.add('clicked');
  await keys(stage.querySelector('.x-kv'), time); scene.classList.add('pasted', 'fresh');
  st.move(to[0] + 90, Math.min(to[1] + 130, st.H - 60), 800); await time.wait(350); scene.classList.remove('fresh');
  if (q('.x-type')) { scene.classList.add('sent'); await time.wait(500); scene.classList.add('done'); }
  const next = q('.x-def, .x-btn'); if (next) { const b = mid(st.rect(next)); await st.move(b[0], b[1] + 4, 380); await st.press(); scene.classList.add('done'); }
  await time.wait(q('.x-type') || next ? 800 : 1200);
};
