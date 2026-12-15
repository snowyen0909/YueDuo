// 影視書源（Y5影院）用到的規則：CSS 屬性選擇器不加引號、^= 前綴比對
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';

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

  test('索引寫法仍然正常', () {
    final ar = AnalyzeRule(detail);
    expect(ar.getString('tag.a[1]@text'), '2');
    expect(ar.getString('tag.a[-1]@text'), '其他');
    expect(ar.getStringList('tag.a[!0]@text'), ['2', '其他']);
    expect(ar.getStringList('tag.a[0:1]@text'), ['1', '2']);
  });
}
