import 'dart:io';
import 'package:flutter/material.dart';

import '../aidoku/aidoku_manager.dart';
import '../aidoku/image_provider.dart' show AidokuNetImage;
import '../services/app_locale.dart';
import '../services/book_cache.dart';
import '../services/cover_cache.dart';

import '../models/book.dart';
import '../store.dart';

/// 書封：有圖用圖，沒有就生成一張「線裝書」風格的封面（直排書名籤）。
class BookCover extends StatelessWidget {
  final Book book;
  final double width;
  final double radius;
  const BookCover(
      {super.key, required this.book, this.width = 72, this.radius = 6});

  /// 測試用：把網址換成本機圖片
  static ImageProvider? Function(String url)? imageOverride;

  @override
  Widget build(BuildContext context) {
    final h = width * 1.38;
    final placeholder = _ThreadBoundCover(
        name: book.name, author: book.author, width: width, height: h);
    final url = book.coverUrl;
    final aidoku = AidokuManager.instance.byOrigin(book.origin);
    final headers = aidoku != null
        ? {if (aidoku.urls.isNotEmpty) 'Referer': '${aidoku.urls.first}/'}
        : AppStore.instance.sourceOf(book.origin)?.headers ?? const {};
    Widget image = placeholder;
    if (url.startsWith('localfile:')) {
      final path = BookCache.localFile(book, url.substring(10));
      if (path != null) {
        image = Image.file(File(path),
            fit: BoxFit.cover, errorBuilder: (_, __, ___) => placeholder);
      }
    } else if (url.startsWith('http')) {
      final override = imageOverride?.call(url);
      if (override != null) {
        image = Image(
            image: override,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => placeholder);
      } else if (AppStore.instance.inShelf(book)) {
        // 書架上的書：封面快取到本機磁碟，之後秒開且離線也看得到
        image = _CachedCoverImage(
          url: url,
          headers: {...headers, if (aidoku == null) 'Referer': book.bookUrl},
          aidokuId: aidoku?.id,
          placeholder: placeholder,
        );
      } else if (aidoku != null) {
        // Aidoku 書源：照書源的請求設定、用系統網路層下載（Cloudflare 才不會擋）
        image = Image(
          image: AidokuNetImage(aidoku.id, url),
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => placeholder,
          frameBuilder: (_, child, frame, sync) => frame == null && !sync ? placeholder : child,
        );
      } else {
        image = Image.network(
          url,
          headers: {...headers, 'Referer': book.bookUrl},
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => placeholder,
          loadingBuilder: (_, child, p) => p == null ? child : placeholder,
        );
      }
    }
    return Container(
      width: width,
      height: h,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.16),
              blurRadius: width * 0.12,
              offset: Offset(0, width * 0.05)),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(fit: StackFit.expand, children: [
        image,
        // 書脊的光影，讓封面有立體感
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: width * 0.07,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [
                Colors.black.withValues(alpha: 0.18),
                Colors.white.withValues(alpha: 0.10),
                Colors.transparent,
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

class _ThreadBoundCover extends StatelessWidget {
  final String name;
  final String author;
  final double width;
  final double height;
  const _ThreadBoundCover(
      {required this.name,
      required this.author,
      required this.width,
      required this.height});

  static const _palette = [
    Color(0xFF3E5468), // 靛
    Color(0xFF6B3A30), // 赭
    Color(0xFF465843), // 松
    Color(0xFF5C4867), // 紫
    Color(0xFF7D6440), // 秋香
    Color(0xFF2F5552), // 青
    Color(0xFF7A3440), // 胭脂
    Color(0xFF45484D), // 墨灰
  ];

  @override
  Widget build(BuildContext context) {
    final h = name.codeUnits.fold<int>(7, (a, b) => (a * 31 + b) & 0x7fffffff);
    final c = _palette[h % _palette.length];
    final small = width < 56;
    final title = name.replaceAll(RegExp(r'[\s（(].*$'), '');
    final chars = title.characters.take(small ? 4 : 7).toList();
    final labelW = width * 0.26;
    return Container(
      color: c,
      child: Stack(children: [
        // 縫線
        if (!small)
          Positioned(
            left: width * 0.09,
            top: height * 0.06,
            bottom: height * 0.06,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: List.generate(
                  4,
                  (_) => Container(
                      width: 3,
                      height: 3,
                      decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.35),
                          shape: BoxShape.circle))),
            ),
          ),
        // 直排書名籤
        Positioned(
          right: width * 0.12,
          top: height * 0.08,
          child: Container(
            width: labelW,
            padding: EdgeInsets.symmetric(vertical: labelW * 0.25),
            decoration: BoxDecoration(
              color: const Color(0xFFF4EDE0),
              border: Border.all(
                  color: Colors.black.withValues(alpha: 0.25), width: 0.6),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final ch in chars)
                  Text(ch,
                      style: TextStyle(
                        fontSize: labelW * 0.62,
                        height: 1.15,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF2A241E),
                      )),
              ],
            ),
          ),
        ),
        if (!small && author.isNotEmpty)
          Positioned(
            left: width * 0.2,
            right: width * 0.08,
            bottom: height * 0.06,
            child: Text(author,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.7),
                    fontSize: width * 0.085,
                    letterSpacing: 1)),
          ),
      ]),
    );
  }
}

