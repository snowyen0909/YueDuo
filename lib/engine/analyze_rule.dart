import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:json_path/json_path.dart';
import 'package:xpath_selector/xpath_selector.dart';
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import '../aidoku/selector.dart';
import '../models/book.dart';
import '../models/book_source.dart';
import '../services/para_comments.dart';
import 'analyze_url.dart' show AnalyzeUrl;
import 'js_engine.dart';

/// Legado 書源規則解析器（對應 Android 版 io.legado.app.model.analyzeRule.AnalyzeRule）。
///
/// 目前支援：
///  - 預設（JSOUP Default）語法：`class.xxx.0@tag.a@href`、`id.x`、`tag.x`、`text.x`、`children`、
///    索引 `.0` `.-1` `!0` `.0:2` `[0,2]` `[1:5]` `[!0]`
///  - `@css:` CSS 選擇器
///  - `@json:` / `$.` / `$[` JSONPath，以及字串中的 `{$.id}`
///  - `&&`（合併）、`||`（擇一）、`%%`（交錯）
///  - `##正則##替換`、`##正則##替換###`（只取第一個）
///  - `{{規則}}` / `{{JS}}` 內嵌
///  - `@js:`、`<js></js>`，以及串接 `規則<js>…</js>`、`規則@js:…`
///  - 清單規則前綴 `-`（反轉順序）
///
///  - XPath、冒號開頭的正則清單與 $1 擷取、@put / @get 暫存值
class AnalyzeRule {
  String baseUrl;
  dynamic _root;
  String? _rawText; // 原始文字，JS 的 result 用這個（與 Legado 相同）
  bool _isJson = false;

  // JS 執行時可取用的上下文
  BookSource? source;
  Book? book;
  BookChapter? chapter;
  // 子項目繼承清單的變數，但同一搜尋結果中的各本書互不污染。
  final variables = <String, String>{};
  String? nextChapterUrl;
  String? key;
  int? page;

  AnalyzeRule(dynamic content, {this.baseUrl = '', this.source, this.book, this.chapter, this.key, this.page}) {
    if (book != null && book!.origin == source?.url) variables.addAll(book!.ruleVariables);
    if (chapter != null) variables.addAll(chapter!.ruleVariables);
    setContent(content);
  }

  /// 以目前的上下文（書源、書、章節…）建立子解析器。
  AnalyzeRule child(dynamic content, {String? baseUrl}) =>
      AnalyzeRule(content, baseUrl: baseUrl ?? this.baseUrl)..copyContextFrom(this);

  void copyContextFrom(AnalyzeRule? o) {
    if (o == null) return;
    variables.addAll(o.variables);
    source ??= o.source;
    book ??= o.book;
    chapter ??= o.chapter;
    key ??= o.key;
    page ??= o.page;
    nextChapterUrl ??= o.nextChapterUrl;
  }

  dynamic get content => _root;

  void setContent(dynamic content) {
    _rawText = content is String ? content : null;
    if (content is String) {
      final t = content.trimLeft();
      if (t.startsWith('{') || t.startsWith('[')) {
        try {
          _root = jsonDecode(content);
          _isJson = true;
          return;
        } catch (_) {}
      }
      _root = html_parser.parse(content);
      _isJson = false;
    } else if (content is Node) {
      _root = content;
      _isJson = false;
    } else {
      _root = content;
      _isJson = true;
    }
  }

  // ───────────────────────── 對外 API ─────────────────────────

  static final _put = RegExp(r"""@put:\s*(\{(?:[^{}"']|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')*\})""", caseSensitive: false);
  static final _get = RegExp(r'@get:\{([^{}]+)\}', caseSensitive: false);
  static final _group = RegExp(r'\$(\d{1,2})');

  String _storeVariables(String rule) {
    if (!_put.hasMatch(rule)) return rule;
    return rule.replaceAllMapped(_put, (match) {
      dynamic map;
      try {
        map = AnalyzeUrl.lenientJson(match[1]!);
      } on FormatException {
        return '';
      }
      if (map is Map) {
        for (final entry in map.entries) {
          if (entry.value is String) variables[entry.key.toString()] = getString(entry.value);
        }
      }
      return '';
    }).trim();
  }

