// One note of the Notes part: lines that you can edit, tick, fold and add. Uses $, $$, el and clamp from page.js.
export const D = '/assets/home/notes/', TINTS = { pink: ['#F2AECB', '#F0C9DA', '#C4417F'], green: ['#A6DDB6', '#C2E3CB', '#238F4C'], yellow: ['#DEC97F', '#E5D8AD', '#8a6606'], blue: ['#A9C9F4', '#C3D8F5', '#2F66BA'], purple: ['#CDB9EF', '#DBD0F0', '#7A4FC4'] };
// h: heading, t: task, p: line, s: section, b: table, i: picture
export const SHEETS = [
  ['Today', 'pink', [['t', 'Call Emma', 0, '9:30'], ['t', 'Water the plants', 1], ['t', 'Book the dentist'], ['t', 'Send Jake the photos']]],
  ['Groceries', 'green', [['h', 'Saturday dinner'], ['t', 'Salmon', 1], ['t', 'Lemons', 1], ['t', 'Fresh dill'], ['t', 'Sourdough'], ['t', 'Something sweet for Emma'], ['s', 'Jake brings the wine', 'And the big salad bowl']]],
  ['Lake trip', 'yellow', [['h', 'The cabin'], ['p', 'Jake found it, right on the lake'], ['i'], ['h', 'Packing'], ['t', 'Tent', 1], ['t', 'Fishing rods'], ['t', 'Sunscreen']]],
  ['Budget', 'blue', [['p', 'Cabin weekend, split three ways'], ['b', ['Cabin', '$240'], ['Food', '$85'], ['Canoe', '$60']]]],
  ['Home', 'purple', [['h', 'Kitchen'], ['t', 'Fix the tap', 1], ['t', 'Paint the shelf'], ['t', 'New lamp over the table'], ['h', 'Garden'], ['t', 'Buy tomato seeds', 1], ['t', 'Water the roses']]],
];
const CHEV = '<svg class="ic" viewBox="0 0 16 16" aria-hidden="true"><path d="m3 6 5 5 5-5"/></svg>', TICK = '<svg class="ic" viewBox="0 0 16 16" aria-hidden="true"><path d="m3 8.6 3.2 3.2L13 4.8"/></svg>';
const caret = (x, at) => { x.focus({ preventScroll: true }); const n = x.firstChild; if (n) getSelection().collapse(n, Math.min(at, n.length)); };
const caretAt = (x) => { const s = getSelection(); if (!s.rangeCount) return 0; const r = s.getRangeAt(0).cloneRange(); r.selectNodeContents(x); r.setEnd(s.focusNode, s.focusOffset); return r.toString().length; };

