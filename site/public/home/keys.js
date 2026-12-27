// Key caps (look: keys.css). Put them in an element with the class kc-row. The symbols are drawn, so they sit exactly in the middle on every system.
const SIGN = {
  cmd: ['command', 'M15 6v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3V6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3'],
  shift: ['shift', 'M8.500 19.500v-7H4l8-8 8 8h-4.500v7z'],
  opt: ['option', 'M3 5h5.500l7 14H21M14.500 5H21'],
  ctrl: ['control', 'm5 15.500 7-7 7 7'],
};
export const cap = (k) => (SIGN[k]
  ? `<kbd class="kc kc-m"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${SIGN[k][1]}"/></svg><small>${SIGN[k][0]}</small></kbd>`
  : k === 'space' ? '<kbd class="kc kc-space"><small>space</small></kbd>' : `<kbd class="kc"><span>${k}</span></kbd>`);
export const caps = (list) => list.split(' ').map(cap).join('');
