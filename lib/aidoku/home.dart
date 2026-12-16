// Aidoku 的「首頁版面」（get_home）與深層連結的資料結構。
// 欄位順序對照 aidoku-rs 的 structs/home.rs、structs/source.rs。

import 'models.dart';
import 'postcard.dart';

/// 連結指向的東西：網址、清單或作品
class ALink {
  final String title;
  final String? subtitle;
  final String? imageUrl;
  final String? url;
  final AListing? listing;
  final AManga? manga;
  ALink(this.title, {this.subtitle, this.imageUrl, this.url, this.listing, this.manga});

  static ALink read(PostcardReader r) {
    final title = r.string();
    final subtitle = r.option(r.string);
    final image = r.option(r.string);
    String? url;
    AListing? listing;
    AManga? manga;
    if (r.u8() != 0) {
      switch (r.varint()) {
        case 0:
          url = r.string();
        case 1:
          listing = AListing.read(r);
        case 2:
          manga = AManga.read(r);
        default:
          throw const FormatException('postcard：未知的連結種類');
      }
    }
    return ALink(title, subtitle: subtitle, imageUrl: image, url: url, listing: listing, manga: manga);
  }
}

class AMangaWithChapter {
  final AManga manga;
  final AChapter chapter;
  AMangaWithChapter(this.manga, this.chapter);
}

class AFilterItem {
  final String title;
  final List<FilterValue>? values;
  AFilterItem(this.title, this.values);
}

/// 首頁的一個區塊
class AHomeComponent {
  final String? title;
  final String? subtitle;

  /// 0 輪播圖 1 大卡片輪播 2 橫向捲動 3 排行清單 4 最新章節清單 5 篩選標籤 6 連結
  final int kind;
  final List<ALink> links;
  final List<AManga> mangas;
  final List<AMangaWithChapter> chapters;
  final List<AFilterItem> filters;
  final AListing? listing;
  final bool ranking;
  final int? pageSize;
  final double? autoScroll;
  final int? width, height;

  AHomeComponent({
    this.title,
    this.subtitle,
    required this.kind,
    this.links = const [],
    this.mangas = const [],
    this.chapters = const [],
    this.filters = const [],
    this.listing,
    this.ranking = false,
    this.pageSize,
    this.autoScroll,
    this.width,
    this.height,
  });

  /// 還沒有內容（書源先送版面、之後才一塊一塊補上）
  bool get isEmpty => links.isEmpty && mangas.isEmpty && chapters.isEmpty && filters.isEmpty;

  static AHomeComponent read(PostcardReader r) {
    final title = r.option(r.string);
    final subtitle = r.option(r.string);
    final kind = r.varint();
    List<ALink> links() => r.list(() => ALink.read(r));
    AListing? listing() => r.option(() => AListing.read(r));
    switch (kind) {
      case 0:
        final l = links();
        final auto = r.option(r.f32);
        final w = r.option(r.i32);
        final h = r.option(r.i32);
        return AHomeComponent(title: title, subtitle: subtitle, kind: 0, links: l, autoScroll: auto, width: w, height: h);
      case 1:
        final m = r.list(() => AManga.read(r));
        final auto = r.option(r.f32);
        return AHomeComponent(title: title, subtitle: subtitle, kind: 1, mangas: m, autoScroll: auto);
      case 2:
        final l = links();
        return AHomeComponent(title: title, subtitle: subtitle, kind: 2, links: l, listing: listing());
      case 3:
        final ranking = r.boolean();
        final size = r.option(r.i32);
        final l = links();
        return AHomeComponent(title: title, subtitle: subtitle, kind: 3, ranking: ranking, pageSize: size, links: l, listing: listing());
      case 4:
        final size = r.option(r.i32);
        final c = r.list(() => AMangaWithChapter(AManga.read(r), AChapter.read(r)));
        return AHomeComponent(title: title, subtitle: subtitle, kind: 4, pageSize: size, chapters: c, listing: listing());
      case 5:
        final f = r.list(() => AFilterItem(r.string(), r.option(() => r.list(() => FilterValue.read(r)))));
        return AHomeComponent(title: title, subtitle: subtitle, kind: 5, filters: f);
      case 6:
        return AHomeComponent(title: title, subtitle: subtitle, kind: 6, links: links());
      default:
        throw const FormatException('postcard：未知的首頁區塊');
    }
  }
}

/// 首頁版面。書源可能先用 send_partial_result 送出「版面」，再一塊一塊送內容。
class AHomeLayout {
  final List<AHomeComponent> components;
  AHomeLayout(this.components);

  static AHomeLayout read(PostcardReader r) => AHomeLayout(r.list(() => AHomeComponent.read(r)));

  /// 套用一筆部分結果（0 = 整個版面、1 = 一個區塊），回傳新的版面
  AHomeLayout merge(PostcardReader r) {
    switch (r.varint()) {
      case 0:
        return AHomeLayout.read(r);
      case 1:
        final c = AHomeComponent.read(r);
        final list = [...components];
        final i = list.indexWhere((x) => x.title == c.title && (x.isEmpty || x.kind == c.kind));
        if (i >= 0) {
          list[i] = c;
        } else {
          list.add(c);
        }
        return AHomeLayout(list);
      default:
        return this;
    }
  }
}

/// 深層連結的結果（網址 → 作品／章節／清單）
class ADeepLink {
  final String? mangaKey, chapterKey;
  final AListing? listing;
  ADeepLink(this.mangaKey, this.chapterKey, this.listing);

  static ADeepLink? read(PostcardReader r) {
    if (r.u8() == 0) return null;
    return ADeepLink(r.option(r.string), r.option(r.string), r.option(() => AListing.read(r)));
  }
}
