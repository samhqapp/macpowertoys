// Mac windows as HTML strings, measured on macOS 27. They need mac.css and mac_apps.css. Every window fills its wrapper, so set the size on the wrapper.
// Every window takes { off: true } gives the look of a window that is not in front.
import { ICONS } from './mac_icons.js';

const IMG = '/assets/home/mac/';
const BASE = 'draggable="false" alt="" loading="lazy"';

// size is the point size of the symbol, as in SF Symbols
export const icon = (name, size = 16, cls = '') => {
  const [x, y, w, h, d] = ICONS[name], k = size / 100;
  return `<svg class="mw-i ${cls}" width="${(w * k).toFixed(2)}" height="${(h * k).toFixed(2)}" viewBox="${x} ${y} ${w} ${h}" aria-hidden="true"><path d="${d}"/></svg>`;
};
const photoSizes = { 3: [227, 340], 4: [340, 226], 5: [340, 255], 6: [340, 170], 7: [227, 340], 9: [340, 255], 12: [228, 340], 16: [227, 340] };
const photo = (i) => pic(`p_${(i % 20) + 1}`, '', ...(photoSizes[(i % 20) + 1] || [340, 227]));
const pic = (name, cls, w, h) => `<picture><source type="image/avif" srcset="${IMG}${name}.avif"><img class="wait ${cls}" src="${IMG}${name}.webp" width="${w}" height="${h}" ${BASE}></picture>`;
const lights = '<div class="mw-lights"><i></i><i></i><i></i></div>';
// A glass group of the toolbar. Items: icon name, or ready HTML. '|' is a thin line.
const glass = (items, cls = '') => `<div class="mw-g ${cls}">${items.map((i) => (i === '|' ? '<i class="mw-bar"></i>' : `<span>${i.startsWith('<') ? i : icon(i, 17)}</span>`)).join('')}</div>`;
const small = (name) => icon(name, 10, 'mw-small');
const search = () => `<div class="mw-g mw-search">${icon('magnifyingglass', 15)}<b>Search</b></div>`;
// The round » button. It takes the groups that have no room: at is the window width below which it shows (780, 620 or 900).
const more = (at) => `<div class="mw-g mw-more mw-m${at}"><span>${icon('chevron.right', 16)}${icon('chevron.right', 16)}</span></div>`;
const row = (ic, name, { n = '', on = false, color = '' } = {}) => `<div class="mw-row${on ? ' mw-on' : ''}"${color && ` style="--ic:${color}"`}><i>${icon(ic, 15)}</i><b>${name}</b><em>${n}</em></div>`;
export const frame = (app, html, { off = false, dark = false, style = '' } = {}) => `<div class="mw-win mw-app-${app}${dark ? ' mw-dark' : ''}${off ? ' mw-off' : ''}"${style && ` style="${style}"`}>${html}${lights}</div>`;

// ---------- 2. Browser ----------
const CARDS = [['c_lake', 'Cabin by the lake', '$140', 'Two rooms, a wood stove and a small boat.']]; // picture, name, price, text
// The rental card. All its sizes are --u units, so a parent can shrink the whole card by setting --u.
const card = (i = 0) => { const [img, title, price, text] = CARDS[i]; return `<div class="mw-card"><div class="mw-ph">${pic(img, '', 360, 224)}</div><div class="mw-card-in"><div class="mw-card-t"><b>${title}</b><span><b>${price}</b> night</span></div><div class="mw-card-d">${text}</div><div class="mw-reserve">Reserve</div></div></div>`; };
// button: height of the Reserve button in px. To animate it, change --mw-btn (a plain number) on the window. url: text in the address field. page: the HTML of the page.
export const browser = ({ button = 40, url = 'northlake.example', page, off } = {}) => frame('browser', `
  <div class="mw-tb mw-saf-tb"><div>${glass(['sidebar.left', small('chevron.down')], 'mw-x2')}${glass(['chevron.left', '|', '<i class="mw-dim">' + icon('chevron.right', 17) + '</i>'])}</div><div class="mw-g mw-url">${icon('text.justify.left', 13)}<b>${url}</b>${icon('arrow.clockwise', 13)}</div><div>${glass(['square.and.arrow.up', 'plus', 'square.on.square'], 'mw-r1')}${more(620)}</div></div>
  <div class="mw-page">${page}</div>`, { off, style: `--mw-btn:${button}` });