  // Legado 的 :正則1&&正則2 先縮小範圍，再將每一列的群組交給欄位規則。
  List<dynamic> _regexRows(String rule) {
    var input = _rawText ?? (_root is Element ? (_root as Element).outerHtml : _root.toString());
    final parts = rule.split('&&');
    for (var i = 0; i < parts.length; i++) {
      final pattern = _compilePattern(parts[i]);
      if (pattern == null || parts[i].isEmpty) return [];
      final matches = pattern.allMatches(input);
      if (i == parts.length - 1) {
        return [
          for (final m in matches)
            [for (var j = 0; j <= m.groupCount; j++) m[j] ?? '']
        ];
      }
      input = matches.map((m) => m[0]!).join();
      if (input.isEmpty) break;
    }
    return [];
  }

  /// 取得元素清單（書籍清單、章節清單）。
  List<dynamic> getElements(String rule) {
    rule = rule.trim();
    if (rule.isEmpty) return [];
    var reverse = false;
    if (rule.startsWith('-')) {
      reverse = true;
      rule = rule.substring(1);
    } else if (rule.startsWith('+')) {
      rule = rule.substring(1);
    }
    final pieces = splitJs(rule);
    if (pieces != null) {
      final out = _asElements(_runPipeline(pieces, elements: true));
      return reverse ? out.reversed.toList() : out;
    }
    rule = _storeVariables(rule);
    if (rule.isEmpty) return [];
    if (rule.startsWith(':')) {
      final rows = _regexRows(rule.substring(1));
      return reverse ? rows.reversed.toList() : rows;
    }
    final split = _splitTop(rule);
    final results = <List<dynamic>>[];
    for (final part in split.parts) {
      final r = _elementsSingle(part.trim());
      if (r.isNotEmpty) {
        results.add(r);
        if (split.op == '||') break;
      }
    }
    var out = _combine(results, split.op);
    if (reverse) out = out.reversed.toList();
    return out;
  }

  /// 取得單一字串（多筆結果以換行合併）。
  String getString(String rule, {bool isUrl = false}) {
    if (rule.trim().isEmpty) return '';
    if (isUrl) {
      final list = getStringList(rule, isUrl: true);
      return list.isEmpty ? '' : list.first;
    }
    return getStringList(rule).join('\n').trim();
  }

  List<String> getStringList(String rule, {bool isUrl = false}) {
    rule = rule.trim();
    if (rule.isEmpty) return [];
    final pieces = splitJs(rule);
    if (pieces != null) {
      var values = _asStrings(_runPipeline(pieces, elements: false));
      if (isUrl) values = _absolutize(values);
      return values;
    }
    final regex = _RegexPart.split(_storeVariables(rule));
    rule = regex.rule;

    List<String> values;
    if (rule.isEmpty) {
      values = regex.regex == null ? [] : _asStrings(_rawText ?? _root);
    } else if (_get.hasMatch(rule) || (_root is List && _group.hasMatch(rule))) {
      final template = _hasTemplate(rule) ? _applyTemplate(rule) : rule;
      final row = _root;
      values = [template.replaceAllMapped(RegExp(r'@get:\{([^{}]+)\}|\$(\d{1,2})', caseSensitive: false), (m) {
        if (m[1] != null) return variables[m[1]!.trim()] ?? '';
        if (row is! List) return m[0]!;
        final i = int.parse(m[2]!);
        return i < row.length ? row[i]?.toString() ?? '' : '';
      })];
    } else if (_hasTemplate(rule)) {
      values = [_applyTemplate(rule)];
    } else if (_isJson && rule.contains(r'{$') && !rule.startsWith(r'$')) {
      values = [_applyJsonBraces(rule)];
    } else {
      final split = _splitTop(rule);
      final results = <List<String>>[];
      for (final part in split.parts) {
        final r = _stringsSingle(part.trim()).where((s) => s.isNotEmpty).toList();
        if (r.isNotEmpty) {
          results.add(r);
          if (split.op == '||') break;
        }
      }
      values = _combine(results, split.op).cast<String>();
    }

    values = values.map(regex.apply).toList();
    if (isUrl) values = _absolutize(values);
    return values;
  }

  // 與 jsoup 的 abs:href 一樣，javascript: 這類連結不算網址（例如 <a href="javascript:;">全部章节</a>）
  List<String> _absolutize(List<String> values) => values
      .expand((v) => v.split('\n'))
      .map((v) => v.trim())
      .where((v) => v.isNotEmpty && !RegExp(r'^(javascript|about|mailto|tel):', caseSensitive: false).hasMatch(v) && v != '#')
      .map((v) => absoluteUrl(baseUrl, v))
      .toList();

