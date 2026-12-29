# MacPowerToys site

Static site for macpowertoys.samhq.app. No build step and no dependencies.

- `public/` is the whole site. The home page is `index.html` with its own styles and scripts in `home/` and its pictures, films and fonts in `assets/home/`. The other pages share `site.css` and `site.js`: `privacy.html` and `terms.html` (text pages, `.doc` in `site.css`), a page for each released tool (`ruler.html`, `awake.html`, `color-picker.html`, `text-extractor.html`, `rsync-ui.html`, `input-control.html`), `powertoys-for-mac.html` (comparison) and `404.html`. `_headers` and `assets/` belong to both.
- Preview: `python3 site/preview.py` and open http://127.0.0.1:4831.
- Check: `python3 site/check.py` after every edit. It compares titles, descriptions, canonical URLs, alt text, JSON-LD, links, `sitemap.xml`, and `llms.md` with the pages.
- Verify: `node site/scripts/verify_site.mjs` after every edit. It checks landmarks, skip links, accessible names, text and focus contrast, page and anchor links, JSON-LD, script syntax, unused files, small-screen overflow rules, and file sizes. It reads files only, so look at the home page in a browser from 320 to 2560 px wide too: nothing may scroll sideways. `node --test 'site/scripts/*.test.mjs'` proves that each check still finds its defect and that the worker answers byte ranges.
- Keyboard focus is a fill, never a ring. On the text pages it is a solid light fill with dark text. On the home page every control that lights up under the pointer lights up for the keyboard too.
- Search files: `llms.md` is the text that the live site serves at `/llms.txt`. The deploy adds `/patchnotes` to the sitemap and the download URL to the home page's `SoftwareApplication`, and it removes `softwareVersion`, so leave these out here. Every question in a `FAQPage` block is also an `h3` and a `p` on the page, word for word. On the home page they stand in `#faq`.
- Deploy: commit, then run the samhq website deploy (`samhq_backend/web/deploy.zsh`), after the owner approves. It ships the committed `public/` and runs `worker/src/index.js`.
- Version: the worker (`worker/src/index.js`) writes the latest GitHub release into every `[data-version]` span and its `.dmg` asset into every `a[data-download]` link, cached for an hour. It also fills the star count into `[data-stars]` on the text pages, so no visitor calls api.github.com. The HTML keeps the last known release as the fallback. The words around the version (the macOS version, "coming soon", the number of versions) are plain text, so read them again for a large release.
- Films: Safari plays a film only from a server that answers byte ranges, so the worker answers them for `video/*`. `preview.py` does not, so check films there in another browser.
- Pictures: `scripts/pictures.mjs` makes the AVIF files next to each WebP or JPEG (`x.avif` at full size, `x_960.avif` at 960 px wide). It needs an `ffmpeg` with libaom. After you add or change a picture, put it in the list there, run `node site/scripts/pictures.mjs <name>`, and write `<picture><source type="image/avif" …><img …></picture>`, where the `img` keeps the older format, its `width` and its `height`. Visitors keep a file for a day, so a picture with new content also needs a new name.
- Slow or missing pictures: `pictures.js` puts `.wait` on a picture until it is there, then `.in`. If the AVIF fails it asks for the older format, and `.no-avif` on the page makes the backgrounds do the same. If the older one fails too it keeps the empty shape (`.fail`), so nothing moves and no broken icon shows. A picture that a script writes into the page starts with `class="wait"`. The styles are in `home/base.css` and `site.css`.

These ids are in links: `/#tools`, `/#notes`, `/#color`, `/#ruler`, `/#text`, `/#input`, `/#rsync`, `/#window`, `/#awake`, `/#about`, `/#compare`, `/#install`, `/#faq`, `/#pro`, `/#source`. `home/home.js` sends the older `/#color-picker`, `/#text-extractor`, `/#input-devices` and `/#pricing` to the new ones.

The site names only tools that are in MacPowerToys itself. Tools that ship as their own apps (`powertoys/Core/Companion.swift`) never appear here, in words, icons, or pictures.

## Home page files

