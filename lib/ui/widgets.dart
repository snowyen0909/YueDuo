import 'package:flutter/material.dart';

import '../models/book.dart';
import '../store.dart';

/// 書封：有圖用圖，沒有就依書名產生一張有質感的漸層封面。
class BookCover extends StatelessWidget {
  final Book book;
  final double width;
  final double radius;
  const BookCover({super.key, required this.book, this.width = 72, this.radius = 8});

  @override
  Widget build(BuildContext context) {
    final h = width * 1.42;
    final placeholder = _GeneratedCover(name: book.name, author: book.author, width: width, height: h);
    final url = book.coverUrl;
    final headers = AppStore.instance.sourceOf(book.origin)?.headers ?? const {};
    return Container(
      width: width,
      height: h,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 8, offset: const Offset(0, 3))],
      ),
      clipBehavior: Clip.antiAlias,
      child: url.startsWith('http')
          ? Image.network(
              url,
              headers: {...headers, 'Referer': book.bookUrl},
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => placeholder,
              loadingBuilder: (_, child, p) => p == null ? child : placeholder,
            )
          : placeholder,
    );
  }
}

class _GeneratedCover extends StatelessWidget {
  final String name;
  final String author;
  final double width;
  final double height;
  const _GeneratedCover({required this.name, required this.author, required this.width, required this.height});

  @override
  Widget build(BuildContext context) {
    final hue = (name.codeUnits.fold<int>(7, (a, b) => a * 31 + b) % 360).toDouble();
    final c1 = HSLColor.fromAHSL(1, hue, 0.35, 0.42).toColor();
    final c2 = HSLColor.fromAHSL(1, (hue + 30) % 360, 0.40, 0.28).toColor();
    final small = width < 60;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [c1, c2]),
      ),
      padding: EdgeInsets.all(width * 0.1),
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            child: Container(width: 2, color: Colors.white.withValues(alpha: 0.25)),
          ),
          Padding(
            padding: EdgeInsets.only(left: width * 0.08),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: small ? 9 : width * 0.15,
                    height: 1.25,
                  ),
                ),
                const Spacer(),
                if (!small && author.isNotEmpty)
                  Text(
                    author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white70, fontSize: width * 0.1),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 空狀態提示
class EmptyHint extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  const EmptyHint({super.key, required this.icon, required this.title, this.message, this.action});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(color: cs.primaryContainer.withValues(alpha: 0.5), shape: BoxShape.circle),
              child: Icon(icon, size: 40, color: cs.primary),
            ),
            const SizedBox(height: 16),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            if (message != null) ...[
              const SizedBox(height: 8),
              Text(message!, textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

/// 區塊標題
class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionTitle(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 12, 8),
      child: Row(
        children: [
          Text(text,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  )),
          const Spacer(),
          if (trailing != null) trailing!,
        ],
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
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: (color ?? cs.secondaryContainer).withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, color: cs.onSecondaryContainer)),
    );
  }
}

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}

