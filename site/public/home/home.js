// Starts the script of every part of the home page. page.js and hero.js run before it.
const OLD = { 'color-picker': 'color', 'text-extractor': 'text', 'input-devices': 'input', pricing: 'pro' };   // links to the page before this one
const now = () => { const id = OLD[location.hash.slice(1)]; if (id) location.replace('#' + id); };
addEventListener('hashchange', now); now();

const PARTS = ['nav', 'notes', 'color', 'ruler', 'text', 'input', 'rsync', 'window', 'about', 'compare', 'install', 'faq', 'footer'];
const ready = Promise.all(PARTS.map((id) => import(`/home/${id}.js`).then((part) => part.mount(document.querySelector('.p-' + id))).catch((e) => console.error(id, e))));

// The page gets longer while its parts start, so a link to a part goes there again at the end, unless the visitor has moved the page. A reload keeps its place.
let moved = performance.getEntriesByType('navigation')[0]?.type !== 'navigate';
for (const n of ['wheel', 'touchstart', 'pointerdown', 'keydown']) addEventListener(n, () => { moved = true; }, { once: true, passive: true });
const frame = () => new Promise(requestAnimationFrame);   // some parts set their height in the next frame
ready.then(() => document.fonts.ready).then(frame).then(frame).then(() => { const box = location.hash && document.getElementById(location.hash.slice(1)); if (box && !moved) box.scrollIntoView({ behavior: 'instant' }); });

// The large background pictures of a part load when it is one screen away (page.css).
const near = new IntersectionObserver((all) => all.forEach((e) => { if (e.isIntersecting) { e.target.closest('.part').classList.add('near'); near.unobserve(e.target); } }), { rootMargin: '100% 0px' });
document.querySelectorAll('.part:not(.p-nav)').forEach((part) => near.observe(part.firstElementChild));
