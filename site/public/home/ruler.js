import { browser, menubar } from './mac.js';
import { film, boxOf } from './ruler_film.js';
await document.fonts.load('600 15px "MW Host"'); // the film measures the text of a button

const PRINTS = [['ridge', 'Blue ridge', '40 x 30 cm', 64], ['night', 'Night dune', '50 x 40 cm', 78], ['water', 'Open water', '30 x 40 cm', 58], ['red', 'Red dunes', '40 x 30 cm', 72]];
const pic = (name) => `<picture><source type="image/avif" srcset="/assets/home/ruler/print_${name}.avif"><img class="wait" ${name === 'dunes' ? 'width="1600" height="1067"' : 'width="280" height="280"'} src="/assets/home/ruler/print_${name}.webp" alt="" loading="lazy"></picture>`;
const button = (text) => `<div class="pr-ask"><span>${text}</span></div>`;
const page = (items, small, tall) => `<div class="pr"><div class="pr-h"><b>Sunday Prints</b><span>Dunes</span><span>Sea</span><span>Mountains</span>${small ? button('Browse all') : ''}</div>
  <div class="pr-m"><div class="pr-art">${pic('dunes')}</div>
  <div class="pr-bag"><div class="pr-t">Your bag</div><div class="pr-list">${items.map(([img, name, size, price], i) => `<div class="pr-i${i === 1 ? ' pr-out' : ''}">${pic(img)}<span>${name}<em>${size}</em></span><b>$${price}</b></div>`).join('')}</div>
    <div class="pr-sum"><span>Total</span><span>$${items.reduce((n, i) => n + i[3], 0)}</span></div><div class="pr-buy">Check out</div></div>
  ${small ? '' : `<div class="pr-name"><div><b>Ridges at noon</b><span>Print on cotton paper, ${tall ? '60 x 90' : '90 x 60'} cm</span></div>${button('Buy framed')}</div>`}</div></div>`;

