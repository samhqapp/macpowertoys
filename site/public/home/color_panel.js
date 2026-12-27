// The quick panel of the Color Picker part.
import { hex, short, full, ink, hsl, fromHsl, mix, fix, ratio, grade, apca, nameOf, item, FORMATS, PALETTES, WHITE, BLACK, GRAPHITE } from './color_math.js';
const node = (tag, cls) => Object.assign(document.createElement(tag), { className: cls });

/* ---------- Icons ---------- */
const line = (d, w = 2) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
const ICON = {
  copy: line('<path d="M20 7h-3a2 2 0 0 1-2-2V2"/><path d="M9 18a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h7l4 4v10a2 2 0 0 1-2 2Z"/><path d="M3 7.6v12.800A1.600 1.600 0 0 0 4.600 22h9.800"/>'),
  ok: line('<path d="m4 12.500 5 5L20 6.500"/>', 2.4),
  close: line('<path d="M4 4 20 20M20 4 4 20"/>', 3.2),
  pick: line('<path d="m12 9-8.414 8.414A2 2 0 0 0 3 18.828v1.344a2 2 0 0 1-.586 1.414A2 2 0 0 1 3.828 21h1.344a2 2 0 0 0 1.414-.586L15 12"/><path fill="currentColor" d="m18 9 .4.4a1 1 0 1 1-3 3l-3.800-3.800a1 1 0 1 1 3-3l.4.4 3.400-3.400a1 1 0 1 1 3 3z"/>', 1.8),
  search: line('<circle cx="10.500" cy="10.500" r="7"/><path d="m20.500 20.500-4.800-4.800"/>'),
  gear: line('<path d="M9.671 4.136a2.340 2.340 0 0 1 4.659 0 2.340 2.340 0 0 0 3.319 1.915 2.340 2.340 0 0 1 2.330 4.033 2.340 2.340 0 0 0 0 3.831 2.340 2.340 0 0 1-2.330 4.033 2.340 2.340 0 0 0-3.319 1.915 2.340 2.340 0 0 1-4.659 0 2.340 2.340 0 0 0-3.320-1.915 2.340 2.340 0 0 1-2.330-4.033 2.340 2.340 0 0 0 0-3.831A2.340 2.340 0 0 1 6.350 6.051a2.340 2.340 0 0 0 3.319-1.915"/><circle cx="12" cy="12" r="3"/>'),
  folder: line('<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.900a2 2 0 0 1-1.690-.9L9.600 3.900A2 2 0 0 0 7.930 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2ZM2 10h20"/>'),
  next: line('<path d="m9 5 7 7-7 7"/>', 2.4),
  eye: line('<path d="M2 12s3.600-7 10-7 10 7 10 7-3.600 7-10 7S2 12 2 12Z"/><circle cx="12" cy="12" r="3"/>'), send: line('<path d="m3 11 19-9-9 19-2-8z"/>'),
  tray: line('<path d="M12 3v12M8 11l4 4 4-4M8 7H6a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-2"/>'), shift: line('<path d="M12 4 4.500 12H9v7h6v-7h4.500z"/>', 2.2),
};

