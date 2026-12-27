"""Search checks for site/public: titles, descriptions, canonical URLs, alt text, JSON-LD, links, sitemap, llms.md.
usage: python3 site/check.py"""
import json, os, re, sys
from html.parser import HTMLParser
from xml.etree import ElementTree

SITE = "https://macpowertoys.samhq.app"
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "public")
ELSEWHERE = {"/patchnotes"}  # The shared samhq website Worker serves this page.
errors = []


class Page(HTMLParser):
    def __init__(self, html):
        super().__init__()
        self.title, self.meta, self.canonical, self.links = "", {}, None, []
        self.schema, self.headings, self.faq, self.no_alt = [], [], {}, []
        self.tag, self.text, self.question = None, "", None
        self.faq_section = None  # True inside <section id="faq">, False after it, None on a page without one.
        self.feed(html)

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "section" and a.get("id") == "faq":
            self.faq, self.question, self.faq_section = {}, None, True
        if tag == "meta":
            self.meta[a.get("name") or a.get("property")] = a.get("content")
        elif tag == "link" and a.get("rel") == "canonical":
            self.canonical = a["href"]
        elif tag == "a":
            self.links.append(a.get("href", ""))
        elif tag == "img" and "alt" not in a:
            self.no_alt.append(a.get("src"))
        if tag in ("title", "h1", "h2", "h3", "p") or tag == "script" and a.get("type") == "application/ld+json":
            self.tag, self.text = tag, ""

    def handle_data(self, data):
        self.text += data

    def handle_endtag(self, tag):
        if tag == "section" and self.faq_section:
            self.question, self.faq_section = None, False
        if tag != self.tag:
            return
        text, self.tag = " ".join(self.text.split()), None
        if tag == "title":
            self.title = text
        elif tag == "script":
            self.schema.append(json.loads(self.text))
        elif tag == "p":
            if self.question:
                self.faq[self.question], self.question = text, None
        else:
            self.headings.append(int(tag[1]))
            self.question = text if tag == "h3" and self.faq_section is not False else None


def check(ok, message):
    if not ok:
        errors.append(message)


def read(name):
    with open(os.path.join(ROOT, name), encoding="utf-8") as f:
        return f.read()


pages = {("/" if n == "index.html" else "/" + n[:-5]): Page(read(n))
         for n in sorted(os.listdir(ROOT)) if n.endswith(".html") and n != "404.html"}

for path, p in pages.items():
    url, desc = SITE + path, p.meta.get("description") or ""
    check(p.canonical == url, f"{path}: canonical is {p.canonical}")
    check(p.meta.get("og:url") == url, f"{path}: og:url is {p.meta.get('og:url')}")
    check(p.meta.get("og:title") == p.title, f"{path}: og:title differs from the title")
    check(p.meta.get("og:description") == desc, f"{path}: og:description differs from the description")
    check(p.meta.get("og:image") and p.meta.get("twitter:card"), f"{path}: no share image or card")
    check(0 < len(p.title) <= 70, f"{path}: title has {len(p.title)} characters")
    check(50 <= len(desc) <= 160, f"{path}: description has {len(desc)} characters")
    check(not p.no_alt, f"{path}: images with no alt: {p.no_alt}")
    check(p.headings.count(1) == 1 and all(b - a <= 1 for a, b in zip(p.headings, p.headings[1:])),
          f"{path}: heading levels are {p.headings}")
    for link in p.links:
        target = link.split("#")[0]
        check(not target.startswith("/") or target in pages or target in ELSEWHERE, f"{path}: broken link {link}")

    nodes = [n for s in p.schema for n in s.get("@graph", [s])]
    found = {n["@type"]: n for n in nodes}
    if path in ("/privacy", "/terms"):
        continue
    want = {"SoftwareApplication", "FAQPage"} | (set() if path == "/" else {"BreadcrumbList"})
    check(want <= set(found), f"{path}: JSON-LD is missing {want - set(found)}")
    faq = {q["name"]: q["acceptedAnswer"]["text"] for q in found.get("FAQPage", {}).get("mainEntity", [])}
    check(faq == p.faq, f"{path}: FAQ JSON-LD differs from the page at {sorted(set(faq.items()) ^ set(p.faq.items()))}")
    if "BreadcrumbList" in found:
        check(found["BreadcrumbList"]["itemListElement"][-1]["item"] == url, f"{path}: breadcrumb ends elsewhere")
    app = found.get("SoftwareApplication", {})
    shots = app.get("screenshot", [])
    for image in [app.get("image", ""), *([shots] if isinstance(shots, str) else shots)]:
        check(os.path.isfile(ROOT + image.removeprefix(SITE)), f"{path}: no file for {image}")

for field, values in (("title", [p.title for p in pages.values()]),
                      ("description", [p.meta.get("description") for p in pages.values()])):
    check(len(set(values)) == len(values), f"two pages share a {field}")

ns = "{http://www.sitemaps.org/schemas/sitemap/0.9}"
listed = {e.text for e in ElementTree.fromstring(read("sitemap.xml")).iter(ns + "loc")}
check(listed == {SITE + path for path in pages}, f"sitemap.xml differs from the pages: {listed ^ {SITE + p for p in pages}}")
check(f"Sitemap: {SITE}/sitemap.xml" in read("robots.txt"), "robots.txt does not name the sitemap")
cited = {u for u in re.findall(re.escape(SITE) + r"[^\s)]*", read("llms.md"))}
known = {SITE + path for path in pages.keys() | ELSEWHERE}
check(known == cited, f"llms.md differs from the pages: {known ^ cited}")

print("\n".join(errors) or f"site checks pass: {len(pages)} pages")
sys.exit(bool(errors))