export const note = ([name, tint, lines]) => {
  const e = el('article', 'nx-note', `<header><b>${name}</b><button type="button" class="nx-pin" aria-pressed="false" title="A pinned note stays open">Pin</button></header><div class="nx-body"></div>`), body = $('.nx-body', e);
  e.setAttribute('aria-label', name);
  const row = (k, text = '', done, time) => {
    const r = el('div', 'nx-l', '<div class="nx-r"><span class="nx-x" contenteditable="plaintext-only" role="textbox" spellcheck="false" aria-label="Line of text"></span></div>');
    $('.nx-x', r).textContent = text; if (time) $('.nx-r', r).append(el('time', '', time)); kind(r, k, done); return r;
  };
  const kind = (r, k, done) => {
    r.dataset.k = k; $$('.nx-c, .nx-f, em', r).forEach((x) => x.remove()); const box = $('.nx-r', r);
    if (k === 't') { const c = el('button', 'nx-c', `<i>${TICK}</i>`); c.type = 'button'; c.setAttribute('role', 'checkbox'); c.setAttribute('aria-checked', !!done); c.setAttribute('aria-label', 'Done'); box.prepend(c); }
    if (k === 'h') { const f = el('button', 'nx-f', CHEV); f.type = 'button'; f.setAttribute('aria-expanded', 'true'); f.setAttribute('aria-label', 'Fold this heading'); box.append(el('em'), f); }
  };
  const group = (h) => { const a = []; for (let n = h.nextElementSibling; n && !['h', 's'].includes(n.dataset.k); n = n.nextElementSibling) a.push(n); return a; };
  const tidy = () => {
    $$('[data-k="h"]', body).forEach((h) => { const all = group(h).filter((x) => x.dataset.k === 't'), s = all.length ? `${all.filter((x) => $('.nx-c', x).getAttribute('aria-checked') === 'true').length}/${all.length}` : '', m = $('em', h); if (m.textContent !== s) m.textContent = s; });
    const last = body.lastElementChild; if (!last || last.dataset.k !== 'p' || $('.nx-x', last).textContent) body.append(row('p'));
  };
  const section = (a, b) => { const s = el('div', 'nx-s', `<div class="nx-r"><span class="nx-x" contenteditable="plaintext-only" role="textbox" spellcheck="false" aria-label="Section title">${a}</span><button type="button" class="nx-f" aria-expanded="true" aria-label="Fold this section">${CHEV}</button></div><div class="nx-fo"><div><span class="nx-x" contenteditable="plaintext-only" role="textbox" spellcheck="false" aria-label="Section text">${b}</span></div></div>`); s.dataset.k = 's'; return s; };
  const table = (rows) => { const t = el('div', 'nx-t', `<table><tr><th>What</th><th>Cost</th></tr>${rows.map(([p, c]) => `<tr><td>${p}</td><td><input type="text" value="${c}" maxlength="8" aria-label="Cost of ${p}"></td></tr>`).join('')}</table>`); t.dataset.k = 'b'; return t; };
  const photo = () => {
    const f = el('div', 'nx-i', `<div class="nx-r"><figure><picture><source type="image/avif" srcset="${D}lake.avif"><img class="wait" src="${D}lake.webp" width="1000" height="666" alt="A lake below snowy mountains" loading="lazy" draggable="false"></picture><button type="button" class="nx-grip" aria-label="Change the size of the picture. Use the left and right arrow keys." title="Drag to change the size"></button></figure></div>`); f.dataset.k = 'i';
    const fig = $('figure', f), g = $('.nx-grip', f); let x0 = null, w0;
    const set = (w) => { fig.style.width = clamp(w, 90, f.clientWidth) + 'px'; };
    g.addEventListener('pointerdown', (ev) => { ev.preventDefault(); g.setPointerCapture(ev.pointerId); x0 = ev.clientX; w0 = fig.offsetWidth; });
    g.addEventListener('pointermove', (ev) => { if (x0 !== null) set(w0 + ev.clientX - x0); });
    g.addEventListener('lostpointercapture', () => { x0 = null; });
    g.addEventListener('keydown', (ev) => { const d = { ArrowRight: 20, ArrowLeft: -20 }[ev.key]; if (d) { ev.preventDefault(); set(fig.offsetWidth + d); } });
    return f;
  };
  for (const [k, ...a] of lines) body.append(k === 's' ? section(...a) : k === 'b' ? table(a) : k === 'i' ? photo() : row(k, ...a));
  const more = () => body.classList.toggle('more', body.scrollHeight - body.clientHeight - body.scrollTop > 4); body.addEventListener('scroll', more, { passive: true }); new ResizeObserver(more).observe(body); body.addEventListener('input', more);   // a soft edge while there is more below
  tidy();
  body.addEventListener('click', (ev) => {
    const c = ev.target.closest('.nx-c'), f = ev.target.closest('.nx-f');
    if (c) { const x = $('.nx-x', c.parentElement); x.classList.toggle('long', x.offsetHeight > parseFloat(getComputedStyle(x).lineHeight) * 1.6); c.setAttribute('aria-checked', c.getAttribute('aria-checked') !== 'true'); tidy(); }
    else if (f) { const open = f.getAttribute('aria-expanded') !== 'true', h = f.closest('.nx-l'); f.setAttribute('aria-expanded', open); if (h) group(h).forEach((r) => { r.classList.toggle('shut', !open); r.inert = !open; }); }
    else if (ev.target === body) { const x = $('.nx-x', body.lastElementChild); caret(x, 999); }
  });
  // "[ ]" makes a checkbox and "#" makes a heading while you type. Enter starts the next line, Backspace steps back.
  body.addEventListener('input', (ev) => {
    const x = ev.target.closest('.nx-x'); if (!x) return; if (!x.textContent) x.textContent = '';
    const r = x.closest('.nx-l'); if (!r) return; if (r.dataset.k !== 'p' && /^\s/.test(x.textContent)) { x.textContent = x.textContent.trimStart(); caret(x, 0); }
    const m = r.dataset.k === 'p' && /^(\[ ?\]\s?|#\s)/.exec(x.textContent);
    if (m) { x.textContent = x.textContent.slice(m[0].length); kind(r, m[0][0] === '#' ? 'h' : 't'); caret(x, 0); }
    tidy(); r.scrollIntoView({ block: 'nearest', behavior: 'instant' });
  });
  body.addEventListener('keydown', (ev) => {
    const x = ev.target.closest('.nx-x'); if (!x || ev.isComposing) return; const r = x.closest('.nx-l'), all = $$('.nx-x', body).filter((n) => !n.closest('.shut')), i = all.indexOf(x), at = caretAt(x);
    if (ev.key === 'Enter') {
      ev.preventDefault(); if (!r) { all[i + 1]?.focus(); return; }
      if (r.dataset.k === 't' && !x.textContent) { kind(r, 'p'); tidy(); return caret(x, 0); }
      const rest = x.textContent.slice(at); x.textContent = x.textContent.slice(0, at); const n = row(r.dataset.k === 'p' ? 'p' : 't', rest); r.after(n); tidy(); caret($('.nx-x', n), 0); n.scrollIntoView({ block: 'nearest', behavior: 'instant' });
    } else if (ev.key === 'Backspace' && r && at === 0 && getSelection().isCollapsed) {
      if (r.dataset.k !== 'p') { ev.preventDefault(); kind(r, 'p'); tidy(); return caret(x, 0); }
      const up = r.previousElementSibling; if (!up?.matches('.nx-l')) return; ev.preventDefault();
      const y = $('.nx-x', up), n = y.textContent.length; y.textContent += x.textContent; r.remove(); tidy(); caret(y, n);
    } else if (ev.key === 'ArrowUp' && all[i - 1]) { ev.preventDefault(); caret(all[i - 1], at); } else if (ev.key === 'ArrowDown' && all[i + 1]) { ev.preventDefault(); caret(all[i + 1], at); }
  });
  const color = (t) => { e.dataset.tint = t; ['--t', '--n', '--a'].forEach((k, i) => e.style.setProperty(k, TINTS[t][i])); }; color(tint);
  return { e, name, color, get tint() { return e.dataset.tint; } };
};