/* ---------- Joined stack of colors. A new color goes on top, the others move down, the last one leaves. ---------- */
const stack = (host, { count = 5, first, each, last, items, format = 'HEX', sub = () => 'Just now', copies = false, onSelect = () => {} }) => {
  let list = [], z = 1000, f = format, sel = null; const tops = (i) => (i >= count ? first + (count - 2) * each + last : i ? first + (i - 1) * each : 0); host.classList.add('ck-stack'); host.style.height = `${first + (count - 2) * each + last}px`;
  const paint = (o) => { const e = o.el, v = short(o.c, f); e.style.setProperty('--b', hex(o.c)); e.style.setProperty('--i', ink(o.c)); e.setAttribute('aria-label', `${o.name}, ${hex(o.c)}${copies ? '. Copy' : ''}`); if (copies) e.dataset.copy = full(o.c, f); e.innerHTML = `<span class="s1"><b>${o.name}</b><i>${sub(o)}</i><em class="${v.length > 12 ? 'long' : ''}">${v}</em></span>${first > each ? `<span class="s2"><b>${o.name}</b><i>${sub(o)}</i><em class="${v.length > 12 ? 'long' : ''}">${v}</em></span>` : ''}`; };
  const make = (o) => { o = { ...o }; o.el = node('button', 'ck-band'); o.el.type = 'button'; o.el.style.zIndex = z--; o.el.addEventListener('click', () => choose(o)); paint(o); return o; };
  const lay = () => list.forEach((o, i) => { o.el.style.transform = `translateY(${tops(i)}px)`; o.el.classList.toggle('top', i === 0 && first > each); o.el.classList.toggle('on', o === sel); o.el.tabIndex = i < count ? 0 : -1; });
  const choose = (o) => { sel = o; lay(); onSelect(o); };
  const api = {
    // A color that is already here moves to the top, as in the app. Returns null when it was at the top.
    add(o) { const at = list.findIndex((x) => hex(x.c) === hex(o.c)); if (!at) { choose(list[0]); return null; } if (at > 0) list.splice(at, 1)[0].el.remove(); const n = make(o); n.el.style.transform = 'translateY(-60%)'; host.append(n.el); n.el.offsetWidth; list.unshift(n); choose(n); for (const x of list.splice(count + 1)) x.el.remove(); return n; },
    set(arr) { list.forEach((o) => o.el.remove()); z = 1000; list = arr.slice(0, count).reverse().map(make).reverse(); list.forEach((o) => host.append(o.el)); host.classList.add('now'); choose(list[0]); host.offsetWidth; host.classList.remove('now'); },
    get now() { return sel; }, get items() { return list; }, format(v) { f = v; list.forEach(paint); }, recolor(c) { sel.c = c; sel.name = nameOf(c); paint(sel); },
  };
  api.set(items); return api;
};

/* ---------- The editor: hue, saturation and opacity of one color ({ c, a, hsl }). hsl keeps the hue while the color is gray. ---------- */
const grad = (...c) => `linear-gradient(90deg,${c.join()})`, slide = (k, name, v, max, unit, bg) => `<label><span>${name}</span><output>${v}${unit}</output><input class="ck-in" type="range" min="0" max="${max}" value="${v}" data-k="${k}" style="--bg:${bg}"></label>`;
const tints = (c) => [mix(c, WHITE, .6), mix(c, WHITE, .3), c, mix(c, BLACK, .3), mix(c, BLACK, .6)];
const sliders = (o) => { const [h, s, l] = o.hsl || hsl(o.c); return slide('h', 'Hue', Math.round(h), 360, '°', grad('#f22424', '#f2f224', '#24f224', '#24f2f2', '#2424f2', '#f224f2', '#f22424')) + slide('s', 'Saturation', Math.round(s * 100), 100, '%', grad(hex(fromHsl([h, 0, l])), hex(fromHsl([h, 1, l])))) + slide('a', 'Opacity', o.a ?? 100, 100, '%', grad('#ececec', hex(o.c))); };
// Takes the value of a moved slider. Returns the new color, or nothing when only the opacity changed.
const slid = (host, input, o) => {
  const k = input.dataset.k, v = +input.value; input.previousElementSibling.textContent = v + (k === 'h' ? '°' : '%'); if (k === 'a') { o.a = v; return null; }
  const [h, s, l] = o.hsl || hsl(o.c), n = o.hsl = k === 'h' ? [v, s, l] : [h, v / 100, l], c = fromHsl(n), bg = (x, b) => host.querySelector(`[data-k="${x}"]`).style.setProperty('--bg', b);
  bg('s', grad(hex(fromHsl([n[0], 0, l])), hex(fromHsl([n[0], 1, l])))); bg('a', grad('#ececec', hex(c))); return c;
};

