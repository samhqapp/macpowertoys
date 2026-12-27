// The window of the code editor (look: mac.css).
import { icon, frame } from './mac.js';

const CSS_FILE = (value) => `/* The card for one stay. */

.stay-card {
  width: 360px;
  overflow: hidden;
  border-radius: 20px;
  background: #ffffff;
}

.stay-card .reserve {
  display: grid;
  place-items: center;
  width: 312px;
  height: {{${value}px}};
  border-radius: 12px;
  background: #1f4b41;
  color: #ffffff;
  font-weight: 600;
}

.stay-card .photo {
  width: 100%;
  aspect-ratio: 360 / 224;
  object-fit: cover;
}

.stay-card .body {
  display: grid;
  gap: 4px;
  padding: 20px 24px 24px;
}

.stay-card .title {
  display: flex;
  justify-content: space-between;
  font-size: 18px;
  font-weight: 600;
}

.stay-card .price {
  font-variant-numeric: tabular-nums;
}

@media (max-width: 480px) {
  .stay-card {
    width: 100%;
  }

  .stay-card .reserve {
    width: auto;
  }
}

/* Cards in a row on the front page. */
.stays {
  display: flex;
  gap: 24px;
  margin-top: 28px;
  scroll-snap-type: x mandatory;
}

.stays .stay-card {
  flex: none;
  scroll-snap-align: start;
}`;
const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
// Splits one line of CSS into [class, text] the way the editor colors it.
const tokens = (line) => {
  const out = [], put = (c, t) => t && out.push([c, t]);
  if (/^\s*\/\*/.test(line)) return [['c', line]];
  if (/^\s*@/.test(line)) { const m = /^(\s*)(@\w+)( \()([\w-]+)(: )(\d+)(px)(\) \{)$/.exec(line); return [['', m[1]], ['k', m[2]], ['', m[3]], ['p', m[4]], ['', m[5]], ['n', m[6] + m[7]], ['', m[8]]]; }
  const d = /^(\s+)([\w-]+)(: )(.+)(;)$/.exec(line);
  if (!d) { for (const p of line.split(/(\.[\w-]+)/)) put(p[0] === '.' ? 's' : '', p); return out; }
  put('', d[1]); put('p', d[2]); put('', d[3]);
  for (const p of d[4].split(/(\s+|#[0-9a-f]{6}|\{\{.*?\}\})/)) put(/^\{\{/.test(p) ? 'v' : p[0] === '#' ? 'h' : /^[\d.]+(px|%)?$/.test(p) ? 'n' : /^[a-z]/.test(p) ? 'o' : '', p.replace(/[{}]/g, ''));
  put('', d[5]); return out;
};
const file = (ic, color, name, depth, o = {}) => `<div class="mw-file${o.on ? ' mw-on' : ''}${o.git ? ` mw-git-${o.git}` : ''}" style="--d:${depth};--ic:${color}">${o.dir ? icon(o.open ? 'vs.down' : 'vs.right', 16) : `<i>${icon(ic, 16)}</i>`}<b>${name}</b><em>${o.dir ? (o.git ? '<s></s>' : '') : { m: 'M', u: 'U' }[o.git] || ''}</em></div>`;
// value: the button height in the file (the number sits in <span class="mw-val">). line: the lit line. top: the first line shown.
export const editor = ({ value = 40, line = 14, top = 1, off } = {}) => {
  const lines = CSS_FILE(value).split('\n').map(tokens);
  const code = lines.map((t, i) => `<div class="mw-line${i + 1 === line ? ' mw-on' : ''}${i + 1 === 14 ? ' mw-changed' : ''}"><i>${i + 1}</i><code>${t.map(([c, s]) => (c === 'v' ? `<s class="mw-t-n"><span class="mw-val">${s.replace('px', '')}</span>px</s>` : c ? `<s class="mw-t-${c}">${esc(s)}</s>` : esc(s))).join('').replace(/^( {2})( {2})?/, (m) => m.replace(/ {2}/g, '<u>  </u>'))}${i + 1 === line ? '<span class="mw-caret"></span>' : ''}</code></div>`).join('');
  const colors = { c: '#8b949e', k: '#d2a8ff', p: '#9cdcfe', n: '#b5cea8', v: '#b5cea8', s: '#d7ba7d', h: '#ce9178', o: '#ce9178', '': '#bbbebf' };
  const map = lines.map((t, y) => { let x = 0; return t.map(([c, s]) => { const lead = s.length - s.trimStart().length, r = s.trim() ? `<rect x="${x + lead}" y="${y * 3}" width="${s.trim().length}" height="2" fill="${colors[c]}"/>` : ''; x += s.length; return r; }).join(''); }).join('');
  const act = (name, on, badge) => `<span class="${on ? 'mw-on' : ''}">${icon(name, 24)}${badge ? `<b>${badge}</b>` : ''}</span>`;
  return frame('editor', `
  <div class="mw-ed-top"><span class="mw-ed-nav">${icon('vs.left', 16)}${icon('vs.fwd', 16, 'mw-dim')}</span><div class="mw-ed-cmd">${icon('vs.search', 14)}<b>northlake</b></div><span class="mw-ed-lay">${icon('vs.layL', 16)}${icon('vs.layB', 16)}${icon('vs.layR', 16)}</span></div>
  <div class="mw-ed-main">
    <div class="mw-ed-act">${act('vs.files', true)}${act('vs.search')}${act('vs.source', false, 3)}${act('vs.debug')}${act('vs.ext')}<i></i>${act('vs.account')}${act('vs.gear')}</div>
    <div class="mw-ed-side"><div class="mw-ed-head">Explorer${icon('vs.more', 16)}</div><div class="mw-ed-proj">${icon('vs.down', 16)}<b>northlake</b></div>
      ${file('', '', 'photos', 0, { dir: true })}${file('', '', 'src', 0, { dir: true, open: true, git: 'm' })}${file('', '', 'pages', 1, { dir: true, open: true })}${file('st.html', '#e37933', 'index.html', 2)}${file('st.html', '#e37933', 'map.html', 2)}${file('st.html', '#e37933', 'stay.html', 2)}
      ${file('', '', 'styles', 1, { dir: true, open: true, git: 'm' })}${file('st.css', '#519aba', 'base.css', 2)}${file('st.css', '#519aba', 'header.css', 2)}${file('st.css', '#519aba', 'stay-card.css', 2, { on: true, git: 'm' })}${file('st.css', '#519aba', 'type.css', 2)}
      ${file('st.js', '#cbcb41', 'dates.js', 1, { git: 'u' })}${file('st.js', '#cbcb41', 'prices.js', 1)}${file('st.js', '#cbcb41', 'search.js', 1, { git: 'm' })}${file('', '', 'tests', 0, { dir: true })}${file('st.git', '#6d8086', '.gitignore', 0)}${file('st.json', '#cbcb41', 'package.json', 0)}${file('st.info', '#519aba', 'README.md', 0)}
      <div class="mw-ed-foot"><div>${icon('vs.right', 16)}<b>Outline</b></div><div>${icon('vs.right', 16)}<b>Timeline</b></div></div></div>
    <div class="mw-ed-edit"><div class="mw-ed-tabs"><div class="mw-on" style="--ic:#519aba"><i>${icon('st.css', 16)}</i><b class="mw-git-m">stay-card.css</b>${icon('vs.close', 16)}</div><div style="--ic:#e37933"><i>${icon('st.html', 16)}</i><b>index.html</b></div><div style="--ic:#cbcb41"><i>${icon('st.js', 16)}</i><b class="mw-git-m">search.js</b></div><span class="mw-x2">${icon('vs.split', 16)}${icon('vs.more', 16)}</span></div>
      <div class="mw-ed-path">src${icon('vs.right', 16)}styles${icon('vs.right', 16)}<i style="--ic:#519aba">${icon('st.css', 14)}</i>stay-card.css${icon('vs.right', 16)}${icon('vs.class', 14, 'mw-sym')}<span>.stay-card .reserve</span></div>
      <div class="mw-ed-code"><div class="mw-ed-lines" style="--top:${top - 1}">${code}</div><svg class="mw-ed-map" width="80" height="${lines.length * 3}" viewBox="0 0 80 ${lines.length * 3}" shape-rendering="crispEdges" aria-hidden="true">${map}</svg><i class="mw-ed-view" style="--top:${top - 1}"></i></div></div>
  </div>
  <div class="mw-ed-stat"><span>${icon('vs.branch', 14)}main*</span><span class="mw-x2">${icon('vs.sync', 14)}</span><span>${icon('vs.error', 14)}0&nbsp;${icon('vs.warn', 14)}0</span><i></i><span>Ln ${line}, Col 15</span><span class="mw-x1">Spaces: 2</span><span class="mw-x1">UTF-8</span><span class="mw-x1">LF</span><span class="mw-x2">CSS</span><span>${icon('vs.bell', 14)}</span></div>`, { dark: true, off });
};