  // ───────────────────────── JS 串接 ─────────────────────────

  static final _jsRe = RegExp(r'<js>([\s\S]*?)</js>|@js:([\s\S]*)$', caseSensitive: false);

  /// 把規則切成「一般規則 / JS」片段；沒有 JS 時回傳 null。
  static List<JsPiece>? splitJs(String rule) {
    if (!_jsRe.hasMatch(rule)) return null;
    final out = <JsPiece>[];
    var last = 0;
    for (final m in _jsRe.allMatches(rule)) {
      final text = rule.substring(last, m.start).trim();
      if (text.isNotEmpty) out.add(JsPiece(text, false));
      out.add(JsPiece(m.group(1) ?? m.group(2) ?? '', true));
      last = m.end;
    }
    final tail = rule.substring(last).trim();
    if (tail.isNotEmpty) out.add(JsPiece(tail, false));
    return out;
  }

  dynamic evalJs(String code, dynamic result) =>
      JsEngine.instance.eval(code, result: result, baseUrl: baseUrl, ctx: this, nextChapterUrl: nextChapterUrl);

  dynamic _runPipeline(List<JsPiece> pieces, {required bool elements}) {
    final start = _rawText ?? _root;
    dynamic cur = start;
    for (var i = 0; i < pieces.length; i++) {
      final p = pieces[i];
      final last = i == pieces.length - 1;
      if (p.isJs) {
        cur = evalJs(p.text, cur);
      } else {
        final r = identical(cur, start) ? this : child(cur);
        if (last && elements) {
          cur = r.getElements(p.text);
        } else {
          final l = r.getStringList(p.text);
          cur = l.isEmpty ? '' : (l.length == 1 ? l.first : l);
        }
      }
    }
    return cur;
  }

  static List<String> _asStrings(dynamic v) {
    if (v == null) return [];
    if (v is List) return v.expand(_asStrings).toList();
    if (v is Map) return [jsonEncode(v)];
    if (v is Element) return [v.outerHtml];
    if (v is Node) return [v.text ?? ''];
    final s = '$v';
    return s.isEmpty ? [] : [s];
  }

  static List<dynamic> _asElements(dynamic v) {
    if (v == null) return [];
    if (v is List) return v;
    if (v is Map) return [v];
    if (v is String) {
      final t = v.trim();
      if (t.isEmpty) return [];
      if (t.startsWith('[')) {
        try {
          return jsonDecode(t) as List;
        } catch (_) {}
      }
      return [v];
    }
    return [v];
  }

  // ───────────────────────── 規則分派 ─────────────────────────

  List<dynamic> _elementsSingle(String rule) {
    final mode = _modeOf(rule);
    switch (mode) {
      case _Mode.css:
        return _cssSelect(_root, rule.substring(5).trim());
      case _Mode.json:
        return _jsonRead(_root, rule);
      case _Mode.xpath:
        return _xpath(rule).nodes.map((n) => n.node).toList();
      case _Mode.js:
        return [];
      case _Mode.def:
        if (_root is! Node) return [];
        var elems = <Node>[_root as Node];
        for (final seg in _splitOutside(rule, '@')) {
          if (seg.trim().isEmpty) continue;
          elems = elems.expand((e) => _selectSegment(e, seg.trim())).toList();
        }
        return elems;
    }
  }

  List<String> _stringsSingle(String rule) {
    final mode = _modeOf(rule);
    switch (mode) {
      case _Mode.js:
        final code = rule.startsWith('@js:')
            ? rule.substring(4)
            : rule.replaceAll(RegExp(r'</?js>'), '');
        return _asStrings(evalJs(code, _rawText ?? _root));
      case _Mode.xpath:
        final r = _xpath(rule);
        final attrs = r.attrs.whereType<String>().toList();
        if (attrs.isNotEmpty) return attrs.map((s) => s.trim()).toList();
        return r.nodes.map((n) => (n.text ?? '').trim()).toList();
      case _Mode.json:
        return _jsonRead(_root, rule).expand(_jsonToStrings).toList();
      case _Mode.css:
        final body = rule.substring(5).trim();
        final fields = _splitOutside(body, '@');
        final at = fields.length == 1 ? -1 : body.length - fields.last.length - 1;
        final sel = at > 0 ? body.substring(0, at) : body;
        final attr = at > 0 ? body.substring(at + 1) : 'text';
        return _cssSelect(_root, sel).map((n) => _getAttr(n, attr)).toList();
      case _Mode.def:
        if (_root is! Node) {
          return _root == null ? [] : _jsonToStrings(_root).toList();
        }
        final segs = _splitOutside(rule, '@');
        final attr = segs.removeLast().trim();
        var elems = <Node>[_root as Node];
        for (final seg in segs) {
          if (seg.trim().isEmpty) continue;
          elems = elems.expand((e) => _selectSegment(e, seg.trim())).toList();
        }
        return elems.map((n) => _getAttr(n, attr)).toList();
    }
  }

