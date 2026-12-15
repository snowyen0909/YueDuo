// 重跑腳本時，帶時間戳／亂數的 ajax 網址要一樣，才能用到前一次抓好的結果
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legado_flutter/engine/analyze_url.dart';
import 'package:legado_flutter/engine/js_engine.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Date.now()／Math.random()／randomUUID 的 ajax 只抓一次就完成', () async {
    var hits = 0;
    AnalyzeUrl.client = MockClient((r) async {
      hits++;
      return http.Response('ok:${r.url.queryParameters['t']}', 200);
    });
    final v = await JsEngine.run(() => JsEngine.instance.eval(r'''
      var a = java.ajax('https://x.com/a?t=' + Date.now() + '&r=' + Math.random() + '&u=' + java.randomUUID());
      var b = java.ajax('https://x.com/b?t=' + new Date().getTime());
      a.indexOf('ok:') === 0 && b.indexOf('ok:') === 0 ? 'done' : 'bad';
    '''));
    expect(v, 'done');
    expect(hits, 2);
  });

  test('Date 其他用法不受影響', () async {
    final v = await JsEngine.run(() => JsEngine.instance.eval(r'''
      var d = new Date(2024, 0, 31, 12, 0, 0);
      [d.getFullYear(), d.getMonth(), d.getDate(), new Date(0).getTime(), (new Date()) instanceof Date,
       typeof Date(), Date.UTC(2020, 0, 1), Math.random() < 1].join(',');
    '''));
    expect(v, '2024,0,31,0,true,string,1577836800000,true');
  });

  test('Rhino 寫法：箭頭函式的解構參數沒加括號', () async {
    expect(rhinoSyntax('a.map([t,s]=>{})'), 'a.map(([t,s])=>{})');
    expect(rhinoSyntax('x.map(({a, b}) => a)'), 'x.map(({a, b}) => a)');
    expect(rhinoSyntax('arr[i] => 1'), 'arr[i] => 1');
    final v = await JsEngine.run(() => JsEngine.instance.eval(r'''
      sort=[];
      [["连载","lastupdate"],["完结","over"]].map([title,status]=>{
        [["玄幻","xh"]].map(([t,u],i)=>sort.push(title+t+'/'+u+'/'+status));
      });
      JSON.stringify(sort);
    '''));
    expect(v, '["连载玄幻/xh/lastupdate","完结玄幻/xh/over"]');
  });
}
