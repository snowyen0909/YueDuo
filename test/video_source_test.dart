// 影視書源（Y5影院）用到的規則：CSS 屬性選擇器不加引號、^= 前綴比對
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';
import 'package:legado_flutter/engine/analyze_url.dart';

const detail = '''
<html><head>
<meta property="og:title" content="武动乾坤 第七季_动漫_Y5影院">
<meta property="og:description" content="武动乾坤 第七季，由张三导演，……">
<meta property="og:image" content="https://img.x.com/c.jpg">
</head><body>
<div class="eps">
  <a style="order: 1" href="/vod/play/123/1/1001"> 1 </a>
  <a style="order: 2" href="/vod/play/123/1/1002"> 2 </a>
  <a href="/other">其他</a>
</div>
</body></html>''';

void main() {
  test('meta[property=og:title] 是屬性選擇器，不是索引', () {
    final ar = AnalyzeRule(detail, baseUrl: 'https://m.jysct15.com/detail/123');
    expect(ar.getString('meta[property=og:title]@content##_.*##'), '武动乾坤 第七季');
    expect(ar.getString(r'meta[property=og:title]@content##^[^_]*_([^_]*).*$##$1'), '动漫');
    expect(ar.getString('meta[property=og:image]@content'), 'https://img.x.com/c.jpg');
  });

  test('a[style^="order:"] 只選到劇集', () {
    final ar = AnalyzeRule(detail, baseUrl: 'https://m.jysct15.com/detail/123');
    final eps = ar.getElements('a[style^="order:"]');
    expect(eps, hasLength(2));
    expect(ar.child(eps.first).getString(r'@text##^\s*(\d+)\s*$##第$1集'), '第1集');
  });

  test('{{ }} 裡面的 ## 屬於內嵌規則，不是整條規則的取代', () {
    final ar = AnalyzeRule(tingDetail, baseUrl: 'https://m.ting13.cc/book/1.html');
    expect(ar.getString('{{@@.book-rand-a a.0@text}}\n{{@@.book-rand-a.4@text##\\s.*}}'), '都市言情\n连载');
    expect(ar.getString('A{{@@.book-rand-a.4@text##连载|完结}}B##A##【'), '【共100集B');
  });

  test('href="javascript:;" 不當成網址（目錄網址改用詳情頁）', () {
    final ar = AnalyzeRule(tingDetail, baseUrl: 'https://m.ting13.cc/book/1.html');
    expect(ar.getString('text.全部章节@href', isUrl: true), '');
  });

  test('網址選項可以是 JS 物件寫法（中文引號、沒引號的鍵）', () {
    final a = AnalyzeUrl('https://m.ting13.cc/play/1.html,{webView:“true”}');
    expect(a.url, 'https://m.ting13.cc/play/1.html');
    expect(a.webView, isTrue);
    final b = AnalyzeUrl("https://x.com/a,{'method':'POST',body:'a=1',headers:{'Referer':'https://x.com'}}");
    expect(b.method, 'POST');
    expect(b.headers['Referer'], 'https://x.com');
    expect(AnalyzeUrl('https://x.com/a,{"webView":false}').webView, isFalse);
    expect(AnalyzeUrl('https://x.com/a,{"webView":""}').webView, isFalse);
  });

  test('索引寫法仍然正常', () {
    final ar = AnalyzeRule(detail);
    expect(ar.getString('tag.a[1]@text'), '2');
    expect(ar.getString('tag.a[-1]@text'), '其他');
    expect(ar.getStringList('tag.a[!0]@text'), ['2', '其他']);
    expect(ar.getStringList('tag.a[0:1]@text'), ['1', '2']);
  });
}

const tingDetail = '''
<html><body>
<h1>亏成首富从游戏开始</h1>
<div class="book-rand-a">分类：<a>都市言情</a></div>
<div class="book-rand-a">作者：绝不咸鱼</div>
<div class="book-rand-a">演播：某某</div>
<div class="book-rand-a">时间：2024-01-01</div>
<div class="book-rand-a">连载 共100集</div>
<a href="javascript:;">全部章节</a>
<ul class="play-list"><li><a href="/play/1.html">第1集</a></li></ul>
</body></html>''';

