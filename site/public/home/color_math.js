// The color math of the Color Picker part: the same results as the app.
const lin = (v) => (v /= 255) <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4;
export const hex = (c) => '#' + c.map((v) => v.toString(16).padStart(2, '0')).join('').toUpperCase();
const rgbOf = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));
export const hsl = (c) => {
  const [r, g, b] = c.map((v) => v / 255), mx = Math.max(r, g, b), mn = Math.min(r, g, b), l = (mx + mn) / 2, d = mx - mn; if (!d) return [0, 0, l];
  return [60 * (mx === r ? (g - b) / d + (g < b ? 6 : 0) : mx === g ? (b - r) / d + 2 : (r - g) / d + 4), l > .5 ? d / (2 - mx - mn) : d / (mx + mn), l];
};
export const fromHsl = ([h, s, l]) => [0, 8, 4].map((n) => { const k = (n + h / 30) % 12, a = s * Math.min(l, 1 - l); return Math.round(255 * (l - a * Math.max(-1, Math.min(k - 3, 9 - k, 1)))); });
const lab = (c) => {
  const [r, g, b] = c.map(lin), l = Math.cbrt(.4122214708 * r + .5363325363 * g + .0514459929 * b), m = Math.cbrt(.2119034982 * r + .6806995451 * g + .1073969566 * b), s = Math.cbrt(.0883024619 * r + .2817188376 * g + .6299787005 * b);
  return [.2104542553 * l + .793617785 * m - .0040720468 * s, 1.9779984951 * l - 2.428592205 * m + .4505937099 * s, .0259040371 * l + .7827717662 * m - .808675766 * s];
};
const lch = (c) => { const [l, a, b] = lab(c), h = Math.atan2(b, a) * 180 / Math.PI; return `${Math.round(l * 100)}% ${Math.hypot(a, b).toFixed(3)} ${Math.round(h < 0 ? h + 360 : h)}`; };
const pct = (c) => { const [h, s, l] = hsl(c); return [Math.round(h) % 360, Math.round(s * 100), Math.round(l * 100)]; };
export const FORMATS = ['HEX', 'RGB', 'HSL', 'OKLCH'];
// As in the app, only OKLCH carries the opacity (a, in percent).
export const full = (c, f, a = 100) => { const [h, s, l] = pct(c); return { HEX: hex(c), RGB: `rgb(${c.join(', ')})`, HSL: `hsl(${h}, ${s}%, ${l}%)`, OKLCH: `oklch(${lch(c)}${a < 100 ? ` / ${a / 100}` : ''})` }[f]; };
export const short = (c, f) => ({ HEX: hex(c), RGB: c.join(' '), HSL: pct(c).join(' '), OKLCH: lch(c) })[f];
const lum = (c) => { const [r, g, b] = c.map(lin); return .2126 * r + .7152 * g + .0722 * b; };
export const ink = (c) => lum(c) > .42 ? '#1c1c1c' : '#fff';
export const WHITE = [255, 255, 255], BLACK = [0, 0, 0], GRAPHITE = rgbOf('#303236');
export const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
export const grade = (r) => r >= 7 ? 'AAA' : r >= 4.5 ? 'AA' : r >= 3 ? 'AA large' : 'Fail';
export const apca = (text, bg) => {
  const Y = (c) => { const v = .2126729 * (c[0] / 255) ** 2.4 + .7151522 * (c[1] / 255) ** 2.4 + .072175 * (c[2] / 255) ** 2.4; return v > .022 ? v : v + (.022 - v) ** 1.414; }, t = Y(text), b = Y(bg);
  if (Math.abs(b - t) < .0005) return 0;
  const s = b > t ? (b ** .56 - t ** .57) * 1.14 : (b ** .65 - t ** .62) * 1.14; return Math.abs(s) < .1 ? 0 : Math.round((Math.abs(s) - .027) * 100);
};
export const mix = (c, o, k) => c.map((v, i) => Math.round(v + (o[i] - v) * k));
// The nearest color that reaches 4.5 : 1 with this text: same hue and saturation, lightness moved the least.
export const fix = (bg, text) => {
  const [h, s, l] = hsl(bg), step = lum(text) > lum(bg) ? -.0005 : .0005;
  for (let v = l; v >= 0 && v <= 1; v += step) { const c = fromHsl([h, s, v]); if (ratio(c, text) >= 4.5) return c; } return bg;
};
const NAMES = 'Black 000000,Graphite 303236,Charcoal 3A3D44,Slate 52555A,Gray 8E8E93,Fog A9AFB8,Silver C7C7CC,Oat D8D6C9,Chalk F5F5F5,White FFFFFF,Wine A80139,Red E5303A,Cherry F23456,Neon Pink FD0053,Rose D59CC5,Pale Pink F3C9CF,Coral F2735A,Tangerine E65416,Clay ED743F,Orange FF9500,Apricot FFAF50,Peach F4C180,Sand FFEED0,Mustard F1D43A,Yellow FFD60A,Pollen FAFFA3,Lime C6E772,Fern 66D47E,Green 34C759,Moss 437A5B,Pine 073835,Mint 5BE7C4,Teal 00A79D,Lagoon 43D9E7,Cyan 23B2DA,Sky 8DB8E6,Blue 0A84FF,Steel Blue 4F6D8F,Navy 1F2A44,Indigo 393C83,Midnight 1A273A,Iris 7A56D0,Lavender B7A7D9,Violet 824C97,Dusk 423465,Plum 4D3A4D,Orchid BE5CA9,Mauve 9C7A97,Taupe 857671,Bean 4E413B,Brown 8B5A2B,Rust C24D2C,Linen E2DED3,Cream FBF5B7,Ice Blue CFE0F0'
  .split(',').map((s) => [s.slice(0, -7), lab(rgbOf('#' + s.slice(-6)))]);
