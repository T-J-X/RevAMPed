#!/usr/bin/env python3
"""Fetch public UI guidance, retaining content hashes and article text, never account data."""
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from html.parser import HTMLParser
import hashlib
import json
from pathlib import Path
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parent
SOURCES = [
 ('A01','design/human-interface-guidelines/tab-bars'),
 ('A02','design/human-interface-guidelines/navigation-and-search'),
 ('A03','design/human-interface-guidelines/search-fields'),
 ('A04','design/human-interface-guidelines/materials'),
 ('A05','design/human-interface-guidelines/accessibility'),
 ('A06','design/human-interface-guidelines/typography'),
 ('A07','design/human-interface-guidelines/motion'),
 ('A08','design/human-interface-guidelines/playing-audio'),
 ('A09','documentation/technologyoverviews/adopting-liquid-glass'),
 ('A10','documentation/swiftui/applying-liquid-glass-to-custom-views'),
 ('A11','documentation/swiftui/view/tabviewbottomaccessory(content:)'),
 ('A12','documentation/swiftui/tabviewbottomaccessoryplacement'),
 ('A13','design/human-interface-guidelines/buttons'),
 ('A14','design/human-interface-guidelines/layout'),
 ('A15','documentation/swiftui/view/tabviewsearchactivation(_:)'),
 ('V01','https://developer.apple.com/library/archive/documentation/Performance/Conceptual/EnergyGuide-iOS/AvoidExtraneousGraphicsAndAnimations.html'),
 ('V02','documentation/metalkit/mtkview/drawablesize'),
 ('V03','documentation/metalkit/mtkview/preferredframespersecond'),
 ('V04','documentation/foundation/processinfo/thermalstate-swift.property'),
 ('V05','documentation/foundation/processinfo/islowpowermodeenabled'),
 ('M01','https://support.apple.com/guide/iphone/queue-up-your-music-ipha4521ef7d/ios'),
 ('M02','https://support.apple.com/guide/iphone/add-and-download-music-iph0cff2d191/ios'),
 ('M03','https://support.spotify.com/us/article/listen-offline/'),
 ('M04','https://support.spotify.com/us/article/play-queue/'),
 ('M05','https://www.plex.tv/plexamp/'),
 ('M06','https://support.plex.tv/articles/downloads-overview/'),
]

class ArticleHTML(HTMLParser):
    def __init__(self):
        super().__init__(); self.hidden=0; self.parts=[]; self.title=[]; self.in_title=False
    def handle_starttag(self,tag,attrs):
        if tag in ('script','style','noscript'): self.hidden+=1
        if tag=='title': self.in_title=True
        if tag in ('p','h1','h2','h3','h4','li','br','section','article'): self.parts.append('\n')
    def handle_endtag(self,tag):
        if tag in ('script','style','noscript'): self.hidden=max(0,self.hidden-1)
        if tag=='title': self.in_title=False
        if tag in ('p','h1','h2','h3','h4','li','section','article'): self.parts.append('\n')
    def handle_data(self,data):
        if not self.hidden:
            self.parts.append(data)
            if self.in_title: self.title.append(data)


def docc_text(node, refs):
    if isinstance(node,list): return ''.join(docc_text(x,refs) for x in node)
    if not isinstance(node,dict): return ''
    typ=node.get('type','')
    if typ=='reference':
        return node.get('overridingTitle') or refs.get(node.get('identifier'),{}).get('title','')
    if 'text' in node: return node['text']
    if 'code' in node: return '\n'.join(node['code']) if isinstance(node['code'],list) else str(node['code'])
    if 'inlineContent' in node: return docc_text(node['inlineContent'],refs)+'\n'
    if 'content' in node: return docc_text(node['content'],refs)+'\n'
    if 'items' in node: return docc_text(node['items'],refs)+'\n'
    if 'rows' in node: return docc_text(node['rows'],refs)+'\n'
    if 'cells' in node: return docc_text(node['cells'],refs)+'\n'
    return ''


def fetch(source):
    sid,path=source
    is_docc=not path.startswith('https:')
    human='https://developer.apple.com/'+path if is_docc else path
    url='https://developer.apple.com/tutorials/data/'+path+'.json' if is_docc else path
    record=dict(id=sid,url=human,retrieval_url=url,retrieved_at=datetime.now(timezone.utc).isoformat())
    try:
        req=urllib.request.Request(url,headers={'User-Agent':'RevAMPed-public-documentation-research/1.0'})
        with urllib.request.urlopen(req,timeout=40) as r:
            body=r.read(); record.update(status=r.status, final_url=r.geturl(),bytes=len(body),sha256=hashlib.sha256(body).hexdigest())
        if is_docc:
            doc=json.loads(body); refs=doc.get('references',{})
            title=doc.get('metadata',{}).get('title','')
            article=docc_text(doc.get('abstract',[]),refs)+'\n'+docc_text(doc.get('primaryContentSections',[]),refs)
            # Primary sections wrap their narrative content without a `type` tag.
            if len(article)<100:
                article='\n'.join(docc_text(s.get('content',[]),refs) for s in doc.get('primaryContentSections',[]))
            record['document_metadata']=doc.get('metadata',{})
        else:
            parser=ArticleHTML(); parser.feed(body.decode('utf-8','replace'))
            title=''.join(parser.title).strip(); article=''.join(parser.parts)
        article='\n'.join(' '.join(line.split()) for line in article.splitlines() if line.strip())
        record.update(title=title, text_characters=len(article), text_path=f'{sid}.txt', text_sha256=hashlib.sha256((article+'\n').encode()).hexdigest())
        (ROOT/f'{sid}.txt').write_text(article+'\n')
    except Exception as e:
        record['error']=str(e)
        if isinstance(e,urllib.error.HTTPError): record['status']=e.code
    return record

if __name__=='__main__':
    with ThreadPoolExecutor(max_workers=5) as pool: records=list(pool.map(fetch,SOURCES))
    (ROOT/'sources.json').write_text(json.dumps(records,indent=2)+'\n')
    for r in records: print(r['id'],r.get('status'),r.get('title',r.get('error')),r.get('text_characters',0))