// ---------- 3. Viewer, with the design of the card ----------
export const viewer = ({ button = 48, off } = {}) => frame('viewer', `
  <div class="mw-tb"><div class="mw-ttl mw-after"><b>stay-card.png</b><span>Design, version 4</span></div>${glass(['info.circle'], 'mw-x2')}${glass(['minus.magnifyingglass', '1.magnifyingglass', 'plus.magnifyingglass'])}${glass(['square.and.arrow.up'], 'mw-x2')}${glass(['pencil.tip.crop.circle', 'rotate.left'], 'mw-x1')}${more(780)}${search()}</div>
  <div class="mw-canvas">${card(0)}</div>`, { off, style: `--mw-btn:${button}` });

// ---------- 4. Terminal ----------
const T = (c, s) => `<s class="mw-t${c}">${s}</s>`;
const PROMPT = `${T('c', '~/northlake')} ${T('m', 'main')} ${T('g', '%')} `;
const TERM = `<div>Last login: Wed Jun 10 08:52:14 on ttys002</div>
<div>${PROMPT}git log --oneline -5</div>
<div>${T('y', '8c1f0ae')} ${T('y', '(')}${T('c', 'HEAD -&gt; ')}${T('g', 'main')}${T('y', ')')} Set the button width on the stay card</div>
<div>${T('y', '41d7b92')} Load the photos at twice the size</div>
<div>${T('y', 'e60a3d5')} Keep the picked dates after a reload</div>
<div>${T('y', '9b52c78')} Add the coast page</div>
<div>${T('y', '27fe410')} Sort stays by distance to the water</div>
<div>${PROMPT}npm test</div>
<div>&nbsp;</div>
<div> ${T('g', '✓')} tests/dates.test.js ${T('d', '(14 tests)')} ${T('d', '38ms')}</div>
<div> ${T('g', '✓')} tests/prices.test.js ${T('d', '(9 tests)')} ${T('d', '21ms')}</div>
<div> ${T('g', '✓')} tests/search.test.js ${T('d', '(22 tests)')} ${T('d', '64ms')}</div>
<div>&nbsp;</div>
<div> ${T('d', 'Test Files')}  ${T('g', '3 passed')} ${T('d', '(3)')}</div>
<div> ${T('d', '     Tests')}  ${T('g', '45 passed')} ${T('d', '(45)')}</div>
<div> ${T('d', '  Duration')}  412ms</div>
<div>&nbsp;</div>
<div>${PROMPT}npm run dev</div>
<div>&nbsp;</div>
<div>  ${T('g', 'ready')} in 186 ms</div>
<div>&nbsp;</div>
<div>  ${T('g', '➜')}  Local:   ${T('c', 'http://localhost:5173/')}</div>
<div>  ${T('d', '➜  Network: use --host to expose')}</div>
<div>&nbsp;</div>
<div>${T('d', '9:38:02 AM')} ${T('c', '[site]')} ${T('g', 'page reload')} ${T('d', 'src/pages/index.html')}</div>
<div>${T('d', '9:41:27 AM')} ${T('c', '[site]')} ${T('g', 'css update')} ${T('d', 'src/styles/stay-card.css')}</div>
<div><span class="mw-cur"></span></div>`;
export const terminal = ({ off } = {}) => frame('terminal', `<div class="mw-term-t">${icon('folder.fill', 13)}<b>northlake</b><span>npm run dev</span></div><div class="mw-term"><div>${TERM.replace(/\n/g, '')}</div></div>`, { dark: true, off });

