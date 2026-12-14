// 加解密向量由 OpenSSL 產生，確保與 Java/hutool 結果一致。
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_flutter/engine/analyze_rule.dart';
import 'package:legado_flutter/engine/crypto_util.dart';
import 'package:shared_preferences/shared_preferences.dart';

const key = '1234567890abcdef';
const iv = 'abcdef1234567890';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('加解密（Dart）', () {
    List<int> b(String s) => s.codeUnits;

    test('AES CBC / ECB', () {
      final cbc = SymmetricCrypto('AES/CBC/PKCS5Padding', b(key), b(iv));
      expect(cbc.encryptBase64('你好，世界 Legado'), 'a3kp7SaOCJEM+lRfXFbBccNrwvDtswSfrdMcIkBnK48=');
      expect(cbc.decryptStr('a3kp7SaOCJEM+lRfXFbBccNrwvDtswSfrdMcIkBnK48='), '你好，世界 Legado');
      final ecb = SymmetricCrypto('AES/ECB/PKCS5Padding', b(key));
      expect(ecb.encryptBase64('hello'), 'OuG/HtvQGRTDeeep6ZO/WQ==');
      // hex 輸入自動判斷
      expect(ecb.decryptStr(ecb.encryptHex('hello')), 'hello');
    });

    test('AES CFB / CTR（不需補位）', () {
      final cfb = SymmetricCrypto('AES/CFB/NoPadding', b(key), b(iv));
      expect(cfb.encryptHex('stream mode text!'), 'f03135855995a7f24a5767019172767679');
      expect(cfb.decryptStr('f03135855995a7f24a5767019172767679'), 'stream mode text!');
      final ctr = SymmetricCrypto('AES/CTR/NoPadding', b(key), b(iv));
      expect(ctr.encryptHex('counter mode!'), 'e02a328e4c9df5bf485c6644c4');
    });

    test('DES / 3DES', () {
      expect(SymmetricCrypto('DES/CBC/PKCS5Padding', b('12345678'), b('87654321')).encryptBase64('des text'),
          'l8WwCaY6TWW1f8oq980I6Q==');
      expect(SymmetricCrypto('DESede/ECB/PKCS5Padding', b('123456789012345678901234')).decryptStr('T8ibcxRhJsv0W+ty3CA2mQ=='),
          '三重DES');
    });
  });

  group('加解密（JS，Legado 函式名稱）', () {
    final ar = AnalyzeRule('');
    test('java.aes* / createSymmetricCrypto / 3DES / HMAC', () {
      expect(ar.getString('@js:java.aesBase64DecodeToString("a3kp7SaOCJEM+lRfXFbBccNrwvDtswSfrdMcIkBnK48=",'
          '"$key","AES/CBC/PKCS5Padding","$iv")'), '你好，世界 Legado');
      expect(ar.getString('@js:java.aesEncodeToBase64String("hello","$key","AES/ECB/PKCS5Padding","")'),
          'OuG/HtvQGRTDeeep6ZO/WQ==');
      expect(ar.getString('@js:java.createSymmetricCrypto("AES/CBC/PKCS5Padding","$key","$iv")'
          '.decryptStr("a3kp7SaOCJEM+lRfXFbBccNrwvDtswSfrdMcIkBnK48=")'), '你好，世界 Legado');
      expect(ar.getString('@js:var c=java.createSymmetricCrypto("AES/CBC/PKCS5Padding",java.strToBytes("$key"),"$iv");'
          'c.decryptStr(c.encryptHex("位元組金鑰"))'), '位元組金鑰');
      expect(ar.getString('@js:java.tripleDESDecodeStr("T8ibcxRhJsv0W+ty3CA2mQ==","123456789012345678901234","ECB","PKCS5Padding","")'),
          '三重DES');
      expect(ar.getString('@js:java.HMacHex("data","HmacSHA256","key")'),
          '5031fe3d989c6d1537a013fa6e739da23463fdaec3b70137d828e36ace221bd0');
    });
  });

  group('XPath', () {
    const html = '<div class="l"><p><a href="/1">一</a></p><p><a href="/2">二</a></p></div>';
    final ar = AnalyzeRule(html, baseUrl: 'https://a.com/');
    test('元素與屬性', () {
      expect(ar.getElements('//div[@class="l"]/p').length, 2);
      expect(ar.getElements('@XPath://a').length, 2);
      expect(ar.getString('//a/@href', isUrl: true), 'https://a.com/1');
      expect(ar.getStringList('//a/text()'), ['一', '二']);
      final p = ar.getElements('//p');
      expect(ar.child(p[1]).getString('//a/text()'), '二');
    });
  });

  group('Rhino / Java 相容層', () {
    const html = '<ul><li class="x"><a href="/a">甲</a></li><li><a href="/b">乙</a></li></ul>';
    final ar = AnalyzeRule(html, baseUrl: 'https://s.com/');
    test('org.jsoup.Jsoup', () {
      expect(ar.getString('@js:var d=org.jsoup.Jsoup.parse(result); d.select("li").size()'), '2');
      expect(ar.getString('@js:org.jsoup.Jsoup.parse(result).select("li a").get(1).text()'), '乙');
      expect(ar.getString('@js:Packages.org.jsoup.Jsoup.parse(result).select("a").first().attr("href")'), '/a');
      expect(ar.getString('@js:org.jsoup.Jsoup.parse(result).select("li").eachText().join(",")'), '甲,乙');
      expect(ar.getString('@js:org.jsoup.Jsoup.parse(result).select("li.x").hasClass("x")'), 'true');
      expect(ar.getString('@js:var r=[];org.jsoup.Jsoup.parse(result).select("a").forEach(function(e){r.push(e.attr("href"))});r.join()'),
          '/a,/b');
    });
    test('java.getElements 回傳可 select 的物件', () {
      expect(ar.getString('@js:java.getElements("tag.li").get(0).select("a").text()'), '甲');
    });
    test('java.lang / java.net / java.util / android', () {
      expect(ar.getString('@js:new java.lang.String(java.strToBytes("中"),"utf-8")'), '中');
      expect(ar.getString('@js:java.lang.Integer.parseInt("42")+1'), '43');
      expect(ar.getString('@js:var sb=new java.lang.StringBuilder("a");sb.append("b").append(1);sb.toString()'), 'ab1');
      expect(ar.getString('@js:java.net.URLEncoder.encode("中 文","UTF-8")'), '%E4%B8%AD%20%E6%96%87');
      expect(ar.getString('@js:java.net.URLDecoder.decode("%D6%D0","gbk")'), '中');
      expect(ar.getString('@js:var m=new java.util.HashMap();m.put("k",1);m.get("k")'), '1');
      expect(ar.getString('@js:java.lang.String(java.util.Base64.getDecoder().decode("5L2g5aW9"))'), '你好');
      expect(ar.getString('@js:android.util.Base64.encodeToString(java.strToBytes("你好"),2)'), '5L2g5aW9');
      expect(ar.getString('@js:var j=JavaImporter(java.net);with(j){URLEncoder.encode("a b")}'), 'a%20b');
      expect(ar.getString('@js:importPackage(Packages.java.lang); "ok"'), 'ok');
    });
    test('Java 字串方法', () {
      expect(ar.getString('@js:"abc".contains("b") && "abc".equals("abc")'), 'true');
      expect(ar.getString(r'@js:"a1b22c".replaceAll("\\d+","#")'), 'a#b#c');
      expect(ar.getString(r'@js:"2024".matches("\\d{4}")'), 'true');
    });
  });
}
