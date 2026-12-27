import { FEATURES, SETS, US, RIVALS, ARROWS, start, slide, stuck, words, icon, nick, amount, price, dots, speed, tips, count } from './compare_parts.js';

// The header is its own strip, because a table that scrolls sideways cannot keep its header under the page's top bar.
// The strip is only for the eyes. The table has the same header for screen readers.
const quiet = (t) => (t === 'Not listed' ? `<span class="v unlisted">${t}</span>` : t);
const ROWS = [
  ['Design', dots], ['Performance oriented', speed], ['Tools', count],
  ...FEATURES.map((f) => [f.label, (a) => words(a, f.id)]),
  ['Price', price], ['Needs', (a) => quiet(a.macos)], ['License', (a) => quiet(a.license)], ['What it does better', (a) => quiet(a.better)],
];
const table = (apps) => { const all = [US, ...apps]; return `<table style="--n:${apps.length}"><colgroup><col class="cl"><col class="co"><col span="${apps.length - 1}"><col class="cz"></colgroup>
<thead><tr><td></td>${all.map((a) => `<th scope="col"><span class="vh">${a.name}</span></th>`).join('')}</tr></thead>
<tbody>${ROWS.map(([label, value]) => `<tr><th scope="row" class="l"><span>${label}</span></th>${all.map((a) => `<td${a === US ? ' class="o"' : ''}>${value(a)}</td>`).join('')}</tr>`).join('')}</tbody></table>`; };

export const mount = (root) => {
  const box = root.querySelector('.c2'), head = root.querySelector('.c2-h'), body = root.querySelector('.c2-s'), nav = root.querySelector('.c2-n'), pick = root.querySelector('.c2-f');
  nav.innerHTML = ARROWS;
  pick.innerHTML = SETS.map((s, i) => `<button type="button" data-n="${i + 1}">${s.name}</button>`).join('');
  // Every row is as high as its longest text over all apps, not only over the shown ones. So another set never moves anything.
  let heights;
  const measure = () => {
    const all = document.createElement('div'); all.className = 'c2-m'; all.innerHTML = table(RIVALS); body.append(all);
    heights = [...all.querySelectorAll('tbody tr')].map((r) => Math.ceil(r.getBoundingClientRect().height)); all.remove();
  };
  const hold = () => body.querySelectorAll('tbody tr').forEach((r, i) => { r.style.height = heights[i] + 'px'; });
  const again = () => { measure(); hold(); };
  measure();
  const stop = start(root, (apps, life, set) => {
    const top = (a) => `${icon(a, 40)}<b>${nick(a)}</b><small>${amount(a)}</small>`;
    pick.querySelectorAll('button').forEach((b) => b.setAttribute('aria-pressed', +b.dataset.n === set.no));
    life.on(pick, 'click', (e) => { const b = e.target.closest('button'); if (b && +b.dataset.n !== set.no) { box.setAttribute('data-swap', ''); set.use(+b.dataset.n); } });
    head.innerHTML = `<div class="c2-l"></div><div class="c2-o">${top(US)}</div><div class="c2-v"><div>${apps.map((a) => `<div class="c2-a">${top(a)}</div>`).join('')}</div></div>`;
    body.innerHTML = table(apps); hold(); body.scrollLeft = 0;
    slide(life, { box, body, head: head.querySelector('.c2-v'), nav, step: () => body.querySelector('tbody .o + td').offsetWidth });
    stuck(life, box, head);
    life.on(window, 'resize', again); life.on(document.fonts, 'loadingdone', again);
  });
  const close = tips(root);
  return () => { stop(); close(); box.removeAttribute('data-swap'); };
};