| File | What it holds |
| --- | --- |
| `home/base.css`, `home/page.css` | Reset, colors, type, buttons, cards, section heads, hero list |
| `home/hero.css`, `home/hero.js` | The hero: film, tool list, the picture that takes the shape of each tool |
| `home/page.js` | Short names for all scripts, the sound button of the film, copy buttons, scroll bar |
| `home/home.js` | Starts the script of each part, sends old links to the new ids, loads backgrounds near the screen |
| `home/<part>.css`, `home/<part>.js` | One part: `nav`, `notes`, `color`, `ruler`, `text`, `input`, `rsync`, `window`, `awake`, `about`, `compare`, `install`, `faq`, `pro`, `source`, `footer` |
| `home/mac.js`, `home/mac_*.js`, `home/mac*.css` | Mac windows drawn in HTML, used by Ruler, Text Extractor and Window Control |
| `home/keys.js`, `home/play.js` | Key caps, and the Pause and Play button of every film |

Each part stands in `<div class="part p-<part>">`, and its script exports `mount(root)`. Link the sheets in the order of `index.html`: later ones win over earlier ones.

Only the hero loads at once. A picture below it has `loading="lazy"`. A large background gets its address from `.part.near` in `page.css`, which `home.js` sets one screen ahead. The launch film has `preload="none"` and loads when it plays, so never with reduced motion until the visitor presses Play. The licenses of the fonts are in `assets/home/fonts/LICENSES.txt`.

## Design picks

These picks are settled. Change them only with a new pick.

- Dark only, one style set. App pictures always show the Dark app. One wallpaper takes the color of the tool that is open in the hero.
- Nothing moves on hover or press. A fill changes, nothing else.
- Top bar: a floating glass bar that starts with no background. "Tools" opens the bar downward and shows all eight tools. The bar itself never changes its width, and nothing in it moves.
- Hero: "Stop paying for tiny expensive apps" on the left, the download button, the brew command and the price line on the right. Below, the launch film, then each tool for 4 seconds, then the film again. A tool that the visitor picks stays for 8 seconds.
- Section heads: the icon and the name of the tool are the headline, with one line below that says what it does.
- Every film has one Pause and Play button in its bottom corner. With reduced motion every film stands still until Play.
- Notes: one desktop with notes at the screen edge, and a card with settings that change them.
- Color Picker: pick a color from a photo, and the quick panel shows it.
- Ruler: a film that checks a page: the size of a button, the space around it, and what stands out of line.
- Text Extractor: a film with five examples.
- Input Control: lines from the buttons of a mouse to their settings.
- Cloud Sync: the same files after one hour, in Cloud Sync and in the Google Drive app.
- Window Control: a film of a full desktop, with the key caps under it.
- Awake: the real settings.
- "One app instead of ten+": old app icons fall into a tray and turn into the icons of the tools. Beside it, seven points with an icon each.
- Comparison: one raised column for MacPowerToys, other apps with gray icons, and a design rating in 10 dots. The reason for each rating of speed opens from its cell.
- Install: a disk image window, with the app that can be dragged to Applications.
- Pro: what is free, what needs Pro, and the discount for more than one tool: 5% for each tool after the first one, up to 30%.
- Footer: links, then the large "MacPowerToys" name.
- Text: plain words, one short line per text. A headline says what a tool does.
- Text pages: the blurred "Fractal Maze" wallpaper (`assets/wall/maze-blur.webp`) with film grain drawn by WebGL (`grain()` in `site.js`), and a real capture of the window (`assets/captures/<tool>/still@2x.webp`). Write the `@` as `%40` in an `img` URL, because the live host redirects `@`.

## Add a tool

1. Add the part to `public/index.html`: `<div class="part p-<part>"><section id="<part>">` with a head like the others (`header.sh`, `img.ti`, `b.an`, `h2`), and its `home/<part>.css`. When it has a script, add `home/<part>.js` with `mount(root)` and its name to `PARTS` in `home/home.js`.
2. Put its icon at `assets/home/i_<part>.webp` (128 px or more) and add it to the list in the top bar, to the hero (`.sa` and `.view`), and to the tray in `#about`.
3. Add it to the comparison in `home/compare_data.js`, to the Pro section when it needs Pro, and to the counts on the page ("all eight tools").
4. When a public release has the tool, copy a tool page, link it from the other tool pages, and add it to `sitemap.xml`, `llms.md`, the `featureList` in `index.html`, and `run_worker_first` in `worker/wrangler.jsonc`.