// ---------- 5. Mail ----------
const MSGS = [['Mara Lindqvist', '9:32 AM', 'Button height on the stay card', 'The Reserve button looks a little short next to the design. Can you check it before the review at noon?', true, true], ['Tomas Reyl', '9:05 AM', 'Photos for the coast page', 'I put 14 new photos in the shared folder. The cove at noon is my pick for the top.', false, true], ['Ines Okoro', '8:47 AM', 'Re: Summer prices', 'Fine by me. Let us keep the weekend price the same until the end of August.'], ['Northlake Bookings', 'Yesterday', 'Three new stays this week', 'House in the valley, 2 nights. Cabin by the lake, 4 nights. Room over the cove, 1 night.'], ['Pavel Straka', 'Yesterday', 'Boat for the lake cabin', 'The boat is repaired and back on the dock. The key hangs next to the door as before.'], ['Mara Lindqvist', 'Monday', 'Type sizes, version 4', 'The new file is in the design folder. Headings went down one step on phones.'], ['Ines Okoro', 'Monday', 'Wood for the stove', 'The delivery comes on Thursday between 8 and 10. Somebody has to open the gate.'], ['Juno Hale', 'Sunday', 'Thank you for the stay', 'We had three lovely days. The kids still talk about the boat.'], ['Tomas Reyl', 'Sunday', 'Map colors', 'Water and forest were too close to each other. Here is a second try.']];
export const mail = ({ off } = {}) => frame('mail', `<div class="mw-cols">
  <div class="mw-side"><div class="mw-side-t">${glass(['sidebar.left'])}</div><div class="mw-sec">Favorites</div>${row('tray', 'Inbox', { on: true, n: 2 })}${row('flag', 'Flagged', { n: 3 })}${row('document', 'Drafts', { n: 1 })}${row('paperplane', 'Sent')}<div class="mw-sec">Northlake</div>${row('tray', 'Inbox', { n: 2 })}${row('folder', 'Bookings')}${row('folder', 'Design')}${row('folder', 'Repairs')}${row('archivebox', 'Archive')}${row('xmark.bin', 'Junk')}${row('trash', 'Trash')}</div>
  <div class="mw-list"><div class="mw-tb"><div class="mw-ttl"><b>Inbox</b><span>2 unread</span></div>${glass(['line.3.horizontal.decrease', 'ellipsis'])}</div><div class="mw-scroll">${MSGS.map(([who, when, what, text, on, dot]) => `<div class="mw-msg${on ? ' mw-on' : ''}${dot ? ' mw-new' : ''}"><div><b>${who}</b><em>${when}</em></div><div>${what}</div><div>${text}</div></div>`).join('')}</div></div>
  <div class="mw-read"><div class="mw-tb">${glass(['square.and.pencil'])}${glass(['arrowshape.turn.up.left', '|', 'arrowshape.turn.up.left.2', '|', 'arrowshape.turn.up.right'], 'mw-r1')}${glass(['archivebox', '|', 'trash', '|', 'xmark.bin'], 'mw-r0')}${glass([`<i class="mw-flag">${icon('flag.fill', 16)}</i>`, '|', small('chevron.down')], 'mw-r2')}${more(780)}${search()}</div>
    <div class="mw-letter"><div class="mw-from"><i class="mw-face">ML</i><div><b>Mara Lindqvist</b><span>Button height on the stay card</span><span>To: <em>Site team</em></span></div><em>9:32 AM</em></div>
      <div class="mw-body"><div>Good morning,</div><div>The Reserve button on the stay card looks a little short next to the design. In the design it is 48 px high and 312 px wide. On the page I am not sure, it looks more like 40.</div><div>Can you measure both and fix the page if they differ? The review is at noon, so there is time.</div><div>The rest of the card is right: the photo, the round corners and the space around the text all match.</div><div>Thank you,<br>Mara</div></div>
      <div class="mw-file-chip">${pic('c_lake', '', 52, 36)}<span><b>stay-card.png</b><em>412 KB</em></span></div></div></div></div>`, { off });

