// Aidoku 書源的資料結構（欄位順序必須與 aidoku-rs 的 Rust struct 相同，postcard 才對得上）。

import 'dart:typed_data';
import 'postcard.dart';

class AManga {
  String key;
  String title;
  String? cover;
  List<String>? artists;
  List<String>? authors;
  String? description;
  String? url;
  List<String>? tags;
  int status; // 0 未知 1 連載 2 完結 3 取消 4 休刊
  int contentRating; // 0 未知 1 安全 2 暗示 3 成人
  int viewer; // 0 未知 1 左到右 2 右到左 3 直式 4 條漫
  int updateStrategy;
  int? nextUpdateTime;
  List<AChapter>? chapters;

  AManga({
    required this.key,
    this.title = '',
    this.cover,
    this.artists,
    this.authors,
    this.description,
    this.url,
    this.tags,
    this.status = 0,
    this.contentRating = 0,
    this.viewer = 0,
    this.updateStrategy = 0,
    this.nextUpdateTime,
    this.chapters,
  });

  void write(PostcardWriter w) {
    w.string(key);
    w.string(title);
    w.option(cover, w.string);
    w.option(artists, w.stringList);
    w.option(authors, w.stringList);
    w.option(description, w.string);
    w.option(url, w.string);
    w.option(tags, w.stringList);
    w.varint(status);
    w.varint(contentRating);
    w.varint(viewer);
    w.varint(updateStrategy);
    w.option(nextUpdateTime, w.i64);
    w.option(chapters, (List<AChapter> c) => w.list(c, (AChapter x) => x.write(w)));
  }

  static AManga read(PostcardReader r) => AManga(
        key: r.string(),
        title: r.string(),
        cover: r.option(r.string),
        artists: r.option(r.stringList),
        authors: r.option(r.stringList),
        description: r.option(r.string),
        url: r.option(r.string),
        tags: r.option(r.stringList),
        status: r.varint(),
        contentRating: r.varint(),
        viewer: r.varint(),
        updateStrategy: r.varint(),
        nextUpdateTime: r.option(r.i64),
        chapters: r.option(() => r.list(() => AChapter.read(r))),
      );

  Map<String, dynamic> toJson() => {
        'key': key,
        'title': title,
        if (cover != null) 'cover': cover,
        if (artists != null) 'artists': artists,
        if (authors != null) 'authors': authors,
        if (description != null) 'description': description,
        if (url != null) 'url': url,
        if (tags != null) 'tags': tags,
        'status': status,
        'contentRating': contentRating,
        'viewer': viewer,
      };

  static AManga fromJson(Map j) => AManga(
        key: '${j['key']}',
        title: '${j['title'] ?? ''}',
        cover: j['cover'] as String?,
        artists: (j['artists'] as List?)?.map((e) => '$e').toList(),
        authors: (j['authors'] as List?)?.map((e) => '$e').toList(),
        description: j['description'] as String?,
        url: j['url'] as String?,
        tags: (j['tags'] as List?)?.map((e) => '$e').toList(),
        status: (j['status'] as num?)?.toInt() ?? 0,
        contentRating: (j['contentRating'] as num?)?.toInt() ?? 0,
        viewer: (j['viewer'] as num?)?.toInt() ?? 0,
      );
}

class AChapter {
  String key;
  String? title;
  double? chapterNumber;
  double? volumeNumber;
  int? dateUploaded; // 秒
  List<String>? scanlators;
  String? url;
  String? language;
  String? thumbnail;
  bool locked;

  AChapter({
    required this.key,
    this.title,
    this.chapterNumber,
    this.volumeNumber,
    this.dateUploaded,
    this.scanlators,
    this.url,
    this.language,
    this.thumbnail,
    this.locked = false,
  });

  void write(PostcardWriter w) {
    w.string(key);
    w.option(title, w.string);
    w.option(chapterNumber, w.f32);
    w.option(volumeNumber, w.f32);
    w.option(dateUploaded, w.i64);
    w.option(scanlators, w.stringList);
    w.option(url, w.string);
    w.option(language, w.string);
    w.option(thumbnail, w.string);
    w.boolean(locked);
  }

  static AChapter read(PostcardReader r) => AChapter(
        key: r.string(),
        title: r.option(r.string),
        chapterNumber: r.option(r.f32),
        volumeNumber: r.option(r.f32),
        dateUploaded: r.option(r.i64),
        scanlators: r.option(r.stringList),
        url: r.option(r.string),
        language: r.option(r.string),
        thumbnail: r.option(r.string),
        locked: r.boolean(),
      );

