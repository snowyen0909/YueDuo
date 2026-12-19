// 與 jsoup（SwiftSoup）相容的 CSS 選擇器。
// Aidoku 書源是照 jsoup 寫的，常用到標準 CSS 以外的寫法（:contains、:eq、:has、[attr~=正規式]…），
// package:html 內建的選擇器不支援，所以自己實作。

import 'package:html/dom.dart';

class SelectorError implements Exception {
  final String message;
  SelectorError(this.message);
  @override
  String toString() => 'SelectorError: $message';
}

/// 選取 [root] 底下（不含自己）符合 [query] 的元素，依文件順序、不重複。
List<Element> jsoupSelect(Node root, String query) {
  final groups = _Parser(query).parseGroup();
  final out = <Element>[];
  final seen = <Element>{};
  void walk(Node n) {
    for (final c in n.nodes) {
      if (c is Element) {
        for (final g in groups) {
          if (g.matches(c, root)) {
            if (seen.add(c)) out.add(c);
            break;
          }
        }
        walk(c);
      }
    }
  }

  walk(root);
  return out;
}

bool jsoupMatches(Element e, String query, [Node? root]) {
  final groups = _Parser(query).parseGroup();
  return groups.any((g) => g.matches(e, root));
}

// ───────────────────────── 結構 ─────────────────────────

/// 一串 compound，以組合子連接；由右往左比對。
class _Complex {
  final List<_Compound> parts;
  final List<String> combinators; // parts[i] 與 parts[i+1] 之間：' ' '>' '+' '~'
  _Complex(this.parts, this.combinators);

  bool matches(Element e, Node? root) => _match(e, parts.length - 1, root);

  bool _match(Element e, int i, Node? root) {
    if (!parts[i].matches(e, root)) return false;
    if (i == 0) return true;
    final comb = combinators[i - 1];
    switch (comb) {
      case '>':
        final p = e.parent;
        return p != null && _match(p, i - 1, root);
      case '+':
        final prev = e.previousElementSibling;
        return prev != null && _match(prev, i - 1, root);
      case '~':
        var prev = e.previousElementSibling;
        while (prev != null) {
          if (_match(prev, i - 1, root)) return true;
          prev = prev.previousElementSibling;
        }
        return false;
      default: // 後代
        var p = e.parent;
        while (p != null) {
          if (_match(p, i - 1, root)) return true;
          if (identical(p, root)) break;
          p = p.parent;
        }
        return false;
    }
  }
}

typedef _Test = bool Function(Element e, Node? root);

class _Compound {
  final List<_Test> tests;
  _Compound(this.tests);
  bool matches(Element e, Node? root) {
    for (final t in tests) {
      if (!t(e, root)) return false;
    }
    return true;
  }
}

// ───────────────────────── 解析 ─────────────────────────

class _Parser {
  final String s;
  int i = 0;
  _Parser(this.s);

  bool get done => i >= s.length;
  String get ch => s[i];

  void ws() {
    while (!done && ' \t\n\r\f'.contains(ch)) {
      i++;
    }
  }

  List<_Complex> parseGroup() {
    final out = <_Complex>[];
    while (true) {
      ws();
      out.add(parseComplex());
      ws();
      if (done) break;
      if (ch == ',') {
        i++;
        continue;
      }
      if (ch == ')') break;
      throw SelectorError('無法解析選擇器：$s');
    }
    return out;
  }

  _Complex parseComplex() {
    final parts = <_Compound>[];
    final combs = <String>[];
    ws();
    // jsoup 允許以組合子開頭（例如 "> li"），視為相對於起點
    if (!done && '>+~'.contains(ch)) {
      final c = ch;
      i++;
      ws();
      parts.add(_Compound([(e, root) => true]));
      combs.add('${c}root');
    }
    parts.add(parseCompound());
    while (true) {
      final save = i;
      var sawWs = false;
      while (!done && ' \t\n\r\f'.contains(ch)) {
        i++;
        sawWs = true;
      }
      if (done || ch == ',' || ch == ')') {
        i = save;
        break;
      }
      String comb;
      if ('>+~'.contains(ch)) {
        comb = ch;
        i++;
        ws();
      } else if (sawWs) {
        comb = ' ';
      } else {
        i = save;
        break;
      }
      combs.add(comb);
      parts.add(parseCompound());
    }
    // 開頭組合子：第一段必須是 root 本身
    if (combs.isNotEmpty && combs.first.endsWith('root')) {
      final c = combs.first[0];
      combs[0] = c;
      parts[0] = _Compound([(e, root) => identical(e, root)]);
      return _RootedComplex(parts, combs);
    }
    return _Complex(parts, combs);
  }