// ---------- 6. Calendar ----------
const C = { blue: ['#1b8df0', '#d8ecfd', '#0b4f8c'], green: ['#2fae4e', '#daf3df', '#17632b'], red: ['#f0483e', '#fde1df', '#8f1f18'], violet: ['#9a5be0', '#ecdffa', '#56268f'] };
// day, start hour, length in hours, name, color, note
const EVENTS = [[1, 9, 1, 'Week plan', 'blue'], [1, 11, 1.5, 'Photo pick', 'violet', 'Coast page'], [1, 14, 1, 'Call with Pavel', 'green'], [2, 8.5, 1, 'Run by the river', 'red'], [2, 10, 2, 'Type sizes', 'violet', 'Design room'], [2, 13.5, 1, 'Summer prices', 'blue'], [3, 8, 1, 'Breakfast, Ines', 'red'], [3, 10, 1.5, 'Measure the card', 'violet', 'Design room'], [3, 12, 1, 'Review', 'blue', 'Room 2'], [3, 14.5, 1.5, 'Map colors', 'violet'], [4, 8, 2, 'Wood delivery', 'green', 'Lake cabin'], [4, 11, 1, 'Team lunch', 'red'], [4, 13, 2, 'Coast page', 'blue'], [5, 9.5, 1, 'Release notes', 'blue'], [5, 11.5, 2, 'Drive to the lake', 'green', 'Bring the keys'], [6, 10, 3, 'Boat day', 'red', 'North dock']];
const hour = (h) => (h === 12 ? 'Noon' : `${h > 12 ? h - 12 : h} <s>${h > 11 ? 'PM' : 'AM'}</s>`);
const clock = (h) => `${Math.floor(h) > 12 ? Math.floor(h) - 12 : Math.floor(h)}${h % 1 ? ':30' : ''}`;
// date: the day and time that the week view shows as now
export const calendar = ({ off, date = new Date(2026, 5, 10, 9, 41) } = {}) => {
  const y = date.getFullYear(), mo = date.getMonth(), today = date.getDate(), wd = date.getDay(), at = date.getHours() + date.getMinutes() / 60, month = date.toLocaleString('en-US', { month: 'long' });
  const lead = new Date(y, mo, 1).getDay() - 1, size = new Date(y, mo + 1, 0).getDate(), before = new Date(y, mo, 0).getDate(), open = at >= 8 && at < 20;
  const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'].map((d, i) => [d, new Date(y, mo, today - wd + i).getDate()]), line = `calc(${(at - 8).toFixed(3)} * var(--hh)`;
  const cal = (name, color, on) => `<div class="mw-row${on ? ' mw-on' : ''}"><i class="mw-check" style="--ic:${color}">${icon('checkmark', 9)}</i><b>${name}</b></div>`;
  const mini = Array.from({ length: 42 }, (_, i) => { const n = i - lead; return `<span class="${n < 1 || n > size ? 'mw-faint' : i % 7 === 0 || i % 7 === 6 ? 'mw-soft' : ''}${n === today ? ' mw-today' : ''}">${n < 1 ? before + n : n > size ? n - size : n}</span>`; }).join('');
  return frame('calendar', `<div class="mw-cols">
  <div class="mw-side"><div class="mw-side-t">${glass([`<i class="mw-pick">${icon('calendar', 16)}</i>`, 'tray'])}</div><div class="mw-sec">Northlake</div>${cal('Work', C.blue[0], true)}${cal('Design', C.violet[0])}${cal('Cabins', C.green[0])}<div class="mw-sec">Other</div>${cal('Home', C.red[0])}${cal('Birthdays', '#8a99b0')}
    <div class="mw-mini"><div>${icon('chevron.left', 11)}<b>${month} ${y}</b>${icon('chevron.right', 11)}</div><div class="mw-mini-g">${'SMTWTFS'.split('').map((d) => `<em>${d}</em>`).join('')}${mini}</div></div></div>
  <div class="mw-cal"><div class="mw-tb">${glass(['plus'], 'mw-after')}<div class="mw-g mw-seg"><span>Day</span><span class="mw-on">Week</span><span>Month</span><span>Year</span></div>${glass(['magnifyingglass'])}</div>
    <div class="mw-cal-h"><div><b>${month}</b> ${y}</div><span>${icon('chevron.left', 11)}</span><span>Today</span><span>${icon('chevron.right', 11)}</span></div>
    <div class="mw-days"><i></i>${DAYS.map(([d, n], i) => `<div class="mw-d${i}">${d} ${i === wd ? `<b>${n}</b>` : n}</div>`).join('')}</div>
    <div class="mw-all"><i>all-day</i>${DAYS.map((_, i) => `<div class="mw-d${i}">${i === 4 ? '<span>Coast page live</span>' : ''}</div>`).join('')}</div>
    <div class="mw-hours"><div class="mw-grid"><div class="mw-times">${Array.from({ length: 13 }, (_, i) => `<i style="--h:${i}">${i ? hour(i + 8) : ''}</i>`).join('')}</div>
      ${DAYS.map((_, i) => `<div class="mw-day mw-d${i}">${EVENTS.filter((e) => e[0] === i).map(([, s, l, name, c, note]) => `<div class="mw-ev${i < wd || (i === wd && s + l < at) ? ' mw-past' : ''}" style="--s:${s - 8};--l:${l};--c:${C[c][0]};--b:${C[c][1]};--t:${C[c][2]}"><b>${name}</b>${l > 1 ? `<span>${note || ''}</span><span>${clock(s)} to ${clock(s + l)}</span>` : ''}</div>`).join('')}${i === wd && open ? `<i class="mw-now-s" style="top:${line} - .5px)"></i>` : ''}</div>`).join('')}
      ${open ? `<div class="mw-now" style="top:${line})"><b>${date.toLocaleString('en-US', { hour: 'numeric', minute: '2-digit' }).replace(/\s.*/, '')}</b></div>` : ''}</div></div></div></div>`, { off });
};

