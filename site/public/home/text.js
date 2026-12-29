import { DOCS, DEST, docWin, result, POINTER, SHADE, KEYS, clock, makeStage, calm } from './text_stage.js';
import { enter, play, still, reset } from './text_play.js';
import { caps } from './keys.js';
import { playButton } from './play.js';
const IDS = ['receipt', 'contract', 'sign', 'label', 'tag'];
const THUMB = { receipt: ['120px', '-22px -20px'], contract: ['92px', '-10px -22px'], sign: ['118px', '-52px -72px'], label: ['82px', '-12px -8px'], tag: ['84px', '-13px -34px'] };

// The first one is the shortcut the app starts with. The app accepts any key together with Control, Option or Command.
const COMBOS = ['shift cmd 2', 'opt space', 'ctrl opt C', 'opt cmd F6'];
// Every 2 seconds the next shortcut is pressed: the keys go down one after the other and come up together.
const shortcuts = (box) => {
  box.innerHTML = COMBOS.map((c, i) => `<div class="kc-row${i ? '' : ' on'}">${caps(c)}</div>`).join('');
  const time = clock(box), rows = [...box.children]; let on = true; time.hold(calm);
  (async () => { for (let i = 0; on; i = (i + 1) % rows.length) {
    rows.forEach((r, k) => r.classList.toggle('on', k === i)); await time.wait(720);
    for (const k of rows[i].children) { k.classList.add('hit'); await time.wait(110); }
    await time.wait(400 + (3 - rows[i].children.length) * 110); for (const k of rows[i].children) k.classList.remove('hit'); await time.wait(550);
  } })();
  return { hold: time.hold, stop() { on = false; time.stop(); } };
};

export const mount = (root) => {
  const heads = shortcuts(root.querySelector('.x-combos'));
  const stage = root.querySelector('.x-stage'), world = root.querySelector('.x-world'), pick = root.querySelector('.x-pick');
  world.setAttribute('role', 'img');
  world.innerHTML = IDS.map((id) => `<div class="x-scene off" data-id="${id}">${docWin(id)}${DEST[id]()}</div>`).join('') + SHADE + POINTER;
  stage.insertAdjacentHTML('beforeend', IDS.map(result).join('') + KEYS); [...stage.children].forEach((e) => { if (e !== world) e.setAttribute('aria-hidden', 'true'); });
  pick.innerHTML = IDS.map((id) => `<button type="button" data-id="${id}" aria-pressed="false"><span class="x-th" style="--pic:url(/assets/home/text/${id}.webp);--small:url(/assets/home/text/${id}_240.avif);--z:${THUMB[id][0]};--p:${THUMB[id][1]}"></span><span><b>${DOCS[id].name}</b><small>${DOCS[id].to}</small></span></button>`).join('');
  const time = clock(stage), st = makeStage(stage, 1240, 720, time), scenes = [...world.querySelectorAll('.x-scene')], cards = [...stage.querySelectorAll('.x-res-card')], buttons = [...pick.children];
  let run = 0, now = 0, paused = calm, asStill = false;   // asStill: an example that was chosen while the film was paused shows its last picture
  const show = async (i) => {
    const me = ++run, id = IDS[now = i]; time.clear(); asStill = paused; st.aimMode(false); stage.querySelectorAll('.x-keys').forEach((k) => k.classList.remove('on'));
    cards.forEach((c) => c.classList.remove('on', 'got')); buttons.forEach((b, k) => b.setAttribute('aria-pressed', k === i));
    world.setAttribute('aria-label', `${DOCS[id].alt}. The text is copied and pasted: ${DOCS[id].lines.join(', ').replaceAll('\t', ' ')}`);
    const tight = stage.clientWidth < 700, o = { st, time, scene: scenes[i], scenes, id, stage, card: cards[i], tight, first: me === 1 };
    if (paused) { reset(scenes[i]); scenes.forEach((s, k) => s.classList.toggle('off', k !== i)); return still({ ...o, focus: (s) => (tight ? st.rect(s.querySelector('[data-look]')) : null) }); }
    await enter(o); await play(o); if (me === run) show((i + 1) % IDS.length);
  };
  const click = (e) => { const b = e.target.closest('button'); if (b) show(buttons.indexOf(b)); }; pick.addEventListener('click', click);
  // One button stops the film and the key caps beside the title.
  const hold = (on) => { paused = on; time.hold(on); heads.hold(on); stage.classList.toggle('held', on); if (!on && asStill) show(now); };
  const button = playButton(stage, hold, { paused });
  show(0); time.hold(paused);
  return () => { run++; button.off(); heads.stop(); time.stop(); st.stop(); pick.removeEventListener('click', click); };
};