  String ident() {
    final start = i;
    while (!done) {
      final c = ch;
      if (c == '\\' && i + 1 < s.length) {
        i += 2;
        continue;
      }
      if (RegExp(r'[\w\- -￿]').hasMatch(c)) {
        i++;
      } else {
        break;
      }
    }
    if (start == i) throw SelectorError('預期名稱：$s');
    return s.substring(start, i).replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1)!);
  }

  /// 括號內原始字串（支援巢狀括號與引號）
  String parenArg() {
    if (done || ch != '(') throw SelectorError('預期 (：$s');
    i++;
    final start = i;
    var depth = 1;
    String? quote;
    while (!done) {
      final c = ch;
      if (quote != null) {
        if (c == '\\') {
          i += 2;
          continue;
        }
        if (c == quote) quote = null;
      } else if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '(') {
        depth++;
      } else if (c == ')') {
        depth--;
        if (depth == 0) break;
      }
      i++;
    }
    final arg = s.substring(start, i);
    i++; // )
    return arg.trim();
  }

  static String unquote(String v) {
    v = v.trim();
    if (v.length >= 2 && (v[0] == '"' || v[0] == "'") && v[v.length - 1] == v[0]) {
      return v.substring(1, v.length - 1);
    }
    return v;
  }

  _Compound parseCompound() {
    final tests = <_Test>[];
    if (!done && ch == '*') {
      i++;
    } else if (!done && RegExp(r'[\w\- -￿\\]').hasMatch(ch)) {
      var tag = ident().toLowerCase();
      if (tag.contains('|')) tag = tag.split('|').last;
      tests.add((e, _) => e.localName == tag);
    }
    while (!done) {
      final c = ch;
      if (c == '#') {
        i++;
        final id = ident();
        tests.add((e, _) => e.id == id);
      } else if (c == '.') {
        i++;
        final cls = ident();
        tests.add((e, _) => e.classes.contains(cls));
      } else if (c == '[') {
        tests.add(parseAttr());
      } else if (c == ':') {
        i++;
        if (!done && ch == ':') i++; // ::pseudo-element 直接忽略名稱
        tests.add(parsePseudo());
      } else {
        break;
      }
    }
    if (tests.isEmpty) tests.add((e, _) => true);
    return _Compound(tests);
  }

  _Test parseAttr() {
    i++; // [
    ws();
    // SwiftSoup / jsoup 的 [*]：元素至少有一個任意屬性（常見於 script:not([*])）
    if (!done && ch == '*') {
      final save = i;
      i++;
      ws();
      if (!done && ch == ']') {
        i++;
        return (e, _) => e.attributes.isNotEmpty;
      }
      i = save;
    }
    final prefixMatch = !done && ch == '^';
    if (prefixMatch) i++;
    final start = i;
    while (!done && !r'=~^$*|!]'.contains(ch) && !' \t'.contains(ch)) {
      i++;
    }
    final name = s.substring(start, i).trim().toLowerCase();
    ws();
    if (!done && ch == ']') {
      i++;
      if (prefixMatch) return (e, _) => e.attributes.keys.any((k) => '$k'.toLowerCase().startsWith(name));
      return (e, _) => _attr(e, name) != null;
    }
    var op = '';
    while (!done && r'=~^$*|!'.contains(ch)) {
      op += ch;
      i++;
    }
    ws();
    String value;
    if (ch == '"' || ch == "'") {
      final q = ch;
      i++;
      final vs = i;
      while (!done && ch != q) {
        if (ch == '\\') i++;
        i++;
      }
      value = s.substring(vs, i);
      i++;
    } else {
      final vs = i;
      while (!done && ch != ']') {
        i++;
      }
      value = s.substring(vs, i).trim();
    }
    ws();
    var ci = false;
    if (!done && (ch == 'i' || ch == 'I')) {
      ci = true;
      i++;
      ws();
    }
    if (done || ch != ']') throw SelectorError('屬性選擇器沒有結束：$s');
    i++;
    final v = value.toLowerCase();
    switch (op) {
      case '=':
        return (e, _) => _attr(e, name)?.toLowerCase() == v || (!ci && _attr(e, name) == value);
      case '!=':
        return (e, _) => _attr(e, name)?.toLowerCase() != v;
      case '^=':
        return (e, _) => (_attr(e, name)?.toLowerCase().startsWith(v) ?? false) && v.isNotEmpty;
      case r'$=':
        return (e, _) => (_attr(e, name)?.toLowerCase().endsWith(v) ?? false) && v.isNotEmpty;
      case '*=':
        return (e, _) => (_attr(e, name)?.toLowerCase().contains(v) ?? false) && v.isNotEmpty;
      case '|=':
        return (e, _) {
          final a = _attr(e, name)?.toLowerCase();
          return a != null && (a == v || a.startsWith('$v-'));
        };
      case '~=':
        // jsoup 的 [attr~=regex] 是正規式比對
        final re = RegExp(value);
        return (e, _) {
          final a = _attr(e, name);
          return a != null && re.hasMatch(a);
        };
      default:
        throw SelectorError('不支援的屬性運算子 $op');
    }
  }

  _Test parsePseudo() {
    final name = ident().toLowerCase();
    final hasArg = !done && ch == '(';
    final arg = hasArg ? parenArg() : '';
    switch (name) {
      case 'first-child':
        return (e, _) => _elementIndex(e) == 0;
      case 'last-child':
        return (e, _) => _elementIndex(e) == _siblingCount(e) - 1;
      case 'only-child':
        return (e, _) => _siblingCount(e) == 1;
      case 'first-of-type':
        return (e, _) => _typeIndex(e) == 0;
      case 'last-of-type':
        return (e, _) => _typeIndex(e, fromEnd: true) == 0;
      case 'only-of-type':
        return (e, _) => _typeIndex(e) == 0 && _typeIndex(e, fromEnd: true) == 0;
      case 'nth-child':
        final f = _nth(arg);
        return (e, _) => f(_elementIndex(e) + 1);
      case 'nth-last-child':
        final f = _nth(arg);
        return (e, _) => f(_siblingCount(e) - _elementIndex(e));
      case 'nth-of-type':
        final f = _nth(arg);
        return (e, _) => f(_typeIndex(e) + 1);
      case 'nth-last-of-type':
        final f = _nth(arg);
        return (e, _) => f(_typeIndex(e, fromEnd: true) + 1);
      case 'eq':
        final n = int.parse(arg.trim());
        return (e, _) => _elementIndex(e) == n;
      case 'lt':
        final n = int.parse(arg.trim());
        return (e, _) => _elementIndex(e) < n;
      case 'gt':
        final n = int.parse(arg.trim());
        return (e, _) => _elementIndex(e) > n;
      case 'empty':
        return (e, _) => e.nodes.every((n) => n is Comment || (n is Text && n.text.isEmpty));
      case 'root':
        return (e, _) => e.parent == null;
      case 'not':
        final inner = _Parser(arg).parseGroup();
        return (e, root) => !inner.any((g) => g.matches(e, root));
      case 'is':
        final inner = _Parser(arg).parseGroup();
        return (e, root) => inner.any((g) => g.matches(e, root));
      case 'has':
        return (e, _) => jsoupSelect(e, arg).isNotEmpty;
      case 'contains':
        final t = unquote(arg).toLowerCase();
        return (e, _) => normalizedText(e).toLowerCase().contains(t);
      case 'containsown':
        final t = unquote(arg).toLowerCase();
        return (e, _) => ownText(e).toLowerCase().contains(t);
      case 'containsdata':
        final t = unquote(arg);
        return (e, _) => dataOf(e).contains(t);
      case 'containswholetext':
        final t = unquote(arg);
        return (e, _) => e.text.contains(t);
      case 'matches':
        final re = RegExp(unquote(arg));
        return (e, _) => re.hasMatch(normalizedText(e));
      case 'matchesown':
        final re = RegExp(unquote(arg));
        return (e, _) => re.hasMatch(ownText(e));
      case 'matchtext':
        return (e, _) => true;
      default:
        // 不認得的偽類（例如 ::before）：不篩選
        return (e, _) => true;
    }
  }
}

