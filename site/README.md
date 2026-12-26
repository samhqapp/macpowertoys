# MacPowerToys site

Static site for macpowertoys.samhq.app. No build step and no dependencies.

- `public/` is the whole site: `index.html`, `site.css` (page, hero, footer), `mid.css` (tool tiles), `site.js` (grain, scroll bar, copy), `bento.js` (tool tiles), `privacy.html` and `terms.html` (text pages, `.doc` in `site.css`), a page for each released tool (`ruler.html`, `awake.html`, `color-picker.html`, `text-extractor.html`, `rsync-ui.html`, `input-control.html`), `powertoys-for-mac.html` (comparison), `404.html`, `_headers`, and `assets/`.
- Preview: `python3 site/preview.py` and open http://127.0.0.1:4831.
- Check: `python3 site/check.py` after every edit. It compares titles, descriptions, canonical URLs, alt text, JSON-LD, links, `sitemap.xml`, and `llms.md` with the pages.
- Verify: `node site/scripts/verify_site.mjs` after every edit. It checks landmarks, skip links, accessible names, text and focus contrast, page and anchor links, JSON-LD, small-screen overflow rules, and file sizes. `node --test site/scripts/verify_site.test.mjs` proves that each check still finds its defect.
- Keyboard focus is a solid light fill with dark text, never a ring. `--muted` is the darkest gray that stays readable on the lightest part of the wallpaper; the script fails on a darker one.
- Search files: `llms.md` is the text that the live site serves at `/llms.txt`. The deploy adds `/patchnotes` to the sitemap and the download URL to the home page's `SoftwareApplication`, and it removes `softwareVersion`, so leave these out here. Every question in a `FAQPage` block is also an `h3` and a `p` on the page, word for word.
- Deploy: commit, then run the samhq website deploy (`samhq_backend/web/deploy.zsh`), after the owner approves. It ships the committed `public/` and runs `worker/src/index.js`.
- Version: the worker (`worker/src/index.js`) writes the latest GitHub release into every `[data-version]` span and its `.dmg` asset into every `a[data-download]` link, cached for an hour. It also fills the star count into `[data-stars]`, so no visitor calls api.github.com. The HTML keeps the last known release as the fallback, so a release needs no site edit. The site goes live only with a notarized release, and the home page says so under "Is it safe to install?".

Every tool tile has a stable id for links, such as `/#ruler` and `/#color-picker`. Keep the ids when you edit a tile.

The site names only tools that are in MacPowerToys itself. Tools that ship as their own apps (`powertoys/Core/Companion.swift`) never appear here, in words, icons, or pictures.

## Design picks

The owner picked these from real renders. Change them only with a new pick.

- Dark only, one style set: no Light branch anywhere. App captures always show the Dark app. `site.css` forces the body transparent, its color and font, and `color-scheme:dark`, so the page also survives the claude.ai artifact host style block.
- Page: hero, one tool section, one plain-text section ("What MacPowerToys does.", `.doc` style, for search engines and readers), footer. No scroll snap, no tool count anywhere. Every word on the page is static HTML, never added by JS.
- Hero: headline, one short line, the Download button, the brew command, and the version line. On the right, the real Color Picker window on the ring wallpaper. The wallpaper ships as three crops (`ring-phone`, `ring-page`, `ring-large` in `assets/wall/`), picked by `--ring` in `site.css`. The largest paint is the window or the wallpaper, depending on the screen width, so keep the phone crop small and do not preload it: a preload slows the window.
- Background: the blurred "Fractal Maze" wallpaper (`assets/wall/maze-blur.webp`) with per-pixel film grain drawn by WebGL (`grain()` in `site.js`).
- Tool section: heading "Everything your Mac is missing.", then a bento of static tiles. Six columns: RSync UI 6; Input Control 2 + Color Picker 2 + Text Extractor 2; Awake as a short full-width strip (icon and line side by side); Ruler 4 + More coming soon 2. On a phone every tile stacks in that order.
- Tile: icon, the tool name in white and one line in gray, then a real capture of the window. Captures are `assets/captures/<tool>/still@2x.webp` (WebP q90, density 2); write the `@` as `%40` in an `img` URL, because the live host redirects `@`. `CUT` in `bento.js` sets where each window is cut by the tile edge; cuts land in empty space, never on text, a time, or a number.
- Card tone "Darker still": a solid fill (`#1e1e21` to `#151517`) with a blue-noise grain tile made by `grain()` in `bento.js`, an inset hairline on all four sides, and a soft dark shadow. Hover shows only a soft tinted light under the pointer; nothing moves.
- More coming soon: "Slots", a grid of empty app slots where the tool icons fade in and out, never two of the same icon at once, cycling through all of them. Reduced motion shows a few icons still.
- Tool icons are `assets/tools/<tool>.webp` (128 px, WebP q92, made from the 512 px app icon).
- Text: one short line per text blob, plain words. Headlines say what a tool does.
- Footer: brand, the brew command, and two link columns, then the giant "MacPowerToys" wordmark cut by the page bottom.
- Scroll bar: a thin custom knob over a hidden native bar, shown while scrolling or on hover.

## Add a tool

1. Add a `.t` tile in the `.bento` of `public/index.html` with a stable `id`, a `data-tool` key, a `grid-area`, and its icon and line (`img.ic`, `p.txt`); add the area to the grid in `mid.css` (desktop and phone). Add the tool to the list in "What MacPowerToys does."
2. Add the tool to `TOOLS` in `bento.js` (name, capture folder), its `CUT`, and its icon to `ICONS` for the Slots card.
3. Put the capture at `assets/captures/<folder>/still@2x.webp` and the icon at `assets/tools/<tool>.webp`.
4. When a public release has the tool, copy a tool page, link it from the home page list and the other tool pages, and add it to `sitemap.xml`, `llms.md`, and `run_worker_first` in `worker/wrangler.jsonc`.
