// The top bar: its surface, its width over the page part below, the place where in-page links land, and the panel it opens.
const bar = (root, panel) => {
  const html = document.documentElement, head = root.firstElementChild, hero = document.querySelector('.hero'), end = new AbortController(), { signal } = end;
  const on = (target, type, run, more) => target.addEventListener(type, run, { signal, ...more });

  const look = () => {
    const scrolled = scrollY > 8;
    head.classList.toggle('on', scrolled);
    // An open panel needs the surface too, and keeps it until it is fully closed.
    head.classList.toggle('nv-on',scrolled || getComputedStyle(panel).visibility === 'visible');
    head.classList.toggle('low', hero.getBoundingClientRect().bottom < 80);      // past the hero, the sections are 1240 px wide
  };
  on(window, 'scroll', look, { passive: true }); on(window, 'resize', look); look();
  on(panel, 'transitionend', (e) => { if (e.target === panel) look(); });
  html.style.scrollPaddingTop = '92px';

  // A press outside, a link inside, Escape, keyboard focus that leaves the bar, or a change between phone and desktop closes the panel.
  const phone = matchMedia('(max-width: 760px)');
  const opens = (button) => {
    const show = (open) => { head.classList.toggle('open', open); button.setAttribute('aria-expanded', open); look(); };
    const shown = () => button.getAttribute('aria-expanded') === 'true', close = () => { if (shown()) show(false); };
    on(button, 'click', () => show(!shown()));
    on(document, 'click', (e) => { if (!button.contains(e.target) && (!panel.contains(e.target) || e.target.closest('a'))) close(); });
    on(document, 'keydown', (e) => { if (e.key === 'Escape' && shown()) { close(); button.focus(); } });
    on(document, 'focusin', (e) => { if (!head.contains(e.target)) close(); });
    on(phone, 'change', close);
  };

  return { opens, stop: () => { end.abort(); html.style.scrollPaddingTop = ''; } };
};

export const mount = (root) => {
  const b = bar(root, root.querySelector('.nv-p'));
  root.querySelectorAll('.nv-t, .m-b').forEach(b.opens);
  return b.stop;
};