/// 以組合子開頭的選擇器（"> li"）：第一段固定是起點本身
class _RootedComplex extends _Complex {
  _RootedComplex(super.parts, super.combinators);
}

// ───────────────────────── 工具 ─────────────────────────

String? _attr(Element e, String name) {
  final v = e.attributes[name];
  if (v != null) return v;
  for (final k in e.attributes.keys) {
    if ('$k'.toLowerCase() == name) return e.attributes[k];
  }
  return null;
}

int _elementIndex(Element e) {
  final p = e.parentNode;
  if (p == null) return 0;
  var i = 0;
  for (final n in p.nodes) {
    if (identical(n, e)) return i;
    if (n is Element) i++;
  }
  return i;
}

int _siblingCount(Element e) => e.parentNode?.nodes.whereType<Element>().length ?? 1;

int _typeIndex(Element e, {bool fromEnd = false}) {
  final p = e.parentNode;
  if (p == null) return 0;
  final same = p.nodes.whereType<Element>().where((x) => x.localName == e.localName).toList();
  final i = same.indexOf(e);
  return fromEnd ? same.length - 1 - i : i;
}

bool Function(int) _nth(String arg) {
  final a = arg.replaceAll(' ', '').toLowerCase();
  if (a == 'odd') return (n) => n % 2 == 1;
  if (a == 'even') return (n) => n % 2 == 0;
  final m = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(a);
  if (m != null) {
    final s = m.group(1)!;
    final step = s.isEmpty || s == '+' ? 1 : (s == '-' ? -1 : int.parse(s));
    final off = int.tryParse(m.group(2) ?? '0') ?? 0;
    return (n) {
      if (step == 0) return n == off;
      final k = (n - off) / step;
      return k >= 0 && k == k.roundToDouble();
    };
  }
  final v = int.tryParse(a) ?? -1;
  return (n) => n == v;
}

