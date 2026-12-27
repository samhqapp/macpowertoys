// The film of Window Control: keys move the front window, a click changes the group. The visitor can take over at any moment.
import { cap } from './keys.js';
import { playButton } from './play.js';
import { desk, PLACES, calm, wait } from './window_desktop.js';

// Place and window, or 'go' and group. A phone shows two windows at most.
const STORY = [['left', 'browser'], ['right', 'editor'], ['tl', 'browser'], ['tr', 'editor'], ['bl', 'terminal'], ['br', 'viewer'], ['first', 'browser'], ['mid', 'editor'], ['last', 'terminal'], ['two', 'browser'], ['go', 'mail'], ['wl', 'mail'], ['go', 'photos'], ['center', 'photos'], ['go', 'site']];
const PHONE = [['left', 'browser'], ['right', 'editor'], ['tl', 'browser'], ['br', 'editor'], ['last', 'editor'], ['two', 'browser'], ['go', 'mail'], ['wl', 'mail'], ['go', 'photos'], ['center', 'photos'], ['go', 'site']];
const TIME = { left: 1250, right: 1250, two: 1400, wl: 1350, center: 1350 }, SHORT = 980, AGAIN = 8000;
const TURN = { up: 0, right: 90, down: 180, left: 270 };
const key = (k) => cap(k in TURN ? `<svg class="ka" viewBox="0 0 12 12" aria-hidden="true"><path transform="rotate(${TURN[k]} 6 6)" d="M6 2.200 10.600 9.600H1.400z" fill="currentColor" stroke="currentColor" stroke-width="1.400" stroke-linejoin="round"/></svg>` : k);
const row = (keys) => `<span class="kc-row">${keys.map(key).join('')}</span>`;
const SAY = { ctrl: 'Control', opt: 'Option', cmd: 'Command', left: 'Left Arrow', right: 'Right Arrow', up: 'Up Arrow', down: 'Down Arrow' };

const title = ({ name, own }) => `<b>${name}</b>${own ? '<em>your own shortcut</em>' : ''}`;

