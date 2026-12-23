"""CI 用的假書源網站（內容全是自動產生的測試文字），每個回應故意慢 0.3 秒。"""
import io, json, struct, time, zipfile, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

H = 'http://127.0.0.1:8765'
SOURCE = [{
    'bookSourceUrl': '假書源', 'bookSourceName': '測試聚合源', 'bookSourceType': 0, 'enabled': True,
    'jsLib': "const HOST='%s'; function request(p){ return java.ajax(HOST+p); }" % H,
    'searchUrl': "<js>`data:;base64,${java.base64Encode(JSON.stringify({key:key}))},{\"type\":\"s\"}`</js>",
    'exploreUrl': "<js>let l=JSON.parse(request('/kinds')); l.concat(JSON.parse(request('/kinds2')))</js>",
    'ruleSearch': {'bookList': "<js>const q=JSON.parse(java.hexDecodeToString(result)); request('/list?k='+encodeURIComponent(q.key))</js>\n$.data",
                   'name': '$.name', 'author': '$.author', 'intro': '$.intro',
                   'bookUrl': "<js>`data:;base64,${java.base64Encode(JSON.stringify({id:result.id}))},{\"type\":\"d\"}`</js>"},
    'ruleExplore': {'bookList': '$.data'},
    'ruleBookInfo': {},
    'ruleToc': {'chapterList': "<js>const r=JSON.parse(java.hexDecodeToString(result)); request('/toc?id='+r.id)</js>$[*]",
                'chapterName': '$.t', 'chapterUrl': H + '/c?i={{$.i}}'},
    'ruleContent': {'content': "<js>JSON.parse(result).c</js>"},
}]


def png(w, h, f):
    raw = b''.join(b'\0' + b''.join(bytes(f(x, y)) for x in range(w)) for y in range(h))
    c = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    return b'\x89PNG\r\n\x1a\n' + c(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) + c(b'IDAT', zlib.compress(raw)) + c(b'IEND', b'')


def zipped(files):
    b = io.BytesIO()
    with zipfile.ZipFile(b, 'w', zipfile.ZIP_DEFLATED) as z:
        for k, v in files.items(): z.writestr(k, v)
    return b.getvalue()


PIC = png(300, 200, lambda x, y: (x * 255 // 300, y * 255 // 200, 140))
P = lambda k, n: ''.join('<p>這是第%d章的第%d段測試文字，確認插圖前後的文字位置正常。</p>' % (k, i) for i in range(1, n))
EPUB = zipped({
    'META-INF/container.xml': '<container><rootfiles><rootfile full-path="O/c.opf"/></rootfiles></container>',
    'O/c.opf': '<package><metadata><dc:title>插圖測試</dc:title></metadata><manifest><item id="封面" href="封面.png" media-type="image/png" properties="cover-image"/>'
               + ''.join('<item id="c%d" href="c%d.xhtml" media-type="application/xhtml+xml"/>' % (i, i) for i in range(1, 6))
               + '</manifest><spine>' + ''.join('<itemref idref="c%d"/>' % i for i in range(1, 6)) + '</spine></package>',
    'O/封面.png': PIC,
    **{'O/c%d.xhtml' % i: '<html><body><h1>第%d章</h1>%s<p><img src="封面.png"/></p>%s</body></html>' % (i, P(i, 4), P(i, 20)) for i in range(1, 6)},
})
D = lambda i: 'data:;base64,' + __import__('base64').b64encode(json.dumps({'id': i}).encode()).decode()
BOOK = lambda n, **k: {'name': n, 'author': '作者', 'origin': '假書源', 'originName': '測試聚合源', 'bookUrl': D(n) + ',{"type":"d"}', **k}
BACKUP = zipped({'backup.json': json.dumps({
    'app': 'legado_flutter', 'version': 3, 'sources': SOURCE, 'settings': {'fontSize': 19}, 'bookmarks': [{'id': 1}],
    'shelf': [BOOK('讀到一半的書', durChapterIndex=20, totalChapters=55, lastReadTime=1.7e12), BOOK('沒看過的書'),
              BOOK('資料夾裡一', group='追更中'), BOOK('資料夾裡二', group='追更中'), BOOK('漫畫書', type=2),
              {'name': '插圖測試', 'origin': 'local', 'bookUrl': 'local://舊編號/插圖測試.epub', 'durChapterIndex': 0, 'durChapterTitle': '第3章', 'lastReadTime': 1.6e12}],
}, ensure_ascii=False)})


class S(BaseHTTPRequestHandler):
    def log_message(self, *a): print('REQ', self.path, flush=True)

    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        if u.path != '/source.json': time.sleep(0.3)
        raw = {'/backup.zip': BACKUP, '/插圖測試.epub': EPUB}.get(unquote(u.path))
        if u.path == '/source.json': r = SOURCE
        elif raw: r = None
        elif u.path == '/kinds':
            r = [{'title': '頻道', 'type': 'select', 'chars': ['小說', '漫畫'], 'default': '小說', 'action': 'java.refreshExplore()'},
                 {'title': '重整', 'type': 'button', 'action': 'java.refreshExplore()'}]
        elif u.path == '/kinds2': r = [{'title': t, 'url': H + '/list?k=%d&page={{page}}' % i} for i, t in enumerate(['推薦', '熱門', '完結', '新書'])]
        elif u.path == '/list':
            p = int(q.get('page', ['1'])[0])
            r = {'data': [{'id': p * 100 + i, 'name': '測試小說 %d' % (p * 100 + i), 'author': '測試作者', 'intro': '這是自動產生的簡介，用來看清單排版。' * 2} for i in range(12)]}
        elif u.path == '/toc': r = [{'t': '第%d章 測試章節' % i, 'i': i} for i in range(1, 60)]
        elif u.path == '/c':
            i = int(q['i'][0])
            r = {'c': ''.join('<p>第%d章的第%d段。這是一段自動產生的測試文字，用來確認分頁、標點「引號」與行距是否正常，換章時不應該出現空白頁。</p>' % (i, k) for k in range(1, 15))}
        else: r = {}
        b = raw or json.dumps(r, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(b)))
        self.end_headers()
        self.wfile.write(b)


ThreadingHTTPServer(('127.0.0.1', 8765), S).serve_forever()
