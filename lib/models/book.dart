class Book {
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
  });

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
      );

  Book copy() => Book.fromJson(toJson());
}

class BookChapter {
  final String title;
  final String url;
  final int index;
  BookChapter(this.title, this.url, this.index);

  Map<String, dynamic> toJson() => {'t': title, 'u': url};
  static BookChapter fromJson(Map j, int i) => BookChapter('${j['t']}', '${j['u']}', i);
}

/// 發現頁的分類
class ExploreKind {
  final String title;
  final String url;
  ExploreKind(this.title, this.url);
}
