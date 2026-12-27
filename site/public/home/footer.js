// Sets the size of the large name so that its letters fill the width of the page. The width of a letter depends on the font of the device.
export const mount = (root) => {
  const box = root.querySelector('.fx-w'), word = box.firstElementChild, pen = document.createElement('canvas').getContext('2d');
  const fit = () => {
    const css = getComputedStyle(word); pen.font = `${css.fontWeight} 100px ${css.fontFamily}`; pen.letterSpacing = '-4.5px';
    const m = pen.measureText(word.textContent), ink = m.actualBoundingBoxLeft + m.actualBoundingBoxRight;
    box.style.setProperty('--fs', `${box.clientWidth / ink * 100}px`); word.style.marginLeft = `${m.actualBoundingBoxLeft / 100}em`;
  };
  const watch = new ResizeObserver(fit); watch.observe(box); let live = true; document.fonts.ready.then(() => { if (live) fit(); });
  return () => { live = false; watch.disconnect(); };
};
