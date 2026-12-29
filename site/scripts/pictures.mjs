// Makes the AVIF pictures of the site, each at the sizes its place needs.
// node site/scripts/pictures.mjs            makes every missing file
// node site/scripts/pictures.mjs home/wall  makes the files of one picture again, after its source changed
// node site/scripts/pictures.mjs --check    exit 1 when a file is missing or left over
// Needs ffmpeg with libaom-av1. The sources stay in Git: they are the fallback for a browser without AVIF.
import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const ASSETS = join(import.meta.dirname, '..', 'public', 'assets');

// source: [quality (lower is better), kind, widths of the smaller files, width of the full file when the source is larger than any place shows it]
// "x.avif" is the full file and "x_640.avif" one that is 640 px wide.
// photo: 4:2:0 color. window: 4:4:4, so thin colored lines and text stay sharp. clear: the same, with see-through parts.
const PICTURES = {
  'wall/maze-blur.webp': [30, 'photo'],
  'home/wall.webp': [20, 'photo'], // all of it is fine fur
  // The window on the page of each tool
  'captures/color-picker/still@2x.webp': [20, 'clear'],
  'captures/text-extractor/still@2x.webp': [20, 'clear'],
  'captures/input-devices/still@2x.webp': [22, 'clear', [760], 1520],
  'captures/rsync/still@2x.webp': [22, 'clear', [760], 1520],
  'captures/ruler/still@2x.webp': [22, 'clear', [760], 1520],
  // Hero
  'home/notes_film.jpg': [28, 'photo', [960]],
  'home/color_photo.jpg': [19, 'photo', [864]], // its film grain would go first
  'home/frame.webp': [28, 'photo', [640], 1280],
  'home/color_picker.webp': [20, 'clear'],
  'home/text_extractor.webp': [20, 'clear'],
  'home/input_devices.webp': [20, 'clear'],
  'home/rsync.webp': [22, 'clear', [928], 1856],
  'home/ruler.webp': [22, 'clear', [1560], 3120],
  'home/main_awake_on.webp': [22, 'window', [800], 1600],
  // Notes
  'home/notes/w_peaks.webp': [26, 'photo', [1280]],
  'home/notes/cat_sheet.webp': [28, 'clear', [900]],
  'home/notes/browser.webp': [22, 'clear', [], 940],
  'home/notes/lake.webp': [28, 'photo', [], 660],
  // Color Picker. The loupe shows single pixels of the photo and reads its colors from them.
  'home/color/cove.webp': [25, 'photo', [1240]],
  'home/color/window_phone.webp': [22, 'window'],
  'home/win_color_1.webp': [22, 'window', [1240], 2480],
  // Ruler
  'home/ruler/wall_annapurna.webp': [30, 'photo'],
  ...Object.fromEntries(['dunes', 'night', 'red', 'ridge', 'water'].map((name) => [`home/ruler/print_${name}.webp`, [22, 'photo']])),
  // Text Extractor. 240 px is the small picture in the list; the next width is 1.5 times `put[0]` in home/text_stage.js.
  'home/text/w_ridge.webp': [30, 'photo'],
  'home/text/receipt.webp': [28, 'photo', [240, 1050]],
  'home/text/contract.webp': [28, 'photo', [240, 915]],
  'home/text/sign.webp': [28, 'photo', [240, 1305]],
  'home/text/label.webp': [28, 'photo', [240, 1110]],
  'home/text/tag.webp': [28, 'photo', [240, 870]],
  // Input Control
  'home/main_input_mouse.webp': [22, 'window', [902]],
  'home/input/r_mouse.webp': [22, 'window'],
  // Cloud Sync
  'home/rsync/clips.webp': [28, 'photo'],
  'home/rsync/dune.webp': [30, 'photo'],
  'home/win_rclone.webp': [22, 'window', [1000], 2000],
  // Window Control
  'home/window/d_ranges.webp': [30, 'photo'],
  'home/window/r_tomato.webp': [28, 'photo'],
  'home/window/r_salad.webp': [28, 'photo'],
  'home/window/r_lunch.webp': [28, 'photo'],
  'home/window/r_cream.webp': [28, 'photo'],
  'home/mac/c_lake.webp': [28, 'photo'],
  'home/mac/n_train.webp': [28, 'photo'],
  ...Object.fromEntries(Array.from({ length: 20 }, (_, i) => [`home/mac/p_${i + 1}.webp`, [28, 'photo']])),
  // Awake
  'home/awake/on.webp': [22, 'window'],
  'home/awake/on_half.webp': [22, 'window'],
  'home/awake/on_phone.webp': [22, 'window'],
};

const jobs = Object.entries(PICTURES).flatMap(([file, [quality, kind, smaller = [], full = Infinity]]) => {
  const name = file.replace(/(@2x)?\.\w+$/, ''); // the live host redirects "@"
  return [[full, ''], ...smaller.map((width) => [width, `_${width}`])]
    // A small file is drawn pixel by pixel, a full one on a dense screen that hides more loss.
    .map(([width, end]) => ({ name, source: join(ASSETS, file), out: join(ASSETS, `${name}${end}.avif`), width, quality: quality - (end ? 6 : 0), kind }));
});

function encode({ source, out, width, quality, kind }) {
  if (readFileSync(source).includes('ICCP')) throw new Error(`${source} has a color profile, which these settings would lose. Save it as sRGB first.`);
  // Without the exact flags ffmpeg draws the last column of an odd width black and every color a little dark.
  const exact = 'lanczos+accurate_rnd+full_chroma_int+full_chroma_inp', clear = kind === 'clear';
  const resize = `scale='min(${width},iw)':-1:flags=${exact}`;
  // 10 bits: with 8 the dark gray of a window turns a little green.
  const color = `scale=out_color_matrix=bt709:out_range=pc:flags=${exact},format=${kind === 'photo' ? 'yuv420p10le' : 'yuv444p10le'}[c]`;
  const filter = `sws_flags=${exact};[0:v]${resize},${clear ? `format=rgba,split[p][q];[q]alphaextract,format=gray10le,setparams=colorspace=bt709[a];[p]` : ''}${color}`;
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', source, '-filter_complex', filter, '-map', '[c]', ...(clear ? ['-map', '[a]'] : []),
    '-frames:v', '1', '-c:v', 'libaom-av1', '-still-picture', '1', '-cpu-used', '3', '-crf', String(quality),
    '-color_range', 'pc', '-colorspace:v:0', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'iec61966-2-1', out]);
  console.log(out.slice(ASSETS.length + 1), statSync(out).size);
}

const arg = process.argv[2];
if (arg === '--check') {
  const bad = [...new Set(jobs.flatMap(({ source, out }) => [source, out]))].filter((file) => !existsSync(file)).map((file) => file.slice(ASSETS.length + 1));
  const made = new Set(jobs.map(({ out }) => out)), extra = readdirSync(ASSETS, { recursive: true }).filter((file) => file.endsWith('.avif') && !made.has(join(ASSETS, file)));
  if (bad.length) console.error(`Missing: ${bad.join(', ')}\nRun: node site/scripts/pictures.mjs`);
  if (extra.length) console.error(`Not in the list of this script, so delete: ${extra.join(', ')}`);
  if (bad.length || extra.length) process.exit(1);
  console.log(`${jobs.length} pictures, none missing`);
} else {
  const picked = jobs.filter((job) => (arg ? job.name === arg : !existsSync(job.out)));
  if (arg && !picked.length) { console.error(`No picture is named ${arg}. Names: ${[...new Set(jobs.map((job) => job.name))].join(', ')}`); process.exit(1); }
  picked.forEach(encode);
}
