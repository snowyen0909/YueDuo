"""CI 用的假書源網站（內容全是自動產生的測試文字），每個回應故意慢 0.3 秒。"""
import gzip, io, json, os, struct, time, zipfile, zlib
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


# 綜合發現：兩個正常、一個壞掉的書源
def dsource(name, kinds, path='/dl'):
    return {'bookSourceUrl': name, 'bookSourceName': name, 'bookSourceType': 0, 'enabled': True, 'enabledExplore': True,
            'exploreUrl': json.dumps([{'title': t, 'url': '' if not u else H + path + '?s=%s&k=%d&page={{page}}' % (name, i)} for i, (t, u) in enumerate(kinds)], ensure_ascii=False),
            'ruleExplore': {'bookList': '$.data', 'name': '$.name', 'author': '$.author', 'intro': '$.intro', 'kind': '$.kind', 'lastChapter': '$.last', 'bookUrl': H + '/b?id={{$.id}}'},
            'searchUrl': H + '/ds?s=' + name + '&q={{key}}', 'ruleSearch': {'bookList': '$.data', 'name': '$.name', 'author': '$.author', 'kind': '$.kind', 'coverUrl': '$.cover', 'bookUrl': H + '/b?id={{$.id}}'}, 'ruleBookInfo': {}, 'ruleToc': {}, 'ruleContent': {}}
DISCOVER = [dsource('甲源', [('編輯推薦', 1), ('人氣榜', 1), ('月票榜', 1), ('完本精選', 1), ('男頻', 0)] + [(t, 1) for t in '玄幻 仙俠 都市 歷史 科幻 遊戲 懸疑 軍事 體育 武俠 奇幻 靈異 輕小說'.split()] + [('女頻', 0), ('玄幻', 1), ('言情', 1)]),
            dsource('乙源', [('🔥热门榜', 1), ('完结小说', 1), ('玄幻小说', 1), ('都市', 1), ('穿越', 1)]),
            dsource('壞源', [('推薦', 1)])]
# 150 個書源，每 5 個有 1 個連得上但永遠不回
MANY = [dsource('源%03d' % i, [(t, 1) for t in ('編輯推薦 人氣榜 月票榜 完本精選 新書上架 玄幻 仙俠 都市 歷史 科幻 遊戲 懸疑 軍事 體育 武俠 奇幻 靈異 輕小說 穿越 重生 系統 末世 同人 言情 校園 職場 推理 競技 諜戰 田園 種田 宮鬥 宅鬥 快穿 無限流 諸天 洪荒 修真 民國 短篇').split()]) for i in range(150)]
for i in range(0, 150, 5): MANY[i]['exploreUrl'] = MANY[i]['exploreUrl'].replace('8765', '8766')
DISCOVER[2]['exploreUrl'] = "<js>throw new Error('網站沒有回應')</js>"


def png(w, h, f):
    raw = b''.join(b'\0' + b''.join(bytes(f(x, y)) for x in range(w)) for y in range(h))
    c = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
    return b'\x89PNG\r\n\x1a\n' + c(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) + c(b'IDAT', zlib.compress(raw)) + c(b'IEND', b'')


def zipped(files):
    b = io.BytesIO()
    with zipfile.ZipFile(b, 'w', zipfile.ZIP_DEFLATED) as z:
        for k, v in files.items(): z.writestr(k, v)
    return b.getvalue()


