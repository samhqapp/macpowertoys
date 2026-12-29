// The recipe page in the browser window (look: window.css)
import { icon } from './mac.js';

const pic = (name) => `<picture><source type="image/avif" srcset="/assets/home/window/${name}.avif"><img class="wait" ${name === 'r_tomato' ? 'width="900" height="980"' : 'width="640" height="440"'} src="/assets/home/window/${name}.webp" loading="lazy" draggable="false" alt=""></picture>`;
const NEED = ['800 g ripe tomatoes', '4 slices of old bread', '1 small red onion', 'Olive oil and sea salt'];
const MORE = [['r_salad', 'Green salad with nuts', '15 minutes'], ['r_lunch', 'Roast duck for six', '2 hours'], ['r_cream', 'Coffee cream cake', '40 minutes']];
export const recipe = `<div class="rp">
  <div class="rp-h"><b>Long Table</b><nav><span>Recipes</span><span>Seasons</span><span>Basics</span></nav><i>${icon('magnifyingglass', 15)}</i></div>
  <div class="rp-top"><div class="rp-pic">${pic('r_tomato')}</div><div class="rp-in"><div class="rp-t">Tomato salad<br>with warm bread</div><div class="rp-m">25 minutes, for 4 people</div><ul>${NEED.map((t) => `<li>${t}</li>`).join('')}</ul></div></div>
  <div class="rp-s">More for this week</div>
  <div class="rp-more">${MORE.map(([img, name, time]) => `<div>${pic(img)}<b>${name}</b><span>${time}</span></div>`).join('')}</div></div>`;
