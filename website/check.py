from pathlib import Path
from html.parser import HTMLParser
import json
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).parent
HOME = 'https://restaurants.cave.technology/'
ARABIC = HOME + 'ar.html'
STYLESHEET = 'assets/styles-panorama-20261120.css'
VOID_ELEMENTS = {'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input',
                 'link', 'meta', 'param', 'source', 'track', 'wbr'}

class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = set()
        self.links = []
        self.images = []
        self.stylesheets = []
        self.hero_count = 0
        self.hero_stack = []
        self.hero_images = []
        self.meta = {}
        self.alternates = {}
        self.canonical = None
        self.h1 = 0
        self.lang = None
        self.direction = None

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        classes = set(a.get('class', '').split())
        starts_hero = tag == 'section' and 'hero' in classes
        if starts_hero:
            self.hero_count += 1
        if starts_hero or self.hero_stack:
            assert not classes & {'scene', 'scene-photo', 'scene-screen'}, 'layered hero markup'
            if tag == 'img':
                parent, parent_attrs = self.hero_stack[-1]
                assert parent == 'a', 'hero image must link to the full-size floor plan'
                self.hero_images.append((a, parent_attrs['href']))
            if tag not in VOID_ELEMENTS:
                self.hero_stack.append((tag, a))
        if 'id' in a:
            assert a['id'] not in self.ids, 'duplicate ID'
            self.ids.add(a['id'])
        if tag == 'html':
            self.lang, self.direction = a.get('lang'), a.get('dir')
        if tag == 'h1':
            self.h1 += 1
        if tag == 'a':
            self.links.append(a['href'])
        if tag == 'link':
            if a['rel'] == 'alternate':
                self.alternates[a['hreflang']] = a['href']
            elif a['rel'] == 'canonical':
                self.canonical = a['href']
            else:
                self.links.append(a['href'])
                if a['rel'] == 'stylesheet':
                    self.stylesheets.append(a['href'])
        if tag == 'img':
            self.images.append(a)
            self.links.append(a['src'])
        if tag == 'meta':
            self.meta[a.get('name', a.get('property'))] = a.get('content')
        assert tag not in ('iframe', 'form'), 'unexpected external content'
        if tag == 'script':
            assert a == {'type': 'application/ld+json'}, 'unexpected executable script'

    def handle_endtag(self, tag):
        if self.hero_stack and tag not in VOID_ELEMENTS:
            opened, _ = self.hero_stack.pop()
            assert opened == tag, 'unbalanced hero markup'

for name, lang, direction, canonical in [
    ('index.html', 'en', 'ltr', HOME),
    ('ar.html', 'ar', 'rtl', ARABIC),
]:
    text = (ROOT / name).read_text()
    page = Page()
    page.feed(text)
    assert (page.lang, page.direction, page.h1) == (lang, direction, 1)
    assert page.canonical == page.meta['og:url'] == canonical
    assert page.alternates == {'en': HOME, 'ar': ARABIC, 'x-default': HOME}
    assert page.meta['robots'] == 'index, follow'
    assert page.meta['description'] == page.meta['og:description']
    metadata = json.loads(re.search(r'<script type="application/ld\+json">(.+?)</script>', text, re.S)[1])
    assert metadata['inLanguage'] == lang and metadata['url'] == canonical
    assert (ROOT / page.meta['og:image'].removeprefix(HOME)).is_file()
    assert all('alt' in image and image.get('width') and image.get('height') for image in page.images)
    assert page.stylesheets == [STYLESHEET], 'each language needs the versioned stylesheet'
    assert page.hero_count == 1 and not page.hero_stack, 'expected one complete hero section'
    assert len(page.hero_images) == 1, 'expected one composed hero image'
    image, floor_plan = page.hero_images[0]
    assert image['src'] == f'assets/hero-cashier-panorama-{lang}-20261120.webp'
    assert (image['width'], image['height']) == ('1817', '866') and image['alt'].strip()
    assert floor_plan == f'assets/floor-plan-service-{lang}-20261120.png'
    assert page.meta['og:image'] == HOME + image['src']
    assert (page.meta['og:image:width'], page.meta['og:image:height']) == (image['width'], image['height'])
    assert metadata['screenshot'] == HOME + floor_plan
    allowed = {'mailto:info@cave.technology', 'https://www.cave.technology',
               'https://pos.cave.technology', 'https://shops.cave.technology'}
    for href in page.links:
        if href.startswith('#'):
            assert href[1:] in page.ids, href
        elif ':' not in href:
            assert (ROOT / href).is_file(), href
        else:
            assert href in allowed, href
    assert 'info@cave.technology' in text and ('not live' in text if lang == 'en' else 'غير متاحة' in text)
    assert 'كيف للمطاعم' not in text

stylesheet = ROOT / page.stylesheets[0]
for ref in re.findall(r'url\(([^)]+)\)', stylesheet.read_text()):
    assert (stylesheet.parent / ref.strip("\"'")).is_file(), ref
hosting = json.loads((ROOT.parent / 'firebase.landing.json').read_text())['hosting']
revalidate = {'key': 'Cache-Control', 'value': 'public, max-age=0, must-revalidate'}
revalidated_sources = {rule['source'] for rule in hosting['headers'] if revalidate in rule['headers']}
assert {'/', '**/*.html'} <= revalidated_sources, 'root and explicit HTML routes must revalidate'
assert f'Sitemap: {HOME}sitemap.xml' in (ROOT / 'robots.txt').read_text()
entries = ET.parse(ROOT / 'sitemap.xml').findall('.//{http://www.sitemaps.org/schemas/sitemap/0.9}loc')
assert {entry.text for entry in entries} == {HOME, ARABIC}
print('PASS: localized pages, single-image heroes, cache rules, assets, anchors and metadata.')
