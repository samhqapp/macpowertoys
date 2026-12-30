#!/usr/bin/env node
// Zips the separate apps (`make companion`, then `make notarize-app INSTALL_APP=<app>`) and writes their Marketplace
// catalog. Upload each zip to its own release tag, macpowertoys-<tool>-v<version>, of samhqapp/releases, then commit
// catalog.json and the icons folder to the macpowertoys folder there.
// Usage: node scripts/separate_apps_catalog.mjs <folder with the .app bundles> <output folder> [prices.json] [more_apps.json]
// prices.json: {"<tool id>": {"cents": 999, "currency": "USD", "period": "year"}}. A tool without one shows no price.
// more_apps.json: {"<tool id>": ["<name>", "<category>", "<summary>"]}, the apps that the Pro checkout adds.
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const [appsDir, out, pricesFile, moreFile] = process.argv.slice(2).map((p) => path.resolve(p));
if (!appsDir || !out) throw new Error('Usage: separate_apps_catalog.mjs <apps folder> <output folder> [prices.json] [more_apps.json]');
const prices = pricesFile ? JSON.parse(fs.readFileSync(pricesFile, 'utf8')) : {};
const repo = 'https://github.com/samhqapp/releases';
const raw = 'https://raw.githubusercontent.com/samhqapp/releases/main/macpowertoys';
const apps = { // name, category, summary, and the file name where it is not the name
  portman: ['Portman', 'developer', 'See and stop processes that hold ports'],
  fan: ['Fans', 'system', 'Fan speed, temperature and presets'],
  logs: ['Event Viewer', 'developer', 'Read app and system logs in one place'],
  'system-control': ['System Stats', 'system', 'See what your Mac is busy with and quit what you do not need', 'System Control'],
  ...(moreFile && JSON.parse(fs.readFileSync(moreFile, 'utf8'))),
};
const run = (cmd, args) => execFileSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });

fs.mkdirSync(path.join(out, 'icons'), { recursive: true });
const tools = Object.entries(apps).map(([id, [name, category, summary, file = name]]) => {
  const app = path.join(appsDir, `${file}.app`);
  const info = JSON.parse(run('plutil', ['-convert', 'json', '-o', '-', path.join(app, 'Contents/Info.plist')]));
  if (info.MPTCompanionTool !== id) throw new Error(`${app} is not the ${id} app`);
  run('xcrun', ['stapler', 'validate', app]); // Marketplace refuses an app that is not notarized.
  const version = info.CFBundleShortVersionString, zip = path.join(out, `${id}-${version}.zip`);
  fs.rmSync(zip, { force: true });
  run('ditto', ['-c', '-k', '--keepParent', app, zip]);
  run('sips', ['-s', 'format', 'png', '-Z', '512', path.join(app, `Contents/Resources/${info.CFBundleIconFile}.icns`),
    '--out', path.join(out, `icons/${id}.png`)]);
  return {
    id, name, summary, category, manual: [], iconURL: `${raw}/icons/${id}.png`, version, build: Number(info.CFBundleVersion),
    minHostVersion: '3.0.0', minHostBuild: 0, minMacOSVersion: info.LSMinimumSystemVersion,
    artifact: {
      url: `${repo}/releases/download/macpowertoys-${id}-v${version}/${id}-${version}.zip`,
      sha256: createHash('sha256').update(fs.readFileSync(zip)).digest('hex'),
      bundleID: info.CFBundleIdentifier, teamID: 'GF57JXJF5A', architectures: ['arm64'],
    },
    ...(prices[id] && { price: prices[id] }),
  };
});
const updated = new Date().toISOString().replace(/\.\d+Z$/, 'Z');
fs.writeFileSync(path.join(out, 'catalog.json'), `${JSON.stringify({
  formatVersion: 1, source: { id: 'macpowertoys-separate-apps', name: 'MacPowerToys separate apps', updated }, tools,
}, null, 2)}\n`);
console.log(`${tools.length} apps in ${out}`);