  _Mode _modeOf(String rule) {
    final lower = rule.toLowerCase();
    if (lower.startsWith('@css:')) return _Mode.css;
    if (lower.startsWith('@json:') || rule.startsWith(r'$.') || rule.startsWith(r'$[')) {
      return _Mode.json;
    }
    if (lower.startsWith('@xpath:') || rule.startsWith('/') || rule.startsWith('./')) return _Mode.xpath;
    if (lower.startsWith('@js:') || lower.startsWith('<js>')) return _Mode.js;
    if (_isJson) return _Mode.json;
    return _Mode.def;
  }

  // ───────────────────────── XPath ─────────────────────────

  XPathResult<Node> _xpath(String rule) {
    var xp = rule;
    if (xp.toLowerCase().startsWith('@xpath:')) xp = xp.substring(7).trim();
    final root = _root;
    if (root is! Node) return XPathResult([], []);
    try {
      return HtmlXPath.node(root is Document ? (root.documentElement ?? root) : root).query(xp);
    } catch (_) {
      return XPathResult([], []);
    }
  }

  // ───────────────────────── JSONPath ─────────────────────────

  List<dynamic> _jsonRead(dynamic root, String rule) {
    var path = rule;
    if (path.toLowerCase().startsWith('@json:')) path = path.substring(6).trim();
    if (!path.startsWith(r'$')) path = '\$.$path';
    try {
      final values = JsonPath(path).read(root).map((m) => m.value).toList();
      // 與 Jayway JsonPath 行為一致：單一陣列結果直接展開
      if (values.length == 1 && values.first is List) return List.of(values.first as List);
      return values;
    } catch (_) {
      return [];
    }
  }

  Iterable<String> _jsonToStrings(dynamic v) sync* {
    if (v == null) return;
    if (v is List) {
      for (final x in v) {
        yield* _jsonToStrings(x);
      }
    } else if (v is Map) {
      yield jsonEncode(v);
    } else {
      yield '$v';
    }
  }

  String _applyJsonBraces(String rule) {
    return rule.replaceAllMapped(RegExp(r'\{(\$[^{}]+)\}'), (m) {
      return _jsonRead(_root, m.group(1)!).expand(_jsonToStrings).join(',');
    });
  }

  // ───────────────────────── {{ }} 內嵌 ─────────────────────────

  bool _hasTemplate(String rule) => rule.contains('{{') && rule.contains('}}');

  String _applyTemplate(String rule) {
    return rule.replaceAllMapped(RegExp(r'\{\{([\s\S]*?)\}\}'), (m) {
      final inner = m.group(1)!.trim();
      if (inner.startsWith('@') || inner.startsWith(r'$.') || inner.startsWith('//')) {
        return getString(inner);
      }
      return _asStrings(evalJs(inner, _rawText ?? _root)).join('\n');
    });
  }

  // ───────────────────────── 預設語法 ─────────────────────────

  static const _types = {'class', 'id', 'tag', 'text', 'children'};

