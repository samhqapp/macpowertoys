// Smooth <details>: the class "on" is what you see, the open attribute stays until the closing has finished.
// Without this script the browser opens and closes them at once.
export const mount = (root) => {
  const list = root.querySelector('.fa-l'), all = [...list.querySelectorAll('details')], closing = new WeakSet();
  const set = (d, show) => {
    if (show === d.classList.contains('on')) return;
    if (show) {
      closing.delete(d); d.open = true; d.offsetHeight;              // start from the closed height
      d.classList.add('on');
    } else {
      closing.add(d); d.classList.remove('on');
      Promise.allSettled(d.getAnimations({ subtree: true }).map((a) => a.finished)).then(() => { if (!d.classList.contains('on')) { d.open = false; closing.delete(d); } });
    }
  };
  all.forEach((d) => {
    d.removeAttribute('name');                                       // the browser would close the other one with a jump
    d.firstElementChild.addEventListener('click', (e) => { e.preventDefault(); set(d, !d.classList.contains('on')); });
    d.addEventListener('toggle', () => { if (d.open && !closing.has(d)) set(d, true); }); // opened by the browser's own page search
  });
  list.classList.add('live');
};
