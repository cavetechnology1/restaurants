from pathlib import Path
from html.parser import HTMLParser
import re
ROOT = Path(__file__).parent
class Page(HTMLParser):
    def __init__(self):
        super().__init__(); self.ids=set(); self.links=[]; self.images=[]; self.h1=0; self.lang=None; self.direction=None; self.noindex=False
    def handle_starttag(self, tag, attrs):
        a=dict(attrs)
        if 'id' in a:
            assert a['id'] not in self.ids, 'duplicate ID'; self.ids.add(a['id'])
        if tag=='html': self.lang=a.get('lang'); self.direction=a.get('dir')
        if tag=='h1': self.h1+=1
        if tag in ('a','link') and a.get('href'): self.links.append(a['href'])
        if tag=='img': self.images.append(a); self.links.append(a['src'])
        if tag=='meta' and a.get('name')=='robots': self.noindex='noindex' in a.get('content','')
        assert tag not in ('script','iframe','form'), 'unexpected active/external content'
for name,lang,direction in [('index.html','en','ltr'),('ar.html','ar','rtl')]:
    text=(ROOT/name).read_text(); p=Page(); p.feed(text)
    assert p.lang==lang and p.direction==direction and p.h1==1 and p.noindex
    assert all('alt' in img and img.get('width') and img.get('height') for img in p.images)
    for href in p.links:
        if href.startswith('#'): assert href[1:] in p.ids, href
        elif ':' not in href: assert (ROOT/href).is_file(), href
        else: assert href in ('mailto:info@cave.technology','https://www.cave.technology','https://pos.cave.technology','https://shops.cave.technology'), href
    assert 'info@cave.technology' in text and ('not live' in text if lang=='en' else 'غير متاحة' in text)
    assert 'كيف للمطاعم' not in text
for ref in re.findall(r'url\(([^)]+)\)', (ROOT/'assets/styles.css').read_text()):
    assert (ROOT/'assets'/ref.strip('"\'')).is_file(),ref
assert 'Disallow: /' in (ROOT/'robots.txt').read_text()
print('PASS: two language pages, unique headings/IDs, local assets, link targets, image metadata, no scripts/forms/third-party assets, indexing/release guardrails.')