function film(box, list, hud) {
  const d = desk(box); let turn = 0, step = 0, seen = false, paused = calm.matches, taken = 0;
  if (paused) { step = 2; for (const [place, name] of [['right', 'editor'], ['left', 'browser']]) { d.raise(name); d.place(place); } }   // the still picture shows the result of the first two steps
  const button = playButton(box, (on) => { paused = on; clearTimeout(taken); taken = 0; halt(); if (!paused) play(0, true); }, { paused });
  // The panel gets wider at once, so its words are never cut. Only a panel in view gets narrower slowly.
  const panel = hud.firstElementChild, grow = new ResizeObserver(() => {
    const now = getComputedStyle(hud), w = panel.offsetWidth; hud.style.transition = w > parseFloat(now.width) || now.opacity < .5 ? 'opacity .16s' : ''; hud.style.width = w + 'px';
  }); grow.observe(panel);
  list.innerHTML = Object.entries(PLACES).map(([id, { name, keys, own, at: [x, y, w, h] }]) => `<button type="button" data-place="${id}" aria-label="${name}: ${own ? 'your own keys' : keys.map((k) => SAY[k]).join(' ')}"><span class="wk-s"><i style="left:${3 + x * 40 + (x ? .5 : 0)}px;top:${3 + y * 24 + (y ? .5 : 0)}px;width:${w * 40 - (w < 1 ? .5 : 0)}px;height:${h * 24 - (h < 1 ? .5 : 0)}px"></i></span><b>${name}</b>${own ? '<em>Your own keys</em>' : row(keys)}</button>`).join('');
  const mark = (id) => { for (const b of list.children) b.classList.toggle('on', b.dataset.place === id); };
  const mods = () => hud.querySelectorAll('.kc-m');
  const quiet = () => { hud.classList.remove('on'); mark(); };

  // The keys go down one after the other, and the window moves with the last one. Keys that are already down stay down.
  const strike = async (id, fast) => {
    const mine = turn, { keys } = PLACES[id], sign = keys.slice(0, -1).join(), down = hud.dataset.mods === sign && hud.classList.contains('on') && mods()[0]?.classList.contains('hit');
    if (down) { hud.querySelector('.kc:last-child').outerHTML = key(keys.at(-1)); hud.querySelector('.wk-t').innerHTML = title(PLACES[id]); } else { panel.innerHTML = `${row(keys)}<div class="wk-t">${title(PLACES[id])}</div>`; hud.dataset.mods = sign; }    hud.classList.add('on'); mark(id); const final = hud.querySelector('.kc:last-child');
    if (!down) { await wait(fast ? 40 : 240); for (const m of mods()) { if (mine !== turn) return; m.classList.add('hit'); await wait(fast ? 25 : 55); } } else await wait(fast ? 40 : 170);
    if (mine !== turn) return; final.classList.add('hit'); d.place(id); await wait(360); final.classList.remove('hit');
  };
  const let_go = () => mods().forEach((m) => m.classList.remove('hit'));

  const click = async (id, fresh) => {
    const mine = turn, shown = !box.matches(':hover') || !matchMedia('(hover: hover)').matches; quiet(); d.arrow(shown); d.aim(id, 620); await wait(shown ? 560 : 120); if (mine !== turn) return;
    d.light(id); await wait(170); if (mine !== turn) return; d.go(id, fresh); await wait(260); if (mine !== turn) return;
    d.aim([.4, .62], 700); await wait(420); if (mine === turn) d.arrow(false); await wait(260);
  };
  // fast: the first keys go down at once, because the visitor has just pressed Play.
  const play = async (first = 0, fast = false) => {
    const mine = ++turn; await wait(first);
    while (mine === turn) {
      const story = d.phone ? PHONE : STORY; step %= story.length; const [what, on] = story[step];
      if (what === 'go' ? d.active === on : d.in(on, what)) { step++; continue; }   // already done before a pause or by the visitor
      if (what === 'go') await click(on, on !== 'site');
      else {
        if (!d.has(on)) { await click(['mail', 'photos'].includes(on) ? on : 'site', false); if (mine !== turn) return; }
        d.raise(on); const t0 = performance.now(); await strike(what, fast); fast = false; if (mine !== turn) return;
        const next = story[(step + 1) % story.length][0], same = PLACES[next]?.keys.slice(0, -1).join() === PLACES[what].keys.slice(0, -1).join(); if (!same) { await wait(160); if (mine !== turn) return; let_go(); }
        await wait((TIME[what] || SHORT) - (performance.now() - t0));
      }
      if (mine === turn) step++;
    }
  };
  const halt = () => { turn++; d.arrow(false); d.light(); let_go(); };
  const again = () => { taken = 0; if (!seen || paused) return; d.reset(); step = 0; play(); };
  const take = () => { halt(); clearTimeout(taken); taken = setTimeout(again, AGAIN); };

  const onBox = (e) => { if (e.target.closest('.wc-c, .wc-w') && (e.type === 'click' || e.pointerType === 'mouse')) { take(); quiet(); } };
  const onList = async (e) => { const b = e.target.closest('button'); if (!b) return; take(); const mine = turn; await strike(b.dataset.place, true); if (mine !== turn) return; await wait(200); if (mine !== turn) return; let_go(); await wait(1500); if (mine === turn) quiet(); };
  // The visitor's own pointer is over the desktop: the pointer of the film goes away.
  box.addEventListener('pointermove', (e) => { if (e.pointerType === 'mouse') d.arrow(false); });
  box.addEventListener('pointerdown', onBox); box.addEventListener('click', onBox); list.addEventListener('click', onList);  const io = new IntersectionObserver(([e]) => { const was = seen; seen = e.isIntersecting; if (seen && !was && !paused && !taken) play(700); if (!seen && was && !taken) halt(); }, { threshold: .3 }); io.observe(box);
  return () => { halt(); clearTimeout(taken); io.disconnect(); grow.disconnect(); button.off(); d.stop(); };
}

export const mount = (root) => film(root.querySelector('.desk2'), root.querySelector('.wk'), root.querySelector('.wk-h'));
