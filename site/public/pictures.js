// Every large picture that is not there yet waits as a quiet surface (.wait), fades in when it comes (.in), and stays as
// that surface, still, when it cannot come (.fail). home/base.css and site.css draw the three states. A script that adds
// a picture gives it class="wait" itself. Small icons just appear.
(() => {
  const settle = (img, state) => { img.classList.remove('wait'); img.classList.add(state); };
  // An empty picture of the same shape: no broken-image icon shows, and nothing moves.
  const blank = (e) => 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="${e.getAttribute('width') || 1}" height="${e.getAttribute('height') || 1}"/>`);
  const small = (img) => img.getAttribute('width') <= 128 && img.hasAttribute('width');
  const failed = (img) => {
    if (img.src.startsWith('data:')) return;
    const box = img.closest('picture'), avif = box ? box.querySelectorAll('source[type="image/avif"]') : [];
    if (avif.length && /\.avif$/i.test(img.currentSrc.split(/[?#]/, 1)[0])) {
      document.documentElement.classList.add('no-avif'); // a background tells nobody that it failed, so all of them change too
      return avif.forEach((s) => s.remove()); // the browser now asks for the older format
    }
    if (box) box.querySelectorAll('source').forEach((s) => { s.srcset = blank(s.hasAttribute('width') ? s : img); });
    if (!small(img)) settle(img, 'fail');
    img.src = blank(img);
  };
  // On document, not window: the load event of a picture never reaches the window.
  document.addEventListener('load', (e) => { if (e.target.classList?.contains('wait')) settle(e.target, 'in'); }, true);
  document.addEventListener('error', (e) => { if (e.target.tagName === 'IMG') failed(e.target); }, true);
  // Pictures in the page itself may have come, or failed, before this script ran.
  for (const img of document.images) {
    if (img.naturalWidth) continue;
    if (!small(img)) img.classList.add('wait');
    if (img.complete && img.currentSrc) failed(img);
  }
})();