  /// 顯示用章名：「第 3 卷 第 12 話 標題」
  String get displayTitle {
    String n(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
    final t = (title ?? '').trim();
    // 章名裡已經有卷／話數字就直接用章名
    final hasVol = volumeNumber == null || t.contains(n(volumeNumber!));
    final hasCh = chapterNumber == null || t.contains(n(chapterNumber!));
    final parts = <String>[
      if (!hasVol) '第${n(volumeNumber!)}卷',
      if (!hasCh) '第${n(chapterNumber!)}話',
      if (t.isNotEmpty) t,
    ];
    return parts.isEmpty ? key : parts.join(' ');
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        if (title != null) 'title': title,
        if (chapterNumber != null) 'chapterNumber': chapterNumber,
        if (volumeNumber != null) 'volumeNumber': volumeNumber,
        if (dateUploaded != null) 'dateUploaded': dateUploaded,
        if (scanlators != null) 'scanlators': scanlators,
        if (url != null) 'url': url,
        if (language != null) 'language': language,
        if (thumbnail != null) 'thumbnail': thumbnail,
        'locked': locked,
      };

  static AChapter fromJson(Map j) => AChapter(
        key: '${j['key']}',
        title: j['title'] as String?,
        chapterNumber: (j['chapterNumber'] as num?)?.toDouble(),
        volumeNumber: (j['volumeNumber'] as num?)?.toDouble(),
        dateUploaded: (j['dateUploaded'] as num?)?.toInt(),
        scanlators: (j['scanlators'] as List?)?.map((e) => '$e').toList(),
        url: j['url'] as String?,
        language: j['language'] as String?,
        thumbnail: j['thumbnail'] as String?,
        locked: j['locked'] == true,
      );
}

class MangaPageResult {
  final List<AManga> entries;
  final bool hasNextPage;
  MangaPageResult(this.entries, this.hasNextPage);
  static MangaPageResult read(PostcardReader r) => MangaPageResult(r.list(() => AManga.read(r)), r.boolean());
}

/// 頁面內容
class APage {
  final int kind; // 0 網址 1 文字 2 圖片 3 壓縮檔內
  final String? url;
  final Map<String, String>? context;
  final String? text;
  final int? imageRef;
  final String? zipPath;
  final String? thumbnail;
  final bool hasDescription;
  final String? description;

  /// 書源直接給的圖片（kind 2）：取回時就轉成圖檔位元組
  Uint8List? bytes;

  APage({
    required this.kind,
    this.url,
    this.context,
    this.text,
    this.imageRef,
    this.zipPath,
    this.thumbnail,
    this.hasDescription = false,
    this.description,
  });

  static APage read(PostcardReader r) {
    final kind = r.varint();
    String? url, text, zipPath;
    Map<String, String>? context;
    int? image;
    switch (kind) {
      case 0:
        url = r.string();
        context = r.option(r.stringMap);
      case 1:
        text = r.string();
      case 2:
        image = r.i32();
      case 3:
        url = r.string();
        zipPath = r.string();
      default:
        throw FormatException('未知的頁面類型 $kind');
    }
    return APage(
      kind: kind,
      url: url,
      context: context,
      text: text,
      imageRef: image,
      zipPath: zipPath,
      thumbnail: r.option(r.string),
      hasDescription: r.boolean(),
      description: r.option(r.string),
    );
  }
}

class AListing {
  final String id;
  final String name;
  final int kind;
  AListing(this.id, this.name, [this.kind = 0]);

  void write(PostcardWriter w) {
    w.string(id);
    w.string(name);
    w.varint(kind);
  }

  static AListing read(PostcardReader r) => AListing(r.string(), r.string(), r.varint());
}

/// 搜尋篩選值
sealed class FilterValue {
  final String id;
  const FilterValue(this.id);
  void write(PostcardWriter w);

  static FilterValue read(PostcardReader r) {
    final kind = r.varint();
    final id = r.string();
    return switch (kind) {
      0 => TextFilter(id, r.string()),
      1 => SortFilter(id, r.i32(), r.boolean()),
      2 => CheckFilter(id, r.i32()),
      3 => SelectFilter(id, r.string()),
      4 => MultiSelectFilter(id, r.stringList(), r.stringList()),
      5 => RangeFilter(id, r.option(r.f32), r.option(r.f32)),
      _ => throw const FormatException('postcard：未知的篩選種類'),
    };
  }
}

class RangeFilter extends FilterValue {
  final double? from, to;
  const RangeFilter(super.id, this.from, this.to);
  @override
  void write(PostcardWriter w) {
    w.varint(5);
    w.string(id);
    w.option(from, w.f32);
    w.option(to, w.f32);
  }
}

class TextFilter extends FilterValue {
  final String value;
  const TextFilter(super.id, this.value);
  @override
  void write(PostcardWriter w) {
    w.varint(0);
    w.string(id);
    w.string(value);
  }
}

class SortFilter extends FilterValue {
  final int index;
  final bool ascending;
  const SortFilter(super.id, this.index, this.ascending);
  @override
  void write(PostcardWriter w) {
    w.varint(1);
    w.string(id);
    w.i32(index);
    w.boolean(ascending);
  }
}

class CheckFilter extends FilterValue {
  final int value;
  const CheckFilter(super.id, this.value);
  @override
  void write(PostcardWriter w) {
    w.varint(2);
    w.string(id);
    w.i32(value);
  }
}

class SelectFilter extends FilterValue {
  final String value;
  const SelectFilter(super.id, this.value);
  @override
  void write(PostcardWriter w) {
    w.varint(3);
    w.string(id);
    w.string(value);
  }
}

class MultiSelectFilter extends FilterValue {
  final List<String> included, excluded;
  const MultiSelectFilter(super.id, this.included, this.excluded);
  @override
  void write(PostcardWriter w) {
    w.varint(4);
    w.string(id);
    w.stringList(included);
    w.stringList(excluded);
  }
}