COVER = png(210, 290, lambda x, y: (60 + y // 3, 90, 150 - x // 3))
# 假的番茄書架：編號 → 書名
FQ = {'71%017d' % i: '測試小說 10%d' % i for i in range(1, 7)}
PIC = png(300, 200, lambda x, y: (x * 255 // 300, y * 255 // 200, 140))
SQUARE = __import__('base64').b64encode(png(512, 512, lambda x, y: (0, 0, 0) if (x // 64 * 3 + y // 64 * 5) % 4 < 2 else (255, 255, 255))).decode()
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
              BOOK('資料夾裡一', group='追更中'), BOOK('資料夾裡二', group='追更中'), BOOK('資料夾漫畫', type=2, group='追更中'), BOOK('漫畫書', type=2),
              {'name': '插圖測試', 'origin': 'local', 'bookUrl': 'local://舊編號/插圖測試.epub', 'durChapterIndex': 0, 'durChapterTitle': '第3章', 'lastReadTime': 1.6e12}],
}, ensure_ascii=False)})


# 漫畫：每頁不同底色，頁碼用左上角的方塊數表示；第 3 頁是長條圖
def page(ch, i):
    w, h = (400, 5000) if i == 3 else (400, 600)
    n = ch * 10 + i
    def f(x, y):
        if y < 60 and x // 20 < 2 * n and x // 20 % 2 == 0 and 20 < y < 45: return (255, 255, 255)
        return (60 + ch * 60 % 180, (i * 45) % 220, y * 255 // h)
    return png(w, h, f)


PAGES = {(c, i): page(c, i) for c in (0, 1, 2) for i in range(1, 6)}
MANGA = [{
    'bookSourceUrl': H + '/m', 'bookSourceName': '漫畫測試源', 'bookSourceType': 2, 'enabled': True, 'searchUrl': '/ml?k={{key}}',
    'ruleSearch': {'bookList': '$[*]', 'name': '$.name', 'bookUrl': '$.u'}, 'ruleBookInfo': {},
    'ruleToc': {'chapterList': '$[*]', 'chapterName': '$.t', 'chapterUrl': '$.u'}, 'ruleContent': {'content': 'class.p@html'},
}]
M = lambda t, n: {
    'bookSourceUrl': H + '/x%d' % t, 'bookSourceName': n, 'bookSourceType': t, 'enabled': True, 'searchUrl': '/xl?t=%d&k={{key}}' % t,
    'ruleSearch': {'bookList': '$[*]', 'name': '$.name', 'author': '$.author', 'intro': '$.intro', 'bookUrl': '$.u'}, 'ruleBookInfo': {},
    'ruleToc': {'chapterList': '$[*]', 'chapterName': '$.t', 'chapterUrl': '$.u'}, 'ruleContent': {'content': '$.url'}}
MEDIA = [M(1, '測試聽書'), M(4, '測試影片')]
# 搜尋：一個只認簡體、GBK、要隔 3 秒的站；一個什麼都回的站；一個要驗證的站
G = lambda n, u, extra='': {'bookSourceUrl': H + u, 'bookSourceName': n, 'bookSourceType': 0, 'enabled': True, 'searchUrl': H + u + extra,
    'ruleSearch': {'bookList': '.bk', 'name': 'h3@text', 'author': '.booknews@ownText##^\\s*作者[:：]\\s*##', 'intro': 'p@text', 'bookUrl': 'h3 a@href##([^,]+)$##$1,{"charset":"gbk"}'},
    'ruleBookInfo': {}, 'ruleToc': {}, 'ruleContent': {}}
SEARCH = [G('簡體冷卻站', '/gb', ',{"method":"POST","body":"keyboard={{key}}&show=title","charset":"gbk"}'), G('亂回站', '/junk', '?k={{key}}&p={{page}}'), G('要驗證站', '/cf', '?k={{key}}')]
BK = lambda l: '<div class="books">' + ''.join('<div class="bk"><h3><a href="/b/%d.html">%s</a></h3><div class="booknews">作者：%s<label class="date">x</label></div><p>%s</p></div>' % (i, n, a, t) for i, (n, a, t) in enumerate(l)) + '</div>'
GBTIME = [0]
HERE = os.path.dirname(os.path.abspath(__file__))
CLIP = {'/a.mp3': open(os.path.join(HERE, 'a.mp3'), 'rb').read(), '/v.mp4': open(os.path.join(HERE, 'v.mp4'), 'rb').read(), '/v2.mp4': open(os.path.join(HERE, 'v2.mp4'), 'rb').read()}
RSS = '<?xml version="1.0"?><rss><channel><title>測試訂閱</title>' + ''.join(
    '<item><title>第 %d 則測試文章的標題，看看兩行的時候怎麼排</title><link>%s/w/%d.html</link><pubDate>2026-12-%02d</pubDate><description><![CDATA[<img src="%s/p/1/1.png">自動產生的摘要文字。]]></description></item>' % (i, H, i, i, H)
    for i in range(1, 9)) + '</channel></rss>'
WEB = lambda i: ('<html><head><meta name="viewport" content="width=device-width"><title>第%d章 測試_網頁小說_某站</title></head><body><nav>首頁 排行</nav><h1>第%d章 測試</h1>'
                 '<div><a href="/w/%d.html">上一章</a><a href="/w/">目錄</a><a href="/w/%d.html">下一章</a></div><div id="content">%s</div></body></html>') % (i, i, i - 1, i + 1, P(i, 30))
FIX = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../../test/fixtures/aidoku/')
FILE = lambda n: open(FIX + n, 'rb').read()
BAO = {
    '/search': ''.join('<div class="comics-card"><a class="comics-card__poster" href="/comic/m%d"><amp-img src="%s/p/0/%d.png"></amp-img></a>'
                       '<a class="comics-card__info" href="/comic/m%d"><div class="comics-card__title"><h3>漫畫 %d 號</h3></div></a></div>' % (i, H, i, i, i) for i in range(1, 6)),
    '/comic': '<html><head><meta name="og:novel:book_name" content="測試漫畫"><meta name="og:novel:status" content="連載中"></head><body><div><div class="section-title">章節目錄</div>'
              '<div class="pure-g" id="chapter-items">' + ''.join('<div><a class="comics-chapters__item" href="/user/page_direct?comic_id=m1&section_slot=0&chapter_slot=%d"><span>第%d話</span></a></div>' % (i, i + 1) for i in range(3))
              + '</div></div></body></html>',
    '/user/page_direct': ''.join('<amp-img class="comic-contain__item" data-src="%s/p/0/%d.png"></amp-img>' % (H, i) for i in range(1, 6)),
}


class S(BaseHTTPRequestHandler):
    def log_message(self, *a): print('REQ', self.path, flush=True)

    def html(self, code, s, cs='utf-8', **h):
        b = s.encode(cs)
        self.send_response(code)
        for k, v in {'Content-Type': 'text/html; charset=' + cs, 'Content-Length': str(len(b)), **h}.items(): self.send_header(k.replace('_', '-'), v)
        self.end_headers()
        self.wfile.write(b)

    def do_POST(self):
        if self.path == '/api/bookshelf/multidetail':
            l = json.loads(self.rfile.read(int(self.headers['Content-Length'])))['books']
            return self.html(200, json.dumps({'code': 0, 'data': {'detail_list': [{'book_id': int(x['book_id']), 'book_name': FQ.get(x['book_id'], '番茄獨有的書 ' + x['book_id'][-2:]), 'thumb_url': H + '/cover.png', 'serial_count': '59',
                'item_show_title': '第%s章 測試章節' % (x['item_id'][-2:] if x['item_id'] != '0' else '1'), 'real_chapter_order': int(x['item_id'][-2:]), 'genre': '0'} for x in l]}}))
        if self.path == '/v1/chat/completions':
            m = json.loads(self.rfile.read(int(self.headers['Content-Length'])))['messages']
            s, u = m[0]['content'], m[-1]['content']
            if '幫讀者找書' in s: return self.html(200, json.dumps({'choices': [{'message': {'content': '```json\n' + json.dumps({'reply': '輕鬆的末世文，這幾本節奏都不錯。', 'books': [
                {'name': '《測試小說 110》', 'author': '測試作者', 'type': '小說', 'why': '主角樂觀，囤貨過日子'}, {'name': '測試小說 111', 'author': '', 'type': '小說', 'why': '基地經營，沒有虐點'}, {'name': '不存在的書', 'author': '某人', 'type': '小說', 'why': 'x'}], 'words': ['末世', '囤貨']}, ensure_ascii=False) + '\n```'}}]}))
            if '小說譯者' in s:
                l = json.loads(u)['lines']
                print('TR', len(l), flush=True)
                return self.html(200, json.dumps({'choices': [{'message': {'content': json.dumps({'lines': [{'id': x['id'], 'text': '這是第 %d 段的譯文，少女站在車站前，看著落下來的雪，想起了那年冬天的約定。' % (x['id'] + 1)} for x in l], 'names': {'美咲': '美咲同學'}}, ensure_ascii=False)}}]}))
            leak = '第20章' in u or '第21章' in u
            print('AI', len(m), len(u), 'LEAK' if leak else '', flush=True)
            t = '【一句話】\n主角剛到城裡。\n【劇情回顧】\n・離開村子，路上遇到商隊\n・在城門被攔下，靠信物過關\n【人物現況】\n・小明：住進客棧\n【還沒解開的事】\n・信物是誰給的' if '【一句話】' in s else '<think>想</think>他是商隊的護衛〔2〕，之前也幫過主角〔1〕。' if '〔編號〕' in s else '主角離開村子，遇到商隊。'
            return self.html(200, json.dumps({'choices': [{'message': {'content': ('洩漏後文 ' if leak else '') + t}}]}))
        k = parse_qs(self.rfile.read(int(self.headers['Content-Length'])).decode(), encoding='gbk')['keyboard'][0]
        print('GB', k, flush=True)
        wait, GBTIME[0] = time.time() - GBTIME[0] < 3, time.time()
        if wait: return self.html(200, '<p>系统限制的搜索时间间隔为 3 秒</p>', 'gbk')
        self.html(200, BK([('斗罗大陆同人(全本)', '甲', '简介')] if k == '斗罗' else []), 'gbk')

    def do_GET(self):
        if self.path == '/bookshelf': return self.html(200, '<h2>假的番茄書架頁</h2>')
        # 和官網同樣的類別名稱、同樣給電腦看的排版；5 秒後當作掃碼登入了
        if self.path == '/main/writer/login': return self.html(200, '<meta name=viewport content="width=device-width"><style>body{margin:0;min-width:1280px}.writer-login{height:100vh;background:#333}.writer-login__content{height:100%;position:relative}.writer-login__content__form{position:absolute;left:732px;top:40%;width:428px;height:428px;background:#fff}</style>'
            '<div class="writer-login"><div class="writer-login__background">背景</div><div class="writer-login__content"><div class="writer-login__content__form slogin-pc-login-form">'
            '<span class="slogin-pc-form-header__title__tab">验证码登录</span> <span class="slogin-pc-form-header__title__tab" onclick="document.getElementById(\'q\').innerHTML=\'<img width=148 src=data:image/png;base64,' + SQUARE + '>\';setTimeout(function(){document.cookie=\'sessionid=test;path=/\'},6000)">扫码登录</span><div id="q"></div></div></div></div>')
        if self.path.startswith('/reading/bookapi/bookshelf/info'): return self.html(200, json.dumps({'code': 0, 'data': {'book_shelf_info': [{'book_id': int(i), 'book_type': 0, 'group_name': '假資料夾' if i < '7100000000000000003' else ''} for i in list(FQ)[:4] + ['7100000000000000099']]}}))
        if self.path.startswith('/reading/bookapi/read_history'): return self.html(200, json.dumps({'code': 0, 'data': {'has_more': False, 'data_list': [{'book_id_str': i, 'read_timestamp_ms': 1790000000000 - n * 86400000, 'book_type': 0} for n, i in enumerate(FQ)]}}))
        if self.path == '/api/reader/book/progress': return self.html(200, json.dumps({'code': 0, 'data': [{'book_id': int(i), 'item_id': '71%02d' % (12 + n), 'index': 0, 'read_timestamp': 1790000000 - n * 86400} for n, i in enumerate(list(FQ)[:2])]}))
        if self.path.startswith('/imgs'): return self.html(200, '<meta name=viewport content="width=device-width"><a class="iusc" href="#" m=\'{"murl":"%s/cover.png"}\'><img src="%s/cover.png" width=160 height=220></a>' % (H, H))
        if self.path.startswith('/cover.png'):
            self.send_response(200)
            self.send_header('Content-Type', 'image/png')
            self.send_header('Content-Length', str(len(COVER)))
            self.end_headers()
            return self.wfile.write(COVER)
        if self.path.startswith('/junk'):
            return self.html(200, BK([('無敵贅婿 %d' % i, '乙', '熱門') for i in range(6)] + [('鬥羅大陸同人', '', '有封面')] + [('鬥羅之%s' % n, '戊%s' % n, t) for n, t in (('一', '小舞、比比東登場'), ('二', '比比東跟千仞雪'), ('三', '遇見比比東，再訪小舞'))] + [('穿越日記', '丙', '主角來到斗罗的世界'), ('鬥羅', '丁', '書名完全相同')] if 'p=1' in self.path else []))
        if self.path == '/ads.html': return self.html(200, '<body><p id="ok">正文</p><div id="box" class="bottom-ad">廣告</div><div id="mine" class="yd-test-ad">廣告二</div><script src="/ad/banner.js"></script></body>')
        if self.path == '/ad/banner.js': return self.html(200, 'window.adjs=1')
        if self.path == '/ads.txt': return self.html(200, '! Title: 測試規則\n##.yd-test-ad\n')
        if self.path == '/dl.txt':
            b = '第1章 起\n內容一\n\n第2章 承\n內容二\n'.encode('gb18030')
            self.send_response(200)
            self.send_header('Content-Type', 'application/octet-stream')
            self.send_header('Content-Disposition', 'attachment; filename="' + '下載測試.txt'.encode('gb18030').decode('latin1') + '"')
            self.send_header('Content-Length', str(len(b)))
            self.end_headers()
            return self.wfile.write(b)
        if self.path.startswith('/cf'): return self.html(403, '<title>Just a moment...</title>', cf_mitigated='challenge')
        u = urlparse(self.path)
        q = parse_qs(u.query)
        if u.path != '/source.json': time.sleep(0.3)
        raw = {'/backup.zip': BACKUP, '/插圖測試.epub': EPUB, '/bao.aix': FILE('zh.baozimanhua-v7.aix'), '/sudu.aix': FILE('zh.suduguu-v1.aix'),
               '/site.json': gzip.decompress(FILE('suduguu_site.json.gz'))}.get(unquote(u.path))
        clip = CLIP.get(u.path)
        if clip:
            a, z = 0, len(clip) - 1
            rg = self.headers.get('Range')
            if rg:
                x = rg.split('=')[1].split('-')
                a, z = int(x[0]), min(int(x[1]) if x[1] else z, z)
            self.send_response(206 if rg else 200)
            self.send_header('Content-Type', 'audio/mpeg' if u.path == '/a.mp3' else 'video/mp4')
            self.send_header('Accept-Ranges', 'bytes')
            if rg: self.send_header('Content-Range', 'bytes %d-%d/%d' % (a, z, len(clip)))
            self.send_header('Content-Length', str(z - a + 1))
            self.end_headers()
            self.wfile.write(clip[a:z + 1])
            return
        html = BAO.get('/comic' if u.path.startswith('/comic/') else u.path)
        if u.path.startswith('/p/'):
            _, _, c, i = u.path.split('/')
            raw = PAGES[(int(c), int(i.split('.')[0]))]
        elif u.path == '/player':
            html = '<html><body><p>player</p><script>setTimeout(function(){var a=new Audio();a.src="/a.mp3?sign=1";a.play();},1500);</script></body></html>'
            raw = html.encode()
        elif u.path == '/feed': raw = RSS.encode()
        elif u.path == '/chapter-ready':
            html = """<article></article><script>
              setTimeout(() => { document.querySelector('article').innerHTML = '<p>' + '雨聲從遠處傳來。'.repeat(20) + '</p>'; }, 400);
            </script>"""
            raw = html.encode()
        elif u.path.startswith('/w/'):
            n = u.path[3:].split('.')[0]
            html = WEB(int(n)) if n else '<h1>網頁小說</h1><ul>' + ''.join('<li><a href="/w/%d.html">第%d章 測試</a></li>' % (i, i) for i in range(1, 30)) + '</ul>'
            raw = html.encode()
        elif u.path.startswith('/wm/'):
            n = u.path[4:].split('.')[0]
            html = ('<title>第%s話 測試漫畫_某站</title><img src="/logo.png"><a href="/wm/">目錄</a><div id="c">' % n + ''.join('<div><img src="/loading.gif" data-src="/p/%d/%d.png"></div>' % (int(n) % 3, i) for i in range(1, 6)) + '</div><a href="/wm/%d.html">下一話</a>' % (int(n) + 1)) if n else '<h1>測試漫畫</h1><ul>' + ''.join('<li><a href="/wm/%d.html">第%d話</a></li>' % (i, i) for i in range(1, 9)) + '</ul>'
            raw = html.encode()
        elif u.path == '/vid':
            html = '<meta name="viewport" content="width=device-width"><title>測試影片頁</title><h2>網頁影片</h2><video src="/v.mp4" width="320" height="180" muted autoplay playsinline controls></video>'
            raw = html.encode()
        elif u.path.startswith('/jp/'):
            n = u.path[4:].split('.')[0]
            html = ('<title>第%s章 雪の駅_某站</title><h1>第%s章 雪の駅</h1><a href="/jp/">目錄</a><div id="content">' % (n, n) + ''.join('<p>美咲は駅の前に立って、静かに降りてくる雪を見上げながら、あの冬の約束を思い出していた。%d</p>' % i for i in range(1, 31)) + '</div><a href="/jp/%d.html">下一章</a>' % (int(n) + 1)) if n else '<h1>雪の駅</h1><ul>' + ''.join('<li><a href="/jp/%d.html">第%d章 雪の駅</a></li>' % (i, i) for i in range(1, 9)) + '</ul>'
            raw = html.encode()
        elif html: raw = html.encode()
        elif u.path == '/mc':
            raw = ('<div class="p">' + ''.join('<img data-src="/p/%s/%d.png">' % (q['c'][0], i) for i in range(1, 6)) + '</div>').encode()
        if u.path == '/source.json': r = SOURCE
        elif raw: r = None
        elif u.path == '/kinds':
            r = [{'title': '頻道', 'type': 'select', 'chars': ['小說', '漫畫'], 'default': '小說', 'action': 'java.refreshExplore()'},
                 {'title': '重整', 'type': 'button', 'action': 'java.refreshExplore()'}]
        elif u.path == '/kinds2': r = [{'title': t, 'url': H + '/list?k=%d&page={{page}}' % i} for i, t in enumerate(['推薦', '熱門', '完結', '新書'])]
        elif u.path == '/list':
            p = int(q.get('page', ['1'])[0])
            r = {'data': [{'id': p * 100 + i, 'name': '測試小說 %d' % (p * 100 + i), 'author': '測試作者', 'intro': '這是自動產生的簡介，用來看清單排版。' * 2} for i in range(12)]}
        elif u.path == '/discover.json': r = DISCOVER
        elif u.path == '/many.json': r = MANY
        elif u.path == '/ds': r = {'data': [{'id': 'q' + q['s'][0], 'name': '沒標籤的書' if q['q'][0] != '孤單作者' else '孤單的另一本', 'author': '孤單作者', 'kind': '靈異,連載', 'cover': H + '/cover.png?' + q['s'][0]}]}
        elif u.path == '/dl':
            p, n, k = int(q.get('page', ['1'])[0]), q['s'][0], int(q['k'][0])
            words = '長夜 星河 山海 風雪 舊城 白鹿 青燈 孤島 雲中 渡口 殘陽 春水'.split()
            r = {'data': [{'id': '%s%d-%d-%d' % (n, k, p, i), 'name': '共同的書' if i == 2 else '%s%s%d' % (words[(i + k) % 12], '紀事' if n == '甲源' else '錄', k * 100 + p * 20 + i), 'author': '測試作者%d' % (i % 4) if i != 2 else '同一人',
                           'last': '第%d章 測試' % ((i * 97 + k * 31) % 900 + 1), 'kind': ['玄幻,連載', '都市,完結'][i % 2], 'intro': '這是自動產生的簡介，用來看清單排版。' * 2} for i in range(12)] if p < 4 else []}
        elif u.path == '/manga.json': r = MANGA
        elif u.path == '/search.json': r = SEARCH
        elif u.path == '/media.json': r = MEDIA
        elif u.path == '/short.json': r = json.loads(json.dumps(MEDIA[1:], ensure_ascii=False).replace('測試影片', '測試短劇').replace('t=4', 't=5'))
        elif u.path == '/xl': r = [{'name': '測試有聲書' if q['t'][0] == '1' else '測試影片', 'author': '某主播', 'intro': '自動產生的簡介。', 'u': '/xt?t=' + q['t'][0]}]
        elif u.path == '/xt': r = [{'t': '第%d集' % (i + 1), 'u': '/xc?t=%s&i=%d' % (q['t'][0], i)} for i in range(12)]
        elif u.path == '/xc': r = {'url': H + {'1': '/a.mp3', '5': '/v2.mp4'}.get(q['t'][0], '/v.mp4')}
        elif u.path == '/ml': r = [{'name': '測試漫畫', 'u': '/mt'}]
        elif u.path == '/mt': r = [{'t': '第%d話' % (i + 1), 'u': '/mc?c=%d' % i} for i in range(3)]
        elif u.path == '/api/bzmhq/amp_comic_list': r = {'items': [{'comic_id': 'a%d' % i, 'topic_img': 'a.jpg', 'name': '熱門漫畫 %d' % i} for i in range(12)], 'next': 'more'}
        elif u.path == '/toc': r = [{'t': '第%d章 測試章節' % i, 'i': i} for i in range(1, 60)]
        elif u.path == '/c':
            i = int(q['i'][0])
            r = {'c': ''.join('<p>第%d章的第%d段。這是一段自動產生的測試文字，用來確認分頁、標點「引號」與行距是否正常，換章時不應該出現空白頁。</p>' % (i, k) for k in range(1, 15)) if i != 40 else ''.join('<p>第%d段有段評，看氣泡跟在句尾的樣子。<comment count="%s" ident="%s/w/1.html"/></p>' % (k, [3, 28, 456, 1200][k % 4], H) for k in range(1, 15))}
        else: r = {}
        b = raw or json.dumps(r, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8' if html or u.path == '/mc' else 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(b)))
        self.end_headers()
        self.wfile.write(b)


DEAD = __import__('socket').create_server(('127.0.0.1', 8766), backlog=512)
ThreadingHTTPServer(('127.0.0.1', 8765), S).serve_forever()