  List<Node> _selectSegment(Node node, String seg) {
    // 解析索引
    String base = seg;
    List<int>? indexes;
    var exclude = false;
    String? rangeSpec;

    // 只有 [0]、[1:3]、[!0,2]、[-1] 這類才是索引；[property=og:title] 這種是 CSS 屬性選擇器
    if (seg.endsWith(']') &&
        seg.contains('[') &&
        RegExp(r'^!?[\s\d:,\-]+$').hasMatch(seg.substring(seg.lastIndexOf('[') + 1, seg.length - 1))) {
      final i = seg.lastIndexOf('[');
      base = seg.substring(0, i);
      var spec = seg.substring(i + 1, seg.length - 1).trim();
      if (spec.startsWith('!')) {
        exclude = true;
        spec = spec.substring(1);
      }
      rangeSpec = spec;
    } else {
      final m = RegExp(r'^(.*?)([.!])(-?\d+(?::-?\d+)*)$').firstMatch(seg);
      if (m != null && (m.group(1)!.contains('.') || m.group(1) == 'children')) {
        base = m.group(1)!;
        exclude = m.group(2) == '!';
        indexes = m.group(3)!.split(':').map(int.parse).toList();
      } else if (m != null && !_types.contains(m.group(1))) {
        // 例如 "div.0" 這種 CSS + 索引寫法
        base = m.group(1)!;
        exclude = m.group(2) == '!';
        indexes = m.group(3)!.split(':').map(int.parse).toList();
      }
    }

    final dot = base.indexOf('.');
    final type = dot > 0 ? base.substring(0, dot) : base;
    final name = dot > 0 ? base.substring(dot + 1) : '';

    List<Node> found;
    switch (type) {
      case 'class':
        found = _byClass(node, name);
        break;
      case 'tag':
        found = _byTag(node, name);
        break;
      case 'id':
        found = _cssSelect(node, '[id="${name.replaceAll('"', r'\"')}"]');
        break;
      case 'text':
        found = _cssSelect(node, '*').where((e) {
          return e is Element &&
              e.nodes.whereType<Text>().any((t) => t.text.toLowerCase().contains(name.toLowerCase()));
        }).toList();
        break;
      case 'children':
        found = node is Document
            ? [if (node.documentElement != null) node.documentElement!]
            : (node is Element ? List<Node>.of(node.children) : []);
        break;
      default:
        found = _cssSelect(node, base);
    }

    if (rangeSpec != null) {
      final idx = _parseRangeSpec(rangeSpec, found.length);
      return _pick(found, idx, exclude);
    }
    if (indexes != null) {
      final idx = indexes.map((i) => i < 0 ? found.length + i : i).toList();
      return _pick(found, idx, exclude);
    }
    return found;
  }

  List<int> _parseRangeSpec(String spec, int len) {
    if (len == 0) return [];
    final out = <int>{};
    for (final part in spec.split(',')) {
      final fields = part.split(':').map((s) => s.trim()).toList();
      if (fields.length > 3 || fields.any((s) => s.isNotEmpty && int.tryParse(s) == null)) continue;
      int norm(int i) => i < 0 ? len + i : i;
      if (fields.length == 1) {
        final i = int.tryParse(fields.first);
        if (i != null) out.add(norm(i));
        continue;
      }
      // 範圍包含兩端。先限制到現有元素，避免極大索引或零步長卡住 UI。
      final first = norm(int.tryParse(fields[0]) ?? 0).clamp(0, len - 1);
      final last = norm(int.tryParse(fields[1]) ?? len - 1).clamp(0, len - 1);
      var step = fields.length == 3 ? int.tryParse(fields[2]) ?? 1 : 1;
      if (step <= 0) step = step > -len ? step + len : 1;
      step = step.clamp(1, len);
      if (first <= last) {
        for (var i = first; i <= last; i += step) {
          out.add(i);
        }
      } else {
        for (var i = first; i >= last; i -= step) {
          out.add(i);
        }
      }
    }
    return out.toList();
  }

  List<Node> _pick(List<Node> list, List<int> idx, bool exclude) {
    if (exclude) {
      final ex = idx.toSet();
      return [
        for (var i = 0; i < list.length; i++)
          if (!ex.contains(i)) list[i]
      ];
    }
    return [
      for (final i in idx)
        if (i >= 0 && i < list.length) list[i]
    ];
  }

