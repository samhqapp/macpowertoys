import { playButton } from './play.js';
import { TINTS } from './notes_note.js';
import { desktop, tile } from './notes_desktop.js';

const NAMES = { pink: 'Pink', green: 'Green', yellow: 'Yellow', blue: 'Blue', purple: 'Purple' };
const EDGE = { top: 'M3 9h18', left: 'M9 3v18', right: 'M15 3v18', bottom: 'M3 15h18' };

/* The card with the settings of a note. It goes to the other side when a note or the tabs come to its side. */
const options = (f, d) => {
  const seg = (id, label, list) => `<div class="seg" role="group" aria-label="${label}" data-o="${id}">${list.map(([v, h, t]) => `<button type="button" data-v="${v}" aria-pressed="false"${t ? ` aria-label="${t}" title="${t}"` : ''}>${h}</button>`).join('')}</div>`;
  const ROWS = {
    edge: `<div class="row"><span>Tabs</span>${seg('edge', 'Edge of the screen for the tabs', ['top', 'left', 'right', 'bottom'].map((k) => [k, `<svg class="ic lu" viewBox="0 0 24 24" aria-hidden="true"><rect width="18" height="18" x="3" y="3" rx="3"/><path d="${EDGE[k]}"/></svg>`, k[0].toUpperCase() + k.slice(1)]))}</div>`,
    look: `<div class="row"><span>Look</span>${seg('look', 'Look of the notes', [['light', '<span>Light</span>'], ['dark', '<span>Dark</span>']])}</div>`,
    tint: `<div class="row"><span>Note color</span><div class="nx-dots" role="group" aria-label="Color of the open note" data-o="tint">${Object.keys(TINTS).map((k) => `<button type="button" data-v="${k}" aria-pressed="false" aria-label="${NAMES[k]}" title="${NAMES[k]}" style="--t:${TINTS[k][0]}"></button>`).join('')}</div></div>`,
    size: `<div class="row"><span>Text size</span>${seg('size', 'Text size', [['s', '<span style="font-size:12px">A</span>', 'Small'], ['m', '<span style="font-size:15px">A</span>', 'Medium'], ['l', '<span style="font-size:18px">A</span>', 'Large']])}</div>`,
    tuck: '<label class="row"><span>Tuck the tabs into the edge</span><input type="checkbox" class="sw" role="switch"></label>',
  };
  f.classList.add('float', 'nx-float'); f.setAttribute('role', 'group'); f.setAttribute('aria-label', 'Options for the notes'); f.innerHTML = Object.values(ROWS).join('');
  f.addEventListener('click', (e) => { const b = e.target.closest('[data-v]'); if (!b) return; const k = b.parentElement.dataset.o; d[{ edge: 'edge_' }[k] || k](b.dataset.v); });
  const sw = $('.sw', f); sw?.addEventListener('change', () => d.tuck(sw.checked));
  const root = f.parentElement;
  const place = () => {
    const now = { edge: d.edge, look: d.box.classList.contains('dark') ? 'dark' : 'light', tint: d.cur.tint, size: d.box.dataset.size };
    $$('[data-o]', f).forEach((g) => $$('button', g).forEach((b) => b.setAttribute('aria-pressed', b.dataset.v === now[g.dataset.o]))); if (sw) sw.checked = d.box.classList.contains('tuck');
    const W = d.box.clientWidth, was = root.dataset.side || 'right', n = d.opened.length ? d.cur : null;
    const b = d.box.getBoundingClientRect(), r = f.getBoundingClientRect(), top = r.top - b.top, w = f.offsetWidth, h = f.offsetHeight;
    const over = (x) => [...d.opened.map((m) => ({ x: m.x, y: m.y, w: m.e.offsetWidth, h: m.e.offsetHeight })), d.rel(d.strip)].reduce((s, q) => s + Math.max(0, Math.min(x + w, q.x + q.w) - Math.max(x, q.x)) * Math.max(0, Math.min(top + h, q.y + q.h) - Math.max(top, q.y)), 0);
    let R = over(W - w), L = over(0); const c = n ? (n.x + n.e.offsetWidth / 2) / W : .5;
    if (c > .57) R += 6e4; if (c < .43) L += 6e4; if (d.edge === 'right') R += 3e4; if (d.edge === 'left') L += 3e4; if (was === 'right') L += 2500; else R += 2500; // it stays where it is when both sides are equal
    root.dataset.side = R > L ? 'left' : 'right';
  };
  d.on(place); return place;
};

export const mount = (root) => {
  const d = desktop($('.nx-desk', root), { open: 1 }); options($('.nx-opt', root), d); $$('[data-tile]', root).forEach(tile);
  // Only the cat moves by itself. Its picture is inert, so the button is a child of the card around it.
  const cat = $('[data-tile="cat"]', root).parentElement;
  const p = playButton(cat, (paused) => { cat.classList.add('nx-go'); cat.classList.toggle('nx-hold', paused); }, { paused: calm });
  return () => { p.off(); d.stop(); };
};