/* ---------- The quick panel in the Paint Stack design, as the app draws it. 340 points wide. ---------- */
export const panel = (host, { items, tab = 'Check', onPickButton = () => {}, inert = false }) => {
  let f = 'HEX', t = tab, st; const q = (s) => host.querySelector(s), qa = (s) => [...host.querySelectorAll(s)];
  host.classList.add('ck-panel'); if (inert) host.inert = true;
  host.innerHTML = `<span class="ck-x" aria-hidden="true">${ICON.close}</span><div class="s0"></div><div class="ff"><div class="ck-seg" role="group" aria-label="Format">${FORMATS.map((n) => `<button type="button" data-f="${n}">${n}</button>`).join('')}</div><button type="button" class="cb" data-copy=""><span>${ICON.copy}Copy</span><span>${ICON.ok}Copied</span></button></div>
<button type="button" class="pb">${ICON.pick}<b>Pick a color</b><i>${ICON.shift}⌘3</i></button>
<div class="ps">${PALETTES.slice(0, 4).map((p, i) => `<button type="button" data-p="${i}" aria-label="Show the palette ${p.name}"><span>${p.items.map((o) => `<i style="background:${hex(o.c)}"></i>`).join('')}</span><b>${p.name}</b></button>`).join('')}</div>
<div class="al">All 5 palettes ${ICON.next}</div><div class="tt"><div role="group" aria-label="Tools">${['Check', 'Edit', 'Export'].map((n) => `<button type="button" data-t="${n}">${n}</button>`).join('')}</div>${ICON.folder}</div><div class="tb2"></div>
<div class="bt" aria-hidden="true"><span>${ICON.search}Search colors<i>⌘F</i></span><u>${ICON.gear}</u></div>`;
  const chip = (text, name, c) => { const r = ratio(text, c), k = grade(r); return `<div class="cc" title="${name} text: ${r.toFixed(1)} : 1, Lc ${apca(text, c)}"><b style="background:${hex(c)};color:${hex(text)}">Aa</b><em class="${k === 'Fail' ? 'no' : k === 'AA large' ? 'mid' : ''}">${k}</em>${r < 4.5 ? `<button type="button" data-fix="${name}" aria-label="Change to the nearest color that passes with ${name.toLowerCase()} text">Fix</button>` : ''}</div>`; };
  const body = () => {
    const c = st.now.c, box = q('.tb2');
    box.innerHTML = t === 'Check' ? `<div class="ck2">${chip(WHITE, 'White', c)}${chip(GRAPHITE, 'Graphite', c)}<i>${ICON.eye}</i><i>${ICON.send}</i></div>`
      : t === 'Export' ? `<div class="ex">${['ASE', 'CLR', 'JSON', 'CSS'].map((n) => `<b>${n}</b>`).join('')}<b>${ICON.tray}</b></div>`
        : `<div class="ed">${sliders(st.now)}<div class="ts">${tints(c).map((v) => `<button type="button" data-copy="${hex(v)}" style="background:${hex(v)};color:${ink(v)}">${hex(v).slice(1)}</button>`).join('')}</div></div>`;
  };
  const sync = () => { qa('[data-f]').forEach((b) => b.setAttribute('aria-pressed', b.dataset.f === f)); qa('[data-t]').forEach((b) => b.setAttribute('aria-pressed', b.dataset.t === t)); const b = q('.cb'); b.dataset.copy = full(st.now.c, f, st.now.a); b.classList.remove('done'); body(); };
  st = stack(q('.s0'), { count: 5, first: 112, each: 56, last: 80, items, onSelect: () => st && sync() }); sync();
  host.addEventListener('click', (e) => {
    const b = e.target.closest('button'); if (!b) return; const d = b.dataset;
    if (d.f) { f = d.f; st.format(f); sync(); } else if (d.t) { t = d.t; sync(); } else if (d.p) st.set(PALETTES[+d.p].items); else if (d.fix) { st.now.hsl = null; st.recolor(fix(st.now.c, d.fix === 'White' ? WHITE : GRAPHITE)); sync(); } else if (b.matches('.pb')) onPickButton();
  });
  host.addEventListener('input', (e) => {
    const o = st.now, c = slid(host, e.target, o); if (c) st.recolor(c); q('.cb').dataset.copy = full(o.c, f, o.a);
    qa('.ts button').forEach((b, i) => { const v = tints(o.c)[i]; b.style.cssText = `background:${hex(v)};color:${ink(v)}`; b.textContent = hex(v).slice(1); b.dataset.copy = hex(v); });
  });
  return { add: (c) => st.add(item(c)), set: st.set, get now() { return st.now; } };
};