  List<Node> _byClass(Node node, String name) {
    final classes = name.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty);
    if (classes.isEmpty) return [];
    return _cssSelect(node, classes.map((c) => '.${_cssEscape(c)}').join());
  }

  List<Node> _byTag(Node node, String name) {
    if (name.isEmpty) return [];
    if (node is Document) return node.getElementsByTagName(name);
    if (node is Element) return node.getElementsByTagName(name);
    return [];
  }

  static String _cssEscape(String s) =>
      s.replaceAllMapped(RegExp(r'([^\w-])'), (m) => '\\${m.group(1)}');

  List<Node> _cssSelect(dynamic node, String selector) {
    // Jsoup 的 ~= 是正則比對，標準 CSS 則只比對空格分隔的單字。
    if (node is Node && selector.contains('~=')) {
      try {
        return jsoupSelect(node, selector);
      } on SelectorError {
        // 讓標準 CSS 解析器再試一次。
      } on FormatException {
        return [];
      }
    }
    List<Node> run(String sel) {
      if (node is Document) return node.querySelectorAll(sel);
      if (node is Element) return node.querySelectorAll(sel);
      if (node is DocumentFragment) return node.querySelectorAll(sel);
      return [];
    }

    try {
      return run(selector);
    } catch (_) {}
    // jsoup 允許屬性值不加引號（例如 meta[property=og:title]），package:html 不允許：補上引號再試
    try {
      final quoted = selector.replaceAllMapped(
          RegExp(r'''\[\s*([^\]\s~|^$*!=]+)\s*([~|^$*!]?=)\s*([^\]"']+?)\s*\]'''), (m) => '[${m[1]}${m[2]}"${m[3]}"]');
      if (quoted != selector) return run(quoted);
    } catch (_) {}
    // 最後用相容 jsoup 語法的選擇器
    try {
      if (node is Node) return jsoupSelect(node, selector);
    } catch (_) {}
    return [];
  }

  // ───────────────────────── 取值 ─────────────────────────

  String _getAttr(dynamic node, String attr) {
    if (node is! Node) return node == null ? '' : '$node';
    Node n = node;
    if (n is Document) n = n.body ?? n.documentElement ?? n;
    switch (attr) {
      case 'text':
        return normalizedText(n);
      case 'textNodes':
        return n.nodes
            .whereType<Text>()
            .map((t) => t.text.trim())
            .where((s) => s.isNotEmpty)
            .join('\n');
      case 'ownText':
        return n.nodes.whereType<Text>().map((t) => t.text).join().trim();
      case 'html':
        if (n is Element) {
          final c = n.clone(true);
          c.querySelectorAll('script,style').forEach((e) => e.remove());
          return c.outerHtml;
        }
        return n.text ?? '';
      case 'all':
        return n is Element ? n.outerHtml : (n.text ?? '');
      default:
        return n is Element ? (n.attributes[attr] ?? '') : '';
    }
  }

  // ───────────────────────── 工具 ─────────────────────────

  static _Split _splitTop(String rule) {
    for (final op in ['&&', '||', '%%']) {
      final parts = _splitOutside(rule, op);
      if (parts.length > 1) return _Split(parts, op);
    }
    return _Split([rule], '');
  }

  /// 依運算子切開，但忽略括號、引號裡的內容。
  static List<String> _splitOutside(String s, String op) {
    final out = <String>[];
    var depth = 0;
    String? quote;
    var last = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote && (i == 0 || s[i - 1] != '\\')) quote = null;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '[' || c == '(' || c == '{') {
        depth++;
      } else if (c == ']' || c == ')' || c == '}') {
        depth--;
      } else if (depth == 0 && s.startsWith(op, i)) {
        out.add(s.substring(last, i));
        last = i + op.length;
        i += op.length - 1;
      }
    }
    out.add(s.substring(last));
    return out;
  }

  static List<dynamic> _combine(List<List<dynamic>> results, String op) {
    if (results.isEmpty) return [];
    if (op == '%%') {
      final out = <dynamic>[];
      final maxLen = results.map((r) => r.length).reduce((a, b) => a > b ? a : b);
      for (var i = 0; i < maxLen; i++) {
        for (final r in results) {
          if (i < r.length) out.add(r[i]);
        }
      }
      return out;
    }
    return results.expand((r) => r).toList();
  }

  static String replaceContent(String text, String rule) {
    final part = _RegexPart.split(rule.startsWith('##') ? rule : '##$rule', dotAll: false);
    return part.apply(text);
  }

  static String absoluteUrl(String base, String url) {
    url = url.trim();
    if (url.isEmpty) return url;
    if (url.startsWith('data:') || url.startsWith('javascript:')) return url;
    // HTML 內容（例如 404 錯誤頁）不是相對網址，不要拼到 baseUrl 後面
    if (url.startsWith('<')) return url;
    // 保留 Legado 網址選項 `,{...}`（例如 `/play/1.html,{webView:"true"}`），避免被 Uri.resolve 編碼成 %7B...%7D
    String? optSuffix;
    final m = RegExp(r',\s*\{[\s\S]*\}$').firstMatch(url);
    if (m != null) {
      optSuffix = url.substring(m.start);
      url = url.substring(0, m.start).trim();
    }
    try {
      final resolved = base.isEmpty ? url : Uri.parse(base).resolve(url).toString();
      return optSuffix == null ? resolved : '$resolved$optSuffix';
    } catch (_) {
      return optSuffix == null ? url : '$url$optSuffix';
    }
  }
}

