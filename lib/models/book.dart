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
  });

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
      );
}

class BookChapter {
  final String title;
  final String url;
  final int index;
  BookChapter(this.title, this.url, this.index);
}