// ---------- 7. Notes ----------
const NOTE = (title, when, text, img, on) => `<div class="mw-note${on ? ' mw-on' : ''}"><div><b>${title}</b><span><em>${when}</em>${text}</span></div>${img ? pic(img, '', 44, 44) : ''}</div>`;
const todo = (text, done) => `<div class="mw-todo${done ? ' mw-done' : ''}"><i>${done ? icon('checkmark', 9) : ''}</i><span>${text}</span></div>`;
export const notes = ({ off } = {}) => frame('notes', `<div class="mw-cols">
  <div class="mw-side"><div class="mw-side-t">${glass(['sidebar.left'])}</div><div class="mw-sec">On My Mac</div>${row('folder', 'All Notes', { n: 31 })}${row('folder', 'Trips', { n: 8, on: true })}${row('folder', 'Recipes', { n: 12 })}${row('folder', 'Cabin', { n: 6 })}${row('folder', 'Reading', { n: 5 })}${row('trash', 'Recently Deleted')}<div class="mw-sec">Tags</div><div class="mw-tags"><span>All Tags</span><span>#train</span><span>#packing</span></div></div>
  <div class="mw-list"><div class="mw-tb"><div class="mw-ttl"><b>Trips</b><span>8 notes</span></div>${glass(['ellipsis'])}</div><div class="mw-scroll"><div class="mw-when">Today</div>${NOTE('Night train north', '9:24 AM', 'Leaves at 8:10 PM from track 4 and gets in at 7:35', 'p_2', true)}${NOTE('Lake weekend', '8:02 AM', 'Keys are in the blue box', 'p_14')}<div class="mw-when">Previous 7 Days</div>${NOTE('What to pack', 'Monday', 'Rain jacket, wool socks, the small lamp and a book')}${NOTE('Market in the old town', 'Sunday', 'Open from 7 to 1. Bring a bag and some coins', 'p_3')}${NOTE('Places to eat', 'Saturday', 'The one behind the church')}<div class="mw-when">May</div>${NOTE('Coast walk', '5/24/26', 'Four hours, start early', 'p_4')}${NOTE('Desert photos', '5/11/26', 'Best light before 7 AM', 'p_13')}</div></div>
  <div class="mw-read"><div class="mw-tb">${glass(['square.and.pencil'])}${glass(['textformat', 'checklist', 'tablecells', 'paperclip'], 'mw-r0')}${glass(['square.and.arrow.up', 'ellipsis'], 'mw-r1')}${more(620)}${search()}</div>
    <div class="mw-paper"><div class="mw-date">June 10, 2026 at 9:24 AM</div><div class="mw-h1">Night train north</div>${pic('n_train', 'mw-wide', 600, 324)}<div>Leaves at 8:10 PM from track 4 and gets in at 7:35 the next morning. We have the two beds in car 12. The dining car closes at 10, so eat first.</div><div class="mw-h2">Before we go</div>${todo('Print the tickets', true)}${todo('Water the plants', true)}${todo('Charge the camera')}${todo('Give Ines the spare key')}${todo('Buy bread and apples for the morning')}</div></div></div>`, { off });

// ---------- 8. Photos ----------
export const photos = ({ off } = {}) => frame('photos', `<div class="mw-cols">
  <div class="mw-side"><div class="mw-side-t">${glass(['sidebar.left'])}</div>${row('photo.on.rectangle.angled', 'Library', { on: true })}${row('square.grid.2x2', 'Collections')}<div class="mw-sec">Pinned</div>${row('heart', 'Favorites')}${row('square.and.arrow.down', 'Recently Saved')}${row('map', 'Map')}${row('video', 'Videos')}${row('camera.viewfinder', 'Screenshots')}<div class="mw-sec">Albums</div>${row('photo', 'Night train')}${row('photo', 'Lake weekend')}${row('photo', 'Coast walk')}</div>
  <div class="mw-lib"><div class="mw-tb"><div class="mw-ttl mw-after"><b>Library</b><span>May 9 to Jun 8, 2026</span></div>${glass(['minus', 'plus'], 'mw-r1')}<div class="mw-g mw-seg"><span>Years</span><span>Months</span><span class="mw-on">All Photos</span></div>${glass(['line.3.horizontal.decrease', 'info.circle'], 'mw-x1')}${more(780)}${glass(['magnifyingglass'])}</div>
    <div class="mw-pics">${Array.from({ length: 40 }, (_, i) => `<div>${photo(i)}</div>`).join('')}</div></div></div>`, { dark: true, off });

// ---------- Menu bar ----------
// app: the bold name. menus: the words after it. time: the clock text.
export const menubar = ({ app = 'Safari', menus = ['File', 'Edit', 'View', 'History', 'Bookmarks', 'Window', 'Help'], time = 'Wed Jun 10  9:41 AM' } = {}) => `<div class="mw-menubar"><i>${icon('apple.logo', 15)}</i><b>${app}</b>${menus.map((m) => `<span>${m}</span>`).join('')}<u></u><i class="mw-batt"><s></s></i><i>${icon('wifi', 13)}</i><i>${icon('switch.2', 12)}</i><time>${time}</time></div>`;
