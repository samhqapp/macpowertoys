// Stops an old app picture in the README cover. docs/readme/cover_shots.json records the app build each tile was taken from.
//   node scripts/check_readme_cover.mjs --files        the cover files are the recorded ones (needs no Git history)
//   node scripts/check_readme_cover.mjs [--pro <dir>]  also: no screen changed after its picture was taken
// A tile with "pro_sources" is drawn by the optional Pro sources, so its check needs that checkout (PRO_ROOT in the Makefile).
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, readFileSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const git = (repo, ...args) => execFileSync('git', ['-C', repo, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
const RECORD = 'docs/readme/cover_shots.json';

/** Files under `sources` that changed between the recorded commit and the current one, or the reason that nobody can tell. */
function changes(repo, commit, sources) {
  const gone = sources.filter((path) => !git(repo, 'ls-files', '--', path));
  if (gone.length) return `these source paths are gone, fix ${RECORD}: ${gone.join(', ')}`;
  let changed;
  try { changed = git(repo, 'diff', '--name-only', commit, 'HEAD', '--', ...sources).split('\n').filter(Boolean); }
  catch { return `taken from commit ${commit}, which this checkout does not have`; }
  return changed.length ? `changed since its picture: ${changed.slice(0, 3).join(', ')}${changed.length > 3 ? ` and ${changed.length - 3} more` : ''}` : '';
}

function uiPackage(repo, commit, { file, name }) {
  const state = JSON.parse(git(repo, 'show', `${commit}:${file}`)).pins.find((pin) => pin.identity === name)?.state;
  if (!state) throw new Error(`${file} has no ${name}`);
  return state.version ?? state.revision;
}

export function problems(root, { files = false, pro } = {}) {
  const record = JSON.parse(readFileSync(join(root, RECORD), 'utf8')), out = [];
  for (const [file, sha256] of Object.entries(record.files)) {
    const path = join(root, 'docs/readme', file);
    if (!existsSync(path)) out.push(`${file} is missing`);
    else if (createHash('sha256').update(readFileSync(path)).digest('hex') !== sha256) out.push(`${file} was replaced, and ${RECORD} does not say from which app build`);
  }
  if (files) return out;

  const shared = changes(root, record.commit, record.shared_sources);
  if (shared) out.push(`Every tile: ${shared}`);
  try {
    const [then, now] = [record.commit, 'HEAD'].map((commit) => uiPackage(root, commit, record.ui_package));
    if (then !== now) out.push(`Every tile: ${record.ui_package.name} was ${then}, now ${now}`);
  } catch { out.push(`Every tile: cannot compare ${record.ui_package.name}, fix ui_package in ${RECORD}`); }
  for (const [tile, { sources = [], pro_sources: proSources = [] }] of Object.entries(record.tiles)) {
    const own = sources.length ? changes(root, record.commit, sources) : '';
    if (own) out.push(`${tile}: ${own}`);
    if (!proSources.length) continue;
    // The free build draws another window for these tools, so a picture from it is never right here.
    if (!record.pro_commit) out.push(`${tile}: taken from a build without Pro, which draws another window`);
    else if (!pro || !existsSync(pro)) out.push(`${tile}: not checked, pass --pro <Pro checkout>`);
    else {
      const why = changes(pro, record.pro_commit, proSources);
      if (why) out.push(`${tile}: ${why}`);
    }
  }
  return out;
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2), at = args.indexOf('--pro');
  const found = problems(join(import.meta.dirname, '..'), { files: args.includes('--files'), pro: at < 0 ? undefined : args[at + 1] });
  if (found.length) {
    console.error(`The README cover is old:\n  ${found.join('\n  ')}\nTake new pictures from the newest build, draw the cover again and update ${RECORD}.`);
    process.exit(1);
  }
  console.log('README cover: current');
}