export const nameOf = (c) => { const a = lab(c); let best = '', d = 9; for (const [n, b] of NAMES) { const e = (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2; if (e < d) d = e, best = n; } return best; };
export const item = (c, name) => (typeof c === 'string' ? { c: rgbOf(c), name } : { c, name: name || nameOf(c) });
{ // Every expected value is read from the app's own window (Espresso, #3B2417).
  const c = rgbOf('#3B2417'), eq = (a, b) => console.assert(a === b, `Color Picker math: ${a}, not ${b}`);
  eq(full(c, 'HSL'), 'hsl(22, 44%, 16%)'); eq(full(c, 'OKLCH'), 'oklch(29% 0.042 50)'); eq(ratio(WHITE, c).toFixed(1), '14.5'); eq(ratio(GRAPHITE, c).toFixed(1), '1.1'); eq(apca(WHITE, c), 104);
  eq(hex(mix(c, WHITE, .6)), '#B1A7A2'); eq(hex(mix(c, BLACK, .3)), '#291910'); eq(hex(fromHsl(hsl(c))), '#3B2417'); eq(grade(ratio(WHITE, fix(rgbOf('#F2B544'), WHITE))), 'AA');
}
export const PALETTES = [
  ['Unfiled', 'Apricot F2B544,Moss 2F7D6D,Iris 4F5BD5,Midnight 1F2A37,Linen E9E4DA,Rust C2410C'], ['Autumn poster', 'Pumpkin D9682B,Maple 9F2D20,Mustard E0A526,Pine 2F4B3C,Cream F6EBD6'],
  ['Dashboard', 'Ink 111827,Blue 2563EB,Green 16A34A,Amber F59E0B,Red DC2626,Mist E5E7EB'], ['Travel app', 'Lagoon 0E8C9B,Sunset F2784B,Sand F4D9A8,Deep sea 123C5A,Coral F4A6A0,Foam E4F3F1'],
  ['Coffee shop', 'Espresso 3B2417,Caramel C68642,Oat milk EFE3D0,Matcha 7A9A4E,Clay B4553A,Night 1C1A19'],
].map(([name, list]) => ({ name, items: list.split(',').map((s) => item('#' + s.slice(-6), s.slice(0, -7))) }));
