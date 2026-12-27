// Serves the static site and writes live GitHub facts into the page: the latest release version into every
// [data-version] span, the release's DMG into every [data-download] link, and the star count into [data-stars].
// The HTML keeps the last known release and the word "Star", so a GitHub outage changes nothing.
// Visitors never call api.github.com; the worker does, at most twice an hour.
const REPO = 'samhqapp/macpowertoys';
const TTL = 3600;
const MIN_STARS = 25;
const GH = { headers: { 'User-Agent': 'macpowertoys-site', Accept: 'application/vnd.github+json' } };

async function ghJSON(path) {
  try {
    const res = await fetch(`https://api.github.com/repos/${REPO}${path}`, GH);
    return res.ok ? await res.json() : null;
  } catch {
    return null;
  }
}

function starLabel(c) {
  if (!(c >= MIN_STARS)) return null;
  return c >= 1000 ? (c / 1000).toFixed(c < 10000 ? 1 : 0).replace(/\.0$/, '') + 'k' : String(c);
}

async function githubFacts(ctx) {
  const cache = caches.default;
  const key = new Request(`https://cache.internal/${REPO}/site-facts`);
  const hit = await cache.match(key);
  if (hit) return hit.json();
  const facts = {};
  const [release, repo] = await Promise.all([ghJSON('/releases/latest'), ghJSON('')]);
  if (release) {
    const tag = String(release.tag_name || '');
    const dmg = (release.assets || []).find((a) => /\.dmg$/i.test(a.name || ''));
    // Both or neither: a new version next to the download of the old one misleads.
    if (/^v?\d+\.\d+\.\d+$/.test(tag) && dmg && /^https:\/\/github\.com\//.test(dmg.browser_download_url)) {
      facts.version = tag.replace(/^v/, '');
      facts.dmg = dmg.browser_download_url;
    }
  }
  const stars = starLabel(repo && repo.stargazers_count);
  if (stars) facts.stars = stars;
  // An empty entry is cached too, so a GitHub outage costs two calls an hour, not two per visit.
  ctx.waitUntil(cache.put(key, new Response(JSON.stringify(facts), { headers: { 'Cache-Control': `max-age=${TTL}` } })));
  return facts;
}

// Safari plays a film only when the server answers byte ranges. The asset store always sends the whole file.
// shortcut: reads the whole film into memory for each part, move films to a media host when one is over 25 MB.
async function filmPart(request, res) {
  const headers = new Headers(res.headers);
  headers.set('Accept-Ranges', 'bytes');
  const [, from, to] = /^bytes=(\d*)-(\d*)$/.exec(request.headers.get('Range') || '') || [];
  if (request.method !== 'GET' || (!from && !to)) return new Response(res.body, { status: res.status, headers });
  const film = await res.arrayBuffer(), size = film.byteLength;
  const first = from ? Number(from) : Math.max(0, size - Number(to));
  const last = from && to ? Math.min(Number(to), size - 1) : size - 1;
  if (first > last) {
    headers.set('Content-Range', `bytes */${size}`);
    headers.set('Content-Length', '0');
    return new Response(null, { status: 416, headers });
  }
  headers.set('Content-Range', `bytes ${first}-${last}/${size}`);
  headers.set('Content-Length', String(last - first + 1));
  return new Response(film.slice(first, last + 1), { status: 206, headers });
}

export default {
  async fetch(request, env, ctx) {
    const res = await env.ASSETS.fetch(request);
    const type = res.headers.get('Content-Type') || '';
    if (type.startsWith('video/') && res.status === 200) return filmPart(request, res);
    if (!type.includes('text/html')) return res;
    const { version, dmg, stars } = await githubFacts(ctx);
    if (!version && !stars) return res;
    const page = new HTMLRewriter();
    if (version) {
      page.on('[data-version]', { element(el) { el.setInnerContent(version); } });
      page.on('a[data-download]', { element(el) { el.setAttribute('href', dmg); } });
    }
    if (stars) page.on('[data-stars]', { element(el) { el.setInnerContent(stars); } });
    return page.transform(res);
  },
};