enum _Mode { def, css, json, xpath, js }

class JsPiece {
  final String text;
  final bool isJs;
  JsPiece(this.text, this.isJs);
}

class _Split {
  final List<String> parts;
  final String op;
  _Split(this.parts, this.op);
}

/// 處理規則尾端的 `##正則##替換###`。
// Dart 的 RegExp 需將 Java 正則開頭的旗標轉成建構參數。
RegExp? _compilePattern(String pattern, {bool replacement = false, bool dotAll = false}) {
  final flags = RegExp(r'^\(\?([ims]+)\)').firstMatch(pattern);
  final modes = flags?[1] ?? '';
  try {
    return RegExp(pattern.substring(flags?.end ?? 0),
        caseSensitive: !modes.contains('i'),
        multiLine: replacement || modes.contains('m'),
        dotAll: dotAll || modes.contains('s'));
  } on FormatException {
    return null;
  }
}

class _RegexPart {
  final String rule;
  final RegExp? regex;
  final String replacement;
  final bool firstOnly;

  _RegexPart(this.rule, this.regex, this.replacement, this.firstOnly);

  static _RegexPart split(String rule, {bool dotAll = true}) {
    // JS 規則裡的 ## 不處理
    if (rule.startsWith('@js:') || rule.startsWith('<js>')) {
      return _RegexPart(rule, null, '', false);
    }
    final i = _outsideBraces(rule, 0);
    if (i < 0) return _RegexPart(rule, null, '', false);
    final head = rule.substring(0, i);
    var tail = rule.substring(i + 2);
    var firstOnly = false;
    if (tail.endsWith('###')) {
      firstOnly = true;
      tail = tail.substring(0, tail.length - 3);
    }
    final j = _outsideBraces(tail, 0);
    final pattern = j < 0 ? tail : tail.substring(0, j);
    final repl = j < 0 ? '' : tail.substring(j + 2);
    final re = pattern.isEmpty ? null : _compilePattern(pattern, replacement: true, dotAll: dotAll);
    return _RegexPart(head, re, repl, firstOnly);
  }

  /// 找 ##，但略過 {{ }} 裡面的（那是內嵌規則自己的取代）
  static int _outsideBraces(String s, int from) {
    var depth = 0;
    for (var k = from; k < s.length - 1; k++) {
      if (s.startsWith('{{', k)) {
        depth++;
        k++;
      } else if (s.startsWith('}}', k) && depth > 0) {
        depth--;
        k++;
      } else if (depth == 0 && s.startsWith('##', k)) {
        return k;
      }
    }
    return -1;
  }

  String apply(String s) {
    final re = regex;
    if (re == null) return s;
    if (firstOnly) {
      final m = re.firstMatch(s);
      return m == null ? '' : _expand(replacement, m);
    }
    return s.replaceAllMapped(re, (m) => _expand(replacement, m));
  }

  static String _expand(String repl, Match m) {
    return repl.replaceAllMapped(RegExp(r'\$(\d{1,2})'), (g) {
      final n = int.parse(g.group(1)!);
      return n <= m.groupCount ? (m.group(n) ?? '') : '';
    });
  }
}

/// 把章節 HTML 轉成段落文字。
class HtmlFormatter {
  static String format(String html) {
    var s = ParaComments.preprocessHtml(html)
        .replaceAll(RegExp(r'<(script|style)[\s\S]*?</\1>', caseSensitive: false), '')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</?(p|div|h\d)(\s[^>]*)?>', caseSensitive: false), '\n');
    s = html_parser.parseFragment(s).text ?? s;
    return s
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'^[\s　 ]+|[\s　 ]+$'), ''))
        .where((l) => l.isNotEmpty)
        .map((l) => ParaComments.parseCardLine(l) != null ? l : '　　$l')
        .join('\n');
  }
}