// Each desk has the shape of the card, so the first picture shows the whole desk and cuts nothing.
const start = (root, state) => {
  const $1 = (q) => root.querySelector(q), view = $1('.rk'), world = $1('.rk-w'), A = view.clientWidth / view.clientHeight || 1.6, small = view.clientWidth < 500;
  const size = small ? [Math.max(420, Math.round(558 * A)), Math.max(640, Math.round(420 / A))] : [Math.max(830, Math.round(860 * A)), 860], mid = !small && size[0] < 1120;
  view.classList.toggle('small', small); view.classList.toggle('mid', mid); [world.style.width, world.style.height] = size.map((n) => n + 'px');
  $1('.rk-menu').innerHTML = menubar({ app: 'MacPowerToys', menus: ['File', 'Edit', 'View', 'Actions', 'Utilities', 'Window', 'Help'] });
  $1('.rk-at').innerHTML = browser({ url: 'localhost:5173', page: page(small ? PRINTS.slice(0, 3) : PRINTS, small, mid) });
  // The box of the label holds exactly the ink of its letters, so the marks end at the B and at the l.
  const label = $1('.pr-ask span'), g = document.createElement('canvas').getContext('2d'); g.font = getComputedStyle(label).font;
  const ink = g.measureText(label.textContent); label.style.width = Math.round(ink.actualBoundingBoxLeft + ink.actualBoundingBoxRight) + 'px'; label.style.textIndent = ink.actualBoundingBoxLeft + 'px';

  const [win, buy, bag, ask, text, list, out, art] = ['.rk-at', '.pr-buy', '.pr-bag', '.pr-ask', '.pr-ask span', '.pr-list', '.pr-out img', '.pr-art'].map((q) => boxOf(world, $1(q))), below = bag.y + bag.h - buy.y - buy.h;
  console.assert(buy.w === (small ? 328 : 352) && buy.h === 52 && below === 24 && text.x - ask.x === 24 && ask.x + ask.w - text.x - text.w === 32 && out.x === list.x, 'the page has the sizes the film shows', buy, below, ask, text, out);
  // A picture of the camera: at least this box, in the shape of the card, and inside the browser window where it fits. ax, ay: where the box sits in it.
  const shot = (x, y, w, h, ax = .5, ay = .5) => {
    const W = Math.max(w, h * A), H = W / A, keep = (at, all, from, room) => (all > room ? at : clamp(at, from, from + room - all));
    return { x: keep(x - (W - w) * ax, W, win.x, win.w), y: keep(y - (H - h) * ay, H, win.y, win.h), w: W, h: H };
  };
  const len = small ? [346, 236] : [390, 312], zero = small || mid ? [small ? list.x : art.x + 50, list.y] : [art.x + art.w - 460, 300], open = { x: 0, y: 0, w: size[0], h: size[0] / A };

  return film(view, {
    ...state, size, short: [200, 200], zero, pointer: [zero[0] + 192, zero[1] - 21], open, first: { cap: '', center: 'no', line: 'no' },
    onSet: (key, v) => { if (key === 'center' || key === 'line') view.dataset[key] = v; },
    plan: (s) => {
      // 200 points is the shortest ruler of the app. Both are pulled longer first.
      s.show(1, .3); s.mark('open'); s.set('cap', 'Any length'); s.wait(.2); s.pull(0, len[0], .5); s.pull(1, len[1], .38);
      // Size of one button. A card of this shape would cut through the names in the third row, so the camera stands a little farther away.
      const high = 456 / A > 395 && 456 / A < 464 ? 464 : 236;
      s.set('cap', 'Size', .3); s.carry(buy.tl, small ? shot(0, buy.y, size[0], 200) : shot(buy.x - 48, buy.y - 138, 456, high, 0, 0)); s.measure(buy); s.mark('still'); s.wait(.8);
      // Space below it.
      const x = small ? buy.x + 74 : buy.x + buy.w - 74; s.set('cap', 'Spacing', .2); s.look(small ? shot(win.x, buy.y - 60, 262, 170) : shot(buy.x + 75, buy.y - 52, 330, 152, 0, 0), .7);
      s.space('under', 1, [x, buy.y + buy.h], bag.y + bag.h, .35); s.go([x - (small ? 20 : 60), bag.y + bag.h + 24], .22); s.wait(.7);
      // Space on both sides of a label: 24 and 32. The marks go away, the label moves 4 px, and the new marks say 28 and 28.
      const y = Math.round(ask.c[1]), right = text.x + text.w, near = small ? 215 : 400;
      s.set('cap', 'Centering', .3); s.clear('under'); s.look(shot(ask.c[0] - near / 2, y - 90, near, 180), .95);
      s.space('left', 0, [ask.x, y], text.x, .35); s.space('right', 0, [right, y], ask.x + ask.w, .35); s.wait(.8);
      s.clear('left', 'right'); s.set('center', 'yes', .15); s.go([ask.c[0], ask.y + ask.h + 26], .45);
      s.place('left2', 0, y, [ask.x, text.x + 4]); s.place('right2', 0, y, [right + 4, ask.x + ask.w]); s.wait(1.1);
      // The straight edge of the ruler along a list: one picture is 12 px away from it.
      // The box ends where the word at the bottom covers no text, and it never cuts through the prices.
      const top = list.y - (small ? 69 : 44), end = list.y + (small ? 199 : A < 1.5 ? 308 : 208), wide = (end - top) * A - 44;
      s.set('cap', 'Alignment', .5); s.clear('left2', 'right2');
      s.carry(list.tl, shot(list.x - 44, top, small ? 200 : A >= 1.5 ? 460 : wide > 305 && wide < 364 ? 408 : 0, end - top, 0, 1), small || mid ? undefined : [-21, 120]);
      s.space('gap', 0, [list.x, out.y + Math.round(out.h * .75)], list.x + 12, .35); s.wait(1);
      s.clear('gap'); s.set('line', 'yes', .15); s.go([list.x - 20, list.y + 132], .4); s.wait(.9);
      // Closing the rulers takes the marks away too. Then the desk goes back for the next round.
      s.set('cap', ''); s.look(open, .8); s.show(0, .2); s.set('tool', 'arrow'); s.set('center', 'no', .2); s.set('line', 'no', .2); s.home(.6); s.set('tool', 'ruler');
    },
  });
};
export const mount = (root) => {
  const view = root.querySelector('.rk'), shape = () => view.clientWidth + 'x' + view.clientHeight; let now = start(root), made = shape(), wait = 0;
  // A turned phone or a resized window gets a new desk, and the film goes on where it was.
  const turn = new ResizeObserver(() => { clearTimeout(wait); wait = setTimeout(() => { if (shape() === made || !view.clientWidth) return; const state = now.state(); now.stop(); made = shape(); now = start(root, state); }, 150); });
  turn.observe(view);
  return () => { turn.disconnect(); clearTimeout(wait); now.stop(); };
};
