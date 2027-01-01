// The one Pause / Play button of every film on the page: bottom right corner, inside the picture.
//   const p = playButton(box, (paused) => { ... }, { paused: calm });   p.set(paused)   p.off()
// box is the film's outer element: position: relative, and it clips its own corners. The camera must move a child of box, never box itself.
// Both icons stay in the button and crossfade (page.css).
const PAUSE = '<svg class="pa" viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><path fill="currentColor" d="M4.500 3h2.500v10H4.500zM9 3h2.500v10H9z"/></svg>';
const PLAY = '<svg class="pl" viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><path fill="currentColor" stroke="currentColor" stroke-width="1" stroke-linejoin="round" d="M5.500 3.500v9l7-4.500z"/></svg>';

export function playButton(box, change, { paused = false } = {}) {
  const b = Object.assign(document.createElement('button'), { type: 'button', className: 'film-p', innerHTML: PAUSE + PLAY });
  const set = (on) => { paused = on; b.classList.toggle('paused', on); b.setAttribute('aria-label', on ? 'Play' : 'Pause'); };
  b.addEventListener('click', (e) => { e.stopPropagation(); set(!paused); change(paused); });
  b.addEventListener('pointerdown', (e) => e.stopPropagation());
  set(paused); box.append(b);
  return { set, off: () => b.remove(), el: b };
}
