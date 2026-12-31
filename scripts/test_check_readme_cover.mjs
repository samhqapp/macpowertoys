// node --test scripts/test_check_readme_cover.mjs: a current cover passes; a swapped or old picture fails.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, beforeEach, test } from 'node:test';
import { problems } from './check_readme_cover.mjs';

const base = mkdtempSync(join(tmpdir(), 'readme_cover_'));
after(() => rmSync(base, { recursive: true, force: true }));
const app = join(base, 'app'), pro = join(base, 'pro');
const git = (repo, ...args) => execFileSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ...args], { encoding: 'utf8' }).trim();
const put = (repo, file, text) => {
  writeFileSync(join(repo, file), text);
  git(repo, 'add', '-A');
  git(repo, 'commit', '-qm', file);
  return git(repo, 'rev-parse', 'HEAD');
};
const pins = (version) => JSON.stringify({ pins: [{ identity: 'kit', state: { version } }] });
for (const dir of [join(app, 'docs/readme'), join(app, 'ui'), pro]) mkdirSync(dir, { recursive: true });
for (const repo of [app, pro]) execFileSync('git', ['init', '-q', repo]);

const record = {
  files: { 'cover.webp': createHash('sha256').update('picture').digest('hex') },
  shared_sources: ['ui/shared.swift'], ui_package: { file: 'pins.json', name: 'kit' },
  tiles: { Ruler: { sources: ['ui/ruler.swift'] }, 'Color Picker': { pro_sources: ['colors.swift'] } },
};
put(app, 'pins.json', pins('1'));
put(app, 'ui/shared.swift', '1');
put(app, 'docs/readme/cover.webp', 'picture');
record.commit = put(app, 'ui/ruler.swift', '1');
record.pro_commit = put(pro, 'colors.swift', '1');
const save = (change = {}) => put(app, 'docs/readme/cover_shots.json', JSON.stringify({ ...record, ...change, at: Math.random() }));
const start = save();
beforeEach(() => { git(app, 'reset', '-q', '--hard', start); git(pro, 'reset', '-q', '--hard', record.pro_commit); });
const found = (options = { pro }) => problems(app, options).join('; ');

test('a current cover passes, also after a change somewhere else', () => {
  assert.equal(found(), '');
  put(app, 'other.txt', 'x');
  put(pro, 'other.txt', 'x');
  assert.equal(found(), '');
});
test('a swapped picture fails without any history', () => {
  put(app, 'docs/readme/cover.webp', 'another picture');
  assert.match(found({ files: true }), /cover.webp was replaced/);
});
test('a changed screen, shared part or UI package makes the cover old', () => {
  put(app, 'ui/ruler.swift', '2');
  put(app, 'ui/shared.swift', '2');
  put(app, 'pins.json', pins('2'));
  assert.match(found(), /Every tile: changed.*shared.swift; Every tile: kit was 1, now 2; Ruler: changed.*ruler.swift/);
});
test('a tool with a Pro window needs a picture of the Pro window', () => {
  assert.match(found({}), /Color Picker: not checked/);
  put(pro, 'colors.swift', '2');
  assert.match(found(), /Color Picker: changed.*colors.swift/);
  save({ pro_commit: undefined });
  assert.match(found(), /Color Picker: taken from a build without Pro/);
});
test('a dead source path and an unknown commit fail', () => {
  git(app, 'rm', '-q', 'ui/ruler.swift');
  git(app, 'commit', '-qm', 'gone');
  assert.match(found(), /Ruler: these source paths are gone/);
  save({ commit: '0'.repeat(40) });
  assert.match(found(), /Every tile: taken from commit 0+, which/);
});
