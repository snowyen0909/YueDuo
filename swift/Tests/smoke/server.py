"""CI 用的假書源網站（內容全是自動產生的測試文字），每個回應故意慢 0.3 秒。"""
import base64, json, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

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


class S(BaseHTTPRequestHandler):
    def log_message(self, *a): print('REQ', self.path, flush=True)

    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        if u.path != '/source.json': time.sleep(0.3)
        if u.path == '/source.json': r = SOURCE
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
        b = json.dumps(r, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(b)))
        self.end_headers()
        self.wfile.write(b)


ThreadingHTTPServer(('127.0.0.1', 8765), S).serve_forever()