/// 空狀態提示
class EmptyHint extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  const EmptyHint(
      {super.key,
      required this.icon,
      required this.title,
      this.message,
      this.action});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 44, color: cs.onSurfaceVariant.withValues(alpha: 0.6)),
            const SizedBox(height: 16),
            Text(tr(title), style: Theme.of(context).textTheme.titleMedium),
            if (message != null) ...[
              const SizedBox(height: 8),
              Text(tr(message!),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: cs.onSurfaceVariant, height: 1.5)),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

TextStyle sectionLabelOf(BuildContext context) => TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      letterSpacing: 2.4,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );

/// 區塊標題：小字、字距拉開
class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionTitle(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 24, 12, 8),
      child: Row(
        children: [
          Text(tr(text), style: sectionLabelOf(context)),
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// 分組卡片（像 iOS 設定頁）：子項目之間自動加分隔線
class GroupCard extends StatelessWidget {
  final List<Widget> children;
  final EdgeInsets margin;
  const GroupCard(
      {super.key,
      required this.children,
      this.margin = const EdgeInsets.symmetric(horizontal: 16)});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: margin,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(indent: 56),
            children[i],
          ],
        ]),
      ),
    );
  }
}

/// 小標籤
class Tag extends StatelessWidget {
  final String text;
  final Color? color;
  const Tag(this.text, {super.key, this.color});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color ?? cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(text,
          style: TextStyle(
              fontSize: 11,
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w600)),
    );
  }
}

/// 細進度條
class ThinProgress extends StatelessWidget {
  final double value;
  final Color? color;
  final Color? track;
  const ThinProgress(this.value, {super.key, this.color, this.track});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: LinearProgressIndicator(
        value: value.clamp(0, 1),
        minHeight: 3,
        color: color ?? cs.primary,
        backgroundColor: track ?? cs.surfaceContainerHigh,
      ),
    );
  }
}

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(tr(msg))));
}

/// 寬螢幕（iPad）上限制內容寬度並置中，避免一行拉得太長
class MaxWidth extends StatelessWidget {
  final Widget child;
  final double max;
  const MaxWidth({super.key, required this.child, this.max = 720});

  @override
  Widget build(BuildContext context) =>
      Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: BoxConstraints(maxWidth: max), child: child));
}

/// 書架封面磁碟快取顯示元件：命中本機快取時同步秒開，未命中則背景下載存檔後顯示
class _CachedCoverImage extends StatefulWidget {
  final String url;
  final Map<String, String> headers;
  final String? aidokuId;
  final Widget placeholder;
  const _CachedCoverImage({
    required this.url,
    required this.headers,
    required this.aidokuId,
    required this.placeholder,
  });

  @override
  State<_CachedCoverImage> createState() => _CachedCoverImageState();
}

class _CachedCoverImageState extends State<_CachedCoverImage> {
  File? _file;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _CachedCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.aidokuId != widget.aidokuId) {
      _load();
    }
  }

  void _load() {
    final hit = CoverCache.instance.peek(widget.url);
    _file = hit;
    if (hit != null) return;
    final url = widget.url;
    CoverCache.instance
        .getOrFetch(url, headers: widget.headers, aidokuId: widget.aidokuId)
        .then((f) {
      if (mounted && widget.url == url && f != null) {
        setState(() => _file = f);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final f = _file;
    if (f == null) return widget.placeholder;
    return Image.file(
      f,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => widget.placeholder,
    );
  }
}