const _blockTags = {
  'address', 'article', 'aside', 'blockquote', 'dd', 'div', 'dl', 'dt', 'fieldset', 'figcaption', 'figure', 'footer',
  'form', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'hr', 'li', 'main', 'nav', 'ol', 'p', 'pre', 'section', 'table',
  'tr', 'td', 'th', 'ul', 'br', 'tbody', 'thead',
};

/// jsoup 的 text()：合併空白、區塊元素之間補空格、去頭尾空白
String normalizedText(Node n) {
  final b = StringBuffer();
  void walk(Node x) {
    if (x is Text) {
      b.write(x.text);
    } else if (x is Element) {
      final block = _blockTags.contains(x.localName);
      if (block) b.write(' ');
      if (x.localName == 'script' || x.localName == 'style') {
        // jsoup 的 text() 不含 script 內容
      } else {
        for (final c in x.nodes) {
          walk(c);
        }
      }
      if (block) b.write(' ');
    } else if (x is Document || x is DocumentFragment) {
      for (final c in x.nodes) {
        walk(c);
      }
    }
  }

  walk(n);
  return b.toString().replaceAll(RegExp(r'[\s ]+'), ' ').trim();
}

/// 不合併空白的文字
String wholeText(Node n) {
  final b = StringBuffer();
  void walk(Node x) {
    if (x is Text) {
      b.write(x.text);
    } else if (x is Element && x.localName == 'br') {
      b.write('\n');
    } else {
      for (final c in x.nodes) {
        walk(c);
      }
    }
  }

  walk(n);
  return b.toString();
}

String ownText(Element e) =>
    e.nodes.whereType<Text>().map((t) => t.text).join().replaceAll(RegExp(r'[\s ]+'), ' ').trim();

/// script / style 的內容
String dataOf(Element e) {
  final b = StringBuffer();
  void walk(Node x) {
    if (x is Text && (x.parent?.localName == 'script' || x.parent?.localName == 'style')) b.write(x.text);
    for (final c in x.nodes) {
      walk(c);
    }
  }

  walk(e);
  return b.toString();
}
