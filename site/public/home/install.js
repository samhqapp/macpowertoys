// Drag the icon to the folder as in Finder: the icon stays and a see-through copy follows the pointer. A click or Enter does the same.
export const mount = (root) => {
  const app = root.querySelector('.in-app'), dir = root.querySelector('.in-dir'), says = root.querySelector('[aria-live]'), pic = app.querySelector('img');
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches; let ghost = null, from = null, moved = false, at = [0, 0];
  const gap = () => { const a = pic.getBoundingClientRect(), b = dir.querySelector('img').getBoundingClientRect(); return [b.left - a.left, b.top - a.top]; };
  const make = () => { ghost ||= app.appendChild(Object.assign(pic.cloneNode(), { className: 'in-ghost' })); };
  const end = () => { ghost?.remove(); ghost = null; dir.classList.remove('over'); at = [0, 0]; };
  const go = (to, scale, ms, done) => {
    const a = ghost.animate([{ transform: `translate(${at[0]}px, ${at[1]}px)` }, { transform: `translate(${to[0]}px, ${to[1]}px) scale(${scale})`, opacity: scale < 1 ? .2 : .72 }], { duration: still ? 1 : ms, easing: 'cubic-bezier(.3, .7, .2, 1)', fill: 'forwards' });
    a.onfinish = () => { end(); done?.(); };
  };
  const drop = (ms) => { dir.classList.add('over'); go(gap(), .2, ms, () => { says.textContent = 'MacPowerToys is in Applications.'; }); };
  const down = (e) => { if (e.button || ghost) return; app.setPointerCapture(e.pointerId); from = [e.clientX, e.clientY]; moved = false; };
  const move = (e) => {
    if (!from) return; at = [e.clientX - from[0], e.clientY - from[1]]; if (!moved && Math.hypot(...at) < 4) return;
    moved = true; make(); ghost.style.transform = `translate(${at[0]}px, ${at[1]}px)`; const g = gap(); dir.classList.toggle('over', Math.hypot(g[0] - at[0], g[1] - at[1]) < 72);
  };
  const up = () => { if (!from) return; from = null; if (!moved) return; if (dir.classList.contains('over')) drop(220); else go([0, 0], 1, 280); };
  const click = (e) => { if (moved && e.detail) { moved = false; return; } if (ghost) return; at = [0, 0]; make(); drop(620); };
  app.addEventListener('pointerdown', down); app.addEventListener('pointermove', move); app.addEventListener('pointerup', up); app.addEventListener('pointercancel', up); app.addEventListener('click', click);
  return end;
};
