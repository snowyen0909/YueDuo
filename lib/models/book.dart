class Book {
  // 書源的臨時欄位僅留在此次閱讀上下文，不隨備份或進度同步匯出。
  final ruleVariables = <String, String>{};
  String name;
  String author;
  String bookUrl;
  String tocUrl;
  String coverUrl;
  String intro;
  String kind;
  String lastChapter;
  String origin; // 書源網址
  String originName;
  int durChapterIndex;
  String durChapterTitle;
  int durChapterPos; // 章節內的字元位置
  int type; // 0 文字 1 有聲 2 圖片(漫畫) 3 檔案
  int totalChapters;
  int lastReadTime;
  String group; // 書架資料夾，空字串 = 不在資料夾裡
  /// 使用者手動編輯並鎖定的欄位（如 'name'、'author'、'coverUrl'、'intro'、'kind'、'type'），
  /// 重新整理詳情或換源時不會被書源資訊覆蓋。
  Set<String> customFields;

  Book({
    required this.name,
    this.author = '',
    required this.bookUrl,
    this.tocUrl = '',
    this.coverUrl = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    required this.origin,
    this.originName = '',
    this.durChapterIndex = 0,
    this.durChapterTitle = '',
    this.durChapterPos = 0,
    this.type = 0,
    this.totalChapters = 0,
    this.lastReadTime = 0,
    this.group = '',
    Set<String>? customFields,
  }) : customFields = customFields ?? <String>{};

  bool isCustom(String field) => customFields.contains(field);

  /// 用書名+作者辨識同一本書（換源、WebDAV 進度同步用）
  String get identity => '$name|$author';

  Map<String, dynamic> toJson() => {
        'name': name,
        'author': author,
        'bookUrl': bookUrl,
        'tocUrl': tocUrl,
        'coverUrl': coverUrl,
        'intro': intro,
        'kind': kind,
        'lastChapter': lastChapter,
        'origin': origin,
        'originName': originName,
        'durChapterIndex': durChapterIndex,
        'durChapterTitle': durChapterTitle,
        'durChapterPos': durChapterPos,
        'type': type,
        'totalChapters': totalChapters,
        'lastReadTime': lastReadTime,
        'group': group,
        if (customFields.isNotEmpty) 'customFields': customFields.toList(),
      };

  factory Book.fromJson(Map<String, dynamic> j) => Book(
        name: j['name'] ?? '',
        author: j['author'] ?? '',
        bookUrl: j['bookUrl'] ?? '',
        tocUrl: j['tocUrl'] ?? '',
        coverUrl: j['coverUrl'] ?? '',
        intro: j['intro'] ?? '',
        kind: j['kind'] ?? '',
        lastChapter: j['lastChapter'] ?? '',
        origin: j['origin'] ?? '',
        originName: j['originName'] ?? '',
        durChapterIndex: (j['durChapterIndex'] as num?)?.toInt() ?? 0,
        durChapterTitle: j['durChapterTitle'] ?? '',
        durChapterPos: (j['durChapterPos'] as num?)?.toInt() ?? 0,
        type: (j['type'] as num?)?.toInt() ?? 0,
        totalChapters: (j['totalChapters'] as num?)?.toInt() ?? 0,
        lastReadTime: (j['lastReadTime'] as num?)?.toInt() ?? 0,
        group: j['group'] ?? '',
        customFields: (j['customFields'] as List?)?.map((e) => '$e').toSet(),
      );

  Book copy() => Book.fromJson(toJson())..ruleVariables.addAll(ruleVariables);
}

class BookChapter {
  final String title;
  final String url;
  final int index;
  final Map<String, String> ruleVariables;
  BookChapter(this.title, this.url, this.index, {this.ruleVariables = const {}});

  BookChapter reindex(int i) => BookChapter(title, url, i, ruleVariables: ruleVariables);

  Map<String, dynamic> toJson() => {'t': title, 'u': url};
  static BookChapter fromJson(Map j, int i) => BookChapter('${j['t']}', '${j['u']}', i);
}

/// 發現頁的項目。Legado 新版除了「分類連結」，還有下拉選單、文字輸入、按鈕。
class ExploreKind {
  final String title;
  final String url;

  /// url（預設）/ select / text / button / toggle
  final String type;

  /// select / text / button 被操作時執行的 JS；infoMap 裡有目前各欄位的值
  final String action;
  final List<String> chars;
  final String defaultValue;
  final String viewName;

  /// 版面寬度比例（layout_flexBasisPercent，0~1）
  final double basis;

  ExploreKind(this.title, this.url,
      {this.type = 'url', this.action = '', this.chars = const [], this.defaultValue = '', this.viewName = '', this.basis = 0});

  bool get isLink => type == 'url' || type.isEmpty;

  /// url 是 {{java.xxx(...)}} 這種「點了執行 JS」的連結
  bool get isScriptLink {
    final u = url.trim();
    return u.startsWith('{{') && u.endsWith('}}') && !u.contains('{{page}}') && !u.contains('{{key}}');
  }

  static ExploreKind fromJson(Map m) {
    final style = m['style'] is Map ? m['style'] as Map : const {};
    final chars = m['chars'];
    String clean(dynamic v) => v == null ? '' : '$v'.replaceAll(RegExp(r"^'|'$"), '');
    return ExploreKind(
      '${m['title'] ?? m['name'] ?? ''}',
      '${m['url'] ?? ''}'.replaceAll('{\\{', '{{'),
      type: '${m['type'] ?? 'url'}',
      action: '${m['action'] ?? ''}',
      chars: chars is List ? chars.map((e) => '$e').toList() : (chars is String ? chars.split(',') : const []),
      defaultValue: '${m['default'] ?? ''}',
      viewName: clean(m['viewName']),
      basis: (style['layout_flexBasisPercent'] as num?)?.toDouble() ?? 0,
    );
  }
}
